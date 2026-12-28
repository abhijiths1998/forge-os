//! Backups are restic repositories (format version 2): content-defined chunks,
//! each stored once, zstd inside the encryption that format requires, with an
//! empty password. `restic --insecure-no-password` reads them without
//! Stockpile. A run's snapshot is kept only after everything it added has been
//! read back from the drive, unpacked and compared by hash.
use std::collections::HashSet;
use std::fs::{self, File};
use std::io::{self, Read};
use std::os::fd::AsRawFd;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use rustic_core::repofile::{IndexFile, IndexId, SnapshotFile};
use rustic_core::{
    BackupOptions, Excludes, LocalSource, LocalSourceFilterOptions, LocalSourceSaveOptions, ReadSource, ReadSourceEntry,
    ReadSourceOpen, RusticResult, SnapshotOptions,
};
use serde::{Deserialize, Serialize};

use crate::env::Env;
use crate::record::{Record, Removed, Root};
use crate::fsx;
use crate::store::{self, Store};

/// "Smallest" and "Faster". Levels above 19 cost far more memory and, with
/// chunks of a few megabytes, save next to nothing (see the README).
pub const SMALLEST: i32 = 19;
pub const FASTER: i32 = 3;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Keep {
    /// Versions younger than this are kept…
    pub days: u32,
    /// …and so are the newest this many.
    pub count: u32,
}

impl Default for Keep {
    fn default() -> Keep {
        Keep { days: 90, count: 5 }
    }
}

#[derive(Clone, Debug, Default, Deserialize)]
pub struct Options {
    pub sources: Vec<String>,
    pub dest: String,
    pub name: String,
    #[serde(default)]
    pub excludes: Vec<String>,
    #[serde(default)]
    pub includes: Vec<String>,
    #[serde(default)]
    pub keep: Keep,
    /// Compression: true for "Faster".
    #[serde(default)]
    pub faster: bool,
    /// Start although the drive may not have room for all of it.
    #[serde(default)]
    pub try_anyway: bool,
    /// Repositories that are about to be removed, to be offered back on restore.
    #[serde(default)]
    pub removed: Vec<Removed>,
    /// The id the backup had last time, so a different drive is noticed.
    #[serde(default)]
    pub expect_id: Option<String>,
    /// For tests: the drive is full after this many bytes.
    #[serde(skip)]
    pub full_after: Option<u64>,
    /// For tests: the drive goes away after this many writes.
    #[serde(skip)]
    pub gone_after: Option<u64>,
}

#[derive(Debug, Default)]
pub struct Control {
    pub cancel: AtomicBool,
    pub pause: AtomicBool,
}

