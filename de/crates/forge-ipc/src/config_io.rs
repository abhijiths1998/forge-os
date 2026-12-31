//! forge.toml on disk, key bindings and default-app lookups: the behaviour
//! behind config.rs's plain data (kept apart so the Dart bindings only see data).

use std::path::{Path, PathBuf};

use crate::config::*;

/// The keybinds every install starts with. Every one of them is also a
/// button on the shortcut panel, so none has to be remembered.
pub fn default_keybinds() -> Vec<Keybind> {
    [
        ("Super+Return", "spawn terminal"),
        ("Super+T", "spawn terminal"),
        ("Super+E", "spawn files"),
        ("Super+B", "spawn browser"),
        ("Super+I", "spawn settings"),
        ("Super+Escape", "spawn monitor"),
        ("Super+Space", "launcher"),
        ("Super+A", "quick-settings"),
        ("Super+N", "notifications"),
        ("Super+K", "shortcut-panel"),
        ("Super+D", "widgets"),
        ("Super+Q", "close"),
        ("Alt+F4", "close"),
        ("Super+Up", "maximize"),
        ("Super+Down", "minimize"),
        ("Super+Left", "snap left"),
        ("Super+Right", "snap right"),
        ("Super+F", "fullscreen"),
        ("Super+W", "toggle-tiling"),
        ("Super+L", "lock"),
        ("Super+Tab", "next-workspace"),
        ("Super+Shift+Tab", "prev-workspace"),
        ("Super+1", "workspace 1"),
        ("Super+2", "workspace 2"),
        ("Super+3", "workspace 3"),
        ("Super+4", "workspace 4"),
        ("Super+Shift+1", "move-to-workspace 1"),
        ("Super+Shift+2", "move-to-workspace 2"),
        ("Super+Shift+3", "move-to-workspace 3"),
        ("Super+Shift+4", "move-to-workspace 4"),
        ("Print", "screenshot"),
        ("Super+Shift+S", "screenshot-region"),
        ("Super+G", "spawn arcade"),
        ("Super+Shift+G", "spawn games"),
        ("Super+grave", "spawn meniscus --dropdown"),
        ("Super+V", "spawn tongs"),
        ("Super+period", "spawn tongs emoji"),
        ("Super+H", "spawn bellows toggle"),
        ("Super+S", "spawn striker"),
        ("Ctrl+Alt+Delete", "power-menu"),
        ("Super+Shift+E", "quit"),
    ]
    .into_iter()
    .map(|(k, v)| Keybind { combo: k.to_string(), action: v.to_string() })
    .collect()
}

/// Defaults that came after installs had written their own `[keybinds]`, which
/// replaces the whole default list.
const ADDED_LATER: [&str; 4] = ["Super+V", "Super+period", "Super+H", "Super+S"];

/// A combo however it was written: "shift+super+v" is "Super+Shift+V".
fn same_keys(a: &str, b: &str) -> bool {
    let norm = |s: &str| {
        let mut parts: Vec<String> = s
            .split('+')
            .map(|p| match p.trim().to_ascii_lowercase().as_str() {
                "logo" | "mod4" | "win" | "meta" => "super".into(),
                "control" => "ctrl".into(),
                "mod1" => "alt".into(),
                other => other.to_string(),
            })
            .filter(|p| !p.is_empty())
            .collect();
        parts.sort();
        parts
    };
    norm(a) == norm(b)
}

/// forge.toml's text with the later defaults put under `[keybinds]`, leaving
/// the rest as written; None when there is nothing to add. A key the user has
/// set, and an action they have put on a key of their own, are left alone.
pub fn add_new_keybinds(text: &str) -> Option<String> {
    let table: toml::Table = toml::from_str(text).ok()?;
    let theirs = table.get("keybinds")?.as_table()?;
    let lines: Vec<String> = default_keybinds()
        .into_iter()
        .filter(|new| ADDED_LATER.contains(&new.combo.as_str()))
        .filter(|new| !theirs.iter().any(|(k, v)| same_keys(k, &new.combo) || v.as_str() == Some(&new.action)))
        .map(|new| format!("\"{}\" = \"{}\"\n", new.combo, new.action))
        .collect();
    if lines.is_empty() {
        return None;
    }
    let mut out = String::new();
    let mut added = false;
    for line in text.split_inclusive('\n') {
        out.push_str(line);
        if !added && line.split('#').next().unwrap_or("").trim() == "[keybinds]" {
            if !line.ends_with('\n') {
                out.push('\n');
            }
            lines.iter().for_each(|l| out.push_str(l));
            added = true;
        }
    }
    added.then_some(out)
}

