//! Each thing Striker changes, as something that can be read and written
//! back. Undo is nothing more than writing the value that was read before.

use std::{
    path::{Path, PathBuf},
    time::Instant,
};

use forge_ipc::{MediaAction, Request, SnapEdge};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::desktop::Desktop;

/// theme.json fields that choosing light/dark, an accent or a wallpaper move.
pub const THEME_FIELDS: [&str; 6] = ["dark", "accent", "accentFromWallpaper", "tintHue", "followWallpaperBrightness", "wallpaperBrightnessOf"];

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub enum Setting {
    /// {"dark": bool, "fields": theme.json's}
    Theme,
    /// {"fields": theme.json's}
    Accent,
    /// {"path": string|null, "fields": theme.json's}
    Wallpaper,
    Volume,
    Muted,
    MicMuted,
    Brightness,
    Dnd,
    Wifi,
    Bluetooth,
    PowerProfile,
    KeepAwake,
    /// Of one workspace.
    Tiling(u32),
    Playing,
    /// The shown workspace.
    Workspace,
    /// The focused window's id.
    Focus,
    /// Which workspace a window is on.
    WindowWorkspace(u32),
    /// Where a window was put: an edge's name, or "free". The compositor only
    /// tells maximised from not, so the rest is what Striker did itself.
    Place(u32),
    /// The windows an app opened, still open.
    Windows(Vec<u32>),
    /// A file Striker made (a screenshot).
    File(PathBuf),
    /// A pending timer, by its id.
    Timer(String),
}

fn fields(theme: &Map<String, Value>) -> Value {
    Value::Object(THEME_FIELDS.iter().filter(|k| **k != "dark").filter_map(|k| Some((k.to_string(), theme.get(*k)?.clone()))).collect())
}

/// theme.json with those fields exactly as they were (absent ones removed).
fn put_fields(d: &dyn Desktop, was: &Value) -> Result<(), String> {
    let mut theme = d.theme();
    let before = theme.clone();
    for k in THEME_FIELDS.iter().filter(|k| **k != "dark") {
        match was.get(*k) {
            Some(v) => theme.insert(k.to_string(), v.clone()),
            None => theme.remove(*k),
        };
    }
    if theme != before {
        d.write_theme(&theme)?;
    }
    Ok(())
}

fn flag(v: &Value) -> Result<bool, String> {
    v.as_bool().ok_or_else(|| "bad value".into())
}

fn number(v: &Value) -> Result<u32, String> {
    v.as_u64().and_then(|n| n.try_into().ok()).ok_or_else(|| "bad value".into())
}

pub fn edge_name(edge: SnapEdge) -> &'static str {
    crate::action::EDGES.iter().find(|e| e.1 == edge).map_or("restore", |e| e.0)
}

/// Where a file goes instead of being deleted.
fn trash(home: &Path, file: &Path) -> Result<(), String> {
    let trash = std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".local/share")).join("Trash");
    let name = file.file_name().ok_or("no file name")?.to_string_lossy().into_owned();
    std::fs::create_dir_all(trash.join("files")).and_then(|()| std::fs::create_dir_all(trash.join("info"))).map_err(|e| e.to_string())?;
    let mut free = name.clone();
    for n in 2..1000 {
        if !trash.join("files").join(&free).exists() {
            break;
        }
        free = format!("{n}-{name}");
    }
    let path: String = file.to_string_lossy().bytes().map(|b| if b.is_ascii_alphanumeric() || b"/-_.~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect();
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs());
    let info = format!("[Trash Info]\nPath={path}\nDeletionDate={}\n", date(now));
    std::fs::write(trash.join("info").join(format!("{free}.trashinfo")), info).map_err(|e| e.to_string())?;
    std::fs::rename(file, trash.join("files").join(free)).map_err(|e| format!("I couldn't move it to the trash: {e}"))
}

/// "2026-12-27T10:00:00" (UTC).
fn date(secs: u64) -> String {
    let (days, s) = ((secs / 86400) as i64, secs % 86400);
    // Howard Hinnant's civil-from-days.
    let z = days + 719468;
    let era = z / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let (d, m) = (doy - (153 * mp + 2) / 5 + 1, if mp < 10 { mp + 3 } else { mp - 9 });
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60)
}

