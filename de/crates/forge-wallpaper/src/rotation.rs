//! Wallpapers that change by themselves (wallpapers.toml `[rotation]` and
//! `[times]`). A systemd user timer runs `hearthctl wallpaper rotate --timer`
//! every 15 minutes and at login `--login`; this decides whether a change is
//! due and which picture, and hearthctl applies it (through hearth-daemon when
//! it runs). Survives reboots (the timer is persistent; "due" is measured
//! from the state file's date).
//!
//! Skipped while the screen is locked, and (each optional) while a window is
//! full screen, while firebrand-daemon holds a game, and during do-not-disturb.
//!
//! A dynamic wallpaper (forge_ipc::wallpapers) changes by itself in the same
//! way when `[times]` and the rotation are off; it is also what a user who
//! never chose a wallpaper gets.
//!
//! `[times]` (morning 06-11, day 11-17, evening 17-21, night 21-06): a picture
//! per part of the day, which wins over the rotation; with `dark_follows`,
//! evening and night are dark and morning and day light.

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::{Settings, current, list, read_theme, state_file, theme_file, write_atomic};

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(default)]
pub struct Rotation {
    /// library, favourites, forge, folder:/path, wallhaven:<words>,
    /// wallhaven-anime:<words> or nasa.
    pub source: String,
    /// shuffle (no repeats until all were shown) or order.
    pub order: String,
    /// off, 15m, 30m, hourly, daily@HH:MM.
    pub interval: String,
    pub on_login: bool,
    pub pause_fullscreen: bool,
    pub pause_games: bool,
    pub pause_dnd: bool,
}

impl Default for Rotation {
    fn default() -> Self {
        Rotation {
            source: "library".into(),
            order: "shuffle".into(),
            interval: "off".into(),
            on_login: false,
            pause_fullscreen: true,
            pause_games: true,
            pause_dnd: false,
        }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone, Default, PartialEq)]
#[serde(default)]
pub struct Times {
    pub morning: Option<String>,
    pub day: Option<String>,
    pub evening: Option<String>,
    pub night: Option<String>,
    pub dark_follows: bool,
}

impl Times {
    fn any(&self) -> bool {
        [&self.morning, &self.day, &self.evening, &self.night].iter().any(|t| t.as_deref().is_some_and(|s| !s.is_empty()))
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Trigger {
    Timer,
    Login,
    /// `rotate --now`: the next one, whatever the interval.
    Now,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Decision {
    Set(String),
    Skip(String),
}

/// The local time, "HH:MM" (date(1) knows the time zone; std doesn't).
fn local_hm() -> (u32, u32) {
    let out = std::process::Command::new("date").arg("+%H:%M").output().ok();
    let text = out.map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string()).unwrap_or_default();
    parse_hm(&text).unwrap_or((12, 0))
}

/// The local hour, for what a dynamic wallpaper shows now.
pub(crate) fn local_hour() -> u32 {
    local_hm().0
}

fn parse_hm(s: &str) -> Option<(u32, u32)> {
    let (h, m) = s.split_once(':')?;
    let (h, m) = (h.parse().ok()?, m.parse().ok()?);
    (h < 24 && m < 60).then_some((h, m))
}

fn runtime_dir() -> PathBuf {
    std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir).join("forge")
}

/// Why a timed change shouldn't happen now, if there's a reason.
pub fn paused(r: &Rotation) -> Option<String> {
    // ForgeDE: the compositor knows; elsewhere, hyprlock / hyprctl.
    let sock = forge_ipc::comp_socket();
    let mut fullscreen = false;
    if sock.exists() {
        if let Ok(mut c) = forge_ipc::Client::connect(&sock, "forge-wallpaper") {
            if let Ok(forge_ipc::Reply::Comp(s)) = c.request(forge_ipc::Request::CompState) {
                if s.locked {
                    return Some("the screen is locked".into());
                }
                fullscreen = s.toplevels.iter().any(|t| t.fullscreen);
            }
        }
    } else {
        if std::process::Command::new("pidof").arg("hyprlock").output().is_ok_and(|o| o.status.success()) {
            return Some("the screen is locked".into());
        }
        if let Ok(o) = std::process::Command::new("hyprctl").args(["activewindow", "-j"]).output() {
            fullscreen = serde_json::from_slice::<Value>(&o.stdout).ok().and_then(|v| v["fullscreen"].as_u64()).is_some_and(|f| f > 0);
        }
    }
    if r.pause_games && runtime_dir().join("thermal-held-by-game").exists() {
        return Some("a game is running".into());
    }
    if r.pause_fullscreen && fullscreen {
        return Some("a window is full screen".into());
    }
    if r.pause_dnd {
        let dnd = state_file().with_file_name("dnd.json");
        let on = std::fs::read_to_string(dnd).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()).and_then(|v| v["enabled"].as_bool());
        if on == Some(true) {
            return Some("do not disturb is on".into());
        }
    }
    None
}

