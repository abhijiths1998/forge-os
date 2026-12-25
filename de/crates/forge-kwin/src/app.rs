//! The bridge's state: what KWin last reported, who is subscribed, the queue
//! of commands for the script, and forge.sock's requests on top of them.

use std::{
    collections::{BTreeMap, BTreeSet, HashMap, VecDeque},
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard},
    time::Duration,
};

use forge_ipc::{Binding, CompState, Config, Event, PowerAction, Reply, Request, ServerMsg, ShellAction, SnapEdge, config::PowerChoice, encode};
use serde_json::{Value, json};
use tokio::sync::{Notify, mpsc, oneshot, watch};
use zbus::Connection;

use crate::{
    idle::{Stage, Timers},
    keys, kwinconf,
    model::{Extra, Ids, Snapshot, comp_state, edge_name},
    outputs, screenshot, shortcuts, spawn,
    testinput::FakeInput,
};

/// What a registered shortcut does.
#[derive(Clone, Debug)]
pub enum Action {
    Bind(Binding),
    /// Volume, brightness and media keys.
    Daemon(Box<Request>),
    /// What forge.toml says the power button does.
    PowerButton,
}

/// What idle, the lid and the battery have to remember.
#[derive(Default)]
pub struct Power {
    pub on_battery: bool,
    lid_closed: bool,
    /// Whether another screen was on when the lid action last ran.
    lid_external: bool,
    /// Another screen besides the laptop's own is on.
    external: bool,
    keep_awake: bool,
    screens_off: bool,
}

#[derive(Default)]
pub struct Inner {
    pub config: Config,
    pub snapshot: Snapshot,
    ids: Ids,
    /// Window uuid → is it an X11 window.
    x11: HashMap<String, bool>,
    /// What the screen locker last said, when asked.
    pub locked: bool,
    /// A restarted KWin is being locked again.
    pub relocking: bool,
    pub power: Power,
    /// Workspaces tiling right now (starts as forge.toml's [workspaces] tiled).
    tiled: BTreeSet<u32>,
    /// Output name → refresh in mHz (KWin's script doesn't say).
    refresh: HashMap<String, i32>,
    last_sent: CompState,
    pub subscribers: Vec<mpsc::Sender<Vec<u8>>>,
    /// The loaded script's token; empty while there is none.
    pub generation: String,
    /// The loaded script has reported once.
    pub ready: bool,
    pub commands: VecDeque<String>,
    pub pending: HashMap<u32, oneshot::Sender<String>>,
    seq: u32,
    actions: HashMap<String, Action>,
}

pub struct App {
    inner: Mutex<Inner>,
    /// Wakes the script's waiting NextCommand.
    pub notify: Notify,
    pub conn: Connection,
    pub sock: PathBuf,
    /// KWin's private config folder, when the session made one.
    pub kwin_config: Option<PathBuf>,
    test_input: Mutex<Option<FakeInput>>,
    quit: Notify,
    /// A file that exists while the session is locked, for the next KWin (its
    /// launcher starts it locked) and the next bridge.
    pub marker: PathBuf,
    timers: watch::Sender<Timers>,
    /// One change to the screens at a time.
    screens: tokio::sync::Mutex<()>,
}

pub type Shared = Arc<App>;

impl App {
    pub fn new(conn: Connection, sock: PathBuf, config: Config) -> Shared {
        let tiled = config.workspaces.tiled.iter().copied().collect();
        let power = Power { on_battery: on_battery_now(), ..Power::default() };
        let timers = timers_for(&config, &Snapshot::default(), &power);
        Arc::new(App {
            marker: marker_file(),
            timers: watch::Sender::new(timers),
            screens: tokio::sync::Mutex::new(()),
            inner: Mutex::new(Inner { config, tiled, power, ..Inner::default() }),
            notify: Notify::new(),
            conn,
            sock,
            kwin_config: std::env::var_os("FORGE_KWIN_CONFIG").map(PathBuf::from),
            test_input: Mutex::new(None),
            quit: Notify::new(),
        })
    }

    pub fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub async fn quitting(&self) {
        self.quit.notified().await;
    }

    fn state(inner: &mut Inner) -> CompState {
        let extra = Extra { locked: inner.locked, keep_awake: inner.power.keep_awake, tiled: &inner.tiled, refresh: &inner.refresh };
        let mut state = comp_state(&inner.snapshot, &mut inner.ids, &inner.config, &extra);
        // What is in the windows stays behind the lock.
        if inner.locked {
            state.toplevels.iter_mut().for_each(|w| w.title.clear());
        }
        state
    }

    pub fn comp_state(&self) -> CompState {
        Self::state(&mut self.lock())
    }

    fn broadcast(inner: &mut Inner, event: Event) {
        if let Ok(frame) = encode(&ServerMsg::Event(event)) {
            // A subscriber that stopped reading is dropped, not buffered for.
            inner.subscribers.retain(|s| s.try_send(frame.clone()).is_ok());
        }
    }

    pub fn emit(&self, event: Event) {
        Self::broadcast(&mut self.lock(), event);
    }