impl Control {
    /// Waits out a pause; false to stop.
    pub fn go_on(&self) -> bool {
        while self.pause.load(Ordering::Relaxed) && !self.cancel.load(Ordering::Relaxed) {
            std::thread::sleep(Duration::from_millis(50));
        }
        !self.cancel.load(Ordering::Relaxed)
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct Progress {
    /// What is being done: "reading", "checking", "restoring".
    pub phase: &'static str,
    pub files: u64,
    pub total_files: u64,
    pub bytes: u64,
    pub total_bytes: u64,
    pub current: String,
}

#[derive(Debug, Default, Serialize)]
pub struct Plan {
    pub files: u64,
    pub bytes: u64,
    /// Of that, new or changed since the last backup.
    pub new_bytes: u64,
    pub free: u64,
    pub enough: bool,
}

#[derive(Debug, Default, Serialize)]
pub struct Report {
    pub id: String,
    pub set: String,
    /// The new version; none if the run stopped.
    pub version: Option<String>,
    pub files: u64,
    pub files_new: u64,
    pub files_changed: u64,
    /// Size of what is backed up, as it is on this computer.
    pub original: u64,
    /// What this run added to the drive.
    pub added: u64,
    /// The whole backup on the drive, all versions.
    pub on_drive: u64,
    pub pruned: u64,
    pub failed: Vec<String>,
    pub notes: Vec<String>,
    /// Stopped before the end; earlier versions are whole, and running it
    /// again carries on.
    pub stopped: Option<String>,
}

pub fn set_dir(dest: &Path, name: &str) -> Result<PathBuf, String> {
    let ok = !name.is_empty() && name.len() <= 100 && name != "." && name != ".." && !name.contains(['/', '\\', '\0']);
    if !ok {
        return Err("the backup's name may not hold slashes".into());
    }
    Ok(dest.join("Stockpile").join(name))
}

/// Refuses a backup that would be written into what it backs up.
pub fn check_places(sources: &[PathBuf], dest: &Path, set: &Path) -> Result<(), String> {
    if sources.is_empty() {
        return Err("choose a folder to back up".into());
    }
    if !dest.is_dir() {
        return Err(format!("the backup location {} is not there. Is the drive connected?", dest.display()));
    }
    for s in sources {
        if !s.is_dir() {
            return Err(format!("{} is not there", s.display()));
        }
        if fsx::really_within(dest, s) || fsx::really_within(set, s) {
            return Err(format!("the backup location is inside {}: a backup cannot be written into its own source", s.display()));
        }
        if fsx::really_within(s, set) || fsx::really_within(s, &dest.join("Stockpile")) {
            return Err(format!("{} is part of a backup already", s.display()));
        }
    }
    Ok(())
}

// ------------------------------------------------------------- what to copy

pub struct Selection {
    never: Vec<PathBuf>,
    excludes: Vec<PathBuf>,
    includes: Vec<PathBuf>,
}

impl Selection {
    pub fn new(excludes: &[String], includes: &[String]) -> Selection {
        Selection {
            never: vec![],
            excludes: excludes.iter().map(|s| fsx::unkey(s)).collect(),
            includes: includes.iter().map(|s| fsx::unkey(s)).collect(),
        }
    }

    pub fn never(&mut self, p: PathBuf) {
        self.never.push(p);
    }

    /// The nearest rule above `p` decides.
    pub fn takes(&self, p: &Path) -> bool {
        if self.never.iter().any(|n| p.starts_with(n)) {
            return false;
        }
        let nearest = |rules: &[PathBuf]| rules.iter().filter(|r| p.starts_with(r)).map(|r| r.components().count()).max();
        match (nearest(&self.excludes), nearest(&self.includes)) {
            (None, _) => true,
            (Some(x), Some(i)) => i >= x,
            (Some(_), None) => false,
        }
    }

    pub fn enters(&self, dir: &Path) -> bool {
        !self.never.iter().any(|n| dir.starts_with(n)) && (self.takes(dir) || self.includes.iter().any(|i| i.starts_with(dir)))
    }
}

// ------------------------------------------------------------- the source

struct Item {
    path: PathBuf,
    meta: fs::Metadata,
}

fn roots_of(o: &Options) -> Result<Vec<PathBuf>, String> {
    let mut out: Vec<PathBuf> = Vec::new();
    for s in &o.sources {
        let p = fsx::unkey(s);
        let r = fs::canonicalize(&p).map_err(|e| format!("{} is not there ({e})", p.display()))?;
        if !out.iter().any(|x| r.starts_with(x)) {
            out.retain(|x| !x.starts_with(&r));
            out.push(r);
        }
    }
    Ok(out)
}

/// The files that will be read, with notes about what cannot be.
fn list(roots: &[PathBuf], sel: &Selection) -> (Vec<Item>, Vec<String>) {
    let mut files = Vec::new();
    let mut notes = Vec::new();
    for root in roots {
        let errors = fsx::walk(root, &mut |p, m| {
            if m.is_dir() {
                return sel.enters(p);
            }
            if m.is_file() && sel.takes(p) {
                files.push(Item { path: p.into(), meta: m.clone() });
            }
            true
        });
        notes.extend(errors.into_iter().map(|e| format!("not read: {e}")));
    }
    (files, notes)
}

struct Shared {
    control: Arc<Control>,
    bytes: AtomicU64,
    files: AtomicU64,
    current: Mutex<String>,
    failed: Mutex<Vec<String>>,
}

/// The local folders as the archiver sees them: the ticked things only, opened
/// without following links, counted as they are read.
struct Source {
    inner: LocalSource,
    roots: Vec<PathBuf>,
    selection: Arc<Selection>,
    skip: Vec<PathBuf>,
    /// Only these files (and the folders down to them).
    only: Option<Arc<HashSet<PathBuf>>>,
    shared: Arc<Shared>,
}

struct Opener {
    root: PathBuf,
    path: PathBuf,
    shared: Arc<Shared>,
}

struct Reader {
    file: File,
    path: PathBuf,
    before: (u64, i64, i64),
    shared: Arc<Shared>,
    done: bool,
}

fn state(m: &fs::Metadata) -> (u64, i64, i64) {
    (m.len(), m.mtime() * 1_000_000_000 + m.mtime_nsec(), m.ctime() * 1_000_000_000 + m.ctime_nsec())
}

impl Read for Reader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if !self.shared.control.go_on() {
            return Err(io::Error::other("cancelled"));
        }
        let n = self.file.read(buf).inspect_err(|e| {
            let mut f = self.shared.failed.lock().expect("lock");
            f.push(format!("{}: could not be read to the end ({e}); left out of this version", self.path.display()));
        })?;
        self.shared.bytes.fetch_add(n as u64, Ordering::Relaxed);
        if n == 0 && !buf.is_empty() && !self.done {
            self.done = true;
            self.shared.files.fetch_add(1, Ordering::Relaxed);
            if self.file.metadata().map(|m| state(&m)).ok() != Some(self.before) {
                let mut f = self.shared.failed.lock().expect("lock");
                f.push(format!(
                    "{}: changed while it was being read; this version may hold a half-written copy",
                    self.path.display()
                ));
            }
        }
        Ok(n)
    }
}

