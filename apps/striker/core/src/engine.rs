//! Carries actions out: reads the old value, changes it, looks that it
//! changed, and keeps a record that can put it back.

use std::{
    fs::File,
    path::PathBuf,
    time::{Instant, SystemTime, UNIX_EPOCH},
};

use forge_ipc::{Reply, Request, SnapEdge, Toplevel, apps::App};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::{
    action::{Action, BRIGHTNESS_MIN, Level, POWER, Play, Spot, Target, ThemeMode, VOLUME_MAX, Wall},
    desktop::Desktop,
    paths,
    setting::{Setting, edge_name},
};

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum State {
    Done,
    /// Waiting for a yes.
    Pending,
    Undone,
    Cancelled,
    Failed,
}

/// One thing done (or asked about), as the panel shows it.
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Card {
    pub id: u32,
    /// The request it belongs to.
    pub group: u32,
    pub title: String,
    pub from: String,
    pub to: String,
    pub note: String,
    pub state: State,
    pub undoable: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub action: Option<Action>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub setting: Option<Setting>,
    #[serde(default)]
    pub before: Value,
    #[serde(default)]
    pub after: Value,
}

#[derive(Serialize, Deserialize, Default, Debug)]
pub struct History {
    pub next: u32,
    pub cards: Vec<Card>,
}

const KEPT: usize = 200;

/// The session's history, shared by the panel and the terminal: held locked
/// while it is changed.
struct Store {
    _lock: File,
    path: PathBuf,
    history: History,
}

fn open_store(d: &dyn Desktop) -> Result<Store, String> {
    use std::os::unix::fs::DirBuilderExt;
    let dir = d.state_dir();
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir).map_err(|e| e.to_string())?;
    let lock = File::options().create(true).truncate(false).write(true).open(dir.join("lock")).map_err(|e| e.to_string())?;
    lock.lock().map_err(|e| e.to_string())?;
    let path = dir.join("history.json");
    let history = std::fs::read_to_string(&path).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    Ok(Store { _lock: lock, path, history })
}

impl Store {
    fn save(&mut self) -> Result<(), String> {
        let extra = self.history.cards.len().saturating_sub(KEPT);
        self.history.cards.drain(..extra);
        let tmp = self.path.with_extension("tmp");
        std::fs::write(&tmp, serde_json::to_string(&self.history).map_err(|e| e.to_string())?)
            .and_then(|()| std::fs::rename(&tmp, &self.path))
            .map_err(|e| e.to_string())
    }
}

pub fn history(d: &dyn Desktop) -> Vec<Card> {
    open_store(d).map(|s| s.history.cards).unwrap_or_default()
}

/// What happens while actions run.
pub enum Note<'a> {
    Card(&'a Card),
    /// Get out of the picture: a screenshot is about to be taken.
    Hide,
}

/// What an action did.
struct Outcome {
    title: String,
    from: String,
    to: String,
    note: String,
    setting: Option<Setting>,
    before: Value,
    after: Value,
}

impl Outcome {
    fn plain(title: impl Into<String>) -> Self {
        Outcome { title: title.into(), from: String::new(), to: String::new(), note: String::new(), setting: None, before: Value::Null, after: Value::Null }
    }
}

fn on_off(v: &Value) -> String {
    if v.as_bool() == Some(true) { "on" } else { "off" }.into()
}

fn percent(v: &Value) -> String {
    format!("{v}%")
}

fn mode_name(v: &Value) -> String {
    if v["fields"]["followWallpaperBrightness"] == true {
        return format!("Automatic ({})", if v["dark"] == true { "dark" } else { "light" });
    }
    if v["dark"] == true { "Dark".into() } else { "Light".into() }
}

fn accent_name(v: &Value) -> String {
    let f = &v["fields"];
    if f["accentFromWallpaper"] == true {
        return "From the wallpaper".into();
    }
    let hex = f["accent"].as_str().unwrap_or("#7F8EF5");
    crate::action::COLOURS.iter().find(|c| c.1.eq_ignore_ascii_case(hex)).map_or_else(|| hex.to_string(), |c| format!("{} {hex}", c.0))
}

fn file_name(path: &str) -> String {
    // A packaged wallpaper is named by its folder, not by its size.
    let path = path.split_once("/contents/").map_or(path, |p| p.0);
    let name = std::path::Path::new(path).file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| path.into());
    clip(&name)
}

