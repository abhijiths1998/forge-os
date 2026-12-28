//! Browsing a backup and getting things back. The drive's records are not
//! trusted to say where to write: nothing is written through a symlink or over
//! a file, and every piece is compared with its hash before it is kept.
use std::collections::HashMap;
use std::ffi::{CString, OsStr, OsString};
use std::fs;
use std::io::{self, Seek, SeekFrom, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use rustic_core::repofile::{Node, NodeType, SnapshotFile};
use rustic_core::{BlobId, IndexedFull, IndexedFullStatus, Repository, repofile::BlobType};
use serde::{Deserialize, Serialize};

use crate::backup::{Control, Progress};
use crate::env::Env;
use crate::fsx;
use crate::git;
use crate::record::Record;
use crate::store::{self, Store};
use crate::trash;

#[derive(Debug, Serialize)]
pub struct Version {
    pub id: String,
    /// Seconds since 1970.
    pub time: i64,
    pub files: u64,
    pub original: u64,
    pub added: u64,
}

#[derive(Debug, Serialize)]
pub struct Set {
    pub name: String,
    pub path: String,
    pub id: String,
    pub on_drive: u64,
    pub original: u64,
    pub sources: Vec<String>,
    /// The computer that made the newest version.
    pub computer: String,
    /// The folder or drive it is on.
    pub dest: String,
    /// Newest first.
    pub versions: Vec<Version>,
    pub error: Option<String>,
}

fn open(set: &Path, control: Arc<Control>) -> Result<(Arc<Store>, Repository<IndexedFullStatus>), String> {
    let store = Store::existing(set, control)?;
    store::heal(set);
    let repo = store::open(store.clone()).and_then(Repository::to_indexed).map_err(|e| store.say(e))?;
    Ok((store, repo))
}

fn snapshots<S: rustic_core::Open>(repo: &Repository<S>, label: &str) -> Vec<SnapshotFile> {
    let mut v: Vec<SnapshotFile> =
        repo.get_all_snapshots().unwrap_or_default().into_iter().filter(|s| s.label == label).collect();
    v.sort_by(|a, b| b.time.timestamp().cmp(&a.time.timestamp()));
    v
}

/// The backups in `dest`. Nothing is written unless `heal` puts a damaged
/// record back from its second copy, and no link is followed to find them.
pub fn sets(dest: &Path, heal: bool) -> Vec<Set> {
    let real = |p: &Path, dir: bool| p.symlink_metadata().is_ok_and(|m| if dir { m.is_dir() } else { m.is_file() });
    let mut out = Vec::new();
    let top = dest.join("Stockpile");
    if !real(&top, true) {
        return out;
    }
    for e in fs::read_dir(top).into_iter().flatten().flatten() {
        let path = e.path();
        let meta = path.join(".stockpile");
        let config = real(&path.join("config"), false) || real(&meta.join("mirror/config"), false);
        if !real(&path, true) || !real(&meta, true) || !real(&meta.join("id"), false) || !config {
            continue;
        }
        let name = e.file_name().to_string_lossy().into_owned();
        let mut set = Set {
            name: name.clone(),
            path: fsx::key(&path),
            id: fs::read_to_string(meta.join("id")).unwrap_or_default(),
            on_drive: fsx::tree_size(&path),
            original: 0,
            sources: vec![],
            computer: String::new(),
            dest: fsx::key(dest),
            versions: vec![],
            error: None,
        };
        if heal {
            store::heal(&path);
        }
        match Store::existing(&path, Arc::default()).and_then(|s| store::open(s).map_err(|e| e.to_string())) {
            Ok(repo) => {
                let snaps = snapshots(&repo, &name);
                if let Some(s) = snaps.first() {
                    set.sources = s.paths.iter().cloned().collect();
                    set.computer = s.hostname.clone();
                    set.original = s.summary.as_ref().map_or(0, |x| x.total_bytes_processed);
                }
                set.versions = snaps
                    .iter()
                    .map(|s| Version {
                        id: s.id.to_hex().to_string(),
                        time: s.time.timestamp().as_second(),
                        files: s.summary.as_ref().map_or(0, |x| x.total_files_processed),
                        original: s.summary.as_ref().map_or(0, |x| x.total_bytes_processed),
                        added: s.summary.as_ref().map_or(0, |x| x.data_added_packed),
                    })
                    .collect();
            }
            Err(e) => set.error = Some(e),
        }
        out.push(set);
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

fn snapshot<S: rustic_core::Open>(repo: &Repository<S>, version: &str) -> Result<SnapshotFile, String> {
    repo.get_all_snapshots()
        .map_err(|e| e.to_string())?
        .into_iter()
        .find(|s| s.id.to_hex().as_str() == version)
        .ok_or_else(|| "that version is gone".into())
}

/// The node at an absolute path inside a version.
fn node_at<S: IndexedFull>(repo: &Repository<S>, snap: &SnapshotFile, path: &Path) -> Result<Node, String> {
    let mut tree = snap.tree;
    let mut found: Option<Node> = None;
    for c in path.components() {
        let Component::Normal(name) = c else { continue };
        if found.is_some() {
            tree = found.as_ref().and_then(|n| n.subtree).ok_or("not a folder")?;
        }
        let t = repo.get_tree(&tree).map_err(|e| format!("a folder of the backup cannot be read: {e}"))?;
        found = Some(t.nodes.into_iter().find(|n| *n.name() == *name).ok_or("that is not in this version")?);
    }
    found.ok_or_else(|| "nothing named".into())
}

#[derive(Debug, Serialize)]
pub struct Entry {
    pub path: String,
    pub name: String,
    pub dir: bool,
    pub link: Option<String>,
    pub size: u64,
    /// Seconds since 1970.
    pub changed: i64,
}

fn entry(path: &Path, name: String, node: &Node) -> Entry {
    Entry {
        path: fsx::key(path),
        name,
        dir: node.is_dir(),
        link: matches!(node.node_type, NodeType::Symlink { .. }).then(|| fsx::lossy(node.node_type.to_link())),
        size: node.meta.size,
        changed: node.meta.mtime.map_or(0, |t| t.as_second()),
    }
}

fn sorted(mut v: Vec<Entry>) -> Vec<Entry> {
    v.sort_by(|a, b| b.dir.cmp(&a.dir).then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase())));
    v
}

/// One folder of a version; "" is the list of what was backed up.
pub fn browse(set: &Path, version: &str, under: &str) -> Result<Vec<Entry>, String> {
    let (_, repo) = open(set, Arc::default())?;
    let snap = snapshot(&repo, version)?;
    if under.is_empty() {
        return snap
            .paths
            .iter()
            .map(|p| Ok(entry(Path::new(p), p.clone(), &node_at(&repo, &snap, Path::new(p))?)))
            .collect();
    }
    let under = fsx::unkey(under);
    let dir = node_at(&repo, &snap, &under)?;
    let tree = repo.get_tree(&dir.subtree.ok_or("not a folder")?).map_err(|e| format!("this folder cannot be read: {e}"))?;
    Ok(sorted(
        tree.nodes.iter().map(|n| entry(&under.join(n.name()), n.name().to_string_lossy().into_owned(), n)).collect(),
    ))
}

/// Names holding `text`, anywhere in a version (the first 300).
pub fn find(set: &Path, version: &str, text: &str) -> Result<Vec<Entry>, String> {
    let (_, repo) = open(set, Arc::default())?;
    let snap = snapshot(&repo, version)?;
    let want = text.to_lowercase();
    let mut out = Vec::new();
    let mut stack = vec![(PathBuf::from("/"), snap.tree)];
    while let Some((at, tree)) = stack.pop() {
        let Ok(tree) = repo.get_tree(&tree) else { continue };
        for node in tree.nodes {
            let path = at.join(node.name());
            let name = node.name().to_string_lossy().into_owned();
            if name.to_lowercase().contains(&want) && snap.paths.iter().any(|r| path.starts_with(r)) {
                out.push(entry(&path, name, &node));
                if out.len() >= 300 {
                    return Ok(out);
                }
            }
            stack.extend(node.subtree.map(|s| (path, s)));
        }
    }
    Ok(out)
}

/// A repository that was removed from this computer after being pushed.
#[derive(Debug, Serialize)]
pub struct Gone {
    pub path: String,
    /// Where it would be cloned to here.
    pub to: String,
    pub remote: String,
    pub branch: String,
    /// Something is at that place already.
    pub there: bool,
}

fn gone_in(env: &Env, snap: &SnapshotFile, map: &HashMap<String, String>) -> Vec<Gone> {
    let places = places_of(env, snap, map);
    let mut out = Vec::new();
    for r in record_of(snap).removed {
        let path = fsx::unkey(&r.path);
        // Only inside what was backed up, wherever that goes now.
        let found = snap.paths.iter().zip(&places).find_map(|(root, place)| {
            let rest = path.strip_prefix(root).ok()?;
            (plain_absolute(&path) && place.state != "away").then(|| fsx::unkey(&place.to).join(rest))
        });
        if let Some(to) = found {
            let to: PathBuf = to.components().collect();
            out.push(Gone { there: to.symlink_metadata().is_ok(), path: r.path, to: fsx::key(&to), remote: r.remote, branch: r.branch });
        }
    }
    out
}

pub fn removed(env: &Env, set: &Path, version: &str, map: &HashMap<String, String>) -> Result<Vec<Gone>, String> {
    let (_, repo) = open(set, Arc::default())?;
    Ok(gone_in(env, &snapshot(&repo, version)?, map))
}

/// Clones a removed repository back. The address and place come from the
/// backup's own record, not from the caller.
pub fn clone_back(env: &Env, set: &Path, version: &str, path: &str, map: &HashMap<String, String>) -> Result<String, String> {
    let gone = removed(env, set, version, map)?.into_iter().find(|g| g.path == path).ok_or("the backup has no record of that project")?;
    let to = fsx::unkey(&gone.to);
    if to.symlink_metadata().is_ok() {
        return Err(format!("{} is there already", to.display()));
    }
    let parent = to.parent().ok_or("no folder to clone into")?;
    fsx::make_dirs_beneath(Path::new("/"), parent.strip_prefix("/").unwrap_or(parent))
        .map_err(|(at, _)| format!("{} is a link or a file, so nothing is written through it", at.display()))?;
    git::clone(env, &gone.remote, &gone.branch, &to)?;
    Ok(gone.to)
}

#[derive(Debug, Default, Serialize)]
pub struct Found {
    pub sets: Vec<Set>,
    /// Drives that did not answer in time.
    pub silent: Vec<String>,
}

/// The backups on every connected drive, and in `dest`.
pub fn detect(mounts: Vec<PathBuf>, dest: Option<PathBuf>, limit: Duration) -> Found {
    let mut places: Vec<PathBuf> = dest.into_iter().collect();
    places.extend(mounts);
    let mut seen = Vec::new();
    places.retain(|p| !seen.contains(p) && {
        seen.push(p.clone());
        true
    });
    // All at once, so that one dead share costs its time only once.
    let asked: Vec<_> = places
        .into_iter()
        .map(|p| {
            let (tx, rx) = std::sync::mpsc::channel();
            let at = p.clone();
            std::thread::spawn(move || {
                let _ = tx.send(sets(&at, false));
            });
            (p, rx)
        })
        .collect();
    let end = Instant::now() + limit;
    let mut out = Found::default();
    for (p, rx) in asked {
        match rx.recv_timeout(end.saturating_duration_since(Instant::now())) {
            Ok(found) => out.sets.extend(found),
            Err(_) => out.silent.push(fsx::key(&p)),
        }
    }
    out.sets.sort_by_key(|s| std::cmp::Reverse(s.versions.first().map_or(0, |v| v.time)));
    out
}

#[derive(Debug, Default, Deserialize)]
pub struct Request {
    pub set: String,
    pub version: String,
    /// Files and folders of the version; empty means everything.
    #[serde(default)]
    pub paths: Vec<String>,
    /// A folder to restore into; none puts things back where they were.
    #[serde(default)]
    pub target: Option<String>,
    /// Replace files that differ (the old one goes to the trash). Otherwise
    /// the restored one is given another name.
    #[serde(default)]
    pub replace: bool,
    /// Where the user says a backed-up folder goes now.
    #[serde(default)]
    pub map: HashMap<String, String>,
}

#[derive(Debug, Default, Serialize)]
pub struct Report {
    pub restored: u64,
    pub already_there: u64,
    pub renamed: u64,
    pub trashed: u64,
    pub failed: Vec<String>,
    pub notes: Vec<String>,
    pub stopped: Option<String>,
}

/// Where one backed-up folder goes on this computer.
#[derive(Debug, Serialize)]
pub struct Place {
    pub from: String,
    pub to: String,
    /// "ok" (where it was), "mapped" (another home or chosen) or "away"
    /// (its drive is not here: nothing is written until somewhere is chosen).
    pub state: &'static str,
    pub why: String,
}

fn new_home(env: &Env) -> PathBuf {
    fs::canonicalize(&env.home).unwrap_or_else(|_| env.home.clone())
}

/// `p` with the old home swapped for this one.
fn rehomed(p: &Path, old: &Path, new: &Path) -> PathBuf {
    match p.strip_prefix(old) {
        Ok(rest) if old.is_absolute() && old.parent().is_some() => new.join(rest),
        _ => p.to_path_buf(),
    }
}

fn plain_absolute(p: &Path) -> bool {
    p.is_absolute() && p.components().all(|c| c != Component::ParentDir)
}

fn place(env: &Env, record: &Record, root: &Path, chosen: Option<&String>) -> Place {
    let old = fsx::unkey(&record.home);
    let home = new_home(env);
    let at = |p: &Path| fsx::mount_of(&env.proc_root, p).point;
    let made = |to: PathBuf, state: &'static str, why: String| Place { from: fsx::key(root), to: fsx::key(&to), state, why };
    // An empty folder where a drive used to be must not be filled.
    let empty_mount = |p: &Path| fsx::removable(p) && !fsx::removable(&at(p));
    if let Some(c) = chosen {
        let c = fsx::unkey(c);
        if !plain_absolute(&c) {
            return made(c, "away", "that is not a folder's full path".into());
        }
        // The user's own choice may go through a link of theirs.
        let c = fsx::resolve(&c);
        if empty_mount(&c) {
            return made(c, "away", "no drive is connected there".into());
        }
        return made(c, "mapped", String::new());
    }
    if !plain_absolute(root) {
        return made(root.to_path_buf(), "away", "the backup's record of it is not a full path".into());
    }
    let to = rehomed(root, &old, &home);
    let state = if to == root { "ok" } else { "mapped" };
    let mount = record.roots.iter().find(|r| fsx::unkey(&r.path) == root).map(|r| fsx::unkey(&r.mount));
    match mount {
        // It had a drive of its own (not just the one home is on).
        Some(m) if m.parent().is_some() && !old.starts_with(&m) => {
            let want = rehomed(&m, &old, &home);
            if !at(&to).starts_with(&want) {
                return made(to, "away", format!("the drive that was at {} is not connected", want.display()));
            }
        }
        Some(_) => {}
        None if empty_mount(&to) => return made(to, "away", "no drive is connected there".into()),
        None => {}
    }
    made(to, state, String::new())
}

fn record_of(snap: &SnapshotFile) -> Record {
    Record::read(snap.description.as_deref())
}

fn places_of(env: &Env, snap: &SnapshotFile, map: &HashMap<String, String>) -> Vec<Place> {
    let record = record_of(snap);
    snap.paths.iter().map(|p| place(env, &record, Path::new(p), map.get(&fsx::key(Path::new(p))))).collect()
}

fn beside(p: &Path) -> PathBuf {
    let stem = p.file_stem().unwrap_or_default().to_os_string();
    let mut n = 1;
    loop {
        let mut name = stem.clone();
        name.push(if n == 1 { " (restored)".into() } else { format!(" (restored {n})") });
        if let Some(e) = p.extension() {
            name.push(".");
            name.push(e);
        }
        let q = p.with_file_name(name);
        if q.symlink_metadata().is_err() {
            return q;
        }
        n += 1;
    }
}

fn cpath(p: &Path) -> io::Result<CString> {
    CString::new(p.as_os_str().as_bytes()).map_err(|_| io::Error::from(io::ErrorKind::InvalidInput))
}

/// Puts `from` at `to`, which must not exist.
fn rename_new(from: &Path, to: &Path) -> io::Result<()> {
    let (a, b) = (cpath(from)?, cpath(to)?);
    // SAFETY: two NUL-terminated paths.
    let r = unsafe { libc::syscall(libc::SYS_renameat2, libc::AT_FDCWD, a.as_ptr(), libc::AT_FDCWD, b.as_ptr(), libc::RENAME_NOREPLACE) };
    if r == 0 {
        return Ok(());
    }
    let e = io::Error::last_os_error();
    // exFAT and friends lack the flag; the name was free a moment ago.
    if matches!(e.raw_os_error(), Some(libc::EINVAL | libc::ENOSYS)) && to.symlink_metadata().is_err() {
        return fs::rename(from, to);
    }
    Err(e)
}

/// Times, rights and extended attributes, as far as this drive takes them.
/// Returns what it would not take.
fn set_meta(p: &Path, node: &Node) -> Option<String> {
    let c = cpath(p).ok()?;
    let mut missed = Vec::new();
    let link = matches!(node.node_type, NodeType::Symlink { .. });
    for x in &node.meta.extended_attributes {
        let (Ok(name), Some(value)) = (CString::new(x.name.as_bytes()), x.value.as_ref()) else { continue };
        // SAFETY: NUL-terminated strings and a buffer of the length given.
        let r = unsafe { libc::lsetxattr(c.as_ptr(), name.as_ptr(), value.as_ptr().cast(), value.len(), 0) };
        if r != 0 {
            missed.push("extended attributes");
            break;
        }
    }
    if !link && let Some(mode) = node.meta.mode {
        // The format keeps Go's mode bits.
        let mut unix = mode & 0o777;
        for (go, bit) in [(1u32 << 23, 0o4000), (1 << 22, 0o2000), (1 << 20, 0o1000)] {
            if mode & go != 0 {
                unix |= bit;
            }
        }
        if fs::set_permissions(p, fs::Permissions::from_mode(unix)).is_err() {
            missed.push("permissions");
        }
    }
    if let Some(t) = node.meta.mtime {
        let times = [
            libc::timespec { tv_sec: 0, tv_nsec: libc::UTIME_OMIT },
            libc::timespec { tv_sec: t.as_second() as libc::time_t, tv_nsec: t.subsec_nanosecond() as _ },
        ];
        // SAFETY: a NUL-terminated path and two timespecs.
        unsafe { libc::utimensat(libc::AT_FDCWD, c.as_ptr(), times.as_ptr(), libc::AT_SYMLINK_NOFOLLOW) };
    }
    (!missed.is_empty()).then(|| missed.join(" and "))
}

struct Job<'a> {
    env: &'a Env,
    repo: Repository<IndexedFullStatus>,
    control: Arc<Control>,
    replace: bool,
    report: Report,
    progress: Progress,
    shown: Instant,
    on_progress: &'a mut dyn FnMut(&Progress),
    /// (device, inode) of the original → where it was restored first.
    hard: HashMap<(u64, u64), PathBuf>,
    missed: Vec<String>,
}

