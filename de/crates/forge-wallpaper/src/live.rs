//! Live wallpapers (wallpapers.toml `[live]`): a GLSL shader or a looping
//! video, drawn by forge-livewall on the background layer of every screen.
//! This side keeps the settings and starts or stops it (a systemd user unit,
//! forge-livewall.service, so it comes back at login and after a crash).
//!
//! Shaders: `<name>.frag` in ~/.local/share/forge/livewall (yours) and
//! /usr/share/forge/livewall (Forge's), or `$FORGE_LIVEWALL_DATA`.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::{Settings, current, home};

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(default)]
pub struct Live {
    /// Empty: off. A shader's name ("aurora"), a .frag file, or a video.
    pub source: String,
    /// Frames a second (30; 60 if asked).
    pub fps: u32,
    /// Shaders draw at this fraction of the screen (0.1-2) and are scaled to it.
    pub scale: f32,
    /// The still wallpaper before the live one, put back when it's off.
    pub previous: Option<String>,
    pub pause_fullscreen: bool,
    pub pause_games: bool,
    /// Pause whenever unplugged.
    pub pause_on_battery: bool,
    /// Pause on battery once it is below `battery_below` %.
    pub pause_low_battery: bool,
    pub battery_below: u32,
    /// Pause on the power-saver profile.
    pub pause_low_power: bool,
    /// Where you are, "lat,lon", for shaders with a sun and moon. Unset: the
    /// timezone's city.
    pub place: Option<String>,
}

impl Default for Live {
    fn default() -> Self {
        Live {
            source: String::new(),
            fps: 30,
            scale: 0.5,
            previous: None,
            pause_fullscreen: true,
            pause_games: true,
            pause_on_battery: false,
            pause_low_battery: true,
            battery_below: 20,
            pause_low_power: true,
            place: None,
        }
    }
}

/// "lat,lon" in degrees, north and east positive.
pub fn parse_place(s: &str) -> Result<(f64, f64), String> {
    let bad = || format!("{s}: a place is lat,lon (such as 12.97,77.59), lat -90 to 90 and lon -180 to 180");
    let (lat, lon) = s.split_once(',').ok_or_else(bad)?;
    let (lat, lon) = (lat.trim().parse::<f64>().map_err(|_| bad())?, lon.trim().parse::<f64>().map_err(|_| bad())?);
    if (-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon) { Ok((lat, lon)) } else { Err(bad()) }
}

// Why it isn't drawing although it is on (a shader that won't compile, a GPU
// too slow): forge-livewall's word to hearthctl and Patina.

fn status_file() -> PathBuf {
    let run = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    run.join("forge/livewall-status")
}

pub fn set_status(why: Option<&str>) {
    match why {
        Some(why) => {
            let _ = crate::write_atomic(&status_file(), why.lines().next().unwrap_or("").as_bytes());
        }
        None => {
            let _ = std::fs::remove_file(status_file());
        }
    }
}

pub fn status() -> Option<String> {
    std::fs::read_to_string(status_file()).ok().filter(|s| !s.is_empty())
}

/// This computer's tier and whether it is in monster mode (apps/forge-tier).
pub fn tier() -> Option<(u64, bool)> {
    let file = std::env::var_os("FORGE_TIER_FILE").unwrap_or_else(|| "/etc/forge/tier.json".into());
    parse_tier(&std::fs::read_to_string(file).ok()?)
}

fn parse_tier(text: &str) -> Option<(u64, bool)> {
    let v: serde_json::Value = serde_json::from_str(text).ok()?;
    let tier = v["tier"].as_u64()?;
    Some((tier, tier == 4 && v["monster"].as_bool() == Some(true)))
}

// The poster: a frame of the live wallpaper set as the still one.

fn poster_dir() -> PathBuf {
    let dir = forge_palette::cache_dir();
    let _ = std::fs::create_dir_all(&dir);
    std::fs::canonicalize(&dir).unwrap_or(dir)
}