impl ReadSourceOpen for Opener {
    type Reader = Reader;

    fn open(self) -> RusticResult<Reader> {
        let fail = |e: io::Error| {
            let mut f = self.shared.failed.lock().expect("lock");
            f.push(format!("{}: could not be read ({e}); left out of this version", self.path.display()));
            drop(f);
            rustic_core::RusticError::with_source(rustic_core::ErrorKind::InputOutput, "a file could not be opened", e)
        };
        *self.shared.current.lock().expect("lock") = fsx::lossy(&self.path);
        let rel = self.path.strip_prefix(&self.root).unwrap_or(&self.path);
        let file = fsx::open_beneath(&self.root, rel).map_err(fail)?;
        let m = file.metadata().map_err(fail)?;
        if !m.is_file() {
            return Err(fail(io::Error::other("it is no longer a file")));
        }
        Ok(Reader { before: state(&m), file, path: self.path, shared: self.shared, done: false })
    }
}

impl ReadSource for Source {
    type Open = Opener;
    type Iter = Box<dyn Iterator<Item = RusticResult<ReadSourceEntry<Opener>>> + Send>;

    fn size(&self) -> RusticResult<Option<u64>> {
        Ok(None)
    }

    fn entries(&self) -> Self::Iter {
        let (roots, selection, skip, only, shared) =
            (self.roots.clone(), self.selection.clone(), self.skip.clone(), self.only.clone(), self.shared.clone());
        let stop = shared.control.clone();
        Box::new(
            self.inner
                .entries()
                .take_while(move |_| !stop.cancel.load(Ordering::Relaxed))
                .filter_map(move |item| {
                    let e = match item {
                        Ok(e) => e,
                        Err(err) => {
                            let mut f = shared.failed.lock().expect("lock");
                            f.push(format!("not read: {}", err.display_log()));
                            return None;
                        }
                    };
                    let dir = e.node.is_dir();
                    if skip.iter().any(|s| e.path.starts_with(s)) {
                        return None;
                    }
                    if dir && !selection.enters(&e.path) || !dir && !selection.takes(&e.path) {
                        return None;
                    }
                    if let Some(only) = &only
                        && !(if dir { only.iter().any(|f| f.starts_with(&e.path)) } else { only.contains(&e.path) })
                    {
                        return None;
                    }
                    let root = roots.iter().find(|r| e.path.starts_with(r))?.clone();
                    let open = e.open.map(|_| Opener { root, path: e.path.clone(), shared: shared.clone() });
                    Some(Ok(ReadSourceEntry { path: e.path, node: e.node, open }))
                }),
        )
    }
}

