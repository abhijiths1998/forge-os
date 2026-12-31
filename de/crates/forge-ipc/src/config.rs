//! ~/.config/forge/forge.toml: the one config file. temper writes
//! it, the compositor and daemon hot-reload it. Every field has a default,
//! so a missing or partial file is fine; unknown keys are ignored (and kept
//! when Forge saves).
//!
//! The look (accent, dark mode, corner radius, glass) still comes from the
//! Forge theme (~/.config/forge/theme.json, written by the Theming Kit) when
//! `appearance.follow_forge_theme` is on (the default), so the Forge apps
//! and the desktop always match.

use crate::config_io::default_keybinds;

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Config {
    pub general: General,
    pub appearance: Appearance,
    pub effects: Effects,
    pub input: Input,
    pub workspaces: Workspaces,
    pub idle: Idle,
    /// On battery vs plugged in, the lid, the power button, low battery.
    pub power: Power,
    pub outputs: Vec<OutputConfig>,
    pub default_apps: DefaultApps,
    pub panel: Panel,
    /// The dock along the bottom (with the "still-water" panel style or any
    /// other).
    pub dock: Dock,
    /// The launcher's search inside files and its questions.
    pub search: Search,
    /// "Super+T" = "spawn terminal" (a table in the file); see
    /// [`crate::Binding`] for the actions.
    #[serde(with = "crate::config_io::keybind_table")]
    pub keybinds: Vec<Keybind>,
    pub autostart: Vec<String>,
    /// Per-app rules: float/tile, workspace, size.
    pub window_rules: Vec<WindowRule>,
    /// Focus: what is kept of it (hearth-daemon).
    pub focus: FocusSettings,
    /// Focus's profiles, `[[focus_profiles]]`.
    pub focus_profiles: Vec<FocusProfile>,
    /// The system's sounds (hearth-daemon).
    pub sounds: SoundSettings,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct SoundSettings {
    pub enabled: bool,
    /// 0 to 100, under the computer's own volume.
    pub volume: u32,
    /// The sounds left out, by id ("lock", "device-in"…); a name that isn't
    /// one is ignored.
    pub off: Vec<String>,
}

impl Default for SoundSettings {
    fn default() -> Self {
        SoundSettings { enabled: true, volume: 70, off: vec!["lock".into(), "unlock".into()] }
    }
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct FocusSettings {
    /// Keep a record of time in Focus, on this computer only.
    pub record: bool,
}

impl Default for FocusSettings {
    fn default() -> Self {
        FocusSettings { record: true }
    }
}

/// One way of being in Focus.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct FocusProfile {
    pub name: String,
    /// How long it lasts when not said; 0: until turned off.
    pub minutes: u32,
    /// Urgent notifications come through too. (Alarms, calls and the
    /// desktop's own warnings always do.)
    pub allow_urgent: bool,
    /// Apps that may still notify (desktop ids).
    pub allow_apps: Vec<String>,
    /// People who may: a notification whose title names one.
    pub allow_people: Vec<String>,
    /// Apps to ask about before they open (desktop ids).
    pub distracting: Vec<String>,
    /// Breaks: this long at work (0: no breaks), then `break_minutes` off.
    pub work_minutes: u32,
    pub break_minutes: u32,
    /// The days it starts by itself ("mon"… "sun"); none: never.
    pub days: Vec<String>,
    /// "09:00" to "17:00"; an end before the start is the next day.
    pub start: String,
    pub end: String,
}

impl Default for FocusProfile {
    fn default() -> Self {
        FocusProfile {
            name: String::new(),
            minutes: 0,
            allow_urgent: true,
            allow_apps: Vec::new(),
            allow_people: Vec::new(),
            distracting: Vec::new(),
            work_minutes: 0,
            break_minutes: 5,
            days: Vec::new(),
            start: "09:00".into(),
            end: "17:00".into(),
        }
    }
}

/// What a new user has: Deep work and Study.
pub fn default_focus_profiles() -> Vec<FocusProfile> {
    let distracting: Vec<String> =
        ["discord", "com.discordapp.Discord", "org.telegram.desktop", "steam", "org.forgeos.firebrand", "org.forgeos.cinder"].map(String::from).to_vec();
    vec![
        FocusProfile { name: "Deep work".into(), minutes: 90, distracting: distracting.clone(), ..Default::default() },
        FocusProfile { name: "Study".into(), minutes: 120, work_minutes: 25, distracting, allow_urgent: false, ..Default::default() },
    ]
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct General {
    /// Focus follows the mouse instead of clicks.
    pub focus_follows_mouse: bool,
    /// Drag a window to an edge to snap it.
    pub snap_to_edges: bool,
    /// Pixels from the edge that count as "at the edge".
    pub snap_threshold: u32,
    /// Hot corner (top-left) opens the shortcut panel. Off unless turned on:
    /// the panel's logo is right beside it.
    pub hot_corner: bool,
    /// Tapping Super alone opens the app launcher.
    pub super_opens_launcher: bool,
    /// Draw title bars for apps that accept them.
    pub server_side_decorations: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Appearance {
    pub follow_forge_theme: bool,
    pub dark: bool,
    pub accent: String,
    pub corner_radius: u32,
    pub border_width: u32,
    pub gaps: u32,
    pub titlebar_height: u32,
    pub wallpaper: String,
    pub cursor_theme: String,
    pub cursor_size: u32,
    pub font: String,
    pub icon_theme: String,
    /// Forge's own app icons: "accent" (coloured from the accent, written
    /// per user by hearth-daemon) or "original" (the packaged colours).
    pub app_icons: String,
    /// One icon style for all apps: every installed app's glyph on Forge's
    /// own tile (drawn by hearth-daemon), coloured as `app_icons` says.
    pub uniform_icons: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Effects {
    pub animations: bool,
    /// 1.0 normal; 0.5 twice as fast.
    pub animation_speed: f64,
    pub rounded_corners: bool,
    pub shadows: bool,
    pub blur: bool,
    pub blur_radius: u32,
    /// The glass: "liquid", "frosted" or "plain"; empty: what the computer's
    /// tier says (/etc/forge/tier.json), liquid where none says.
    pub look: String,
    /// Unfocused windows slightly dimmed.
    pub dim_inactive: f64,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Input {
    pub keyboard_layout: String,
    pub keyboard_variant: String,
    pub keyboard_options: String,
    pub repeat_rate: u32,
    pub repeat_delay: u32,
    pub numlock: bool,
    pub natural_scroll: bool,
    pub tap_to_click: bool,
    pub pointer_accel: f64,
    pub disable_while_typing: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Workspaces {
    pub count: u32,
    /// Workspaces that start tiled.
    pub tiled: Vec<u32>,
    /// Master area share of the width in tiling layouts.
    pub master_ratio: f64,
    pub names: Vec<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Idle {
    /// 0: never.
    pub lock_after_secs: u32,
    pub screen_off_after_secs: u32,
    pub suspend_after_secs: u32,
    pub lock_on_suspend: bool,
}

/// What the laptop does when something happens: the lid closes, the power
/// button is pressed, the battery runs out. Not every choice fits every
/// event; the settings page offers the ones that make sense.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum PowerChoice {
    /// Keep running (a closed lid still turns the laptop's screen off).
    Nothing,
    Lock,
    ScreenOff,
    Suspend,
    Shutdown,
    /// The power menu (power button only).
    Menu,
}

/// Idle timers while on battery; `[idle]` holds the plugged-in ones.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct BatteryIdle {
    /// 0: never.
    pub lock_after_secs: u32,
    pub screen_off_after_secs: u32,
    pub suspend_after_secs: u32,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Power {
    pub battery_idle: BatteryIdle,
    /// Lid closed while plugged in / on battery / with another screen
    /// connected. Nothing, Lock, Suspend or Shutdown.
    pub lid_plugged: PowerChoice,
    pub lid_battery: PowerChoice,
    pub lid_external_screen: PowerChoice,
    /// Menu, Lock, ScreenOff, Suspend, Shutdown or Nothing.
    pub power_button: PowerChoice,
    /// Switch to `battery_profile` when unplugged, and back when plugged in.
    pub auto_profile: bool,
    pub battery_profile: String,
    /// Lower the screen to `battery_brightness` % when unplugged (never
    /// raises it), and put it back when plugged in.
    pub dim_on_battery: bool,
    pub battery_brightness: u32,
    /// Warn at this battery level (0: never).
    pub low_battery_percent: u32,
    /// At this level, do `critical_action` (Suspend, Shutdown or Nothing).
    pub critical_battery_percent: u32,
    pub critical_action: PowerChoice,
    /// Stop charging at about 80% to make the battery last longer
    /// (Lenovo conservation mode / the kernel's Long_Life charge type).
    pub battery_care: bool,
}

impl Power {
    /// What closing the lid does right now.
    pub fn lid_action(&self, on_battery: bool, external_screen: bool) -> PowerChoice {
        if external_screen {
            self.lid_external_screen
        } else if on_battery {
            self.lid_battery
        } else {
            self.lid_plugged
        }
    }

    /// The idle timers that apply right now: (lock, screen off, suspend).
    pub fn idle_timers(&self, idle: &Idle, on_battery: bool) -> (u32, u32, u32) {
        if on_battery {
            let b = &self.battery_idle;
            (b.lock_after_secs, b.screen_off_after_secs, b.suspend_after_secs)
        } else {
            (idle.lock_after_secs, idle.screen_off_after_secs, idle.suspend_after_secs)
        }
    }
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct OutputConfig {
    /// Connector name (eDP-1, HDMI-A-1) or "make model".
    pub name: String,
    pub enabled: Option<bool>,
    /// "1920x1080@144" or "preferred".
    pub mode: Option<String>,
    pub scale: Option<f64>,
    pub position: Option<(i32, i32)>,
    pub primary: Option<bool>,
    pub vrr: Option<bool>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct DefaultApps {
    pub terminal: String,
    pub browser: String,
    pub files: String,
    pub editor: String,
    pub settings: String,
    pub monitor: String,
    pub thermal: String,
    pub theming: String,
    pub wallpapers: String,
    pub games: String,
    pub arcade: String,
    pub screenshot: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Panel {
    pub height: u32,
    /// The look: "still-water" (three pills with the workspace minimap),
    /// "classic" (full width), "floating" (one detached bar),
    /// "islands" (left, centre and right groups), "pills" (every module on
    /// its own) or "minimal" (a slim centred strip). Colours always follow
    /// the Forge theme.
    pub style: String,
    /// "top" or "bottom".
    pub position: String,
    pub show_system_stats: bool,
    pub show_temperature: bool,
    pub clock_24h: bool,
    pub clock_seconds: bool,
    pub pinned: Vec<String>,
    /// The dock-style shortcut panel along the bottom edge.
    pub shortcut_dock: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Dock {
    pub enabled: bool,
    /// Hidden until the pointer touches the bottom edge. Off: always shown,
    /// and maximised or snapped windows stop above it.
    pub autohide: bool,
    /// Icon size in logical pixels.
    pub icon_size: u32,
    /// Desktop file ids, in order. Unset: picked from what is installed.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pinned: Option<Vec<String>>,
}

impl Default for Dock {
    fn default() -> Self {
        Dock { enabled: true, autohide: false, icon_size: 50, pinned: None }
    }
}

/// The launcher: text inside files (ripgrep) and Ask (the local model).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Search {
    /// The "Ask" row and Ctrl+Enter.
    pub ask: bool,
    /// Search inside files as you type.
    pub files: bool,
    /// Folders neither searched nor read, from home ("Documents/private")
    /// or absolute.
    pub skip: Vec<String>,
    /// The Ollama model; empty: Forge Mind's.
    pub model: String,
}

impl Default for Search {
    fn default() -> Self {
        Search { ask: true, files: true, skip: Vec::new(), model: String::new() }
    }
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct WindowRule {
    /// Matched against the app id (exact, or a prefix ending in '*').
    pub app_id: String,
    pub title_contains: Option<String>,
    pub float: Option<bool>,
    pub workspace: Option<u32>,
    pub size: Option<(i32, i32)>,
    pub center: Option<bool>,
    pub no_decorations: Option<bool>,
}

impl Default for General {
    fn default() -> Self {
        General {
            focus_follows_mouse: false,
            snap_to_edges: true,
            snap_threshold: 12,
            hot_corner: false,
            super_opens_launcher: true,
            server_side_decorations: true,
        }
    }
}

impl Default for Appearance {
    fn default() -> Self {
        Appearance {
            follow_forge_theme: true,
            dark: true,
            accent: "#7F8EF5".into(),
            corner_radius: 18,
            border_width: 1,
            gaps: 8,
            titlebar_height: 34,
            wallpaper: String::new(),
            cursor_theme: "Adwaita".into(),
            cursor_size: 24,
            font: "Inter".into(),
            icon_theme: "Papirus-Dark".into(),
            app_icons: "accent".into(),
            uniform_icons: true,
        }
    }
}

impl Default for Effects {
    fn default() -> Self {
        Effects {
            animations: true,
            animation_speed: 1.0,
            rounded_corners: true,
            shadows: true,
            blur: true,
            blur_radius: 12,
            look: String::new(),
            dim_inactive: 0.0,
        }
    }
}

impl Default for Input {
    fn default() -> Self {
        Input {
            keyboard_layout: "us".into(),
            keyboard_variant: String::new(),
            keyboard_options: String::new(),
            repeat_rate: 30,
            repeat_delay: 300,
            numlock: true,
            natural_scroll: false,
            tap_to_click: true,
            pointer_accel: 0.0,
            disable_while_typing: true,
        }
    }
}

impl Default for Workspaces {
    fn default() -> Self {
        Workspaces { count: 4, tiled: Vec::new(), master_ratio: 0.55, names: Vec::new() }
    }
}

impl Default for Idle {
    fn default() -> Self {
        Idle { lock_after_secs: 600, screen_off_after_secs: 900, suspend_after_secs: 0, lock_on_suspend: true }
    }
}

impl Default for BatteryIdle {
    fn default() -> Self {
        BatteryIdle { lock_after_secs: 300, screen_off_after_secs: 300, suspend_after_secs: 900 }
    }
}

impl Default for Power {
    fn default() -> Self {
        Power {
            battery_idle: BatteryIdle::default(),
            lid_plugged: PowerChoice::Suspend,
            lid_battery: PowerChoice::Suspend,
            lid_external_screen: PowerChoice::Nothing,
            power_button: PowerChoice::Menu,
            auto_profile: true,
            battery_profile: "power-saver".into(),
            dim_on_battery: true,
            battery_brightness: 50,
            low_battery_percent: 15,
            critical_battery_percent: 5,
            critical_action: PowerChoice::Suspend,
            battery_care: false,
        }
    }
}

impl Default for DefaultApps {
    fn default() -> Self {
        DefaultApps {
            terminal: "meniscus".into(),
            browser: "prospector".into(),
            files: "ingot".into(),
            editor: "smithy".into(),
            settings: "temper".into(),
            monitor: "forge-monitor".into(),
            thermal: "quench".into(),
            theming: "patina".into(),
            wallpapers: "patina --page wallpapers".into(),
            games: "firebrand".into(),
            arcade: "cinder".into(),
            screenshot: "hearthctl screenshot".into(),
        }
    }
}

impl Default for Panel {
    fn default() -> Self {
        Panel {
            height: 36,
            style: "still-water".into(),
            position: "top".into(),
            show_system_stats: true,
            show_temperature: true,
            clock_24h: false,
            clock_seconds: false,
            pinned: vec![
                "org.forgeos.meniscus".into(),
                "org.forgeos.ingot".into(),
                "org.forgeos.prospector".into(),
                "org.forgeos.firebrand".into(),
            ],
            shortcut_dock: true,
        }
    }
}


impl Default for Config {
    fn default() -> Self {
        Config {
            general: General::default(),
            appearance: Appearance::default(),
            effects: Effects::default(),
            input: Input::default(),
            workspaces: Workspaces::default(),
            idle: Idle::default(),
            power: Power::default(),
            outputs: Vec::new(),
            default_apps: DefaultApps::default(),
            panel: Panel::default(),
            dock: Dock::default(),
            search: Search::default(),
            keybinds: default_keybinds(),
            autostart: Vec::new(),
            focus: FocusSettings::default(),
            focus_profiles: default_focus_profiles(),
            sounds: SoundSettings::default(),
            window_rules: vec![
                WindowRule { app_id: "org.forgeos.calc*".into(), float: Some(true), center: Some(true), ..Default::default() },
                WindowRule { app_id: "pavucontrol".into(), float: Some(true), size: Some((720, 520)), center: Some(true), ..Default::default() },
            ],
        }
    }
}


/// One key binding: "Super+Shift+S" → "screenshot-region".
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
pub struct Keybind {
    pub combo: String,
    pub action: String,
}