/// What to make: (where below the base, node).
struct Wanted {
    base: PathBuf,
    rel: PathBuf,
    node: Node,
}

impl Job<'_> {
    fn expand(&mut self, base: &Path, rel: PathBuf, node: Node, out: &mut Vec<Wanted>) {
        let sub = node.subtree;
        if let Some(s) = sub {
            match self.repo.get_tree(&s) {
                Ok(t) => {
                    for child in t.nodes {
                        let name: OsString = child.name().into_owned();
                        // A record naming "..", "/" or nothing goes nowhere.
                        if !fsx::is_plain_relative(Path::new(&name)) || Path::new(&name).components().count() != 1 {
                            self.report.failed.push(format!("{}: a name in the backup points outside it; skipped", rel.display()));
                            continue;
                        }
                        self.expand(base, rel.join(name), child, out);
                    }
                }
                Err(e) => self.report.failed.push(format!("{}: the folder cannot be read from the backup ({e})", rel.display())),
            }
        }
        out.push(Wanted { base: base.to_path_buf(), rel, node });
    }

    /// Writes the content to a new file, checking every piece.
    fn write(&mut self, node: &Node, tmp: &Path) -> Result<(), String> {
        let mut f = fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(tmp).map_err(|e| e.to_string())?;
        let mut len = 0u64;
        for id in node.content.iter().flatten() {
            if !self.control.go_on() {
                return Err("cancelled".into());
            }
            let data = self
                .repo
                .get_blob_cached(&BlobId::from(*id), BlobType::Data)
                .map_err(|_| "a piece of it in the backup is damaged or missing".to_owned())?;
            if !store::hash_is(&data, id.to_hex().as_str()) {
                return Err("a piece of it in the backup is damaged (its hash differs)".into());
            }
            // Runs of zeros become holes again.
            for block in data.chunks(4096) {
                if block.len() == 4096 && block.iter().all(|b| *b == 0) {
                    f.seek(SeekFrom::Current(4096)).map_err(|e| e.to_string())?;
                } else {
                    f.write_all(block).map_err(|e| e.to_string())?;
                }
            }
            len += data.len() as u64;
            self.progress.bytes += data.len() as u64;
            self.show(false);
        }
        f.set_len(len).map_err(|e| e.to_string())?;
        f.sync_all().map_err(|e| e.to_string())
    }

    fn show(&mut self, force: bool) {
        if force || self.shown.elapsed() > Duration::from_millis(100) {
            self.shown = Instant::now();
            (self.on_progress)(&self.progress);
        }
    }

    /// Whether what is at `to` is already what the backup holds.
    fn same(&self, to: &Path, node: &Node) -> bool {
        let Ok(m) = to.symlink_metadata() else { return false };
        match &node.node_type {
            NodeType::Symlink { .. } => fs::read_link(to).is_ok_and(|t| t == node.node_type.to_link()),
            NodeType::File if m.is_file() && m.len() == node.meta.size => {
                let Ok(mut f) = fs::File::open(to) else { return false };
                node.content.iter().flatten().all(|id| {
                    let Ok(entry) = self.repo.get_index_entry(id) else { return false };
                    let mut buf = vec![0; entry.data_length() as usize];
                    io::Read::read_exact(&mut f, &mut buf).is_ok() && store::hash_is(&buf, id.to_hex().as_str())
                })
            }
            _ => false,
        }
    }

    fn one(&mut self, w: &Wanted) -> Result<(), String> {
        let parent = fsx::make_dirs_beneath(&w.base, w.rel.parent().unwrap_or(Path::new("")))
            .map_err(|(at, _)| format!("{} is a link or a file, so nothing is written through it", at.display()))?;
        let mut to = parent.join(w.rel.file_name().ok_or("no name")?);
        let tmp = parent.join(format!(".stockpile-restoring-{}", std::process::id()));
        let _ = fs::remove_file(&tmp);

        if self.same(&to, &w.node) {
            self.report.already_there += 1;
            self.progress.bytes += w.node.meta.size;
            return Ok(());
        }
        let key = (w.node.meta.device_id, w.node.meta.inode);
        let hard = w.node.meta.links > 1 && w.node.meta.inode != 0 && w.node.node_type == NodeType::File;
        let linked = hard && self.hard.get(&key).is_some_and(|first| fs::hard_link(first, &tmp).is_ok());
        if !linked {
            let made = match &w.node.node_type {
                NodeType::File => self.write(&w.node, &tmp),
                NodeType::Symlink { .. } => std::os::unix::fs::symlink(w.node.node_type.to_link(), &tmp)
                    .map_err(|e| format!("this drive cannot hold the link: {e}")),
                NodeType::Fifo => cpath(&tmp)
                    // SAFETY: a NUL-terminated path.
                    .and_then(|c| if unsafe { libc::mkfifo(c.as_ptr(), 0o600) } == 0 { Ok(()) } else { Err(io::Error::last_os_error()) })
                    .map_err(|e| e.to_string()),
                _ => Err("devices and sockets are not made again".into()),
            };
            if let Err(why) = made {
                let _ = fs::remove_file(&tmp);
                return Err(why);
            }
            if let Some(what) = set_meta(&tmp, &w.node) {
                self.missed.push(what);
            }
        } else if w.node.meta.size > 0 {
            self.progress.bytes += w.node.meta.size;
        }

        let mut renamed = false;
        if let Ok(m) = to.symlink_metadata() {
            if self.replace && !m.is_dir() {
                if let Err(why) = trash::put(self.env, &to) {
                    let _ = fs::remove_file(&tmp);
                    return Err(why);
                }
                self.report.trashed += 1;
            } else {
                to = beside(&to);
                renamed = true;
            }
        }
        if let Err(e) = rename_new(&tmp, &to) {
            let _ = fs::remove_file(&tmp);
            return Err(e.to_string());
        }
        if hard && !linked {
            self.hard.insert(key, to);
        }
        self.report.restored += 1;
        self.report.renamed += u64::from(renamed);
        Ok(())
    }
}

