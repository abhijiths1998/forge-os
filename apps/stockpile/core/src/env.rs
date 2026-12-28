//! Where the user's things are. Passed around rather than read from the
//! process, so the tests work in a home of their own.
use std::path::PathBuf;

#[derive(Clone, Debug)]
pub struct Env {
    pub home: PathBuf,
    pub data_home: PathBuf,
    pub state_home: PathBuf,
    pub config_home: PathBuf,
    /// /proc, or a stand-in.
    pub proc_root: PathBuf,
    /// Set on every git that is run, over the process's own.
    pub git_env: Vec<(String, String)>,
    /// How long a git that talks to a remote may take.
    pub net_timeout_secs: u64,
}

impl Env {
    pub fn from_process() -> Env {
        let var = |k: &str| std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from);
        let home = var("HOME").unwrap_or_else(|| PathBuf::from("/nonexistent"));
        Env {
            data_home: var("XDG_DATA_HOME").unwrap_or_else(|| home.join(".local/share")),
            state_home: var("XDG_STATE_HOME").unwrap_or_else(|| home.join(".local/state")),
            config_home: var("XDG_CONFIG_HOME").unwrap_or_else(|| home.join(".config")),
            proc_root: PathBuf::from("/proc"),
            git_env: Vec::new(),
            net_timeout_secs: 120,
            home,
        }
    }

    pub fn state_dir(&self) -> PathBuf {
        self.state_home.join("stockpile")
    }
}
