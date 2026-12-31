//! org.freedesktop.Notifications (spec 1.2) and the notification history.

use std::{collections::BTreeMap, collections::HashMap, path::{Path, PathBuf}, sync::Arc, sync::atomic::Ordering};

use forge_ipc::{Event, Notification, NotificationAction};
use zbus::{
    interface,
    message::Header,
    zvariant::{Array, OwnedValue, Structure},
};

use crate::{
    focus::{self, Origin},
    picture,
    sounds::{self, Pcm},
    state::{Ctx, Hub},
    util::{now_ms, runtime_forge_dir},
};

pub const PATH: &str = "/org/freedesktop/Notifications";
pub const NAME: &str = "org.freedesktop.Notifications";
const HISTORY_CAP: usize = 100;
/// The longest image data looked at (`picture` checks it against its size).
const MAX_DATA: usize = 16 << 20;

// NotificationClosed reasons.
pub const DISMISSED: u32 = 2;
pub const CLOSED: u32 = 3;

/// How many senders are remembered.
const OWNERS_CAP: usize = 500;

/// Who sent a notification.
#[derive(Clone)]
pub struct Owner {
    /// The sandboxed app; `None`: a program of the user's own.
    app: Option<String>,
    /// Its bus connection, the only one told what becomes of it.
    sender: String,
}

pub type Owners = BTreeMap<u32, Owner>;

/// What shows notifications for apps that ask the portal to: it calls us for
/// them, and says whom for in `desktop-entry`.
const PORTAL_BACKEND: &str = "/usr/lib/xdg-desktop-portal-gtk";

async fn pid_of(bus: &zbus::Connection, sender: &str) -> Option<u32> {
    let dbus = "org.freedesktop.DBus";
    let reply = bus.call_method(Some(dbus), "/org/freedesktop/DBus", Some(dbus), "GetConnectionUnixProcessID", &sender).await.ok()?;
    reply.body().deserialize().ok()
}

async fn from_portal(bus: &zbus::Connection, sender: &str) -> bool {
    let Some(pid) = pid_of(bus, sender).await else { return false };
    // An upgrade leaves the running one at a path marked as gone.
    std::fs::read_link(format!("/proc/{pid}/exe"))
        .is_ok_and(|p| p.to_string_lossy().trim_end_matches(" (deleted)") == PORTAL_BACKEND)
}

/// The box the portal's backend is speaking for, if `entry` is one: an id only
/// Touchstone makes, or an app with a box (Touchstone's or Flatpak's) running
/// now. Anything else is a program of the user's own that uses the portal.
/// Only what the backend says is asked about here.
fn portal_box(entry: &str, runtime: &Path) -> Option<String> {
    if entry.is_empty() || !entry.bytes().all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)) {
        return None;
    }
    let made = (entry.starts_with("file.") || entry.starts_with("unpacked."))
        && entry.rsplit_once(".h").is_some_and(|(_, h)| h.len() == 16 && h.bytes().all(|b| b.is_ascii_hexdigit()))
        || entry.starts_with("app.local.");
    let named = format!("name={entry}");
    let running = || {
        ["ts", ".flatpak"].iter().any(|boxes| {
            std::fs::read_dir(runtime.join(boxes)).into_iter().flatten().flatten().any(|instance| {
                std::fs::read_to_string(instance.path().join("info")).is_ok_and(|info| info.lines().any(|l| l == named))
            })
        })
    };
    (made || running()).then(|| entry.to_string())
}

/// The sandboxed app behind a caller. Its bus proxy carries `.flatpak-info`;
/// a caller that can't be looked at counts as an app of its own.
pub async fn sandboxed(bus: &zbus::Connection, sender: &str) -> Option<String> {
    let unknown = || Some(sender.to_string());
    let Some(pid) = pid_of(bus, sender).await else { return unknown() };
    let root = format!("/proc/{pid}/root");
    match std::fs::read_to_string(format!("{root}/.flatpak-info")) {
        Ok(info) => info.lines().find_map(|l| l.strip_prefix("name=")).map(str::to_string).or_else(unknown),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound && std::fs::metadata(&root).is_ok() => None,
        Err(_) => unknown(),
    }
}

pub struct Notifications {
    pub ctx: Arc<Ctx>,
}