    /// Tells subscribers what changed since they last heard.
    pub fn flush(&self) {
        let mut inner = self.lock();
        let s = Self::state(&mut inner);
        let old = std::mem::replace(&mut inner.last_sent, s.clone());
        if s.outputs != old.outputs {
            Self::broadcast(&mut inner, Event::Outputs { outputs: s.outputs });
        }
        if s.workspaces != old.workspaces {
            Self::broadcast(&mut inner, Event::Workspaces { active: s.active_workspace, workspaces: s.workspaces });
        }
        if s.toplevels != old.toplevels {
            Self::broadcast(&mut inner, Event::Toplevels { toplevels: s.toplevels });
        }
        if s.locked != old.locked {
            Self::broadcast(&mut inner, Event::Locked { locked: s.locked });
        }
    }

    /// Adds a subscriber, the current state first.
    pub fn subscribe(&self, tx: mpsc::Sender<Vec<u8>>) {
        let mut inner = self.lock();
        let s = Self::state(&mut inner);
        let events = [
            Event::Outputs { outputs: s.outputs },
            Event::Workspaces { active: s.active_workspace, workspaces: s.workspaces },
            Event::Toplevels { toplevels: s.toplevels },
            Event::Locked { locked: s.locked },
            Event::KeepAwake { enabled: s.keep_awake },
        ];
        if events.into_iter().all(|e| encode(&ServerMsg::Event(e)).is_ok_and(|f| tx.try_send(f).is_ok())) {
            inner.subscribers.push(tx);
        }
    }

    /// Takes a snapshot; returns the windows not yet known to be X11 or not.
    pub fn set_snapshot(self: &Arc<Self>, mut snapshot: Snapshot) -> Vec<String> {
        let screens_changed;
        let unknown = {
            let mut inner = self.lock();
            inner.ids.retain(&snapshot.windows);
            inner.x11.retain(|id, _| snapshot.windows.iter().any(|w| &w.id == id));
            let mut unknown = Vec::new();
            for w in &mut snapshot.windows {
                match inner.x11.get(&w.id) {
                    Some(x11) => w.xwayland = *x11,
                    None => unknown.push(w.id.clone()),
                }
            }
            let names = |s: &Snapshot| s.outputs.iter().map(|o| o.name.clone()).collect::<BTreeSet<_>>();
            screens_changed = inner.ready && names(&inner.snapshot) != names(&snapshot);
            inner.snapshot = snapshot;
            inner.ready = true;
            unknown
        };
        self.retime();
        self.flush();
        if screens_changed {
            let app = self.clone();
            tokio::spawn(async move { app.screens_changed().await });
        }
        unknown
    }

    pub fn set_x11(&self, uuid: String, x11: bool) {
        {
            let mut inner = self.lock();
            if let Some(w) = inner.snapshot.windows.iter_mut().find(|w| w.id == uuid) {
                w.xwayland = x11;
            }
            inner.x11.insert(uuid, x11);
        }
        self.flush();
    }

    /// Hands a command to the script and waits for it to have happened.
    async fn command(&self, mut op: Value) -> Result<(), String> {
        let rx = {
            let mut inner = self.lock();
            if !inner.ready {
                return Err("KWin isn't ready".into());
            }
            inner.seq = inner.seq.wrapping_add(1);
            let seq = inner.seq;
            op["seq"] = json!(seq);
            let (tx, rx) = oneshot::channel();
            inner.pending.insert(seq, tx);
            inner.commands.push_back(op.to_string());
            rx
        };
        self.notify.notify_one();
        match tokio::time::timeout(Duration::from_secs(3), rx).await {
            Ok(Ok(error)) if error.is_empty() => Ok(()),
            Ok(Ok(error)) => Err(error),
            _ => Err("KWin didn't answer".into()),
        }
    }

    /// The window a request means: by id, else the focused one.
    fn target(&self, id: Option<u32>) -> Result<String, String> {
        let inner = self.lock();
        match id {
            Some(id) => inner.ids.uuid(id).map(str::to_string).ok_or_else(|| format!("no window {id}")),
            None => inner.snapshot.windows.iter().find(|w| w.focused && !w.minimized).map(|w| w.id.clone()).ok_or_else(|| "no focused window".into()),
        }
    }

    async fn on_window(&self, op: &str, window: Option<u32>) -> Result<(), String> {
        let id = self.target(window)?;
        self.command(json!({ "op": op, "id": id })).await
    }

    async fn switch_workspace(&self, workspace: u32) -> Result<(), String> {
        let count = self.lock().snapshot.desktops.len().max(1) as u32;
        self.command(json!({ "op": "switch", "workspace": workspace.clamp(1, count) })).await
    }

    async fn cycle_workspace(&self, delta: i32) -> Result<(), String> {
        let (current, count) = {
            let i = self.lock();
            (i.snapshot.desktop as i32, i.snapshot.desktops.len().max(1) as i32)
        };
        self.switch_workspace(((current - 1 + delta).rem_euclid(count) + 1) as u32).await
    }

    async fn move_to_workspace(&self, window: Option<u32>, workspace: u32) -> Result<(), String> {
        let id = self.target(window)?;
        let count = self.lock().snapshot.desktops.len().max(1) as u32;
        self.command(json!({ "op": "move", "id": id, "workspace": workspace.clamp(1, count) })).await
    }

