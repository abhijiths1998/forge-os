//! forge.toml's [[outputs]] on KWin, through kscreen-doctor (part of
//! libkscreen, which KWin's lock screen needs anyway), and the kernel's
//! hotplug events. There is always at least one screen left on.

use std::{
    os::fd::{FromRawFd, OwnedFd},
    time::Duration,
};

use forge_ipc::config::OutputConfig;
use serde::Deserialize;
use tokio::{
    io::{Interest, unix::AsyncFd},
    process::Command,
};

#[derive(Deserialize, Default, Clone)]
pub struct Screens {
    pub outputs: Vec<Screen>,
}

#[derive(Deserialize, Default, Clone)]
#[serde(default, rename_all = "camelCase")]
pub struct Screen {
    pub name: String,
    pub connected: bool,
    pub enabled: bool,
    pub priority: u32,
    pub scale: f64,
    pub pos: Pos,
    pub current_mode_id: String,
    pub preferred_modes: Vec<String>,
    pub modes: Vec<Mode>,
    /// 0 never, 1 always, 2 automatic; absent on screens without it.
    pub vrr_policy: Option<u32>,
}

#[derive(Deserialize, Default, Clone, Copy)]
#[serde(default)]
pub struct Pos {
    pub x: i32,
    pub y: i32,
}

#[derive(Deserialize, Default, Clone)]
#[serde(default, rename_all = "camelCase")]
pub struct Mode {
    pub id: String,
    pub refresh_rate: f64,
    pub size: Size,
}

#[derive(Deserialize, Default, Clone, Copy, PartialEq)]
#[serde(default)]
pub struct Size {
    pub width: i32,
    pub height: i32,
}

impl Screen {
    pub fn mode(&self) -> Option<&Mode> {
        self.modes.iter().find(|m| m.id == self.current_mode_id)
    }

    pub fn refresh_mhz(&self) -> i32 {
        self.mode().map_or(0, |m| (m.refresh_rate * 1000.0).round() as i32)
    }
}

/// The laptop's own panel, as opposed to a monitor plugged into it.
pub fn is_internal(name: &str) -> bool {
    ["eDP", "LVDS", "DSI"].iter().any(|p| name.starts_with(p))
}

/// "1920x1080@143" → (1920, 1080, Some(143)).
fn parse_mode(s: &str) -> Option<(i32, i32, Option<f64>)> {
    let (res, hz) = match s.split_once('@') {
        Some((r, h)) => (r, h.trim().trim_end_matches("Hz").parse::<f64>().ok()),
        None => (s, None),
    };
    let (w, h) = res.trim().split_once('x')?;
    Some((w.parse().ok()?, h.parse().ok()?, hz))
}

/// forge.toml's mode: that size at the closest refresh (the highest if none
/// is given); "preferred" is the screen's own.
fn wanted_mode<'a>(screen: &'a Screen, mode: &str) -> Option<&'a Mode> {
    if mode == "preferred" {
        return screen.modes.iter().find(|m| Some(&m.id) == screen.preferred_modes.first());
    }
    let (width, height, hz) = parse_mode(mode)?;
    let off = |m: &Mode| hz.map_or(-m.refresh_rate, |hz| (m.refresh_rate - hz).abs());
    screen.modes.iter().filter(|m| m.size == Size { width, height }).min_by(|a, b| off(a).total_cmp(&off(b)))
}

