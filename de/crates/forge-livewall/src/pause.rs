//! When to stop drawing (the last frame stays; no GPU work): the screen is
//! locked, and as wallpapers.toml `[live]` says, a window is full screen, a
//! game runs (firebrand-daemon), the battery is low or unplugged, or the power
//! profile is power-saver. Checked every two seconds on a thread of its own
//! (some of it, like the firmware's profile, is slow to read).

use std::sync::{Arc, Mutex};
use std::time::Duration;

use forge_wallpaper::live::Live;

/// The reason drawing is paused now, if it is.
pub type Paused = Arc<Mutex<Option<String>>>;

pub fn watch() -> Paused {
    let paused: Paused = Arc::new(Mutex::new(None));
    let out = paused.clone();
    std::thread::Builder::new()
        .name("pause".into())
        .spawn(move || {
            let mut tick = 0u32;
            loop {
                let live = forge_wallpaper::Settings::load().live;
                let why = check(&live, tick % 15 == 0);
                let mut slot = out.lock().unwrap();
                if *slot != why {
                    eprintln!("forge-livewall: {}", why.as_deref().map(|w| format!("paused: {w}")).unwrap_or("drawing".into()));
                    *slot = why;
                }
                drop(slot);
                tick += 1;
                std::thread::sleep(Duration::from_secs(2));
            }
        })
        .expect("pause thread");
    paused
}

fn read(path: &str) -> Option<String> {
    std::fs::read_to_string(path).ok().map(|s| s.trim().to_string())
}

/// `slow`: also read what's slow to read (the firmware profile), every 30 s.
fn check(l: &Live, slow: bool) -> Option<String> {
    let runtime = std::env::var_os("XDG_RUNTIME_DIR").map(std::path::PathBuf::from).unwrap_or_else(std::env::temp_dir);
    if l.pause_games && runtime.join("forge/thermal-held-by-game").exists() {
        return Some("a game is running".into());
    }
    // ForgeDE: the compositor and hearth-daemon know the rest.
    let comp = forge_ipc::comp_socket();
    if comp.exists() {
        if let Ok(mut c) = forge_ipc::Client::connect(&comp, "forge-livewall") {
            if let Ok(forge_ipc::Reply::Comp(s)) = c.request(forge_ipc::Request::CompState) {
                if s.locked {
                    return Some("the screen is locked".into());
                }
                if l.pause_fullscreen && s.toplevels.iter().any(|t| t.fullscreen) {
                    return Some("a window is full screen".into());
                }
            }
        }
        let daemon = forge_ipc::daemon_socket();
        if let Ok(mut c) = forge_ipc::Client::connect(&daemon, "forge-livewall") {
            if let Ok(forge_ipc::Reply::Daemon(d)) = c.request(forge_ipc::Request::DaemonState) {
                if l.pause_on_battery && d.battery.available && !d.battery.plugged {
                    return Some("on battery".into());
                }
                if l.pause_on_battery && d.battery.available && d.battery.percent < l.battery_below && !d.battery.charging {
                    return Some("the battery is low".into());
                }
                if l.pause_low_power && d.power.active == "power-saver" {
                    return Some("power saver".into());
                }
                return None;
            }
        }
    } else if l.pause_fullscreen {
        // Elsewhere: Hyprland.
        if let Ok(o) = std::process::Command::new("hyprctl").args(["activewindow", "-j"]).output() {
            let full = String::from_utf8_lossy(&o.stdout).contains("\"fullscreen\": 1") || String::from_utf8_lossy(&o.stdout).contains("\"fullscreen\": 2");
            if full {
                return Some("a window is full screen".into());
            }
        }
    }
    // No hearth-daemon: the kernel's battery and the firmware's profile.
    if l.pause_on_battery {
        let on_ac = std::fs::read_dir("/sys/class/power_supply").ok().into_iter().flatten().flatten().any(|e| {
            read(&format!("{}/type", e.path().display())).as_deref() == Some("Mains") && read(&format!("{}/online", e.path().display())).as_deref() == Some("1")
        });
        if !on_ac {
            return Some("on battery".into());
        }
    }
    if l.pause_low_power && slow && read("/sys/firmware/acpi/platform_profile").as_deref() == Some("low-power") {
        return Some("power saver".into());
    }
    None
}