    async fn snap(&self, window: Option<u32>, edge: SnapEdge) -> Result<(), String> {
        let id = self.target(window)?;
        let gap = self.lock().config.appearance.gaps;
        self.command(json!({ "op": "snap", "id": id, "edge": edge_name(edge), "gap": gap })).await
    }

    async fn screenshot(&self, path: Option<String>, region: Option<forge_ipc::Rect>, window: Option<u32>) -> Result<Reply, String> {
        self.unless_locked().await?;
        let path = match path {
            Some(p) => PathBuf::from(p),
            None => spawn::default_screenshot_path().await,
        };
        let what = match (window, region) {
            (Some(id), _) => screenshot::What::Window(self.target(Some(id))?),
            (None, Some(r)) => screenshot::What::Area(r),
            (None, None) => {
                let inner = self.lock();
                let outputs = &inner.snapshot.outputs;
                let output = outputs.iter().find(|o| o.primary).or(outputs.first()).ok_or("no screen")?;
                screenshot::What::Screen(output.name.clone())
            }
        };
        screenshot::take(&self.conn, what, &path).await?;
        Ok(Reply::Path(path.to_string_lossy().into_owned()))
    }

    // ---- locking ----

    pub fn set_locked(&self, on: bool) {
        self.lock().locked = on;
        let noted = if on {
            std::fs::write(&self.marker, "")
        } else {
            match std::fs::remove_file(&self.marker) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
                _ => Ok(()),
            }
        };
        if let Err(e) = noted {
            tracing::warn!("{}: {e}", self.marker.display());
        }
        self.flush();
    }

    /// Whether the session was locked when KWin, or the bridge, went away.
    pub fn was_locked(&self) -> bool {
        self.lock().locked || self.marker.exists()
    }

    /// Locks with KWin's screen locker; returns once the screen really is.
    pub async fn lock_screen(&self) -> Result<(), String> {
        self.confirm_lock(Duration::from_secs(5)).await
    }

    /// Asks until the locker says it is locked, telling it to (again) as long
    /// as it doesn't.
    async fn confirm_lock(&self, within: Duration) -> Result<(), String> {
        let saver = crate::kwin::SAVER;
        let deadline = tokio::time::Instant::now() + within;
        let mut asked: Option<tokio::time::Instant> = None;
        let mut why = String::from("KWin didn't say it locked");
        loop {
            if crate::kwin::screen_locked(&self.conn).await == Some(true) {
                self.set_locked(true);
                return Ok(());
            }
            let now = tokio::time::Instant::now();
            if now >= deadline {
                return Err(format!("can't lock the screen: {why}"));
            }
            if asked.is_none_or(|t| now - t >= Duration::from_secs(1)) {
                asked = Some(now);
                let call = self.conn.call_method(Some(saver), "/ScreenSaver", Some(saver), "Lock", &());
                match tokio::time::timeout(Duration::from_secs(1), call).await {
                    Ok(Err(e)) => why = e.to_string(),
                    Err(_) => why = "KWin didn't answer".into(),
                    Ok(Ok(_)) => {}
                }
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }

    /// Locks a new KWin, the session counting as locked all the while.
    pub async fn relock(&self, within: Duration) -> Result<(), String> {
        self.lock().relocking = true;
        self.set_locked(true);
        let result = self.confirm_lock(within).await;
        self.lock().relocking = false;
        result
    }

    /// An error if the screen is locked, by our account or the locker's.
    async fn unless_locked(&self) -> Result<(), String> {
        if self.lock().locked || crate::kwin::screen_locked(&self.conn).await == Some(true) {
            return Err("the screen is locked".into());
        }
        Ok(())
    }

    // ---- idle, lid and power ----

    pub fn idle_timers(&self) -> watch::Receiver<Timers> {
        self.timers.subscribe()
    }

    /// The idle timers that apply now; KWin's countdowns restart when they change.
    fn retime(&self) {
        let inner = self.lock();
        let timers = timers_for(&inner.config, &inner.snapshot, &inner.power);
        self.timers.send_if_modified(|t| std::mem::replace(t, timers) != timers);
    }

    /// Nothing typed or moved for as long as that stage asks.
    pub async fn idled(self: &Arc<Self>, stage: Stage) {
        tracing::info!("idle: {stage:?}");
        match stage {
            // Asks the locker first: what we remember isn't proof.
            Stage::Lock => {
                if let Err(e) = self.lock_screen().await {
                    tracing::warn!("{e}");
                }
            }
            Stage::ScreenOff => self.screens_on(false).await,
            Stage::Suspend => self.suspend(false).await,
        }
    }

    pub async fn resumed(&self) {
        let dark_on_purpose = {
            let p = &self.lock().power;
            // A bumped mouse must not light the panel behind a closed lid.
            !p.screens_off || (p.lid_closed && !p.external)
        };
        if !dark_on_purpose {
            self.screens_on(true).await;
        }
    }

    async fn screens_on(&self, on: bool) {
        self.lock().power.screens_off = !on;
        tracing::info!("screens {}", if on { "on" } else { "off" });
        if let Err(e) = outputs::dpms(on).await {
            tracing::warn!("{e}");
        }
    }

    /// Sleep, locked first if forge.toml says so. Never unlocked: if the lock
    /// fails with the lid closed, the session ends, and logind puts the closed
    /// laptop to sleep at the login screen.
    async fn suspend(&self, lid: bool) {
        let lock_first = self.lock().config.idle.lock_on_suspend;
        if lock_first && let Err(e) = self.lock_screen().await {
            tracing::warn!("{e}");
            if lid {
                return crate::kwin::give_up("the lid closed and the screen couldn't be locked");
            }
            return spawn::notify("Not suspending", "The screen couldn't be locked.", &self.sock);
        }
        spawn::shell("systemctl suspend", &self.sock);
    }

    async fn power_button(&self) {
        let choice = self.lock().config.power.power_button;
        match choice {
            PowerChoice::Menu => self.emit(Event::Shell { action: ShellAction::TogglePowerMenu }),
            PowerChoice::Lock => {
                if let Err(e) = self.lock_screen().await {
                    tracing::warn!("{e}");
                }
            }
            PowerChoice::ScreenOff => self.screens_on(false).await,
            PowerChoice::Suspend => self.suspend(false).await,
            PowerChoice::Shutdown => spawn::to_daemon(Request::Power { action: PowerAction::Shutdown }, self.sock.clone()),
            PowerChoice::Nothing => {}
        }
    }

    fn set_on_battery(&self, on_battery: bool) {
        self.lock().power.on_battery = on_battery;
        tracing::info!("{}", if on_battery { "on battery" } else { "plugged in" });
        self.retime();
    }

    fn set_keep_awake(&self, enabled: bool) {
        self.lock().power.keep_awake = enabled;
        self.emit(Event::KeepAwake { enabled });
        self.retime();
    }

    async fn lid(self: &Arc<Self>, closed: bool) {
        {
            let mut inner = self.lock();
            if inner.power.lid_closed == closed {
                return;
            }
            inner.power.lid_closed = closed;
        }
        tracing::info!("lid {}", if closed { "closed" } else { "opened" });
        self.apply_outputs(false).await;
        if closed {
            self.lid_closed_with().await;
        } else {
            self.screens_on(true).await;
        }
    }

    async fn lid_closed_with(self: &Arc<Self>) {
        let (external, action) = {
            let mut inner = self.lock();
            let external = inner.power.external;
            inner.power.lid_external = external;
            (external, inner.config.power.lid_action(inner.power.on_battery, external))
        };
        if !external {
            self.screens_on(false).await;
        }
        match action {
            PowerChoice::Suspend => self.suspend(true).await,
            PowerChoice::Shutdown => spawn::to_daemon(Request::Power { action: PowerAction::Shutdown }, self.sock.clone()),
            PowerChoice::Lock => {
                if let Err(e) = self.lock_screen().await {
                    tracing::warn!("{e}");
                }
            }
            PowerChoice::Nothing | PowerChoice::ScreenOff | PowerChoice::Menu => {}
        }
    }

    // ---- screens ----

    /// Makes the screens what forge.toml says, and learns their refresh rates.
    pub async fn apply_outputs(&self, force: bool) {
        let _one = self.screens.lock().await;
        let result = async {
            let mut screens = outputs::query().await?;
            let args = {
                let inner = self.lock();
                let make_model = |name: &str| {
                    let found = inner.snapshot.outputs.iter().find(|o| o.name == name);
                    found.map(|o| format!("{} {}", o.make, o.model).trim().to_string()).unwrap_or_default()
                };
                outputs::plan(&screens, &inner.config.outputs, &make_model, inner.power.lid_closed, force)
            };
            if !args.is_empty() {
                tracing::info!("screens: {}", args.join(" "));
                outputs::set(&args).await?;
                screens = outputs::query().await?;
                // Whatever KWin made of it, never leave every screen off.
                if !screens.outputs.iter().any(|s| s.enabled) {
                    let all: Vec<String> = screens.outputs.iter().filter(|s| s.connected).map(|s| format!("output.{}.enable", s.name)).collect();
                    outputs::set(&all).await?;
                    screens = outputs::query().await?;
                }
            }
            Ok::<_, String>(screens)
        }
        .await;
        match result {
            Ok(screens) => {
                let mut inner = self.lock();
                inner.power.external = screens.outputs.iter().any(|s| s.enabled && !outputs::is_internal(&s.name));
                inner.refresh = screens.outputs.iter().filter(|s| s.enabled).map(|s| (s.name.clone(), s.refresh_mhz())).collect();
            }
            Err(e) => tracing::warn!("screens: {e}"),
        }
        self.flush();
    }

    /// A screen came or went. With the lid closed, act as if it had just
    /// closed in the new situation (the monitor unplugged: now sleep).
    pub async fn screens_changed(self: &Arc<Self>) {
        self.apply_outputs(false).await;
        let again = {
            let p = &self.lock().power;
            p.lid_closed && p.external != p.lid_external
        };
        if again {
            if self.lock().power.external {
                self.screens_on(true).await;
            }
            self.lid_closed_with().await;
        }
    }

    // ---- tiling ----

    async fn toggle_tiling(&self, workspace: Option<u32>) -> Result<(), String> {
        {
            let mut inner = self.lock();
            let ws = workspace.unwrap_or(inner.snapshot.desktop).clamp(1, inner.snapshot.desktops.len().max(1) as u32);
            if !inner.tiled.remove(&ws) {
                inner.tiled.insert(ws);
            }
        }
        let layout = self.layout();
        self.command(json!({ "op": "layout", "layout": layout })).await?;
        self.flush();
        Ok(())
    }

    /// What the script needs to tile and to apply window_rules.
    pub fn layout(&self) -> Value {
        let inner = self.lock();
        let c = &inner.config;
        let rules: Vec<Value> = c
            .window_rules
            .iter()
            .map(|r| {
                json!({ "app": r.app_id, "title": r.title_contains, "float": r.float, "workspace": r.workspace,
                    "size": r.size, "center": r.center, "noDecorations": r.no_decorations })
            })
            .collect();
        json!({ "tiled": inner.tiled, "ratio": c.workspaces.master_ratio.clamp(0.2, 0.8), "gap": c.appearance.gaps, "rules": rules })
    }

    /// A region picked with slurp.
    async fn region_screenshot(&self) -> Result<(), String> {
        let accent = self.lock().config.appearance.accent.trim_start_matches('#').to_string();
        let picked = tokio::process::Command::new("slurp")
            .args(["-b", "00000055", "-c", &format!("{accent}ff"), "-w", "2", "-f", "%x %y %w %h"])
            .kill_on_drop(true)
            .output()
            .await;
        let picked = match picked {
            Ok(p) => p,
            Err(e) => {
                spawn::notify("Region screenshots need slurp", "Install slurp; Print takes the whole screen.", &self.sock);
                return Err(format!("slurp: {e}"));
            }
        };
        let text = String::from_utf8_lossy(&picked.stdout);
        let v: Vec<i32> = text.split_whitespace().filter_map(|n| n.parse().ok()).collect();
        // Escape: nothing picked.
        let [x, y, w, h] = v[..] else { return Ok(()) };
        // Let KWin take slurp's overlay off the screen first.
        tokio::time::sleep(Duration::from_millis(150)).await;
        self.screenshot(None, Some(forge_ipc::Rect { x, y, w, h }), None).await.map(drop)
    }

    /// The same as forge-comp: the wallpaper engine's state file, and a path
    /// in forge.toml (which would win over it) cleared. Drawing it on KWin
    /// isn't done yet.
    async fn set_wallpaper(self: &Arc<Self>, path: &str) -> Result<(), String> {
        let base = std::env::var_os("XDG_STATE_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/state"));
        let file = base.join("forge/wallpaper");
        let tmp = file.with_extension(format!("tmp{}", std::process::id()));
        std::fs::create_dir_all(base.join("forge"))
            .and_then(|()| std::fs::write(&tmp, format!("{path}\n")))
            .and_then(|()| std::fs::rename(&tmp, &file))
            .map_err(|e| format!("can't save the wallpaper: {e}"))?;
        let (mut on_disk, err) = Config::load();
        if err.is_none() && !on_disk.appearance.wallpaper.is_empty() {
            on_disk.appearance.wallpaper.clear();
            on_disk.save().map_err(|e| format!("can't save forge.toml: {e}"))?;
            self.reload().await;
        }
        Ok(())
    }

    fn test_input(&self, f: impl Fn(&mut FakeInput) -> std::io::Result<()>) -> Result<(), String> {
        if std::env::var_os("FORGE_TEST_INPUT").is_none() {
            return Err("test input needs FORGE_TEST_INPUT=1".into());
        }
        let mut slot = self.test_input.lock().unwrap_or_else(|e| e.into_inner());
        // A kept connection is dead after a KWin restart: connect once more.
        for fresh in [false, true] {
            if fresh || slot.is_none() {
                *slot = Some(FakeInput::connect().map_err(|e| format!("test input: {e}"))?);
            }
            let Some(input) = slot.as_mut() else { break };
            match f(input) {
                Ok(()) => return Ok(()),
                Err(e) if fresh => {
                    *slot = None;
                    return Err(format!("test input: {e}"));
                }
                Err(_) => {}
            }
        }
        Err("test input".into())
    }

    pub async fn request(self: &Arc<Self>, req: Request) -> Result<Reply, String> {
        use Request as R;
        // What shows or acts on the desktop waits for the unlock.
        // (Screenshot asks for itself, being a shortcut too.)
        if matches!(
            req,
            R::SwitchWorkspace { .. }
                | R::CycleWorkspace { .. }
                | R::MoveToWorkspace { .. }
                | R::FocusWindow { .. }
                | R::CloseWindow { .. }
                | R::MinimizeWindow { .. }
                | R::ToggleMaximize { .. }
                | R::ToggleFullscreen { .. }
                | R::Snap { .. }
                | R::Launch { .. }
                | R::ToggleTiling { .. }
                | R::Quit
        ) {
            self.unless_locked().await?;
        }
        match req {
            R::CompState => return Ok(Reply::Comp(self.comp_state())),
            R::SwitchWorkspace { workspace } => self.switch_workspace(workspace).await?,
            R::CycleWorkspace { delta } => self.cycle_workspace(delta).await?,
            R::MoveToWorkspace { window, workspace } => self.move_to_workspace(window, workspace).await?,
            R::FocusWindow { window } => self.on_window("focus", Some(window)).await?,
            R::CloseWindow { window } => self.on_window("close", window).await?,
            R::MinimizeWindow { window } => self.on_window("minimize", window).await?,
            R::ToggleMaximize { window } => self.on_window("maximize", window).await?,
            R::ToggleFullscreen { window } => self.on_window("fullscreen", window).await?,
            R::Snap { window, edge } => self.snap(window, edge).await?,
            R::Launch { command } => spawn::launch(&self.lock().config, &command, &self.sock),
            R::Screenshot { path, region, window } => return self.screenshot(path, region, window).await,
            R::SetWallpaper { path } => self.set_wallpaper(&path).await?,
            R::Lock => self.lock_screen().await?,
            R::ReloadConfig => {
                if !self.reload().await {
                    self.apply_outputs(true).await;
                }
            }
            R::ToggleTiling { workspace } => self.toggle_tiling(workspace).await?,
            R::Lid { closed } => self.lid(closed).await,
            R::OnBattery { on_battery } => self.set_on_battery(on_battery),
            R::SetKeepAwake { enabled } => self.set_keep_awake(enabled),
            R::Quit => self.quit.notify_one(),
            R::TestPointer { x, y } => self.test_input(|i| i.pointer(x, y))?,
            R::TestButton { press, right } => self.test_input(|i| i.button(if right { 0x111 } else { 0x110 }, press))?,
            R::TestKey { code } => {
                let only = code & (forge_ipc::TEST_KEY_PRESS | forge_ipc::TEST_KEY_RELEASE);
                let key = code & 0xffff;
                self.test_input(|i| {
                    if only != forge_ipc::TEST_KEY_RELEASE {
                        i.key(key, true)?;
                    }
                    if only != forge_ipc::TEST_KEY_PRESS {
                        i.key(key, false)?;
                    }
                    Ok(())
                })?;
            }
            // Alt+Tab is KWin's own switcher, which needs the key held.
            R::WindowSwitcher { .. } => return Err("not supported under KWin: use Alt+Tab".into()),
            _ => return Err("not a compositor request (ask forge-daemon)".into()),
        }
        Ok(Reply::Ok)
    }

    // ---- shortcuts ----

    /// Registers forge.toml's bindings (and the hardware keys) with KWin.
    pub async fn apply_shortcuts(&self) {
        let (wanted, actions) = bindings(&self.lock().config);
        self.lock().actions = actions;
        if let Err(e) = shortcuts::apply(&self.conn, &wanted).await {
            tracing::warn!("shortcuts: {e}");
        }
    }

    pub async fn shortcut(self: &Arc<Self>, name: &str) {
        let Some(action) = self.lock().actions.get(name).cloned() else { return };
        tracing::debug!("shortcut {name}");
        // While locked only the hardware keys, the power button and Lock work.
        let always = matches!(action, Action::PowerButton | Action::Daemon(_) | Action::Bind(Binding::Lock));
        if !always && self.unless_locked().await.is_err() {
            return;
        }
        let result = match action {
            Action::PowerButton => {
                self.power_button().await;
                Ok(())
            }
            Action::Daemon(req) => {
                spawn::to_daemon(*req, self.sock.clone());
                Ok(())
            }
            Action::Bind(b) => self.run_binding(b).await,
        };
        if let Err(e) = result {
            tracing::info!("{name}: {e}");
        }
    }

    async fn run_binding(self: &Arc<Self>, b: Binding) -> Result<(), String> {
        match b {
            Binding::Spawn(cmd) => spawn::launch(&self.lock().config, &cmd, &self.sock),
            Binding::Close => self.on_window("close", None).await?,
            Binding::Maximize => self.on_window("maximize", None).await?,
            Binding::Minimize => self.on_window("minimize", None).await?,
            Binding::Fullscreen => self.on_window("fullscreen", None).await?,
            Binding::Snap(edge) => {
                // Snapping the other way from a snapped half restores it.
                let snapped = self.lock().snapshot.windows.iter().find(|w| w.focused).map(|w| w.snapped.clone()).unwrap_or_default();
                let opposite = matches!((snapped.as_str(), edge), ("left", SnapEdge::Right) | ("right", SnapEdge::Left));
                self.snap(None, if opposite { SnapEdge::Restore } else { edge }).await?;
            }
            Binding::Workspace(n) => self.switch_workspace(n).await?,
            Binding::MoveToWorkspace(n) => self.move_to_workspace(None, n).await?,
            Binding::NextWorkspace => self.cycle_workspace(1).await?,
            Binding::PrevWorkspace => self.cycle_workspace(-1).await?,
            Binding::ToggleTiling => self.toggle_tiling(None).await?,
            Binding::Lock => self.lock_screen().await?,
            Binding::Screenshot => drop(self.screenshot(None, None, None).await?),
            Binding::ScreenshotRegion => self.region_screenshot().await?,
            Binding::Quit => self.quit.notify_one(),
            Binding::ReloadConfig => drop(self.reload().await),
            Binding::Shell(action) => self.emit(Event::Shell { action }),
        }
        Ok(())
    }

    // ---- settings ----

    /// forge.toml again, if it changed and parses.
    /// True if it did change.
    pub async fn reload(self: &Arc<Self>) -> bool {
        let text = std::fs::read_to_string(Config::path()).unwrap_or_default();
        let config = match Config::parse(&text) {
            Ok(c) => c,
            Err(e) => {
                tracing::warn!("forge.toml: {e} (keeping the previous settings)");
                return false;
            }
        };
        {
            let mut inner = self.lock();
            if config == inner.config {
                return false;
            }
            if config.workspaces.tiled != inner.config.workspaces.tiled {
                inner.tiled = config.workspaces.tiled.iter().copied().collect();
            }
            inner.config = config;
        }
        tracing::info!("config reloaded");
        self.apply_shortcuts().await;
        self.apply_settings().await;
        self.retime();
        self.flush();
        self.emit(Event::ConfigReloaded);
        true
    }

    /// Writes KWin's config and tells the running KWin about it.
    pub async fn apply_settings(&self) {
        let config = self.lock().config.clone();
        if let Some(dir) = &self.kwin_config {
            if let Err(e) = kwinconf::write(dir, &config) {
                tracing::warn!("couldn't write KWin's config: {e}");
            }
            if let Err(e) = crate::kwin::reconfigure(&self.conn, &config).await {
                tracing::warn!("couldn't reconfigure KWin: {e}");
            }
        }
        let names = kwinconf::workspace_names(&config);
        if self.lock().snapshot.desktops != names
            && let Err(e) = self.command(json!({ "op": "desktops", "names": names })).await
        {
            tracing::warn!("workspaces: {e}");
        }
        let layout = self.layout();
        if let Err(e) = self.command(json!({ "op": "layout", "layout": layout })).await {
            tracing::warn!("layout: {e}");
        }
        crate::kwin::apply_devices(&self.conn, &config.input).await;
        self.apply_outputs(true).await;
    }
}