/// kscreen-doctor's arguments to get from `screens` to what forge.toml says;
/// empty when nothing differs. `make_model` answers for a screen's "make
/// model" name. `force` also sends what KWin doesn't report back (VRR).
pub fn plan(screens: &Screens, config: &[OutputConfig], make_model: &dyn Fn(&str) -> String, lid_closed: bool, force: bool) -> Vec<String> {
    let mut all: Vec<&Screen> = screens.outputs.iter().filter(|s| s.connected).collect();
    all.sort_by_key(|s| (!s.enabled, s.pos.x, s.pos.y, s.name.clone()));
    let entry = |s: &Screen| {
        config.iter().find(|c| c.name == s.name).or_else(|| {
            let mm = make_model(&s.name);
            config.iter().find(|c| !mm.is_empty() && c.name == mm)
        })
    };
    let mut on: Vec<bool> = all.iter().map(|s| entry(s).and_then(|c| c.enabled) != Some(false)).collect();
    // Nobody sees the laptop's panel behind a closed lid.
    if lid_closed && all.iter().zip(&on).any(|(s, on)| *on && !is_internal(&s.name)) {
        for (s, on) in all.iter().zip(&mut on) {
            *on &= !is_internal(&s.name);
        }
    }
    // Never a machine with no screen: the laptop's own first.
    if !on.contains(&true)
        && let Some(i) = all.iter().position(|s| is_internal(&s.name) != lid_closed).or(if all.is_empty() { None } else { Some(0) })
    {
        on[i] = true;
    }

    let mut args = Vec::new();
    let mut moved = false;
    // (screen, its logical width after this)
    let mut widths = Vec::new();
    let mut set = |s: &Screen, what: String| args.push(format!("output.{}.{what}", s.name));
    for (s, on) in all.iter().zip(&on) {
        let c = entry(s);
        if *on != s.enabled {
            set(s, if *on { "enable" } else { "disable" }.into());
            moved = true;
        }
        if !*on {
            continue;
        }
        let mode = c.and_then(|c| c.mode.as_deref()).and_then(|m| {
            let found = wanted_mode(s, m);
            if found.is_none() {
                tracing::warn!("{}: no mode {m}", s.name);
            }
            found
        });
        if let Some(m) = mode
            && m.id != s.current_mode_id
        {
            set(s, format!("mode.{}", m.id));
            moved = true;
        }
        let scale = c.and_then(|c| c.scale).filter(|v| (0.5..=4.0).contains(v));
        if let Some(v) = scale
            && (v - s.scale).abs() > 0.01
        {
            set(s, format!("scale.{v}"));
            moved = true;
        }
        if let Some(vrr) = c.and_then(|c| c.vrr) {
            let want = if vrr { 2 } else { 0 };
            if s.vrr_policy.map_or(force, |p| p != want) {
                set(s, format!("vrrpolicy.{}", if vrr { "automatic" } else { "never" }));
            }
        }
        let size = mode.or(s.mode()).or(s.modes.first()).map_or(1920, |m| m.size.width);
        widths.push((*s, (size as f64 / scale.unwrap_or(if s.scale > 0.0 { s.scale } else { 1.0 })).round() as i32));
    }

    // Placement: forge.toml's, and when something changed the rest side by
    // side after those, so no hole or overlap is left.
    let placed = |s: &Screen| entry(s).and_then(|c| c.position);
    let mut x = widths.iter().filter_map(|(s, w)| placed(s).map(|p| p.0 + w)).max().unwrap_or(0);
    for (s, width) in &widths {
        let want = match placed(s) {
            Some(p) => p,
            None if moved => {
                let at = (x, 0);
                x += width;
                at
            }
            None => continue,
        };
        if moved || want != (s.pos.x, s.pos.y) {
            set(s, format!("position.{},{}", want.0, want.1));
        }
    }

    // The primary screen is KWin's priority 1.
    let primary = widths.iter().map(|(s, _)| *s).find(|s| entry(s).and_then(|c| c.primary) == Some(true));
    if let Some(first) = primary
        && (first.priority != 1 || moved)
    {
        set(first, "priority.1".into());
        let mut rest: Vec<&Screen> = widths.iter().map(|(s, _)| *s).filter(|s| s.name != first.name).collect();
        rest.sort_by_key(|s| s.priority);
        for (i, s) in rest.iter().enumerate() {
            set(s, format!("priority.{}", i + 2));
        }
    }
    args
}

async fn doctor(args: &[String]) -> Result<Vec<u8>, String> {
    // In process: no KScreen service left running for the sake of a command.
    let run = Command::new("kscreen-doctor").args(args).env("KSCREEN_BACKEND_INPROCESS", "1").kill_on_drop(true).output();
    let out = tokio::time::timeout(Duration::from_secs(10), run)
        .await
        .map_err(|_| "kscreen-doctor didn't answer".to_string())?
        .map_err(|e| format!("kscreen-doctor: {e}"))?;
    if !out.status.success() {
        return Err(format!("kscreen-doctor: {}", String::from_utf8_lossy(&out.stderr).trim()));
    }
    Ok(out.stdout)
}

pub async fn query() -> Result<Screens, String> {
    serde_json::from_slice(&doctor(&["-j".into()]).await?).map_err(|e| format!("kscreen-doctor: {e}"))
}

pub async fn set(args: &[String]) -> Result<(), String> {
    doctor(args).await.map(drop)
}

pub async fn dpms(on: bool) -> Result<(), String> {
    doctor(&["--dpms".into(), if on { "on" } else { "off" }.into()]).await.map(drop)
}

/// The kernel's device events: a screen plugged in or out says "drm".
fn uevents() -> std::io::Result<AsyncFd<OwnedFd>> {
    // SAFETY: plain socket calls on a zeroed address; the descriptor is owned
    // as soon as it exists.
    unsafe {
        let kind = libc::SOCK_DGRAM | libc::SOCK_CLOEXEC | libc::SOCK_NONBLOCK;
        let fd = libc::socket(libc::AF_NETLINK, kind, libc::NETLINK_KOBJECT_UEVENT);
        if fd < 0 {
            return Err(std::io::Error::last_os_error());
        }
        let fd = OwnedFd::from_raw_fd(fd);
        let mut addr: libc::sockaddr_nl = std::mem::zeroed();
        addr.nl_family = libc::AF_NETLINK as u16;
        addr.nl_groups = 1;
        let len = size_of::<libc::sockaddr_nl>() as u32;
        if libc::bind(std::os::fd::AsRawFd::as_raw_fd(&fd), (&raw const addr).cast(), len) != 0 {
            return Err(std::io::Error::last_os_error());
        }
        AsyncFd::register_with_interest(fd, Interest::READABLE).map_err(|e| std::io::Error::other(e.to_string()))
    }
}