fn is_poster_name(p: &Path) -> bool {
    p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with("live-poster-") && n.ends_with(".png"))
}

/// Is the still wallpaper one of the posters (not a picture set since)?
pub fn poster_is_current() -> bool {
    current().is_some_and(|p| is_poster_name(&p) && p.parent() == Some(poster_dir().as_path()))
}

/// One of this process's two poster names, ready to be written.
pub fn poster_path(second: bool) -> PathBuf {
    let path = poster_dir().join(format!("live-poster-{}-{}.png", std::process::id(), if second { "b" } else { "a" }));
    forget(&path);
    path
}

/// Drops what the cache keeps about a picture that is going.
fn forget(path: &Path) {
    let Some(key) = forge_palette::file_key(path) else { return };
    for name in [format!("palette-{key}.json"), format!("thumb-{key}.png")] {
        let _ = std::fs::remove_file(forge_palette::cache_dir().join(name));
    }
}

/// Makes `poster` the still wallpaper. A `refresh` only replaces an earlier
/// poster (`false` if something else is up). Light or dark stays as the user
/// has it unless the new poster's brightness differs from the last one's.
pub fn show_poster(poster: &Path, refresh: bool) -> Result<bool, String> {
    let ours = poster_is_current();
    if refresh && !ours {
        return Ok(false);
    }
    if let Some(old) = current().filter(|_| ours) {
        keep_mode(&old, poster)?;
    }
    crate::set(&poster.display().to_string())?;
    Ok(true)
}

/// "followWallpaperBrightness" moves the mode when the picture changes: a
/// newer poster as bright as the old one doesn't count.
fn keep_mode(old: &Path, new: &Path) -> Result<(), String> {
    use serde_json::Value;
    let mut theme = crate::read_theme();
    let on = |k: &str| theme.get(k).and_then(Value::as_bool) == Some(true);
    if !on("accentFromWallpaper") || !on("followWallpaperBrightness") {
        return Ok(());
    }
    if theme.get("wallpaperBrightnessOf").and_then(Value::as_str) != Some(&old.display().to_string()) {
        return Ok(());
    }
    if crate::palette(old)?.mostly_dark != crate::palette(new)?.mostly_dark {
        return Ok(());
    }
    // The state file first: whoever sees the theme change reads it.
    crate::write_atomic(&crate::state_file(), format!("{}\n", new.display()).as_bytes())?;
    theme.insert("wallpaperBrightnessOf".into(), Value::String(new.display().to_string()));
    let text = serde_json::to_string_pretty(&Value::Object(theme)).map_err(|e| e.to_string())? + "\n";
    crate::write_atomic(&crate::theme_file(), text.as_bytes())
}

/// Deletes older posters, but never `newest`, the one on screen or the one to
/// go back to.
pub fn prune_posters(newest: &Path) {
    let mut keep = vec![newest.to_path_buf()];
    keep.extend(current());
    keep.extend(Settings::load().live.previous.map(PathBuf::from));
    prune_in(&poster_dir(), &keep);
}

fn prune_in(dir: &Path, keep: &[PathBuf]) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for p in entries.flatten().map(|e| e.path()) {
        if is_poster_name(&p) && !keep.contains(&p) {
            forget(&p);
            let _ = std::fs::remove_file(p);
        }
    }
}

pub fn shader_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(d) = std::env::var_os("FORGE_LIVEWALL_DATA") {
        dirs.push(PathBuf::from(d));
    }
    let data = std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| home().join(".local/share"));
    dirs.push(data.join("forge/livewall"));
    dirs.push(PathBuf::from("/usr/share/forge/livewall"));
    dirs
}

