//! Anvil: developer toolchains from Arch's own repositories.

pub mod health;
pub mod pacman;
pub mod project;
pub mod sets;
pub mod template;

use std::path::PathBuf;

/// Where things are. Tests make one of their own.
#[derive(Clone, Debug)]
pub struct Env {
    pub home: PathBuf,
    /// The sets, tools and templates shipped with Anvil.
    pub data: PathBuf,
    /// The user's own sets and templates.
    pub user: PathBuf,
    /// What Anvil added.
    pub state: PathBuf,
    pub pacman: PathBuf,
    pub pkexec: PathBuf,
    /// The PATH that is searched and judged.
    pub path: String,
}

impl Env {
    pub fn real() -> Env {
        let var = |k: &str| std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from);
        let home = var("HOME").unwrap_or_else(|| "/nonexistent".into());
        let config = var("XDG_CONFIG_HOME").unwrap_or_else(|| home.join(".config"));
        let state = var("XDG_STATE_HOME").unwrap_or_else(|| home.join(".local/state"));
        Env {
            data: var("ANVIL_DATA").unwrap_or_else(data_dir),
            user: config.join("anvil"),
            state: state.join("anvil"),
            pacman: var("ANVIL_PACMAN").unwrap_or_else(|| "/usr/bin/pacman".into()),
            pkexec: var("ANVIL_PKEXEC").unwrap_or_else(|| "/usr/bin/pkexec".into()),
            path: std::env::var("PATH").unwrap_or_default(),
            home,
        }
    }

    /// The first absolute PATH entry that has `command`. Relative entries are
    /// skipped: they would run whatever the current folder holds.
    pub fn which(&self, command: &str) -> Option<PathBuf> {
        self.path.split(':').map(PathBuf::from).filter(|d| d.is_absolute()).map(|d| d.join(command)).find(|p| is_executable(p))
    }
}

pub fn is_executable(p: &std::path::Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(p).map(|m| m.is_file() && m.permissions().mode() & 0o111 != 0).unwrap_or(false)
}

/// Beside the installed program, or the source tree while developing.
fn data_dir() -> PathBuf {
    let installed = PathBuf::from("/usr/share/anvil");
    let beside = std::env::current_exe().ok().and_then(|e| {
        e.ancestors().map(|a| a.join("data")).find(|d| d.join("tools.toml").is_file())
    });
    beside.or_else(|| installed.join("tools.toml").is_file().then(|| installed.clone())).unwrap_or(installed)
}

/// A name that is safe to hand to pacman: no options, no paths, no spaces.
pub fn valid_package(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 128
        && !name.starts_with(['-', '.'])
        && name.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || "@._+-".contains(c))
}

/// Temp file and rename, so a reader never sees half.
pub fn write_atomic(path: &std::path::Path, text: &str) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension(format!("{}.tmp", std::process::id()));
    std::fs::write(&tmp, text)?;
    std::fs::rename(&tmp, path)
}
