//! Every message on forge.sock and forge-daemon.sock.
//!
//! Kept deliberately plain (structs, enums, Vec, Option, String, u32, i64,
//! f64, bool) so flutter_rust_bridge can expose them to Dart as-is.

use serde::{Deserialize, Serialize};

// ---------------------------------------------------------------------------
// Envelope

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub enum ClientMsg {
    Hello { name: String, version: u32 },
    /// From now on, push every [`Event`]; the current state is sent at once.
    Subscribe,
    Request { id: u32, req: Request },
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub enum ServerMsg {
    Welcome { server: String, version: u32 },
    Event(Event),
    Reply { id: u32, result: Result<Reply, String> },
}

// ---------------------------------------------------------------------------
// Requests

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum SnapEdge {
    Left,
    Right,
    /// Fill the screen (maximise).
    Top,
    TopLeft,
    TopRight,
    BottomLeft,
    BottomRight,
    Center,
    /// Back to where it was before snapping.
    Restore,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaAction {
    PlayPause,
    Next,
    Previous,
    Stop,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum PowerAction {
    Lock,
    Logout,
    Suspend,
    Hibernate,
    Reboot,
    Shutdown,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub struct DockTarget {
    pub window: u32,
    pub rect: Rect,
}

/// How thick a pane's glass is (de/docs/design/still-water).
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum GlassThickness {
    Thin,
    Regular,
    #[default]
    Thick,
}

/// One open panel on hearth-shell's overlay. hearth-comp draws the glass under
/// it, animates glass and content together and clips the content to it.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq)]
pub struct GlassPane {
    /// Stays the same for as long as this panel is on screen.
    pub id: u32,
    /// Where it is at rest, logical px in the overlay surface's own space.
    pub rect: Rect,
    /// Corner radius, logical px.
    pub radius: u32,
    pub thickness: GlassThickness,
    /// What it grows from, as a fraction of the rect (0.5, 0.0: the top
    /// edge's middle).
    pub origin_x: f64,
    pub origin_y: f64,
    /// False: on its way out. The shell keeps painting it until the
    /// compositor's fade has run, then drops it from the list.
    pub open: bool,
    /// False: only the glass is drawn (another panel is painting there).
    pub content: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub enum Request {
    // ---- compositor (forge.sock) ----
    /// Reply: [`Reply::Comp`].
    CompState,
    SwitchWorkspace { workspace: u32 },
    /// +1 / -1: next or previous workspace (wrapping).
    CycleWorkspace { delta: i32 },
    MoveToWorkspace { window: Option<u32>, workspace: u32 },
    FocusWindow { window: u32 },
    CloseWindow { window: Option<u32> },
    MinimizeWindow { window: Option<u32> },
    ToggleMaximize { window: Option<u32> },
    ToggleFullscreen { window: Option<u32> },
    /// `window: None` means the focused window.
    Snap { window: Option<u32>, edge: SnapEdge },
    /// Tiling on or off for a workspace (None: the active one).
    ToggleTiling { workspace: Option<u32> },
    /// Start a program in the session (shell command line).
    Launch { command: String },
    /// Save a PNG (None: ~/Pictures/Screenshots/<time>.png). Reply: [`Reply::Path`].
    Screenshot { path: Option<String>, region: Option<Rect>, window: Option<u32> },
    SetWallpaper { path: String },
    /// Show or hide the compositor's alt-tab switcher.
    WindowSwitcher { show: bool },
    Lock,
    /// hearth-shell: where each window's dock icon is (logical px on the
    /// screen), so it minimises into it. Replaces the earlier list.
    DockTargets { targets: Vec<DockTarget> },
    /// hearth-shell: the panes of everything open on its overlay, back to
    /// front. Replaces the earlier list; a `seq` not above the last one seen
    /// for the same overlay surface is stale and ignored.
    Panes { seq: u64, panes: Vec<GlassPane> },
    /// hearth-daemon: the lid closed or opened (logind leaves it to the desktop).
    Lid { closed: bool },
    /// hearth-daemon: plugged in or unplugged (picks the idle timers).
    OnBattery { on_battery: bool },
    /// Hold off locking, screen off and sleep until turned off again.
    SetKeepAwake { enabled: bool },
    ReloadConfig,
    /// End the session.
    Quit,
    /// Synthetic input for automated tests (needs FORGE_TEST_INPUT=1).
    TestPointer { x: f64, y: f64 },
    TestButton { press: bool, right: bool },
    /// An evdev key tapped; with TEST_KEY_PRESS or TEST_KEY_RELEASE or-ed
    /// in, only pressed or only let go (to hold modifiers for a combo).
    TestKey { code: u32 },
    /// The nested screen at another size, in pixels.
    TestOutputSize { width: i32, height: i32 },

    // ---- daemon (forge-daemon.sock) ----
    /// Reply: [`Reply::Daemon`].
    DaemonState,
    SetVolume { percent: u32 },
    SetMuted { muted: bool },
    /// Relative changes, for the hardware keys (the compositor sends these).
    ChangeVolume { delta: i32 },
    ToggleMute,
    ToggleMicMute,
    ChangeBrightness { delta: i32 },
    SetMicMuted { muted: bool },
    SetDefaultSink { name: String },
    SetBrightness { percent: u32 },
    SetPowerProfile { profile: String },
    SetThermalProfile { profile: String },
    SetWifi { enabled: bool },
    WifiConnect { ssid: String, password: Option<String> },
    WifiScan,
    SetBluetooth { enabled: bool },
    BluetoothConnect { address: String, connect: bool },
    /// Start or stop looking for new devices (stops by itself after a minute).
    BluetoothScan { enabled: bool },
    /// Pair, trust and connect a (discovered) device.
    BluetoothPair { address: String },
    /// Unpair and remove a device.
    BluetoothForget { address: String },
    BluetoothTrust { address: String, trusted: bool },
    /// Let other devices find this computer.
    BluetoothDiscoverable { enabled: bool },
    /// The adapter's name as other devices see it.
    BluetoothRename { alias: String },
    SetDnd { enabled: bool },
    /// Focus on or off. `profile` "": the last one used. `minutes` (0: until
    /// turned off) or `until_ms` say when it ends; neither: the profile's own
    /// length.
    SetFocus { enabled: bool, profile: String, minutes: Option<u32>, until_ms: Option<i64> },
    /// Reply: [`Reply::FocusRecord`].
    FocusRecord,
    /// hearth-shell, to hearth-comp: windows of these apps wait to be asked
    /// about ([`Event::FocusAsk`]); none: no asking, what waits is shown.
    FocusGate { apps: Vec<String> },
    /// hearth-shell, to hearth-comp: `open` None says the question is being
    /// asked (else the window is shown after a few seconds), then the answer.
    FocusAnswer { window: u32, open: Option<bool> },
    FocusClearRecord,
    SetDark { enabled: bool },
    /// One of the system sounds, by id. `preview`: asked for by hand, so it
    /// plays whatever is switched off; else only as forge.toml, Do Not
    /// Disturb and the rest allow.
    PlaySound { id: String, preview: bool },
    Media { action: MediaAction },
    NotificationDismiss { id: u32 },
    NotificationAction { id: u32, action: String },
    NotificationClearAll,
    Power { action: PowerAction },
    /// Wallpapers (hearth-daemon's wallpaper service; also run by hearthctl
    /// itself when there's no daemon). `target`: a file or a cast id.
    WallpaperSet { target: String },
    WallpaperNext,
    WallpaperPrev,
    WallpaperList { folder: Option<String> },
    WallpaperCurrent,
    WallpaperFavourite { path: String, favourite: bool },
    WallpaperPalette { path: String },
    /// Online sources: a page of results, and downloading one.
    WallpaperSearch { source: String, query: String, anime: bool, page: u32 },
    WallpaperDownload { item: OnlineItem },
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub enum Reply {
    Ok,
    Wallpapers(Vec<WallpaperItem>),
    Wallpaper(WallpaperInfo),
    Palette(WallpaperPalette),
    Online(Vec<OnlineItem>),
    Path(String),
    Comp(CompState),
    Daemon(DaemonState),
    FocusRecord(FocusTotals),
}

// ---------------------------------------------------------------------------
// Events

/// Things the compositor asks the shell to show (bound keys, hot corners).
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum ShellAction {
    ToggleLauncher,
    ToggleShortcutPanel,
    ToggleQuickSettings,
    ToggleNotifications,
    TogglePowerMenu,
    /// The widget board (Super+D).
    ToggleWidgets,
    /// Super tapped on its own.
    SuperTap,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum OsdKind {
    Volume,
    Mic,
    Brightness,
    PowerProfile,
    Thermal,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub enum Event {
    // ---- compositor ----
    Workspaces { active: u32, workspaces: Vec<Workspace> },
    Toplevels { toplevels: Vec<Toplevel> },
    Outputs { outputs: Vec<OutputInfo> },
    Shell { action: ShellAction },
    Locked { locked: bool },
    /// Keep awake (no lock, screen off or sleep) turned on or off.
    KeepAwake { enabled: bool },
    ConfigReloaded,
    /// A window poured, shrank or spun into its dock icon: the icon gives,
    /// over `ms`.
    DockLanded { window: u32, ms: u32 },
    /// A window waits for Focus's question; sent after the list that has it.
    FocusAsk { window: u32 },
    /// How light the wallpaper is, screen by screen, for text drawn straight
    /// on it (the big clock). Sent when the picture or the usable area moves.
    Backdrop { screens: Vec<ScreenBackdrop> },

    // ---- daemon ----
    /// Forge's app icons were written anew (the accent or mode changed).
    IconsChanged,
    /// The whole system state, after anything in it changed.
    Daemon { state: DaemonState },
    /// A new notification to pop up (also in `DaemonState::notifications`).
    Notification { notification: Notification },
    NotificationClosed { id: u32 },
    /// Show the on-screen display for a change the user made.
    Osd { kind: OsdKind, value: u32, muted: bool, label: String },
    /// A new wallpaper, and its colours when they were worked out.
    WallpaperChanged { path: String, palette: Option<WallpaperPalette> },
}

/// One screen's wallpaper, coarsely: `cols` x `rows` cells over the whole
/// screen (row by row), each the cell's relative luminance (linear, 0-255).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct ScreenBackdrop {
    /// The screen, in logical pixels.
    pub width: i32,
    pub height: i32,
    /// What panels leave free, within it (where the desktop widgets are).
    pub area: Rect,
    pub cols: u32,
    pub rows: u32,
    pub luma: Vec<u8>,
}

// ---------------------------------------------------------------------------
// Compositor state

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct CompState {
    pub active_workspace: u32,
    pub workspaces: Vec<Workspace>,
    pub toplevels: Vec<Toplevel>,
    pub outputs: Vec<OutputInfo>,
    pub locked: bool,
    pub keep_awake: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Workspace {
    pub id: u32,
    pub name: String,
    pub active: bool,
    pub windows: u32,
    pub tiling: bool,
    pub output: Option<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Toplevel {
    pub id: u32,
    pub app_id: String,
    pub title: String,
    pub workspace: u32,
    pub focused: bool,
    pub minimized: bool,
    pub maximized: bool,
    pub fullscreen: bool,
    /// An X11 app (through XWayland).
    pub xwayland: bool,
    /// It wanted to come to the front and was not let: mark it. Gone once it
    /// has the keyboard.
    #[serde(default)]
    pub attention: bool,
    /// Set for a window from a box (the security-context protocol): the app
    /// id the box was started for, "" if it names none. Such a window is
    /// known by this alone: its app_id and title are its own words.
    #[serde(default)]
    pub boxed: Option<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct OutputInfo {
    pub name: String,
    pub make: String,
    pub model: String,
    pub x: i32,
    pub y: i32,
    /// Physical pixels.
    pub width: i32,
    pub height: i32,
    pub refresh_mhz: i32,
    pub scale: f64,
    pub primary: bool,
}

// ---------------------------------------------------------------------------
// Daemon state

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct DaemonState {
    pub network: Network,
    pub bluetooth: Bluetooth,
    pub audio: Audio,
    pub brightness: Brightness,
    pub battery: Battery,
    pub power: PowerProfiles,
    pub thermal: Thermal,
    pub system: SystemStats,
    pub media: Option<Media>,
    pub dnd: bool,
    pub dark: bool,
    pub notifications: Vec<Notification>,
    /// Set while Focus is on.
    #[serde(default)]
    pub focus: Option<FocusMode>,
}

/// Focus while it is on. It changes at most once a minute, apart from `held`.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct FocusMode {
    pub profile: String,
    /// Unix milliseconds.
    #[serde(default)]
    pub since_ms: i64,
    /// None: until turned off.
    #[serde(default)]
    pub until_ms: Option<i64>,
    /// Whole minutes to the end, rounded up.
    #[serde(default)]
    pub minutes_left: Option<u32>,
    /// On a break: nothing is held and nothing asked about.
    #[serde(default)]
    pub on_break: bool,
    /// Whole minutes to the next break, or to the end of this one.
    #[serde(default)]
    pub phase_minutes_left: Option<u32>,
    /// Notifications held for the end.
    #[serde(default)]
    pub held: u32,
    /// Apps to ask about before they open (desktop ids).
    #[serde(default)]
    pub distracting: Vec<String>,
    /// The profile's schedule started it.
    #[serde(default)]
    pub scheduled: bool,
}

/// The record of time in Focus, summed up.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct FocusTotals {
    pub today_minutes: u32,
    /// The last seven days, today included.
    pub week_minutes: u32,
    pub week_sessions: u32,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Network {
    pub available: bool,
    pub wifi_enabled: bool,
    pub wired: bool,
    /// Connected SSID.
    pub ssid: Option<String>,
    pub signal: u32,
    pub networks: Vec<WifiNetwork>,
    /// "connecting", "scanning"… while something is in progress.
    pub busy: Option<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct WifiNetwork {
    pub ssid: String,
    pub signal: u32,
    pub secure: bool,
    pub known: bool,
    pub active: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Bluetooth {
    pub available: bool,
    pub enabled: bool,
    /// Looking for new devices right now.
    #[serde(default)]
    pub scanning: bool,
    /// Visible to other devices.
    #[serde(default)]
    pub discoverable: bool,
    /// The adapter's name.
    #[serde(default)]
    pub name: String,
    /// Paired and connected devices, then (when scanning) discovered ones
    /// with `paired == false`.
    pub devices: Vec<BtDevice>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct BtDevice {
    pub address: String,
    pub name: String,
    pub icon: String,
    pub paired: bool,
    pub connected: bool,
    #[serde(default)]
    pub trusted: bool,
    /// Battery percent, when the device reports it.
    pub battery: Option<u32>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Audio {
    pub available: bool,
    pub volume: u32,
    pub muted: bool,
    pub mic_volume: u32,
    pub mic_muted: bool,
    pub sinks: Vec<AudioDevice>,
    pub sources: Vec<AudioDevice>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct AudioDevice {
    pub name: String,
    pub label: String,
    /// "speaker", "headphones", "hdmi", "bluetooth", "mic", "usb".
    pub kind: String,
    pub default: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Brightness {
    pub available: bool,
    pub percent: u32,
    pub device: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Battery {
    pub available: bool,
    pub percent: u32,
    pub charging: bool,
    pub plugged: bool,
    pub minutes_left: Option<u32>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct PowerProfiles {
    pub available: bool,
    pub active: String,
    pub profiles: Vec<String>,
}

/// Quench (forge-thermal: CPU/GPU limits, Lenovo firmware profiles).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Thermal {
    pub available: bool,
    pub profile: String,
    pub profiles: Vec<String>,
    pub cpu_temp: Option<f64>,
    pub gpu_temp: Option<f64>,
    pub fans_rpm: Vec<u32>,
    /// A game holds the profile (Firebrand per-game profiles).
    pub held_by_game: bool,
}

/// Live load, for the panel's CPU/RAM/temperature readout and Forge Monitor.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct SystemStats {
    pub cpu_percent: f64,
    pub per_core: Vec<f64>,
    pub cpu_mhz: u32,
    pub mem_used_mb: u32,
    pub mem_total_mb: u32,
    pub swap_used_mb: u32,
    pub gpu_percent: Option<u32>,
    pub gpu_mem_used_mb: Option<u32>,
    pub gpu_power_w: Option<f64>,
    pub uptime_secs: i64,
    pub load_1: f64,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Media {
    pub player: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub art_url: String,
    pub playing: bool,
    pub can_next: bool,
    pub can_previous: bool,
    /// Where the track was, and how long it is, in ms, when this was sent
    /// (0: the player doesn't say).
    #[serde(default)]
    pub position_ms: u64,
    #[serde(default)]
    pub length_ms: u64,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct NotificationAction {
    pub key: String,
    pub label: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Notification {
    pub id: u32,
    pub app_name: String,
    pub app_icon: String,
    pub summary: String,
    pub body: String,
    pub actions: Vec<NotificationAction>,
    /// 0 low, 1 normal, 2 critical.
    pub urgency: u32,
    /// Unix milliseconds.
    pub time_ms: i64,
    /// -1: server default; 0: never; else milliseconds.
    pub timeout_ms: i32,
    /// A file path for the image hint, if the app sent one.
    pub image: Option<String>,
}

/// TestKey flags: press only, release only.
pub const TEST_KEY_PRESS: u32 = 1 << 16;
pub const TEST_KEY_RELEASE: u32 = 1 << 17;

// ---------------------------------------------------------------------------
// Wallpapers

/// One picture in the library.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct WallpaperItem {
    pub path: String,
    pub name: String,
    /// The folder it was found in.
    pub folder: String,
    /// A Forge wallpaper (its id is `name`).
    pub cast: bool,
    pub favourite: bool,
    /// A 512 px thumbnail, once it's been made.
    pub thumbnail: Option<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct WallpaperInfo {
    pub path: Option<String>,
    pub palette: Option<WallpaperPalette>,
}

/// A picture from an online source, with its credit.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct OnlineItem {
    pub source: String,
    pub id: String,
    pub title: String,
    pub thumb_url: String,
    pub full_url: String,
    pub page_url: String,
    pub author: String,
    pub author_url: String,
    pub licence: String,
    pub width: u32,
    pub height: u32,
    /// The thumbnail, fetched into the cache.
    pub thumbnail: Option<String>,
}

/// A few Material 3 roles, "#rrggbb".
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct WallpaperScheme {
    pub primary: String,
    pub secondary: String,
    pub tertiary: String,
    pub surface: String,
    pub on_surface: String,
    pub outline: String,
}

/// A wallpaper's colours (forge-palette): the source colour, its hue,
/// whether the picture is mostly dark, and light and dark schemes.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct WallpaperPalette {
    pub source: String,
    pub hue: f64,
    pub mostly_dark: bool,
    pub light: WallpaperScheme,
    pub dark: WallpaperScheme,
}

#[cfg(test)]
mod toplevel_tests {
    use super::*;

    #[test]
    fn a_window_written_before_attention_existed_still_reads() {
        let old = r#"{"id":1,"app_id":"a","title":"t","workspace":1,"focused":false,"minimized":false,"maximized":false,"fullscreen":false,"xwayland":false}"#;
        assert!(!serde_json::from_str::<Toplevel>(old).unwrap().attention);
        assert_eq!(serde_json::from_str::<Toplevel>(old).unwrap().boxed, None);
    }
}
