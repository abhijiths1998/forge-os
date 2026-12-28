//! Git, run so that looking at a repository never runs anything it brought
//! along, and so that nothing ever waits at a prompt.
use std::collections::HashMap;
use std::io::{Read, Write};
use std::os::unix::fs::MetadataExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::env::Env;
use crate::fsx;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Normal,
    /// `.git` is a file or a symlink: a linked work tree, a submodule, or a
    /// git directory kept elsewhere.
    Linked,
    Bare,
}

#[derive(Clone, Debug)]
pub struct Repo {
    pub path: PathBuf,
    pub git_dir: PathBuf,
    pub kind: Kind,
}

/// Whether `dir` is a repository, and of which sort.
pub fn detect(dir: &Path) -> Option<Repo> {
    let dot = dir.join(".git");
    if let Ok(m) = std::fs::symlink_metadata(&dot) {
        if m.is_dir() {
            let kind = if dot.join("HEAD").is_file() { Kind::Normal } else { return None };
            return Some(Repo { path: dir.into(), git_dir: dot, kind });
        }
        let target = if m.is_file() {
            let text = std::fs::read_to_string(&dot).ok()?;
            dir.join(text.strip_prefix("gitdir:")?.trim())
        } else {
            std::fs::canonicalize(&dot).ok()?
        };
        return Some(Repo { path: dir.into(), git_dir: target, kind: Kind::Linked });
    }
    let bare = dir.join("HEAD").is_file()
        && dir.join("objects").is_dir()
        && dir.join("refs").is_dir()
        && dir.file_name().is_some_and(|n| n != ".git");
    bare.then(|| Repo { path: dir.into(), git_dir: dir.into(), kind: Kind::Bare })
}

/// The repository's own settings that would run a program, and what to set
/// over them so that they don't.
#[derive(Clone, Debug, Default)]
pub struct Guard {
    set: Vec<(String, String)>,
    /// Names of the settings that were put aside.
    pub risky: Vec<String>,
    /// Filters of its own: committing without them would store other content.
    pub own_filters: bool,
    pub own_worktree: bool,
    pub hooks: bool,
    pub lfs_configured: bool,
    /// The user's own ssh command.
    ssh: Option<String>,
    pub remotes: Vec<Remote>,
}

#[derive(Clone, Debug, Serialize)]
pub struct Remote {
    pub name: String,
    pub url: String,
}

pub struct Output {
    pub ok: bool,
    pub stdout: Vec<u8>,
    pub stderr: String,
}

impl Output {
    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.stdout).trim_end().to_owned()
    }

    pub fn nul(&self) -> Vec<Vec<u8>> {
        self.stdout.split(|b| *b == 0).filter(|s| !s.is_empty()).map(<[u8]>::to_vec).collect()
    }

    /// Git's own words, shortened.
    pub fn why(&self) -> String {
        let lines: Vec<&str> = self.stderr.lines().filter(|l| !l.trim().is_empty() && !l.starts_with("hint:")).collect();
        let tail = lines[lines.len().saturating_sub(4)..].join(" ");
        if tail.is_empty() { "git failed".into() } else { tail }
    }
}

const INHERITED: &[&str] = &[
    "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_COMMON_DIR", "GIT_NAMESPACE",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT", "GIT_EXTERNAL_DIFF",
];

#[derive(Default)]
pub struct Opts<'a> {
    pub stdin: Option<&'a [u8]>,
    pub timeout: Option<Duration>,
    pub index_file: Option<&'a Path>,
    /// The user said this repository's own programs may run.
    pub trusted: bool,
}

pub struct Git<'a> {
    pub env: &'a Env,
    pub repo: Repo,
    pub guard: Guard,
}