/// A title or name from elsewhere, made safe to show on one line.
pub fn clip(s: &str) -> String {
    let flat: String = s.chars().map(|c| if c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}') { ' ' } else { c }).collect();
    let flat = flat.trim();
    if flat.chars().count() > 48 { format!("{}…", flat.chars().take(47).collect::<String>()) } else { flat.into() }
}

fn window_name(t: &Toplevel) -> String {
    let title = clip(&t.title);
    if title.is_empty() { clip(&t.app_id) } else { title }
}

/// Lowercase words of a name, without punctuation.
fn words(s: &str) -> String {
    s.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ")
}

/// The installed app those words name. Err: the question to ask.
pub fn find_app<'a>(apps: &'a [App], d: &dyn Desktop, asked: &str) -> Result<&'a App, String> {
    let mut want = words(asked);
    for lead in ["forge ", "the ", "my "] {
        want = want.strip_prefix(lead).unwrap_or(&want).to_string();
    }
    want = want.strip_suffix(" app").unwrap_or(&want).to_string();
    // "browser", "terminal"…: the one chosen in forge.toml.
    let config = d.config();
    let role = match want.as_str() {
        "browser" | "web browser" | "internet" => Some("browser"),
        "terminal" | "console" => Some("terminal"),
        "files" | "file manager" => Some("files"),
        "editor" | "code editor" => Some("editor"),
        _ => None,
    };
    if let Some(role) = role {
        let program = config.default_apps.resolve(role).split_whitespace().next().unwrap_or("").to_string();
        if let Some(app) = apps.iter().find(|a| a.exec.split_whitespace().next().is_some_and(|c| c.rsplit('/').next() == Some(&program))) {
            return Ok(app);
        }
    }
    let score = |a: &App| -> u32 {
        let name = words(&a.name);
        let bare = name.strip_prefix("forge ").unwrap_or(&name);
        let id = words(a.id.rsplit('.').next().unwrap_or(&a.id));
        if name == want || bare == want || id == want {
            100
        } else if words(&a.generic_name) == want {
            80
        } else if format!("{bare}s") == want || format!("{want}s") == bare {
            70
        } else if a.keywords.iter().any(|k| words(k) == want) {
            50
        } else if want.len() >= 3 && bare.split(' ').any(|w| w.starts_with(&want)) {
            40
        } else {
            0
        }
    };
    let best = apps.iter().map(|a| score(a)).max().unwrap_or(0);
    if best == 0 {
        return Err(format!("I don't see an app called \"{}\".", clip(asked)));
    }
    let mut found: Vec<&App> = apps.iter().filter(|a| score(a) == best).collect();
    found.sort_by(|a, b| a.id.cmp(&b.id));
    // Forge's own first, when the words fit more than one.
    let own: Vec<&App> = found.iter().copied().filter(|a| a.id.starts_with("org.forgeos.")).collect();
    match (found.len(), own.len()) {
        (1, _) => Ok(found[0]),
        (_, 1) => Ok(own[0]),
        _ => Err(format!("Which one: {}?", found.iter().take(4).map(|a| clip(&a.name)).collect::<Vec<_>>().join(", "))),
    }
}

fn find_window(d: &dyn Desktop, target: &Target, opened: &[u32]) -> Result<Toplevel, String> {
    let state = d.comp()?;
    let all = state.toplevels;
    let found = match target {
        Target::Opened => opened.first().and_then(|id| all.iter().find(|t| t.id == *id)).cloned(),
        // Striker's panel holds the keyboard itself, so "this window" is the
        // focused one or else the one on top (they come top first).
        // Nor is the assistant's own window meant.
        Target::Current => {
            let others: Vec<&Toplevel> = all.iter().filter(|t| !t.app_id.starts_with("org.forgeos.striker")).collect();
            others.iter().find(|t| t.focused).or_else(|| others.iter().find(|t| !t.minimized && t.workspace == state.active_workspace)).map(|t| (*t).clone())
        }
        Target::Named(name) if name.starts_with('#') => all.iter().find(|t| name[1..].parse() == Ok(t.id)).cloned(),
        Target::Named(name) => {
            let want = words(name);
            if want.is_empty() {
                return Err("Which window?".into());
            }
            let has = |s: &str| format!(" {} ", words(s)).contains(&format!(" {want} "));
            // By app first: a title says whatever its page wants it to say.
            let mut found: Vec<&Toplevel> = all.iter().filter(|t| has(&t.app_id)).collect();
            if found.is_empty() {
                found = all.iter().filter(|t| has(&t.title)).collect();
            }
            match found.len() {
                0 => return Err(format!("I don't see a window called \"{}\".", clip(name))),
                1 => Some(found[0].clone()),
                _ => found.iter().find(|t| t.focused).map(|t| (*t).clone()).ok_or_else(|| {
                    format!("Which one: {}?", found.iter().take(4).map(|t| window_name(t)).collect::<Vec<_>>().join(", "))
                }).map(Some)?,
            }
        }
    };
    found.ok_or_else(|| match target {
        Target::Opened => "The window didn't appear, so I left it at that.".into(),
        _ => "There is no window here to do that to.".into(),
    })
}