/// Everything a request asks for, each with where it is to go.
fn gather(job: &mut Job, snap: &SnapshotFile, q: &Request) -> (Vec<Wanted>, Vec<Place>) {
    let target = q.target.as_ref().map(|t| fsx::unkey(t));
    let roots: Vec<PathBuf> = snap.paths.iter().map(PathBuf::from).collect();
    let places = if target.is_none() { places_of(job.env, snap, &q.map) } else { vec![] };
    let paths: Vec<PathBuf> = if q.paths.is_empty() { roots.clone() } else { q.paths.iter().map(|p| fsx::unkey(p)).collect() };
    let mut used = Vec::new();
    let mut wanted = Vec::new();
    let mut names: Vec<OsString> = Vec::new();
    for p in &paths {
        // Only what was backed up.
        let root = roots.iter().position(|r| p.starts_with(r));
        let (true, Some(root)) = (plain_absolute(p), root) else {
            job.report.failed.push(format!("{}: not part of this backup", p.display()));
            continue;
        };
        let node = match node_at(&job.repo, snap, p) {
            Ok(n) => n,
            Err(e) => {
                job.report.failed.push(format!("{}: {e}", p.display()));
                continue;
            }
        };
        match &target {
            Some(t) => {
                let base_name = p.file_name().unwrap_or(OsStr::new("root")).to_os_string();
                let mut name = base_name.clone();
                let mut n = 1;
                while names.contains(&name) {
                    n += 1;
                    name = base_name.clone();
                    name.push(format!("-{n}"));
                }
                names.push(name.clone());
                job.expand(t, PathBuf::from(name), node, &mut wanted);
            }
            None => {
                used.push(root);
                let place = &places[root];
                if place.state == "away" {
                    job.report.failed.push(format!("{}: {}; choose where to put it", p.display(), place.why));
                    continue;
                }
                let mut to = fsx::unkey(&place.to);
                // (Joining an empty rest would add a slash and follow a link.)
                if let Ok(rest) = p.strip_prefix(&roots[root])
                    && !rest.as_os_str().is_empty()
                {
                    to = to.join(rest);
                }
                job.expand(Path::new("/"), to.strip_prefix("/").unwrap_or(&to).to_path_buf(), node, &mut wanted);
            }
        }
    }
    let places = places.into_iter().enumerate().filter(|(i, _)| used.contains(i)).map(|(_, p)| p).collect();
    (wanted, places)
}

