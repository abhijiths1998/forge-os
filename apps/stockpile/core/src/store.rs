//! The drive's side of a backup: a restic repository in a folder, written so
//! that nothing is ever half there, and watched so that a full or vanished
//! drive stops the run.
//!
//!   <set>/config, keys/, data/xx/, index/, snapshots/    the restic repository
//!   <set>/.stockpile/id        which backup this is
//!   <set>/.stockpile/mirror/   a second copy of config, keys, index, snapshots
use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{self, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{FileExt, MetadataExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use bytes::Bytes;
use rustic_core::repofile::SnapshotFile;
use rustic_core::{
    BytesList, ConfigOptions, Credentials, ErrorKind, FileType, Id, KeyOptions, OpenStatus, PruneOptions, ReadBackend,
    Repository, RepositoryBackends, RepositoryOptions, RusticError, RusticResult, WriteBackend,
};
use sha2::{Digest, Sha256};

use crate::backup::{Control, Keep};
use crate::fsx;

fn sha_hex(data: &[u8]) -> String {
    Sha256::digest(data).iter().map(|b| format!("{b:02x}")).collect()
}

pub fn hash_is(data: &[u8], hex: &str) -> bool {
    hex.len() == 64 && sha_hex(data) == hex
}

#[derive(Debug)]
pub struct Store {
    dir: PathBuf,
    id: String,
    device: u64,
    control: Arc<Control>,
    broken: Mutex<Option<String>>,
    packs: Mutex<HashSet<Id>>,
    indexes: Mutex<Vec<Id>>,
    bytes: AtomicU64,
    writes: AtomicU64,
    full_after: AtomicU64,
    gone_after: AtomicU64,
}

fn what_happened(e: &io::Error) -> String {
    match e.raw_os_error() {
        Some(libc::ENOSPC | libc::EDQUOT) => "the backup drive is full".into(),
        Some(libc::EIO | libc::ENODEV | libc::ENXIO | libc::EROFS | libc::ENOTCONN | libc::ESTALE) => {
            format!("the backup drive stopped answering ({e}). Was it unplugged?")
        }
        Some(libc::EFBIG) => "the drive's format cannot hold files this large".into(),
        _ => format!("the backup drive cannot be written: {e}"),
    }
}

fn kind_dir(tpe: FileType) -> &'static str {
    match tpe {
        FileType::Config => "",
        FileType::Index => "index",
        FileType::Key => "keys",
        FileType::Snapshot => "snapshots",
        FileType::Pack => "data",
    }
}

pub fn path_of(dir: &Path, tpe: FileType, id: &Id) -> PathBuf {
    let hex = id.to_hex();
    let hex = hex.as_str();
    match tpe {
        FileType::Config => dir.join("config"),
        FileType::Pack => dir.join("data").join(&hex[..2]).join(hex),
        _ => dir.join(kind_dir(tpe)).join(hex),
    }
}

fn err(why: impl Into<String>) -> Box<RusticError> {
    RusticError::new(ErrorKind::InputOutput, "{why}").attach_context("why", why.into())
}

impl Store {
    /// The folder for a backup, made if need be. Refuses one that holds
    /// something else, or that is reached through a link.
    pub fn prepare(set: &Path, control: Arc<Control>) -> Result<Arc<Store>, String> {
        let meta = set.join(".stockpile");
        for p in [set.parent().unwrap_or(set).to_path_buf(), set.to_path_buf(), meta.clone(), set.join("data"), set.join("index")] {
            if p.symlink_metadata().is_ok_and(|m| !m.is_dir()) {
                return Err(format!("{} is not a folder", p.display()));
            }
        }
        // A folder that cannot be listed is not taken to be empty.
        let others = || match fs::read_dir(set) {
            Ok(mut d) => d.any(|e| e.map_or(true, |e| e.file_name() != ".stockpile")),
            Err(e) => e.kind() != io::ErrorKind::NotFound,
        };
        if !meta.join("id").is_file() && others() {
            return Err(format!("{} already holds other files; choose another name", set.display()));
        }
        let io = |e: io::Error| what_happened(&e);
        fs::create_dir_all(&meta).map_err(io)?;
        for d in ["index", "keys", "snapshots", "data"] {
            fs::create_dir_all(set.join(d)).map_err(io)?;
        }
        if !meta.join("id").is_file() {
            let mut b = [0u8; 16];
            // SAFETY: fills the buffer it is given.
            unsafe { libc::getrandom(b.as_mut_ptr().cast(), b.len(), 0) };
            let id: String = b.iter().map(|x| format!("{x:02x}")).collect();
            fsx::write_atomic(&meta.join("id"), id.as_bytes()).map_err(io)?;
        }
        Self::existing(set, control)
    }

    pub fn existing(set: &Path, control: Arc<Control>) -> Result<Arc<Store>, String> {
        let meta = set.join(".stockpile");
        let id = fs::read_to_string(meta.join("id")).map_err(|_| "there is no backup here. Is the drive connected?".to_owned())?;
        let device = fs::metadata(&meta).map_err(|e| e.to_string())?.dev();
        Ok(Arc::new(Store {
            dir: set.to_path_buf(),
            id,
            device,
            control,
            broken: Mutex::new(None),
            packs: Mutex::default(),
            indexes: Mutex::default(),
            bytes: AtomicU64::new(0),
            writes: AtomicU64::new(0),
            full_after: AtomicU64::new(u64::MAX),
            gone_after: AtomicU64::new(u64::MAX),
        }))
    }

    /// For tests.
    pub fn limits(&self, full_after: Option<u64>, gone_after: Option<u64>) {
        self.full_after.store(full_after.unwrap_or(u64::MAX), Ordering::Relaxed);
        self.gone_after.store(gone_after.unwrap_or(u64::MAX), Ordering::Relaxed);
    }

    pub fn id(&self) -> &str {
        &self.id
    }

    pub fn broken(&self) -> Option<String> {
        self.broken.lock().expect("lock").clone()
    }

    fn fail(&self, why: String) -> Box<RusticError> {
        self.broken.lock().expect("lock").get_or_insert(why.clone());
        err(why)
    }

    /// The plain reason, if the drive gave one, else the library's words.
    pub fn say(&self, e: impl std::fmt::Display) -> String {
        self.broken().unwrap_or_else(|| e.to_string())
    }

    pub fn say_io(&self, e: io::Error) -> String {
        what_happened(&e)
    }

    pub fn written_packs(&self) -> HashSet<Id> {
        self.packs.lock().expect("lock").clone()
    }

    pub fn written_indexes(&self) -> Vec<Id> {
        self.indexes.lock().expect("lock").clone()
    }

    pub fn bytes_written(&self) -> u64 {
        self.bytes.load(Ordering::Relaxed)
    }

    /// The drive is still the one the run began on: not unplugged, and no
    /// empty mount point standing in for it.
    fn still_there(&self) -> RusticResult<()> {
        let meta = self.dir.join(".stockpile");
        let same = fs::read_to_string(meta.join("id")).is_ok_and(|i| i == self.id)
            && fs::metadata(&meta).is_ok_and(|m| m.dev() == self.device);
        if same { Ok(()) } else { Err(self.fail("the backup drive was disconnected".into())) }
    }

    pub fn remove_snapshot(&self, hex: &str) -> Result<(), String> {
        fs::remove_file(self.dir.join("snapshots").join(hex)).map_err(|e| what_happened(&e))
    }

    fn put(&self, path: &Path, parts: &BytesList) -> io::Result<()> {
        let parent = path.parent().ok_or_else(|| io::Error::other("no parent"))?;
        match fs::create_dir(parent) {
            Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e),
            _ => {}
        }
        let mut name = path.file_name().unwrap_or_default().to_os_string();
        name.push(".part");
        let tmp = parent.join(name);
        let _ = fs::remove_file(&tmp);
        let mut f = fs::OpenOptions::new().write(true).read(true).create_new(true).open(&tmp)?;
        let mut all = Vec::with_capacity(parts.size());
        io::Read::read_to_end(&mut parts.clone().reader(), &mut all)?;
        let result = (|| {
            let so_far = self.bytes.fetch_add(all.len() as u64, Ordering::Relaxed) + all.len() as u64;
            if so_far > self.full_after.load(Ordering::Relaxed) {
                return Err(io::Error::from_raw_os_error(libc::ENOSPC));
            }
            f.write_all(&all)?;
            f.sync_all()?;
            // Out of the cache, so the reading back asks the drive.
            // SAFETY: advice on a descriptor this function owns.
            unsafe { libc::posix_fadvise(f.as_raw_fd(), 0, 0, libc::POSIX_FADV_DONTNEED) };
            let mut back = vec![0; all.len()];
            f.read_exact_at(&mut back, 0)?;
            if back != all {
                return Err(io::Error::other("what the drive gives back differs from what was written"));
            }
            fs::rename(&tmp, path)?;
            File::open(parent)?.sync_all().or_else(|e| if e.raw_os_error() == Some(libc::EINVAL) { Ok(()) } else { Err(e) })
        })();
        if result.is_err() {
            let _ = fs::remove_file(&tmp);
        }
        result
    }
}