/// What Striker last did to this setting and hasn't undone.
fn known<'a>(history: &'a History, setting: &Setting) -> Option<&'a Value> {
    history.cards.iter().rev().find(|c| c.state == State::Done && c.setting.as_ref() == Some(setting)).map(|c| &c.after)
}

/// Writes `want` and looks that it took.
fn change(d: &dyn Desktop, title: &str, setting: Setting, before: Value, want: Value, show: impl Fn(&Value) -> String) -> Result<Outcome, String> {
    let mut out = Outcome::plain(title);
    out.from = show(&before);
    if setting.matches(&before, &want) {
        out.to = out.from.clone();
        out.note = "Already so; nothing changed.".into();
        return Ok(out);
    }
    setting.write(d, &want)?;
    let after = setting.settle(d, |now| setting.matches(now, &want)).ok_or("I couldn't read it back")?;
    if !setting.matches(&after, &want) {
        return Err(format!("I asked for {}, but it still says {}.", show(&want), show(&after)));
    }
    out.to = show(&after);
    out.setting = Some(setting);
    out.before = before;
    out.after = after;
    Ok(out)
}

fn flip(d: &dyn Desktop, title: &str, setting: Setting, want: bool) -> Result<Outcome, String> {
    let before = setting.read(d, None)?;
    change(d, title, setting, before, json!(want), on_off)
}

fn level(d: &dyn Desktop, title: &str, setting: Setting, level: Level, min: u32, max: u32) -> Result<Outcome, String> {
    let before = setting.read(d, None)?;
    let was = before.as_u64().unwrap_or(0) as u32;
    let want = match level {
        Level::Set(n) => n.clamp(min, max),
        // A step never takes it past 100, nor down from where it was higher.
        Level::Change(step) => (i64::from(was) + i64::from(step)).clamp(i64::from(min), i64::from(if step > 0 { was.max(100) } else { max })) as u32,
    };
    change(d, title, setting, before, json!(want), percent)
}

fn launch(d: &dyn Desktop, title: String, command: String, opened: &mut Vec<u32>) -> Result<Outcome, String> {
    let had: Vec<u32> = d.comp()?.toplevels.iter().map(|t| t.id).collect();
    d.request(Request::Launch { command })?;
    let end = Instant::now() + d.launch_patience();
    let new: Vec<u32> = loop {
        let new: Vec<u32> = d.comp()?.toplevels.iter().map(|t| t.id).filter(|id| !had.contains(id)).collect();
        if !new.is_empty() || Instant::now() >= end {
            break new;
        }
        std::thread::sleep(d.patience().1);
    };
    let mut out = Outcome::plain(title);
    if new.is_empty() {
        out.note = "No new window appeared (it may have been open already), so there is nothing to undo.".into();
    } else {
        out.to = "opened".into();
        out.setting = Some(Setting::Windows(new.clone()));
        out.before = json!([]);
        out.after = json!(new.clone());
    }
    *opened = new;
    Ok(out)
}

fn duration(secs: u32) -> String {
    let (h, m, s) = (secs / 3600, secs / 60 % 60, secs % 60);
    let mut parts = Vec::new();
    for (n, unit) in [(h, "hour"), (m, "minute"), (s, "second")] {
        if n > 0 {
            parts.push(format!("{n} {unit}{}", if n == 1 { "" } else { "s" }));
        }
    }
    parts.join(" ")
}

