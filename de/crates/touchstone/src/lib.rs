//! Touchstone: Hearth's permission system.
//!
//! There are two kinds of app. A *contained* app runs in a box (bubblewrap,
//! its own namespaces, a Wayland security context, a filtered D-Bus, seccomp
//! and Landlock) and gets only what the broker says. A *full access* app runs
//! as the user and can't be limited; nothing here pretends otherwise.
//!
//! The parts: [`engine`] decides, [`store`] and [`log`] remember, [`server`]
//! is the broker other programs ask, [`launcher`] builds the box. The design,
//! the wiring into the desktop and the limits are in
//! `docs/design/setup-permissions/PLAN-touchstone.md`.

pub mod audio;
pub mod clean;
pub mod clock;
pub mod engine;
pub mod identity;
pub mod install;
pub mod ipc;
pub mod landlock;
pub mod launcher;
pub mod log;
pub mod media;
pub mod password;
pub mod portal_store;
pub mod refusal;
pub mod seccomp;
pub mod server;
pub mod store;
pub mod types;
pub mod wayland;

use std::path::PathBuf;

/// The name, in one place so that a rename is cheap.
pub const NAME: &str = "touchstone";

/// Where this user's things are. Read from the environment once by the
/// binary; tests build their own, so nothing in the library reaches for the
/// live session behind their back.
#[derive(Clone, Debug)]
pub struct Paths {
    pub home: PathBuf,
    /// `$XDG_RUNTIME_DIR`.
    pub runtime: PathBuf,
    /// `$XDG_DATA_HOME`: the boxes' own home folders live below it.
    pub data: PathBuf,
    /// `$XDG_STATE_HOME`: the store and the log.
    pub state: PathBuf,
    pub config: PathBuf,
    /// Where desktop entries are looked up, first match wins.
    pub data_dirs: Vec<PathBuf>,
}

impl Paths {
    pub fn from_env() -> Option<Paths> {
        let dir = |key: &str| std::env::var_os(key).map(PathBuf::from).filter(|p| p.is_absolute());
        let home = dir("HOME")?;
        let data = dir("XDG_DATA_HOME").unwrap_or_else(|| home.join(".local/share"));
        let mut data_dirs = vec![data.clone()];
        let system = std::env::var_os("XDG_DATA_DIRS").unwrap_or_else(|| "/usr/local/share:/usr/share".into());
        data_dirs.extend(std::env::split_paths(&system).filter(|p| p.is_absolute()));
        Some(Paths {
            // No runtime directory, no broker and no sockets: fail.
            runtime: dir("XDG_RUNTIME_DIR")?,
            state: dir("XDG_STATE_HOME").unwrap_or_else(|| home.join(".local/state")),
            config: dir("XDG_CONFIG_HOME").unwrap_or_else(|| home.join(".config")),
            data,
            data_dirs,
            home,
        })
    }

    pub fn socket(&self) -> PathBuf {
        self.runtime.join(format!("{NAME}.sock"))
    }

    pub fn store(&self) -> PathBuf {
        self.state.join(NAME).join("permissions.json")
    }

    pub fn log(&self) -> PathBuf {
        self.state.join(NAME).join("activity.json")
    }

    pub fn homes(&self) -> PathBuf {
        self.data.join(NAME).join("homes")
    }

    pub fn app_home(&self, app: &types::AppId) -> PathBuf {
        self.homes().join(app.as_str())
    }
}
