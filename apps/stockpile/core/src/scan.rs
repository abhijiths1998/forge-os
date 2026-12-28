//! Looks through the source folders and sorts what is there: git
//! repositories, junk, Steam, and everything else.
use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use serde::Serialize;

use crate::env::Env;
use crate::fsx;
use crate::git;
use crate::junk::{self, Junk, Link};
use crate::steam::{self, Library};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Group {
    Other,
    Git,
    Junk,
    Steam,
}

#[derive(Clone, Copy, Debug)]
pub struct Dir {
    pub size: u64,
    pub files: u64,
    pub group: Group,
}

#[derive(Debug, Default, Serialize)]
pub struct Totals {
    pub git: u64,
    pub junk: u64,
    pub steam: u64,
    pub other: u64,
}

#[derive(Debug, Default, Serialize)]
pub struct Scan {
    pub sources: Vec<String>,
    pub repos: Vec<git::Info>,
    pub junk: Vec<Junk>,
    pub steam: Vec<Library>,
    pub totals: Totals,
    pub problems: Vec<String>,
    /// Every folder seen, for the tree.
    #[serde(skip)]
    pub dirs: HashMap<PathBuf, Dir>,
}

struct Walk<'a> {
    env: &'a Env,
    stop: &'a AtomicBool,
    progress: &'a mut dyn FnMut(u64, &Path),
    seen: u64,
    scan: Scan,
    repos: Vec<(git::Repo, u64)>,
    junk: Vec<(PathBuf, &'static str, String, String, Option<PathBuf>)>,
    links: Vec<Link>,
    dependencies: Vec<(PathBuf, PathBuf)>,
    /// Newest change of a project's own files (not its junk).
    changed: HashMap<PathBuf, i64>,
    skip: Vec<(u64, u64)>,
}

impl Walk<'_> {
    /// Returns (size, files, newest change outside junk).
    fn dir(&mut self, dir: &Path, repo: Option<&Path>, group: Group) -> (u64, u64, i64) {
        let mut here = repo.map(Path::to_path_buf);
        let mut group = group;
        let mut repo_at = None;
        // The part of a library folder that is Steam's.
        let mut steam_sub = None;
        if group == Group::Other || group == Group::Git {
            if let Some(r) = git::detect(dir) {
                here = Some(dir.to_path_buf());
                repo_at = Some(r);
                group = Group::Git;
            } else if steam::is_library(dir) {
                let lib = steam::read(dir);
                if lib.install {
                    group = Group::Steam;
                } else {
                    steam_sub = lib.excludes.first().map(|p| fsx::unkey(p));
                }
                self.scan.steam.push(lib);
            }
        }
        let bare = repo_at.as_ref().is_some_and(|r| r.kind == git::Kind::Bare);
        let (mut size, mut files, mut newest) = (0, 0, 0);
        let entries = match fs::read_dir(dir) {
            Ok(e) => e,
            Err(e) => {
                self.scan.problems.push(format!("{}: {e}", dir.display()));
                return (0, 0, 0);
            }
        };
        for entry in entries {
            if self.stop.load(Ordering::Relaxed) {
                break;
            }
            let Ok(entry) = entry else { continue };
            let p = entry.path();
            let Ok(m) = fs::symlink_metadata(&p) else { continue };
            self.seen += 1;
            if self.seen % 512 == 0 {
                (self.progress)(self.seen, &p);
            }
            if m.is_symlink() {
                self.links.push(Link { to: fsx::resolve(&p), at: p });
                files += 1;
                continue;
            }
            if m.is_file() {
                size += m.len().min(m.blocks() * 512 + 4096);
                files += 1;
                newest = newest.max(m.mtime());
                if group != Group::Steam && group != Group::Junk && junk::MANIFESTS.iter().any(|n| entry.file_name() == *n) {
                    for t in junk::path_dependencies(&p) {
                        self.dependencies.push((p.clone(), t));
                    }
                }
                continue;
            }
            if !m.is_dir() || self.skip.contains(&(m.dev(), m.ino())) {
                continue;
            }
            let name = entry.file_name();
            // Trash and our own backups are not the user's to sort again.
            if name.to_string_lossy().starts_with(".Trash-") || p == self.env.data_home.join("Trash") || name == "lost+found" {
                continue;
            }
            let inside = name == ".git" || bare;
            let group = if steam_sub.as_deref() == Some(p.as_path()) { Group::Steam } else { group };
            if !inside && group != Group::Junk && group != Group::Steam {
                if let Some((kind, proof, how)) = junk::classify(&p) {
                    self.junk.push((p.clone(), kind, proof, how, here.clone()));
                    let (s, f, _) = self.dir(&p, None, Group::Junk);
                    size += s;
                    files += f;
                    continue;
                }
            }
            let inner_group = if inside && group != Group::Steam && group != Group::Junk { Group::Git } else { group };
            let (s, f, n) = if name == ".git" {
                let s = fsx::tree_size(&p);
                (s, 1, 0)
            } else {
                self.dir(&p, here.as_deref(), inner_group)
            };
            size += s;
            files += f;
            newest = newest.max(n);
        }
        self.changed.insert(dir.to_path_buf(), newest);
        self.scan.dirs.insert(dir.to_path_buf(), Dir { size, files, group });
        if let Some(r) = repo_at {
            self.repos.push((r, size));
        }
        (size, files, newest)
    }
}