fn perform(d: &dyn Desktop, action: &Action, history: &History, card: u32, opened: &mut Vec<u32>, emit: &mut dyn FnMut(Note)) -> Result<Outcome, String> {
    match action {
        Action::Theme(mode) => {
            let before = Setting::Theme.read(d, None)?;
            let dark = before["dark"] == true;
            let mut want = before.clone();
            match mode {
                ThemeMode::Auto => want["fields"]["followWallpaperBrightness"] = json!(true),
                ThemeMode::Light => want["dark"] = json!(false),
                ThemeMode::Dark => want["dark"] = json!(true),
                ThemeMode::Toggle => want["dark"] = json!(!dark),
            }
            if *mode == ThemeMode::Auto {
                if before["fields"]["followWallpaperBrightness"] == true {
                    let mut out = Outcome::plain("Appearance");
                    out.from = mode_name(&before);
                    out.to = out.from.clone();
                    out.note = "Already so; nothing changed.".into();
                    return Ok(out);
                }
                Setting::Theme.write(d, &want)?;
                // The daemon then picks light or dark from the picture.
                std::thread::sleep(d.patience().1 * 8);
                let after = Setting::Theme.read(d, None)?;
                let mut out = Outcome::plain("Appearance");
                (out.from, out.to) = (mode_name(&before), mode_name(&after));
                (out.setting, out.before, out.after) = (Some(Setting::Theme), before, after);
                return Ok(out);
            }
            if want["dark"] == before["dark"] {
                let mut out = Outcome::plain("Appearance");
                out.from = mode_name(&before);
                out.to = out.from.clone();
                out.note = "Already so; nothing changed.".into();
                return Ok(out);
            }
            d.request(Request::SetDark { enabled: want["dark"] == true })?;
            let after = Setting::Theme.settle(d, |now| now["dark"] == want["dark"]).ok_or("I couldn't read it back")?;
            if after["dark"] != want["dark"] {
                return Err("The desktop didn't change its appearance.".into());
            }
            let mut out = Outcome::plain("Appearance");
            (out.from, out.to) = (mode_name(&before), mode_name(&after));
            (out.setting, out.before, out.after) = (Some(Setting::Theme), before, after);
            Ok(out)
        }
        Action::Accent(hex) => {
            let before = Setting::Accent.read(d, None)?;
            let mut want = before.clone();
            want["fields"]["accent"] = json!(hex);
            want["fields"]["accentFromWallpaper"] = json!(false);
            change(d, "Accent colour", Setting::Accent, before, want, accent_name)
        }
        Action::Wallpaper(wall) => {
            let before = Setting::Wallpaper.read(d, None)?;
            let request = match wall {
                Wall::Next => Request::WallpaperNext,
                Wall::Previous => Request::WallpaperPrev,
                Wall::Named(name) => {
                    let Reply::Wallpapers(all) = d.request(Request::WallpaperList { folder: None })? else {
                        return Err("I couldn't list the wallpapers.".into());
                    };
                    let want = words(name).replace(" wallpaper", "");
                    let found = all.iter().find(|w| words(&w.name) == want).or_else(|| all.iter().find(|w| !want.is_empty() && words(&w.name).contains(&want)));
                    let target = match found {
                        Some(w) => w.path.clone(),
                        None if name.contains('/') => {
                            let path = paths::openable(&d.home(), name)?;
                            path.to_string_lossy().into_owned()
                        }
                        None => return Err(format!("I don't have a wallpaper called \"{}\".", clip(name))),
                    };
                    Request::WallpaperSet { target }
                }
            };
            d.request(request)?;
            let after = Setting::Wallpaper.settle(d, |now| now["path"] != before["path"]).ok_or("I couldn't read it back")?;
            let show = |v: &Value| v["path"].as_str().map_or_else(|| "none".into(), file_name);
            let mut out = Outcome::plain("Wallpaper");
            (out.from, out.to) = (show(&before), show(&after));
            if after["path"] == before["path"] {
                out.note = "It is the same picture as before.".into();
            } else if before["path"].is_null() {
                out.note = "There was no wallpaper before, so this can't be undone.".into();
            } else {
                (out.setting, out.before, out.after) = (Some(Setting::Wallpaper), before, after);
            }
            Ok(out)
        }
        Action::Volume(l) => level(d, "Volume", Setting::Volume, *l, 0, VOLUME_MAX),
        Action::Brightness(l) => level(d, "Brightness", Setting::Brightness, *l, BRIGHTNESS_MIN, 100),
        Action::Mute(on) => flip(d, "Speakers muted", Setting::Muted, *on),
        Action::MicMute(on) => flip(d, "Microphone muted", Setting::MicMuted, *on),
        Action::Dnd(on) => flip(d, "Do not disturb", Setting::Dnd, *on),
        Action::Wifi(on) => flip(d, "Wi-Fi", Setting::Wifi, *on),
        Action::Bluetooth(on) => flip(d, "Bluetooth", Setting::Bluetooth, *on),
        Action::KeepAwake(on) => flip(d, "Keep awake", Setting::KeepAwake, *on),
        Action::PowerProfile(p) => {
            let before = Setting::PowerProfile.read(d, None)?;
            let known = d.daemon()?.power.profiles;
            if !known.iter().any(|k| k == p) {
                return Err(format!("This computer only offers: {}.", known.join(", ")));
            }
            change(d, "Power profile", Setting::PowerProfile, before, json!(p), |v| v.as_str().unwrap_or("").into())
        }
        Action::Tiling(on) => {
            let ws = d.comp()?.active_workspace;
            let setting = Setting::Tiling(ws);
            let before = setting.read(d, None)?;
            let want = on.unwrap_or(before != true);
            change(d, &format!("Tiling on workspace {ws}"), setting, before, json!(want), on_off)
        }
        Action::Snap(target, edge) => {
            let w = find_window(d, target, opened)?;
            let setting = Setting::Place(w.id);
            let before = setting.read(d, known(history, &setting))?;
            d.request(Request::Snap { window: Some(w.id), edge: *edge })?;
            let after = if *edge == SnapEdge::Restore { json!("free") } else { json!(edge_name(*edge)) };
            if *edge == SnapEdge::Top {
                setting.settle(d, |now| now == &after);
            }
            let mut out = Outcome::plain(format!("Window \"{}\"", window_name(&w)));
            let show = |v: &Value| match v.as_str() {
                Some("free") => "where it was".to_string(),
                Some("maximise") => "maximised".into(),
                s => s.unwrap_or("").into(),
            };
            (out.from, out.to) = (show(&before), show(&after));
            if before == json!("free") && *edge != SnapEdge::Restore {
                out.note = "Undo puts it back where it was.".into();
            }
            if before != after {
                (out.setting, out.before, out.after) = (Some(setting), before, after);
            }
            Ok(out)
        }
        Action::Move(target, ws) => {
            let count = d.comp()?.workspaces.len() as u32;
            if *ws > count {
                return Err(format!("There are only {count} workspaces."));
            }
            let w = find_window(d, target, opened)?;
            let setting = Setting::WindowWorkspace(w.id);
            let before = setting.read(d, None)?;
            change(d, &format!("Window \"{}\"", window_name(&w)), setting, before, json!(ws), |v| format!("workspace {v}"))
        }
        Action::Focus(target) => {
            let w = find_window(d, target, opened)?;
            let before = Setting::Focus.read(d, None)?;
            d.request(Request::FocusWindow { window: w.id })?;
            let mut out = Outcome::plain(format!("Switched to \"{}\"", window_name(&w)));
            if before.is_u64() && before != json!(w.id) {
                (out.setting, out.before, out.after) = (Some(Setting::Focus), before, json!(w.id));
            } else {
                out.note = "No other window had the keyboard, so there is nothing to undo.".into();
            }
            Ok(out)
        }
        Action::Close(target) => {
            let w = find_window(d, target, opened)?;
            d.request(Request::CloseWindow { window: Some(w.id) })?;
            let mut out = Outcome::plain(format!("Close \"{}\"", window_name(&w)));
            out.note = "A closed window can't be brought back.".into();
            Ok(out)
        }
        Action::Workspace(spot) => {
            let state = d.comp()?;
            let count = state.workspaces.len().max(1) as u32;
            let want = match spot {
                Spot::Number(n) if *n > count => return Err(format!("There are only {count} workspaces.")),
                Spot::Number(n) => *n,
                Spot::Next => state.active_workspace % count + 1,
                Spot::Previous => (state.active_workspace + count - 2) % count + 1,
            };
            let before = json!(state.active_workspace);
            change(d, "Workspace", Setting::Workspace, before, json!(want), |v| v.to_string())
        }
        Action::OpenApp(name) => {
            let apps = d.apps();
            let app = find_app(&apps, d, name)?;
            let command = if app.terminal { format!("{} -e {}", d.config().default_apps.terminal, app.exec) } else { app.exec.clone() };
            launch(d, format!("Open {}", clip(&app.name)), command, opened)
        }
        Action::OpenPath(asked) => {
            let path = paths::openable(&d.home(), asked)?;
            let program = if path.is_dir() { d.config().default_apps.files } else { "xdg-open".into() };
            let name = path.file_name().map_or_else(|| "Home".to_string(), |n| clip(&n.to_string_lossy()));
            launch(d, format!("Open {name}"), format!("{program} {}", paths::quote(&path.to_string_lossy())), opened)
        }
        Action::OpenSettings(page) => {
            let program = d.config().default_apps.settings;
            let (title, command) = if page.is_empty() { ("Open Settings".into(), program) } else { (format!("Open Settings: {page}"), format!("{program} --page {page}")) };
            launch(d, title, command, opened)
        }
        Action::Screenshot => {
            emit(Note::Hide);
            std::thread::sleep(d.patience().1 * 7);
            let Reply::Path(path) = d.request(Request::Screenshot { path: None, region: None, window: None })? else {
                return Err("I couldn't take the picture.".into());
            };
            let setting = Setting::File(PathBuf::from(&path));
            setting.settle(d, |now| now == true);
            let mut out = Outcome::plain("Screenshot");
            let shown = PathBuf::from(&path);
            out.to = shown.strip_prefix(d.home()).map_or(path, |p| format!("~/{}", p.display()));
            out.note = "Undo moves it to the trash.".into();
            (out.setting, out.before, out.after) = (Some(setting), json!(false), json!(true));
            Ok(out)
        }
        Action::Lock => {
            d.request(Request::Lock)?;
            Ok(Outcome::plain("Lock the screen"))
        }
        Action::Power(p) => {
            let name = POWER.iter().find(|x| x.1 == *p).map_or("", |x| x.0);
            d.request(Request::Power { action: *p })?;
            Ok(Outcome::plain(sentence(name)))
        }
        Action::Timer { secs, message } => {
            let id = format!("{card}-{}", SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis()));
            d.timer_start(&id, *secs, message)?;
            let mut out = Outcome::plain(if message.is_empty() { "Timer".into() } else { format!("Reminder: {}", clip(message)) });
            out.to = duration(*secs);
            out.note = "Undo cancels it. It doesn't survive logging out.".into();
            (out.setting, out.before, out.after) = (Some(Setting::Timer(id)), json!(false), json!(true));
            Ok(out)
        }
        Action::Media(play) => match play {
            Play::Play | Play::Pause => {
                let before = Setting::Playing.read(d, None)?;
                change(d, "Music and video", Setting::Playing, before, json!(*play == Play::Play), |v| if v == true { "playing" } else { "paused" }.into())
            }
            Play::Next | Play::Previous => {
                Setting::Playing.read(d, None)?;
                let action = if *play == Play::Next { forge_ipc::MediaAction::Next } else { forge_ipc::MediaAction::Previous };
                d.request(Request::Media { action })?;
                let mut out = Outcome::plain(if *play == Play::Next { "Next track" } else { "Previous track" });
                out.note = "A skipped track can't be put back where it was.".into();
                Ok(out)
            }
        },
    }
}