impl ReadBackend for Store {
    fn location(&self) -> String {
        format!("local:{}", self.dir.display())
    }

    fn warmup_path(&self, tpe: FileType, id: &Id) -> String {
        path_of(&self.dir, tpe, id).display().to_string()
    }

    fn list_with_size(&self, tpe: FileType) -> RusticResult<Vec<(Id, u32)>> {
        if tpe == FileType::Config {
            return Ok(fs::metadata(self.dir.join("config")).map(|m| vec![(Id::default(), m.len() as u32)]).unwrap_or_default());
        }
        let base = self.dir.join(kind_dir(tpe));
        let dirs: Vec<PathBuf> = if tpe == FileType::Pack {
            fs::read_dir(&base)
                .and_then(|d| d.map(|e| e.map(|e| e.path())).collect())
                .map_err(|e| err(what_happened(&e)))?
        } else {
            vec![base]
        };
        let mut out = Vec::new();
        for d in dirs {
            for e in fs::read_dir(&d).map_err(|e| err(what_happened(&e)))? {
                let e = e.map_err(|e| err(what_happened(&e)))?;
                // Half-written files have other names and are not listed.
                let Some(id) = e.file_name().to_str().filter(|n| n.len() == 64).and_then(|n| n.parse::<Id>().ok()) else { continue };
                out.push((id, e.metadata().map_err(|e| err(what_happened(&e)))?.len() as u32));
            }
        }
        Ok(out)
    }

