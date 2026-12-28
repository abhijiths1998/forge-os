//! A mould and a feature (one format), and what may be in them. Everything is
//! checked the same way whether the user made it or it came from elsewhere.

use std::collections::BTreeMap;

use forge_ipc::{Binding, Config, ShellAction};
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Mould {
    pub name: String,
    pub icon: String,
    pub description: String,
    /// Arch packages wanted. Mould never installs them by itself.
    pub packages: Vec<String>,
    /// Anvil set ids.
    pub anvil: Vec<String>,
    /// Desktop ids to open when switching.
    pub apps: Vec<String>,
    /// A Focus profile to switch on.
    pub focus: Option<String>,
    /// Feature ids.
    pub features: Vec<String>,
    pub theme: Theme,
    /// forge.toml values, by section.
    pub forge: toml::Table,
    /// "Super+F9" = "spawn smithy".
    pub shortcuts: BTreeMap<String, String>,
    #[serde(rename = "command")]
    pub commands: Vec<Command>,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Theme {
    pub dark: Option<bool>,
    pub accent: Option<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Command {
    pub run: String,
    pub why: String,
}

pub const ICONS: &[&str] = &["code", "book", "game", "brush", "leaf", "briefcase", "music", "moon", "star"];
const MAX_LIST: usize = 100;

/// What a mould may set, and how far. Nothing here runs a program, names a
/// file, or weakens the lock screen.
enum Kind {
    Bool,
    Int(i64, i64),
    Num(f64, f64),
    Color,
    OneOf(&'static [&'static str]),
    Apps,
    Names,
    Workspaces,
}

fn kind(key: &str) -> Option<Kind> {
    use Kind::*;
    Some(match key {
        "appearance.dark" => Bool,
        "appearance.accent" => Color,
        "appearance.corner_radius" => Int(0, 32),
        "appearance.border_width" => Int(0, 6),
        "appearance.gaps" => Int(0, 48),
        "appearance.cursor_size" => Int(16, 64),
        "effects.animations" | "effects.blur" | "effects.shadows" | "effects.rounded_corners" => Bool,
        "effects.animation_speed" => Num(0.25, 3.0),
        "effects.dim_inactive" => Num(0.0, 0.6),
        "panel.style" => OneOf(&["still-water", "classic", "floating", "islands", "pills", "minimal"]),
        "panel.position" => OneOf(&["top", "bottom"]),
        "panel.height" => Int(24, 64),
        "panel.show_system_stats" | "panel.show_temperature" | "panel.clock_24h" | "panel.clock_seconds" | "panel.shortcut_dock" => Bool,
        "panel.pinned" | "dock.pinned" => Apps,
        "dock.enabled" | "dock.autohide" => Bool,
        "dock.icon_size" => Int(24, 96),
        "workspaces.count" => Int(1, 10),
        "workspaces.names" => Names,
        "workspaces.tiled" => Workspaces,
        "general.focus_follows_mouse" | "general.hot_corner" | "general.snap_to_edges" => Bool,
        _ => return None,
    })
}

/// Text that looks like what it is: no control, hidden or reordering
/// characters.
pub fn plain(s: &str, max: usize) -> bool {
    s.chars().count() <= max
        && !s.chars().any(|c| {
            c.is_control() || matches!(c, '\u{ad}' | '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}' | '\u{e0000}'..='\u{e007f}')
        })
}

pub fn valid_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 48 && !id.starts_with('-') && id.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

pub fn slug(name: &str) -> String {
    let s: String = name.to_lowercase().chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
    let s = s.split('-').filter(|p| !p.is_empty()).collect::<Vec<_>>().join("-");
    let s: String = s.chars().take(40).collect();
    let s = s.trim_end_matches('-').to_string();
    if s.is_empty() { "mould".into() } else { s }
}

fn valid_package(n: &str) -> bool {
    !n.is_empty() && n.len() <= 128 && !n.starts_with(['-', '.']) && n.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || "@._+-".contains(c))
}

