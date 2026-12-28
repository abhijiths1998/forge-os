//! A made-up desktop, for tests.

use std::{
    path::PathBuf,
    sync::{
        Mutex,
        atomic::{AtomicU32, Ordering},
    },
    time::Duration,
};

use forge_ipc::{
    CompState, Config, DaemonState, Media, Reply, Request, SnapEdge, Toplevel, WallpaperInfo, WallpaperItem, Workspace, apps::App,
};
use serde_json::{Map, Value, json};

use crate::desktop::Desktop;

#[derive(Default)]
pub struct World {
    pub comp: CompState,
    pub daemon: DaemonState,
    pub theme: Map<String, Value>,
    pub wallpaper: Option<String>,
    pub wallpapers: Vec<String>,
    /// Every request but the reads.
    pub log: Vec<Request>,
    /// Requests that change nothing, as a broken service would.
    pub deaf: bool,
    /// Where each window was snapped (the desktop doesn't tell).
    pub placed: std::collections::BTreeMap<u32, &'static str>,
}

pub struct Fake {
    pub world: Mutex<World>,
    pub root: PathBuf,
    pub apps: Vec<App>,
}

fn app(id: &str, name: &str, exec: &str, generic: &str) -> App {
    App { id: id.into(), name: name.into(), exec: exec.into(), generic_name: generic.into(), ..Default::default() }
}

pub fn window(id: u32, app_id: &str, title: &str) -> Toplevel {
    Toplevel { id, app_id: app_id.into(), title: title.into(), workspace: 1, focused: false, minimized: false, maximized: false, fullscreen: false, xwayland: false, attention: false, boxed: None }
}

impl Fake {
    pub fn new() -> Fake {
        static N: AtomicU32 = AtomicU32::new(0);
        let base = std::env::var_os("TMPDIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
        let root = base.join(format!("striker-test-{}-{}", std::process::id(), N.fetch_add(1, Ordering::SeqCst)));
        let _ = std::fs::remove_dir_all(&root);
        for d in ["home/Downloads", "home/Documents", "home/Pictures/Screenshots", "home/.ssh", "state"] {
            std::fs::create_dir_all(root.join(d)).unwrap();
        }
        let mut w = World::default();
        w.comp.active_workspace = 1;
        w.comp.workspaces = (1..=4).map(|id| Workspace { id, name: id.to_string(), active: id == 1, windows: 0, tiling: false, output: None }).collect();
        w.comp.toplevels = vec![window(1, "org.forgeos.meniscus", "shell"), window(2, "firefox", "News")];
        w.comp.toplevels[0].focused = true;
        let d = &mut w.daemon;
        d.dark = true;
        (d.audio.available, d.audio.volume, d.audio.mic_volume) = (true, 40, 80);
        (d.brightness.available, d.brightness.percent) = (true, 70);
        (d.network.available, d.network.wifi_enabled) = (true, true);
        (d.bluetooth.available, d.bluetooth.enabled) = (true, true);
        d.power.available = true;
        d.power.active = "balanced".into();
        d.power.profiles = vec!["power-saver".into(), "balanced".into(), "performance".into()];
        d.media = Some(Media { player: "p".into(), title: "t".into(), artist: String::new(), album: String::new(), art_url: String::new(), playing: true, can_next: true, can_previous: true, position_ms: 0, length_ms: 0 });
        w.theme = json!({"dark": true, "accent": "#7F8EF5", "accentFromWallpaper": true, "blur": 7}).as_object().unwrap().clone();
        w.wallpapers = vec!["/w/Dusk.png".into(), "/w/Day.png".into(), "/w/Rest.png".into()];
        w.wallpaper = Some(w.wallpapers[0].clone());
        let apps = vec![
            app("org.forgeos.etch", "Etch", "etch", "Notes"),
            app("org.forgeos.ingot", "Ingot", "ingot", "File Manager"),
            app("org.forgeos.prospector", "Prospector", "prospector", "Web Browser"),
            app("firefox", "Firefox", "firefox", "Web Browser"),
            app("org.forgeos.meniscus", "Meniscus", "meniscus", "Terminal"),
        ];
        Fake { world: Mutex::new(w), root, apps }
    }

    pub fn w(&self) -> std::sync::MutexGuard<'_, World> {
        self.world.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn timer_count(&self) -> usize {
        std::fs::read_dir(self.root.join("state")).map(|d| d.flatten().filter(|e| e.file_name().to_string_lossy().starts_with("timer-")).count()).unwrap_or(0)
    }
}

impl Default for Fake {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for Fake {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.root);
    }
}

impl Desktop for Fake {
    fn comp(&self) -> Result<CompState, String> {
        Ok(self.w().comp.clone())
    }

    fn daemon(&self) -> Result<DaemonState, String> {
        Ok(self.w().daemon.clone())
    }

