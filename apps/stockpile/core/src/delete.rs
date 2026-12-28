//! Deleting a repository's local copy: only when everything in it is provably
//! somewhere else, checked again at the moment of doing it. When in doubt, no.
use std::collections::{HashMap, HashSet};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::env::Env;
use crate::fsx;
use crate::git::{self, Git, Kind, Opts};
use crate::trash;

#[derive(Clone, Debug, Serialize)]
pub struct Item {
    pub path: String,
    pub size: u64,
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct Check {
    pub path: String,
    /// Reasons it may not be deleted. Empty means it may.
    pub blockers: Vec<String>,
    pub warnings: Vec<String>,
    /// Files git ignores: they are on no remote and go with the folder.
    pub ignored: Vec<Item>,
    /// Stands for exactly what was seen; delete wants it back.
    pub token: String,
}

/// What else is going on around the repository.
#[derive(Clone, Debug, Default)]
pub struct Around {
    /// Other repositories that were found (they may borrow its objects).
    pub repos: Vec<PathBuf>,
    /// Folders about to be deleted too: a remote in one of them proves nothing.
    pub going: Vec<PathBuf>,
    /// Folders that must survive (backup destinations).
    pub keep: Vec<PathBuf>,
}

// What cannot be read is taken to hold something.
fn non_empty_dir(p: &Path) -> bool {
    match std::fs::read_dir(p) {
        Ok(mut d) => d.next().is_some(),
        Err(e) => e.kind() != std::io::ErrorKind::NotFound,
    }
}

fn has_files(p: &Path) -> bool {
    if p.symlink_metadata().is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound) {
        return false;
    }
    let mut any = false;
    let errors = fsx::walk(p, &mut |_, m| {
        any |= !m.is_dir();
        !any
    });
    any || !errors.is_empty()
}

/// Where a repository borrows objects from; an error if that cannot be read.
fn alternates(git_dir: &Path) -> std::io::Result<Vec<PathBuf>> {
    let objects = git_dir.join("objects");
    let text = match std::fs::read_to_string(objects.join("info/alternates")) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
        Err(e) => return Err(e),
    };
    Ok(text.lines().filter(|l| !l.is_empty() && !l.starts_with('#')).map(|l| fsx::resolve(&objects.join(l))).collect())
}

fn some(n: usize, one: &str, more: &str) -> String {
    format!("{n} {}", if n == 1 { one } else { more })
}

pub fn check(env: &Env, path: &Path, around: &Around) -> Check {
    let mut c = Check { path: fsx::key(path), ..Check::default() };
    if let Err(e) = examine(env, path, around, &mut c) {
        c.blockers.push(format!("it could not be checked: {e}"));
    }
    c
}

