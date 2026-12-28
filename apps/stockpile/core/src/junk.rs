//! Folders that can be made again. Junk only when its project proves it, and
//! never ticked while something uses it.
use std::collections::HashMap;
use std::fs;
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::env::Env;
use crate::fsx;
use crate::git::{self, Git};

#[derive(Clone, Debug, Serialize)]
pub struct Junk {
    pub path: String,
    /// "node_modules", "Cargo target", …
    pub kind: String,
    /// The file beside it that says how to make it again.
    pub proof: String,
    /// How to make it again.
    pub remake: String,
    pub size: u64,
    /// Newest access or change inside, and of the project around it.
    pub last_used: i64,
    pub project_changed: i64,
    pub idle_days: i64,
    pub used_by: Vec<String>,
    /// Ticked by default: reproducible, unused, idle long enough.
    pub suggested: bool,
    pub reason: String,
}

const CACHE_TAG: &str = "Signature: 8a477f597d28d172789f06886806bc55";

fn read_small(p: &Path) -> String {
    let (Some(dir), Some(name)) = (p.parent(), p.file_name()) else { return String::new() };
    let Ok(f) = fsx::open_beneath(dir, Path::new(name)) else { return String::new() };
    let mut s = String::new();
    let _ = f.take(1 << 20).read_to_string(&mut s);
    s
}

fn first_of(dir: &Path, names: &[&str]) -> Option<String> {
    names.iter().find(|n| fs::symlink_metadata(dir.join(n)).is_ok_and(|m| m.is_file())).map(|n| n.to_string())
}

/// What `dir` is, if its project proves it can be made again:
/// (kind, proof, how).
pub fn classify(dir: &Path) -> Option<(&'static str, String, String)> {
    let name = dir.file_name()?.to_str()?;
    let project = dir.parent()?;
    let tagged = || read_small(&dir.join("CACHEDIR.TAG")).starts_with(CACHE_TAG);
    let found = |kind, proof: String, how: &str| Some((kind, proof, how.to_owned()));
    let with = |kind, names: &[&str], how: &str| first_of(project, names).and_then(|p| found(kind, p, how));
    const GRADLE: &[&str] = &["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"];
    const PYTHON: &[&str] = &["pyproject.toml", "requirements.txt", "requirements-dev.txt", "Pipfile", "poetry.lock", "uv.lock", "setup.py"];
    let package_has = |dep: &str| read_small(&project.join("package.json")).contains(&format!("\"{dep}"));
    match name {
        "node_modules" => {
            let lock = first_of(project, &["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb"]);
            first_of(project, &["package.json"]).and_then(|p| match lock {
                Some(l) => found("node_modules", l, "install the packages again (npm install)"),
                None => found("node_modules", p, "install again; without a lock file the versions may differ"),
            })
        }
        "target" if tagged() || dir.join(".rustc_info.json").is_file() => with("Cargo build", &["Cargo.toml"], "cargo build"),
        "target" if dir.join("classes").is_dir() => with("Maven build", &["pom.xml"], "mvn package"),
        "build" if dir.join("CMakeCache.txt").is_file() => with("CMake build", &["CMakeLists.txt"], "configure and build again"),
        "build" if dir.join("meson-info").is_dir() => with("Meson build", &["meson.build"], "meson setup again"),
        "build" if project.join("pubspec.yaml").is_file() && (dir.join("linux").is_dir() || dir.join("app").is_dir() || dir.join("flutter_assets").is_dir() || dir.join("unit_test_assets").is_dir()) => {
            with("Flutter build", &["pubspec.yaml"], "flutter build")
        }
        "build" if dir.join("intermediates").is_dir() || dir.join("classes").is_dir() => with("Gradle build", GRADLE, "gradle build"),
        ".gradle" => with("Gradle cache", GRADLE, "made again by the next build"),
        ".dart_tool" => with("Dart tools", &["pubspec.yaml"], "flutter pub get"),
        ".next" if package_has("next") => with("Next.js build", &["package.json"], "next build"),
        ".nuxt" if package_has("nuxt") => with("Nuxt build", &["package.json"], "nuxt build"),
        ".svelte-kit" if package_has("@sveltejs/kit") => with("SvelteKit build", &["package.json"], "vite build"),
        ".zig-cache" | "zig-out" => with("Zig build", &["build.zig"], "zig build"),
        "__pycache__" => {
            // Only compiled files whose source is still there.
            let entries: Vec<_> = fs::read_dir(dir).ok()?.collect::<Result<_, _>>().ok()?;
            let all = !entries.is_empty()
                && entries.iter().all(|e| {
                    let n = e.file_name().to_string_lossy().into_owned();
                    let stem = n.split('.').next().unwrap_or("");
                    e.file_type().is_ok_and(|t| t.is_file())
                        && (n.ends_with(".pyc") || n.ends_with(".pyo"))
                        && project.join(format!("{stem}.py")).is_file()
                });
            if all { found("Python cache", "the .py files beside it".into(), "made again when run") } else { None }
        }
        ".venv" | "venv" if dir.join("pyvenv.cfg").is_file() => {
            with("Python environment", PYTHON, "make the environment again and install the list; hand-installed packages are not in it")
        }
        ".pytest_cache" | ".mypy_cache" | ".ruff_cache" | ".tox" if tagged() || name == ".tox" => {
            with("Python cache", &["pyproject.toml", "setup.py", "tox.ini", "requirements.txt"], "made again when run")
        }
        _ if tagged() => found("Cache", "CACHEDIR.TAG".into(), "it declares itself a cache"),
        _ => None,
    }
}