/// Once per install: the later default keys go into a forge.toml that has its
/// own `[keybinds]`. A stamp beside it remembers, so a key taken out
/// afterwards stays out.
fn add_later_keybinds(path: &Path) -> std::io::Result<()> {
    let stamp = path.with_file_name("keybinds-added");
    if stamp.exists() {
        return Ok(());
    }
    let Ok(text) = std::fs::read_to_string(path) else { return Ok(()) };
    // A broken file is tried again when it has been put right.
    if Config::parse(&text).is_err() {
        return Ok(());
    }
    if let Some(new) = add_new_keybinds(&text) {
        crate::save::write_atomic(path, &new)?;
    }
    std::fs::write(stamp, "2.0\n")
}

/// forge.toml's text with `hot_corner = true` turned off, the rest as written;
/// None when it doesn't say so.
pub fn without_hot_corner(text: &str) -> Option<String> {
    let crlf = text.contains("\r\n");
    let mut doc: toml_edit::DocumentMut = text.replace("\r\n", "\n").parse().ok()?;
    let value = doc.get_mut("general")?.get_mut("hot_corner")?.as_value_mut()?;
    if value.as_bool() != Some(true) {
        return None;
    }
    let decor = value.decor().clone();
    *value = false.into();
    *value.decor_mut() = decor;
    let out = doc.to_string();
    Some(if crlf { out.replace('\n', "\r\n") } else { out })
}

/// Once per install: the hot corner was on by default until 2.1, so a file
/// that says `hot_corner = true` says it because the defaults were saved, not
/// by anybody's choice. The stamp is written even with no file to change, so
/// whoever turns it on afterwards keeps it.
pub(crate) fn turn_hot_corner_off(path: &Path) -> std::io::Result<()> {
    let stamp = path.with_file_name("hot-corner-off");
    if stamp.exists() {
        return Ok(());
    }
    match std::fs::read_to_string(path) {
        Ok(text) => {
            // A broken file is tried again when it has been put right.
            if Config::parse(&text).is_err() {
                return Ok(());
            }
            if let Some(new) = without_hot_corner(&text) {
                crate::save::write_atomic(path, &new)?;
            }
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            if let Some(dir) = stamp.parent() {
                std::fs::create_dir_all(dir)?;
            }
        }
        Err(e) => return Err(e),
    }
    std::fs::write(stamp, "2.1\n")
}

/// What a key binding does. Parsed from the right-hand side of `[keybinds]`.
#[derive(Clone, Debug, PartialEq)]
pub enum Binding {
    /// `spawn <cmd>`; a bare default-app name (terminal, files…) is looked up.
    Spawn(String),
    /// `hold <cmd>`: `<cmd> start` as the keys go down, `<cmd> stop` as they
    /// come up (hold to talk).
    Hold(String),
    Close,
    Maximize,
    Minimize,
    Fullscreen,
    Snap(crate::SnapEdge),
    Workspace(u32),
    MoveToWorkspace(u32),
    NextWorkspace,
    PrevWorkspace,
    ToggleTiling,
    Lock,
    Screenshot,
    ScreenshotRegion,
    Quit,
    ReloadConfig,
    Shell(crate::ShellAction),
}