impl Setting {
    /// `known`: what Striker last did to it, for what the desktop can't say.
    pub fn read(&self, d: &dyn Desktop, known: Option<&Value>) -> Result<Value, String> {
        use Setting as S;
        let audio = || {
            let a = d.daemon()?.audio;
            if a.available { Ok(a) } else { Err("there is no sound device".to_string()) }
        };
        let window = |id: u32| d.comp()?.toplevels.into_iter().find(|t| t.id == id).ok_or_else(|| "that window has closed".to_string());
        Ok(match self {
            S::Theme => json!({"dark": d.daemon()?.dark, "fields": fields(&d.theme())}),
            S::Accent => json!({"fields": fields(&d.theme())}),
            S::Wallpaper => match d.request(Request::WallpaperCurrent)? {
                forge_ipc::Reply::Wallpaper(w) => json!({"path": w.path, "fields": fields(&d.theme()), "dark": d.daemon()?.dark}),
                _ => return Err("the desktop answered with something else".into()),
            },
            S::Volume => json!(audio()?.volume),
            S::Muted => json!(audio()?.muted),
            S::MicMuted => json!(audio()?.mic_muted),
            S::Brightness => {
                let b = d.daemon()?.brightness;
                if !b.available {
                    return Err("this screen's brightness can't be changed from here".into());
                }
                json!(b.percent)
            }
            S::Dnd => json!(d.daemon()?.dnd),
            S::Wifi => {
                let n = d.daemon()?.network;
                if !n.available {
                    return Err("there is no network service".into());
                }
                json!(n.wifi_enabled)
            }
            S::Bluetooth => {
                let b = d.daemon()?.bluetooth;
                if !b.available {
                    return Err("there is no Bluetooth adapter".into());
                }
                json!(b.enabled)
            }
            S::PowerProfile => {
                let p = d.daemon()?.power;
                if !p.available {
                    return Err("there are no power profiles on this computer".into());
                }
                json!(p.active)
            }
            S::KeepAwake => json!(d.comp()?.keep_awake),
            S::Tiling(ws) => json!(d.comp()?.workspaces.iter().find(|w| w.id == *ws).ok_or("no such workspace")?.tiling),
            S::Playing => json!(d.daemon()?.media.ok_or("nothing is playing")?.playing),
            S::Workspace => json!(d.comp()?.active_workspace),
            S::Focus => json!(d.comp()?.toplevels.iter().find(|t| t.focused).map(|t| t.id)),
            S::WindowWorkspace(id) => json!(window(*id)?.workspace),
            S::Place(id) => {
                if window(*id)?.maximized {
                    json!("maximise")
                } else {
                    match known.and_then(Value::as_str) {
                        // No longer maximised, so someone moved it.
                        Some("maximise") | None => json!("free"),
                        Some(k) => json!(k),
                    }
                }
            }
            S::Windows(ids) => {
                let open = d.comp()?.toplevels;
                json!(ids.iter().filter(|id| open.iter().any(|t| t.id == **id)).collect::<Vec<_>>())
            }
            S::File(path) => json!(path.is_file()),
            S::Timer(id) => json!(d.timer_file(id).is_file()),
        })
    }

    /// Whether what is there now counts as `want`.
    pub fn matches(&self, now: &Value, want: &Value) -> bool {
        match self {
            // The wallpaper's own brightness may move "dark" along.
            Setting::Wallpaper => now["path"] == want["path"],
            _ => now == want,
        }
    }