/// Why a folder that looks like junk must not be treated as junk after all.
pub fn refuses(env: &Env, dir: &Path, repo: Option<&Path>) -> Option<String> {
    let mut nested = false;
    let errors = fsx::walk(dir, &mut |p, _| {
        nested |= p.file_name().is_some_and(|n| n == ".git");
        !nested
    });
    if nested {
        return Some("it has a git repository inside".into());
    }
    if !errors.is_empty() {
        return Some("parts of it cannot be read".into());
    }
    let repo = repo?;
    let tracked = || -> Result<bool, String> {
        let git = Git::open(env, git::detect(repo).ok_or("not a repository")?)?;
        let rel = dir.strip_prefix(repo).map_err(|e| e.to_string())?;
        let rel = rel.to_str().ok_or("odd name")?;
        Ok(!git.must(&["--literal-pathspecs", "ls-files", "-z", "--", rel])?.stdout.is_empty())
    };
    match tracked() {
        Ok(false) => None,
        Ok(true) => Some("git keeps files in it".into()),
        Err(_) => Some("git could not say whether it keeps files in it".into()),
    }
}

/// A running program with its folder, program, or an open file inside `dir`.
pub fn processes_using(env: &Env, dir: &Path) -> Option<String> {
    let dir = fsx::resolve(dir);
    let needle = dir.as_os_str().as_encoded_bytes();
    let own = std::process::id().to_string();
    let entries = fs::read_dir(&env.proc_root).ok()?;
    for e in entries.flatten() {
        let pid = e.file_name().to_string_lossy().into_owned();
        if !pid.bytes().all(|b| b.is_ascii_digit()) || pid == own {
            continue;
        }
        let p = e.path();
        let name = || fs::read_to_string(p.join("comm")).map(|s| s.trim().to_owned()).unwrap_or_else(|_| pid.clone());
        let inside = |link: PathBuf| fs::read_link(link).is_ok_and(|t| t.starts_with(&dir));
        if inside(p.join("cwd")) || inside(p.join("exe")) {
            return Some(format!("{} is running from it", name()));
        }
        if fs::read_dir(p.join("fd")).is_ok_and(|fds| fds.flatten().any(|f| inside(f.path()))) {
            return Some(format!("{} has a file open in it", name()));
        }
        let cmd = fs::read(p.join("cmdline")).unwrap_or_default();
        let maps = fs::read(p.join("maps")).unwrap_or_default();
        let has = |hay: &[u8]| {
            hay.windows(needle.len() + 1).any(|w| &w[..needle.len()] == needle && matches!(w[needle.len()], b'/' | 0 | b'\n'))
        };
        if has(&cmd) || has(&maps) {
            return Some(format!("{} uses files in it", name()));
        }
    }
    None
}

/// A link found somewhere, and where it leads.
pub struct Link {
    pub at: PathBuf,
    pub to: PathBuf,
}

/// Paths a manifest names as dependencies on this computer.
pub fn path_dependencies(manifest: &Path) -> Vec<PathBuf> {
    let name = manifest.file_name().and_then(|n| n.to_str()).unwrap_or("");
    let dir = manifest.parent().unwrap_or(Path::new("/"));
    let text = read_small(manifest);
    let mut out = Vec::new();
    let mut add = |s: &str| {
        let s = s.trim().trim_matches(|c| c == '"' || c == '\'' || c == ',');
        if !s.is_empty() {
            out.push(fsx::resolve(&dir.join(s)));
        }
    };
    for line in text.lines() {
        match name {
            "package.json" => {
                for scheme in ["\"file:", "\"link:", "\"portal:"] {
                    for part in line.split(scheme).skip(1) {
                        add(part.split('"').next().unwrap_or(""));
                    }
                }
            }
            "Cargo.toml" => {
                for part in line.split("path").skip(1) {
                    if let Some(v) = part.trim_start().strip_prefix('=') {
                        add(v.trim_start().trim_start_matches('"').split('"').next().unwrap_or(""));
                    }
                }
            }
            "pubspec.yaml" | "pubspec_overrides.yaml" => {
                if let Some(v) = line.trim().strip_prefix("path:") {
                    add(v);
                }
            }
            "requirements.txt" | "requirements-dev.txt" => {
                if let Some(v) = line.trim().strip_prefix("-e ") {
                    add(v);
                }
            }
            _ => {}
        }
    }
    out
}