impl<'a> Git<'a> {
    /// Reads the settings and prepares the guard. Refuses a repository that
    /// belongs to somebody else: git's own safety check is for those, and
    /// naming the folders to git (as is done here) would skip it.
    pub fn open(env: &'a Env, repo: Repo) -> Result<Git<'a>, String> {
        for p in [&repo.path, &repo.git_dir] {
            let owner = std::fs::metadata(p).map_err(|e| format!("cannot be read: {e}"))?.uid();
            if owner != fsx::uid() {
                return Err("belongs to another user, so Stockpile does not run git in it".into());
            }
        }
        let mut git = Git { env, repo, guard: Guard::default() };
        let out = git.run_opts(&["config", "--show-scope", "--includes", "--list", "-z"], Opts::default())?;
        if !out.ok {
            return Err(format!("its settings cannot be read: {}", out.why()));
        }
        git.guard = guard_from(&out.stdout, &git.repo.git_dir);
        Ok(git)
    }

    fn command(&self, args: &[&str], o: &Opts) -> Command {
        let mut c = Command::new("git");
        for k in INHERITED {
            c.env_remove(k);
        }
        c.arg("--no-pager").arg("--git-dir").arg(&self.repo.git_dir);
        if self.repo.kind != Kind::Bare {
            c.arg("--work-tree").arg(&self.repo.path);
            c.current_dir(&self.repo.path);
        } else {
            c.current_dir(&self.repo.git_dir);
        }
        c.args(args);
        c.envs(self.env.git_env.iter().map(|(k, v)| (k, v)));

        let mut set: Vec<(String, String)> = [
            ("gc.auto", "0"),
            ("maintenance.auto", "false"),
            ("fetch.recurseSubmodules", "false"),
            ("submodule.recurse", "false"),
            ("protocol.ext.allow", "never"),
            ("core.quotePath", "false"),
        ]
        .iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
        if !o.trusted {
            set.push(("core.fsmonitor".into(), "false".into()));
            set.push(("core.hooksPath".into(), "/dev/null".into()));
            set.push(("log.showSignature".into(), "false".into()));
            set.extend(self.guard.set.iter().cloned());
        }
        c.env("GIT_CONFIG_COUNT", set.len().to_string());
        for (i, (k, v)) in set.iter().enumerate() {
            c.env(format!("GIT_CONFIG_KEY_{i}"), k).env(format!("GIT_CONFIG_VALUE_{i}"), v);
        }

        let ssh = self.guard.ssh.clone().or_else(|| std::env::var("GIT_SSH_COMMAND").ok()).unwrap_or_else(|| "ssh".into());
        c.env("GIT_SSH_COMMAND", format!("{ssh} -o BatchMode=yes"))
            .env("GIT_TERMINAL_PROMPT", "0")
            .env("GIT_ASKPASS", "")
            .env("SSH_ASKPASS", "")
            .env("SSH_ASKPASS_REQUIRE", "never")
            .env("GCM_INTERACTIVE", "never")
            .env("GIT_OPTIONAL_LOCKS", "0")
            .env("GIT_NO_REPLACE_OBJECTS", "1")
            .env("LC_ALL", "C");
        if let Some(i) = o.index_file {
            c.env("GIT_INDEX_FILE", i);
        }
        c
    }

    pub fn run_opts(&self, args: &[&str], o: Opts) -> Result<Output, String> {
        let c = self.command(args, &o);
        finish(c, o.stdin, o.timeout)
    }

    pub fn run(&self, args: &[&str]) -> Result<Output, String> {
        self.run_opts(args, Opts::default())
    }

    /// Output of a command that has to work.
    pub fn must(&self, args: &[&str]) -> Result<Output, String> {
        let o = self.run(args)?;
        if o.ok { Ok(o) } else { Err(o.why()) }
    }

    pub fn net(&self) -> Opts<'static> {
        Opts { timeout: Some(Duration::from_secs(self.env.net_timeout_secs)), ..Opts::default() }
    }

    /// Where a remote's address points, if it is a folder on this computer.
    pub fn local_remote(&self, url: &str) -> Option<PathBuf> {
        let p = if let Some(p) = url.strip_prefix("file://") {
            PathBuf::from(p)
        } else if url.contains("::") || url.contains("://") {
            return None;
        } else if url.split('/').next().is_some_and(|first| first.contains(':')) {
            return None; // host:path
        } else {
            self.repo.path.join(url)
        };
        Some(fsx::resolve(&p))
    }

    /// The remote to push to and ask: origin, or the first.
    pub fn main_remote(&self) -> Option<&Remote> {
        self.guard.remotes.iter().find(|r| r.name == "origin").or_else(|| self.guard.remotes.first())
    }

    pub fn has_own_hooks(&self) -> bool {
        self.guard.hooks || !custom_hooks(&self.repo.git_dir).is_empty()
    }
}

pub fn custom_hooks(git_dir: &Path) -> Vec<String> {
    let Ok(d) = std::fs::read_dir(git_dir.join("hooks")) else { return Vec::new() };
    d.flatten().map(|e| e.file_name().to_string_lossy().into_owned()).filter(|n| !n.ends_with(".sample")).collect()
}

/// For every command that reads from a remote: a repository's own
/// `remote.*.uploadpack` must not choose what runs.
pub const UPLOAD_PACK: &str = "--upload-pack=git-upload-pack";