    pub fn write(&self, d: &dyn Desktop, value: &Value) -> Result<(), String> {
        use Request as R;
        use Setting as S;
        let ask = |r: Request| d.request(r).map(|_| ());
        match self {
            S::Theme => {
                let dark = flag(&value["dark"])?;
                if d.daemon()?.dark != dark {
                    ask(R::SetDark { enabled: dark })?;
                    // Its own write to theme.json first, then the fields.
                    self.settle(d, |now| now["dark"] == value["dark"]);
                }
                put_fields(d, &value["fields"])
            }
            S::Accent => put_fields(d, &value["fields"]),
            S::Wallpaper => {
                let path = value["path"].as_str().ok_or("there was no wallpaper before to go back to")?;
                ask(R::WallpaperSet { target: path.into() })?;
                put_fields(d, &value["fields"])?;
                if let Some(dark) = value["dark"].as_bool()
                    && d.daemon()?.dark != dark
                {
                    ask(R::SetDark { enabled: dark })?;
                }
                Ok(())
            }
            S::Volume => ask(R::SetVolume { percent: number(value)? }),
            S::Muted => ask(R::SetMuted { muted: flag(value)? }),
            S::MicMuted => ask(R::SetMicMuted { muted: flag(value)? }),
            S::Brightness => ask(R::SetBrightness { percent: number(value)? }),
            S::Dnd => ask(R::SetDnd { enabled: flag(value)? }),
            S::Wifi => ask(R::SetWifi { enabled: flag(value)? }),
            S::Bluetooth => ask(R::SetBluetooth { enabled: flag(value)? }),
            S::PowerProfile => ask(R::SetPowerProfile { profile: value.as_str().ok_or("bad value")?.into() }),
            S::KeepAwake => ask(R::SetKeepAwake { enabled: flag(value)? }),
            S::Tiling(ws) => {
                if self.read(d, None)? != *value {
                    ask(R::ToggleTiling { workspace: Some(*ws) })?;
                }
                Ok(())
            }
            S::Playing => {
                if self.read(d, None)? != *value {
                    ask(R::Media { action: MediaAction::PlayPause })?;
                }
                Ok(())
            }
            S::Workspace => ask(R::SwitchWorkspace { workspace: number(value)? }),
            S::Focus => ask(R::FocusWindow { window: number(value)? }),
            S::WindowWorkspace(id) => ask(R::MoveToWorkspace { window: Some(*id), workspace: number(value)? }),
            S::Place(id) => {
                let name = value.as_str().ok_or("bad value")?;
                let edge = crate::action::EDGES.iter().find(|e| e.0 == name).map_or(SnapEdge::Restore, |e| e.1);
                ask(R::Snap { window: Some(*id), edge })
            }
            S::Windows(ids) => {
                // Only undo writes this, and only to close what was opened.
                let open = d.comp()?.toplevels;
                for id in ids.iter().filter(|id| open.iter().any(|t| t.id == **id)) {
                    ask(R::CloseWindow { window: Some(*id) })?;
                }
                Ok(())
            }
            S::File(path) => {
                if !flag(value)? && path.is_file() {
                    trash(&d.home(), path)?;
                }
                Ok(())
            }
            S::Timer(id) => {
                if !flag(value)? {
                    let _ = std::fs::remove_file(d.timer_file(id));
                }
                Ok(())
            }
        }
    }

    /// Looks until `done` says so or patience runs out; what was seen last.
    pub fn settle(&self, d: &dyn Desktop, done: impl Fn(&Value) -> bool) -> Option<Value> {
        let (limit, step) = d.patience();
        let end = Instant::now() + limit;
        loop {
            let now = self.read(d, None).ok();
            if now.as_ref().is_some_and(&done) || Instant::now() >= end {
                return now;
            }
            std::thread::sleep(step);
        }
    }
}

/// A card's heading before its action has run (or if it failed).
pub fn title(action: &crate::action::Action) -> String {
    use crate::action::Action as A;
    match action {
        A::Theme(_) => "Appearance",
        A::Accent(_) => "Accent colour",
        A::Wallpaper(_) => "Wallpaper",
        A::Volume(_) => "Volume",
        A::Mute(_) => "Speakers muted",
        A::MicMute(_) => "Microphone muted",
        A::Brightness(_) => "Brightness",
        A::Dnd(_) => "Do not disturb",
        A::Wifi(_) => "Wi-Fi",
        A::Bluetooth(_) => "Bluetooth",
        A::PowerProfile(_) => "Power profile",
        A::Tiling(_) => "Tiling",
        A::Snap(..) => "Snap window",
        A::Move(..) => "Move window",
        A::Focus(_) => "Switch window",
        A::Close(_) => "Close window",
        A::Workspace(_) => "Workspace",
        A::OpenApp(_) | A::OpenPath(_) => "Open",
        A::OpenSettings(_) => "Open Settings",
        A::Screenshot => "Screenshot",
        A::KeepAwake(_) => "Keep awake",
        A::Lock => "Lock the screen",
        A::Power(_) => "Power",
        A::Timer { .. } => "Timer",
        A::Media(_) => "Music and video",
    }
    .into()
}