/// Whether `interval` has passed since the last change (`last`), at `hm`.
pub fn due(interval: &str, since_last: Duration, hm: (u32, u32)) -> bool {
    // The timer fires every 15 minutes: a little slack keeps "hourly" hourly.
    let slack = Duration::from_secs(120);
    let every = |mins: u64| since_last.saturating_add(slack) >= Duration::from_secs(mins * 60);
    match interval {
        "15m" => every(15),
        "30m" => every(30),
        "hourly" => every(60),
        i if i.starts_with("daily@") => match parse_hm(&i[6..]) {
            // Once a day, at or after the time.
            Some((h, m)) => {
                let now = hm.0 * 60 + hm.1;
                let at = h * 60 + m;
                let since_at = Duration::from_secs(((now + 1440 - at) % 1440) as u64 * 60);
                now >= at && since_last > since_at
            }
            None => false,
        },
        _ => false,
    }
}

pub use forge_ipc::wallpapers::part_of_day;

fn history_file() -> PathBuf {
    state_file().with_file_name("wallpaper-history")
}

/// The next picture from the rotation's source.
fn next_from(r: &Rotation) -> Result<String, String> {
    if r.source == "nasa" || r.source.starts_with("wallhaven") {
        return next_online(r);
    }
    let all = list(r.source.strip_prefix("folder:").map(Path::new));
    let pool: Vec<String> = all
        .into_iter()
        .filter(|i| match r.source.as_str() {
            "favourites" => i.favourite,
            "forge" => i.cast,
            _ => true,
        })
        .map(|i| i.path)
        .collect();
    if pool.is_empty() {
        return Err(format!("nothing to show from {}", r.source));
    }
    let cur = current().map(|p| p.display().to_string());
    if r.order == "order" {
        let at = cur.and_then(|c| pool.iter().position(|p| *p == c));
        return Ok(pool[at.map(|i| (i + 1) % pool.len()).unwrap_or(0)].clone());
    }
    // Shuffle: none twice until all were shown.
    let mut shown: Vec<String> = std::fs::read_to_string(history_file()).unwrap_or_default().lines().map(str::to_string).collect();
    let mut fresh: Vec<&String> = pool.iter().filter(|p| !shown.contains(p) && Some(*p) != cur.as_ref()).collect();
    if fresh.is_empty() {
        shown.clear();
        fresh = pool.iter().filter(|p| Some(*p) != cur.as_ref()).collect();
        if fresh.is_empty() {
            fresh = pool.iter().collect();
        }
    }
    let roll = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).map(|d| d.as_nanos() as usize).unwrap_or(0);
    let pick = fresh[(roll ^ (roll >> 17)) % fresh.len()].clone();
    shown.push(pick.clone());
    let _ = write_atomic(&history_file(), (shown.join("\n") + "\n").as_bytes());
    Ok(pick)
}

/// NASA's picture of the day, or an unseen one from a saved Wallhaven search.
fn next_online(r: &Rotation) -> Result<String, String> {
    use crate::sources::{Query, download, search};
    let (source, q) = match r.source.split_once(':') {
        Some(("wallhaven-anime", words)) => ("wallhaven", Query { text: words.into(), anime: true, page: 1, at_least: None }),
        Some(("wallhaven", words)) => ("wallhaven", Query { text: words.into(), anime: false, page: 1, at_least: None }),
        _ if r.source == "nasa" => ("nasa", Query { page: 1, ..Default::default() }),
        _ => ("wallhaven", Query { page: 1, ..Default::default() }),
    };
    let items = search(source, &q)?;
    let shown = std::fs::read_to_string(history_file()).unwrap_or_default();
    let item = if source == "nasa" {
        items.first()
    } else {
        items.iter().find(|i| !shown.contains(&format!("{}-{}", i.source, i.id))).or(items.first())
    }
    .ok_or(format!("{source} gave nothing"))?;
    let file = download(item)?;
    let mut lines = shown;
    lines.push_str(&format!("{}-{}\n", item.source, item.id));
    let _ = write_atomic(&history_file(), lines.as_bytes());
    Ok(file.display().to_string())
}