impl Binding {
    pub fn parse(s: &str) -> Option<Binding> {
        use crate::{ShellAction as S, SnapEdge as E};
        let s = s.trim();
        let (verb, arg) = s.split_once(char::is_whitespace).map(|(a, b)| (a, b.trim())).unwrap_or((s, ""));
        Some(match verb {
            "spawn" | "exec" if !arg.is_empty() => Binding::Spawn(arg.to_string()),
            "hold" if !arg.is_empty() => Binding::Hold(arg.to_string()),
            "close" => Binding::Close,
            "maximize" => Binding::Maximize,
            "minimize" => Binding::Minimize,
            "fullscreen" => Binding::Fullscreen,
            "snap" => Binding::Snap(match arg {
                "left" => E::Left,
                "right" => E::Right,
                "top" | "max" => E::Top,
                "top-left" => E::TopLeft,
                "top-right" => E::TopRight,
                "bottom-left" => E::BottomLeft,
                "bottom-right" => E::BottomRight,
                "center" => E::Center,
                "restore" => E::Restore,
                _ => return None,
            }),
            "workspace" => Binding::Workspace(arg.parse().ok()?),
            "move-to-workspace" => Binding::MoveToWorkspace(arg.parse().ok()?),
            "next-workspace" => Binding::NextWorkspace,
            "prev-workspace" => Binding::PrevWorkspace,
            "toggle-tiling" => Binding::ToggleTiling,
            "lock" => Binding::Lock,
            "screenshot" => Binding::Screenshot,
            "screenshot-region" => Binding::ScreenshotRegion,
            "quit" => Binding::Quit,
            "reload-config" => Binding::ReloadConfig,
            "launcher" => Binding::Shell(S::ToggleLauncher),
            "shortcut-panel" => Binding::Shell(S::ToggleShortcutPanel),
            "quick-settings" => Binding::Shell(S::ToggleQuickSettings),
            "notifications" => Binding::Shell(S::ToggleNotifications),
            "power-menu" => Binding::Shell(S::TogglePowerMenu),
            "widgets" => Binding::Shell(S::ToggleWidgets),
            _ => return None,
        })
    }
}

impl DefaultApps {
    /// "terminal" → the configured terminal command; anything else as-is.
    pub fn resolve<'a>(&'a self, name: &'a str) -> &'a str {
        match name {
            "terminal" => &self.terminal,
            "browser" => &self.browser,
            "files" => &self.files,
            "editor" => &self.editor,
            "settings" => &self.settings,
            "monitor" => &self.monitor,
            "thermal" => &self.thermal,
            "theming" => &self.theming,
            "wallpapers" => &self.wallpapers,
            "games" => &self.games,
            "arcade" => &self.arcade,
            "screenshot" => &self.screenshot,
            other => other,
        }
    }

    /// What to try, in order, when a role's configured program isn't
    /// installed (Forge's own apps first, then common desktop ones), so a
    /// shortcut still opens something.
    pub fn fallbacks(name: &str) -> &'static [&'static str] {
        match name {
            "terminal" => &["meniscus", "foot", "kitty", "alacritty", "ghostty", "wezterm", "gnome-terminal", "xterm"],
            "browser" => &["prospector", "firefox", "chromium", "google-chrome-stable", "brave", "xdg-open https://"],
            "files" => &["ingot", "nautilus", "thunar", "nemo", "pcmanfm"],
            "editor" => &["smithy", "code", "codium", "zed", "kate", "gnome-text-editor", "gedit"],
            "settings" => &["temper"],
            "monitor" => &["forge-monitor", "missioncenter", "gnome-system-monitor", "meniscus -e btop", "foot btop"],
            "thermal" => &["quench", "forge-thermal"],
            "theming" => &["patina", "forge-themekit", "temper"],
            "wallpapers" => &["patina --page wallpapers", "temper"],
            "games" => &["firebrand", "steam", "lutris", "heroic"],
            "arcade" => &["cinder", "firebrand", "steam"],
            _ => &[],
        }
    }
}

