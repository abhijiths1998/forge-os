//! What is installed, at which version, and what is wrong with PATH.

use std::collections::{BTreeMap, BTreeSet};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

use crate::{Env, is_executable};

#[derive(Deserialize, Clone, Debug)]
pub struct Tool {
    pub command: String,
    pub name: String,
    pub package: String,
    /// The set that brings it.
    pub set: String,
    /// Arguments that print the version; empty: don't run it.
    #[serde(default = "version_arg")]
    pub version: Vec<String>,
}

fn version_arg() -> Vec<String> {
    vec!["--version".into()]
}

#[derive(Deserialize)]
struct Tools {
    tool: Vec<Tool>,
}

pub fn tools(env: &Env) -> Result<Vec<Tool>, String> {
    let path = env.data.join("tools.toml");
    let text = std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    toml::from_str::<Tools>(&text).map(|t| t.tool).map_err(|e| e.to_string())
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Found {
    pub command: String,
    pub name: String,
    pub package: String,
    pub set: String,
    pub path: Option<String>,
    pub version: Option<String>,
    /// It is there but does not run.
    pub broken: Option<String>,
}

/// The first dotted number in what a tool printed.
pub fn first_version(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i].is_ascii_digit() {
            let start = i;
            while i < bytes.len() && (bytes[i].is_ascii_digit() || bytes[i] == b'.') {
                i += 1;
            }
            let v = text[start..i].trim_end_matches('.');
            if v.contains('.') {
                return Some(v.to_string());
            }
        }
        i += 1;
    }
    None
}

/// Runs `program args` from `/`, so that nothing a project folder says (a
/// rust-toolchain file, say) takes part, and gives up after a while.
pub fn run_version(env: &Env, program: &Path, args: &[String]) -> Result<String, String> {
    let mut child = Command::new(program)
        .args(args)
        .current_dir("/")
        .env("PATH", &env.path)
        // Asking a version must never fetch anything.
        .env("RUSTUP_AUTO_INSTALL", "0")
        .env("GOTOOLCHAIN", "local")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| e.to_string())?;
    let read = |mut r: Box<dyn Read + Send>| {
        std::thread::spawn(move || {
            let mut s = Vec::new();
            let _ = r.by_ref().take(1 << 16).read_to_end(&mut s);
            String::from_utf8_lossy(&s).into_owned()
        })
    };
    let out = read(Box::new(child.stdout.take().expect("piped")));
    let err = read(Box::new(child.stderr.take().expect("piped")));
    let start = Instant::now();
    let status = loop {
        if let Some(s) = child.try_wait().map_err(|e| e.to_string())? {
            break s;
        }
        if start.elapsed() > Duration::from_secs(5) {
            let _ = child.kill();
            let _ = child.wait();
            return Err("it did not answer in 5 seconds".into());
        }
        std::thread::sleep(Duration::from_millis(10));
    };
    let text = out.join().unwrap_or_default() + "\n" + &err.join().unwrap_or_default();
    if status.success() {
        Ok(text)
    } else {
        Err(text.lines().find(|l| !l.trim().is_empty()).unwrap_or("it failed").trim().to_string())
    }
}

pub fn probe(env: &Env, tool: &Tool) -> Found {
    let path = env.which(&tool.command);
    let (mut version, mut broken) = (None, None);
    if let Some(p) = &path
        && !tool.version.is_empty()
    {
        match run_version(env, p, &tool.version) {
            Ok(text) => version = first_version(&text),
            Err(e) => broken = Some(e),
        }
    }
    Found {
        command: tool.command.clone(),
        name: tool.name.clone(),
        package: tool.package.clone(),
        set: tool.set.clone(),
        path: path.map(|p| p.display().to_string()),
        version,
        broken,
    }
}

/// Every known tool, a few at a time.
pub fn probe_all(env: &Env, tools: &[Tool]) -> Vec<Found> {
    let mut found = Vec::with_capacity(tools.len());
    for some in tools.chunks(8) {
        std::thread::scope(|s| {
            let jobs: Vec<_> = some.iter().map(|t| s.spawn(move || probe(env, t))).collect();
            found.extend(jobs.into_iter().filter_map(|j| j.join().ok()));
        });
    }
    found
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Problem {
    /// "error" or "warning".
    pub level: &'static str,
    pub text: String,
}

pub fn check_path(env: &Env, tools: &[Tool]) -> Vec<Problem> {
    use std::os::unix::fs::PermissionsExt;
    let mut problems = Vec::new();
    let mut add = |level, text| problems.push(Problem { level, text });
    let mut seen = BTreeSet::new();
    let mut dirs: Vec<PathBuf> = Vec::new();
    let mut again: BTreeMap<&str, u32> = BTreeMap::new();
    for entry in env.path.split(':') {
        if entry.is_empty() || !entry.starts_with('/') {
            add("error", format!("PATH has the relative entry {:?}: programs from whatever folder you are in would run", if entry.is_empty() { "(empty)" } else { entry }));
            continue;
        }
        let dir = PathBuf::from(entry);
        // /bin and /sbin are links to /usr/bin: one folder, not three.
        let real = std::fs::canonicalize(&dir).unwrap_or_else(|_| dir.clone());
        if !seen.insert(real) {
            if !["/bin", "/sbin", "/usr/sbin", "/usr/local/sbin"].contains(&entry) {
                *again.entry(entry).or_insert(1) += 1;
            }
            continue;
        }
        match std::fs::metadata(&dir) {
            Err(_) => add("warning", format!("PATH names {entry}, which does not exist")),
            Ok(m) if !m.is_dir() => add("warning", format!("PATH names {entry}, which is not a folder")),
            Ok(m) => {
                if m.permissions().mode() & 0o002 != 0 {
                    add("error", format!("Anyone can write to {entry}, which is in PATH"));
                }
                dirs.push(dir);
            }
        }
    }
    for (entry, times) in again {
        add("warning", format!("PATH lists {entry} {times} times; once is enough"));
    }
    for dir in &dirs {
        if !dir.starts_with(&env.home) {
            continue;
        }
        let Ok(entries) = std::fs::read_dir(dir) else { continue };
        for e in entries.flatten() {
            let p = e.path();
            if p.is_symlink() && !p.exists() {
                add("warning", format!("{} is a link to something that is gone", p.display()));
            }
        }
    }
    // The same tool in two places: the first one wins, perhaps unnoticed.
    let mut places: BTreeMap<&str, Vec<PathBuf>> = BTreeMap::new();
    for t in tools {
        let at: Vec<PathBuf> = dirs.iter().map(|d| d.join(&t.command)).filter(|p| is_executable(p)).collect();
        if at.len() > 1 {
            places.insert(&t.command, at);
        }
    }
    for (command, at) in places {
        add("warning", format!("{command} is in {} places; {} is the one that runs", at.len(), at[0].display()));
    }
    problems
}

#[derive(Serialize, Clone, Debug)]
pub struct Report {
    pub tools: Vec<Found>,
    pub problems: Vec<Problem>,
}

pub fn doctor(env: &Env) -> Result<Report, String> {
    let mut known = tools(env)?;
    let mut problems = check_path(env, &known);
    known.retain(|t| env.which(&t.command).is_some());
    let found = probe_all(env, &known);
    for f in &found {
        if let Some(why) = &f.broken {
            problems.push(Problem { level: "error", text: format!("{} does not run: {why}", f.command) });
        }
    }
    Ok(Report { tools: found, problems })
}