fn marker_file() -> PathBuf {
    PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").unwrap_or_else(|| "/tmp".into())).join(crate::kwinconf::LOCK_MARKER)
}

/// The idle timers in force: none while something on screen or the user wants
/// the machine awake. (Video players' and games' own idle inhibitors are
/// KWin's to honour.)
fn timers_for(config: &Config, snapshot: &Snapshot, power: &Power) -> Timers {
    let fullscreen = snapshot.windows.iter().any(|w| w.fullscreen && !w.minimized && w.desktop == snapshot.desktop);
    if power.keep_awake || fullscreen {
        return (0, 0, 0);
    }
    config.power.idle_timers(&config.idle, power.on_battery)
}

/// No mains supply online but a battery present. Read once at start;
/// forge-daemon reports changes after that.
fn on_battery_now() -> bool {
    let Ok(dir) = std::fs::read_dir("/sys/class/power_supply") else { return false };
    let mut battery = false;
    for e in dir.flatten() {
        let p = e.path();
        match std::fs::read_to_string(p.join("type")).unwrap_or_default().trim() {
            // USB-C chargers show up as "USB".
            "Mains" | "USB" if std::fs::read_to_string(p.join("online")).is_ok_and(|s| s.trim() == "1") => return false,
            "Battery" => battery = true,
            _ => {}
        }
    }
    battery
}

