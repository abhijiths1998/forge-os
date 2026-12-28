//! "Open this project": reads what a folder says about itself and names what
//! is missing. Nothing in the folder is ever run.

use std::path::Path;

use serde::Serialize;

use crate::{Env, health};

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Need {
    pub command: String,
    pub name: String,
    pub package: String,
    pub set: String,
    /// The file that asks for it.
    pub because: String,
    pub wanted: Option<String>,
    pub found: Option<String>,
    /// "ok", "missing" or "old".
    pub status: &'static str,
}

#[derive(Serialize, Clone, Debug)]
pub struct Opened {
    pub path: String,
    pub files: Vec<String>,
    pub needs: Vec<Need>,
    pub notes: Vec<String>,
}

/// A project file, small enough to be one.
fn read(dir: &Path, name: &str) -> Option<String> {
    let path = dir.join(name);
    let m = std::fs::metadata(&path).ok()?;
    (m.is_file() && m.len() < 1 << 20).then(|| std::fs::read_to_string(path).ok())?
}

/// The lowest version a constraint like ">=3.12,<4" or "^20.1" asks for.
pub fn minimum(constraint: &str) -> Option<String> {
    let first = constraint.split([',', '|']).next()?.trim();
    if first.starts_with('<') {
        return None;
    }
    let v: String = first.trim_start_matches(['>', '=', '^', '~', 'v', ' ']).chars().take_while(|c| c.is_ascii_digit() || *c == '.').collect();
    let v = v.trim_end_matches('.').to_string();
    (!v.is_empty() && v.len() < 20).then_some(v)
}

/// `have` is at least `want`, comparing as far as `want` goes.
pub fn at_least(have: &str, want: &str) -> bool {
    let n = |s: &str| s.split('.').map(|p| p.parse::<u64>().unwrap_or(0)).collect::<Vec<_>>();
    let (have, want) = (n(have), n(want));
    for (i, w) in want.iter().enumerate() {
        let h = have.get(i).copied().unwrap_or(0);
        if h != *w {
            return h > *w;
        }
    }
    true
}

struct Wants {
    list: Vec<(String, String, Option<String>)>,
    notes: Vec<String>,
}

impl Wants {
    fn add(&mut self, command: &str, because: &str, version: Option<String>) {
        match self.list.iter_mut().find(|w| w.0 == command) {
            Some(w) => {
                if w.2.is_none() && version.is_some() {
                    (w.1, w.2) = (because.into(), version);
                }
            }
            None => self.list.push((command.into(), because.into(), version)),
        }
    }
}