/// The shaders by name (yours first on a clash).
pub fn shaders() -> Vec<(String, PathBuf)> {
    let mut out: Vec<(String, PathBuf)> = Vec::new();
    for d in shader_dirs() {
        let Ok(entries) = std::fs::read_dir(&d) else { continue };
        let mut found: Vec<(String, PathBuf)> = entries
            .flatten()
            .filter_map(|e| {
                let p = e.path();
                if p.extension()? != "frag" {
                    return None;
                }
                Some((p.file_stem()?.to_string_lossy().into_owned(), p))
            })
            .collect();
        found.sort();
        for (n, p) in found {
            if !out.iter().any(|(m, _)| *m == n) {
                out.push((n, p));
            }
        }
    }
    out
}

/// What `source` is: a shader file or a video file.
pub enum Kind {
    Shader(PathBuf),
    Video(PathBuf),
}

pub fn resolve(source: &str) -> Result<Kind, String> {
    if let Some((_, p)) = shaders().into_iter().find(|(n, _)| n == source) {
        return Ok(Kind::Shader(p));
    }
    let p = PathBuf::from(source);
    if !p.is_file() {
        return Err(format!("{source}: no such shader or file (hearthctl wallpaper live list)"));
    }
    Ok(if p.extension().is_some_and(|e| e == "frag") { Kind::Shader(p) } else { Kind::Video(p) })
}

fn systemctl(args: &[&str]) -> Result<(), String> {
    let out = std::process::Command::new("systemctl").arg("--user").args(args).output().map_err(|e| e.to_string())?;
    if out.status.success() { Ok(()) } else { Err(String::from_utf8_lossy(&out.stderr).trim().to_string()) }
}

/// Turns the live wallpaper on with `source` (and starts or restarts it).
pub fn start(source: &str) -> Result<(), String> {
    resolve(source)?;
    let mut s = Settings::load();
    if s.live.source.is_empty() {
        s.live.previous = current().map(|p| p.display().to_string());
    }
    s.live.source = source.to_string();
    s.save()?;
    set_status(None);
    systemctl(&["restart", "forge-livewall.service"])
}

/// Turns it off, and puts the still wallpaper from before back.
pub fn stop() -> Result<(), String> {
    let mut s = Settings::load();
    let previous = s.live.previous.take();
    s.live.source.clear();
    s.save()?;
    set_status(None);
    let stopped = systemctl(&["stop", "forge-livewall.service"]);
    if let Some(p) = previous.filter(|p| std::path::Path::new(p).is_file()) {
        crate::set(&p)?;
    }
    stopped
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn places_are_checked() {
        assert_eq!(parse_place("12.97,77.59"), Ok((12.97, 77.59)));
        assert_eq!(parse_place(" -33.87 , 151.21 "), Ok((-33.87, 151.21)));
        for bad in ["", "12", "91,0", "0,181", "a,b", "nan,0", "1,2,3"] {
            assert!(parse_place(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn monster_mode_is_tier_fours() {
        assert_eq!(parse_tier(r#"{"tier":4,"monster":true}"#), Some((4, true)));
        assert_eq!(parse_tier(r#"{"tier":3,"monster":true}"#), Some((3, false)));
        assert_eq!(parse_tier(r#"{"tier":1}"#), Some((1, false)));
        assert_eq!(parse_tier("{}"), None);
        assert_eq!(parse_tier("no"), None);
    }

    #[test]
    fn old_posters_go_and_kept_ones_stay() {
        let dir = std::env::temp_dir().join(format!("forge-posters-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = |n: &str| dir.join(n);
        for n in ["live-poster-1.png", "live-poster-2-a.png", "live-poster-2-b.png", "live-poster-3-a.png", "thumb-x.png"] {
            std::fs::write(file(n), "x").unwrap();
        }
        prune_in(&dir, &[file("live-poster-2-b.png"), file("live-poster-3-a.png")]);
        let mut left: Vec<String> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
        left.sort();
        assert_eq!(left, ["live-poster-2-b.png", "live-poster-3-a.png", "thumb-x.png"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
