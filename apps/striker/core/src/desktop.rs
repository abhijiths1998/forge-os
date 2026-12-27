//! The desktop as Striker sees it: the two forge sockets, the theme file, the
//! installed apps, and timers. A trait, so tests use a made-up one.

use std::{
    path::PathBuf,
    process::{Command, Stdio},
    time::Duration,
};

use forge_ipc::{Client, CompState, Config, DaemonState, Reply, Request, apps::App, comp_socket, daemon_socket};
use serde_json::{Map, Value};

pub trait Desktop: Send + Sync {
    fn comp(&self) -> Result<CompState, String>;
    fn daemon(&self) -> Result<DaemonState, String>;
    fn request(&self, req: Request) -> Result<Reply, String>;
    fn apps(&self) -> Vec<App>;
    fn config(&self) -> Config;
    /// theme.json as written.
    fn theme(&self) -> Map<String, Value>;
    fn write_theme(&self, theme: &Map<String, Value>) -> Result<(), String>;
    fn home(&self) -> PathBuf;
    /// Where the history and timers live: gone when the session ends.
    fn state_dir(&self) -> PathBuf;
    fn timer_start(&self, id: &str, secs: u32, message: &str) -> Result<(), String>;
    /// How long to give a change to show, and the step between looks.
    fn patience(&self) -> (Duration, Duration) {
        (Duration::from_millis(2000), Duration::from_millis(60))
    }
    /// How long an app gets to open its window.
    fn launch_patience(&self) -> Duration {
        Duration::from_secs(8)
    }

    fn timer_file(&self, id: &str) -> PathBuf {
        self.state_dir().join(format!("timer-{id}"))
    }
}

/// Where the desktop's own requests go: hearth-comp, else hearth-daemon.
fn for_comp(req: &Request) -> bool {
    use Request as R;
    matches!(
        req,
        R::CompState
            | R::SwitchWorkspace { .. }
            | R::MoveToWorkspace { .. }
            | R::FocusWindow { .. }
            | R::CloseWindow { .. }
            | R::Snap { .. }
            | R::ToggleTiling { .. }
            | R::Launch { .. }
            | R::Screenshot { .. }
            | R::Lock
            | R::SetKeepAwake { .. }
    )
}

pub struct Real;

impl Desktop for Real {
    fn comp(&self) -> Result<CompState, String> {
        match self.request(Request::CompState)? {
            Reply::Comp(s) => Ok(s),
            _ => Err("the desktop answered with something else".into()),
        }
    }

    fn daemon(&self) -> Result<DaemonState, String> {
        match self.request(Request::DaemonState)? {
            Reply::Daemon(s) => Ok(s),
            _ => Err("the desktop answered with something else".into()),
        }
    }

    fn request(&self, req: Request) -> Result<Reply, String> {
        let path = if for_comp(&req) { comp_socket() } else { daemon_socket() };
        let mut client = Client::connect(&path, "striker").map_err(|_| "I can't reach the desktop (is this a Forge session?)".to_string())?;
        let _ = client.stream().set_read_timeout(Some(Duration::from_secs(15)));
        client.request(req).map_err(|e| match e {
            forge_ipc::IpcError::Server(m) => m,
            e => e.to_string(),
        })
    }

    fn apps(&self) -> Vec<App> {
        forge_ipc::apps::scan()
    }

    fn config(&self) -> Config {
        Config::load().0
    }

    fn theme(&self) -> Map<String, Value> {
        std::fs::read_to_string(theme_file()).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
    }

    fn write_theme(&self, theme: &Map<String, Value>) -> Result<(), String> {
        let path = theme_file();
        let text = serde_json::to_string_pretty(theme).map_err(|e| e.to_string())? + "\n";
        let tmp = path.with_extension("striker-tmp");
        std::fs::create_dir_all(path.parent().ok_or("no config folder")?)
            .and_then(|()| std::fs::write(&tmp, text))
            .and_then(|()| std::fs::rename(&tmp, &path))
            .map_err(|e| format!("I couldn't write the theme: {e}"))
    }

    fn home(&self) -> PathBuf {
        std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default()
    }

    fn state_dir(&self) -> PathBuf {
        let base = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
        base.join("striker")
    }

    /// A process of its own, so the reminder comes even with the panel shut.
    fn timer_start(&self, id: &str, secs: u32, message: &str) -> Result<(), String> {
        use std::os::unix::process::CommandExt;
        let file = self.timer_file(id);
        std::fs::create_dir_all(self.state_dir()).and_then(|()| std::fs::write(&file, message)).map_err(|e| e.to_string())?;
        let me = std::env::current_exe().map_err(|e| e.to_string())?;
        Command::new(me)
            .args(["__timer", &file.to_string_lossy(), &secs.to_string()])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .process_group(0)
            .spawn()
            .map(|_| ())
            .map_err(|e| format!("I couldn't start the timer: {e}"))
    }
}

fn theme_file() -> PathBuf {
    let config = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config"));
    config.join("forge/theme.json")
}

/// The timer's own process: waits, and reminds unless its file has gone
/// (cancelled) or been taken by a newer timer.
pub fn run_timer(file: &str, secs: u64) {
    let Ok(written) = std::fs::metadata(file).and_then(|m| m.modified()) else { return };
    let end = std::time::SystemTime::now() + Duration::from_secs(secs);
    while std::time::SystemTime::now() < end {
        std::thread::sleep(Duration::from_millis(500));
        if std::fs::metadata(file).and_then(|m| m.modified()).ok() != Some(written) {
            return;
        }
    }
    let message = std::fs::read_to_string(file).unwrap_or_default();
    let _ = std::fs::remove_file(file);
    let body = if message.is_empty() { "Time is up." } else { &message };
    // "--": the message is never read as an option.
    let _ = Command::new("notify-send").args(["-a", "Striker", "-u", "critical", "-i", "org.forgeos.striker", "--", "Striker", body]).status();
}
