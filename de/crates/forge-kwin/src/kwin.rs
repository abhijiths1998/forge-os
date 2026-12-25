//! The session bus side: the org.forgeos.KWin service the script talks to,
//! loading the script, following KWin's restarts, and the signals we act on.

use std::{
    collections::HashMap,
    path::PathBuf,
    time::{Duration, Instant},
};

use forge_ipc::{Config, config::Input};
use futures_util::StreamExt;
use zbus::{Connection, MatchRule, MessageStream, message::Type, zvariant};

use crate::{app::Shared, kwinconf, model::Snapshot};

pub const NAME: &str = "org.forgeos.KWin";
pub const PATH: &str = "/org/forgeos/KWin";
const SCRIPT: &str = include_str!("script.js");
const PLUGIN: &str = "forge-kwin";
/// How long a new KWin has to lock a session that was locked.
const RELOCK: Duration = Duration::from_secs(8);
/// Shorter than D-Bus's 25 s call timeout.
const HOLD: Duration = Duration::from_secs(20);

pub struct Service(pub Shared);

#[zbus::interface(name = "org.forgeos.KWin")]
impl Service {
    fn push(&self, generation: &str, snapshot: &str) {
        if generation != self.0.lock().generation {
            return;
        }
        match serde_json::from_str::<Snapshot>(snapshot) {
            Ok(s) => {
                // Asked on the side, so a command's push isn't held up.
                for uuid in self.0.set_snapshot(s) {
                    let app = self.0.clone();
                    tokio::spawn(async move { query_window(&app, uuid).await });
                }
            }
            Err(e) => tracing::warn!("bad snapshot from the script: {e}"),
        }
    }

    async fn next_command(&self, generation: String) -> String {
        let deadline = tokio::time::Instant::now() + HOLD;
        loop {
            let notified = self.0.notify.notified();
            {
                let mut inner = self.0.lock();
                if generation != inner.generation {
                    return "stale".into();
                }
                if let Some(c) = inner.commands.pop_front() {
                    return c;
                }
            }
            if tokio::time::timeout_at(deadline, notified).await.is_err() {
                return String::new();
            }
        }
    }

    fn done(&self, seq: &str, error: String) {
        let tx = seq.parse().ok().and_then(|seq: u32| self.0.lock().pending.remove(&seq));
        if let Some(tx) = tx {
            let _ = tx.send(error);
        }
    }

    fn hot_corner(&self) {
        if self.0.lock().config.general.hot_corner {
            self.0.emit(forge_ipc::Event::Shell { action: forge_ipc::ShellAction::ToggleShortcutPanel });
        }
    }
}

/// Only X11 windows have a client machine (their WM_CLIENT_MACHINE).
async fn query_window(app: &Shared, uuid: String) {
    let reply = app.conn.call_method(Some("org.kde.KWin"), "/KWin", Some("org.kde.KWin"), "getWindowInfo", &uuid).await;
    let Ok(info) = reply.and_then(|m| m.body().deserialize::<HashMap<String, zvariant::OwnedValue>>()) else { return };
    let x11 = info.get("clientMachine").and_then(|v| <&str>::try_from(v).ok()).is_some_and(|m| !m.is_empty());
    app.set_x11(uuid, x11);
}

fn script_file() -> PathBuf {
    PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").unwrap_or_else(|| "/tmp".into())).join("forge-kwin.js")
}

async fn scripting<B>(conn: &Connection, method: &str, body: &B) -> zbus::Result<zbus::Message>
where
    B: serde::Serialize + zvariant::DynamicType,
{
    conn.call_method(Some("org.kde.KWin"), "/Scripting", Some("org.kde.kwin.Scripting"), method, body).await
}

pub async fn unload_script(conn: &Connection) {
    let _ = scripting(conn, "unloadScript", &PLUGIN).await;
}

