//! Who used what. An entry has no free text at all, so it can't hold what was
//! copied, typed or seen. Kept 30 days.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::{
    store::write_atomic,
    types::{AppId, Permission},
};

pub const KEEP_SECS: u64 = 30 * 86_400;
const MAX_ENTRIES: usize = 2000;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Outcome {
    Allowed,
    Blocked,
    /// It was in use for this long.
    Used(u64),
    TakenBack,
    FullAccess,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    pub at: u64,
    pub app: AppId,
    pub what: Permission,
    pub outcome: Outcome,
}

pub struct Log {
    path: PathBuf,
    entries: Vec<Entry>,
}

impl Log {
    pub fn open(path: &Path, now: u64) -> Log {
        // An unreadable log denies nothing and grants nothing: start afresh.
        let entries = std::fs::read(path).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        let mut log = Log { path: path.to_path_buf(), entries };
        let before = log.entries.len();
        log.prune(now);
        if log.entries.len() != before {
            log.save();
        }
        log
    }

    pub fn add(&mut self, at: u64, app: &AppId, what: Permission, outcome: Outcome) {
        // An app hammering a refused door is one line a minute, not thousands.
        let again = self
            .entries
            .iter()
            .rev()
            .take_while(|e| e.at + 60 > at)
            .any(|e| e.app == *app && e.what == what && e.outcome == outcome);
        if again && matches!(outcome, Outcome::Blocked | Outcome::FullAccess) {
            return;
        }
        self.entries.push(Entry { at, app: app.clone(), what, outcome });
        self.prune(at);
        self.save();
    }

    /// Newest first.
    pub fn entries(&mut self, now: u64) -> Vec<Entry> {
        self.prune(now);
        self.entries.iter().rev().cloned().collect()
    }

    fn prune(&mut self, now: u64) {
        self.entries.retain(|e| e.at + KEEP_SECS >= now);
        let extra = self.entries.len().saturating_sub(MAX_ENTRIES);
        self.entries.drain(..extra);
    }

    fn save(&self) {
        let written = serde_json::to_vec(&self.entries).map_err(std::io::Error::other).and_then(|b| write_atomic(&self.path, &b));
        if let Err(e) = written {
            eprintln!("touchstone: activity log: {e}");
        }
    }
}