    fn read_full(&self, tpe: FileType, id: &Id) -> RusticResult<Bytes> {
        fs::read(path_of(&self.dir, tpe, id)).map(Bytes::from).map_err(|e| err(what_happened(&e)))
    }

    fn read_partial(&self, tpe: FileType, id: &Id, _cacheable: bool, offset: u32, length: u32) -> RusticResult<Bytes> {
        let read = || -> io::Result<Vec<u8>> {
            let mut buf = vec![0; length as usize];
            File::open(path_of(&self.dir, tpe, id))?.read_exact_at(&mut buf, u64::from(offset))?;
            Ok(buf)
        };
        read().map(Bytes::from).map_err(|e| err(what_happened(&e)))
    }
}

impl WriteBackend for Store {
    fn write_bytes(&self, tpe: FileType, id: &Id, _cacheable: bool, content: BytesList) -> RusticResult<()> {
        if let Some(why) = self.broken() {
            return Err(err(why));
        }
        if tpe == FileType::Snapshot && self.control.cancel.load(Ordering::Relaxed) {
            return Err(err("cancelled"));
        }
        if self.writes.fetch_add(1, Ordering::Relaxed) >= self.gone_after.load(Ordering::Relaxed) {
            let _ = fs::rename(&self.dir, self.dir.with_extension("unplugged"));
        }
        self.still_there()?;
        self.put(&path_of(&self.dir, tpe, id), &content).map_err(|e| self.fail(what_happened(&e)))?;
        match tpe {
            FileType::Pack => {
                self.packs.lock().expect("lock").insert(*id);
            }
            FileType::Index => self.indexes.lock().expect("lock").push(*id),
            _ => {}
        }
        Ok(())
    }

    fn remove(&self, tpe: FileType, id: &Id, _cacheable: bool) -> RusticResult<()> {
        self.still_there()?;
        fs::remove_file(path_of(&self.dir, tpe, id)).map_err(|e| self.fail(what_happened(&e)))
    }
}

fn repository(store: Arc<Store>) -> RusticResult<Repository<()>> {
    let mut opts = RepositoryOptions::default();
    opts.no_cache = true;
    Repository::new(&opts, &RepositoryBackends::new(store, None))
}

/// The format requires a password; it is empty, so none can be lost.
fn password() -> Credentials {
    Credentials::password("")
}

pub fn open(store: Arc<Store>) -> RusticResult<Repository<OpenStatus>> {
    repository(store)?.open(&password())
}

pub fn init_if_new(store: Arc<Store>) -> RusticResult<()> {
    if store.dir.join("config").is_file() {
        return Ok(());
    }
    repository(store)?.init(&password(), &KeyOptions::default(), &ConfigOptions::default())?;
    Ok(())
}

pub fn lock(set: &Path) -> Result<File, String> {
    let f = fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open(set.join(".stockpile/lock"))
        .map_err(|e| what_happened(&e))?;
    // SAFETY: flock on a descriptor that lives as long as the lock.
    if unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0
        && io::Error::last_os_error().raw_os_error() == Some(libc::EWOULDBLOCK)
    {
        return Err("this backup is already being worked on".into());
    }
    Ok(f)
}

const MIRRORED: [&str; 3] = ["index", "keys", "snapshots"];

/// The records in a folder, all of them or an error: nothing may be deleted on
/// the strength of a listing that was cut short.
fn names(dir: &Path) -> io::Result<HashSet<std::ffi::OsString>> {
    let mut out = HashSet::new();
    for e in fs::read_dir(dir)? {
        let name = e?.file_name();
        if name.len() == 64 {
            out.insert(name);
        }
    }
    Ok(out)
}

