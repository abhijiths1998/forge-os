//! forge-ipc's enums, mirrored for flutter_rust_bridge (it translates
//! another crate's structs by itself, but not its enums). Generated from
//! forge-ipc's msg.rs; the generated code fails to compile if they drift.
#![allow(dead_code, non_camel_case_types)]

use flutter_rust_bridge::frb;
pub use forge_ipc::*;

#[frb(mirror(SnapEdge))]
pub enum _SnapEdge {
    Left,
    Right,
    Top,
    TopLeft,
    TopRight,
    BottomLeft,
    BottomRight,
    Center,
    Restore,
}
#[frb(mirror(MediaAction))]
pub enum _MediaAction {
    PlayPause,
    Next,
    Previous,
    Stop,
}
#[frb(mirror(PowerAction))]
pub enum _PowerAction {
    Lock,
    Logout,
    Suspend,
    Hibernate,
    Reboot,
    Shutdown,
}
#[frb(mirror(DockTarget))]
pub struct _DockTarget {
    pub window: u32,
    pub rect: Rect,
}

#[frb(mirror(GlassThickness))]
pub enum _GlassThickness {
    Thin,
    Regular,
    Thick,
}

#[frb(mirror(GlassPane))]
pub struct _GlassPane {
    pub id: u32,
    pub rect: Rect,
    pub radius: u32,
    pub thickness: GlassThickness,
    pub origin_x: f64,
    pub origin_y: f64,
    pub open: bool,
    pub content: bool,
}

#[frb(mirror(Request))]
pub enum _Request {
    CompState,
    SwitchWorkspace { workspace: u32 },
    CycleWorkspace { delta: i32 },
    MoveToWorkspace { window: Option<u32>, workspace: u32 },
    FocusWindow { window: u32 },
    CloseWindow { window: Option<u32> },
    MinimizeWindow { window: Option<u32> },
    ToggleMaximize { window: Option<u32> },
    ToggleFullscreen { window: Option<u32> },
    Snap { window: Option<u32>, edge: SnapEdge },
    ToggleTiling { workspace: Option<u32> },
    Launch { command: String },
    Screenshot { path: Option<String>, region: Option<Rect>, window: Option<u32> },
    SetWallpaper { path: String },
    WindowSwitcher { show: bool },
    Lock,
    DockTargets { targets: Vec<DockTarget> },
    Panes { seq: u64, panes: Vec<GlassPane> },
    Lid { closed: bool },
    OnBattery { on_battery: bool },
    SetKeepAwake { enabled: bool },
    ReloadConfig,
    Quit,
    TestPointer { x: f64, y: f64 },
    TestButton { press: bool, right: bool },
    TestKey { code: u32 },
    TestOutputSize { width: i32, height: i32 },
    DaemonState,
    SetVolume { percent: u32 },
    SetMuted { muted: bool },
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
    BluetoothScan { enabled: bool },
    BluetoothPair { address: String },
    BluetoothForget { address: String },
    BluetoothTrust { address: String, trusted: bool },
    BluetoothDiscoverable { enabled: bool },
    BluetoothRename { alias: String },
    SetDnd { enabled: bool },
    SetFocus { enabled: bool, profile: String, minutes: Option<u32>, until_ms: Option<i64> },
    FocusRecord,
    FocusGate { apps: Vec<String> },
    FocusAnswer { window: u32, open: Option<bool> },
    FocusClearRecord,
    SetDark { enabled: bool },
    PlaySound { id: String, preview: bool },
    Media { action: MediaAction },
    NotificationDismiss { id: u32 },
    NotificationAction { id: u32, action: String },
    NotificationClearAll,
    Power { action: PowerAction },
    WallpaperSet { target: String },
    WallpaperNext,
    WallpaperPrev,
    WallpaperList { folder: Option<String> },
    WallpaperCurrent,
    WallpaperFavourite { path: String, favourite: bool },
    WallpaperPalette { path: String },
    WallpaperSearch { source: String, query: String, anime: bool, page: u32 },
    WallpaperDownload { item: OnlineItem },
}
#[frb(mirror(Reply))]
pub enum _Reply {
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
#[frb(mirror(ShellAction))]
pub enum _ShellAction {
    ToggleLauncher,
    ToggleShortcutPanel,
    ToggleQuickSettings,
    ToggleNotifications,
    TogglePowerMenu,
    ToggleWidgets,
    SuperTap,
}
#[frb(mirror(OsdKind))]
pub enum _OsdKind {
    Volume,
    Mic,
    Brightness,
    PowerProfile,
    Thermal,
}
#[frb(mirror(Event))]
pub enum _Event {
    Workspaces { active: u32, workspaces: Vec<Workspace> },
    Toplevels { toplevels: Vec<Toplevel> },
    Outputs { outputs: Vec<OutputInfo> },
    Shell { action: ShellAction },
    Locked { locked: bool },
    KeepAwake { enabled: bool },
    ConfigReloaded,
    DockLanded { window: u32, ms: u32 },
    FocusAsk { window: u32 },
    Backdrop { screens: Vec<ScreenBackdrop> },
    IconsChanged,
    Daemon { state: DaemonState },
    Notification { notification: Notification },
    NotificationClosed { id: u32 },
    Osd { kind: OsdKind, value: u32, muted: bool, label: String },
    WallpaperChanged { path: String, palette: Option<WallpaperPalette> },
}