#[derive(Debug, Serialize)]
pub struct Drive {
    pub at: String,
    pub need: u64,
    pub free: u64,
}

#[derive(Debug, Default, Serialize)]
pub struct Preview {
    pub places: Vec<Place>,
    /// Files that are not there, are there and the same, and are there but differ.
    pub new: u64,
    pub same: u64,
    pub in_way: u64,
    pub bytes: u64,
    pub drives: Vec<Drive>,
    pub enough: bool,
    pub failed: Vec<String>,
}

/// The nearest folder above `p` that exists.
fn existing(p: &Path) -> &Path {
    p.ancestors().find(|a| a.is_dir()).unwrap_or(Path::new("/"))
}

/// Counts what a restore would do, and what each drive it writes to must hold.
fn assess(job: &Job, wanted: &[Wanted]) -> Preview {
    let mut out = Preview::default();
    let mut drives: HashMap<u64, (PathBuf, u64)> = HashMap::new();
    let mut seen: HashMap<PathBuf, u64> = HashMap::new();
    for w in wanted.iter().filter(|w| !w.node.is_dir()) {
        if !job.control.go_on() {
            break;
        }
        let to = w.base.join(&w.rel);
        if job.same(&to, &w.node) {
            out.same += 1;
            continue;
        }
        if to.symlink_metadata().is_ok() {
            out.in_way += 1;
        } else {
            out.new += 1;
        }
        out.bytes += w.node.meta.size;
        let parent = to.parent().unwrap_or(Path::new("/")).to_path_buf();
        let device = *seen.entry(parent).or_insert_with_key(|p| existing(p).metadata().map_or(0, |m| m.dev()));
        drives.entry(device).or_insert_with(|| (existing(&to).to_path_buf(), 0)).1 += w.node.meta.size;
    }
    out.drives = drives
        .into_values()
        .map(|(at, need)| Drive { free: fsx::free_space(&at).unwrap_or(u64::MAX), at: fsx::key(&at), need })
        .collect();
    out.enough = out.drives.iter().all(|d| d.free >= d.need);
    out
}