fn guard_from(list: &[u8], git_dir: &Path) -> Guard {
    let mut g = Guard::default();
    let mut all: Vec<(bool, String, String)> = Vec::new();
    let mut it = list.split(|b| *b == 0);
    while let (Some(scope), Some(kv)) = (it.next(), it.next()) {
        let own = matches!(scope, b"local" | b"worktree");
        let kv = String::from_utf8_lossy(kv);
        let (k, v) = kv.split_once('\n').unwrap_or((&kv, ""));
        all.push((own, k.to_owned(), v.to_owned()));
    }
    let users = |key: &str| all.iter().rev().find(|(own, k, _)| !own && k == key).map(|(_, _, v)| v.clone());
    g.ssh = users("core.sshcommand");
    let user_helpers: Vec<String> =
        all.iter().filter(|(own, k, _)| !own && k == "credential.helper").map(|(_, _, v)| v.clone()).collect();
    let mut helpers_reset = false;
    for (own, k, v) in &all {
        if let Some(name) = k.strip_prefix("remote.").and_then(|r| r.strip_suffix(".url")) {
            match g.remotes.iter_mut().find(|r| r.name == name) {
                Some(_) => {} // further addresses are push mirrors
                None => g.remotes.push(Remote { name: name.into(), url: v.clone() }),
            }
        }
        if k.starts_with("filter.lfs.") {
            g.lfs_configured = true;
        }
        if !own {
            continue;
        }
        let section = k.split('.').next().unwrap_or("");
        let last = k.rsplit('.').next().unwrap_or("");
        let over: Option<String> = match (section, last) {
            ("core", "fsmonitor") if !matches!(v.as_str(), "true" | "false") => Some("false".into()),
            ("core", "hookspath") => {
                g.hooks = true;
                None // always set
            }
            ("core", "worktree") => {
                g.own_worktree = true;
                None // --work-tree wins
            }
            ("core", "sshcommand" | "askpass") => None, // the environment wins
            ("core", "gitproxy") => Some(String::new()),
            ("core", "pager" | "editor") => Some("false".into()),
            ("core", "alternaterefscommand") => Some("true".into()),
            ("sequence", "editor") => Some("false".into()),
            ("diff", "external" | "textconv" | "command") => Some(String::new()),
            ("merge", "driver") => Some("false".into()),
            ("gpg", "program") => Some("false".into()),
            ("commit" | "tag", "gpgsign") => Some("false".into()),
            ("filter", "clean" | "smudge" | "process") => {
                g.own_filters = true;
                Some(users(k).unwrap_or_default())
            }
            ("filter", "required") => Some("false".into()),
            ("remote", "uploadpack") => Some("git-upload-pack".into()),
            ("remote", "receivepack") => Some("git-receive-pack".into()),
            ("remote", "vcs" | "proxy") => Some(String::new()),
            ("remote", "mirror") => Some("false".into()),
            ("uploadpack", "packobjectshook") => None, // git ignores it from a repository
            ("credential", "helper") => {
                if k == "credential.helper" {
                    helpers_reset = true;
                } else {
                    g.set.push((k.clone(), String::new()));
                }
                g.risky.push(k.clone());
                None
            }
            _ => continue,
        };
        if !matches!((section, last), ("credential", _) | ("remote", "mirror") | ("commit" | "tag", _)) {
            g.risky.push(k.clone());
        }
        if let Some(v) = over {
            g.set.push((k.clone(), v));
        }
    }
    if helpers_reset {
        // An empty entry clears the list; the user's own go back after it.
        g.set.push(("credential.helper".into(), String::new()));
        g.set.extend(user_helpers.into_iter().map(|h| ("credential.helper".to_owned(), h)));
    }
    if !custom_hooks(git_dir).is_empty() {
        g.hooks = true;
    }
    g.risky.sort();
    g.risky.dedup();
    g
}

// ------------------------------------------------------------- looking

#[derive(Clone, Debug, Serialize)]
pub struct Change {
    /// The path as git has it, kept byte for byte (see fsx::key).
    pub path: String,
    /// "new", "changed", "deleted", "renamed", "conflict".
    pub state: &'static str,
    /// For a rename, the old path.
    pub from: Option<String>,
}

fn path_of(bytes: &[u8]) -> String {
    use std::os::unix::ffi::OsStrExt;
    fsx::key(Path::new(std::ffi::OsStr::from_bytes(bytes)))
}