/// name → keys for KWin, and name → what it does.
fn bindings(config: &Config) -> (BTreeMap<String, Vec<i32>>, HashMap<String, Action>) {
    let mut wanted = BTreeMap::new();
    let mut actions = HashMap::new();
    let mut add = |name: &str, keys: Vec<i32>, action: Action| {
        wanted.insert(name.to_string(), keys);
        actions.insert(name.to_string(), action);
    };
    // Hardware keys, fixed as in forge-comp; a binding of the same name wins.
    use forge_ipc::{MediaAction as M, Request as R};
    let power = (config.power.power_button != PowerChoice::Nothing).then_some(Action::PowerButton);
    let hardware = [
        ("XF86AudioRaiseVolume", R::ChangeVolume { delta: 5 }),
        ("XF86AudioLowerVolume", R::ChangeVolume { delta: -5 }),
        ("XF86AudioMute", R::ToggleMute),
        ("XF86AudioMicMute", R::ToggleMicMute),
        ("XF86MonBrightnessUp", R::ChangeBrightness { delta: 5 }),
        ("XF86MonBrightnessDown", R::ChangeBrightness { delta: -5 }),
        ("XF86AudioPlay", R::Media { action: M::PlayPause }),
        ("XF86AudioPause", R::Media { action: M::PlayPause }),
        ("XF86AudioNext", R::Media { action: M::Next }),
        ("XF86AudioPrev", R::Media { action: M::Previous }),
    ];
    for (name, req) in hardware {
        if let Some(keys) = keys::parse_combo(name) {
            add(name, keys, Action::Daemon(Box::new(req)));
        }
    }
    if let (Some(action), Some(keys)) = (power, keys::parse_combo("XF86PowerOff")) {
        add("XF86PowerOff", keys, action);
    }
    for forge_ipc::config::Keybind { combo, action } in &config.keybinds {
        match (keys::parse_combo(combo), Binding::parse(action)) {
            (Some(keys), Some(action)) => add(combo, keys, Action::Bind(action)),
            _ => tracing::warn!("ignoring key binding {combo} = {action}"),
        }
    }
    if config.general.super_opens_launcher {
        add("Super", vec![keys::SUPER_KEY], Action::Bind(Binding::Shell(ShellAction::ToggleLauncher)));
    }
    (wanted, actions)
}