fn job<'a>(
    env: &'a Env,
    q: &Request,
    control: Arc<Control>,
    on_progress: &'a mut dyn FnMut(&Progress),
) -> Result<(Job<'a>, SnapshotFile), String> {
    let set = fsx::unkey(&q.set);
    let (_, repo) = open(&set, control.clone())?;
    let snap = snapshot(&repo, &q.version)?;
    if let Some(t) = &q.target {
        let t = fsx::unkey(t);
        if fsx::really_within(&t, &set) {
            return Err("that is inside the backup itself".into());
        }
    }
    let job = Job {
        env,
        repo,
        control,
        replace: q.replace,
        report: Report::default(),
        progress: Progress { phase: "restoring", files: 0, total_files: 0, bytes: 0, total_bytes: 0, current: String::new() },
        shown: Instant::now(),
        on_progress,
        hard: HashMap::new(),
        missed: vec![],
    };
    Ok((job, snap))
}

/// What `restore` would do with the same request, without writing anything.
pub fn preview(env: &Env, q: &Request, control: Arc<Control>) -> Result<Preview, String> {
    let mut nothing = |_: &Progress| {};
    let (mut job, snap) = job(env, q, control, &mut nothing)?;
    let (wanted, places) = gather(&mut job, &snap, q);
    let mut out = assess(&job, &wanted);
    out.places = places;
    out.failed = job.report.failed;
    Ok(out)
}