/// A Focus profile's name, as hearthctl takes it.
fn valid_profile(n: &str) -> bool {
    !n.trim().is_empty() && n.len() <= 40 && !n.starts_with('-') && n.chars().all(|c| c.is_alphanumeric() || " _-".contains(c))
}

pub fn valid_app(id: &str) -> bool {
    !id.is_empty() && id.len() <= 128 && !id.starts_with(['-', '.']) && id.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c))
}

/// A combo as the compositor reads it: which modifiers, and the key (the last
/// one named, whatever its case).
fn combo(s: &str) -> (u8, String) {
    let (mut mods, mut key) = (0, String::new());
    for part in s.split('+').map(|p| p.trim().to_ascii_lowercase()).filter(|p| !p.is_empty()) {
        match part.as_str() {
            "super" | "logo" | "mod4" | "win" | "meta" => mods |= 1,
            "ctrl" | "control" => mods |= 2,
            "alt" | "mod1" => mods |= 4,
            "shift" => mods |= 8,
            _ => {
                key = match part.replace('_', "").as_str() {
                    "prior" => "pageup".into(),
                    "next" => "pagedown".into(),
                    other => other.into(),
                }
            }
        }
    }
    (mods, key)
}

/// A key given by number ("0x6c", "U006C") would slip past the names below.
fn by_number(s: &str) -> bool {
    let key = combo(s).1;
    key.starts_with("0x") || key.strip_prefix('u').is_some_and(|n| n.len() >= 3 && n.chars().all(|c| c.is_ascii_hexdigit()))
}

/// Keys a mould may not give another job: what locks or logs out (by default,
/// or in the user's own forge.toml), and the ways out the compositor keeps.
fn guarded(keys: &str, action: &str) -> bool {
    let (mods, key) = combo(keys);
    let function = key.strip_prefix('f').and_then(|n| n.parse::<u8>().ok()).is_some_and(|n| (1..=12).contains(&n));
    if key.starts_with("xf86switchvt") || key == "xf86poweroff" || (mods & 6 == 6 && (key == "backspace" || function)) {
        return true;
    }
    let wanted = Binding::parse(action);
    forge_ipc::config_io::default_keybinds().into_iter().chain(Config::load().0.keybinds).any(|k| {
        let held = Binding::parse(&k.action);
        matches!(held, Some(Binding::Lock | Binding::Quit | Binding::Shell(ShellAction::TogglePowerMenu)))
            && combo(&k.combo) == (mods, key.clone())
            && wanted != held
    })
}

/// Whether a shortcut's action starts a program.
pub fn runs(action: &str) -> bool {
    !matches!(
        Binding::parse(action),
        Some(
            Binding::Close
                | Binding::Maximize
                | Binding::Minimize
                | Binding::Fullscreen
                | Binding::Snap(_)
                | Binding::Workspace(_)
                | Binding::MoveToWorkspace(_)
                | Binding::NextWorkspace
                | Binding::PrevWorkspace
                | Binding::ToggleTiling
                | Binding::Lock
                | Binding::Screenshot
                | Binding::ScreenshotRegion
                | Binding::Shell(_)
        )
    )
}

/// The `[forge]` sections as dotted keys, the theme included.
pub fn forge_keys(m: &Mould) -> Vec<(String, toml::Value)> {
    let mut out = Vec::new();
    for (section, value) in &m.forge {
        match value.as_table() {
            Some(t) => out.extend(t.iter().map(|(k, v)| (format!("{section}.{k}"), v.clone()))),
            None => out.push((section.clone(), value.clone())),
        }
    }
    if let Some(dark) = m.theme.dark {
        out.push(("appearance.dark".into(), dark.into()));
    }
    if let Some(a) = &m.theme.accent {
        out.push(("appearance.accent".into(), a.clone().into()));
    }
    out
}