/// Scans the sources. `days`: how long junk must be unused to be suggested.
pub fn scan(
    env: &Env,
    sources: &[PathBuf],
    days: i64,
    keep_out: &[PathBuf],
    stop: &AtomicBool,
    progress: &mut dyn FnMut(u64, &Path),
) -> Result<Scan, String> {
    let mut roots = Vec::new();
    for s in sources {
        let r = fs::canonicalize(s).map_err(|e| format!("{}: {e}", s.display()))?;
        if !r.is_dir() {
            return Err(format!("{} is not a folder", s.display()));
        }
        if !roots.iter().any(|o: &PathBuf| r.starts_with(o)) {
            roots.retain(|o: &PathBuf| !o.starts_with(&r));
            roots.push(r);
        }
    }
    let skip = keep_out.iter().filter_map(|p| fs::metadata(p).ok().map(|m| (m.dev(), m.ino()))).collect();
    let mut w = Walk {
        env,
        stop,
        progress,
        seen: 0,
        scan: Scan { sources: roots.iter().map(|p| fsx::key(p)).collect(), ..Scan::default() },
        repos: vec![],
        junk: vec![],
        links: junk::home_links(env),
        dependencies: vec![],
        changed: HashMap::new(),
        skip,
    };
    for root in &roots {
        // A source that is itself junk is not offered for removal.
        w.dir(root, None, Group::Other);
    }
    if stop.load(Ordering::Relaxed) {
        return Err("cancelled".into());
    }

    let mut mounts = HashMap::new();
    for (path, kind, proof, remake, repo) in std::mem::take(&mut w.junk) {
        if stop.load(Ordering::Relaxed) {
            return Err("cancelled".into());
        }
        (w.progress)(w.seen, &path);
        if junk::refuses(env, &path, repo.as_deref()).is_some() {
            continue;
        }
        let (atime, note) = junk::atime_note(env, &path, &mut mounts);
        let (size, last_used) = junk::usage(&path, atime);
        let project = path.parent().unwrap_or(&path);
        let mut j = Junk {
            path: fsx::key(&path),
            kind: kind.into(),
            proof,
            remake,
            size,
            last_used,
            project_changed: w.changed.get(project).copied().unwrap_or(0),
            idle_days: 0,
            used_by: junk::users(env, &path, &w.links, &w.dependencies),
            suggested: false,
            reason: String::new(),
        };
        junk::judge(&mut j, days, note);
        w.scan.junk.push(j);
    }
    w.scan.junk.sort_by(|a, b| b.size.cmp(&a.size));

    for (repo, size) in std::mem::take(&mut w.repos) {
        if stop.load(Ordering::Relaxed) {
            return Err("cancelled".into());
        }
        (w.progress)(w.seen, &repo.path);
        w.scan.repos.push(git::inspect(env, repo, size));
    }
    w.scan.repos.sort_by(|a, b| a.path.cmp(&b.path));

    let mut t = Totals { junk: w.scan.junk.iter().map(|j| j.size).sum(), ..Totals::default() };
    t.steam = w.scan.steam.iter().map(|s| s.size).sum();
    let repo_paths: Vec<PathBuf> = w.scan.repos.iter().map(|r| fsx::unkey(&r.path)).collect();
    for r in &w.scan.repos {
        let p = fsx::unkey(&r.path);
        if !repo_paths.iter().any(|o| *o != p && p.starts_with(o)) {
            let junk_in: u64 = w.scan.junk.iter().filter(|j| fsx::unkey(&j.path).starts_with(&p)).map(|j| j.size).sum();
            t.git += r.size.saturating_sub(junk_in);
        }
    }
    let all: u64 = roots.iter().filter_map(|r| w.scan.dirs.get(r)).map(|d| d.size).sum();
    t.other = all.saturating_sub(t.git + t.junk + t.steam);
    w.scan.totals = t;
    Ok(w.scan)
}

#[derive(Debug, Serialize)]
pub struct Node {
    pub path: String,
    pub name: String,
    pub dir: bool,
    pub size: u64,
    pub files: u64,
    pub group: Group,
}

/// One level of the tree, biggest first.
pub fn children(scan: &Scan, dir: &Path) -> Vec<Node> {
    let mut out = Vec::new();
    let junk: Vec<PathBuf> = scan.junk.iter().map(|j| fsx::unkey(&j.path)).collect();
    for e in fs::read_dir(dir).into_iter().flatten().flatten() {
        let p = e.path();
        let Ok(m) = fs::symlink_metadata(&p) else { continue };
        let (size, files, mut group) = match scan.dirs.get(&p) {
            Some(d) if m.is_dir() => (d.size, d.files, d.group),
            _ if m.is_dir() => continue,
            _ => (if m.is_file() { m.len() } else { 0 }, 1, Group::Other),
        };
        if group == Group::Junk && !junk.contains(&p) {
            group = Group::Other;
        }
        out.push(Node { name: e.file_name().to_string_lossy().into_owned(), path: fsx::key(&p), dir: m.is_dir(), size, files, group });
    }
    out.sort_by(|a, b| b.dir.cmp(&a.dir).then(b.size.cmp(&a.size)).then(a.name.cmp(&b.name)));
    out
}