/// What a dynamic wallpaper wants now: it's on screen, or nothing was ever
/// chosen (no state file and no wallpaper in forge.toml), so Still Water.
fn dynamic(hour: u32) -> Option<Decision> {
    use forge_ipc::wallpapers as wp;
    if !forge_ipc::Config::load().0.appearance.wallpaper.is_empty() {
        return None;
    }
    let chosen = std::fs::read_to_string(state_file()).unwrap_or_default();
    let chosen = chosen.trim();
    let folder = if chosen.is_empty() {
        wp::system_dir().join(wp::DEFAULT_DYNAMIC)
    } else {
        wp::dynamic_folder(Path::new(chosen))?
    };
    let target = wp::dynamic_picture(&folder, hour)?.display().to_string();
    Some(if target == chosen { Decision::Skip("already the picture for this time of day".into()) } else { Decision::Set(target) })
}

/// Sets "dark" in theme.json (other fields kept).
fn set_dark(dark: bool) {
    let mut theme = read_theme();
    if theme.get("dark").and_then(Value::as_bool) == Some(dark) {
        return;
    }
    theme.insert("dark".into(), Value::Bool(dark));
    if let Ok(text) = serde_json::to_string_pretty(&Value::Object(theme)) {
        let _ = write_atomic(&theme_file(), (text + "\n").as_bytes());
    }
}

/// What the timer, a login or `--now` should do.
pub fn decide(trigger: Trigger) -> Result<Decision, String> {
    let s = Settings::load();
    let r = &s.rotation;
    if trigger != Trigger::Now {
        if let Some(why) = paused(r) {
            return Ok(Decision::Skip(format!("paused: {why}")));
        }
    }
    let hm = local_hm();
    // The time of day wins when it's set.
    if s.times.any() && trigger != Trigger::Now {
        let part = part_of_day(hm.0);
        if s.times.dark_follows {
            set_dark(matches!(part, "evening" | "night"));
        }
        let want = match part {
            "morning" => &s.times.morning,
            "day" => &s.times.day,
            "evening" => &s.times.evening,
            _ => &s.times.night,
        };
        if let Some(w) = want.as_deref().filter(|w| !w.is_empty()) {
            let target = crate::resolve(w)?.display().to_string();
            return Ok(if current().map(|c| c.display().to_string()) == Some(target.clone()) {
                Decision::Skip(format!("already the {part} picture"))
            } else {
                Decision::Set(target)
            });
        }
    }
    // Then a dynamic wallpaper (Still Water, the default), unless a rotation
    // was asked for.
    if trigger != Trigger::Now && !s.times.any() && r.interval == "off" && !r.on_login {
        if let Some(d) = dynamic(hm.0) {
            return Ok(d);
        }
    }
    let go = match trigger {
        Trigger::Now => true,
        Trigger::Login => r.on_login,
        Trigger::Timer => {
            let since = std::fs::metadata(state_file()).and_then(|m| m.modified()).ok().and_then(|t| SystemTime::now().duration_since(t).ok()).unwrap_or(Duration::MAX);
            due(&r.interval, since, hm)
        }
    };
    if !go {
        return Ok(Decision::Skip(if r.interval == "off" && trigger == Trigger::Timer { "rotation is off".into() } else { "not due yet".into() }));
    }
    next_from(r).map(Decision::Set)
}

#[cfg(test)]
mod tests {
    use super::*;

    const M: u64 = 60;

    #[test]
    fn intervals() {
        let d = |mins: u64| Duration::from_secs(mins * M);
        assert!(due("15m", d(15), (9, 0)));
        assert!(!due("15m", d(10), (9, 0)));
        // The timer is a little early: still hourly.
        assert!(due("hourly", d(59), (10, 0)));
        assert!(!due("hourly", d(40), (10, 0)));
        assert!(!due("off", d(10_000), (10, 0)));
        // Daily at 08:00: at 08:10 if not changed since 08:00; not before 08:00.
        assert!(due("daily@08:00", d(600), (8, 10)));
        assert!(!due("daily@08:00", d(5), (8, 10)));
        assert!(!due("daily@08:00", d(600), (7, 50)));
        assert!(!due("daily@nonsense", d(600), (8, 10)));
        // Never changed before: due, without overflowing.
        assert!(due("hourly", Duration::MAX, (8, 0)));
    }

    #[test]
    fn parts_of_the_day() {
        assert_eq!(part_of_day(6), "morning");
        assert_eq!(part_of_day(12), "day");
        assert_eq!(part_of_day(18), "evening");
        assert_eq!(part_of_day(23), "night");
        assert_eq!(part_of_day(3), "night");
        assert_eq!(parse_hm("07:45"), Some((7, 45)));
        assert_eq!(parse_hm("25:00"), None);
    }
}
