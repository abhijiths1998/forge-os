//! Starting programs the way forge-comp does: roles from [default_apps] with
//! fallbacks, ~/.local/bin on the PATH, Forge's environment.

use std::{
    ffi::OsString,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
};

use forge_ipc::{Config, Request};
use tokio::process::Command;

fn search_path() -> OsString {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let current = std::env::var_os("PATH").unwrap_or_default();
    let have: Vec<PathBuf> = std::env::split_paths(&current).collect();
    let mut out: Vec<PathBuf> = [".local/bin", "bin", ".cargo/bin"].iter().map(|d| home.join(d)).filter(|p| !have.contains(p) && p.is_dir()).collect();
    out.extend(have);
    for p in ["/usr/local/bin", "/usr/bin", "/bin"].map(PathBuf::from) {
        if !out.contains(&p) {
            out.push(p);
        }
    }
    std::env::join_paths(out).unwrap_or(current)
}

fn installed(command: &str) -> bool {
    let program = command.split_whitespace().find(|w| !w.split_once('=').is_some_and(|(n, _)| !n.contains('/')));
    let Some(program) = program else { return false };
    let executable = |p: &Path| p.metadata().is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0);
    if program.contains('/') {
        return executable(Path::new(program));
    }
    std::env::split_paths(&search_path()).any(|d| executable(&d.join(program)))
}

/// Runs a shell command line, reaped when it exits.
pub fn shell(command: &str, sock: &Path) {
    let mut cmd = Command::new("/bin/sh");
    cmd.arg("-c")
        .arg(command)
        .env("PATH", search_path())
        .env("FORGE_SOCK", sock)
        .env("XDG_CURRENT_DESKTOP", "Forge")
        .env("XDG_SESSION_DESKTOP", "forge")
        .env("XDG_SESSION_TYPE", "wayland")
        .env("GDK_BACKEND", "wayland,x11")
        .env("QT_QPA_PLATFORM", "wayland;xcb")
        .env("SDL_VIDEODRIVER", "wayland,x11")
        .env("MOZ_ENABLE_WAYLAND", "1")
        .env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
        .stdin(std::process::Stdio::null())
        .process_group(0);
    match cmd.spawn() {
        Ok(mut child) => {
            tokio::spawn(async move { child.wait().await });
        }
        Err(e) => tracing::warn!("couldn't start {command}: {e}"),
    }
}

pub fn notify(summary: &str, body: &str, sock: &Path) {
    let quote = |s: &str| format!("'{}'", s.replace('\'', r"'\''"));
    shell(&format!("notify-send -a ForgeDE -i dialog-warning {} {}", quote(summary), quote(body)), sock);
}

/// A role name ("terminal") or a command line.
pub fn launch(config: &Config, command: &str, sock: &Path) {
    let name = command.trim();
    let configured = config.default_apps.resolve(name);
    let chosen = if installed(configured) {
        Some(configured)
    } else {
        forge_ipc::config::DefaultApps::fallbacks(name).iter().copied().find(|c| installed(c))
    };
    match chosen {
        Some(c) => shell(c, sock),
        // Shell snippets (pipes, ||) are left to the shell.
        None if configured.contains(['|', '&', ';', '$', '(']) => shell(configured, sock),
        None => notify(&format!("{configured} isn't installed"), "Set another program in Settings → Default apps, or install it.", sock),
    }
}

/// Hardware keys: forge-daemon does it, or the classic tools if it isn't there.
pub fn to_daemon(req: Request, sock: PathBuf) {
    tokio::spawn(async move {
        let sent = req.clone();
        let ok = tokio::task::spawn_blocking(move || {
            forge_ipc::Client::connect(&forge_ipc::daemon_socket(), "forge-kwin").and_then(|mut c| c.request(sent)).is_ok()
        })
        .await
        .unwrap_or(false);
        if ok {
            return;
        }
        let cmd = match req {
            Request::ChangeVolume { delta } if delta > 0 => format!("wpctl set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ {delta}%+"),
            Request::ChangeVolume { delta } => format!("wpctl set-volume @DEFAULT_AUDIO_SINK@ {}%-", -delta),
            Request::ToggleMute => "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle".into(),
            Request::ToggleMicMute => "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle".into(),
            Request::ChangeBrightness { delta } if delta > 0 => format!("brightnessctl set {delta}%+"),
            Request::ChangeBrightness { delta } => format!("brightnessctl set {}%-", -delta),
            Request::Media { action } => format!(
                "playerctl {}",
                match action {
                    forge_ipc::MediaAction::PlayPause => "play-pause",
                    forge_ipc::MediaAction::Next => "next",
                    forge_ipc::MediaAction::Previous => "previous",
                    forge_ipc::MediaAction::Stop => "stop",
                }
            ),
            _ => return,
        };
        shell(&cmd, &sock);
    });
}

/// ~/Pictures/Screenshots/Screenshot_YYYY-MM-DD_HH-MM-SS.png
pub async fn default_screenshot_path() -> PathBuf {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let pictures = Command::new("xdg-user-dir")
        .arg("PICTURES")
        .output()
        .await
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| PathBuf::from(s.trim()))
        .filter(|p| !p.as_os_str().is_empty() && p != &home)
        .unwrap_or_else(|| home.join("Pictures"));
    // SAFETY: localtime_r fills the zeroed tm we own.
    let tm = unsafe {
        let now = libc::time(std::ptr::null_mut());
        let mut tm: libc::tm = std::mem::zeroed();
        libc::localtime_r(&now, &mut tm);
        tm
    };
    pictures.join("Screenshots").join(format!(
        "Screenshot_{}-{:02}-{:02}_{:02}-{:02}-{:02}.png",
        tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec
    ))
}