#[cfg(test)]
mod tests {
    use std::{
        io::{BufRead, BufReader},
        process::{Child, Command, Stdio},
        sync::atomic::{AtomicU32, Ordering},
    };

    use super::*;

    /// A bus of the test's own, gone with it.
    struct Bus(Child, String);

    impl Bus {
        fn new() -> Bus {
            let mut child = Command::new("dbus-daemon")
                .args(["--session", "--nofork", "--nopidfile", "--print-address"])
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .spawn()
                .expect("dbus-daemon");
            let mut address = String::new();
            BufReader::new(child.stdout.take().unwrap()).read_line(&mut address).unwrap();
            Bus(child, address.trim().to_string())
        }

        async fn connect(&self) -> Connection {
            zbus::connection::Builder::address(self.1.as_str()).unwrap().build().await.unwrap()
        }
    }

    impl Drop for Bus {
        fn drop(&mut self) {
            let _ = self.0.kill();
            let _ = self.0.wait();
        }
    }

    /// A screen locker that locks at the `after`th request.
    #[derive(Clone)]
    struct Locker {
        asked: Arc<AtomicU32>,
        after: u32,
    }

    #[zbus::interface(name = "org.freedesktop.ScreenSaver")]
    impl Locker {
        fn lock(&self) {
            self.asked.fetch_add(1, Ordering::SeqCst);
        }

