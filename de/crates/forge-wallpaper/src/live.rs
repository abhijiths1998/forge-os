//! Live wallpapers (wallpapers.toml `[live]`): a GLSL shader or a looping
//! video, drawn by forge-livewall on the background layer of every screen.
//! This side keeps the settings and starts or stops it (a systemd user unit,
//! forge-livewall.service, so it comes back at login and after a crash).
//!
//! Shaders: `<name>.frag` in ~/.local/share/forge/livewall (yours) and
//! /usr/share/forge/livewall (Forge's), or `$FORGE_LIVEWALL_DATA`.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::{Settings, current, home};

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(default)]
pub struct Live {
    /// Empty: off. A shader's name ("aurora"), a .frag file, or a video.
    pub source: String,
    /// Frames a second (30; 60 if asked).
    pub fps: u32,
    /// Shaders draw at this fraction of the screen and are scaled up.
    pub scale: f32,
    /// The still wallpaper before the live one, put back when it's off.
    pub previous: Option<String>,
    pub pause_fullscreen: bool,
    pub pause_games: bool,
    /// Pause when unplugged, or when the battery is below `battery_below` %.
    pub pause_on_battery: bool,
    pub battery_below: u32,
    /// Pause on the power-saver profile.
    pub pause_low_power: bool,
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
            battery_below: 20,
            pause_low_power: true,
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
    systemctl(&["restart", "forge-livewall.service"])
}

/// Turns it off, and puts the still wallpaper from before back.
pub fn stop() -> Result<(), String> {
    let mut s = Settings::load();
    let previous = s.live.previous.take();
    s.live.source.clear();
    s.save()?;
    let stopped = systemctl(&["stop", "forge-livewall.service"]);
    if let Some(p) = previous.filter(|p| std::path::Path::new(p).is_file()) {
        crate::set(&p)?;
    }
    stopped
}