/// Parses `status --porcelain=v2 -z` into changes and ignored paths.
pub fn parse_status(out: &Output) -> (Vec<Change>, Vec<String>) {
    let parts = out.nul();
    let mut changes = Vec::new();
    let mut ignored = Vec::new();
    let mut i = 0;
    while i < parts.len() {
        let p = &parts[i];
        i += 1;
        let field = |n: usize| p.splitn(n + 1, |b| *b == b' ').nth(n).unwrap_or(b"");
        let state_of = |xy: &[u8]| {
            if xy.contains(&b'D') {
                "deleted"
            } else if xy.contains(&b'A') {
                "new"
            } else {
                "changed"
            }
        };
        match p.first() {
            Some(b'1') => changes.push(Change { path: path_of(field(8)), state: state_of(p.get(2..4).unwrap_or(b"")), from: None }),
            Some(b'2') => {
                let from = parts.get(i).map(|b| path_of(b));
                i += 1;
                changes.push(Change { path: path_of(field(9)), state: "renamed", from });
            }
            Some(b'u') => changes.push(Change { path: path_of(field(10)), state: "conflict", from: None }),
            Some(b'?') => changes.push(Change { path: path_of(&p[2..]), state: "new", from: None }),
            Some(b'!') => ignored.push(path_of(&p[2..])),
            _ => {}
        }
    }
    (changes, ignored)
}

#[derive(Clone, Debug, Default, Serialize)]
pub struct Info {
    pub path: String,
    pub name: String,
    pub kind: Option<Kind>,
    pub branch: String,
    pub changes: usize,
    pub unpushed: usize,
    pub untracked_branches: Vec<String>,
    pub stashes: usize,
    pub remote: Option<String>,
    pub size: u64,
    pub submodules: bool,
    /// Settings of its own that would run programs.
    pub risky: Vec<String>,
    pub error: Option<String>,
}

pub fn inspect(env: &Env, repo: Repo, size: u64) -> Info {
    let mut info = Info {
        path: fsx::key(&repo.path),
        name: repo.path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
        kind: Some(repo.kind),
        size,
        ..Info::default()
    };
    if let Err(e) = fill(env, repo, &mut info) {
        info.error = Some(e);
    }
    info
}

fn fill(env: &Env, repo: Repo, info: &mut Info) -> Result<(), String> {
    let git = Git::open(env, repo)?;
    info.risky = git.guard.risky.clone();
    info.remote = git.main_remote().map(|r| r.url.clone());
    let head = git.run(&["symbolic-ref", "--short", "-q", "HEAD"])?;
    info.branch = if head.ok { head.text() } else { "detached".into() };
    if git.repo.kind != Kind::Bare {
        let st = git.must(&["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignore-submodules=all"])?;
        info.changes = parse_status(&st).0.len();
        info.submodules = git.repo.path.join(".gitmodules").exists() || git.repo.git_dir.join("modules").exists();
    }
    // Only what follows the remote we push to counts as waiting; the rest is
    // named apart, because sending it would publish it.
    let remote = git.main_remote().map(|r| r.name.clone());
    let mut shared = Vec::new();
    for l in locals(&git, remote.as_deref().unwrap_or(""))? {
        if l.own {
            shared.push(format!("refs/heads/{}", l.name));
        } else {
            info.untracked_branches.push(l.name);
        }
    }
    // A bare repository has no remote-tracking refs to compare with.
    if git.repo.kind != Kind::Bare {
        let seen = remote.as_ref().map(|r| format!("--remotes={r}"));
        let mut args = vec!["rev-list", "--count"];
        match &seen {
            Some(seen) if !shared.is_empty() => {
                args.extend(shared.iter().map(String::as_str));
                args.extend(["--not", seen.as_str()]);
            }
            Some(_) => args.clear(),
            None => args.extend(["--branches", "--not", "--remotes"]),
        }
        if !args.is_empty() {
            info.unpushed = git.run(&args)?.text().parse().unwrap_or(0);
        }
    }
    if git.run(&["rev-parse", "-q", "--verify", "refs/stash"])?.ok {
        info.stashes = git.run(&["rev-list", "--walk-reflogs", "--count", "refs/stash"])?.text().parse().unwrap_or(1);
    }
    Ok(())
}

// ------------------------------------------------------------- committing