fn sentence(s: &str) -> String {
    let mut c = s.chars();
    c.next().map(|f| f.to_uppercase().chain(c).collect()).unwrap_or_default()
}

/// What a card waiting for a yes says.
fn question(d: &dyn Desktop, action: &Action, opened: &[u32]) -> Result<(String, Action), String> {
    Ok(match action {
        Action::Close(target) => {
            let w = find_window(d, target, opened)?;
            // The yes is for this window, whatever is on top by then.
            (format!("Close \"{}\"?", window_name(&w)), Action::Close(Target::Named(format!("#{}", w.id))))
        }
        Action::Wifi(_) => ("Turn Wi-Fi off?".into(), action.clone()),
        Action::Bluetooth(_) => ("Turn Bluetooth off? Wireless keyboards and headphones disconnect.".into(), action.clone()),
        Action::Lock => ("Lock the screen?".into(), action.clone()),
        Action::Power(p) => (format!("{}?", sentence(POWER.iter().find(|x| x.1 == *p).map_or("", |x| x.0))), action.clone()),
        _ => {
            // The yes is for the window that was meant when it was asked.
            let pin = |t: &Target| find_window(d, t, opened).map(|w| (Target::Named(format!("#{}", w.id)), format!("\"{}\"", window_name(&w))));
            let (title, fixed) = match action {
                Action::Snap(t, edge) => pin(t).map(|(t, n)| (format!("Move {n}: {}", edge_name(*edge)), Action::Snap(t, *edge)))?,
                Action::Move(t, n) => pin(t).map(|(t, name)| (format!("Send {name} to workspace {n}"), Action::Move(t, *n)))?,
                Action::Focus(t) => pin(t).map(|(t, n)| (format!("Switch to {n}"), Action::Focus(t)))?,
                _ => (wanted(action), action.clone()),
            };
            (format!("{title}?"), fixed)
        }
    })
}