impl Config {
    pub fn path() -> PathBuf {
        if let Some(p) = std::env::var_os("FORGE_CONFIG") {
            return p.into();
        }
        let base = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))
            .unwrap_or_else(|| PathBuf::from("/tmp"));
        base.join("forge").join("forge.toml")
    }

    pub fn parse(text: &str) -> Result<Config, String> {
        let mut config: Config = toml::from_str(text).map_err(|e| e.to_string())?;
        config.rename_old_ids();
        Ok(config)
    }

    /// Pins and window rules written before 2.0 name the apps as they were.
    fn rename_old_ids(&mut self) {
        let pins = self.dock.pinned.iter_mut().chain(std::iter::once(&mut self.panel.pinned));
        for list in pins {
            let mut seen = std::collections::HashSet::new();
            *list = list.iter().map(|id| crate::legacy::app_id(id)).filter(|id| seen.insert(id.clone())).collect();
        }
        // The old default named the command-line tool, not the app.
        if self.default_apps.thermal == "forge-thermal" {
            self.default_apps.thermal = "quench".into();
        }
        for rule in &mut self.window_rules {
            rule.app_id = crate::legacy::app_id(&rule.app_id);
        }
    }

    /// The config on disk; defaults when missing. A broken file is reported
    /// and the defaults used, so a typo never stops the desktop.
    pub fn load() -> (Config, Option<String>) {
        let path = Self::path();
        match std::fs::read_to_string(&path) {
            Ok(text) => match Self::parse(&text) {
                Ok(c) => {
                    crate::save::remember(path, &c);
                    (c, None)
                }
                Err(e) => (Config::default(), Some(e)),
            },
            Err(_) => (Config::default(), None),
        }
    }

    /// The once-per-install changes to forge.toml, made as the desktop
    /// starts: the later default keys, and the hot corner going off.
    pub fn migrate_keybinds() -> std::io::Result<()> {
        let path = Self::path();
        let corner = turn_hot_corner_off(&path);
        add_later_keybinds(&path)?;
        corner
    }

    pub fn to_toml(&self) -> String {
        toml::to_string_pretty(self).unwrap_or_default()
    }

    /// Saves what changed, leaving comments, key order and unknown keys as
    /// written, atomically. A file that doesn't parse is not written over.
    pub fn save(&self) -> std::io::Result<()> {
        crate::save::save(Self::path(), self)
    }

    pub fn workspace_name(&self, id: u32) -> String {
        self.workspaces.names.get(id as usize - 1).cloned().unwrap_or_else(|| id.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The live ISO's forge.toml (profile/airootfs/root/customize_airootfs.sh)
    /// is only an autostart line: everything else must stay the default.
    #[test]
    fn autostart_only_file_keeps_defaults() {
        let c = Config::parse("autostart = [\"forge-live-installer\"]\n").unwrap();
        assert_eq!(c.autostart, vec!["forge-live-installer".to_string()]);
        assert_eq!(c.keybinds, Config::default().keybinds);
        assert!(!c.keybinds.is_empty());
    }

    #[test]
    fn defaults_roundtrip() {
        let c = Config::default();
        let back = Config::parse(&c.to_toml()).unwrap();
        assert_eq!(c, back);
    }

    #[test]
    fn partial_file() {
        let c = Config::parse("[effects]\nblur = true\n").unwrap();
        assert!(c.effects.blur);
        assert_eq!(c.workspaces.count, 4);
    }

    #[test]
    fn new_defaults_reach_a_written_keybinds_table() {
        let old = "# mine\n[keybinds]\n\"Super+Q\" = \"close\"\n\"super+v\" = \"spawn mine\"\n\"Super+J\" = \"spawn striker\"\n\n[effects]\nblur = false\n";
        let new = add_new_keybinds(old).unwrap();
        let c = Config::parse(&new).unwrap();
        let get = |k: &str| c.keybinds.iter().find(|b| same_keys(&b.combo, k)).map(|b| b.action.as_str());
        assert_eq!(get("Super+V"), Some("spawn mine"), "their key is theirs");
        assert_eq!(get("Super+S"), None, "they already have it elsewhere");
        assert_eq!(get("Super+period"), Some("spawn tongs emoji"));
        assert_eq!(get("Super+H"), Some("spawn bellows toggle"));
        assert!(new.starts_with("# mine\n") && !c.effects.blur);
        assert_eq!(add_new_keybinds(&new), None);
        // No table of their own: the defaults already have them.
        assert_eq!(add_new_keybinds("[effects]\nblur = true\n"), None);
    }

    #[test]
    fn default_keys_are_each_bound_once() {
        let binds = default_keybinds();
        for (i, a) in binds.iter().enumerate() {
            assert!(!binds[i + 1..].iter().any(|b| same_keys(&a.combo, &b.combo)), "{}", a.combo);
        }
        assert!(Binding::parse("hold bellows") == Some(Binding::Hold("bellows".into())));
    }

    #[test]
    fn every_default_binding_parses() {
        for kb in default_keybinds() {
            assert!(Binding::parse(&kb.action).is_some(), "{} = {}", kb.combo, kb.action);
        }
    }
}


/// `[keybinds]` is a plain table in forge.toml; in memory it's a list, in
/// the file's order.
pub mod keybind_table {
    use serde::{
        Deserializer, Serializer,
        de::{MapAccess, Visitor},
        ser::SerializeMap,
    };

    use crate::config::Keybind;

    pub fn serialize<S: Serializer>(v: &[Keybind], s: S) -> Result<S::Ok, S::Error> {
        let mut m = s.serialize_map(Some(v.len()))?;
        for k in v {
            m.serialize_entry(&k.combo, &k.action)?;
        }
        m.end()
    }

    struct V;
    impl<'de> Visitor<'de> for V {
        type Value = Vec<Keybind>;
        fn expecting(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
            f.write_str("a table of \"Keys\" = \"action\"")
        }
        fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Self::Value, A::Error> {
            let mut out = Vec::new();
            while let Some((combo, action)) = map.next_entry::<String, String>()? {
                out.push(Keybind { combo, action });
            }
            Ok(out)
        }
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Vec<Keybind>, D::Error> {
        d.deserialize_map(V)
    }
}

#[cfg(test)]
mod power_tests {
    use crate::config::*;

    #[test]
    fn lid_picks_by_situation() {
        let p = Power { lid_plugged: PowerChoice::Nothing, lid_battery: PowerChoice::Suspend, lid_external_screen: PowerChoice::Lock, ..Power::default() };
        assert_eq!(p.lid_action(false, false), PowerChoice::Nothing);
        assert_eq!(p.lid_action(true, false), PowerChoice::Suspend);
        // Another screen wins over the power source.
        assert_eq!(p.lid_action(true, true), PowerChoice::Lock);
    }

    #[test]
    fn a_file_without_sounds_gets_the_defaults() {
        let c = Config::parse("[effects]\nblur = true\n").unwrap();
        assert_eq!(c.sounds, SoundSettings::default());
        assert_eq!((c.sounds.enabled, c.sounds.volume), (true, 70));
        assert_eq!(c.sounds.off, ["lock", "unlock"]);
        let c = Config::parse("[sounds]\noff = [\"volume\", \"not-a-sound\"]\n").unwrap();
        assert_eq!((c.sounds.enabled, c.sounds.off.len()), (true, 2));
    }

    #[test]
    fn idle_timers_follow_power_source() {
        let c = Config::default();
        assert_eq!(c.power.idle_timers(&c.idle, false), (600, 900, 0));
        assert_eq!(c.power.idle_timers(&c.idle, true), (300, 300, 900));
    }

    #[test]
    fn choices_are_kebab_case_in_the_file() {
        let c = Config::parse("[power]\nlid_plugged = \"screen-off\"\npower_button = \"shutdown\"\n").unwrap();
        assert_eq!(c.power.lid_plugged, PowerChoice::ScreenOff);
        assert_eq!(c.power.power_button, PowerChoice::Shutdown);
        // Untouched keys keep their defaults; an old file without [power] still loads.
        assert_eq!(c.power.lid_battery, PowerChoice::Suspend);
        assert_eq!(Config::parse("[idle]\nlock_after_secs = 60\n").unwrap().power, Power::default());
    }
}
