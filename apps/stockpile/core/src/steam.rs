//! Steam libraries: found, listed, and their local saves picked out.
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::fsx;

#[derive(Clone, Debug, Serialize)]
pub struct Game {
    pub appid: String,
    pub name: String,
    pub size: u64,
    /// Steam Cloud has synced something for it. Not proof that everything is
    /// there, or up to date.
    pub cloud: bool,
    /// Folders that look like saves on this computer only.
    pub saves: Vec<String>,
    pub save_size: u64,
}

#[derive(Clone, Debug, Serialize)]
pub struct Library {
    pub path: String,
    /// A whole Steam installation, not just a library folder on a drive.
    pub install: bool,
    pub size: u64,
    pub games: Vec<Game>,
    /// What "leave the games out" leaves out, and takes back.
    pub excludes: Vec<String>,
    pub keeps: Vec<String>,
    pub saves: Vec<String>,
    pub save_size: u64,
}

fn steamapps(dir: &Path) -> Option<PathBuf> {
    ["steamapps", "SteamApps"].iter().map(|n| dir.join(n)).find(|p| fs::symlink_metadata(p).is_ok_and(|m| m.is_dir()))
}

fn manifests(apps: &Path) -> Vec<PathBuf> {
    fs::read_dir(apps)
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("appmanifest_") && p.extension().is_some_and(|e| e == "acf")))
        .collect()
}

pub fn is_library(dir: &Path) -> bool {
    steamapps(dir).is_some_and(|a| a.join("common").is_dir() || a.join("compatdata").is_dir() || !manifests(&a).is_empty())
}

/// The value of a top-level "key" "value" line.
fn value(text: &str, key: &str) -> Option<String> {
    let want = format!("\"{key}\"");
    text.lines().find_map(|l| l.trim().strip_prefix(&want).map(|v| v.trim().trim_matches('"').to_owned()))
}

fn files_in(dir: &Path) -> u64 {
    let mut n = 0;
    let errors = fsx::walk(dir, &mut |_, m| {
        n += u64::from(m.is_file());
        true
    });
    // What cannot be read may be a save.
    n + errors.len() as u64
}

/// Where Windows games under Proton keep saves, inside a game's prefix.
const PREFIX_SAVES: &[&str] = &["Documents", "Saved Games", "AppData/Roaming", "AppData/Local", "AppData/LocalLow"];

/// The folders in a prefix that have something in them besides what every
/// prefix is born with.
fn prefix_saves(prefix: &Path) -> Vec<PathBuf> {
    let user = prefix.join("pfx/drive_c/users/steamuser");
    let born = ["Microsoft", "Temp", "CrashDumps", "CrashReportClient", "D3DSCache", "NVIDIA Corporation"];
    let mut out = Vec::new();
    for sub in PREFIX_SAVES {
        let dir = user.join(sub);
        let entries = match fs::read_dir(&dir) {
            Ok(d) => d,
            Err(e) => {
                if e.kind() != std::io::ErrorKind::NotFound {
                    out.push(dir);
                }
                continue;
            }
        };
        for e in entries.flatten() {
            let p = e.path();
            let Ok(m) = fs::symlink_metadata(&p) else {
                out.push(p);
                continue;
            };
            let name = e.file_name().to_string_lossy().into_owned();
            if born.contains(&name.as_str()) || name == "desktop.ini" {
                continue;
            }
            if m.is_file() || (m.is_dir() && files_in(&p) > 0) {
                out.push(p);
            }
        }
    }
    out
}

/// Folders inside a game's own files that look like its saves.
fn game_saves(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let base = dir.components().count();
    fsx::walk(dir, &mut |p, m| {
        let depth = p.components().count() - base;
        let name = p.file_name().map(|n| n.to_string_lossy().to_lowercase()).unwrap_or_default();
        if m.is_dir() && matches!(name.as_str(), "save" | "saves" | "saved" | "savegames" | "savedata" | "save games" | "profiles") {
            if files_in(p) > 0 {
                out.push(p.to_path_buf());
            }
            return false;
        }
        depth < 4
    });
    out
}

