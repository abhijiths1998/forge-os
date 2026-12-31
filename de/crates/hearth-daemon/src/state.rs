//! The shared hub: the one DaemonState, change coalescing and the event bus.

use std::{
    collections::HashSet,
    sync::{Arc, Mutex, atomic::AtomicU32},
    time::Duration,
};

use forge_ipc::{DaemonState, Event, OsdKind};
use tokio::sync::{Notify, broadcast, watch};

use crate::{audio::Audio, focus::Focus, sounds::Sounds};

/// State changes are announced at most once per this.
const COALESCE: Duration = Duration::from_millis(50);

pub struct Hub {
    state: Mutex<DaemonState>,
    dirty: Notify,
    /// What the last `Event::Daemon` said, so that it isn't said twice.
    sent: Mutex<Option<DaemonState>>,
    pub events: broadcast::Sender<Event>,
    /// Number of IPC clients that asked for events (stats only run for them).
    pub subscribers: watch::Sender<usize>,
    /// Bluetooth addresses being connected or disconnected (forged compat).
    pub bt_busy: Mutex<HashSet<String>>,
    /// The Wi-Fi network being joined (forged compat shows its name).
    pub wifi_busy: Mutex<Option<String>>,
    pub next_notification_id: AtomicU32,
    /// Focus: its session and what it is holding.
    pub focus: Focus,
    pub sounds: Sounds,
}

impl Hub {
    pub fn new() -> Arc<Hub> {
        Arc::new(Hub {
            state: Mutex::new(DaemonState::default()),
            dirty: Notify::new(),
            sent: Mutex::default(),
            events: broadcast::channel(128).0,
            subscribers: watch::channel(0).0,
            bt_busy: Mutex::default(),
            wifi_busy: Mutex::default(),
            next_notification_id: AtomicU32::new(1),
            focus: Focus::default(),
            sounds: Sounds::default(),
        })
    }

    pub fn snapshot(&self) -> DaemonState {
        self.state.lock().unwrap().clone()
    }

    pub fn read<R>(&self, f: impl FnOnce(&DaemonState) -> R) -> R {
        f(&self.state.lock().unwrap())
    }

    /// Replace one part of the state; announces it if it really changed.
    pub fn set<T: PartialEq>(&self, sel: impl FnOnce(&mut DaemonState) -> &mut T, value: T) -> bool {
        let changed = {
            let mut g = self.state.lock().unwrap();
            let slot = sel(&mut g);
            if *slot == value {
                false
            } else {
                *slot = value;
                true
            }
        };
        if changed {
            self.dirty.notify_one();
        }
        changed
    }

    /// Change the state in place and announce it.
    pub fn modify<R>(&self, f: impl FnOnce(&mut DaemonState) -> R) -> R {
        let r = f(&mut self.state.lock().unwrap());
        self.dirty.notify_one();
        r
    }

    /// Announce a change made elsewhere (bt_busy, wifi_busy).
    pub fn touch(&self) {
        self.forget();
        self.dirty.notify_one();
    }

    /// The next announcement goes out even if it repeats the last one: a new
    /// subscriber got a snapshot of its own, maybe of something in between.
    pub fn forget(&self) {
        *self.sent.lock().unwrap() = None;
    }

    pub fn emit(&self, ev: Event) {
        let _ = self.events.send(ev);
    }

    pub fn osd(&self, kind: OsdKind, value: u32, muted: bool, label: impl Into<String>) {
        self.emit(Event::Osd { kind, value, muted, label: label.into() });
    }

    /// Turns dirty marks into one `Event::Daemon` per COALESCE window.
    pub async fn broadcaster(self: Arc<Self>) {
        loop {
            self.dirty.notified().await;
            tokio::time::sleep(COALESCE).await;
            let state = self.snapshot();
            // A change made while this one waited has left a second mark.
            {
                let mut sent = self.sent.lock().unwrap();
                if sent.as_ref() == Some(&state) {
                    continue;
                }
                *sent = Some(state.clone());
            }
            self.emit(Event::Daemon { state });
        }
    }
}

/// Everything a request handler or watcher needs.
pub struct Ctx {
    pub hub: Arc<Hub>,
    pub session: zbus::Connection,
    /// Serves org.freedesktop.Notifications, and nothing else.
    pub notify_bus: zbus::Connection,
    /// Who sent each notification.
    pub owners: Mutex<crate::notifications::Owners>,
    pub system: Option<zbus::Connection>,
    pub audio: Audio,
    pub thermal_tool: Option<std::path::PathBuf>,
    /// Forge's theme sync runs from here (only when we are the forged).
    pub sync_theme: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A second change inside the window must not repeat the whole state:
    /// every event is work (and, in the shell, maybe a frame).
    #[tokio::test]
    async fn a_change_during_the_window_is_announced_once() {
        let hub = Hub::new();
        let mut rx = hub.events.subscribe();
        tokio::spawn(hub.clone().broadcaster());
        hub.set(|s| &mut s.dnd, true);
        tokio::time::sleep(COALESCE / 5).await;
        hub.set(|s| &mut s.dark, true);
        assert!(matches!(next(&mut rx).await, Some(Event::Daemon { state }) if state.dnd && state.dark));
        assert!(next(&mut rx).await.is_none());
        // A touch says something outside the state changed.
        hub.touch();
        assert!(next(&mut rx).await.is_some());
    }

    async fn next(rx: &mut broadcast::Receiver<Event>) -> Option<Event> {
        tokio::time::timeout(COALESCE * 4, rx.recv()).await.ok().map(Result::unwrap)
    }

    #[tokio::test]
    async fn coalesces_and_dedups() {
        let hub = Hub::new();
        let mut rx = hub.events.subscribe();
        tokio::spawn(hub.clone().broadcaster());
        assert!(hub.set(|s| &mut s.dnd, true));
        assert!(!hub.set(|s| &mut s.dnd, true));
        hub.set(|s| &mut s.dark, true);
        let ev = tokio::time::timeout(Duration::from_secs(1), rx.recv()).await.unwrap().unwrap();
        match ev {
            Event::Daemon { state } => assert!(state.dnd && state.dark),
            other => panic!("{other:?}"),
        }
        assert!(tokio::time::timeout(Duration::from_millis(200), rx.recv()).await.is_err());
    }
}
