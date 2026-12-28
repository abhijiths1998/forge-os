//! Installed apps (.desktop files), their icons, launching them, and a
//! quick file search, for the launcher and the taskbar.

use std::path::PathBuf;

use flutter_rust_bridge::frb;
use forge_ipc::{
    Config,
    apps::{IconLookup, scan, tiles_dir},
};

#[derive(Clone, Debug)]
pub struct DesktopApp {
    /// The desktop file id ("org.forgeos.meniscus").
    pub id: String,
    pub name: String,
    pub generic_name: String,
    pub comment: String,
    /// The Exec line, field codes removed.
    pub exec: String,
    /// A file path for the icon, or "" if none was found.
    pub icon_path: String,
    pub keywords: Vec<String>,
    pub categories: Vec<String>,
    pub terminal: bool,
    /// StartupWMClass, to match running windows to the app.
    pub wm_class: String,
}

/// The tile hearth-daemon drew for this app, if one style for all apps is on.
fn tile(dir: &std::path::Path, id: &str) -> Option<String> {
    if id.is_empty() || id.starts_with('.') || id.contains('/') {
        return None;
    }
    let p = dir.join(format!("{id}.svg"));
    p.is_file().then(|| p.to_string_lossy().into_owned())
}

fn uniform() -> Option<PathBuf> {
    Config::load().0.appearance.uniform_icons.then(tiles_dir)
}

/// Every app to show, by name (see `forge_ipc::apps::scan`), each with its
/// tile or else its own icon.
pub fn desktop_apps(icon_theme: String) -> Vec<DesktopApp> {
    let icons = IconLookup::new(&icon_theme);
    let tiles = uniform();
    let mut out: Vec<DesktopApp> = scan()
        .into_iter()
        .map(|a| DesktopApp {
            icon_path: tiles.as_deref().and_then(|d| tile(d, &a.id)).or_else(|| icons.find(&a.icon))
                // An Icon= nothing has: perhaps one under the app's own id.
                .or_else(|| icons.find(&a.id))
                .unwrap_or_default(),
            id: a.id,
            name: a.name,
            generic_name: a.generic_name,
            comment: a.comment,
            exec: a.exec,
            keywords: a.keywords,
            categories: a.categories,
            terminal: a.terminal,
            wm_class: a.wm_class,
        })
        .collect();
    out.sort_by_key(|a| a.name.to_lowercase());
    out
}

/// An icon for a running window's app id when no .desktop matched.
pub fn icon_for(name: String, icon_theme: String) -> Option<String> {
    uniform().and_then(|d| tile(&d, &name)).or_else(|| IconLookup::new(&icon_theme).find(&name))
}

/// Starts an app through the compositor (so it gets the session's
/// environment); terminal apps open in the configured terminal.
pub fn launch_app(app: DesktopApp, terminal: String) -> Result<(), String> {
    let command = if app.terminal { format!("{terminal} -e {}", app.exec) } else { app.exec };
    let command = format!("{command} >/dev/null 2>&1");
    forge_ipc::Client::connect(&forge_ipc::comp_socket(), "hearth-shell")
        .and_then(|mut c| c.request(forge_ipc::Request::Launch { command }))
        .map(|_| ())
        .map_err(|e| e.to_string())
}

#[derive(Clone, Debug)]
pub struct FileHit {
    pub path: String,
    pub name: String,
    pub is_dir: bool,
}

/// Files and folders under home whose name contains `query`, nearest first
/// (no hidden folders, at most `limit`, 6 levels deep). Empty if a newer
/// search has begun (`cancel_text_search`).
pub fn search_files(seq: u64, query: String, limit: u32) -> Vec<FileHit> {
    let q = query.trim().to_lowercase();
    if q.len() < 2 {
        return Vec::new();
    }
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    walk(home, &q, limit, &|| crate::api::ask::TYPING.stale(seq))
}

/// The walk behind `search_files`, given up (with nothing) once `stale`.
fn walk(home: PathBuf, q: &str, limit: u32, stale: &dyn Fn() -> bool) -> Vec<FileHit> {
    let mut out = Vec::new();
    let mut level = vec![home];
    for _depth in 0..6 {
        let mut next = Vec::new();
        for dir in level {
            if stale() {
                return Vec::new();
            }
            let Ok(rd) = std::fs::read_dir(&dir) else { continue };
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                if name.starts_with('.') || name == "node_modules" || name == "target" {
                    continue;
                }
                let is_dir = e.file_type().map(|t| t.is_dir()).unwrap_or(false);
                if name.to_lowercase().contains(q) {
                    out.push(FileHit { path: e.path().to_string_lossy().into_owned(), name, is_dir });
                    if out.len() as u32 >= limit {
                        return out;
                    }
                }
                if is_dir {
                    next.push(e.path());
                }
            }
        }
        level = next;
    }
    out
}

/// Opens a file or folder with its default app.
#[frb(sync)]
pub fn open_path(path: String) -> Result<(), String> {
    let p = path.replace('\'', "'\\''");
    forge_ipc::Client::connect(&forge_ipc::comp_socket(), "hearth-shell")
        .and_then(|mut c| c.request(forge_ipc::Request::Launch { command: format!("xdg-open '{p}' >/dev/null 2>&1") }))
        .map(|_| ())
        .map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn finds_apps() {
        let apps = desktop_apps("Papirus-Dark".into());
        assert!(!apps.is_empty());
    }

    #[test]
    fn a_walk_that_is_out_of_date_stops() {
        let home = std::env::temp_dir().join(format!("walk-{}", std::process::id()));
        std::fs::create_dir_all(home.join("a/b")).unwrap();
        std::fs::write(home.join("a/b/needle"), "").unwrap();
        assert_eq!(walk(home.clone(), "needle", 8, &|| false).len(), 1);
        let asked = std::cell::Cell::new(0);
        let newer_after_one = || asked.replace(asked.get() + 1) > 0;
        assert!(walk(home.clone(), "needle", 8, &newer_after_one).is_empty());
        assert_eq!(asked.get(), 2, "it looked in no further folder");
        std::fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn a_tile_never_leaves_its_folder() {
        let dir = std::env::temp_dir();
        for id in ["", "..", ".hidden", "../x", "a/b"] {
            assert_eq!(tile(&dir, id), None, "{id}");
        }
    }
}