pub const MANIFESTS: &[&str] =
    &["package.json", "Cargo.toml", "pubspec.yaml", "pubspec_overrides.yaml", "requirements.txt", "requirements-dev.txt"];

/// The user's launchers and services, which may start something from a folder.
fn launchers(env: &Env) -> Vec<(PathBuf, String)> {
    let mut out = Vec::new();
    for dir in [env.config_home.join("systemd/user"), env.data_home.join("applications"), env.config_home.join("autostart")] {
        for e in fs::read_dir(dir).into_iter().flatten().flatten() {
            out.push((e.path(), read_small(&e.path())));
        }
    }
    out
}

/// Symlinks in the user's own bin folders.
pub fn home_links(env: &Env) -> Vec<Link> {
    let mut out = Vec::new();
    for dir in [env.home.join(".local/bin"), env.home.join("bin")] {
        for e in fs::read_dir(dir).into_iter().flatten().flatten() {
            if e.file_type().is_ok_and(|t| t.is_symlink()) {
                out.push(Link { at: e.path(), to: fsx::resolve(&e.path()) });
            }
        }
    }
    out
}

/// Who else uses `dir`.
pub fn users(env: &Env, dir: &Path, links: &[Link], dependencies: &[(PathBuf, PathBuf)]) -> Vec<String> {
    let real = fsx::resolve(dir);
    let mut out = Vec::new();
    for l in links {
        if fsx::is_within(&l.to, &real) && !fsx::is_within(&l.at, dir) {
            out.push(format!("{} links into it", l.at.display()));
        }
    }
    for (manifest, target) in dependencies {
        if fsx::is_within(target, &real) && !fsx::is_within(manifest, dir) {
            out.push(format!("{} depends on it", manifest.display()));
        }
    }
    if let Some(s) = real.to_str() {
        for (file, text) in launchers(env) {
            if text.contains(&format!("{s}/")) {
                out.push(format!("{} starts something from it", file.display()));
            }
        }
    }
    out.extend(processes_using(env, dir));
    out.truncate(4);
    out
}

/// Newest access or change of a file inside, and its size. Directory access
/// times are left out: looking at a folder moves them.
pub fn usage(dir: &Path, atime: bool) -> (u64, i64) {
    let mut size = 0;
    let mut newest = 0;
    let markers = ["CACHEDIR.TAG", "pyvenv.cfg", ".rustc_info.json"];
    fsx::walk(dir, &mut |p, m| {
        if m.is_file() {
            size += m.len().min(m.blocks() * 512 + 4096);
        }
        newest = newest.max(m.mtime());
        let marker = p.file_name().is_some_and(|n| markers.iter().any(|x| n == *x));
        if m.is_file() && atime && !marker {
            newest = newest.max(m.atime());
        }
        true
    });
    if newest == 0 {
        newest = fs::symlink_metadata(dir).map(|m| m.mtime()).unwrap_or(0);
    }
    (size, newest)
}

/// How this folder's drive records access.
pub fn atime_note(env: &Env, dir: &Path, seen: &mut HashMap<PathBuf, String>) -> (bool, &'static str) {
    let parent = dir.parent().unwrap_or(dir);
    let opts = seen.entry(parent.to_path_buf()).or_insert_with(|| fsx::mount_of(&env.proc_root, parent).options);
    let has = |o: &str| opts.split(',').any(|x| x == o);
    if has("noatime") {
        (false, "This drive does not record when files are read, so this is the last change.")
    } else if has("relatime") {
        (true, "This drive records reading at most once a day.")
    } else {
        (true, "")
    }
}

/// Fills in the suggestion and its reason.
pub fn judge(j: &mut Junk, days: i64, note: &str) {
    let newest = j.last_used.max(j.project_changed);
    j.idle_days = ((fsx::now() - newest) / 86_400).max(0);
    let ago = match j.idle_days {
        0 => "today".to_owned(),
        1 => "yesterday".to_owned(),
        n => format!("{n} days ago"),
    };
    j.suggested = j.used_by.is_empty() && j.idle_days >= days;
    let mut r = if let Some(u) = j.used_by.first() {
        format!("Keep: {u}.")
    } else if j.idle_days < days {
        let what = if j.project_changed > j.last_used { "Its project changed" } else { "Used" };
        format!("Keep: {what} {ago}.")
    } else {
        format!("Remove: not used since {ago}, and {} makes it again.", j.proof)
    };
    if !note.is_empty() {
        r.push(' ');
        r.push_str(note);
    }
    j.reason = r;
}