        fn get_active(&self) -> bool {
            self.asked.load(Ordering::SeqCst) >= self.after
        }
    }

    struct Fixture {
        app: Shared,
        kwin: Connection,
        asked: Arc<AtomicU32>,
        bus: Bus,
    }

    async fn fixture(name: &str, after: u32) -> Fixture {
        let bus = Bus::new();
        let kwin = bus.connect().await;
        let locker = Locker { asked: Arc::default(), after };
        let asked = locker.asked.clone();
        kwin.object_server().at("/ScreenSaver", locker).await.unwrap();
        kwin.request_name(crate::kwin::SAVER).await.unwrap();
        kwin.request_name("org.kde.KWin").await.unwrap();
        let mut app = App::new(bus.connect().await, "/nonexistent".into(), Config::default());
        let marker = std::env::temp_dir().join(format!("forge-kwin-{name}-{}", std::process::id()));
        let _ = std::fs::remove_file(&marker);
        Arc::get_mut(&mut app).unwrap().marker = marker;
        Fixture { app, kwin, asked, bus }
    }

    fn run(test: impl Future<Output = ()>) {
        tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap().block_on(test)
    }

    #[test]
    fn a_new_kwin_is_asked_until_it_locks() {
        run(async {
            let f = fixture("retry", 3).await;
            f.app.relock(Duration::from_secs(8)).await.unwrap();
            assert_eq!(f.asked.load(Ordering::SeqCst), 3);
            assert!(f.app.lock().locked && f.app.marker.exists());
            f.app.set_locked(false);
            assert!(!f.app.marker.exists() && !f.app.was_locked());
        });
    }