/// An action in words, for a question.
fn wanted(action: &Action) -> String {
    let on = |b: bool| if b { "on" } else { "off" };
    let level = |what: &str, l: &Level| match l {
        Level::Set(n) => format!("Set the {what} to {n}%"),
        Level::Change(n) => format!("Turn the {what} {}", if *n > 0 { "up" } else { "down" }),
    };
    match action {
        Action::Theme(ThemeMode::Light) => "Switch to the light appearance".into(),
        Action::Theme(ThemeMode::Dark) => "Switch to the dark appearance".into(),
        Action::Theme(_) => "Change the appearance".into(),
        Action::Accent(c) => format!("Make the accent colour {c}"),
        Action::Wallpaper(_) => "Change the wallpaper".into(),
        Action::Volume(l) => level("volume", l),
        Action::Brightness(l) => level("brightness", l),
        Action::Mute(b) => format!("Turn mute {}", on(*b)),
        Action::MicMute(b) => format!("Turn the microphone mute {}", on(*b)),
        Action::Dnd(b) => format!("Turn do not disturb {}", on(*b)),
        Action::Wifi(b) => format!("Turn Wi-Fi {}", on(*b)),
        Action::Bluetooth(b) => format!("Turn Bluetooth {}", on(*b)),
        Action::PowerProfile(p) => format!("Use the {p} power profile"),
        Action::Tiling(_) => "Change the tiling".into(),
        Action::Workspace(Spot::Number(n)) => format!("Go to workspace {n}"),
        Action::Workspace(_) => "Go to another workspace".into(),
        Action::OpenApp(n) => format!("Open {}", clip(n)),
        Action::OpenPath(p) => format!("Open {}", clip(p)),
        Action::OpenSettings(_) => "Open Settings".into(),
        Action::Screenshot => "Take a screenshot".into(),
        Action::KeepAwake(b) => format!("Turn keep awake {}", on(*b)),
        Action::Timer { secs, message } => {
            let what = if message.is_empty() { "a timer".into() } else { format!("a reminder \"{}\"", clip(message)) };
            format!("Set {what} for {}", duration(*secs))
        }
        Action::Media(_) => "Control music and video".into(),
        other => title_of(other),
    }
}

