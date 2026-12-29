//! What the desktop says about the person at the computer: whether they are
//! still logged in, whether they are there, and what holds the computer on.

use crate::sys::{Sys, output};
use std::process::Command;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use wayland_client::globals::{GlobalListContents, registry_queue_init};
use wayland_client::protocol::{wl_registry, wl_seat};
use wayland_client::{Connection, Dispatch, QueueHandle, delegate_noop};
use wayland_protocols::ext::idle_notify::v1::client::ext_idle_notification_v1::{self, ExtIdleNotificationV1};
use wayland_protocols::ext::idle_notify::v1::client::ext_idle_notifier_v1::ExtIdleNotifierV1;

/// No key or pointer for this long is "away".
const AWAY_MS: u32 = 120_000;

pub struct Session {
    sys: Sys,
    id: Option<String>,
    idle: Arc<AtomicBool>,
}

impl Session {
    pub fn new(sys: &Sys) -> Session {
        let id = std::env::var("XDG_SESSION_ID").ok().filter(|s| !s.is_empty()).or_else(|| {
            let uid = unsafe { libc::getuid() }.to_string();
            let shown = sys.run("loginctl", &["show-user", &uid, "--property=Display", "--value"]).ok()?;
            Some(shown.trim().to_string()).filter(|s| !s.is_empty() && !s.contains(['=', ' ', '\n']))
        });
        let idle = Arc::new(AtomicBool::new(false));
        if sys.is_real() {
            let flag = idle.clone();
            // Without a compositor to ask, the person counts as there.
            std::thread::spawn(move || watch_idle(flag));
        }
        Session { sys: sys.clone(), id, idle }
    }

    fn property(&self, name: &str) -> Option<String> {
        let shown = self.sys.run("loginctl", &["show-session", self.id.as_deref()?, "--property", name]).ok()?;
        shown.lines().find_map(|l| l.strip_prefix(name)?.strip_prefix('=')).map(str::to_string)
    }

    /// The person has logged out: what they allowed ends with that.
    pub fn ended(&self) -> bool {
        let Some(id) = &self.id else { return false };
        match self.sys.run("loginctl", &["show-session", id, "--property", "State"]) {
            Ok(shown) => shown.lines().any(|l| l == "State=closing"),
            Err(why) => why.contains("No session") || why.contains("not known"),
        }
    }

    fn locked(&self) -> bool {
        if self.property("LockedHint").as_deref() == Some("yes") {
            return true;
        }
        // ForgeDE does not tell logind; its own tool says it.
        ["hearthctl", "forgectl"].iter().any(|tool| {
            // With the session's own environment: it has the socket's place.
            let mut c = if self.sys.is_real() { Command::new(format!("/usr/bin/{tool}")) } else { self.sys.command(tool) };
            output(c.arg("state"))
                .is_ok_and(|s| s.lines().any(|l| l.starts_with("workspaces:") && l.trim_end().ends_with("[locked]")))
        })
    }

    /// Why the computer is not to restart by itself just now.
    pub fn busy(&self) -> Option<String> {
        if self.locked() {
            return Some("The screen is locked.".into());
        }
        if self.idle.load(Ordering::Relaxed) || self.property("IdleHint").as_deref() == Some("yes") {
            return Some("Nobody seems to be at the computer.".into());
        }
        let list = self.sys.run("systemd-inhibit", &["--list", "--json=short"]).unwrap_or_default();
        let held: Vec<serde_json::Value> = serde_json::from_str(&list).unwrap_or_default();
        let holds = |v: &serde_json::Value| {
            v["mode"].as_str().is_some_and(|m| m.starts_with("block"))
                && v["what"].as_str().is_some_and(|w| w.split(':').any(|w| w == "shutdown" || w == "sleep"))
        };
        held.iter().find(|v| holds(v)).map(|v| {
            let who = v["who"].as_str().unwrap_or("A program");
            let why = v["why"].as_str().filter(|w| !w.is_empty()).map(|w| format!(" ({w})")).unwrap_or_default();
            format!("{who} is keeping the computer on{why}.")
        })
    }
}

struct Watch(Arc<AtomicBool>);

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for Watch {
    fn event(_: &mut Self, _: &wl_registry::WlRegistry, _: wl_registry::Event, _: &GlobalListContents, _: &Connection, _: &QueueHandle<Self>) {}
}

impl Dispatch<ExtIdleNotificationV1, ()> for Watch {
    fn event(w: &mut Self, _: &ExtIdleNotificationV1, e: ext_idle_notification_v1::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match e {
            ext_idle_notification_v1::Event::Idled => w.0.store(true, Ordering::Relaxed),
            ext_idle_notification_v1::Event::Resumed => w.0.store(false, Ordering::Relaxed),
            _ => {}
        }
    }
}

delegate_noop!(Watch: ignore wl_seat::WlSeat);
delegate_noop!(Watch: ignore ExtIdleNotifierV1);

/// ext-idle-notify, which ForgeDE's compositor and Plasma's both offer.
fn watch_idle(flag: Arc<AtomicBool>) -> Option<()> {
    let connection = Connection::connect_to_env().ok()?;
    let (globals, mut queue) = registry_queue_init::<Watch>(&connection).ok()?;
    let handle = queue.handle();
    let seat: wl_seat::WlSeat = globals.bind(&handle, 1..=1, ()).ok()?;
    let notifier: ExtIdleNotifierV1 = globals.bind(&handle, 1..=1, ()).ok()?;
    notifier.get_idle_notification(AWAY_MS, &seat, &handle, ());
    let mut watch = Watch(flag);
    while queue.blocking_dispatch(&mut watch).is_ok() {}
    watch.0.store(false, Ordering::Relaxed);
    Some(())
}
