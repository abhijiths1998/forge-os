//! What the assistant may read: only what the user allowed, and never what
//! forge-bridge's private.rs keeps from the launcher's Ask.

use std::{
    io::{Read, Write},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::{Component, Path, PathBuf},
    time::{Duration, Instant},
};

use serde::{Deserialize, Serialize};

use crate::private::{Filter, secret_text};

pub const MAX_READ: usize = 24 * 1024;

/// The user's yeses, kept in ~/.config/striker/assistant.json. Only the window
/// changes them: no tool can.
#[derive(Serialize, Deserialize, Default, Clone, Debug)]
pub struct Access {
    /// Folders (or single files) under home, as they resolve.
    pub folders: Vec<PathBuf>,
    #[serde(default)]
    pub calendar: bool,
    #[serde(default)]
    pub notes: bool,
    #[serde(default)]
    pub web: Web,
}

/// Where a search goes.
#[derive(Serialize, Deserialize, Default, Clone, Copy, PartialEq, Debug)]
#[serde(rename_all = "lowercase")]
pub enum Source {
    /// The SearXNG that comes with Forge OS.
    #[default]
    Builtin,
    /// The user's own SearXNG server.
    Server,
    Wikipedia,
    Brave,
}

/// Web search: off until the user turns it on.
#[derive(Serialize, Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Web {
    pub on: bool,
    pub source: Source,
    /// The user picked the source; before 2.1.1 every file named one.
    pub chosen: bool,
    /// The address of the user's server.
    pub server: String,
    /// Ask Wikipedia when the server fails.
    pub fallback: bool,
    /// The user doesn't want web search offered while it is off.
    pub no_offer: bool,
}

impl Web {
    /// Whether the built-in search may be running.
    pub fn builtin_wanted(&self) -> bool {
        self.on && self.source == Source::Builtin
    }
}

/// Brave's key lies beside the settings, readable by the user alone, and is
/// never in them: what the window is told is only that there is one.
fn key_file(settings: &Path) -> PathBuf {
    settings.with_file_name("brave.key")
}

pub fn key(settings: &Path) -> Option<String> {
    let key = std::fs::read_to_string(key_file(settings)).ok()?.trim().to_string();
    usable(&key).then_some(key)
}

/// What can go into one header line.
fn usable(key: &str) -> bool {
    (1..=200).contains(&key.len()) && key.bytes().all(|b| b.is_ascii_graphic() && b != b'"' && b != b'\\')
}

/// Keeps a key, or removes the kept one when `key` is empty.
pub fn save_key(settings: &Path, key: &str) -> Result<(), String> {
    let (file, key) = (key_file(settings), key.trim());
    if key.is_empty() {
        return match std::fs::remove_file(file) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(format!("I couldn't remove the key: {e}")),
            _ => Ok(()),
        };
    }
    if !usable(key) {
        return Err("That doesn't look like a key: it is one word of letters and figures.".into());
    }
    private_dir(&file).and_then(|()| write_private(&file, key.as_bytes())).map_err(|e| format!("I couldn't save the key: {e}"))
}

fn private_dir(file: &Path) -> std::io::Result<()> {
    match file.parent() {
        Some(dir) => std::fs::DirBuilder::new().recursive(true).mode(0o700).create(dir),
        None => Ok(()),
    }
}

impl Access {
    pub fn load(file: &Path) -> Self {
        let mut access: Self = std::fs::read_to_string(file).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
        // "server" with no address was only what stood there: never chosen.
        if !access.web.chosen && access.web.source == Source::Server && access.web.server.is_empty() {
            access.web.source = Source::Builtin;
        }
        access
    }

    pub fn save(&self, file: &Path) -> std::io::Result<()> {
        private_dir(file)?;
        write_private(file, serde_json::to_string_pretty(self)?.as_bytes())
    }

    pub fn allows(&self, real: &Path) -> bool {
        self.folders.iter().any(|f| real.starts_with(f))
    }
}

/// Atomically, readable by the user alone.
pub fn write_private(file: &Path, data: &[u8]) -> std::io::Result<()> {
    let tmp = file.with_extension("tmp");
    let _ = std::fs::remove_file(&tmp);
    std::fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&tmp)?.write_all(data)?;
    std::fs::rename(tmp, file)
}

/// The files of one home, past the private filter.
pub struct Files {
    home: PathBuf,
    filter: Filter,
}

/// "~/x", "x" or an absolute path, as home has it.
fn under(home: &Path, asked: &str) -> PathBuf {
    let asked = asked.trim();
    home.join(asked.strip_prefix("~/").unwrap_or(if asked == "~" { "" } else { asked }))
}

const NEVER: &str = "That is private, hidden or holds secrets, so it is never read.";

impl Files {
    pub fn new(home: &Path, skip: &[String]) -> Self {
        let home = home.canonicalize().unwrap_or_else(|_| home.to_path_buf());
        Files { filter: Filter::new(&home, skip), home }
    }