/// Whether squeezing this file is worth the time: a quick try on three pieces.
fn squeezes(item: &Item) -> bool {
    let len = item.meta.len();
    if len < 1 << 20 {
        return true;
    }
    let (Some(dir), Some(name)) = (item.path.parent(), item.path.file_name()) else { return true };
    let Ok(f) = fsx::open_beneath(dir, Path::new(name)) else { return true };
    let (mut read, mut packed) = (0, 0);
    let mut buf = vec![0; 64 << 10];
    for at in [0, len / 2, len - (64 << 10)] {
        let Ok(n) = std::os::unix::fs::FileExt::read_at(&f, &mut buf, at) else { return true };
        read += n;
        packed += zstd::bulk::compress(&buf[..n], 1).map_or(n, |c| c.len());
    }
    packed < read * 97 / 100
}

/// Gives way to everything else: this thread, and those it starts, get the
/// processor and the disk only when others don't want them.
pub fn be_gentle() {
    // SAFETY: each call only changes this thread's own scheduling.
    unsafe {
        libc::setpriority(libc::PRIO_PROCESS, 0, 10);
        // ioprio_set(IOPRIO_WHO_PROCESS, this thread, best effort, lowest).
        libc::syscall(libc::SYS_ioprio_set, 1, 0, (2 << 13) | 7);
        let mut set: libc::cpu_set_t = std::mem::zeroed();
        if libc::sched_getaffinity(0, size_of::<libc::cpu_set_t>(), &mut set) == 0 {
            let cpus: Vec<usize> = (0..libc::CPU_SETSIZE as usize).filter(|i| libc::CPU_ISSET(*i, &set)).collect();
            // Five at most, and one left free: this also bounds the memory.
            let use_n = cpus.len().saturating_sub(1).clamp(1, 5);
            libc::CPU_ZERO(&mut set);
            for c in &cpus[..use_n.min(cpus.len())] {
                libc::CPU_SET(*c, &mut set);
            }
            libc::sched_setaffinity(0, size_of::<libc::cpu_set_t>(), &set);
        }
    }
}

// ------------------------------------------------------------- running

fn check_options(o: &Options) -> Result<(Vec<PathBuf>, PathBuf, PathBuf), String> {
    let roots = roots_of(o)?;
    let dest = fsx::unkey(&o.dest);
    let set = set_dir(&dest, &o.name)?;
    check_places(&roots, &dest, &set)?;
    Ok((roots, dest, set))
}

fn selection(o: &Options, dest: &Path) -> Selection {
    let mut s = Selection::new(&o.excludes, &o.includes);
    // Never a backup into itself.
    s.never(dest.join("Stockpile"));
    s
}

fn needed(bytes: u64) -> u64 {
    bytes + bytes / 50 + (64 << 20)
}

pub fn plan(o: &Options) -> Result<Plan, String> {
    let (roots, dest, set) = check_options(o)?;
    let since = fs::metadata(set.join(".stockpile/last-run")).map(|m| m.mtime()).unwrap_or(0);
    let (files, _) = list(&roots, &selection(o, &dest));
    let mut p = Plan { files: files.len() as u64, ..Plan::default() };
    for f in &files {
        p.bytes += f.meta.len();
        if f.meta.mtime() > since || f.meta.ctime() > since {
            p.new_bytes += f.meta.len();
        }
    }
    p.free = fsx::free_space(&dest).unwrap_or(0);
    p.enough = p.free >= needed(p.new_bytes);
    Ok(p)
}