#[derive(Clone, Debug, Serialize)]
pub struct CommitFile {
    #[serde(flatten)]
    pub change: Change,
    pub size: u64,
    /// Why it starts unticked, if it does.
    pub warning: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct CommitPreview {
    pub files: Vec<CommitFile>,
    pub message: String,
    pub hooks: bool,
    /// Set when the repository's own programs must be allowed to commit.
    pub needs_trust: Option<String>,
}

pub const LARGE: u64 = 20 * 1024 * 1024;

/// Why a file looks as if it should not be committed.
pub fn suspicious(path: &Path, full: &Path) -> Option<String> {
    let name = path.file_name().map(|n| n.to_string_lossy().to_lowercase()).unwrap_or_default();
    let template = [".example", ".sample", ".template", ".dist", ".pub"].iter().any(|s| name.ends_with(s));
    let secret_name = !template
        && (name == ".env"
            || name.starts_with(".env.")
            || name.ends_with(".env")
            || matches!(name.as_str(), ".netrc" | ".npmrc" | ".pypirc" | ".git-credentials" | ".htpasswd")
            || name.starts_with("id_rsa")
            || name.starts_with("id_ed25519")
            || name.starts_with("id_ecdsa")
            || [".pem", ".key", ".p12", ".pfx", ".jks", ".keystore", ".kdbx", ".ovpn", ".tfstate"].iter().any(|s| name.ends_with(s))
            || ["credential", "secret", "token", "service-account", "serviceaccount"].iter().any(|w| {
                name.contains(w) && [".json", ".yaml", ".yml", ".toml", ".txt", ".ini", ".conf"].iter().any(|s| name.ends_with(s))
            }));
    if secret_name {
        return Some("its name says it holds a key or password".into());
    }
    let meta = std::fs::symlink_metadata(full).ok()?;
    if meta.is_dir() {
        return Some("a repository of its own inside this one".into());
    }
    if !meta.is_file() {
        return None;
    }
    if meta.len() > LARGE {
        return Some(format!("very large ({} MB)", meta.len() / (1024 * 1024)));
    }
    let mut head = vec![0; (meta.len() as usize).min(256 * 1024)];
    fsx::open_beneath(full.parent()?, Path::new(full.file_name()?)).ok()?.read_exact(&mut head).ok()?;
    let text = String::from_utf8_lossy(&head);
    let token = |prefix: &str, min: usize| {
        text.match_indices(prefix).any(|(i, _)| {
            let after = &text[i + prefix.len()..];
            let boundary = i == 0 || !text.as_bytes()[i - 1].is_ascii_alphanumeric();
            boundary && after.chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-').count() >= min
        })
    };
    let found = (text.contains("-----BEGIN") && text.contains("PRIVATE KEY-----"))
        || token("AKIA", 16)
        || token("ghp_", 30)
        || token("github_pat_", 30)
        || token("glpat-", 20)
        || token("xoxb-", 20)
        || token("sk-", 32)
        || token("AIza", 35);
    found.then(|| "it looks as if it holds a key or token".into())
}

pub fn commit_preview(env: &Env, path: &Path) -> Result<CommitPreview, String> {
    let git = Git::open(env, detect(path).ok_or("not a repository")?)?;
    if git.repo.kind == Kind::Bare {
        return Err("a bare repository has no files to commit".into());
    }
    let st = git.must(&["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignore-submodules=all"])?;
    let (changes, _) = parse_status(&st);
    let files: Vec<CommitFile> = changes
        .into_iter()
        .map(|change| {
            let rel = fsx::unkey(&change.path);
            let full = git.repo.path.join(&rel);
            let size = std::fs::symlink_metadata(&full).map(|m| m.len()).unwrap_or(0);
            let warning = if change.state == "deleted" {
                None
            } else if change.state == "conflict" {
                Some("has an unresolved conflict".into())
            } else {
                suspicious(&rel, &full)
            };
            CommitFile { change, size, warning }
        })
        .collect();
    let message = match files.as_slice() {
        [one] => format!("Update {}", fsx::unkey(&one.change.path).display()),
        many => format!("Save work in progress ({} files)", many.len()),
    };
    Ok(CommitPreview {
        hooks: git.has_own_hooks(),
        needs_trust: git.guard.own_filters.then(|| {
            "This repository has filters of its own that change files as they are committed. \
             Stockpile commits only if you let them run."
                .into()
        }),
        message,
        files,
    })
}

/// Commits exactly the ticked files.
pub fn commit(env: &Env, path: &Path, files: &[String], message: &str, trusted: bool) -> Result<String, String> {
    let git = Git::open(env, detect(path).ok_or("not a repository")?)?;
    if files.is_empty() {
        return Err("nothing is ticked".into());
    }
    if message.trim().is_empty() {
        return Err("the message is empty".into());
    }
    if git.guard.own_filters && !trusted {
        return Err("this repository's own filters have to be allowed first".into());
    }
    let preview = commit_preview(env, path)?;
    let mut spec = Vec::new();
    let mut add = Vec::new();
    for f in &preview.files {
        if !files.contains(&f.change.path) {
            continue;
        }
        use std::os::unix::ffi::OsStrExt;
        let rel = fsx::unkey(&f.change.path);
        for p in [Some(rel.clone()), f.change.from.as_deref().map(fsx::unkey)].into_iter().flatten() {
            spec.extend_from_slice(p.as_os_str().as_bytes());
            spec.push(0);
        }
        add.extend_from_slice(rel.as_os_str().as_bytes());
        add.push(0);
    }
    if add.is_empty() {
        return Err("the ticked files have changed; look again".into());
    }
    let opts = |d| Opts { stdin: Some(d), trusted, ..Opts::default() };
    let from_stdin = ["--pathspec-from-file=-", "--pathspec-file-nul"];
    let o = git.run_opts(&["--literal-pathspecs", "add", "-A", from_stdin[0], from_stdin[1]], opts(&add))?;
    if !o.ok {
        return Err(o.why());
    }
    let msg = format!("--message={}", message.trim());
    let o = git.run_opts(&["--literal-pathspecs", "commit", &msg, from_stdin[0], from_stdin[1]], opts(&spec))?;
    if !o.ok {
        let why = if o.stderr.trim().is_empty() { o.text() } else { o.why() };
        return Err(why);
    }
    Ok(git.run(&["rev-parse", "--short", "HEAD"])?.text())
}

// ------------------------------------------------------------- pushing

#[derive(Clone, Debug, Serialize)]
pub struct Pushed {
    pub remote: String,
    pub done: Vec<String>,
    pub failed: Vec<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct PushBranch {
    pub name: String,
    /// Commits this remote does not have yet.
    pub ahead: usize,
    /// The branch on the remote it would go to: always its own name.
    pub to: String,
    /// The remote has no branch of that name.
    pub new: bool,
    /// Where git here is set to take it instead, in words.
    pub note: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct PushPreview {
    /// The remote's name.
    pub remote: String,
    /// Where it would go, without passwords (more than one is possible).
    pub url: String,
    /// Branches that follow this remote and have something new.
    pub shared: Vec<PushBranch>,
    /// Branches that do not follow this remote: sending one publishes it.
    pub unshared: Vec<PushBranch>,
    /// Tags the remote does not have.
    pub tags: Vec<String>,
}

/// A local branch, and how git here is set up to send it.
struct Local {
    name: String,
    /// It follows the branch of the same name on the remote we push to, and
    /// nothing sends it anywhere else.
    own: bool,
    /// What git is set to do with it instead.
    note: Option<String>,
    has_upstream: bool,
}

fn locals(git: &Git, remote: &str) -> Result<Vec<Local>, String> {
    // The trailing "." keeps trimming from eating empty last fields.
    let format = "--format=%(refname)%09%(upstream:remotename)%09%(upstream:remoteref)%09%(push:remotename)%09.";
    let refs = git.must(&["for-each-ref", format, "refs/heads"])?;
    // `remote.X.push` renames on the way; we do not follow it, we say so.
    let mapped = !remote.is_empty() && git.run(&["config", "--get-all", &format!("remote.{remote}.push")])?.ok;
    Ok(refs
        .text()
        .lines()
        .filter_map(|line| {
            let f: Vec<&str> = line.split('\t').collect();
            let full = *f.first()?;
            let name = full.strip_prefix("refs/heads/")?.to_owned();
            let (up_remote, up_ref, push_remote) = (*f.get(1)?, *f.get(2)?, *f.get(3)?);
            let up_name = up_ref.strip_prefix("refs/heads/").unwrap_or(up_ref);
            let note = if !up_remote.is_empty() && up_remote != remote {
                Some(format!("{name} is set to follow {up_name} on {up_remote}"))
            } else if !up_remote.is_empty() && up_ref != full {
                Some(format!("{name} is set to follow {up_name}"))
            } else if !up_remote.is_empty() && !push_remote.is_empty() && push_remote != remote {
                Some(format!("{name} is set to be pushed to {push_remote}"))
            } else if mapped {
                Some(format!("git here has its own rule for pushing to {remote} (remote.{remote}.push)"))
            } else {
                None
            };
            Some(Local { own: up_remote == remote && note.is_none(), name, note, has_upstream: !up_remote.is_empty() })
        })
        .collect())
}

/// The addresses a push to `name` goes to.
fn push_addresses(git: &Git, name: &str) -> Result<Vec<String>, String> {
    let urls: Vec<String> = git.must(&["remote", "get-url", "--push", "--all", "--", name])?.text().lines().map(str::to_owned).collect();
    if urls.is_empty() {
        return Err("there is no address to push to".into());
    }
    Ok(urls)
}

/// What a push could send, asking the remote. Changes nothing.
pub fn push_preview(env: &Env, path: &Path) -> Result<PushPreview, String> {
    let git = Git::open(env, detect(path).ok_or("not a repository")?)?;
    let remote = git.main_remote().ok_or("there is no remote to push to")?.clone();
    let urls = push_addresses(&git, &remote.name)?;
    let ls = git.run_opts(&["ls-remote", "--quiet", "--heads", "--tags", UPLOAD_PACK, "--", &urls[0]], git.net())?;
    if !ls.ok {
        return Err(format!("the remote could not be reached, so nothing is pushed: {}", ls.why()));
    }
    let text = ls.text();
    let there: HashMap<&str, &str> = text.lines().filter_map(|l| l.split_once('\t')).map(|(oid, name)| (name, oid)).collect();
    let mut out = PushPreview {
        remote: remote.name.clone(),
        url: urls.iter().map(|u| crate::record::without_secrets(u)).collect::<Vec<_>>().join(" and "),
        shared: vec![],
        unshared: vec![],
        tags: vec![],
    };
    let count = |args: &[&str]| -> Option<usize> {
        let mut all = vec!["rev-list", "--count"];
        all.extend_from_slice(args);
        git.run(&all).ok().filter(|o| o.ok).and_then(|o| o.text().parse().ok())
    };
    let not_there = format!("--remotes={}", remote.name);
    for l in locals(&git, &remote.name)? {
        let full = format!("refs/heads/{}", l.name);
        // Only ever to its own name: an upstream of another name (a branch
        // started from origin/main) must not receive it.
        let theirs = there.get(full.as_str());
        // Against what the remote has now; against what was last seen there if
        // we do not hold that commit.
        let ahead = theirs
            .and_then(|oid| count(&[&full, "--not", oid]))
            .unwrap_or_else(|| count(&[&full, "--not", &not_there]).unwrap_or(1));
        if theirs.is_some() && ahead == 0 {
            continue;
        }
        let branch = PushBranch { to: l.name.clone(), name: l.name, ahead, new: theirs.is_none(), note: l.note };
        // One that was deleted on the remote counts as never shared.
        if l.own && !branch.new { out.shared.push(branch) } else { out.unshared.push(branch) }
    }
    for tag in git.must(&["for-each-ref", "--format=%(refname)", "refs/tags"])?.text().lines() {
        if !there.contains_key(tag) {
            out.tags.push(tag.trim_start_matches("refs/tags/").to_owned());
        }
    }
    Ok(out)
}

/// Sends the named branches and tags and nothing else. Never forces.
pub fn push(env: &Env, path: &Path, trusted: bool, branches: &[String], tags: &[String]) -> Result<Pushed, String> {
    let git = Git::open(env, detect(path).ok_or("not a repository")?)?;
    let remote = git.main_remote().ok_or("there is no remote to push to")?.clone();
    let mut out = Pushed { remote: crate::record::without_secrets(&remote.url), done: vec![], failed: vec![] };
    if branches.is_empty() && tags.is_empty() {
        return Ok(out);
    }
    // A folder on this computer runs its own hooks when pushed to. And git
    // takes the first receivepack it is given, so a repository's own can only
    // be overridden here.
    let local = push_addresses(&git, &remote.name)?.iter().any(|u| git.local_remote(u).is_some());
    let receive = (!trusted).then_some(if local {
        "--receive-pack=git -c core.hooksPath=/dev/null receive-pack"
    } else {
        "--receive-pack=git-receive-pack"
    });
    let send = |spec: &str, extra: &[&str]| -> Result<Output, String> {
        let mut args = vec!["push", "--porcelain", "--no-follow-tags", "--recurse-submodules=no"];
        args.extend(receive);
        args.extend_from_slice(extra);
        args.extend_from_slice(&["--", &remote.name, spec]);
        git.run_opts(&args, Opts { trusted, ..git.net() })
    };
    let known = locals(&git, &remote.name)?;
    let have_tags = git.must(&["for-each-ref", "--format=%(refname)", "refs/tags"])?.text();
    let mut tell = |label: String, o: Output| {
        if o.ok {
            out.done.push(label);
        } else if o.text().contains("[rejected]") {
            out.failed.push(format!("{label}: the remote has commits you don't have. Pull first; Stockpile never forces."));
        } else {
            out.failed.push(format!("{label}: {}", o.why()));
        }
    };
    let mut gone = Vec::new();
    for name in branches {
        let Some(l) = known.iter().find(|l| l.name == *name) else {
            gone.push(format!("{name}: there is no such branch any more"));
            continue;
        };
        let full = format!("refs/heads/{name}");
        let extra: &[&str] = if l.has_upstream { &[] } else { &["--set-upstream"] };
        tell(name.clone(), send(&format!("{full}:{full}"), extra)?);
    }
    for name in tags {
        let full = format!("refs/tags/{name}");
        if !have_tags.lines().any(|t| t == full) {
            gone.push(format!("tag {name}: there is no such tag any more"));
            continue;
        }
        tell(format!("tag {name}"), send(&format!("{full}:{full}"), &[])?);
    }
    out.failed.extend(gone);
    Ok(out)
}

/// Runs a prepared git with no terminal to ask at, and a time limit.
fn finish(mut c: Command, stdin: Option<&[u8]>, timeout: Option<Duration>) -> Result<Output, String> {
    c.stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() }).stdout(Stdio::piped()).stderr(Stdio::piped());
    // A session of its own: no terminal to ask at, and one group to end.
    // SAFETY: setsid is safe to call between fork and exec.
    unsafe {
        c.pre_exec(|| {
            libc::setsid();
            Ok(())
        });
    }
    let mut child = c.spawn().map_err(|e| format!("git could not be started: {e}"))?;
    let input = stdin.map(<[u8]>::to_vec);
    let pipe = child.stdin.take();
    let writer = std::thread::spawn(move || {
        if let (Some(mut p), Some(d)) = (pipe, input) {
            let _ = p.write_all(&d);
        }
    });
    let mut so = child.stdout.take().expect("piped");
    let mut se = child.stderr.take().expect("piped");
    let out = std::thread::spawn(move || {
        let mut v = Vec::new();
        let _ = so.read_to_end(&mut v);
        v
    });
    let err = std::thread::spawn(move || {
        let mut v = Vec::new();
        let _ = se.read_to_end(&mut v);
        String::from_utf8_lossy(&v).into_owned()
    });
    let limit = timeout.unwrap_or(Duration::from_secs(600));
    let start = Instant::now();
    let mut pause = Duration::from_millis(1);
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s,
            Ok(None) if start.elapsed() < limit => {
                std::thread::sleep(pause);
                pause = (pause * 2).min(Duration::from_millis(30));
            }
            _ => {
                // SAFETY: the group is the child's own (setsid above).
                unsafe { libc::kill(-(child.id() as i32), libc::SIGKILL) };
                let _ = child.wait();
                return Err(format!("git did not answer within {} s", limit.as_secs()));
            }
        }
    };
    let _ = writer.join();
    Ok(Output { ok: status.success(), stdout: out.join().unwrap_or_default(), stderr: err.join().unwrap_or_default() })
}

