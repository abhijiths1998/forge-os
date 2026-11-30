//! The facts fastfetch doesn't know: Forge OS's version, the session, the
//! Forge theme, Forge Terminal, the thermal profile. Each is quick (no
//! network, at most one short command) and None when it can't be told; the
//! preset's row for it is then left out.

use std::path::Path;
use std::process::Command;

use crate::settings;

#[derive(Debug, Default, Clone)]
pub struct Info {
    pub os: Option<String>,
    pub shell: Option<String>,
    pub session: Option<String>,
    pub theme: Option<String>,
    pub mode: Option<String>,
    pub accent: Option<String>,
    pub terminal: Option<String>,
    pub font: Option<String>,
    pub thermal: Option<String>,
}

impl Info {
    /// The value for a preset's @name@ placeholder.
    pub fn get(&self, name: &str) -> Option<&str> {
        match name {
            "os" => self.os.as_deref(),
            "shell" => self.shell.as_deref(),
            "session" => self.session.as_deref(),
            "theme" => self.theme.as_deref(),
            "mode" => self.mode.as_deref(),
            "accent" => self.accent.as_deref(),
            "terminal" => self.terminal.as_deref(),
            "font" => self.font.as_deref(),
            "thermal" => self.thermal.as_deref(),
            _ => None,
        }
    }
}

pub fn gather() -> Info {
    let theme = settings::read_theme();
    let field = |k: &str| theme.as_ref().and_then(|t| t.get(k).cloned());
    let dark = field("dark").and_then(|v| v.as_bool()).unwrap_or(true);
    Info {
        os: os(),
        shell: shell(),
        session: session(),
        theme: Some(field("name").and_then(|v| v.as_str().map(str::to_string)).unwrap_or_else(|| "Forge Glass".into())),
        mode: Some(if dark { "Dark" } else { "Light" }.into()),
        accent: Some(
            field("accent")
                .and_then(|v| v.as_str().and_then(settings::Colour::parse_hex))
                .unwrap_or(settings::Colour::Rgb(0x7f, 0x8e, 0xf5))
                .spec()
                .to_uppercase(),
        ),
        terminal: terminal(),
        font: std::env::var("FORGE_TERMINAL_FONT").ok().filter(|f| !f.is_empty()),
        thermal: thermal(),
    }
}

/// "Forge OS 3.0" from forge-os-release; else os-release's PRETTY_NAME.
fn os() -> Option<String> {
    if let Ok(out) = Command::new("forge-os-release").output() {
        let v = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if out.status.success() && !v.is_empty() {
            return Some(format!("Forge OS {v}"));
        }
    }
    ["/etc/os-release", "/usr/lib/os-release"].iter().find_map(|p| pretty_name(&std::fs::read_to_string(p).ok()?))
}

fn pretty_name(os_release: &str) -> Option<String> {
    os_release
        .lines()
        .find_map(|l| l.strip_prefix("PRETTY_NAME="))
        .map(|v| v.trim_matches('"').to_string())
        .filter(|v| !v.is_empty())
}

/// "zsh 5.9": $SHELL's name and the first version-looking word it prints.
fn shell() -> Option<String> {
    let path = std::env::var("SHELL").ok().filter(|s| !s.is_empty())?;
    let name = Path::new(&path).file_name()?.to_string_lossy().into_owned();
    let version = Command::new(&path)
        .arg("--version")
        .output()
        .ok()
        .and_then(|o| shell_version(&String::from_utf8_lossy(&o.stdout)));
    Some(match version {
        Some(v) => format!("{name} {v}"),
        None => name,
    })
}

fn shell_version(text: &str) -> Option<String> {
    let first = text.lines().next()?;
    first.split_whitespace().find(|w| w.starts_with(|c: char| c.is_ascii_digit())).map(|w| {
        // "5.2.37(1)-release" → "5.2.37"
        w.split(|c: char| !(c.is_ascii_digit() || c == '.')).next().unwrap_or(w).trim_end_matches('.').to_string()
    })
}