fn image_path(id: u32) -> PathBuf {
    runtime_forge_dir().join(format!("notif-{id}.png"))
}

/// What is kept of other programs' words.
const APP_NAME_CHARS: usize = 100;
const SUMMARY_CHARS: usize = 500;
const BODY_CHARS: usize = 4000;
const ACTIONS: usize = 8;
const ACTION_CHARS: usize = 100;
/// Stored pictures: how many, and how large a side (so 26 MB at the very most).
const IMAGES: usize = HISTORY_CAP;
const IMAGE_SIDE: u32 = 256;

pub fn clip(mut s: String, chars: usize) -> String {
    if let Some((end, _)) = s.char_indices().nth(chars) {
        s.truncate(end);
    }
    s
}

/// The pairs that fit. A key is what the app is told back, so a long one is
/// left out rather than cut.
fn actions_of(actions: Vec<String>) -> Vec<NotificationAction> {
    let pairs = actions.as_chunks::<2>().0.iter();
    pairs
        .filter(|p| p[0].chars().count() <= ACTION_CHARS)
        .take(ACTIONS)
        .map(|p| NotificationAction { key: p[0].clone(), label: clip(p[1].clone(), ACTION_CHARS) })
        .collect()
}

/// The pixels among the hints, made into our own PNG.
fn hint_pixels(hints: &HashMap<String, OwnedValue>) -> Option<Vec<u8>> {
    ["image-data", "image_data", "icon_data"].iter().find_map(|key| {
        let s = hints.get(*key)?.downcast_ref::<&Structure>().ok()?;
        let f = s.fields();
        if f.len() != 7 {
            return None;
        }
        let int = |i: usize| f[i].downcast_ref::<i32>().ok();
        // Asked how long before it is copied.
        if f[6].downcast_ref::<&Array>().ok()?.len() > MAX_DATA {
            return None;
        }
        let data = Vec::<u8>::try_from(f[6].try_clone().ok()?).ok()?;
        picture::from_pixels(int(0)?, int(1)?, int(2)?, int(4)?, int(5)?, &data, IMAGE_SIDE)
    })
}

/// What a notification shows, and what it says its icon is.
///
/// A boxed app's paths are never looked at: only pixels it sends itself, and
/// its icon is its own, by the id Touchstone knows it by. For the user's own
/// programs a file is read here and copied; a theme's icon name is passed on.
fn pictured(boxed: bool, app_icon: &str, hints: &HashMap<String, OwnedValue>) -> (Option<String>, Option<Vec<u8>>) {
    if boxed {
        return (None, hint_pixels(hints));
    }
    let named = ["image-path", "image_path"]
        .iter()
        .find_map(|k| hints.get(*k).and_then(|v| v.downcast_ref::<&str>().ok()))
        .filter(|p| !p.is_empty());
    let copy = |p: &str| picture::local(p).and_then(|p| picture::from_file(&p, IMAGE_SIDE));
    let found = named
        .and_then(copy)
        .or_else(|| hint_pixels(hints))
        .or_else(|| copy(app_icon));
    let name = named.filter(|p| found.is_none() && !p.contains('/') && !p.contains(':'));
    (name.map(|n| clip(n.to_string(), ACTION_CHARS)), found)
}

/// The name a boxed app is known by: its menu entry's, else what its id says.
fn identity_name(app: &str, data_dirs: &[PathBuf]) -> String {
    // `unpacked.<name>.h<hash>` and `file.<name>.h<hash>`, or a desktop id.
    let made = ["unpacked.", "file."].iter().find_map(|p| app.strip_prefix(p)).and_then(|r| r.rsplit_once(".h")).map(|r| r.0);
    let mut entries = vec![format!("{app}.desktop")];
    entries.extend(made.filter(|_| app.starts_with("unpacked.")).map(|m| format!("smelter-{m}.desktop")));
    let named = entries.iter().filter(|e| !e.contains('/')).find_map(|entry| {
        data_dirs.iter().find_map(|d| {
            let text = std::fs::read_to_string(d.join("applications").join(entry)).ok()?;
            text.lines().skip_while(|l| l.trim() != "[Desktop Entry]").find_map(|l| l.strip_prefix("Name=")).map(str::to_string)
        })
    });
    clip(named.unwrap_or_else(|| made.unwrap_or(app).to_string()), APP_NAME_CHARS)
}