struct Pass<'a> {
    set: &'a Path,
    roots: &'a [PathBuf],
    selection: Arc<Selection>,
    only: Option<Arc<HashSet<PathBuf>>>,
    shared: Arc<Shared>,
    store: Arc<Store>,
    label: &'a str,
    description: String,
}

/// One trip through the archiver, at the given compression.
fn archive(pass: &Pass, level: i32) -> Result<SnapshotFile, String> {
    let mut repo = store::open(pass.store.clone()).map_err(|e| e.to_string())?;
    let mut config = rustic_core::ConfigOptions::default();
    config.set_compression = Some(level);
    repo.apply_config(&config).map_err(|e| pass.store.say(e))?;
    // The level takes hold when the repository is opened.
    let repo = store::open(pass.store.clone()).map_err(|e| pass.store.say(e))?;
    // "checked": also finds what a stopped run had already stored.
    let repo = repo.to_indexed_ids_checked().map_err(|e| pass.store.say(e))?;
    let inner = LocalSource::new(
        LocalSourceSaveOptions::default(),
        &Excludes::default(),
        &LocalSourceFilterOptions::default(),
        pass.roots,
    )
    .map_err(|e| e.to_string())?;
    let source = Source {
        inner,
        roots: pass.roots.to_vec(),
        selection: pass.selection.clone(),
        skip: vec![pass.set.to_path_buf()],
        only: pass.only.clone(),
        shared: pass.shared.clone(),
    };
    let mut options = BackupOptions::default();
    options.parent_opts.group_by = Some("label".parse().map_err(|_| "label".to_owned())?);
    options.no_scan = true;
    let snap = SnapshotOptions::default()
        .label(pass.label.to_owned())
        .description(pass.description.clone())
        .to_snapshot()
        .map_err(|e| e.to_string())?;
    let done = repo.archive(&options, &source, snap, pass.roots);
    if let Some(why) = pass.store.broken() {
        return Err(why);
    }
    if pass.shared.control.cancel.load(Ordering::Relaxed) {
        return Err("cancelled".into());
    }
    done.map_err(|e| pass.store.say(e))
}

/// Reads back, unpacks and compares every blob in the packs this run wrote,
/// and makes sure all that the new version names is there.
fn verify(store: &Arc<Store>, snap: &SnapshotFile, control: &Control, tick: &mut dyn FnMut(u64, u64)) -> Result<(), String> {
    let repo = store::open(store.clone()).map_err(|e| store.say(e))?.to_indexed().map_err(|e| store.say(e))?;
    let fresh = store.written_packs();
    let mut blobs = Vec::new();
    for id in store.written_indexes() {
        let index: IndexFile = repo.get_file(&IndexId::from(id)).map_err(|e| store.say(e))?;
        for pack in index.packs {
            if fresh.contains(&*pack.id) {
                blobs.extend(pack.blobs.iter().map(|b| (b.id, b.tpe)));
            }
        }
    }
    let listed: usize = blobs.len();
    for (n, (id, tpe)) in blobs.into_iter().enumerate() {
        if !control.go_on() {
            return Err("cancelled".into());
        }
        let data = repo.get_blob_cached(&id, tpe).map_err(|e| format!("what was written cannot be read back: {e}"))?;
        if !store::hash_is(&data, id.to_hex().as_str()) {
            return Err("what the drive gives back differs from what was written".into());
        }
        tick(n as u64 + 1, listed as u64);
    }
    // Every file of the new version must be able to find its pieces.
    let mut trees = vec![snap.tree];
    let mut seen = HashSet::new();
    while let Some(t) = trees.pop() {
        if !seen.insert(t) {
            continue;
        }
        let tree = repo.get_tree(&t).map_err(|e| format!("a folder of the new version cannot be read back: {e}"))?;
        for node in tree.nodes {
            trees.extend(node.subtree);
            for id in node.content.iter().flatten() {
                repo.get_index_entry(id).map_err(|_| format!("a piece of {} is missing", node.name().to_string_lossy()))?;
            }
        }
    }
    Ok(())
}

