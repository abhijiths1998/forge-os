//! The fixed list of things Striker can do. Nothing else can be asked for:
//! the rules and the model both end here, and every value has a range.

use forge_ipc::{PowerAction, SnapEdge};
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum ThemeMode {
    Light,
    Dark,
    /// Light or dark follows how dark the wallpaper is.
    Auto,
    Toggle,
}

/// Volume or brightness: a value, or a step from where it is.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum Level {
    Set(u32),
    Change(i32),
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
pub enum Wall {
    Next,
    Previous,
    /// A wallpaper's name, or a picture's path under home.
    Named(String),
}

/// Which window.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
pub enum Target {
    /// The focused one, else the one on top.
    Current,
    /// The one this request opened.
    Opened,
    /// Words that match its app or title.
    Named(String),
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum Spot {
    Number(u32),
    Next,
    Previous,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
pub enum Play {
    Play,
    Pause,
    Next,
    Previous,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
pub enum Action {
    Theme(ThemeMode),
    /// "#RRGGBB".
    Accent(String),
    Wallpaper(Wall),
    Volume(Level),
    Mute(bool),
    MicMute(bool),
    Brightness(Level),
    Dnd(bool),
    Wifi(bool),
    Bluetooth(bool),
    /// "power-saver", "balanced", "performance".
    PowerProfile(String),
    /// None: the other way.
    Tiling(Option<bool>),
    Snap(Target, #[serde(with = "edge")] SnapEdge),
    Move(Target, u32),
    Focus(Target),
    Close(Target),
    Workspace(Spot),
    OpenApp(String),
    /// A file or folder under home.
    OpenPath(String),
    /// A page of Settings ("" for its front).
    OpenSettings(String),
    Screenshot,
    KeepAwake(bool),
    Lock,
    Power(#[serde(with = "power")] PowerAction),
    Timer { secs: u32, message: String },
    Media(Play),
}

macro_rules! by_name {
    ($module:ident, $ty:ty, $names:expr) => {
        mod $module {
            use super::*;
            pub fn serialize<S: serde::Serializer>(v: &$ty, s: S) -> Result<S::Ok, S::Error> {
                let names: &[(&str, $ty)] = &$names;
                s.serialize_str(names.iter().find(|n| n.1 == *v).map_or("", |n| n.0))
            }
            pub fn deserialize<'de, D: serde::Deserializer<'de>>(d: D) -> Result<$ty, D::Error> {
                let text = String::deserialize(d)?;
                let names: &[(&str, $ty)] = &$names;
                names.iter().find(|n| n.0 == text).map(|n| n.1).ok_or_else(|| serde::de::Error::custom("unknown"))
            }
        }
    };
}

pub const EDGES: [(&str, SnapEdge); 9] = [
    ("left", SnapEdge::Left),
    ("right", SnapEdge::Right),
    ("maximise", SnapEdge::Top),
    ("top-left", SnapEdge::TopLeft),
    ("top-right", SnapEdge::TopRight),
    ("bottom-left", SnapEdge::BottomLeft),
    ("bottom-right", SnapEdge::BottomRight),
    ("centre", SnapEdge::Center),
    ("restore", SnapEdge::Restore),
];
pub const POWER: [(&str, PowerAction); 5] = [
    ("sleep", PowerAction::Suspend),
    ("hibernate", PowerAction::Hibernate),
    ("log out", PowerAction::Logout),
    ("restart", PowerAction::Reboot),
    ("shut down", PowerAction::Shutdown),
];
by_name!(edge, SnapEdge, EDGES);
by_name!(power, PowerAction, POWER);

pub const SETTINGS_PAGES: [&str; 13] =
    ["displays", "appearance", "windows", "shortcuts", "input", "panel", "search", "apps", "network", "bluetooth", "sound", "power", "about"];

pub const COLOURS: [(&str, &str); 12] = [
    ("blue", "#5C8DF6"),
    ("indigo", "#7F8EF5"),
    ("purple", "#A97BF5"),
    ("violet", "#A97BF5"),
    ("pink", "#FF7AA8"),
    ("red", "#F2606A"),
    ("orange", "#FF8A4C"),
    ("yellow", "#F2C14E"),
    ("green", "#3DBE7A"),
    ("teal", "#2FBFAD"),
    ("cyan", "#4CC9F0"),
    ("grey", "#8D93A5"),
];

/// A colour's name or "#rrggbb", as "#RRGGBB".
pub fn colour(text: &str) -> Option<String> {
    let t = text.trim().to_lowercase();
    let t = if t == "gray" { "grey".into() } else { t };
    if let Some(c) = COLOURS.iter().find(|c| c.0 == t) {
        return Some(c.1.into());
    }
    let h = t.strip_prefix('#')?;
    (h.len() == 6 && h.chars().all(|c| c.is_ascii_hexdigit())).then(|| format!("#{}", h.to_uppercase()))
}

pub const VOLUME_MAX: u32 = 150;
/// Never all the way to black.
pub const BRIGHTNESS_MIN: u32 = 1;
pub const TIMER_MAX: u32 = 24 * 3600;

/// One line per action: its name for the model, what its value is.
pub const CATALOGUE: &[(&str, &str, &str)] = &[
    ("set_theme", "light | dark | auto | toggle", "Light, dark or automatic appearance"),
    ("set_accent", "a colour name or #rrggbb", "The accent colour"),
    ("set_wallpaper", "next | previous | a wallpaper's name", "The desktop picture"),
    ("set_volume", "0-150, or up, down, up_little, down_little", "Speaker volume in percent"),
    ("set_mute", "on | off", "Mute the speakers (on = silent)"),
    ("set_mic_mute", "on | off", "Mute the microphone (on = muted)"),
    ("set_brightness", "1-100, or up, down, up_little, down_little", "Screen brightness in percent"),
    ("set_do_not_disturb", "on | off", "Silence notifications"),
    ("set_wifi", "on | off", "Wi-Fi"),
    ("set_bluetooth", "on | off", "Bluetooth"),
    ("set_power_profile", "power-saver | balanced | performance", "Power profile"),
    ("set_tiling", "on | off | toggle", "Tile the windows of this workspace"),
    ("snap_window", "left | right | maximise | top-left | top-right | bottom-left | bottom-right | centre | restore", "Put a window somewhere on the screen"),
    ("move_window", "a workspace number", "Send a window to another workspace"),
    ("focus_window", "", "Switch to a window"),
    ("close_window", "", "Close a window"),
    ("switch_workspace", "a workspace number, next or previous", "Go to another workspace"),
    ("open_app", "the app's name", "Start an app"),
    ("open_path", "a folder or file in the home folder", "Open a folder or file"),
    ("open_settings", "a page name or empty", "Open Settings"),
    ("take_screenshot", "", "Save a picture of the screen"),
    ("keep_awake", "on | off", "Do not let the screen lock or sleep"),
    ("lock_screen", "", "Lock the screen"),
    ("power", "sleep | hibernate | log out | restart | shut down", "Sleep or end the session"),
    ("set_timer", "seconds; window holds the reminder text", "A timer or reminder"),
    ("media", "play | pause | next | previous", "Control music and video"),
];

fn on_off(v: &str) -> Option<bool> {
    match v {
        "on" | "true" => Some(true),
        "off" | "false" => Some(false),
        _ => None,
    }
}

fn level(v: &str, min: u32, max: u32) -> Option<Level> {
    match v {
        "up" => Some(Level::Change(10)),
        "down" => Some(Level::Change(-10)),
        "up_little" => Some(Level::Change(5)),
        "down_little" => Some(Level::Change(-5)),
        v => v.strip_suffix('%').unwrap_or(v).parse().ok().filter(|n| (min..=max).contains(n)).map(Level::Set),
    }
}

impl Action {
    /// An action as the model names it. Anything not exactly in the list, or
    /// out of range, is refused with the question to ask instead.
    pub fn parse(name: &str, value: &str, window: &str) -> Result<Action, String> {
        let v = value.trim();
        let low = v.to_lowercase();
        let w = window.trim();
        let target = || match w.to_lowercase().as_str() {
            "" | "current" | "this" | "this window" | "it" => Target::Current,
            "opened" => Target::Opened,
            _ => Target::Named(w.into()),
        };
        let bad = |what: &str| format!("I didn't catch {what}. Could you say it another way?");
        let switch = |what: &str| on_off(&low).ok_or_else(|| bad(&format!("whether to turn {what} on or off")));
        Ok(match name {
            "set_theme" => Action::Theme(match low.as_str() {
                "light" => ThemeMode::Light,
                "dark" => ThemeMode::Dark,
                "auto" => ThemeMode::Auto,
                "toggle" => ThemeMode::Toggle,
                _ => return Err(bad("whether you want light, dark or automatic")),
            }),
            "set_accent" => Action::Accent(colour(v).ok_or_else(|| bad("which colour"))?),
            "set_wallpaper" => Action::Wallpaper(match low.as_str() {
                "next" => Wall::Next,
                "previous" => Wall::Previous,
                "" => return Err(bad("which wallpaper")),
                _ if v.len() > 200 => return Err(bad("which wallpaper")),
                _ => Wall::Named(v.into()),
            }),
            "set_volume" => Action::Volume(level(&low, 0, VOLUME_MAX).ok_or_else(|| bad("how loud (0 to 150)"))?),
            "set_brightness" => Action::Brightness(level(&low, BRIGHTNESS_MIN, 100).ok_or_else(|| bad("how bright (1 to 100)"))?),
            "set_mute" => Action::Mute(switch("mute")?),
            "set_mic_mute" => Action::MicMute(switch("the microphone mute")?),
            "set_do_not_disturb" => Action::Dnd(switch("do not disturb")?),
            "set_wifi" => Action::Wifi(switch("Wi-Fi")?),
            "set_bluetooth" => Action::Bluetooth(switch("Bluetooth")?),
            "keep_awake" => Action::KeepAwake(switch("keep awake")?),
            "set_power_profile" => match low.as_str() {
                "power-saver" | "balanced" | "performance" => Action::PowerProfile(low),
                _ => return Err(bad("which power profile: power-saver, balanced or performance")),
            },
            "set_tiling" => Action::Tiling(if low == "toggle" { None } else { Some(switch("tiling")?) }),
            "snap_window" => {
                let edge = EDGES.iter().find(|e| e.0 == low).ok_or_else(|| bad("where to put the window"))?.1;
                Action::Snap(target(), edge)
            }
            "move_window" => Action::Move(target(), low.parse().ok().filter(|n| (1..=32).contains(n)).ok_or_else(|| bad("which workspace"))?),
            "focus_window" => Action::Focus(target()),
            // A value and no window: closing the one in front would be a guess.
            "close_window" if w.is_empty() && !matches!(low.as_str(), "" | "current" | "this" | "this window" | "it" | "active") => return Err(bad("which window to close")),
            "close_window" => Action::Close(target()),
            "switch_workspace" => Action::Workspace(match low.as_str() {
                "next" => Spot::Next,
                "previous" => Spot::Previous,
                _ => Spot::Number(low.parse().ok().filter(|n| (1..=32).contains(n)).ok_or_else(|| bad("which workspace"))?),
            }),
            "open_app" if !v.is_empty() && v.len() <= 80 => Action::OpenApp(v.into()),
            "open_path" if !v.is_empty() && v.len() <= 400 && !v.contains("://") => Action::OpenPath(v.into()),
            "open_app" | "open_path" => return Err(bad("what to open")),
            "open_settings" if low.is_empty() || SETTINGS_PAGES.contains(&low.as_str()) => Action::OpenSettings(low),
            "open_settings" => return Err(bad("which settings page")),
            "take_screenshot" => Action::Screenshot,
            "lock_screen" => Action::Lock,
            "power" => Action::Power(POWER.iter().find(|p| p.0 == low).ok_or_else(|| bad("what to do: sleep, log out, restart or shut down"))?.1),
            "set_timer" => Action::Timer {
                secs: low.parse().ok().filter(|n| (1..=TIMER_MAX).contains(n)).ok_or_else(|| bad("how long the timer should be"))?,
                message: w.chars().take(200).collect(),
            },
            "media" => Action::Media(match low.as_str() {
                "play" => Play::Play,
                "pause" => Play::Pause,
                "next" => Play::Next,
                "previous" => Play::Previous,
                _ => return Err(bad("what to do with the music")),
            }),
            _ => return Err("That isn't something I can do. Say \"striker actions\" to see what is.".into()),
        })
    }

    /// Whether to ask before doing it.
    pub fn disruptive(&self) -> bool {
        matches!(self, Action::Close(_) | Action::Wifi(false) | Action::Bluetooth(false) | Action::Lock | Action::Power(_))
    }
}