fn data_dirs() -> Vec<PathBuf> {
    let home = std::env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/share")));
    let system = std::env::var_os("XDG_DATA_DIRS").unwrap_or_else(|| "/usr/local/share:/usr/share".into());
    home.into_iter().chain(std::env::split_paths(&system)).filter(|p| p.is_absolute()).collect()
}

/// What a notification says about being heard.
#[derive(Default)]
pub struct Ring {
    /// `suppress-sound`, or new words for one already heard.
    pub quiet: bool,
    /// Its own `sound-file`.
    pub file: Option<Pcm>,
}

/// A notification from the desktop itself (low battery and the like).
pub fn post(hub: &Hub, summary: &str, body: &str, urgency: u32) -> u32 {
    post_sound(hub, summary, body, urgency, "")
}

/// As [`post`], with the sound name that says what kind it is.
pub fn post_sound(hub: &Hub, summary: &str, body: &str, urgency: u32, sound: &str) -> u32 {
    let id = hub.next_notification_id.fetch_add(1, Ordering::Relaxed);
    let n = Notification {
        id,
        app_name: "Forge".into(),
        app_icon: String::new(),
        summary: summary.into(),
        body: body.into(),
        actions: vec![],
        urgency,
        time_ms: now_ms(),
        timeout_ms: -1,
        image: None,
    };
    deliver(hub, n, false, &Origin { desktop: true, sound: sound.into(), ..Default::default() }, Ring::default());
    id
}

/// Focus's own words: the summary at its end, and its breaks. Staying until
/// dealt with, and a click on it shows what was held.
pub fn post_focus(hub: &Hub, summary: &str, body: &str) {
    let n = Notification {
        id: hub.next_notification_id.fetch_add(1, Ordering::Relaxed),
        app_name: "Focus".into(),
        app_icon: "forge-focus".into(),
        summary: summary.into(),
        body: body.into(),
        actions: vec![NotificationAction { key: "default".into(), label: "Show".into() }],
        urgency: 1,
        time_ms: now_ms(),
        timeout_ms: if summary == "Focus ended" { 0 } else { -1 },
        image: None,
    };
    deliver(hub, n, false, &Origin { desktop: true, ..Default::default() }, Ring::default());
}

pub fn deliver(hub: &Hub, n: Notification, transient: bool, origin: &Origin, ring: Ring) {
    let (n, popup) = store(hub, n, transient, origin);
    let sound = sounds::for_notification(&n, origin, focus::rings_now(hub, &n, origin));
    // An alarm is heard where Do Not Disturb keeps it from popping up.
    if !ring.quiet && (popup || sound == "alarm") {
        hub.ring(sound, ring.file);
    }
    if popup {
        hub.emit(Event::Notification { notification: n });
    }
}

/// What Focus held goes into the history, newest first, without popping up.
pub fn release(hub: &Hub, held: Vec<Notification>) {
    if held.is_empty() {
        return;
    }
    hub.modify(|s| {
        s.notifications.retain(|x| !held.iter().any(|h| h.id == x.id));
        s.notifications.extend(held);
        s.notifications.sort_by(|a, b| b.time_ms.cmp(&a.time_ms).then(b.id.cmp(&a.id)));
        s.notifications.truncate(HISTORY_CAP);
    });
}

/// Add or replace a notification in the history; returns it and whether it
/// should pop up.
pub fn store(hub: &Hub, mut n: Notification, transient: bool, origin: &Origin) -> (Notification, bool) {
    let dirs = data_dirs();
    if focus::hold(hub, &n, transient, origin, &|id| identity_name(id, &dirs)) {
        // What it replaces goes too: the new words wait with the rest.
        if hub.read(|s| s.notifications.iter().any(|x| x.id == n.id)) {
            hub.modify(|s| s.notifications.retain(|x| x.id != n.id));
        }
        return (n, false);
    }
    // While Focus is on, what rings comes through Quiet as well.
    let ringing = focus::rings_now(hub, &n, origin);
    let popup = !hub.read(|s| s.dnd) || n.urgency >= 2 || ringing;
    let stored = n.clone();
    hub.modify(|s| {
        s.notifications.retain(|x| x.id != n.id);
        if !transient {
            s.notifications.insert(0, stored);
            s.notifications.truncate(HISTORY_CAP);
        }
    });
    n.time_ms = n.time_ms.max(0);
    (n, popup)
}

