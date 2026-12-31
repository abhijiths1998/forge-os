//! forge-ipc's config structs, mirrored for flutter_rust_bridge with
//! mutable Dart fields, so temper can edit a Config in place and
//! save it. Generated from forge-ipc's config.rs; the generated code fails
//! to compile if they drift.
#![allow(dead_code)]

use flutter_rust_bridge::frb;
pub use forge_ipc::config::*;

#[frb(mirror(Config))]
pub struct _Config {
    #[frb(non_final)]
    pub general: General,
    #[frb(non_final)]
    pub appearance: Appearance,
    #[frb(non_final)]
    pub effects: Effects,
    #[frb(non_final)]
    pub input: Input,
    #[frb(non_final)]
    pub workspaces: Workspaces,
    #[frb(non_final)]
    pub idle: Idle,
    #[frb(non_final)]
    pub power: Power,
    #[frb(non_final)]
    pub outputs: Vec<OutputConfig>,
    #[frb(non_final)]
    pub default_apps: DefaultApps,
    #[frb(non_final)]
    pub panel: Panel,
    #[frb(non_final)]
    pub dock: Dock,
    #[frb(non_final)]
    pub search: Search,
    #[frb(non_final)]
    pub keybinds: Vec<Keybind>,
    #[frb(non_final)]
    pub autostart: Vec<String>,
    #[frb(non_final)]
    pub window_rules: Vec<WindowRule>,
    #[frb(non_final)]
    pub focus: FocusSettings,
    #[frb(non_final)]
    pub focus_profiles: Vec<FocusProfile>,
    #[frb(non_final)]
    pub sounds: SoundSettings,
}
#[frb(mirror(SoundSettings))]
pub struct _SoundSettings {
    #[frb(non_final)]
    pub enabled: bool,
    #[frb(non_final)]
    pub volume: u32,
    #[frb(non_final)]
    pub off: Vec<String>,
}
#[frb(mirror(FocusSettings))]
pub struct _FocusSettings {
    #[frb(non_final)]
    pub record: bool,
}
#[frb(mirror(FocusProfile))]
pub struct _FocusProfile {
    #[frb(non_final)]
    pub name: String,
    #[frb(non_final)]
    pub minutes: u32,
    #[frb(non_final)]
    pub allow_urgent: bool,
    #[frb(non_final)]
    pub allow_apps: Vec<String>,
    #[frb(non_final)]
    pub allow_people: Vec<String>,
    #[frb(non_final)]
    pub distracting: Vec<String>,
    #[frb(non_final)]
    pub work_minutes: u32,
    #[frb(non_final)]
    pub break_minutes: u32,
    #[frb(non_final)]
    pub days: Vec<String>,
    #[frb(non_final)]
    pub start: String,
    #[frb(non_final)]
    pub end: String,
}
#[frb(mirror(General))]
pub struct _General {
    #[frb(non_final)]
    pub focus_follows_mouse: bool,
    #[frb(non_final)]
    pub snap_to_edges: bool,
    #[frb(non_final)]
    pub snap_threshold: u32,
    #[frb(non_final)]
    pub hot_corner: bool,
    #[frb(non_final)]
    pub super_opens_launcher: bool,
    #[frb(non_final)]
    pub server_side_decorations: bool,
}
#[frb(mirror(Appearance))]
pub struct _Appearance {
    #[frb(non_final)]
    pub follow_forge_theme: bool,
    #[frb(non_final)]
    pub dark: bool,
    #[frb(non_final)]
    pub accent: String,
    #[frb(non_final)]
    pub corner_radius: u32,
    #[frb(non_final)]
    pub border_width: u32,
    #[frb(non_final)]
    pub gaps: u32,
    #[frb(non_final)]
    pub titlebar_height: u32,
    #[frb(non_final)]
    pub wallpaper: String,
    #[frb(non_final)]
    pub cursor_theme: String,
    #[frb(non_final)]
    pub cursor_size: u32,
    #[frb(non_final)]
    pub font: String,
    #[frb(non_final)]
    pub icon_theme: String,
    #[frb(non_final)]
    pub app_icons: String,
    #[frb(non_final)]
    pub uniform_icons: bool,
}
#[frb(mirror(Effects))]
pub struct _Effects {
    #[frb(non_final)]
    pub animations: bool,
    #[frb(non_final)]
    pub animation_speed: f64,
    #[frb(non_final)]
    pub rounded_corners: bool,
    #[frb(non_final)]
    pub shadows: bool,
    #[frb(non_final)]
    pub blur: bool,
    #[frb(non_final)]
    pub blur_radius: u32,
    #[frb(non_final)]
    pub look: String,
    #[frb(non_final)]
    pub dim_inactive: f64,
}
#[frb(mirror(Input))]
pub struct _Input {
    #[frb(non_final)]
    pub keyboard_layout: String,
    #[frb(non_final)]
    pub keyboard_variant: String,
    #[frb(non_final)]
    pub keyboard_options: String,
    #[frb(non_final)]
    pub repeat_rate: u32,
    #[frb(non_final)]
    pub repeat_delay: u32,
    #[frb(non_final)]
    pub numlock: bool,
    #[frb(non_final)]
    pub natural_scroll: bool,
    #[frb(non_final)]
    pub tap_to_click: bool,
    #[frb(non_final)]
    pub pointer_accel: f64,
    #[frb(non_final)]
    pub disable_while_typing: bool,
}
#[frb(mirror(Workspaces))]
pub struct _Workspaces {
    #[frb(non_final)]
    pub count: u32,
    #[frb(non_final)]
    pub tiled: Vec<u32>,
    #[frb(non_final)]
    pub master_ratio: f64,
    #[frb(non_final)]
    pub names: Vec<String>,
}
#[frb(mirror(Idle))]
pub struct _Idle {
    #[frb(non_final)]
    pub lock_after_secs: u32,
    #[frb(non_final)]
    pub screen_off_after_secs: u32,
    #[frb(non_final)]
    pub suspend_after_secs: u32,
    #[frb(non_final)]
    pub lock_on_suspend: bool,
}
#[frb(mirror(OutputConfig))]
pub struct _OutputConfig {
    #[frb(non_final)]
    pub name: String,
    #[frb(non_final)]
    pub enabled: Option<bool>,
    #[frb(non_final)]
    pub mode: Option<String>,
    #[frb(non_final)]
    pub scale: Option<f64>,
    #[frb(non_final)]
    pub position: Option<(i32, i32)>,
    #[frb(non_final)]
    pub primary: Option<bool>,
    #[frb(non_final)]
    pub vrr: Option<bool>,
}
#[frb(mirror(DefaultApps))]
pub struct _DefaultApps {
    #[frb(non_final)]
    pub terminal: String,
    #[frb(non_final)]
    pub browser: String,
    #[frb(non_final)]
    pub files: String,
    #[frb(non_final)]
    pub editor: String,
    #[frb(non_final)]
    pub settings: String,
    #[frb(non_final)]
    pub monitor: String,
    #[frb(non_final)]
    pub thermal: String,
    #[frb(non_final)]
    pub theming: String,
    #[frb(non_final)]
    pub wallpapers: String,
    #[frb(non_final)]
    pub games: String,
    #[frb(non_final)]
    pub arcade: String,
    #[frb(non_final)]
    pub screenshot: String,
}
#[frb(mirror(Panel))]
pub struct _Panel {
    #[frb(non_final)]
    pub height: u32,
    #[frb(non_final)]
    pub style: String,
    #[frb(non_final)]
    pub position: String,
    #[frb(non_final)]
    pub show_system_stats: bool,
    #[frb(non_final)]
    pub show_temperature: bool,
    #[frb(non_final)]
    pub clock_24h: bool,
    #[frb(non_final)]
    pub clock_seconds: bool,
    #[frb(non_final)]
    pub pinned: Vec<String>,
    #[frb(non_final)]
    pub shortcut_dock: bool,
}
#[frb(mirror(Dock))]
pub struct _Dock {
    #[frb(non_final)]
    pub enabled: bool,
    #[frb(non_final)]
    pub autohide: bool,
    #[frb(non_final)]
    pub icon_size: u32,
    #[frb(non_final)]
    pub pinned: Option<Vec<String>>,
}
#[frb(mirror(Search))]
pub struct _Search {
    #[frb(non_final)]
    pub ask: bool,
    #[frb(non_final)]
    pub files: bool,
    #[frb(non_final)]
    pub skip: Vec<String>,
    #[frb(non_final)]
    pub model: String,
}
#[frb(mirror(WindowRule))]
pub struct _WindowRule {
    #[frb(non_final)]
    pub app_id: String,
    #[frb(non_final)]
    pub title_contains: Option<String>,
    #[frb(non_final)]
    pub float: Option<bool>,
    #[frb(non_final)]
    pub workspace: Option<u32>,
    #[frb(non_final)]
    pub size: Option<(i32, i32)>,
    #[frb(non_final)]
    pub center: Option<bool>,
    #[frb(non_final)]
    pub no_decorations: Option<bool>,
}
#[frb(mirror(Keybind))]
pub struct _Keybind {
    #[frb(non_final)]
    pub combo: String,
    #[frb(non_final)]
    pub action: String,
}
#[frb(mirror(PowerChoice))]
pub enum _PowerChoice {
    Nothing,
    Lock,
    ScreenOff,
    Suspend,
    Shutdown,
    Menu,
}
#[frb(mirror(BatteryIdle))]
pub struct _BatteryIdle {
    #[frb(non_final)]
    pub lock_after_secs: u32,
    #[frb(non_final)]
    pub screen_off_after_secs: u32,
    #[frb(non_final)]
    pub suspend_after_secs: u32,
}
#[frb(mirror(Power))]
pub struct _Power {
    #[frb(non_final)]
    pub battery_idle: BatteryIdle,
    #[frb(non_final)]
    pub lid_plugged: PowerChoice,
    #[frb(non_final)]
    pub lid_battery: PowerChoice,
    #[frb(non_final)]
    pub lid_external_screen: PowerChoice,
    #[frb(non_final)]
    pub power_button: PowerChoice,
    #[frb(non_final)]
    pub auto_profile: bool,
    #[frb(non_final)]
    pub battery_profile: String,
    #[frb(non_final)]
    pub dim_on_battery: bool,
    #[frb(non_final)]
    pub battery_brightness: u32,
    #[frb(non_final)]
    pub low_battery_percent: u32,
    #[frb(non_final)]
    pub critical_battery_percent: u32,
    #[frb(non_final)]
    pub critical_action: PowerChoice,
    #[frb(non_final)]
    pub battery_care: bool,
}