    fn request(&self, req: Request) -> Result<Reply, String> {
        use Request as R;
        let mut w = self.w();
        match &req {
            R::WallpaperCurrent => return Ok(Reply::Wallpaper(WallpaperInfo { path: w.wallpaper.clone(), palette: None })),
            R::WallpaperList { .. } => {
                return Ok(Reply::Wallpapers(
                    w.wallpapers.iter().map(|p| WallpaperItem { path: p.clone(), name: p.trim_start_matches("/w/").trim_end_matches(".png").into(), ..Default::default() }).collect(),
                ));
            }
            _ => {}
        }
        w.log.push(req.clone());
        if w.deaf {
            return Ok(Reply::Ok);
        }
        let step = |w: &mut World, by: usize| {
            let at = w.wallpapers.iter().position(|p| Some(p) == w.wallpaper.as_ref()).unwrap_or(0);
            w.wallpaper = Some(w.wallpapers[(at + by) % w.wallpapers.len()].clone());
        };
        match req {
            R::SetDark { enabled } => {
                w.daemon.dark = enabled;
                w.theme.insert("dark".into(), json!(enabled));
                if w.theme.get("followWallpaperBrightness") == Some(&json!(true)) {
                    let now = w.wallpaper.clone();
                    w.theme.insert("wallpaperBrightnessOf".into(), json!(now));
                }
            }
            R::WallpaperSet { target } => w.wallpaper = Some(target),
            R::WallpaperNext => step(&mut w, 1),
            R::WallpaperPrev => step(&mut w, 2),
            R::SetVolume { percent } => w.daemon.audio.volume = percent,
            R::SetMuted { muted } => w.daemon.audio.muted = muted,
            R::SetMicMuted { muted } => w.daemon.audio.mic_muted = muted,
            R::SetBrightness { percent } => w.daemon.brightness.percent = percent,
            R::SetDnd { enabled } => w.daemon.dnd = enabled,
            R::SetWifi { enabled } => w.daemon.network.wifi_enabled = enabled,
            R::SetBluetooth { enabled } => w.daemon.bluetooth.enabled = enabled,
            R::SetPowerProfile { profile } => w.daemon.power.active = profile,
            R::SetKeepAwake { enabled } => w.comp.keep_awake = enabled,
            R::ToggleTiling { workspace } => {
                let id = workspace.unwrap_or(w.comp.active_workspace);
                if let Some(ws) = w.comp.workspaces.iter_mut().find(|x| x.id == id) {
                    ws.tiling = !ws.tiling;
                }
            }
            R::Media { .. } => {
                if let Some(m) = &mut w.daemon.media {
                    m.playing = !m.playing;
                }
            }
            R::SwitchWorkspace { workspace } => w.comp.active_workspace = workspace,
            R::FocusWindow { window } => {
                for t in &mut w.comp.toplevels {
                    t.focused = t.id == window;
                }
            }
            R::CloseWindow { window } => w.comp.toplevels.retain(|t| Some(t.id) != window),
            R::MoveToWorkspace { window: Some(id), workspace } => {
                if let Some(t) = w.comp.toplevels.iter_mut().find(|t| t.id == id) {
                    t.workspace = workspace;
                }
            }
            R::Snap { window: Some(id), edge } => {
                if edge == SnapEdge::Restore {
                    w.placed.remove(&id);
                } else {
                    w.placed.insert(id, crate::setting::edge_name(edge));
                }
                if let Some(t) = w.comp.toplevels.iter_mut().find(|t| t.id == id) {
                    t.maximized = edge == SnapEdge::Top;
                }
            }
            R::Launch { command } => {
                let id = w.comp.toplevels.iter().map(|t| t.id).max().unwrap_or(0) + 1;
                let program = command.split_whitespace().next().unwrap_or("").to_string();
                w.comp.toplevels.insert(0, window(id, &program, &program));
            }
            R::Screenshot { .. } => {
                let path = self.root.join("home/Pictures/Screenshots/shot.png");
                std::fs::write(&path, "png").map_err(|e| e.to_string())?;
                return Ok(Reply::Path(path.to_string_lossy().into_owned()));
            }
            _ => {}
        }
        Ok(Reply::Ok)
    }

    fn apps(&self) -> Vec<App> {
        self.apps.clone()
    }

    fn config(&self) -> Config {
        Config::default()
    }

    fn theme(&self) -> Map<String, Value> {
        self.w().theme.clone()
    }

    fn write_theme(&self, theme: &Map<String, Value>) -> Result<(), String> {
        let mut w = self.w();
        w.theme = theme.clone();
        // The daemon follows the file.
        if let Some(dark) = theme.get("dark").and_then(Value::as_bool) {
            w.daemon.dark = dark;
        }
        Ok(())
    }

    fn home(&self) -> PathBuf {
        self.root.join("home")
    }

    fn state_dir(&self) -> PathBuf {
        self.root.join("state")
    }

    fn timer_start(&self, id: &str, _secs: u32, message: &str) -> Result<(), String> {
        std::fs::write(self.timer_file(id), message).map_err(|e| e.to_string())
    }

    fn patience(&self) -> (Duration, Duration) {
        (Duration::from_millis(30), Duration::from_millis(2))
    }

    fn launch_patience(&self) -> Duration {
        Duration::from_millis(30)
    }
}