/// Whether a file of the repository is what its name (its hash) says.
pub fn intact(path: &Path) -> bool {
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
    fs::read(path).is_ok_and(|d| hash_is(&d, name))
}

/// Keeps the second copy in step: what is good and new is copied, what was
/// pruned is dropped. Never copies a damaged file over a good one.
pub fn mirror(set: &Path) -> io::Result<()> {
    let mirror = set.join(".stockpile/mirror");
    // All listed before anything is dropped.
    let listed = MIRRORED.iter().map(|d| Ok((*d, names(&set.join(d))?))).collect::<io::Result<Vec<_>>>()?;
    for (d, have) in listed {
        let (from, to) = (set.join(d), mirror.join(d));
        fs::create_dir_all(&to)?;
        for name in &have {
            let copy = to.join(name);
            if !intact(&copy) && intact(&from.join(name)) {
                fsx::write_atomic(&copy, &fs::read(from.join(name))?)?;
            }
        }
        for name in names(&to)?.difference(&have) {
            fs::remove_file(to.join(name))?;
        }
    }
    // A settings file the backup no longer opens with never replaces the copy.
    let (config, copy) = (fs::read(set.join("config"))?, mirror.join("config"));
    if fs::read(&copy).is_ok_and(|c| c == config) || !opens(set) {
        return Ok(());
    }
    fsx::write_atomic(&copy, &config)
}

fn opens(set: &Path) -> bool {
    Store::existing(set, Arc::default()).is_ok_and(|s| open(s).is_ok())
}

/// Puts the second copy of the settings file in place of one the backup does not
/// open with. The one that was there is kept, and comes back if the copy is no
/// better: then the fault is somewhere else, or both are damaged.
fn heal_config(set: &Path) -> Option<String> {
    let (config, copy) = (set.join("config"), set.join(".stockpile/mirror/config"));
    let spare = fs::read(&copy).ok()?;
    match fs::symlink_metadata(&config) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            fsx::write_atomic(&config, &spare).ok()?;
            return Some("The backup's settings file was missing and was put back from its second copy.".into());
        }
        Err(_) => return None,
        Ok(_) => {}
    }
    if fs::read(&config).is_ok_and(|c| c == spare) || opens(set) {
        return None;
    }
    let dir = set.join(".stockpile/damaged");
    fs::create_dir_all(&dir).ok()?;
    let aside = (1..).map(|n| dir.join(format!("config-{n}"))).find(|p| p.symlink_metadata().is_err())?;
    fs::rename(&config, &aside).ok()?;
    if fsx::write_atomic(&config, &spare).is_ok() && opens(set) {
        return Some(format!(
            "The backup's settings file was damaged. The second copy was put in its place; the damaged one is kept as {}.",
            aside.display()
        ));
    }
    let _ = fs::rename(&aside, &config);
    None
}

/// Puts back, from the second copy, records that are damaged or missing.
pub fn heal(set: &Path) -> Vec<String> {
    let mirror = set.join(".stockpile/mirror");
    let mut notes = Vec::new();
    for d in MIRRORED {
        let copies = match names(&mirror.join(d)) {
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
            Err(e) => {
                notes.push(format!("The second copy of {d}/ could not be read: {e}"));
                continue;
            }
        };
        for name in copies {
            let here = set.join(d).join(&name);
            if !intact(&here) && intact(&mirror.join(d).join(&name)) && fs::read(mirror.join(d).join(&name)).is_ok_and(|x| fsx::write_atomic(&here, &x).is_ok()) {
                notes.push(format!("A damaged record in {d}/ was put back from its second copy."));
            }
        }
    }
    notes.extend(heal_config(set));
    notes
}

/// Forgets versions past the rule and frees what only they used.
pub fn prune(store: Arc<Store>, label: &str, keep: &Keep) -> Result<u64, String> {
    let repo = open(store.clone()).map_err(|e| store.say(e))?;
    let mut snaps: Vec<SnapshotFile> =
        repo.get_all_snapshots().map_err(|e| store.say(e))?.into_iter().filter(|s| s.label == label).collect();
    snaps.sort_by(|a, b| b.time.timestamp().cmp(&a.time.timestamp()));
    let limit = fsx::now() - i64::from(keep.days) * 86_400;
    let old: Vec<_> = snaps
        .iter()
        .skip(keep.count.max(1) as usize)
        .filter(|s| s.time.timestamp().as_second() < limit)
        .map(|s| s.id)
        .collect();
    if old.is_empty() {
        return Ok(0);
    }
    repo.delete_snapshots(&old).map_err(|e| store.say(e))?;
    let options = PruneOptions::default();
    let plan = repo.prune_plan(&options).map_err(|e| store.say(e))?;
    repo.prune(&options, plan).map_err(|e| store.say(e))?;
    Ok(old.len() as u64)
}
