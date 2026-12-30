//! What runs as the administrator. It takes no paths, no package names and no
//! shell text from anyone: only a stream of files that it copies to its own
//! place and then verifies itself.

mod cleanup;
mod drivers;
mod login;
mod prepare;
mod screen;
mod undo;
mod update;

pub use cleanup::{Choices, Record, kept_choices, kernel_default, offer, parse as parse_choices, record, removes};
pub use prepare::{Fail, Ready, prepare, stage};
pub use screen::{THEME, screen};
pub use undo::arm;
pub use undo::{back, kept_until, restore, running_from_before};
pub use update::{at_shutdown, boot_apply, cancel, tonight, watch};

pub(crate) use drivers::uses_nvidia;
pub(crate) use update::cancel_trigger;

use crate::sys::{Sys, write_atomic};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

pub const HOME: &str = "var/lib/rekindle";
/// Days that "Go back" is offered.
pub const KEEP_DAYS: u64 = 14;

#[derive(Serialize, Deserialize, Default, Debug, Clone, Copy, PartialEq)]
#[serde(rename_all = "kebab-case")]
pub enum Phase {
    #[default]
    Idle,
    /// Everything is downloaded and worked out; a restart installs it.
    Prepared,
    Installing,
    /// Installed, not yet seen to work.
    Installed,
    Good,
    WentBack,
    Failed,
}

/// Root's memory, in `state.json`; readable by everyone, it holds no secret.
#[derive(Serialize, Deserialize, Default, Debug, Clone)]
#[serde(default)]
pub struct State {
    pub phase: Phase,
    /// The newest serial seen on each channel: an older list is a replay.
    pub serial: std::collections::BTreeMap<String, u64>,
    pub version: String,
    pub from: String,
    pub message: String,
    pub when: u64,
    /// Tells one prepared update from every other, for answers that come late.
    pub stamp: u64,
    /// Starts of the new system that nobody has yet logged in to.
    pub starts: u32,
    pub tonight: bool,
    /// The user agreed to update although there is no way back.
    pub without_undo: bool,
    /// The snapshot from before exists and can be gone back to.
    pub undo: bool,
    /// The release's package names, to know which ones a later release adds.
    pub packages: Vec<String>,
    pub pacnew: Vec<String>,
    pub foreign: Vec<String>,
    /// For the progress screen and the page.
    pub system_packages: u32,
    /// What IgnorePkg keeps back.
    pub held: Vec<String>,
    /// Names the set of changes this state is about.
    pub set: String,
    pub blocked: crate::plan::Blocked,
    pub waits: crate::plan::Waits,
    /// The root that was gone back from, kept under this name on this device
    /// for `KEEP_DAYS` from `when` of going back.
    pub kept: String,
    pub kept_device: String,
    /// Applied without a restart.
    pub live: bool,
    /// The Forge version installed by the updater; empty before the first one.
    pub installed: String,
}

impl State {
    pub fn load(sys: &Sys) -> State {
        std::fs::read(sys.path(HOME).join("state.json"))
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, sys: &Sys) -> Result<(), String> {
        let data = serde_json::to_vec_pretty(self).map_err(|e| e.to_string())?;
        write_atomic(&sys.path(HOME).join("state.json"), &data).map_err(|e| format!("cannot keep the state: {e}"))
    }
}

pub fn home(sys: &Sys) -> PathBuf {
    sys.path(HOME)
}

/// One root run at a time.
pub fn lock(sys: &Sys) -> Result<std::fs::File, String> {
    crate::sys::lock(&home(sys).join("lock")).ok_or_else(|| "Another update step is still running.".into())
}

pub fn sync_disks() {
    unsafe { libc::sync() }
}