/// Calls `changed` a moment after the graphics card reports something, which
/// catches screens KWin leaves off (the script sees only those that are on).
pub async fn watch_hotplug(changed: impl Fn()) {
    let socket = match uevents() {
        Ok(s) => s,
        Err(e) => return tracing::warn!("no hotplug events: {e}"),
    };
    let mut buffer = [0u8; 4096];
    let mut drm = false;
    loop {
        // Quiet for a second after a drm event: KWin has caught up.
        let ready = tokio::time::timeout(Duration::from_secs(if drm { 1 } else { 86400 }), socket.readable()).await;
        let Ok(ready) = ready else {
            if std::mem::take(&mut drm) {
                changed();
            }
            continue;
        };
        let Ok(mut ready) = ready else { return };
        let read = ready.try_io(|fd| {
            // SAFETY: reading into our own buffer, its length given.
            let n = unsafe { libc::recv(std::os::fd::AsRawFd::as_raw_fd(fd.get_ref()), buffer.as_mut_ptr().cast(), buffer.len(), 0) };
            if n < 0 { Err(std::io::Error::last_os_error()) } else { Ok(n as usize) }
        });
        if let Ok(Ok(n)) = read {
            drm |= buffer[..n].split(|b| *b == 0).any(|field| field == b"SUBSYSTEM=drm");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mode(id: &str, width: i32, height: i32, refresh_rate: f64) -> Mode {
        Mode { id: id.into(), refresh_rate, size: Size { width, height } }
    }

    fn screen(name: &str, enabled: bool, x: i32) -> Screen {
        Screen {
            name: name.into(),
            connected: true,
            enabled,
            priority: 2,
            scale: 1.0,
            pos: Pos { x, y: 0 },
            current_mode_id: "1".into(),
            preferred_modes: vec!["1".into()],
            modes: vec![mode("1", 1920, 1080, 60.0), mode("2", 1920, 1080, 143.98), mode("3", 1280, 720, 60.0)],
            vrr_policy: None,
        }
    }

    fn cfg(name: &str) -> OutputConfig {
        OutputConfig { name: name.into(), ..Default::default() }
    }

    fn run(screens: Vec<Screen>, config: &[OutputConfig], lid: bool) -> Vec<String> {
        plan(&Screens { outputs: screens }, config, &|_| String::new(), lid, false)
    }

    #[test]
    fn the_users_setup() {
        // The panel off, the monitor at 143 Hz.
        let config = [
            OutputConfig { enabled: Some(false), ..cfg("eDP-1") },
            OutputConfig { mode: Some("1920x1080@143".into()), primary: Some(true), ..cfg("HDMI-A-1") },
        ];
        let got = run(vec![screen("eDP-1", true, 0), screen("HDMI-A-1", true, 1920)], &config, false);
        for want in ["output.eDP-1.disable", "output.HDMI-A-1.mode.2", "output.HDMI-A-1.position.0,0", "output.HDMI-A-1.priority.1"] {
            assert!(got.iter().any(|a| a == want), "{want} not in {got:?}");
        }
    }

    #[test]
    fn never_no_screen() {
        let config = [OutputConfig { enabled: Some(false), ..cfg("eDP-1") }];
        // The monitor was unplugged: the disabled panel comes back.
        let got = run(vec![screen("eDP-1", false, 0)], &config, false);
        assert_eq!(got[0], "output.eDP-1.enable");
        // And a configured-off only screen that is on stays on.
        assert!(run(vec![screen("eDP-1", true, 0)], &config, false).is_empty());
    }

    #[test]
    fn nothing_to_do_is_no_arguments() {
        let mut hdmi = screen("HDMI-A-1", true, 0);
        hdmi.current_mode_id = "2".into();
        hdmi.priority = 1;
        let config = [OutputConfig { mode: Some("1920x1080".into()), primary: Some(true), ..cfg("HDMI-A-1") }];
        assert_eq!(run(vec![hdmi], &config, false), Vec::<String>::new());
    }

    #[test]
    fn closed_lid_turns_the_panel_off_only_with_another_screen() {
        let both = vec![screen("eDP-1", true, 0), screen("HDMI-A-1", true, 1920)];
        assert_eq!(run(both, &[], true), ["output.eDP-1.disable", "output.HDMI-A-1.position.0,0"]);
        assert!(run(vec![screen("eDP-1", true, 0)], &[], true).is_empty());
    }

    #[test]
    fn scale_position_and_vrr() {
        let config = [OutputConfig { scale: Some(1.5), position: Some((0, 900)), vrr: Some(true), ..cfg("eDP-1") }];
        let mut s = screen("eDP-1", true, 0);
        s.vrr_policy = Some(0);
        assert_eq!(run(vec![s], &config, false), ["output.eDP-1.scale.1.5", "output.eDP-1.vrrpolicy.automatic", "output.eDP-1.position.0,900"]);
    }
}