fn color(s: &str) -> bool {
    s.len() == 7 && s.starts_with('#') && s[1..].chars().all(|c| c.is_ascii_hexdigit())
}

fn check_value(key: &str, v: &toml::Value) -> Result<(), String> {
    let kind = kind(key).ok_or_else(|| format!("a mould may not set {key:?}"))?;
    let list = |f: &dyn Fn(&toml::Value) -> bool| v.as_array().is_some_and(|a| a.len() <= MAX_LIST && a.iter().all(f));
    let ok = match kind {
        Kind::Bool => v.is_bool(),
        Kind::Int(a, b) => v.as_integer().is_some_and(|n| (a..=b).contains(&n)),
        Kind::Num(a, b) => v.as_float().or_else(|| v.as_integer().map(|n| n as f64)).is_some_and(|n| n >= a && n <= b),
        Kind::Color => v.as_str().is_some_and(color),
        Kind::OneOf(all) => v.as_str().is_some_and(|s| all.contains(&s)),
        Kind::Apps => list(&|x| x.as_str().is_some_and(valid_app)),
        Kind::Names => list(&|x| x.as_str().is_some_and(|s| plain(s, 30))),
        Kind::Workspaces => list(&|x| x.as_integer().is_some_and(|n| (1..=10).contains(&n))),
    };
    if ok { Ok(()) } else { Err(format!("{key} cannot be {}", v.to_string().chars().take(60).collect::<String>())) }
}

impl Mould {
    pub fn check(&self) -> Result<(), String> {
        let fail = |m: &str| Err(m.to_string());
        if self.name.trim().is_empty() || !plain(&self.name, 60) {
            return fail("the name must be 1 to 60 ordinary characters");
        }
        if !plain(&self.description, 300) {
            return fail("the description has hidden characters or is too long");
        }
        if !self.icon.is_empty() && !ICONS.contains(&self.icon.as_str()) {
            return fail("unknown icon");
        }
        if [self.packages.len(), self.anvil.len(), self.apps.len(), self.features.len(), self.shortcuts.len(), self.commands.len()].iter().any(|n| *n > MAX_LIST) {
            return fail("too many entries");
        }
        if let Some(p) = self.packages.iter().find(|p| !valid_package(p)) {
            return Err(format!("{p:?} is not a package name"));
        }
        if self.anvil.iter().chain(&self.features).any(|i| !valid_id(i)) {
            return fail("a set or feature id is not an id");
        }
        if self.apps.iter().any(|a| !valid_app(a)) {
            return fail("an app is not a desktop id");
        }
        if self.focus.as_deref().is_some_and(|f| !valid_profile(f)) {
            return fail("the focus profile is not a profile name");
        }
        if self.theme.accent.as_deref().is_some_and(|a| !color(a)) {
            return fail("the accent is not a colour");
        }
        for (key, value) in forge_keys(self) {
            check_value(&key, &value)?;
        }
        for (combo, action) in &self.shortcuts {
            if combo.is_empty() || combo.len() > 40 || !combo.chars().all(|c| c.is_ascii_alphanumeric() || c == '+' || c == '_') || by_number(combo) {
                return Err(format!("{combo:?} is not a key combination"));
            }
            if !plain(action, 200) || Binding::parse(action).is_none() {
                return Err(format!("{combo}: not an action Forge knows"));
            }
            if guarded(combo, action) {
                return Err(format!("{combo} locks, logs out or gets you out of a stuck screen; a mould may not change it"));
            }
        }
        if self.commands.iter().any(|c| c.run.trim().is_empty() || !plain(&c.run, 500) || !plain(&c.why, 200)) {
            return fail("a command is empty, too long or has hidden characters");
        }
        // The values must make a config Forge can read.
        let mut table = toml::Table::try_from(Config::default()).map_err(|e| e.to_string())?;
        for (key, value) in forge_keys(self) {
            crate::set(&mut table, &key, Some(value));
        }
        table.try_into::<Config>().map_err(|e| e.to_string()).map(drop)
    }
}
