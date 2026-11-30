//! forge.toml on disk, key bindings and default-app lookups: the behaviour
//! behind config.rs's plain data (kept apart so the Dart bindings only see data).

use std::path::PathBuf;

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
        ("Super+grave", "spawn forge-terminal --dropdown"),
        ("Ctrl+Alt+Delete", "power-menu"),
        ("Super+Shift+E", "quit"),
    ]
    .into_iter()
    .map(|(k, v)| Keybind { combo: k.to_string(), action: v.to_string() })
    .collect()
}

/// What a key binding does. Parsed from the right-hand side of `[keybinds]`.
#[derive(Clone, Debug, PartialEq)]
pub enum Binding {
    /// `spawn <cmd>`; a bare default-app name (terminal, files…) is looked up.
    Spawn(String),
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
            "terminal" => &["forge-terminal", "foot", "kitty", "alacritty", "ghostty", "wezterm", "gnome-terminal", "xterm"],
            "browser" => &["forge-browser", "firefox", "chromium", "google-chrome-stable", "brave", "xdg-open https://"],
            "files" => &["forge-files", "nautilus", "thunar", "nemo", "pcmanfm"],
            "editor" => &["forge-code", "code", "codium", "zed", "kate", "gnome-text-editor", "gedit"],
            "settings" => &["forge-de-settings"],
            "monitor" => &["forge-monitor", "missioncenter", "gnome-system-monitor", "forge-terminal -e btop", "foot btop"],
            "thermal" => &["forge-thermal-app", "forge-thermal"],
            "theming" => &["forge-themes", "forge-themekit", "forge-de-settings"],
            "wallpapers" => &["forge-themes --page wallpapers", "forge-de-settings"],
            "games" => &["forge-gaming", "steam", "lutris", "heroic"],
            "arcade" => &["forge-arcade", "forge-gaming", "steam"],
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
        toml::from_str(text).map_err(|e| e.to_string())
    }

    /// The config on disk; defaults when missing. A broken file is reported
    /// and the defaults used, so a typo never stops the desktop.
    pub fn load() -> (Config, Option<String>) {
        match std::fs::read_to_string(Self::path()) {
            Ok(text) => match Self::parse(&text) {
                Ok(c) => (c, None),
                Err(e) => (Config::default(), Some(e)),
            },
            Err(_) => (Config::default(), None),
        }
    }

    pub fn to_toml(&self) -> String {
        toml::to_string_pretty(self).unwrap_or_default()
    }

    /// Write atomically (temp file + rename), so readers never see half.
    pub fn save(&self) -> std::io::Result<()> {
        let path = Self::path();
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let tmp = path.with_extension("toml.tmp");
        std::fs::write(&tmp, self.to_toml())?;
        std::fs::rename(tmp, path)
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