pub fn restore(
    env: &Env,
    q: &Request,
    control: Arc<Control>,
    on_progress: &mut dyn FnMut(&Progress),
) -> Result<Report, String> {
    let (mut job, snap) = job(env, q, control, on_progress)?;
    if let Some(t) = &q.target {
        let t = fsx::unkey(t);
        fs::create_dir_all(&t).map_err(|e| format!("{}: {e}", t.display()))?;
    }
    let (wanted, _) = gather(&mut job, &snap, q);
    let plan = assess(&job, &wanted);
    if let Some(d) = plan.drives.iter().find(|d| d.free < d.need) {
        return Err(format!("not enough room in {}: it needs {} MB and {} MB are free", d.at, d.need >> 20, d.free >> 20));
    }
    job.progress.total_bytes = wanted.iter().filter(|w| !w.node.is_dir()).map(|w| w.node.meta.size).sum();
    job.progress.total_files = wanted.iter().filter(|w| !w.node.is_dir()).count() as u64;
    // Links last, so that no file is ever written through a restored one.
    let is_link = |w: &Wanted| matches!(w.node.node_type, NodeType::Symlink { .. });
    let (links, files): (Vec<_>, Vec<_>) = wanted.iter().filter(|w| !w.node.is_dir()).partition(|w| is_link(w));
    for w in files.into_iter().chain(links) {
        if !job.control.go_on() {
            job.report.stopped = Some("cancelled".into());
            break;
        }
        job.progress.current = fsx::lossy(&w.rel);
        job.show(false);
        if let Err(why) = job.one(w) {
            job.report.failed.push(format!("{}: {why}", w.base.join(&w.rel).display()));
        }
        job.progress.files += 1;
    }
    // Folders last and deepest first, so their times and rights stay.
    for w in wanted.iter().filter(|w| w.node.is_dir()) {
        match fsx::make_dirs_beneath(&w.base, &w.rel) {
            Ok(d) => {
                if d.metadata().is_ok_and(|m| m.uid() == fsx::uid())
                    && let Some(what) = set_meta(&d, &w.node)
                {
                    job.missed.push(what);
                }
            }
            Err((at, e)) => job.report.failed.push(format!("{}: {e}", at.display())),
        }
    }
    job.missed.sort();
    job.missed.dedup();
    for m in &job.missed {
        job.report.notes.push(format!("This drive did not take all {m}."));
    }
    job.show(true);
    Ok(job.report)
}