impl Ctx {
    pub async fn emit_closed(&self, id: u32, reason: u32) {
        self.hub.emit(Event::NotificationClosed { id });
        let owner = self.owners.lock().unwrap().remove(&id);
        if let Some(o) = owner {
            let _ = self.notify_bus.emit_signal(Some(o.sender.as_str()), PATH, NAME, "NotificationClosed", &(id, reason)).await;
        }
    }

    /// Whether a caller may replace or close this notification: a boxed app
    /// only its own.
    fn may_touch(&self, app: Option<&str>, id: u32) -> bool {
        app.is_none() || self.owners.lock().unwrap().get(&id).is_some_and(|o| o.app.as_deref() == app)
    }

    /// Remove from history (and the image file); false if it wasn't there.
    fn forget(&self, id: u32) -> bool {
        let _ = std::fs::remove_file(image_path(id));
        focus::unhold(&self.hub, id);
        self.hub.modify(|s| {
            let n = s.notifications.len();
            s.notifications.retain(|x| x.id != id);
            s.notifications.len() != n
        })
    }

    pub async fn close_notification(&self, id: u32, reason: u32) {
        self.forget(id);
        self.emit_closed(id, reason).await;
    }

    pub async fn notification_action(&self, id: u32, key: &str) -> Result<(), String> {
        let exists = self.hub.read(|s| s.notifications.iter().any(|n| n.id == id));
        if !exists {
            return Err("no such notification".into());
        }
        let owner = self.owners.lock().unwrap().get(&id).cloned();
        if let Some(o) = owner {
            self.notify_bus.emit_signal(Some(o.sender.as_str()), PATH, NAME, "ActionInvoked", &(id, key)).await.map_err(|e| e.to_string())?;
        }
        self.close_notification(id, DISMISSED).await;
        Ok(())
    }

    pub async fn clear_notifications(&self) {
        let ids: Vec<u32> = self.hub.read(|s| s.notifications.iter().map(|n| n.id).collect());
        for id in ids {
            self.close_notification(id, DISMISSED).await;
        }
    }
}