fn wants(dir: &Path, files: &mut Vec<String>) -> Wants {
    let mut w = Wants { list: Vec::new(), notes: Vec::new() };
    let mut found = |name: &str| {
        let text = read(dir, name);
        if text.is_some() {
            files.push(name.to_string());
        }
        text
    };
    if let Some(t) = found("package.json") {
        let j: serde_json::Value = serde_json::from_str(&t).unwrap_or_default();
        if j.is_null() {
            w.notes.push("package.json is not valid JSON".into());
        }
        let engine = |k: &str| j["engines"][k].as_str().and_then(minimum);
        w.add("node", "package.json", engine("node"));
        let manager = j["packageManager"].as_str().and_then(|m| m.split('@').next()).unwrap_or("");
        match manager {
            "pnpm" | "yarn" => w.add(manager, "package.json", None),
            _ => w.add("npm", "package.json", engine("npm")),
        }
        if j["devDependencies"]["typescript"].is_string() || dir.join("tsconfig.json").is_file() {
            w.add("typescript-language-server", "package.json", None);
        }
    }
    for (file, manager) in [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn")] {
        if found(file).is_some() {
            w.add(manager, file, None);
        }
    }
    if let Some(t) = found(".nvmrc") {
        w.add("node", ".nvmrc", minimum(t.trim()));
    }
    if let Some(t) = found("Cargo.toml") {
        let v: toml::Value = toml::from_str(&t).map(toml::Value::Table).unwrap_or(toml::Value::Boolean(false));
        if !v.is_table() {
            w.notes.push("Cargo.toml does not parse".into());
        }
        let msrv = ["package", "workspace"]
            .iter()
            .find_map(|k| v.get(k).and_then(|p| p.get("rust-version").or_else(|| p.get("package")?.get("rust-version"))))
            .and_then(|s| s.as_str())
            .and_then(minimum);
        w.add("cargo", "Cargo.toml", None);
        w.add("rustc", "Cargo.toml", msrv);
        w.add("rust-analyzer", "Cargo.toml", None);
    }
    for f in ["rust-toolchain.toml", "rust-toolchain"] {
        if found(f).is_some() {
            w.add("rustup", f, None);
            w.notes.push(format!("{f} picks a Rust version: rustup fetches it the first time you build"));
        }
    }
    if let Some(t) = found("pyproject.toml") {
        let v: toml::Table = toml::from_str(&t).unwrap_or_default();
        if v.is_empty() {
            w.notes.push("pyproject.toml does not parse".into());
        }
        let py = v.get("project").and_then(|p| p.get("requires-python")).and_then(|s| s.as_str()).and_then(minimum);
        w.add("python", "pyproject.toml", py);
        if dir.join("uv.lock").is_file() || v.get("tool").is_some_and(|t| t.get("uv").is_some()) {
            w.add("uv", "pyproject.toml", None);
        }
        if v.get("tool").is_some_and(|t| t.get("ruff").is_some()) {
            w.add("ruff", "pyproject.toml", None);
        }
    }
    if found("requirements.txt").is_some() {
        w.add("python", "requirements.txt", None);
        w.add("pip", "requirements.txt", None);
    }
    if let Some(t) = found(".python-version") {
        w.add("uv", ".python-version", None);
        w.notes.push(format!("This project pins Python {}: uv can fetch exactly that", t.trim().chars().take(20).collect::<String>()));
    }
    if let Some(t) = found("go.mod") {
        let v = t.lines().find_map(|l| l.strip_prefix("go ")).and_then(minimum);
        w.add("go", "go.mod", v);
        w.add("gopls", "go.mod", None);
    }
    if found("CMakeLists.txt").is_some() {
        for c in ["cmake", "ninja", "gcc", "clangd", "gdb"] {
            w.add(c, "CMakeLists.txt", None);
        }
    }
    if found("meson.build").is_some() {
        for c in ["meson", "ninja", "gcc"] {
            w.add(c, "meson.build", None);
        }
    }
    if found("Makefile").is_some() {
        w.add("make", "Makefile", None);
    }
    if found("pom.xml").is_some() {
        w.add("javac", "pom.xml", None);
        w.add("mvn", "pom.xml", None);
    }
    for f in ["build.gradle", "build.gradle.kts"] {
        if found(f).is_some() {
            w.add("javac", f, None);
            w.add("gradle", f, None);
        }
    }
    if found("gradlew").is_some() {
        w.notes.push("gradlew downloads its own Gradle when you run it".into());
    }
    if let Some(t) = found("pubspec.yaml") {
        if t.lines().any(|l| l.trim() == "sdk: flutter") {
            w.add("flutter", "pubspec.yaml", None);
        } else {
            w.add("dart", "pubspec.yaml", None);
        }
    }
    if found("platformio.ini").is_some() {
        w.add("pio", "platformio.ini", None);
    }
    if found("project.godot").is_some() {
        w.add("godot", "project.godot", None);
    }
    if found("Dockerfile").is_some() {
        w.add("docker", "Dockerfile", None);
    }
    for f in ["compose.yaml", "compose.yml", "docker-compose.yml"] {
        if found(f).is_some() {
            w.add("docker", f, None);
            w.add("docker-compose", f, None);
        }
    }
    if dir.join(".git").exists() {
        w.add("git", ".git", None);
    }
    w
}

pub fn open(env: &Env, dir: &Path) -> Result<Opened, String> {
    if !dir.is_dir() {
        return Err(format!("{} is not a folder", dir.display()));
    }
    let tools = health::tools(env)?;
    let mut files = Vec::new();
    let w = wants(dir, &mut files);
    let needs = w
        .list
        .into_iter()
        .filter_map(|(command, because, wanted)| {
            let tool = tools.iter().find(|t| t.command == command)?;
            let found = health::probe(env, tool);
            let status = match (&found.path, &wanted, &found.version) {
                (None, _, _) => "missing",
                (Some(_), Some(want), Some(have)) if !at_least(have, want) => "old",
                _ if found.broken.is_some() => "missing",
                _ => "ok",
            };
            Some(Need { command, name: tool.name.clone(), package: tool.package.clone(), set: tool.set.clone(), because, wanted, found: found.version, status })
        })
        .collect();
    Ok(Opened { path: dir.display().to_string(), files, needs, notes: w.notes })
}