    #[test]
    fn a_kwin_that_never_locks_is_an_error() {
        run(async {
            let f = fixture("never", u32::MAX).await;
            assert!(f.app.relock(Duration::from_millis(300)).await.is_err());
            // Still counted as locked, for the next try.
            assert!(f.app.was_locked());
            f.app.set_locked(false);
        });
    }

    #[test]
    fn what_we_remember_is_not_proof() {
        run(async {
            let f = fixture("stale", 1).await;
            f.app.set_locked(true);
            f.app.idled(Stage::Lock).await;
            assert_eq!(f.asked.load(Ordering::SeqCst), 1);
            f.app.set_locked(false);
        });
    }

    #[test]
    fn only_kwin_says_when_the_lock_changed() {
        run(async {
            let f = fixture("sender", 0).await;
            let other = f.bus.connect().await;
            crate::kwin::lock_changed(&f.app, other.unique_name().unwrap()).await;
            assert!(!f.app.lock().locked);
            crate::kwin::lock_changed(&f.app, f.kwin.unique_name().unwrap()).await;
            assert!(f.app.lock().locked);
            f.app.set_locked(false);
        });
    }

    #[test]
    fn a_locked_screen_refuses_the_desktop() {
        run(async {
            use forge_ipc::Request as R;
            let f = fixture("refuse", 0).await;
            // By the locker's word alone: we haven't heard yet.
            let refused = [
                R::Screenshot { path: None, region: None, window: None },
                R::Launch { command: "true".into() },
                R::CloseWindow { window: None },
                R::SwitchWorkspace { workspace: 2 },
                R::Quit,
            ];
            for request in refused {
                let answer = f.app.request(request.clone()).await;
                assert_eq!(answer.err().as_deref(), Some("the screen is locked"), "{request:?}");
            }
            assert!(f.app.request(R::CompState).await.is_ok());
        });
    }

    #[test]
    fn default_bindings_are_all_registered() {
        let c = Config::default();
        let (wanted, actions) = bindings(&c);
        for kb in &c.keybinds {
            assert!(wanted.contains_key(&kb.combo), "{}", kb.combo);
        }
        assert!(wanted.contains_key("Super") && wanted.contains_key("XF86AudioMute"));
        assert_eq!(wanted.len(), actions.len());
    }
}
