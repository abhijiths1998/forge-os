//! When to stop drawing (the last frame stays; no GPU work): the screen is
//! locked, and as wallpapers.toml `[live]` says, a full-screen window covers
//! the screen, a game runs (forge-game), the battery is low or unplugged, or
//! the power profile is power-saver. Checked on a thread of its own (some of
//! it, like the firmware's profile, is slow to read): every two seconds, every
//! second while paused so that it comes back quickly. A screen that is off
//! needs no rule: the compositor asks for no frames from it.
//!
//! The same thread looks for tier 4's monster mode, which draws at full rate
//! while plugged in.

use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use forge_ipc::{CompState, DaemonState};
use forge_wallpaper::live::{self, Live};

#[derive(Debug, Default, Clone, PartialEq)]
pub struct State {
    /// The reason drawing is paused now, if it is.
    pub why: Option<String>,
    /// Monster mode, on mains.
    pub full_rate: bool,
}

pub type Paused = Arc<Mutex<State>>;

#[derive(Debug, Clone, Copy, PartialEq)]
struct Power {
    plugged: bool,
    percent: u32,
}

pub fn watch() -> Paused {
    let paused: Paused = Arc::default();
    let out = paused.clone();
    std::thread::Builder::new()
        .name("pause".into())
        .spawn(move || {
            let mut tick = 0u32;
            let mut monster = false;
            let mut low_power_profile = false;
            loop {
                let settings = forge_wallpaper::Settings::load().live;
                // Every half minute or so: what is slow to read, or seldom moves.
                if tick % 15 == 0 {
                    monster = live::tier().is_some_and(|t| t.1);
                    low_power_profile = read("/sys/firmware/acpi/platform_profile").as_deref() == Some("low-power");
                }
                let (why, power) = check(&settings, low_power_profile);
                let state = State { full_rate: monster && power.is_none_or(|p| p.plugged), why };
                let mut slot = out.lock().unwrap();
                if slot.why != state.why {
                    eprintln!("forge-livewall: {}", state.why.as_deref().map(|w| format!("paused: {w}")).unwrap_or("drawing".into()));
                }
                let wait = if state.why.is_some() { 1 } else { 2 };
                *slot = state;
                drop(slot);
                tick += 1;
                std::thread::sleep(Duration::from_secs(wait));
            }
        })
        .expect("pause thread");
    paused
}

fn read(path: &str) -> Option<String> {
    std::fs::read_to_string(path).ok().map(|s| s.trim().to_string())
}

/// The kernel's word on the battery, where there is no hearth-daemon. None:
/// there is no battery.
fn supplies(dir: &Path) -> Option<Power> {
    let (mut plugged, mut percent) = (false, None);
    for e in std::fs::read_dir(dir).ok()?.flatten() {
        let file = |n: &str| read(&e.path().join(n).display().to_string());
        match file("type").as_deref() {
            Some("Mains" | "USB") => plugged |= file("online").as_deref() == Some("1"),
            // A mouse's battery is not this computer's.
            Some("Battery") if file("scope").as_deref() != Some("Device") => percent = percent.or(file("capacity").and_then(|c| c.parse().ok())),
            _ => {}
        }
    }
    percent.map(|percent| Power { plugged, percent })
}

/// Does a full-screen window cover the screen? One that is minimized or on
/// another workspace covers nothing.
fn covered(s: &CompState) -> bool {
    s.toplevels.iter().any(|t| t.fullscreen && !t.minimized && t.workspace == s.active_workspace)
}

fn battery_reason(l: &Live, p: Option<Power>) -> Option<&'static str> {
    let p = p.filter(|p| !p.plugged)?;
    if l.pause_on_battery {
        Some("on battery")
    } else if l.pause_low_battery && p.percent < l.battery_below {
        Some("the battery is low")
    } else {
        None
    }
}

/// The reason to pause, from what Hearth says (when it runs).
fn reason(l: &Live, game: bool, comp: Option<&CompState>, daemon: Option<&DaemonState>, power: Option<Power>, low_power_profile: bool) -> Option<&'static str> {
    if comp.is_some_and(|c| c.locked) {
        return Some("the screen is locked");
    }
    if l.pause_games && game {
        return Some("a game is running");
    }
    if l.pause_fullscreen && comp.is_some_and(covered) {
        return Some("a window is full screen");
    }
    if let Some(why) = battery_reason(l, power) {
        return Some(why);
    }
    let saver = match daemon {
        Some(d) => d.power.active == "power-saver",
        None => low_power_profile,
    };
    (l.pause_low_power && saver).then_some("power saver")
}