#[interface(name = "org.freedesktop.Notifications")]
impl Notifications {
    #[allow(clippy::too_many_arguments)]
    async fn notify(
        &self,
        app_name: String,
        replaces_id: u32,
        app_icon: String,
        summary: String,
        body: String,
        actions: Vec<String>,
        hints: HashMap<String, OwnedValue>,
        expire_timeout: i32,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] bus: &zbus::Connection,
    ) -> u32 {
        let sender = header.sender().map(ToString::to_string).unwrap_or_default();
        let mut app = sandboxed(bus, &sender).await;
        // For a box that asked the portal, it is the box's notification.
        if app.is_none()
            && from_portal(bus, &sender).await
            && let Some(entry) = hints.get("desktop-entry").and_then(|v| v.downcast_ref::<&str>().ok())
            && let Some(runtime) = std::env::var_os("XDG_RUNTIME_DIR")
        {
            app = portal_box(entry, Path::new(&runtime));
        }
        let hub = &self.ctx.hub;
        let exists = replaces_id != 0
            && (hub.read(|s| s.notifications.iter().any(|n| n.id == replaces_id)) || focus::is_held(hub, replaces_id))
            && self.ctx.may_touch(app.as_deref(), replaces_id);
        let id = if exists { replaces_id } else { hub.next_notification_id.fetch_add(1, Ordering::Relaxed) };
        let urgency = hints.get("urgency").and_then(|v| v.downcast_ref::<u8>().ok()).map_or(1, |u| u.min(2) as u32);
        let transient = hints.get("transient").and_then(|v| v.downcast_ref::<bool>().ok()).unwrap_or(false);
        // Reading and decoding stay off the bus's thread.
        let boxed = app.is_some();
        let hint = |key: &str| hints.get(key).and_then(|v| v.downcast_ref::<&str>().ok()).map(|v| clip(v.to_string(), ACTION_CHARS)).unwrap_or_default();
        let origin = Origin { desktop: false, boxed: app.clone(), category: hint("category"), sound: hint("sound-name"), entry: hint("desktop-entry") };
        let quiet = exists || hints.get("suppress-sound").and_then(|v| v.downcast_ref::<bool>().ok()).unwrap_or(false);
        // Like pictures: a box's paths are never looked at.
        let sound_file = hints.get("sound-file").and_then(|v| v.downcast_ref::<&str>().ok()).filter(|_| !boxed && !quiet).map(str::to_string);
        let icon = clip(app_icon, 4096);
        let (given, pixels) = {
            let icon = icon.clone();
            tokio::task::spawn_blocking(move || pictured(boxed, &icon, &hints)).await.unwrap_or_default()
        };
        let path = image_path(id);
        let image = match pixels.map(|p| picture::save(&path, &p)) {
            Some(Ok(())) => {
                picture::keep_newest(&runtime_forge_dir(), "notif-", IMAGES);
                Some(path.to_string_lossy().into_owned())
            }
            _ => {
                // A replaced notification's old picture goes with it.
                let _ = std::fs::remove_file(&path);
                given
            }
        };
        // Who it is: for a boxed app, what Touchstone says; a caller that
        // could not be looked at (its bus name) may be a box that hung up at once,
        // so neither its icon nor the name it gives is believed.
        let (app_name, app_icon) = match app.as_deref() {
            Some(a) if a.starts_with(':') => ("Unknown app".to_string(), String::new()),
            Some(a) => (identity_name(a, &data_dirs()), a.to_string()),
            None => {
                let name = if icon.contains('/') || icon.contains(':') { String::new() } else { icon };
                (clip(app_name, APP_NAME_CHARS), name)
            }
        };
        let n = Notification {
            id,
            app_name,
            app_icon,
            summary: clip(summary, SUMMARY_CHARS),
            body: clip(body, BODY_CHARS),
            actions: actions_of(actions),
            urgency,
            time_ms: now_ms(),
            timeout_ms: expire_timeout,
            image,
        };
        {
            let mut owners = self.ctx.owners.lock().unwrap();
            owners.insert(id, Owner { app, sender });
            while owners.len() > OWNERS_CAP {
                owners.pop_first();
            }
        }
        let file = match sound_file {
            Some(f) => tokio::task::spawn_blocking(move || sounds::hint_file(&f)).await.unwrap_or_default(),
            None => None,
        };
        deliver(hub, n, transient, &origin, Ring { quiet, file });
        id
    }

    async fn close_notification(&self, id: u32, #[zbus(header)] header: Header<'_>, #[zbus(connection)] bus: &zbus::Connection) {
        let sender = header.sender().map(ToString::to_string).unwrap_or_default();
        let app = sandboxed(bus, &sender).await;
        if self.ctx.may_touch(app.as_deref(), id) {
            self.ctx.close_notification(id, CLOSED).await;
        }
    }

    fn get_capabilities(&self) -> Vec<&'static str> {
        vec!["body", "body-markup", "actions", "icon-static", "persistence", "sound"]
    }

    fn get_server_information(&self) -> (&'static str, &'static str, &'static str, &'static str) {
        ("Forge", "Forge OS", env!("CARGO_PKG_VERSION"), "1.2")
    }
}

