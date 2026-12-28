//! What is remembered, in one versioned JSON file: 0600, replaced atomically,
//! and when it can't be trusted, everything is denied and the file is kept.

use std::{
    collections::BTreeMap,
    fs,
    io::{self, Read, Write},
    os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};

use crate::types::{AppId, Kind, Permission, Setting};

pub const VERSION: u32 = 1;
const MAX_SIZE: u64 = 4 << 20;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Record {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub kind: Option<Kind>,
    /// Came from outside, at some launch: never unsaid.
    #[serde(default)]
    pub downloaded: bool,
    /// The last launch was of a program a package installed. Unsaid (a
    /// record no launch made, or an older one) is not.
    #[serde(default)]
    pub packaged: bool,
    /// The password was given for full access, and for x11 or userns.
    #[serde(default)]
    pub full_approved: bool,
    #[serde(default)]
    pub risks_approved: bool,
    /// X11 has no isolation at all; a named risk the user turns on.
    #[serde(default)]
    pub x11: bool,
    /// May make user namespaces (browsers need them for their own sandbox).
    #[serde(default)]
    pub userns: bool,
    /// May open the GPU's render nodes (on unless switched off).
    #[serde(default = "on")]
    pub gpu: bool,
    #[serde(default)]
    pub grants: BTreeMap<Permission, Setting>,
    /// "Don't allow": don't ask again before this time (unix seconds).
    #[serde(default)]
    pub refused: BTreeMap<Permission, u64>,
}

fn on() -> bool {
    true
}

impl Default for Record {
    fn default() -> Self {
        Record {
            name: String::new(),
            kind: None,
            downloaded: false,
            packaged: false,
            full_approved: false,
            risks_approved: false,
            x11: false,
            userns: false,
            gpu: true,
            grants: BTreeMap::new(),
            refused: BTreeMap::new(),
        }
    }
}

impl Record {
    /// Whether taking it out of its box, or weakening the box, needs the
    /// user's password: for anything not known to be a package's.
    pub fn needs_password(&self) -> bool {
        self.downloaded || !self.packaged
    }
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct File {
    version: u32,
    apps: BTreeMap<AppId, Record>,
}

pub struct Store {
    path: PathBuf,
    data: File,
    /// Why the file couldn't be trusted. While set, everything is denied.
    broken: Option<String>,
}

impl Store {
    pub fn open(path: &Path) -> Store {
        let fresh = || File { version: VERSION, apps: BTreeMap::new() };
        let (data, broken) = match load(path) {
            Ok(Some(file)) => (file, None),
            Ok(None) => (fresh(), None),
            Err(why) => {
                keep_copy(path);
                (fresh(), Some(why))
            }
        };
        Store { path: path.to_path_buf(), data, broken }
    }

    pub fn broken(&self) -> Option<&str> {
        self.broken.as_deref()
    }

    pub fn apps(&self) -> &BTreeMap<AppId, Record> {
        &self.data.apps
    }

    pub fn app(&self, id: &AppId) -> Option<&Record> {
        self.data.apps.get(id)
    }

    /// Changes one app's record and writes the file. Nothing changes if the
    /// store is broken or the write fails.
    pub fn update(&mut self, id: &AppId, change: impl FnOnce(&mut Record)) -> io::Result<()> {
        if let Some(why) = &self.broken {
            return Err(io::Error::other(format!("the permission store is broken: {why}")));
        }
        let before = self.data.apps.get(id).cloned();
        change(self.data.apps.entry(id.clone()).or_default());
        let written = serde_json::to_vec_pretty(&self.data).map_err(io::Error::other).and_then(|b| write_atomic(&self.path, &b));
        if written.is_err() {
            match before {
                Some(r) => self.data.apps.insert(id.clone(), r),
                None => self.data.apps.remove(id),
            };
        }
        written
    }

    /// Drops an app's record and writes the file, with the same rule.
    pub fn remove(&mut self, id: &AppId) -> io::Result<()> {
        if let Some(why) = &self.broken {
            return Err(io::Error::other(format!("the permission store is broken: {why}")));
        }
        let Some(before) = self.data.apps.remove(id) else { return Ok(()) };
        let written = serde_json::to_vec_pretty(&self.data).map_err(io::Error::other).and_then(|b| write_atomic(&self.path, &b));
        if written.is_err() {
            self.data.apps.insert(id.clone(), before);
        }
        written
    }

    /// Starts over after a broken file; the broken copy stays beside it.
    pub fn reset(&mut self) -> io::Result<()> {
        let data = File { version: VERSION, apps: BTreeMap::new() };
        match fs::remove_file(&self.path) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
        write_atomic(&self.path, &serde_json::to_vec_pretty(&data).map_err(io::Error::other)?)?;
        (self.data, self.broken) = (data, None);
        Ok(())
    }
}

fn load(path: &Path) -> Result<Option<File>, String> {
    let mut file = match fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK).open(path) {
        Ok(f) => f,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(format!("can't open: {e}")),
    };
    let meta = file.metadata().map_err(|e| e.to_string())?;
    if !meta.is_file() || meta.uid() != unsafe { libc::getuid() } || meta.mode() & 0o022 != 0 || meta.len() > MAX_SIZE {
        return Err("not a private file of this user".into());
    }
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes).map_err(|e| e.to_string())?;
    let data: File = serde_json::from_slice(&bytes).map_err(|e| format!("unreadable: {e}"))?;
    if data.version != VERSION {
        return Err(format!("version {}, this program reads {VERSION}", data.version));
    }
    Ok(Some(data))
}

/// For diagnosis; the original stays where it is, so it stays broken.
fn keep_copy(path: &Path) {
    let copy = path.with_extension("json.broken");
    if let Ok(mut from) = fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK).open(path)
        && from.metadata().is_ok_and(|m| m.is_file() && m.len() <= MAX_SIZE)
    {
        let mut bytes = Vec::new();
        if from.read_to_end(&mut bytes).is_ok() {
            let _ = write_atomic(&copy, &bytes);
        }
    }
}

/// A new 0600 file beside the old one, synced, then renamed over it.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let dir = path.parent().ok_or_else(|| io::Error::other("no parent directory"))?;
    fs::DirBuilder::new().recursive(true).mode(0o700).create(dir)?;
    let tmp = dir.join(format!(".{}.{}", std::process::id(), path.file_name().and_then(|n| n.to_str()).unwrap_or("file")));
    let _ = fs::remove_file(&tmp);
    let written = (|| {
        let mut f = fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
        fs::rename(&tmp, path)?;
        fs::File::open(dir)?.sync_all()
    })();
    if written.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    written
}