async fn load_script(app: &Shared) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    // Any copy left by an earlier run.
    unload_script(&app.conn).await;
    let generation = format!("{}-{}", std::process::id(), std::time::UNIX_EPOCH.elapsed()?.as_nanos());
    {
        let mut inner = app.lock();
        inner.generation = generation.clone();
        inner.ready = false;
        inner.commands.clear();
        inner.pending.clear();
    }
    app.notify.notify_waiters();
    let file = script_file();
    // The layout goes in too, so windows are ruled and tiled from the start.
    let script = SCRIPT.replace("@GEN@", &generation).replace("\"@LAYOUT@\"", &app.layout().to_string());
    std::fs::write(&file, script)?;
    let id: i32 = scripting(&app.conn, "loadScript", &(file.to_string_lossy().as_ref(), PLUGIN)).await?.body().deserialize()?;
    if id < 0 {
        return Err("KWin wouldn't load the script".into());
    }
    scripting(&app.conn, "start", &()).await?;
    for _ in 0..100 {
        if app.lock().ready {
            return Ok(());
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    Err("the script didn't report".into())
}

/// Everything KWin needs from us, once it's on the bus. KWin takes its name
/// before its other services, so the first tries may miss.
pub async fn attach(app: &Shared) {
    // Before anything else: a new KWin starts unlocked unless told otherwise.
    if app.was_locked() {
        if let Err(e) = app.relock(RELOCK).await {
            return give_up(&format!("the session was locked and {e}"));
        }
    } else if let Some(on) = screen_locked(&app.conn).await {
        // The bridge may be what restarted.
        app.set_locked(on);
    }
    for attempt in 1..=50 {
        match load_script(app).await {
            Ok(()) => {
                app.apply_shortcuts().await;
                app.apply_settings().await;
                tracing::info!("attached to KWin");
                return;
            }
            Err(e) if attempt == 50 => tracing::error!("couldn't attach to KWin: {e}"),
            Err(e) => tracing::debug!("KWin not ready: {e}"),
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
    }
}

pub const SAVER: &str = "org.freedesktop.ScreenSaver";

/// Whether the screen is locked, from the locker itself; None if it can't say.
pub async fn screen_locked(conn: &Connection) -> Option<bool> {
    let call = conn.call_method(Some(SAVER), "/ScreenSaver", Some(SAVER), "GetActive", &());
    tokio::time::timeout(Duration::from_secs(1), call).await.ok()?.ok()?.body().deserialize().ok()
}

/// Whether `sender` is KWin: any program on the bus can send a signal that
/// looks like the screen locker's.
async fn from_kwin(conn: &Connection, sender: &str) -> bool {
    let check = async {
        let dbus = zbus::fdo::DBusProxy::new(conn).await.ok()?;
        let owner = dbus.get_name_owner(SAVER.try_into().ok()?).await.ok()?;
        let pid = dbus.get_connection_unix_process_id(sender.try_into().ok()?).await.ok()?;
        let kwin = dbus.get_connection_unix_process_id("org.kde.KWin".try_into().ok()?).await.ok()?;
        Some(owner.as_str() == sender && pid == kwin)
    };
    check.await.unwrap_or(false)
}

/// The locker says its state changed. The signal only says when to ask.
pub async fn lock_changed(app: &Shared, sender: &str) {
    if !from_kwin(&app.conn, sender).await {
        tracing::warn!("ignoring a lock signal from {sender}: it isn't KWin");
        return;
    }
    let Some(on) = screen_locked(&app.conn).await else { return };
    // A KWin being locked again says "unlocked" until it has been.
    if on || !app.lock().relocking {
        app.set_locked(on);
    }
}

/// KWin went away: nothing to show until it's back.
pub fn detach(app: &Shared) {
    {
        let mut inner = app.lock();
        inner.ready = false;
        inner.generation.clear();
        inner.commands.clear();
        inner.pending.clear();
        inner.snapshot = Snapshot::default();
    }
    app.notify.notify_waiters();
    app.flush();
}

pub async fn reconfigure(conn: &Connection, config: &Config) -> zbus::Result<()> {
    conn.call_method(Some("org.kde.KWin"), "/KWin", Some("org.kde.KWin"), "reconfigure", &()).await?;
    for effect in kwinconf::EFFECTS {
        let method = if kwinconf::effect_enabled(config, effect) { "loadEffect" } else { "unloadEffect" };
        conn.call_method(Some("org.kde.KWin"), "/Effects", Some("org.kde.kwin.Effects"), method, &effect).await?;
    }
    // KWin watches these two files through KConfig's change signals.
    conn.emit_signal(None::<&str>, "/Layouts", "org.kde.keyboard", "reloadConfig", &()).await?;
    let changed: HashMap<&str, Vec<&[u8]>> =
        [("Keyboard", vec![&b"RepeatRate"[..], b"RepeatDelay", b"NumLock"])].into();
    conn.emit_signal(None::<&str>, "/kcminputrc", "org.kde.kconfig.notify", "ConfigChanged", &changed).await
}

const DEVICES: &str = "/org/kde/KWin/InputDevice";

/// Touchpad and mouse settings, device by device (KWin remembers them). A
/// property a device doesn't have is just skipped.
pub async fn apply_devices(conn: &Connection, input: &Input) {
    let Ok(manager) = zbus::Proxy::new(conn, "org.kde.KWin", DEVICES, "org.kde.KWin.InputDeviceManager").await else { return };
    let Ok(names) = manager.get_property::<Vec<String>>("devicesSysNames").await else { return };
    for name in names {
        let path = format!("{DEVICES}/{name}");
        let Ok(device) = zbus::Proxy::new(conn, "org.kde.KWin", path, "org.kde.KWin.InputDevice").await else { continue };
        let flags = [
            ("naturalScroll", input.natural_scroll),
            ("tapToClick", input.tap_to_click),
            ("disableWhileTyping", input.disable_while_typing),
        ];
        for (property, value) in flags {
            if let Err(e) = device.set_property(property, value).await {
                tracing::debug!("{name} {property}: {e}");
            }
        }
        if let Err(e) = device.set_property("pointerAcceleration", input.pointer_accel).await {
            tracing::debug!("{name} pointerAcceleration: {e}");
        }
    }
}

async fn signals(conn: &Connection, interface: &'static str, member: &'static str) -> zbus::Result<MessageStream> {
    let rule = MatchRule::builder().msg_type(Type::Signal).interface(interface)?.member(member)?.build();
    MessageStream::for_match_rule(rule, conn, None).await
}

/// Notes KWin going away at `now`; true at the fifth time within two minutes.
fn crash_loop(losses: &mut Vec<Instant>, now: Instant) -> bool {
    losses.retain(|t| now.duration_since(*t) < Duration::from_secs(120));
    losses.push(now);
    losses.len() >= 5
}

/// Ends the session (back to the login screen) through the session script.
pub fn give_up(why: &str) {
    tracing::error!("{why}: ending the session");
    if let Some(pid) = std::env::var("FORGE_SESSION_PID").ok().and_then(|p| p.parse::<i32>().ok())
        && pid > 1
    {
        // SAFETY: a plain signal to the session script that started us.
        unsafe { libc::kill(pid, libc::SIGUSR1) };
    }
}

/// Runs until the bus goes away.
pub async fn watch(app: Shared) -> zbus::Result<()> {
    let conn = app.conn.clone();
    let dbus = zbus::fdo::DBusProxy::new(&conn).await?;
    let mut owner = dbus.receive_name_owner_changed_with_args(&[(0, "org.kde.KWin")]).await?;
    let mut pressed = signals(&conn, "org.kde.kglobalaccel.Component", "globalShortcutPressed").await?;
    let mut locked = signals(&conn, "org.freedesktop.ScreenSaver", "ActiveChanged").await?;
    let mut added = signals(&conn, "org.kde.KWin.InputDeviceManager", "deviceAdded").await?;

    let mut attaching = None;
    // For the crash loop guard: when KWin went away, and the wait for it.
    let mut losses: Vec<Instant> = Vec::new();
    let mut missing: Option<tokio::task::JoinHandle<()>> = None;
    if dbus.name_has_owner("org.kde.KWin".try_into()?).await? {
        let app = app.clone();
        attaching = Some(tokio::spawn(async move { attach(&app).await }));
    }
    loop {
        tokio::select! {
            Some(change) = owner.next() => {
                let Ok(args) = change.args() else { continue };
                if let Some(a) = attaching.take() {
                    a.abort();
                }
                if let Some(m) = missing.take() {
                    m.abort();
                }
                if args.new_owner().is_some() {
                    let app = app.clone();
                    attaching = Some(tokio::spawn(async move { attach(&app).await }));
                } else {
                    tracing::warn!("KWin went away");
                    detach(&app);
                    if crash_loop(&mut losses, Instant::now()) {
                        give_up("KWin keeps crashing");
                    } else {
                        missing = Some(tokio::spawn(async {
                            tokio::time::sleep(Duration::from_secs(30)).await;
                            give_up("KWin didn't come back");
                        }));
                    }
                }
            }
            Some(Ok(msg)) = pressed.next() => {
                if let Ok((component, name, _)) = msg.body().deserialize::<(String, String, i64)>()
                    && component == crate::shortcuts::COMPONENT
                {
                    let app = app.clone();
                    tokio::spawn(async move { app.shortcut(&name).await });
                }
            }
            Some(Ok(msg)) = locked.next() => {
                if let Some(sender) = msg.header().sender() {
                    lock_changed(&app, sender.as_str()).await;
                }
            }
            Some(_) = added.next() => {
                let input = app.lock().config.input.clone();
                apply_devices(&conn, &input).await;
            }
            else => return Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn five_losses_in_two_minutes_is_a_loop() {
        let mut losses = Vec::new();
        let start = Instant::now();
        let at = |s| start + Duration::from_secs(s);
        assert!([0, 10, 20, 30].into_iter().all(|s| !crash_loop(&mut losses, at(s))));
        assert!(crash_loop(&mut losses, at(40)));
        // Far apart, they're just crashes.
        assert!(!crash_loop(&mut losses, at(500)));
    }
}