fn check(l: &Live, low_power_profile: bool) -> (Option<String>, Option<Power>) {
    let runtime = std::env::var_os("XDG_RUNTIME_DIR").map(std::path::PathBuf::from).unwrap_or_else(std::env::temp_dir);
    let game = runtime.join("forge/thermal-held-by-game").exists();
    let ask = |socket: std::path::PathBuf, what| forge_ipc::Client::connect(&socket, "forge-livewall").ok()?.request(what).ok();
    let comp_socket = forge_ipc::comp_socket();
    let hearth = comp_socket.exists();
    let comp = match hearth.then(|| ask(comp_socket, forge_ipc::Request::CompState)).flatten() {
        Some(forge_ipc::Reply::Comp(s)) => Some(s),
        _ => None,
    };
    let daemon = match hearth.then(|| ask(forge_ipc::daemon_socket(), forge_ipc::Request::DaemonState)).flatten() {
        Some(forge_ipc::Reply::Daemon(d)) => Some(d),
        _ => None,
    };
    let power = match &daemon {
        Some(d) => d.battery.available.then_some(Power { plugged: d.battery.plugged, percent: d.battery.percent }),
        None => supplies(Path::new("/sys/class/power_supply")),
    };
    let mut why = reason(l, game, comp.as_ref(), daemon.as_ref(), power, low_power_profile);
    // Elsewhere: Hyprland.
    if why.is_none() && !hearth && l.pause_fullscreen {
        if let Ok(o) = std::process::Command::new("hyprctl").args(["activewindow", "-j"]).output() {
            let out = String::from_utf8_lossy(&o.stdout);
            if out.contains("\"fullscreen\": 1") || out.contains("\"fullscreen\": 2") {
                why = Some("a window is full screen");
            }
        }
    }
    (why.map(String::from), power)
}

#[cfg(test)]
mod tests {
    use super::*;
    use forge_ipc::Toplevel;

    fn window(workspace: u32, fullscreen: bool, minimized: bool) -> Toplevel {
        Toplevel { id: 1, app_id: "a".into(), title: "t".into(), workspace, focused: false, minimized, maximized: false, fullscreen, xwayland: false, attention: false, boxed: None }
    }

    #[test]
    fn only_a_window_in_sight_covers() {
        let comp = |w: Toplevel| CompState { active_workspace: 1, toplevels: vec![w], ..Default::default() };
        assert!(covered(&comp(window(1, true, false))));
        for w in [window(2, true, false), window(1, true, true), window(1, false, false)] {
            assert!(!covered(&comp(w)));
        }
    }

    #[test]
    fn reasons() {
        let l = Live::default();
        let none = |l: &Live, p: Option<Power>| reason(l, false, None, None, p, false);
        let battery = |plugged, percent| Some(Power { plugged, percent });
        assert_eq!(none(&l, None), None);
        // On by default: only a low battery.
        assert_eq!(none(&l, battery(false, 80)), None);
        assert_eq!(none(&l, battery(false, 19)), Some("the battery is low"));
        assert_eq!(none(&l, battery(true, 5)), None);
        let off = Live { pause_low_battery: false, ..Live::default() };
        assert_eq!(none(&off, battery(false, 5)), None);
        let unplugged = Live { pause_on_battery: true, ..Live::default() };
        assert_eq!(none(&unplugged, battery(false, 80)), Some("on battery"));

        assert_eq!(reason(&l, true, None, None, None, false), Some("a game is running"));
        let locked = CompState { locked: true, ..Default::default() };
        let quiet = Live { pause_games: false, pause_fullscreen: false, ..Live::default() };
        assert_eq!(reason(&quiet, true, Some(&locked), None, None, false), Some("the screen is locked"));
        assert_eq!(reason(&quiet, true, None, None, None, false), None);
        assert_eq!(reason(&l, false, None, None, None, true), Some("power saver"));
        // The daemon's profile is the one that counts where it runs.
        assert_eq!(reason(&l, false, None, Some(&DaemonState::default()), None, true), None);
    }
}
