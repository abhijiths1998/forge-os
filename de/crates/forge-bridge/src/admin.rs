//! What Temper's Permissions page shows: the broker's records put next to the
//! installed apps, saying only what really holds.
//!
//! An app is *contained* when starting it really puts it in a box: its menu
//! entry goes through `touchstone run`, it is a downloaded file the launcher
//! knows, or it is a Flatpak. Everything else runs as the person, whatever a
//! record says.

use std::{
    collections::{BTreeMap, HashMap, HashSet},
    path::{Path, PathBuf},
    sync::Mutex,
    time::SystemTime,
};

use forge_ipc::apps::App;
use touchstone::{
    Paths,
    ipc::AppState,
    launcher,
    store::Record,
    types::{AppId, Folder, Kind, Permission, Setting},
};

#[derive(Clone, Debug, PartialEq)]
pub struct Row {
    pub id: AppId,
    pub name: String,
    pub source: Source,
    pub full: bool,
    pub flatpak: bool,
    /// Whether it can be moved between contained and full access.
    pub movable: bool,
    /// Moving it to full access takes the password (as the broker decides).
    pub needs_password: bool,
    pub running: bool,
    pub network: bool,
    pub record: Record,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    Package,
    Downloaded,
    DownloadedFile,
    Website,
    Flatpak,
    /// A program seen using something; there is no menu entry for it.
    Program,
    Unknown,
}

/// What `touchstone run` would be asked to start, if `exec` is such a line,
/// and whether it insists on a box.
fn boxed_target(exec: &str) -> Option<(bool, String)> {
    let argv = launcher::exec_argv(exec);
    let program = Path::new(argv.first()?).file_name()?;
    if program != "touchstone" || argv.get(1)? != "run" {
        return None;
    }
    let forced = argv.get(2).is_some_and(|a| a == "--contained");
    let target = argv.get(2 + usize::from(forced)).map(|a| a.to_string_lossy())?;
    Some((forced, target.into_owned()))
}

/// A file's id is its contents' hash: not worth working out twice.
fn resolve(paths: &Paths, target: &str) -> Option<launcher::App> {
    type Key = (PathBuf, u64, Option<SystemTime>);
    static FILES: Mutex<Option<HashMap<Key, launcher::App>>> = Mutex::new(None);
    if !target.contains('/') {
        return launcher::resolve(paths, target, &[]).ok();
    }
    let meta = std::fs::metadata(target).ok()?;
    let key = (PathBuf::from(target), meta.len(), meta.modified().ok());
    let mut files = FILES.lock().unwrap_or_else(|e| e.into_inner());
    let files = files.get_or_insert_default();
    if let Some(app) = files.get(&key) {
        return Some(app.clone());
    }
    let app = launcher::resolve(paths, target, &[]).ok()?;
    files.insert(key, app.clone());
    Some(app)
}

/// What the broker will give a box at its next start.
fn internet(record: &Record, downloaded: bool) -> bool {
    match record.grants.get(&Permission::Network) {
        Some(Setting::Never) => false,
        Some(Setting::Always) => true,
        _ => !(downloaded || record.downloaded),
    }
}

/// Every app there is to show, by name.
pub fn rows(paths: &Paths, entries: &[App], records: &[AppState]) -> Vec<Row> {
    let records: BTreeMap<&AppId, &AppState> = records.iter().map(|s| (&s.app, s)).collect();
    let mut seen = HashSet::new();
    let mut rows = Vec::new();
    for entry in entries {
        let target = boxed_target(&entry.exec);
        let found = resolve(paths, target.as_ref().map_or(entry.id.as_str(), |t| t.1.as_str()));
        let Some(id) = found.as_ref().map(|a| a.id.clone()).or_else(|| AppId::from_desktop(&entry.id)) else { continue };
        if !seen.insert(id.clone()) {
            continue;
        }
        let state = records.get(&id);
        let record = state.map(|s| s.record.clone()).unwrap_or_default();
        let flatpak = found.as_ref().is_some_and(|a| a.flatpak);
        let downloaded = found.as_ref().is_some_and(|a| a.downloaded);
        let by_default = found.as_ref().is_some_and(|a| a.contained_by_default);
        let forced = target.as_ref().is_some_and(|t| t.0);
        let full = match (&target, flatpak) {
            (_, true) => false,
            (Some(_), _) => !forced && record.kind.map_or(!by_default, |k| k == Kind::Full),
            (None, _) => true,
        };
        let source = if flatpak {
            Source::Flatpak
        } else if id.as_str().starts_with("file.") {
            Source::DownloadedFile
        } else {
            match (downloaded, by_default) {
                (true, true) => Source::Downloaded,
                (false, true) => Source::Website,
                (false, false) => Source::Package,
                (true, false) => Source::Unknown,
            }
        };
        rows.push(Row {
            network: internet(&record, downloaded),
            needs_password: state.is_none() || record.downloaded,
            movable: target.is_some() && !forced && !flatpak,
            running: state.is_some_and(|s| s.running),
            name: entry.name.clone(),
            id,
            source,
            full,
            flatpak,
            record,
        });
    }
    // What the broker knows and the menu doesn't: files opened directly,
    // Flatpaks asked about, programs seen using something.
    for (id, state) in records {
        if seen.contains(id) {
            continue;
        }
        let record = state.record.clone();
        let program = id.as_str().starts_with("local.program.");
        let file = id.as_str().starts_with("file.");
        // Launching writes the name down; a Flatpak isn't launched by us.
        let flatpak = record.name.is_empty() && !program && !file && !record.downloaded && record.kind.is_none();
        rows.push(Row {
            id: id.clone(),
            name: if record.name.is_empty() { id.to_string() } else { record.name.clone() },
            source: if program {
                Source::Program
            } else if file {
                Source::DownloadedFile
            } else if flatpak {
                Source::Flatpak
            } else {
                Source::Unknown
            },
            full: program || record.kind == Some(Kind::Full),
            flatpak,
            movable: file,
            needs_password: record.downloaded,
            running: state.running,
            network: internet(&record, file),
            record,
        });
    }
    rows.sort_by_cached_key(|r| (r.name.to_lowercase(), r.id.clone()));
    rows
}

/// The folders this app has been given.
pub fn folders(record: &Record) -> Vec<Folder> {
    Folder::ALL.into_iter().filter(|f| record.grants.get(&Permission::Files(*f)) == Some(&Setting::Always)).collect()
}

#[cfg(test)]
mod tests;