fn examine(env: &Env, path: &Path, around: &Around, c: &mut Check) -> Result<(), String> {
    macro_rules! stop {
        ($($t:tt)*) => {{
            c.blockers.push(format!($($t)*));
            return Ok(());
        }};
    }
    if std::fs::symlink_metadata(path).map_err(|e| e.to_string())?.is_symlink() {
        stop!("it is a symlink, not the folder itself");
    }
    let repo = git::detect(path).ok_or("it is not a repository any more")?;
    match repo.kind {
        Kind::Bare => stop!("it is a bare repository, which may be somebody's remote"),
        Kind::Linked => stop!("its git folder is kept elsewhere (a linked work tree or a submodule)"),
        Kind::Normal => {}
    }
    let real = fsx::resolve(path);
    let dev = |p: &Path| std::fs::metadata(p).map(|m| m.dev()).ok();
    if fsx::is_within(&fsx::resolve(&env.home), &real) || real.parent().is_none() {
        stop!("it is your home folder, or holds it");
    }
    if real.parent().and_then(dev) != dev(&real) {
        stop!("it is the top of a drive");
    }
    for k in around.keep.iter().chain([&env.state_dir(), &env.data_home.join("Trash")]) {
        if k.exists() && fsx::really_within(k, &real) {
            stop!("it holds {}, which must stay", k.display());
        }
    }

    let git = Git::open(env, repo)?;
    let gd = git.repo.git_dir.clone();
    if git.guard.own_worktree {
        stop!("its settings point its work tree somewhere else");
    }
    if non_empty_dir(&gd.join("worktrees")) {
        c.blockers.push("other work trees use it (git worktree list)".into());
    }
    if non_empty_dir(&gd.join("modules")) {
        c.blockers.push("it has submodules, whose own commits and files Stockpile does not check".into());
    }
    if has_files(&gd.join("lfs/objects")) {
        c.blockers.push("it holds Git LFS files, and no one can prove from here that the server has them".into());
    }
    if gd.join("annex").exists() {
        c.blockers.push("it uses git-annex, whose files may only be here".into());
    }
    if gd.join("info/grafts").exists() {
        c.blockers.push("it rewrites its own history (grafts)".into());
    }
    for (file, what) in [
        ("MERGE_HEAD", "a merge"),
        ("rebase-merge", "a rebase"),
        ("rebase-apply", "a rebase"),
        ("CHERRY_PICK_HEAD", "a cherry-pick"),
        ("REVERT_HEAD", "a revert"),
        ("BISECT_LOG", "a bisect"),
    ] {
        if gd.join(file).exists() {
            c.blockers.push(format!("{what} is half done"));
        }
    }
    // Repositories inside, also inside ignored folders.
    let mut inner = Vec::new();
    let errors = fsx::walk(path, &mut |p, m| {
        if p == gd {
            return false;
        }
        if m.is_dir() && git::detect(p).is_some() {
            inner.push(p.strip_prefix(path).unwrap_or(p).display().to_string());
            return false;
        }
        true
    });
    if !inner.is_empty() {
        c.blockers.push(format!("it has other repositories inside ({})", inner.join(", ")));
    }
    if !errors.is_empty() {
        c.blockers.push(format!("parts of it cannot be read ({})", errors[0]));
    }
    let objects = fsx::resolve(&gd.join("objects"));
    for other in &around.repos {
        if fsx::resolve(other) != real && git::detect(other).is_some_and(|r| alternates(&r.git_dir).map_or(true, |a| a.contains(&objects))) {
            c.blockers.push(format!("{} borrows its history", other.display()));
        }
    }

    // ---- what is not committed
    let has_head = git.run(&["rev-parse", "-q", "--verify", "HEAD^{commit}"])?.ok;
    if !git.must(&["ls-files", "-u", "-z"])?.stdout.is_empty() {
        c.blockers.push("there are unresolved conflicts".into());
    }
    let staged = if has_head {
        !git.must(&["diff-index", "--cached", "--name-only", "--no-renames", "--ignore-submodules=none", "HEAD"])?.stdout.is_empty()
    } else {
        !git.must(&["ls-files", "-z"])?.stdout.is_empty()
    };
    if staged {
        c.blockers.push("some changes are staged but not committed".into());
    }
    // A fresh index knows no file's size or time, so every file is read: nothing
    // can hide behind them, or behind "assume unchanged" and "skip worktree".
    let scratch = env.state_dir().join("tmp");
    std::fs::create_dir_all(&scratch).map_err(|e| e.to_string())?;
    let index = scratch.join(format!("index-{}-{:?}", std::process::id(), std::thread::current().id()));
    let _ = std::fs::remove_file(&index);
    let with_index = || Opts { index_file: Some(&index), ..Opts::default() };
    let tree = if has_head { "HEAD" } else { "--empty" };
    let status = git.run_opts(&["read-tree", tree], with_index()).and_then(|o| {
        if !o.ok {
            return Err(o.why());
        }
        git.run_opts(
            &[
                "-c", "core.filemode=true", "status", "--porcelain=v2", "-z", "--untracked-files=all",
                "--ignored=matching", "--ignore-submodules=all", "--no-renames",
            ],
            with_index(),
        )
    });
    let _ = std::fs::remove_file(&index);
    let status = status?;
    if !status.ok {
        return Err(status.why());
    }
    let (changes, ignored) = git::parse_status(&status);
    let count = |new: bool| changes.iter().filter(|c| (c.state == "new") == new).count();
    if count(false) > 0 {
        c.blockers.push(some(count(false), "changed file is not committed", "changed files are not committed"));
    }
    if count(true) > 0 {
        c.blockers.push(some(count(true), "file is not in git at all", "files are not in git at all"));
    }
    for p in ignored {
        let full = path.join(fsx::unkey(&p));
        let size = match std::fs::symlink_metadata(&full) {
            Ok(m) if m.is_dir() => fsx::tree_size(&full),
            Ok(m) => m.len(),
            Err(_) => 0,
        };
        c.ignored.push(Item { path: p, size });
    }
    // Submodules that are not set up are empty folders; anything in one is loose.
    for entry in git.must(&["ls-files", "-s", "-z"])?.nul() {
        if entry.starts_with(b"160000") {
            let name = entry.split(|b| *b == b'\t').nth(1).unwrap_or(b"");
            let dir = path.join(std::ffi::OsStr::new(&*String::from_utf8_lossy(name)));
            if non_empty_dir(&dir) {
                c.blockers.push(format!("the submodule {} has files in it", String::from_utf8_lossy(name)));
            }
        }
    }

    // ---- what is not on a remote
    if git.run(&["rev-parse", "-q", "--verify", "refs/stash"])?.ok {
        c.blockers.push("it has stashes, which exist only here".into());
    }
    if git.guard.remotes.is_empty() {
        stop!("it has no remote, so this is the only copy");
    }

    // (ref, object, commit it stands for)
    let mut refs: Vec<(String, String, String)> = Vec::new();
    let listed = git.must(&["for-each-ref", "--format=%(refname)%09%(objectname)%09%(*objectname)%09%(symref)%09."])?;
    for line in listed.text().lines() {
        let f: Vec<&str> = line.split('\t').collect();
        if f.len() < 5 {
            stop!("git listed its refs in a way Stockpile does not understand");
        }
        if !f[3].is_empty() || f[0] == "refs/stash" {
            continue;
        }
        let peeled = if f[2].is_empty() { f[1] } else { f[2] };
        refs.push((f[0].into(), f[1].into(), peeled.into()));
    }
    if has_head {
        let head = git.must(&["rev-parse", "HEAD"])?.text();
        refs.push(("HEAD".into(), head.clone(), head));
    }

    // Ask every remote, now.
    let mut advertised: Vec<HashMap<String, String>> = Vec::new();
    let mut unreachable = Vec::new();
    for remote in git.guard.remotes.clone() {
        if let Some(local) = git.local_remote(&remote.url) {
            if fsx::is_within(&local, &real) || around.going.iter().any(|g| fsx::is_within(&local, &fsx::resolve(g))) {
                unreachable.push(format!("{}: it is inside a folder being deleted", remote.name));
                continue;
            }
            let there = git::detect(&local).map(|r| r.git_dir).unwrap_or_else(|| local.clone());
            if there.join("shallow").exists() || alternates(&there).map_or(true, |a| a.iter().any(|a| fsx::is_within(a, &real))) {
                unreachable.push(format!("{}: it does not hold a complete history of its own", remote.name));
                continue;
            }
            c.warnings.push(format!("The remote {} is a folder on this computer ({}).", remote.name, local.display()));
        }
        let ls = git.run_opts(&["ls-remote", "--quiet", git::UPLOAD_PACK, "--", &remote.name], git.net());
        match ls {
            Ok(o) if o.ok => {
                let map: HashMap<String, String> = o
                    .text()
                    .lines()
                    .filter_map(|l| l.split_once('\t'))
                    .map(|(sha, name)| (name.to_owned(), sha.to_owned()))
                    .collect();
                // The remote's newer commits are needed to see ours behind them.
                if map.values().any(|sha| !git.run(&["cat-file", "-e", sha]).is_ok_and(|o| o.ok)) {
                    let mut args = vec!["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", git::UPLOAD_PACK, "--", remote.name.as_str()];
                    args.extend(map.keys().map(String::as_str).filter(|n| n.starts_with("refs/heads/")));
                    let _ = git.run_opts(&args, git.net());
                }
                advertised.push(map);
            }
            Ok(o) => unreachable.push(format!("{}: {}", remote.name, o.why())),
            Err(e) => unreachable.push(format!("{}: {e}", remote.name)),
        }
    }
    if advertised.is_empty() {
        stop!("no remote could be asked ({})", unreachable.join("; "));
    }

    let tips: HashSet<&String> = advertised.iter().flat_map(|m| m.values()).collect();
    let mut known = Vec::new();
    for t in &tips {
        if git.run(&["cat-file", "-e", &format!("{t}^{{commit}}")])?.ok {
            known.push((*t).clone());
        }
    }
    let on_a_remote = |commit: &str| -> Result<bool, String> {
        let mut input = format!("{commit}\n");
        for t in &known {
            input.push_str(&format!("^{t}\n"));
        }
        let o = git.run_opts(&["rev-list", "--count", "--stdin"], Opts { stdin: Some(input.as_bytes()), ..Opts::default() })?;
        Ok(o.ok && o.text() == "0")
    };
    let mut missing = Vec::new();
    for (name, object, commit) in &refs {
        let short = name.trim_start_matches("refs/heads/").trim_start_matches("refs/");
        if let Some(tag) = name.strip_prefix("refs/tags/") {
            if !advertised.iter().any(|m| m.get(name) == Some(object)) {
                missing.push(format!("tag {tag}"));
            }
            continue;
        }
        let is_commit = git.run(&["cat-file", "-t", commit])?.text() == "commit";
        let there = if is_commit { on_a_remote(commit)? } else { advertised.iter().any(|m| m.get(name) == Some(object)) };
        if !there {
            missing.push(match name.as_str() {
                "HEAD" => "the checked-out commit".into(),
                n if n.starts_with("refs/heads/") => format!("branch {short}"),
                _ => short.to_owned(),
            });
        }
    }
    if !missing.is_empty() {
        c.blockers.push(format!("not on any remote: {}", missing.join(", ")));
        if !unreachable.is_empty() {
            c.blockers.push(format!("could not ask {}", unreachable.join("; ")));
        }
    }

    // ---- what goes with it and cannot be on a remote
    let loose: u64 = git.run(&["rev-list", "--count", "--reflog", "--not", "--all"])?.text().parse().unwrap_or(0);
    if loose > 0 {
        c.warnings.push(format!(
            "Commits that only the reflog remembers ({loose}), left behind by a reset, rebase or deleted branch, go with it."
        ));
    }
    let hooks = git::custom_hooks(&gd);
    if !hooks.is_empty() {
        c.warnings.push(format!("Its own hooks ({}) are not on the remote.", hooks.join(", ")));
    }
    c.warnings.push("Its local git settings are not on the remote.".into());
    if crate::junk::processes_using(env, path).is_some() {
        c.warnings.push("A running program has files open in it.".into());
    }

    let mut h = blake3::Hasher::new();
    let mut lines: Vec<String> = refs.iter().map(|(n, o, _)| format!("{n} {o}")).collect();
    lines.extend(c.ignored.iter().map(|i| format!("{} {}", i.path, i.size)));
    lines.sort();
    for l in &lines {
        h.update(l.as_bytes());
        h.update(b"\n");
    }
    c.token = h.finalize().to_hex().to_string();
    Ok(())
}

#[derive(Clone, Debug, Serialize)]
pub struct Deleted {
    /// For Undo; none when it was removed for good.
    pub trashed: Option<trash::Trashed>,
}

/// Checks everything again, and deletes only if nothing changed since `token`.
pub fn delete(env: &Env, path: &Path, token: &str, permanent: bool, around: &Around) -> Result<Deleted, String> {
    let c = check(env, path, around);
    if let Some(b) = c.blockers.first() {
        return Err(format!("kept: {b}"));
    }
    if c.token != token {
        return Err("kept: it has changed since you looked. Look at it again.".into());
    }
    if permanent {
        std::fs::remove_dir_all(path).map_err(|e| format!("could not remove all of it: {e}"))?;
        Ok(Deleted { trashed: None })
    } else {
        Ok(Deleted { trashed: Some(trash::put(env, path)?) })
    }
}