pub fn run(env: &Env, o: &Options, control: Arc<Control>, on_progress: &mut (dyn FnMut(&Progress) + Send)) -> Result<Report, String> {
    let (roots, dest, set) = check_options(o)?;
    let meta = set.join(".stockpile");
    if let Some(want) = &o.expect_id
        && fs::read_to_string(meta.join("id")).ok().as_ref() != Some(want)
    {
        return Err("this is not the backup that was here before: a different drive, or the drive is not connected".into());
    }
    let selection = Arc::new(selection(o, &dest));
    let (files, mut notes) = list(&roots, &selection);
    let total_bytes: u64 = files.iter().map(|f| f.meta.len()).sum();
    let since = fs::metadata(meta.join("last-run")).map(|m| m.mtime()).unwrap_or(0);
    let new_bytes: u64 = files.iter().filter(|f| f.meta.mtime() > since || f.meta.ctime() > since).map(|f| f.meta.len()).sum();
    let free = fsx::free_space(&dest).unwrap_or(u64::MAX);
    if free < (32 << 20) || free < needed(new_bytes) && !o.try_anyway {
        return Err(format!(
            "there may not be room: up to {} MB are new and {} MB are free",
            needed(new_bytes) >> 20,
            free >> 20
        ));
    }

    let store = Store::prepare(&set, control.clone())?;
    store.limits(o.full_after, o.gone_after);
    let _lock = store::lock(&set)?;
    notes.extend(store::heal(&set));
    store::init_if_new(store.clone()).map_err(|e| store.say(e))?;
    let id = store.id().to_owned();

    let home = fs::canonicalize(&env.home).unwrap_or_else(|_| env.home.clone());
    let mut record = Record {
        home: fsx::key(&home),
        roots: roots.iter().map(|r| Root { path: fsx::key(r), mount: fsx::key(&fsx::mount_of(&env.proc_root, r).point) }).collect(),
        removed: o.removed.clone(),
    };
    if let Ok(repo) = store::open(store.clone()) {
        let mut before: Vec<SnapshotFile> = repo.get_all_snapshots().map_err(|e| store.say(e))?;
        before.retain(|s| s.label == o.name);
        if let Some(last) = before.iter().max_by_key(|s| s.time.timestamp()) {
            record.carry(&Record::read(last.description.as_deref()));
        }
    }
    let description = record.write();

    // A source that has turned up empty (an unmounted drive's folder) must not
    // push older versions out.
    let emptied: Vec<String> = roots
        .iter()
        .filter(|r| fs::read_dir(r).is_ok_and(|mut d| d.next().is_none()))
        .map(|r| format!("{} is empty, so no old version was removed.", r.display()))
        .collect();

    let shared = Arc::new(Shared {
        control: control.clone(),
        bytes: AtomicU64::new(0),
        files: AtomicU64::new(0),
        current: Mutex::new(String::new()),
        failed: Mutex::new(vec![]),
    });
    let level = if o.faster { FASTER } else { SMALLEST };
    // What will not shrink is stored first, as it is.
    let raw: HashSet<PathBuf> = if o.faster {
        HashSet::new()
    } else {
        files.iter().filter(|f| (f.meta.mtime() > since || f.meta.ctime() > since) && !squeezes(f)).map(|f| f.path.clone()).collect()
    };
    let raw_bytes: u64 = files.iter().filter(|f| raw.contains(&f.path)).map(|f| f.meta.len()).sum();
    let total_files = files.len() as u64;
    let mut report = Report { id, set: fsx::key(&set), original: total_bytes, notes, ..Report::default() };

    let done = AtomicBool::new(false);
    let last = Mutex::new(Instant::now());
    let out = Mutex::new(on_progress);
    let show = |phase: &'static str, files: u64, total_files: u64, bytes: u64, total_bytes: u64, current: String| {
        (out.lock().expect("lock"))(&Progress { phase, files, total_files, bytes, total_bytes, current });
    };
    let result: Result<SnapshotFile, String> = std::thread::scope(|scope| {
        scope.spawn(|| {
            while !done.load(Ordering::Relaxed) {
                if last.lock().expect("lock").elapsed() > Duration::from_millis(150) {
                    *last.lock().expect("lock") = Instant::now();
                    let current = shared.current.lock().expect("lock").clone();
                    let b = shared.bytes.load(Ordering::Relaxed);
                    let all = total_bytes + raw_bytes;
                    show("reading", shared.files.load(Ordering::Relaxed).min(total_files), total_files, b.min(all), all, current);
                }
                std::thread::sleep(Duration::from_millis(30));
            }
        });
        let work = || -> Result<SnapshotFile, String> {
            if !raw.is_empty() {
                let first = Pass {
                    set: &set,
                    roots: &roots,
                    selection: selection.clone(),
                    only: Some(Arc::new(raw.clone())),
                    shared: shared.clone(),
                    store: store.clone(),
                    label: "stockpile-first-pass",
                    description: String::new(),
                };
                // Its pieces stay; the next pass finds them already stored.
                let snap = archive(&first, 0)?;
                store.remove_snapshot(&snap.id.to_hex().to_string())?;
                shared.files.store(0, Ordering::Relaxed);
                shared.failed.lock().expect("lock").clear();
            }
            let main = Pass {
                set: &set,
                roots: &roots,
                selection: selection.clone(),
                only: None,
                shared: shared.clone(),
                store: store.clone(),
                label: &o.name,
                description: description.clone(),
            };
            let snap = archive(&main, level)?;
            done.store(true, Ordering::Relaxed);
            let checked = verify(&store, &snap, &control, &mut |n, all| {
                if n == all || last.lock().expect("lock").elapsed() > Duration::from_millis(150) {
                    *last.lock().expect("lock") = Instant::now();
                    show("checking", n, all, n, all, String::new());
                }
            });
            if let Err(why) = checked {
                // A version that could not be proven is not kept.
                let _ = store.remove_snapshot(&snap.id.to_hex().to_string());
                return Err(why);
            }
            Ok(snap)
        };
        let r = work();
        done.store(true, Ordering::Relaxed);
        r
    });
    report.failed = std::mem::take(&mut *shared.failed.lock().expect("lock"));
    report.files = total_files;
    match result {
        Ok(snap) => {
            report.version = Some(snap.id.to_hex().to_string());
            if let Some(s) = &snap.summary {
                report.files_new = s.files_new;
                report.files_changed = s.files_changed;
                report.original = s.total_bytes_processed;
            }
            report.added = store.bytes_written();
            store::mirror(&set).map_err(|e| store.say_io(e))?;
            let _ = fsx::write_atomic(&meta.join("last-run"), snap.id.to_hex().to_string().as_bytes());
            if emptied.is_empty() {
                // Only now that the new version is proven.
                match store::prune(store.clone(), &o.name, &o.keep) {
                    Ok(n) => report.pruned = n,
                    Err(e) => report.notes.push(format!("Old versions were not tidied: {e}")),
                }
                store::mirror(&set).map_err(|e| store.say_io(e))?;
            }
            report.notes.extend(emptied);
        }
        Err(why) => report.stopped = Some(why),
    }
    report.on_drive = fsx::tree_size(&set);
    // SAFETY: syncfs on a descriptor of the drive's.
    if let Ok(d) = File::open(&set) {
        unsafe { libc::syncfs(d.as_raw_fd()) };
    }
    Ok(report)
}