fn session() -> Option<String> {
    let desktop = std::env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
    Some(match desktop.as_str() {
        d if d.split(':').any(|p| p == "Forge") => "ForgeDE".into(),
        d if d.split(':').any(|p| p == "Hyprland") => "Forge on Hyprland".into(),
        "" if std::env::var("TERM").as_deref() == Ok("linux") => "Console".into(),
        "" => return None,
        d => d.replace(':', " / "),
    })
}

fn terminal() -> Option<String> {
    if let Ok(v) = std::env::var("FORGE_TERMINAL") {
        return Some(if v.is_empty() { "Forge Terminal".into() } else { format!("Forge Terminal {v}") });
    }
    if let Ok(p) = std::env::var("TERM_PROGRAM") {
        let v = std::env::var("TERM_PROGRAM_VERSION").unwrap_or_default();
        return Some(format!("{p} {v}").trim().to_string());
    }
    if std::env::var_os("KONSOLE_VERSION").is_some() {
        return Some("Konsole".into());
    }
    if std::env::var_os("KITTY_WINDOW_ID").is_some() {
        return Some("kitty".into());
    }
    std::env::var("TERM").ok().filter(|t| !t.is_empty())
}

/// Forge Thermal's profile from forge-daemon (ForgeDE), else the firmware's
/// platform profile (any session).
fn thermal() -> Option<String> {
    let socket = forge_ipc::daemon_socket();
    if socket.exists() {
        if let Ok(mut c) = forge_ipc::Client::connect(&socket, "forge-fetch") {
            if let Ok(forge_ipc::Reply::Daemon(s)) = c.request(forge_ipc::Request::DaemonState) {
                if s.thermal.available && !s.thermal.profile.is_empty() {
                    let mut text = capitalise(&s.thermal.profile);
                    if let Some(t) = s.thermal.cpu_temp {
                        text.push_str(&format!(" · CPU {t:.0}°C"));
                    }
                    return Some(text);
                }
            }
        }
    }
    // Reading the firmware's profile calls into ACPI and takes ~100 ms on
    // some laptops: the fetch shows what the last one found, and a detached
    // forge-fetch --refresh-thermal reads it again for next time.
    if let Ok(exe) = std::env::current_exe() {
        let _ = Command::new(exe)
            .arg("--refresh-thermal")
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn();
    }
    let p = std::fs::read_to_string(thermal_cache()).ok()?;
    let p = p.trim();
    (!p.is_empty()).then(|| capitalise(&p.replace('-', " ")))
}

fn thermal_cache() -> std::path::PathBuf {
    settings::cache_dir().join("platform-profile")
}

/// forge-fetch --refresh-thermal: the firmware's platform profile into the
/// cache (or the cache removed when there's none).
pub fn refresh_thermal() {
    let path = thermal_cache();
    match std::fs::read_to_string("/sys/firmware/acpi/platform_profile") {
        Ok(p) => {
            if let Some(dir) = path.parent() {
                let _ = std::fs::create_dir_all(dir);
            }
            let tmp = path.with_extension(format!("tmp{}", std::process::id()));
            if std::fs::write(&tmp, p.trim()).is_ok() {
                let _ = std::fs::rename(&tmp, &path);
            }
        }
        Err(_) => {
            let _ = std::fs::remove_file(&path);
        }
    }
}

fn capitalise(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
        None => String::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions() {
        assert_eq!(shell_version("zsh 5.9 (x86_64-pc-linux-gnu)\n").as_deref(), Some("5.9"));
        assert_eq!(shell_version("GNU bash, version 5.2.37(1)-release (x86_64-pc-linux-gnu)").as_deref(), Some("5.2.37"));
        assert_eq!(shell_version("fish, version 4.0.2").as_deref(), Some("4.0.2"));
        assert_eq!(shell_version("no digits").as_deref(), None);
    }

    #[test]
    fn os_release() {
        assert_eq!(pretty_name("NAME=\"Arch\"\nPRETTY_NAME=\"Arch Linux\"\n").as_deref(), Some("Arch Linux"));
        assert_eq!(pretty_name("NAME=x\n"), None);
        assert_eq!(capitalise("balanced"), "Balanced");
    }
}