/// Already off: nothing to ask.
fn nothing_to_do(d: &dyn Desktop, action: &Action) -> bool {
    match action {
        Action::Wifi(false) => Setting::Wifi.read(d, None).is_ok_and(|v| v == false),
        Action::Bluetooth(false) => Setting::Bluetooth.read(d, None).is_ok_and(|v| v == false),
        _ => false,
    }
}

fn finish(card: &mut Card, result: Result<Outcome, String>) {
    match result {
        Ok(o) => {
            (card.title, card.from, card.to, card.note) = (o.title, o.from, o.to, o.note);
            card.undoable = o.setting.is_some();
            (card.setting, card.before, card.after) = (o.setting, o.before, o.after);
            card.state = State::Done;
        }
        Err(e) => {
            card.note = sentence(&e);
            card.state = State::Failed;
        }
    }
}

fn title_of(action: &Action) -> String {
    crate::setting::title(action)
}

/// Runs one request's actions in order. Disruptive ones wait for a yes.
pub fn run(d: &dyn Desktop, actions: &[Action], emit: &mut dyn FnMut(Note)) -> Result<Vec<Card>, String> {
    run_asking(d, actions, false, emit)
}

/// As [`run`]; with `ask`, every one of them waits for a yes.
pub fn run_asking(d: &dyn Desktop, actions: &[Action], ask: bool, emit: &mut dyn FnMut(Note)) -> Result<Vec<Card>, String> {
    let mut store = open_store(d)?;
    store.history.next += 1;
    let group = store.history.next;
    // A new request drops older questions: a later "yes" must not be a stale one.
    for card in store.history.cards.iter_mut().filter(|c| c.state == State::Pending) {
        card.state = State::Cancelled;
        card.note = "Not answered, so left as it was.".into();
        card.action = None;
        emit(Note::Card(card));
    }
    let mut opened = Vec::new();
    let mut cards = Vec::new();
    for action in actions {
        store.history.next += 1;
        let id = store.history.next;
        let mut card = Card {
            id,
            group,
            title: title_of(action),
            from: String::new(),
            to: String::new(),
            note: String::new(),
            state: State::Failed,
            undoable: false,
            action: None,
            setting: None,
            before: Value::Null,
            after: Value::Null,
        };
        if ask || action.disruptive() && !nothing_to_do(d, action) {
            match question(d, action, &opened) {
                Ok((title, fixed)) => {
                    card.title = title;
                    card.action = Some(fixed);
                    card.state = State::Pending;
                }
                Err(e) => card.note = e,
            }
        } else {
            let result = perform(d, action, &store.history, id, &mut opened, emit);
            finish(&mut card, result);
        }
        emit(Note::Card(&card));
        store.history.cards.push(card.clone());
        cards.push(card);
        store.save()?;
    }
    Ok(cards)
}

