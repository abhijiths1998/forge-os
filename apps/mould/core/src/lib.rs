//! Mould: environments to switch between, each undone completely.

pub mod model;
pub mod store;
pub mod switch;

use std::path::{Path, PathBuf};

pub use switch::set;

#[derive(Clone, Debug)]
pub struct Env {
    pub home: PathBuf,
    /// Shipped moulds and features.
    pub data: PathBuf,
    /// The user's moulds and features.
    pub moulds: PathBuf,
    pub features: PathBuf,
    pub state: PathBuf,
    /// forge.toml, the one forge-ipc writes.
    pub config: PathBuf,
    pub theme: PathBuf,
    pub pacman: PathBuf,
    pub hearthctl: PathBuf,
    pub launch: PathBuf,
}

impl Env {
    pub fn real() -> Env {
        let var = |k: &str| std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from);
        let home = var("HOME").unwrap_or_else(|| "/nonexistent".into());
        let config = var("XDG_CONFIG_HOME").unwrap_or_else(|| home.join(".config"));
        let share = var("XDG_DATA_HOME").unwrap_or_else(|| home.join(".local/share"));
        let state = var("XDG_STATE_HOME").unwrap_or_else(|| home.join(".local/state"));
        Env {
            data: var("MOULD_DATA").unwrap_or_else(data_dir),
            moulds: share.join("mould/moulds"),
            features: config.join("mould/features"),
            state: state.join("mould"),
            config: forge_ipc::Config::path(),
            theme: config.join("forge/theme.json"),
            pacman: var("MOULD_PACMAN").unwrap_or_else(|| "/usr/bin/pacman".into()),
            hearthctl: var("MOULD_HEARTHCTL").unwrap_or_else(|| "hearthctl".into()),
            launch: var("MOULD_LAUNCH").unwrap_or_else(|| "gtk-launch".into()),
            home,
        }
    }

    pub fn has_hearthctl(&self) -> bool {
        self.hearthctl.is_file()
            || std::env::var_os("PATH").is_some_and(|p| std::env::split_paths(&p).any(|d| d.join(&self.hearthctl).is_file()))
    }
}

fn data_dir() -> PathBuf {
    let beside = std::env::current_exe().ok().and_then(|e| e.ancestors().map(|a| a.join("data")).find(|d| d.join("moulds").is_dir()));
    beside.unwrap_or_else(|| "/usr/share/mould".into())
}

/// Temp file and rename, so a reader never sees half.
pub fn write_atomic(path: &Path, text: &str) -> Result<(), String> {
    let fail = |e: std::io::Error| format!("{}: {e}", path.display());
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(fail)?;
    }
    // A link stays a link: write where it leads.
    let real = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let mut tmp = real.clone().into_os_string();
    tmp.push(format!(".{}.mould", std::process::id()));
    std::fs::write(&tmp, text).map_err(fail)?;
    std::fs::rename(&tmp, &real).map_err(fail)
}