/// Remove stale image files from an earlier run.
pub fn clean_images() {
    if let Ok(d) = std::fs::read_dir(runtime_forge_dir()) {
        for e in d.flatten() {
            let n = e.file_name().to_string_lossy().into_owned();
            if n.starts_with("notif-") || n.starts_with("art-") {
                let _ = std::fs::remove_file(e.path());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn n(id: u32, urgency: u32) -> Notification {
        Notification { id, app_name: "t".into(), app_icon: "".into(), summary: "s".into(), body: "".into(), actions: vec![], urgency, time_ms: 1, timeout_ms: -1, image: None }
    }

    #[test]
    fn history_cap_replace_and_dnd() {
        let hub = Hub::new();
        let o = Origin::default();
        for i in 1..=120 {
            store(&hub, n(i, 1), false, &o);
        }
        assert_eq!(hub.read(|s| s.notifications.len()), HISTORY_CAP);
        assert_eq!(hub.read(|s| s.notifications[0].id), 120);
        store(&hub, n(50, 1), false, &o);
        assert_eq!(hub.read(|s| s.notifications[0].id), 50);
        assert_eq!(hub.read(|s| s.notifications.iter().filter(|x| x.id == 50).count()), 1);
        hub.set(|s| &mut s.dnd, true);
        assert!(!store(&hub, n(200, 1), false, &o).1);
        assert!(store(&hub, n(201, 2), false, &o).1);
    }

    #[test]
    fn a_boxed_apps_paths_are_never_read_and_the_users_are_copied() {
        let dir = std::env::temp_dir().join(format!("hearth-notif-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("x.png");
        std::fs::write(&file, picture::from_pixels(2, 2, 8, 8, 4, &[200; 16], 256).unwrap()).unwrap();
        let path = file.to_str().unwrap();
        let text = |v: &str| OwnedValue::try_from(zbus::zvariant::Value::from(v)).unwrap();
        for key in ["image-path", "image_path"] {
            for value in [path.to_string(), format!("file://{path}"), "firefox".into()] {
                let hints = HashMap::from([(key.to_string(), text(&value))]);
                assert_eq!(pictured(true, path, &hints), (None, None), "{key} {value}");
            }
            let hints = HashMap::from([(key.to_string(), text(&format!("file://{path}")))]);
            let (name, copy) = pictured(false, "", &hints);
            assert!(name.is_none() && copy.is_some());
        }
        assert!(pictured(false, path, &HashMap::new()).1.is_some());
        assert_eq!(pictured(false, "/dev/zero", &HashMap::new()), (None, None));
        let data = (2, 2, 8, true, 8, 4, vec![9u8; 16]);
        let hints = HashMap::from([("image-data".to_string(), OwnedValue::try_from(zbus::zvariant::Value::from(data)).unwrap())]);
        assert!(pictured(true, path, &hints).1.is_some());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn what_the_portal_says_of_a_box_and_of_a_host_app() {
        let dir = std::env::temp_dir().join(format!("hearth-portal-boxes-{}", std::process::id()));
        for (instance, name) in [("ts/1", "org.x.Boxed"), (".flatpak/2", "org.x.Flat")] {
            std::fs::create_dir_all(dir.join(instance)).unwrap();
            std::fs::write(dir.join(instance).join("info"), format!("[Application]\nname={name}\n")).unwrap();
        }
        for id in ["file.Reel.h0123456789abcdef", "unpacked.deb-hello.h0123456789abcdef", "app.local.gimp", "org.x.Boxed", "org.x.Flat"] {
            assert_eq!(portal_box(id, &dir).as_deref(), Some(id));
        }
        for id in ["", "org.x.Host", "org.x.Boxe", "file.notes", "../ts/1", "org.x.Boxed\n"] {
            assert_eq!(portal_box(id, &dir), None, "{id:?}");
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn words_are_kept_short() {
        assert_eq!(clip("é".repeat(600), SUMMARY_CHARS).chars().count(), SUMMARY_CHARS);
        let many: Vec<String> = (0..100).flat_map(|i| [i.to_string(), "l".repeat(9000)]).collect();
        let kept = actions_of([vec!["k".repeat(9000), "x".into()], many].concat());
        assert_eq!((kept.len(), kept[0].key.as_str(), kept[0].label.len()), (ACTIONS, "0", ACTION_CHARS));
    }

    #[test]
    fn a_boxed_app_is_named_by_who_it_is() {
        let dir = std::env::temp_dir().join(format!("hearth-names-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("applications")).unwrap();
        for (file, name) in [("org.x.App.desktop", "Real App"), ("smelter-deb-hello.desktop", "Hello")] {
            std::fs::write(dir.join("applications").join(file), format!("[Desktop Entry]\nName={name}\n")).unwrap();
        }
        let dirs = [dir.clone()];
        for (id, name) in [
            ("org.x.App", "Real App"),
            ("unpacked.deb-hello.h0123456789abcdef", "Hello"),
            ("file.Reel.h0123456789abcdef", "Reel"),
            ("org.y.Other", "org.y.Other"),
        ] {
            assert_eq!(identity_name(id, &dirs), name);
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}
