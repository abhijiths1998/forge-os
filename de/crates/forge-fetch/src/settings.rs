//! Where forge-fetch finds things and what it remembers: the data folders
//! (presets, logos), ~/.config/forge/fetch.toml (the default preset) and the
//! colours forge-theme-sync writes for it.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default()
}

pub fn config_dir() -> PathBuf {
    std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from).unwrap_or_else(|| home().join(".config")).join("forge")
}

pub fn cache_dir() -> PathBuf {
    std::env::var_os("XDG_CACHE_HOME").map(PathBuf::from).unwrap_or_else(|| home().join(".cache")).join("forge/fetch")
}

/// The folders holding `fastfetch/` (presets) and `logos/`, most important
/// first: `$FORGE_FETCH_DATA` (a checkout's data/), the user's, the system's.
pub fn data_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(d) = std::env::var_os("FORGE_FETCH_DATA") {
        dirs.push(PathBuf::from(d));
    }
    dirs.push(user_data_dir());
    dirs.push(PathBuf::from("/usr/share/forge"));
    dirs
}

/// ~/.local/share/forge: the user's own presets and logos.
pub fn user_data_dir() -> PathBuf {
    std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| home().join(".local/share")).join("forge")
}

/// ~/.config/forge/fetch.toml.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(default)]
pub struct FetchConfig {
    /// glass, minimal or ascii (or any forge-<name>.jsonc in a data folder).
    pub preset: String,
    /// Which logo comes next: sequence, random, match or fixed:NAME (pool.rs).
    pub logo: String,
}

impl Default for FetchConfig {
    fn default() -> Self {
        FetchConfig { preset: "glass".into(), logo: "sequence".into() }
    }
}

impl FetchConfig {
    pub fn path() -> PathBuf {
        config_dir().join("fetch.toml")
    }

    /// The file, or the defaults if it's missing or broken.
    pub fn load() -> Self {
        std::fs::read_to_string(Self::path()).ok().and_then(|s| toml::from_str(&s).ok()).unwrap_or_default()
    }

    pub fn save(&self) -> Result<(), String> {
        let path = Self::path();
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
        }
        let text = toml::to_string(self).map_err(|e| e.to_string())?;
        std::fs::write(&path, format!("# forge-fetch's settings: `forge-fetch --default PRESET` and\n# `forge-fetch --logo-mode sequence|random|match|fixed:NAME` write them.\n{text}"))
            .map_err(|e| format!("{}: {e}", path.display()))
    }
}

/// Every preset (forge-<name>.jsonc) in the data folders, by name; a user's
/// file wins over the system's of the same name.
pub fn presets() -> Vec<(String, PathBuf)> {
    let mut out: Vec<(String, PathBuf)> = Vec::new();
    for dir in data_dirs() {
        let Ok(entries) = std::fs::read_dir(dir.join("fastfetch")) else { continue };
        let mut found: Vec<(String, PathBuf)> = entries
            .flatten()
            .filter_map(|e| {
                let name = e.file_name().to_string_lossy().into_owned();
                let preset = name.strip_prefix("forge-")?.strip_suffix(".jsonc")?.to_string();
                Some((preset, e.path()))
            })
            .collect();
        found.sort();
        for (name, path) in found {
            if !out.iter().any(|(n, _)| *n == name) {
                out.push((name, path));
            }
        }
    }
    out
}

pub fn find_preset(name: &str) -> Option<PathBuf> {
    presets().into_iter().find(|(n, _)| n == name).map(|(_, p)| p)
}

/// A colour for the fetch: what fastfetch is told (`#rrggbb` or an SGR code
/// such as "90") and the escape forge-fetch draws box edges with.
#[derive(Debug, Clone, PartialEq)]
pub enum Colour {
    Rgb(u8, u8, u8),
    Sgr(String),
}

impl Colour {
    pub fn parse_hex(s: &str) -> Option<Colour> {
        let h = s.strip_prefix('#')?;
        if h.len() != 6 || !h.chars().all(|c| c.is_ascii_hexdigit()) {
            return None;
        }
        let b = |i: usize| u8::from_str_radix(&h[i..i + 2], 16).ok();
        Some(Colour::Rgb(b(0)?, b(2)?, b(4)?))
    }

    /// For fastfetch's display.color.
    pub fn spec(&self) -> String {
        match self {
            Colour::Rgb(r, g, b) => format!("#{r:02x}{g:02x}{b:02x}"),
            Colour::Sgr(s) => s.clone(),
        }
    }

    pub fn escape(&self) -> String {
        match self {
            Colour::Rgb(r, g, b) => format!("\x1b[38;2;{r};{g};{b}m"),
            Colour::Sgr(s) => format!("\x1b[{s}m"),
        }
    }
}

/// The fetch's colours: titles in the accent, keys and box edges dim.
#[derive(Debug, Clone, PartialEq)]
pub struct Colours {
    pub accent: Colour,
    pub dim: Colour,
}

/// ~/.config/forge/fastfetch/colors.jsonc (forge-theme-sync's fastfetch
/// target, made from theme.json and the terminal palette); without it, the
/// accent from theme.json and the terminal's own bright black.
pub fn colours() -> Colours {
    let from_sync = std::fs::read_to_string(config_dir().join("fastfetch/colors.jsonc"))
        .ok()
        .and_then(|t| serde_json::from_str::<serde_json::Value>(&crate::jsonc::strip(&t)).ok());
    let pick = |v: &Option<serde_json::Value>, k: &str| v.as_ref()?.get(k)?.as_str().and_then(Colour::parse_hex);
    let theme = read_theme();
    let theme_accent = theme.as_ref().and_then(|t| t.get("accent")?.as_str().and_then(Colour::parse_hex));
    Colours {
        accent: pick(&from_sync, "accent").or(theme_accent).unwrap_or(Colour::Rgb(0x7f, 0x8e, 0xf5)),
        dim: pick(&from_sync, "dim").unwrap_or(Colour::Sgr("90".into())),
    }
}

/// ~/.config/forge/theme.json, if it's there and is JSON.
pub fn read_theme() -> Option<serde_json::Value> {
    let text = std::fs::read_to_string(config_dir().join("theme.json")).ok()?;
    serde_json::from_str(&text).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn colours_parse() {
        assert_eq!(Colour::parse_hex("#7F8EF5"), Some(Colour::Rgb(0x7f, 0x8e, 0xf5)));
        assert_eq!(Colour::parse_hex("7F8EF5"), None);
        assert_eq!(Colour::parse_hex("#12345g"), None);
        assert_eq!(Colour::Rgb(1, 2, 255).spec(), "#0102ff");
        assert_eq!(Colour::Sgr("90".into()).escape(), "\x1b[90m");
    }

    #[test]
    fn config_round_trip() {
        let c = FetchConfig { preset: "minimal".into(), logo: "fixed:sky-pirate".into() };
        let back: FetchConfig = toml::from_str(&toml::to_string(&c).unwrap()).unwrap();
        assert_eq!(back, c);
        let partial: FetchConfig = toml::from_str("").unwrap();
        assert_eq!(partial.preset, "glass");
        assert_eq!(partial.logo, "sequence");
    }
}
