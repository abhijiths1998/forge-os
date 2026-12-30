//! `hearth-comp --greeter`: the login screen. greetd runs it as the
//! unprivileged `greeter` user and it talks greetd's IPC over GREETD_SOCK.
//!
//! It is the compositor with nearly everything left off. There is no Wayland
//! socket and no IPC socket, so no program can connect: no clipboard, no
//! screen capture, no virtual keyboard. No XWayland, no key bindings (the
//! screen is the lock screen's, permanently "locked"), no program is started
//! but this one's own session (by greetd) and systemctl for the three power
//! buttons, and no config of the greeter user's is read.

pub mod greetd;
pub mod people;
pub mod prefs;
#[cfg(test)]
mod tests;

use std::{
    sync::atomic::{AtomicBool, Ordering},
    io::Write,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

use smithay::{
    input::keyboard::Keysym,
    reexports::{
        calloop::{
            EventLoop,
            channel::{Event as ChannelEvent, Sender, channel},
            timer::{TimeoutAction, Timer},
        },
        wayland_server::Display,
    },
};
use zeroize::Zeroizing;

use crate::{
    lockview::{Hit, OTHER},
    state::Forge,
    theme::Theme,
};
use greetd::{Flow, GONE, Link, Reply, Step};
use people::{Person, Session};

/// The screens go dark after this long without input.
const SCREEN_OFF_SECS: u32 = 300;
/// A login screen that has shown nothing by then has failed to come up.
const UP_WITHIN: Duration = Duration::from_secs(45);
/// How long "the login service is gone" stays before giving up to greetd.
const GIVE_UP: Duration = Duration::from_secs(15);
/// Restart and shut down ask once; the second press counts this long.
const CONFIRM_FOR: Duration = Duration::from_secs(5);
/// Set once a frame is on a screen, or there is no screen to put one on.
static SHOWN: AtomicBool = AtomicBool::new(false);

/// The login screen ends itself if it has shown nothing by then, whatever it
/// hangs on: greetd and forge-login's watchdog take it from there. A thread of
/// its own, started before anything that can hang.
fn deadline(after: Duration) {
    let _ = std::thread::Builder::new().name("deadline".into()).spawn(move || {
        std::thread::sleep(after);
        if !SHOWN.load(Ordering::Relaxed) {
            eprintln!("the login screen showed nothing in {} s: giving up", after.as_secs());
            // SAFETY: ends the process; no handler can hang it.
            unsafe { libc::_exit(1) };
        }
    });
}

/// The row's last place: a name not listed (homed and network accounts that
/// the system does not enumerate).
fn other() -> Person {
    Person { uid: u32::MAX, user: String::new(), name: OTHER.into() }
}

/// What can be an account's name.
fn account_name(text: &str) -> bool {
    !text.is_empty() && text.len() <= 64 && !text.starts_with('-') && !text.chars().any(|c| c.is_control() || c.is_whitespace() || c == ':' || c == '/')
}

/// The highlight's glide.
pub const GLIDE: Duration = Duration::from_millis(320);

/// What the field asks "Other user" first.
const NAME: &str = "User name";

const POWER: [(&str, &str); 3] = [("Sleep", "suspend"), ("Restart", "reboot"), ("Shut down", "poweroff")];

/// A highlight on its way between two choices, by their index.
#[derive(Clone, Copy, Default)]
pub struct Glide {
    from: f64,
    to: f64,
    since: Option<Instant>,
}

impl Glide {
    fn at_rest(to: usize) -> Glide {
        Glide { from: to as f64, to: to as f64, since: None }
    }

    /// Ease out, as cubic-bezier(.22, 1, .36, 1) nearly does.
    pub fn at(&self, now: Instant, speed: f64) -> f64 {
        let Some(since) = self.since.filter(|_| speed > 0.0) else { return self.to };
        let t = (now.duration_since(since).as_secs_f64() * speed / GLIDE.as_secs_f64()).min(1.0);
        self.from + (self.to - self.from) * (1.0 - (1.0 - t).powi(5))
    }

    pub fn moving(&self, now: Instant, speed: f64) -> bool {
        speed > 0.0 && self.since.is_some_and(|t| now.duration_since(t).as_secs_f64() * speed < GLIDE.as_secs_f64())
    }

    fn go(&mut self, to: usize, now: Instant, speed: f64) {
        *self = Glide { from: self.at(now, speed), to: to as f64, since: Some(now) };
    }
}

pub struct Greeter {
    /// "/", or a test rig's own tree.
    pub root: PathBuf,
    pub people: Vec<Person>,
    pub person: usize,
    pub sessions: Vec<Session>,
    pub session: usize,
    pub person_glide: Glide,
    pub session_glide: Glide,
    /// Where the keyboard is, other than the password field.
    pub focus: Option<Hit>,
    flow: Flow,
    link: Option<Link>,
    socket: PathBuf,
    replies: Sender<Reply>,
    /// What PAM is asking, and whether the answer is secret.
    pub prompt: Option<(String, bool)>,
    /// PAM's words, or what went wrong.
    pub said: Option<String>,
    confirm: Option<(usize, Instant)>,
    /// The keyboard where a person has none of their own set.
    system_keys: (String, String, String),
    /// Drawing is done by the processor: the plain look.
    pub software: bool,
    /// A frame has reached a screen and greetd answered the socket.
    up: bool,
    failed: bool,
    /// Logged in: greetd starts the session as this goes.
    pub done: bool,
    /// The name typed for "Other user".
    pub named: Option<String>,
}

/// The system's keyboard: localectl's two files.
pub fn system_keyboard(x11: &str, vconsole: &str) -> (String, String, String) {
    let option = |name: &str| {
        x11.lines().find_map(|l| {
            let rest = l.trim().strip_prefix("Option")?.trim_start().strip_prefix(&format!("\"{name}\""))?;
            Some(rest.trim().trim_matches('"').to_string())
        })
    };
    let var = |name: &str| {
        vconsole.lines().find_map(|l| Some(l.trim().strip_prefix(name)?.strip_prefix('=')?.trim_matches(['"', '\'']).to_string()))
    };
    let from_console = || {
        var("XKBLAYOUT").or_else(|| {
            // A console keymap that is also an XKB layout ("de-latin1": de).
            let map = var("KEYMAP")?;
            let short = map.split(['-', '_']).next()?;
            (short.len() == 2).then(|| if short == "uk" { "gb".to_string() } else { short.to_string() })
        })
    };
    (
        option("XkbLayout").or_else(from_console).filter(|l| !l.is_empty()).unwrap_or_else(|| "us".into()),
        option("XkbVariant").or_else(|| var("XKBVARIANT")).unwrap_or_default(),
        option("XkbOptions").or_else(|| var("XKBOPTIONS")).unwrap_or_default(),
    )
}

fn root() -> PathBuf {
    #[cfg(feature = "fake-auth")]
    if let Some(root) = std::env::var_os("FORGE_GREETER_ROOT") {
        return root.into();
    }
    "/".into()
}

/// Where the greeter keeps what it remembers and says it came up.
fn own_state(root: &Path, name: &str) -> PathBuf {
    root.join(prefs::STATE).join("greeter").join(name)
}

impl Greeter {
    fn who(&self) -> Option<&Person> {
        self.people.get(self.person)
    }

    /// The account to log in to: none while "Other user" has no name yet.
    fn account(&self) -> Option<String> {
        let p = self.who()?;
        if p.user.is_empty() { self.named.clone() } else { Some(p.user.clone()) }
    }

    /// "Other user" is chosen and the field takes the name.
    pub fn naming(&self) -> bool {
        self.who().is_some_and(|p| p.user.is_empty()) && self.named.is_none()
    }

    /// Back to the question "which account", if it was answered.
    fn forget_name(&mut self) -> bool {
        let was = self.named.take().is_some();
        if let Some(p) = self.people.iter_mut().find(|p| p.user.is_empty()) {
            p.name = OTHER.into();
        }
        was
    }

    pub fn busy(&self) -> bool {
        !self.flow.ready()
    }

    /// The button's label: the second press is asked for by name.
    pub fn power_labels(&self) -> [String; 3] {
        std::array::from_fn(|i| {
            let asked = self.confirm.is_some_and(|(c, at)| c == i && at.elapsed() < CONFIRM_FOR);
            if asked { format!("{}?", POWER[i].0) } else { POWER[i].0.to_string() }
        })
    }

    pub fn confirm_line(&self) -> Option<String> {
        let (i, at) = self.confirm?;
        (at.elapsed() < CONFIRM_FOR).then(|| format!("Press {} again to do it", POWER[i].0))
    }

    /// The places Tab goes round.
    fn zones(&self) -> Vec<Option<Hit>> {
        let mut out = Vec::new();
        if self.people.len() > 1 {
            out.push(Some(Hit::Person(self.person)));
        }
        out.push(None);
        if self.sessions.len() > 1 {
            out.push(Some(Hit::Session(self.session)));
        }
        out.push(Some(Hit::Power(match self.focus {
            Some(Hit::Power(i)) => i,
            _ => 0,
        })));
        out
    }

    fn next_zone(&mut self, back: bool) {
        let zones = self.zones();
        // Which place, not which choice in it.
        let kind = |h: &Option<Hit>| h.map(|h| std::mem::discriminant(&h));
        let at = zones.iter().position(|z| kind(z) == kind(&self.focus)).unwrap_or(0);
        let next = if back { at + zones.len() - 1 } else { at + 1 } % zones.len();
        self.focus = zones[next];
    }
}

/// `hearth-comp --greeter`.
pub fn main(nested: bool) -> Result<(), Box<dyn std::error::Error>> {
    let socket: PathBuf = std::env::var_os("GREETD_SOCK").ok_or("GREETD_SOCK is not set: greetd starts the greeter")?.into();
    let root = root();
    // Passwords pass through: no core dumps, nobody attaches.
    // SAFETY: a setting of this process.
    unsafe { libc::prctl(libc::PR_SET_DUMPABLE, 0) };
    // Nothing of the greeter account's is read, and nothing is written there.
    // SAFETY: single-threaded here.
    unsafe {
        for name in ["HOME", "XDG_CONFIG_HOME", "XDG_STATE_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"] {
            std::env::set_var(name, "/nonexistent");
        }
        std::env::set_var("FORGE_CONFIG", "/nonexistent/forge.toml");
    }
    // Before the accounts, the graphics and the loading of anyone's look.
    if !nested {
        deadline(UP_WITHIN);
    }
    let people = if root == Path::new("/") {
        people::system()
    } else {
        people::from_passwd(&std::fs::read_to_string(root.join("etc/passwd")).unwrap_or_default())
    };

    let mut event_loop: EventLoop<'static, Forge> = EventLoop::try_new()?;
    let display: Display<Forge> = Display::new()?;
    let mut state = Forge::new_greeter(&mut event_loop, display, nested);
    crate::crash::quit_on_signals(&state)?;
    if nested {
        crate::winit::run(&mut event_loop, &mut state)?;
    } else {
        crate::udev::run(&mut event_loop, &mut state)?;
    }
    start(&mut state, root, socket, people)?;
    state.start_idle_timer();
    crate::watchdog::start(&event_loop)?;
    event_loop.run(None, &mut state, |state| {
        state.winit_maybe_render();
        state.udev_maybe_render();
        state.ipc_flush();
        let _ = state.display_handle.flush_clients();
    })?;
    if state.greeter.as_ref().is_some_and(|g| g.failed) {
        return Err("the login screen gave up".into());
    }
    Ok(())
}

pub fn start(state: &mut Forge, root: PathBuf, socket: PathBuf, mut people: Vec<Person>) -> Result<(), Box<dyn std::error::Error>> {
    let config = &mut state.config;
    config.idle.lock_after_secs = 0;
    config.idle.suspend_after_secs = 0;
    config.idle.screen_off_after_secs = SCREEN_OFF_SECS;
    config.power.battery_idle.lock_after_secs = 0;
    config.power.battery_idle.suspend_after_secs = 0;
    config.power.battery_idle.screen_off_after_secs = SCREEN_OFF_SECS;
    // logind acts on the lid and the power key itself: nobody here inhibits it.
    for choice in [&mut config.power.lid_plugged, &mut config.power.lid_battery, &mut config.power.lid_external_screen, &mut config.power.power_button] {
        *choice = forge_ipc::config::PowerChoice::Nothing;
    }

    let (replies, rx) = channel::<Reply>();
    state.loop_handle.insert_source(rx, |event, _, state| {
        if let ChannelEvent::Msg(reply) = event {
            state.greeter_reply(reply);
        }
    })
    .map_err(|e| e.to_string())?;

    let sessions = people::sessions(&root);
    if sessions.is_empty() {
        return Err("no session to log in to".into());
    }
    let last = std::fs::read_to_string(own_state(&root, "last")).unwrap_or_default();
    let mut last = last.lines();
    let who = last.next().filter(|u| account_name(u));
    let listed = who.and_then(|u| people.iter().position(|p| p.user == u));
    let session = last.next().and_then(|s| sessions.iter().position(|x| x.id == s)).unwrap_or(0);
    let read = |p: &str| std::fs::read_to_string(root.join(p)).unwrap_or_default();
    let system_keys = system_keyboard(&read("etc/X11/xorg.conf.d/00-keyboard.conf"), &read("etc/vconsole.conf"));
    people.push(other());
    // Someone who is not listed logged in last: not to be typed every time.
    let named = who.filter(|_| listed.is_none()).map(str::to_string);
    let person = listed.unwrap_or(if named.is_some() { people.len() - 1 } else { 0 });
    if let (Some(name), Some(p)) = (&named, people.last_mut()) {
        p.name = name.chars().take(40).collect();
    }

    let replies_for_link = replies.clone();
    let link = Link::start(socket.clone(), move |r| drop(replies_for_link.send(r)));
    if let Err(e) = &link {
        tracing::warn!("greetd: {e}");
    }
    let gone = link.is_err();
    state.greeter = Some(Box::new(Greeter {
        root,
        people,
        person,
        sessions,
        session,
        person_glide: Glide::at_rest(person),
        session_glide: Glide::at_rest(session),
        focus: None,
        flow: Flow::default(),
        link: link.ok(),
        socket,
        replies,
        prompt: None,
        said: gone.then(|| GONE.to_string()),
        confirm: None,
        system_keys,
        software: false,
        up: false,
        failed: false,
        done: false,
        named,
    }));
    if let Some(udev) = state.udev.as_ref() {
        let software = udev.software();
        if let Some(g) = state.greeter.as_mut() {
            g.software = software;
        }
    }
    state.lock_screen();
    state.greeter_show_person();
    if gone {
        state.greeter_give_up_in(GIVE_UP);
    }
    // With no screen connected there is nothing to fail at.
    if state.udev.as_ref().is_some_and(|u| !u.has_connected_screen()) {
        SHOWN.store(true, Ordering::Relaxed);
    }
    Ok(())
}

impl Forge {
    fn greeter_fail(&mut self) {
        if let Some(g) = self.greeter.as_mut() {
            g.failed = true;
        }
        self.quit();
    }

    fn greeter_give_up_in(&mut self, wait: Duration) {
        let _ = self.loop_handle.insert_source(Timer::from_duration(wait), |_, _, state| {
            if state.greeter.as_ref().is_some_and(|g| g.said.as_deref() == Some(GONE)) {
                state.greeter_fail();
            }
            TimeoutAction::Drop
        });
    }

    /// A frame is on a screen: the start counts as having worked
    /// (forge-login's watchdog looks for this file).
    pub fn greeter_frame_shown(&mut self) {
        let Some(g) = self.greeter.as_mut().filter(|g| !g.up && g.link.is_some()) else { return };
        g.up = true;
        SHOWN.store(true, Ordering::Relaxed);
        let path = own_state(&g.root, "up");
        if let Err(e) = std::fs::File::create(&path).and_then(|f| f.sync_all()) {
            tracing::warn!("{}: {e}", path.display());
        }
        tracing::info!("the login screen is up");
    }

    /// The chosen person's wallpaper, theme, keyboard and scales.
    pub fn greeter_show_person(&mut self) {
        let Some(g) = self.greeter.as_ref() else { return };
        let (software, keys) = (g.software, g.system_keys.clone());
        let uid = g.who().map(|p| p.uid);
        let look = g.who().map(|p| prefs::load(&g.root, p.uid, &p.user)).unwrap_or_default();

        let mut theme = Theme::from_json(&look.theme);
        if software {
            theme.animations = 0.0;
        }
        self.theme.base = theme;
        // The picture as the greeter's own file: what the compositor loads is
        // what was checked and encoded again.
        let mut path = String::new();
        if let (Some(uid), Some(picture), Some(dir)) = (uid, &look.picture, std::env::var_os("XDG_RUNTIME_DIR")) {
            let file = PathBuf::from(dir).join(format!("forge-greeter-{uid}.jpg"));
            let written = std::fs::File::create(&file).map(std::io::BufWriter::new).and_then(|mut out| {
                image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 92).encode_image(picture).map_err(std::io::Error::other)?;
                out.flush()
            });
            match written {
                Ok(()) => path = file.display().to_string(),
                Err(e) => tracing::warn!("{}: {e}", file.display()),
            }
        }
        self.config.appearance.wallpaper = path.clone();
        self.config.effects.look = look.look;
        self.config.panel.clock_24h = look.clock24;
        if let Some(g) = self.greeter.as_mut() {
            g.prompt = g.naming().then(|| (NAME.to_string(), false));
        }
        match look.layout {
            Some(layout) => {
                self.config.input.keyboard_layout = layout;
                self.config.input.keyboard_variant = look.variant;
                self.config.input.keyboard_options = look.options;
            }
            None => (self.config.input.keyboard_layout, self.config.input.keyboard_variant, self.config.input.keyboard_options) = keys,
        }
        self.apply_input_config();
        self.config.outputs = self
            .space
            .outputs()
            .map(|o| {
                let name = o.name();
                let scale = look.scales.iter().find(|s| s.0 == name).map(|s| s.1);
                // A test rig sets its own scale.
                let scale = scale.unwrap_or_else(|| if self.nested { o.current_scale().fractional_scale() } else { 1.0 });
                forge_ipc::config::OutputConfig { name, scale: Some(scale), ..Default::default() }
            })
            .collect();
        self.apply_output_configs();
        self.apply_theme_overrides();
        self.wallpaper.set_path(&path);
        self.request_redraw_all();
    }

    fn greeter_choose_person(&mut self, to: usize) {
        let speed = self.theme.theme.animations as f64;
        let Some(g) = self.greeter.as_mut() else { return };
        if to >= g.people.len() || to == g.person || g.busy() {
            return;
        }
        // A question PAM asked was about the one before.
        if g.flow.asking() {
            let steps = g.flow.cancel();
            self.greeter_steps(steps);
        }
        let Some(g) = self.greeter.as_mut() else { return };
        g.forget_name();
        g.person = to;
        g.person_glide.go(to, Instant::now(), speed);
        g.prompt = None;
        g.said = None;
        self.lock.entry.reset();
        self.greeter_show_person();
    }

    fn greeter_choose_session(&mut self, to: usize) {
        let speed = self.theme.theme.animations as f64;
        let Some(g) = self.greeter.as_mut() else { return };
        if to < g.sessions.len() {
            g.session = to;
            g.session_glide.go(to, Instant::now(), speed);
            self.request_redraw_all();
        }
    }

    fn greeter_submit(&mut self) {
        let Some(g) = self.greeter.as_mut() else { return };
        if g.busy() || self.lock.entry.checking {
            return;
        }
        if g.naming() {
            let name = self.lock.entry.visible().trim().to_string();
            if account_name(&name) {
                g.named = Some(name.clone());
                if let Some(p) = g.people.get_mut(g.person) {
                    p.name = name.chars().take(40).collect();
                }
                g.prompt = None;
                g.said = None;
                self.lock.entry.reset();
                self.request_redraw_all();
            }
            return;
        }
        let Some(user) = g.account() else { return };
        let Some(session) = g.sessions.get(g.session) else { return };
        let env = session.env();
        let me = std::env::current_exe().ok().filter(|p| p.is_absolute()).unwrap_or_else(|| "/usr/bin/hearth-comp".into());
        let cmd = vec![me.display().to_string(), "--run-session".into(), session.id.clone()];
        if g.link.is_none() {
            let replies = g.replies.clone();
            g.link = Link::start(g.socket.clone(), move |r| drop(replies.send(r))).ok();
            if g.link.is_none() {
                g.said = Some(GONE.into());
                self.greeter_give_up_in(GIVE_UP);
                return;
            }
        }
        g.said = None;
        let typed: Zeroizing<String> = self.lock.entry.take();
        let steps = g.flow.submit(&user, typed, cmd, env);
        self.greeter_steps(steps);
    }

    pub fn greeter_reply(&mut self, reply: Reply) {
        let Some(g) = self.greeter.as_mut() else { return };
        let steps = g.flow.reply(reply);
        self.greeter_steps(steps);
    }

    fn greeter_steps(&mut self, steps: Vec<Step>) {
        for step in steps {
            let Some(g) = self.greeter.as_mut() else { return };
            match step {
                Step::Send(request) => {
                    if !g.link.as_ref().is_some_and(|l| l.send(request)) {
                        g.link = None;
                        let steps = g.flow.reply(Reply::Gone);
                        self.greeter_steps(steps);
                    }
                }
                Step::Ask { prompt, secret } => {
                    let prompt: String = prompt.chars().filter(|c| !c.is_control()).take(120).collect();
                    // What PAM said just before stays: it says what the
                    // question is for (a password that has run out).
                    g.prompt = Some((prompt.trim().trim_end_matches(':').to_string(), secret));
                    g.focus = None;
                    self.lock.entry.reset();
                }
                Step::Say(text) => {
                    g.said = Some(text.chars().map(|c| if c.is_control() { ' ' } else { c }).take(160).collect());
                }
                Step::Refused(outcome) => {
                    g.prompt = None;
                    g.said = None;
                    self.lock.entry.refused(outcome, Instant::now());
                }
                Step::Failed(why) => {
                    g.prompt = None;
                    g.said = Some(why.into());
                    self.lock.entry.reset();
                    if why == GONE {
                        self.greeter_give_up_in(GIVE_UP);
                    }
                }
                Step::Done => {
                    g.done = true;
                    if let (Some(user), Some(s)) = (g.account(), g.sessions.get(g.session)) {
                        let _ = std::fs::write(own_state(&g.root, "last"), format!("{user}\n{}\n", s.id));
                    }
                    // The watchdog's word that this start led to a login.
                    let logged = own_state(&g.root, "logged");
                    if let Err(e) = std::fs::File::create(&logged).and_then(|f| f.sync_all()) {
                        tracing::warn!("{}: {e}", logged.display());
                    }
                    tracing::info!("logged in; the session starts as the greeter goes");
                    self.quit();
                }
            }
        }
        self.request_redraw_all();
    }

    fn greeter_power(&mut self, i: usize) {
        let Some(g) = self.greeter.as_mut() else { return };
        let Some(&(label, verb)) = POWER.get(i) else { return };
        let confirmed = g.confirm.is_some_and(|(c, at)| c == i && at.elapsed() < CONFIRM_FOR);
        if i > 0 && !confirmed {
            g.confirm = Some((i, Instant::now()));
            let _ = self.loop_handle.insert_source(Timer::from_duration(CONFIRM_FOR), |_, _, state| {
                state.request_redraw_all();
                TimeoutAction::Drop
            });
            self.request_redraw_all();
            return;
        }
        g.confirm = None;
        // A test rig never touches the computer it runs on.
        if self.nested || g.root != Path::new("/") {
            tracing::info!("would run systemctl {verb}");
            return;
        }
        let (tx, rx) = channel::<bool>();
        let _ = self.loop_handle.insert_source(rx, move |event, _, state| {
            if let (ChannelEvent::Msg(false), Some(g)) = (event, state.greeter.as_mut()) {
                g.said = Some(format!("Couldn't {}", label.to_lowercase()));
                state.request_redraw_all();
            }
        });
        let _ = std::thread::Builder::new().name("power".into()).spawn(move || {
            let done = std::process::Command::new("/usr/bin/systemctl").args(["--no-ask-password", verb]).status();
            let _ = tx.send(done.is_ok_and(|s| s.success()));
        });
    }

    /// A key on the login screen (input.rs brings them by way of `lock_key`).
    pub fn greeter_key(&mut self, sym: Keysym, ch: Option<char>) {
        let random = crate::lock::random_byte();
        self.lock.entry.read();
        let Some(g) = self.greeter.as_mut() else { return };
        let enter = matches!(sym, Keysym::Return | Keysym::KP_Enter);
        let step: Option<isize> = match sym {
            Keysym::Left => Some(-1),
            Keysym::Right => Some(1),
            _ => None,
        };
        let moved = |at: usize, by: isize, len: usize| (at as isize + by).rem_euclid(len.max(1) as isize) as usize;
        match (sym, g.focus) {
            (Keysym::Tab | Keysym::Down, _) => g.next_zone(false),
            (Keysym::ISO_Left_Tab | Keysym::Up, _) => g.next_zone(true),
            (Keysym::Escape, focus) => {
                if g.confirm.take().is_none() {
                    if focus.is_some() {
                        g.focus = None;
                    } else if !self.lock.entry.shapes.is_empty() {
                        self.lock.entry.clear();
                    } else if g.forget_name() {
                        g.prompt = Some((NAME.to_string(), false));
                        g.said = None;
                        let steps = g.flow.cancel();
                        self.greeter_steps(steps);
                    } else {
                        let steps = g.flow.cancel();
                        if !steps.is_empty() {
                            g.prompt = None;
                            self.greeter_steps(steps);
                        }
                    }
                }
            }
            (_, Some(Hit::Power(i))) if enter || sym == Keysym::space => self.greeter_power(i),
            (_, Some(Hit::Power(i))) if step.is_some() => {
                g.focus = Some(Hit::Power(moved(i, step.unwrap_or(0), POWER.len())));
                g.confirm = None;
            }
            (_, Some(Hit::Person(_))) if step.is_some() => {
                let to = moved(g.person, step.unwrap_or(0), g.people.len());
                g.focus = Some(Hit::Person(to));
                self.greeter_choose_person(to);
            }
            (_, Some(Hit::Session(_))) if step.is_some() => {
                let to = moved(g.session, step.unwrap_or(0), g.sessions.len());
                g.focus = Some(Hit::Session(to));
                self.greeter_choose_session(to);
            }
            (_, Some(Hit::Person(_) | Hit::Session(_))) if enter || sym == Keysym::space => g.focus = None,
            (_, None) if enter => self.greeter_submit(),
            (Keysym::BackSpace, _) => {
                g.focus = None;
                self.lock.entry.pop();
            }
            _ => {
                if let Some(c) = ch.filter(|c| !c.is_control()) {
                    g.focus = None;
                    self.lock.entry.push(c, random);
                }
            }
        }
        self.request_redraw_all();
    }

    /// A signal ends the login screen: greetd or the system is stopping it.
    /// The watchdog counts any other end without a login as a failure, since
    /// greetd ends "successfully" when its greeter crashes.
    pub fn greeter_told_to_stop(&self) {
        let Some(g) = self.greeter.as_ref() else { return };
        let stopped = own_state(&g.root, "stopped");
        if let Err(e) = std::fs::File::create(&stopped).and_then(|f| f.sync_all()) {
            tracing::warn!("{}: {e}", stopped.display());
        }
    }

    pub fn greeter_click(&mut self, hit: Hit) {
        self.lock.entry.read();
        if let Some(g) = self.greeter.as_mut() {
            g.focus = None;
        }
        match hit {
            Hit::Go => self.greeter_submit(),
            Hit::Field => {}
            Hit::Person(i) => self.greeter_choose_person(i),
            Hit::Session(i) => self.greeter_choose_session(i),
            Hit::Power(i) => self.greeter_power(i),
        }
        self.request_redraw_all();
    }
}

/// Used by the screen: faillock's refusal and a wrong password look as on the
/// lock screen, then PAM's words, its question, or Caps Lock.
pub fn line(g: &Greeter, entry: &crate::lock::Entry, caps: bool, now: Instant) -> Option<String> {
    entry
        .line(false, now)
        .or_else(|| g.confirm_line())
        .or_else(|| g.said.clone().map(|said| if caps { format!("{said} · Caps Lock is on") } else { said }))
        .or_else(|| g.prompt.as_ref().filter(|p| !p.0.eq_ignore_ascii_case("password") && p.0 != NAME).map(|p| p.0.clone()))
        .or_else(|| caps.then(|| "Caps Lock is on".into()))
}