/// The answer to a card that asked.
pub fn confirm(d: &dyn Desktop, id: u32, yes: bool, emit: &mut dyn FnMut(Note)) -> Result<Card, String> {
    let mut store = open_store(d)?;
    let at = store.history.cards.iter().position(|c| c.id == id && c.state == State::Pending).ok_or("That question is no longer open.")?;
    let mut card = store.history.cards[at].clone();
    if !yes {
        card.state = State::Cancelled;
        card.note = "Left as it was.".into();
        card.action = None;
    } else {
        let action = card.action.take().ok_or("That question is no longer open.")?;
        let asked = card.title.trim_end_matches('?').to_string();
        let result = match &action {
            // "#id": the window that was asked about.
            Action::Close(Target::Named(n)) if n.starts_with('#') => {
                let id: u32 = n[1..].parse().map_err(|_| "bad window")?;
                d.request(Request::CloseWindow { window: Some(id) }).map(|_| {
                    let mut out = Outcome::plain(asked);
                    out.note = "A closed window can't be brought back.".into();
                    out
                })
            }
            _ => perform(d, &action, &store.history, id, &mut Vec::new(), emit),
        };
        card.title = title_of(&action);
        finish(&mut card, result);
    }
    emit(Note::Card(&card));
    store.history.cards[at] = card.clone();
    store.save()?;
    Ok(card)
}

fn revert(d: &dyn Desktop, card: &mut Card) {
    let Some(setting) = card.setting.clone() else { return };
    let now = setting.read(d, Some(&card.after));
    let changed = match &now {
        Ok(now) => !setting.matches(now, &card.after),
        Err(_) => false,
    };
    if let Setting::Timer(_) = setting
        && changed
    {
        card.note = "The timer had already gone off.".into();
        card.state = State::Undone;
        card.undoable = false;
        return;
    }
    // Opened windows that are already closed leave nothing to close.
    let result = now.and_then(|_| setting.write(d, &card.before)).and_then(|()| {
        let back = setting.settle(d, |v| setting.matches(v, &card.before) || matches!(setting, Setting::Place(_)));
        match back {
            Some(v) if setting.matches(&v, &card.before) || matches!(setting, Setting::Place(_)) => Ok(()),
            _ if matches!(setting, Setting::Windows(_)) => Err("the window is still open (it may be asking to save)".into()),
            _ => Err("it didn't go back".into()),
        }
    });
    match result {
        Ok(()) => {
            card.state = State::Undone;
            card.undoable = false;
            card.note = match (changed, &setting) {
                (false, _) => "Put back.".into(),
                (true, Setting::Windows(_)) => "It had been closed already.".into(),
                (true, _) => "Something else had changed this since; it is back to how it was before Striker.".into(),
            };
        }
        Err(e) => card.note = format!("Couldn't undo: {e}."),
    }
}

/// Undoes one card, or with None everything the last request changed.
pub fn undo(d: &dyn Desktop, id: Option<u32>, emit: &mut dyn FnMut(Note)) -> Result<Vec<Card>, String> {
    let mut store = open_store(d)?;
    let undoable = |c: &Card| c.state == State::Done && c.undoable;
    let group = match id {
        Some(_) => None,
        None => store.history.cards.iter().filter(|c| undoable(c)).map(|c| c.group).max(),
    };
    let which: Vec<usize> = (0..store.history.cards.len())
        .rev()
        .filter(|&i| {
            let c = &store.history.cards[i];
            undoable(c) && (id == Some(c.id) || group == Some(c.group))
        })
        .collect();
    if which.is_empty() {
        return Err("There is nothing to undo.".into());
    }
    let mut out = Vec::new();
    for i in which {
        let mut card = store.history.cards[i].clone();
        revert(d, &mut card);
        emit(Note::Card(&card));
        store.history.cards[i] = card.clone();
        out.push(card);
        store.save()?;
    }
    Ok(out)
}