    pub fn show(&self, p: &Path) -> String {
        p.strip_prefix(&self.home).map_or_else(|_| p.display().to_string(), |r| if r.as_os_str().is_empty() { "~".into() } else { format!("~/{}", r.display()) })
    }

    /// The real file or folder under home that `asked` names.
    fn resolve(&self, asked: &str) -> Result<PathBuf, String> {
        let outside = || "Only files in the home folder can be read.".to_string();
        if asked.contains("://") {
            return Err(outside());
        }
        let full = under(&self.home, asked);
        if full.components().any(|c| c == Component::ParentDir) {
            return Err(outside());
        }
        let real = full.canonicalize().map_err(|_| "There is no such file or folder.".to_string())?;
        let inside = real.strip_prefix(&self.home).map_err(|_| outside())?;
        let hidden = |p: &Path| p.components().any(|c| matches!(c, Component::Normal(n) if n.to_string_lossy().starts_with('.')));
        if hidden(inside) || hidden(full.strip_prefix(&self.home).unwrap_or(Path::new(""))) {
            return Err(NEVER.into());
        }
        Ok(real)
    }

    /// A file that may be read once allowed, and what to ask to allow: its
    /// folder, or the file alone when it lies in home itself.
    pub fn file(&self, asked: &str) -> Result<(PathBuf, PathBuf), String> {
        let real = self.resolve(asked)?;
        if !real.is_file() {
            return Err("That is not a file.".into());
        }
        let given = under(&self.home, asked);
        let given = given.strip_prefix(&self.home).unwrap_or(&given);
        if !self.filter.allows(given) || !self.filter.allows(real.strip_prefix(&self.home).unwrap_or(&real)) {
            return Err(NEVER.into());
        }
        let parent = real.parent().filter(|p| *p != self.home).unwrap_or(&real).to_path_buf();
        Ok((real, parent))
    }

    /// A folder that may be allowed: under home, not home itself, not secret.
    pub fn folder(&self, asked: &str) -> Result<PathBuf, String> {
        let real = self.resolve(asked)?;
        if !real.is_dir() || real == self.home {
            return Err("Name a folder inside the home folder, such as ~/Documents.".into());
        }
        // What lies in it is filtered again, name by name, when it is read.
        crate::paths::openable(&self.home, &real.to_string_lossy()).map_err(|_| NEVER.to_string())
    }

    /// The text of a file (its start, if it is long) and whether it was cut.
    /// Lines that hold keys or tokens are left out.
    pub fn text(real: &Path) -> Result<(String, bool), String> {
        let mut bytes = Vec::new();
        std::fs::File::open(real).and_then(|f| f.take(MAX_READ as u64 + 1).read_to_end(&mut bytes)).map_err(|e| e.to_string())?;
        let cut = bytes.len() > MAX_READ;
        bytes.truncate(MAX_READ);
        if bytes.contains(&0) {
            return Err("It isn't a text file, so I can't read it.".into());
        }
        let text = String::from_utf8_lossy(&bytes);
        Ok((text.lines().map(|l| if secret_text(l) { "[a line with a key or token, left out]" } else { l }).collect::<Vec<_>>().join("\n"), cut))
    }

    /// Up to 30 matches in these folders, as lines to show.
    pub fn find(&self, folders: &[PathBuf], query: &str, inside: bool, stop: &dyn Fn() -> bool) -> Vec<String> {
        let wanted = query.to_lowercase();
        let words: Vec<&str> = wanted.split_whitespace().collect();
        let mut queue: std::collections::VecDeque<(PathBuf, u32)> = folders.iter().map(|f| (f.clone(), 0)).collect();
        let (mut out, mut seen, end) = (Vec::new(), 0, Instant::now() + Duration::from_secs(5));
        while let Some((path, depth)) = queue.pop_front() {
            if out.len() >= 30 || seen > 20_000 || Instant::now() > end || stop() {
                break;
            }
            seen += 1;
            let Ok(meta) = std::fs::symlink_metadata(&path) else { continue };
            let name = path.file_name().map(|n| n.to_string_lossy().to_lowercase()).unwrap_or_default();
            if meta.is_dir() {
                if depth < 8 && (depth == 0 || !name.starts_with('.') && name != "node_modules") {
                    queue.extend(std::fs::read_dir(&path).into_iter().flatten().flatten().map(|e| (e.path(), depth + 1)));
                }
                continue;
            }
            let Ok(relative) = path.strip_prefix(&self.home) else { continue };
            if !meta.is_file() || (!inside && !words.iter().all(|w| name.contains(w))) || !self.filter.allows(relative) {
                continue;
            }
            if !inside {
                out.push(self.show(&path));
            } else if meta.len() <= 512 * 1024
                && let Ok(text) = std::fs::read_to_string(&path)
                && let Some((n, line)) = text.lines().enumerate().find(|(_, l)| l.to_lowercase().contains(&wanted) && !secret_text(l))
            {
                out.push(format!("{}:{}: {}", self.show(&path), n + 1, line.trim().chars().take(160).collect::<String>()));
            }
        }
        out
    }
}