fn numbered(dir: &Path) -> Vec<(String, PathBuf)> {
    fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
        .map(|e| (e.file_name().to_string_lossy().into_owned(), e.path()))
        .filter(|(n, _)| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
        .collect()
}

pub fn read(dir: &Path) -> Library {
    let apps = steamapps(dir).unwrap_or_else(|| dir.join("steamapps"));
    let install = dir.join("userdata").is_dir() || dir.join("steam.sh").is_file() || dir.join("config/libraryfolders.vdf").is_file();
    let mut games: Vec<Game> = Vec::new();
    let mut install_dirs: Vec<(usize, String)> = Vec::new();
    let mut keeps: Vec<PathBuf> = Vec::new();
    for m in manifests(&apps) {
        let mut text = String::new();
        if let Ok(f) = fsx::open_beneath(&apps, Path::new(m.file_name().unwrap_or_default())) {
            let _ = f.take(1 << 20).read_to_string(&mut text);
        }
        let Some(appid) = value(&text, "appid") else { continue };
        install_dirs.push((games.len(), value(&text, "installdir").unwrap_or_default()));
        games.push(Game {
            name: value(&text, "name").unwrap_or_else(|| format!("App {appid}")),
            size: value(&text, "SizeOnDisk").and_then(|s| s.parse().ok()).unwrap_or(0),
            appid,
            cloud: false,
            saves: vec![],
            save_size: 0,
        });
        keeps.push(m);
    }
    let game = |games: &mut Vec<Game>, id: &str| -> usize {
        games.iter().position(|g| g.appid == id).unwrap_or_else(|| {
            games.push(Game { appid: id.into(), name: format!("App {id} (not installed here)"), size: 0, cloud: false, saves: vec![], save_size: 0 });
            games.len() - 1
        })
    };
    let add = |games: &mut Vec<Game>, i: usize, p: PathBuf| {
        games[i].save_size += if p.is_dir() { fsx::tree_size(&p) } else { p.metadata().map(|m| m.len()).unwrap_or(0) };
        games[i].saves.push(fsx::key(&p));
    };
    for (id, prefix) in numbered(&apps.join("compatdata")) {
        let found = prefix_saves(&prefix);
        if id == "0" || found.is_empty() {
            continue;
        }
        let i = game(&mut games, &id);
        for p in found {
            add(&mut games, i, p);
        }
    }
    for (i, installdir) in install_dirs {
        if !installdir.is_empty() && fsx::is_plain_relative(Path::new(&installdir)) {
            for p in game_saves(&apps.join("common").join(&installdir)) {
                add(&mut games, i, p);
            }
        }
    }
    for (_, user) in numbered(&dir.join("userdata")) {
        for (id, data) in numbered(&user) {
            // 7, 760 and friends are Steam's own.
            if ["0", "7", "760"].contains(&id.as_str()) || files_in(&data) == 0 {
                continue;
            }
            let i = game(&mut games, &id);
            games[i].cloud |= data.join("remotecache.vdf").is_file();
            add(&mut games, i, data);
        }
    }
    games.sort_by(|a, b| b.save_size.cmp(&a.save_size).then(a.name.cmp(&b.name)));
    let mut excludes = Vec::new();
    if install {
        excludes.push(dir.to_path_buf());
        // Settings and screenshots are not games.
        if dir.join("userdata").is_dir() {
            keeps.push(dir.join("userdata"));
        }
    } else {
        excludes.push(apps.clone());
    }
    let saves: Vec<String> = games.iter().flat_map(|g| g.saves.iter().cloned()).collect();
    Library {
        path: fsx::key(dir),
        install,
        size: fsx::tree_size(if install { dir } else { &apps }),
        save_size: games.iter().map(|g| g.save_size).sum(),
        excludes: excludes.iter().map(|p| fsx::key(p)).collect(),
        keeps: keeps.iter().map(|p| fsx::key(p)).collect(),
        saves,
        games,
    }
}

/// Libraries in or just under a folder (a backup drive, say).
pub fn find_shallow(dir: &Path, depth: usize) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let base = dir.components().count();
    if is_library(dir) {
        return vec![dir.to_path_buf()];
    }
    fsx::walk(dir, &mut |p, m| {
        if !m.is_dir() || p.file_name().is_some_and(|n| n == "Stockpile") {
            return false;
        }
        if is_library(p) {
            out.push(p.to_path_buf());
            return false;
        }
        p.components().count() - base < depth
    });
    out
}