/// Clones `url` to `to`, which must not exist. For addresses out of a backup:
/// only ordinary transports, no prompts and no hooks.
pub fn clone(env: &Env, url: &str, branch: &str, to: &Path) -> Result<(), String> {
    if !crate::record::safe_address(url) || branch.starts_with('-') {
        return Err("that address is not one Stockpile will run".into());
    }
    let mut c = Command::new("git");
    for k in INHERITED {
        c.env_remove(k);
    }
    c.args(["-c", "protocol.ext.allow=never", "-c", "core.hooksPath=/dev/null", "clone", "--quiet", "--no-recurse-submodules"]);
    if !branch.is_empty() && branch != "detached" {
        c.arg("--branch").arg(branch);
    }
    c.arg("--").arg(url).arg(to);
    c.envs(env.git_env.iter().map(|(k, v)| (k, v)));
    let ssh = std::env::var("GIT_SSH_COMMAND").unwrap_or_else(|_| "ssh".into());
    c.env("GIT_SSH_COMMAND", format!("{ssh} -o BatchMode=yes"))
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_ASKPASS", "")
        .env("SSH_ASKPASS", "")
        .env("SSH_ASKPASS_REQUIRE", "never")
        .env("GCM_INTERACTIVE", "never")
        .env("LC_ALL", "C");
    let o = finish(c, None, Some(Duration::from_secs(1800)))?;
    if o.ok { Ok(()) } else { Err(o.why()) }
}
