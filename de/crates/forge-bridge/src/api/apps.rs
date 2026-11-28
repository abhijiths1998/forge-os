//! Installed apps (.desktop files), their icons, launching them, and a
//! quick file search, for the launcher and the taskbar.

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
};

use flutter_rust_bridge::frb;

#[derive(Clone, Debug)]
pub struct DesktopApp {
    /// The desktop file id ("org.forgeos.terminal").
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

fn data_dirs() -> Vec<PathBuf> {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let mut dirs = vec![std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".local/share"))];
    let sys = std::env::var("XDG_DATA_DIRS").unwrap_or_else(|_| "/usr/local/share:/usr/share".into());
    dirs.extend(sys.split(':').filter(|s| !s.is_empty()).map(PathBuf::from));
    dirs.push(home.join(".local/share/flatpak/exports/share"));
    dirs.push(PathBuf::from("/var/lib/flatpak/exports/share"));
    dirs
}

/// Every app to show, by name. Hidden/NoDisplay ones and those for other
/// desktops are left out; the user's own files win over the system's.
pub fn desktop_apps(icon_theme: String) -> Vec<DesktopApp> {
    let mut seen: HashMap<String, DesktopApp> = HashMap::new();
    for dir in data_dirs() {
        let apps = dir.join("applications");
        let mut stack = vec![apps.clone()];
        while let Some(d) = stack.pop() {
            let Ok(rd) = std::fs::read_dir(&d) else { continue };
            for e in rd.flatten() {
                let p = e.path();
                if p.is_dir() {
                    stack.push(p);
                    continue;
                }
                if p.extension().and_then(|e| e.to_str()) != Some("desktop") {
                    continue;
                }
                let id = p.strip_prefix(&apps).unwrap_or(&p).to_string_lossy().replace('/', "-");
                let id = id.trim_end_matches(".desktop").to_string();
                if seen.contains_key(&id) {
                    continue;
                }
                if let Some(app) = parse(&p, &id) {
                    seen.insert(id, app);
                } else {
                    // A hidden entry still shadows the system's copy.
                    seen.insert(id.clone(), DesktopApp { id: String::new(), ..empty() });
                }
            }
        }
    }
    let icons = IconLookup::new(&icon_theme);
    let mut out: Vec<DesktopApp> = seen
        .into_values()
        .filter(|a| !a.id.is_empty())
        .map(|mut a| {
            a.icon_path = icons.find(&a.icon_path).unwrap_or_default();
            a
        })
        .collect();
    out.sort_by_key(|a| a.name.to_lowercase());
    out
}

fn empty() -> DesktopApp {
    DesktopApp {
        id: String::new(),
        name: String::new(),
        generic_name: String::new(),
        comment: String::new(),
        exec: String::new(),
        icon_path: String::new(),
        keywords: Vec::new(),
        categories: Vec::new(),
        terminal: false,
        wm_class: String::new(),
    }
}

fn parse(path: &Path, id: &str) -> Option<DesktopApp> {
    let text = std::fs::read_to_string(path).ok()?;
    let lang = std::env::var("LANG").unwrap_or_default();
    let lang = lang.split(['.', '@']).next().unwrap_or("");
    let short = lang.split('_').next().unwrap_or("");
    let mut in_entry = false;
    let mut kv: HashMap<String, String> = HashMap::new();
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            in_entry = line == "[Desktop Entry]";
            continue;
        }
        if !in_entry || line.starts_with('#') {
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            kv.insert(k.trim().to_string(), v.trim().to_string());
        }
    }
    let get = |k: &str| -> String {
        kv.get(&format!("{k}[{lang}]"))
            .or_else(|| kv.get(&format!("{k}[{short}]")))
            .or_else(|| kv.get(k))
            .cloned()
            .unwrap_or_default()
    };
    if kv.get("Type").map(String::as_str) != Some("Application") {
        return None;
    }
    if kv.get("NoDisplay").map(String::as_str) == Some("true") || kv.get("Hidden").map(String::as_str) == Some("true") {
        return None;
    }
    let desktops = |k: &str| kv.get(k).map(|v| v.split(';').any(|d| d.eq_ignore_ascii_case("forge"))).unwrap_or(false);
    if let Some(only) = kv.get("OnlyShowIn") {
        if !only.is_empty() && !desktops("OnlyShowIn") {
            return None;
        }
    }
    if desktops("NotShowIn") {
        return None;
    }
    if let Some(try_exec) = kv.get("TryExec") {
        if !try_exec.is_empty() && which(try_exec).is_none() {
            return None;
        }
    }
    let exec = strip_field_codes(kv.get("Exec")?);
    let list = |k: &str| get(k).split(';').filter(|s| !s.is_empty()).map(str::to_string).collect::<Vec<_>>();
    Some(DesktopApp {
        id: id.to_string(),
        name: get("Name"),
        generic_name: get("GenericName"),
        comment: get("Comment"),
        exec,
        // Resolved to a path once the whole list is known.
        icon_path: kv.get("Icon").cloned().unwrap_or_default(),
        keywords: list("Keywords"),
        categories: list("Categories"),
        terminal: kv.get("Terminal").map(String::as_str) == Some("true"),
        wm_class: kv.get("StartupWMClass").cloned().unwrap_or_default(),
    })
}

fn strip_field_codes(exec: &str) -> String {
    let mut out = String::new();
    let mut chars = exec.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '%' {
            match chars.next() {
                Some('%') => out.push('%'),
                _ => {}
            }
        } else {
            out.push(c);
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn which(cmd: &str) -> Option<PathBuf> {
    if cmd.contains('/') {
        return Path::new(cmd).exists().then(|| PathBuf::from(cmd));
    }
    std::env::var("PATH").ok()?.split(':').map(|d| Path::new(d).join(cmd)).find(|p| p.exists())
}

/// A small freedesktop icon theme lookup: the theme, its parents, hicolor,
/// then pixmaps. Prefers scalable, then the biggest raster up to 256.
struct IconLookup {
    dirs: Vec<PathBuf>,
}

impl IconLookup {
    fn new(theme: &str) -> Self {
        let mut themes = vec![theme.to_string()];
        let roots: Vec<PathBuf> = {
            let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
            let mut r = vec![home.join(".icons")];
            r.extend(data_dirs().into_iter().map(|d| d.join("icons")));
            r
        };
        // Follow Inherits= one level deep at a time.
        let mut i = 0;
        while i < themes.len() && i < 6 {
            for root in &roots {
                if let Ok(idx) = std::fs::read_to_string(root.join(&themes[i]).join("index.theme")) {
                    if let Some(line) = idx.lines().find(|l| l.starts_with("Inherits=")) {
                        for t in line["Inherits=".len()..].split(',') {
                            if !themes.iter().any(|x| x == t.trim()) {
                                themes.push(t.trim().to_string());
                            }
                        }
                    }
                    break;
                }
            }
            i += 1;
        }
        if !themes.iter().any(|t| t == "hicolor") {
            themes.push("hicolor".into());
        }
        let mut dirs = Vec::new();
        for t in &themes {
            for root in &roots {
                let base = root.join(t);
                if !base.is_dir() {
                    continue;
                }
                for size in ["scalable", "256x256", "128x128", "96x96", "64x64", "48x48", "32x32"] {
                    for sub in [base.join(size).join("apps"), base.join("apps").join(size.trim_end_matches(|c: char| !c.is_ascii_digit() && c != 'x'))] {
                        if sub.is_dir() {
                            dirs.push(sub);
                        }
                    }
                }
                // Papirus-style: <theme>/<size>/apps with sizes like 64x64.
                if let Ok(rd) = std::fs::read_dir(&base) {
                    let mut extra: Vec<PathBuf> = rd.flatten().map(|e| e.path().join("apps")).filter(|p| p.is_dir() && !dirs.contains(p)).collect();
                    extra.sort();
                    extra.reverse();
                    dirs.extend(extra);
                }
            }
        }
        for d in data_dirs() {
            dirs.push(d.join("pixmaps"));
        }
        IconLookup { dirs }
    }

    fn find(&self, name: &str) -> Option<String> {
        if name.is_empty() {
            return None;
        }
        if name.starts_with('/') {
            return Path::new(name).exists().then(|| name.to_string());
        }
        for d in &self.dirs {
            for ext in ["svg", "png", "xpm"] {
                let p = d.join(format!("{name}.{ext}"));
                if p.exists() && ext != "xpm" {
                    return Some(p.to_string_lossy().into_owned());
                }
            }
        }
        None
    }
}

/// An icon for a running window's app id when no .desktop matched.
pub fn icon_for(name: String, icon_theme: String) -> Option<String> {
    IconLookup::new(&icon_theme).find(&name)
}

/// Starts an app through the compositor (so it gets the session's
/// environment); terminal apps open in the configured terminal.
pub fn launch_app(app: DesktopApp, terminal: String) -> Result<(), String> {
    let command = if app.terminal { format!("{terminal} -e {}", app.exec) } else { app.exec };
    let command = format!("{command} >/dev/null 2>&1");
    forge_ipc::Client::connect(&forge_ipc::comp_socket(), "forge-shell")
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
/// (no hidden folders, at most `limit`, 6 levels deep).
pub fn search_files(query: String, limit: u32) -> Vec<FileHit> {
    let q = query.trim().to_lowercase();
    if q.len() < 2 {
        return Vec::new();
    }
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let mut out = Vec::new();
    let mut level = vec![home];
    for _depth in 0..6 {
        let mut next = Vec::new();
        for dir in level {
            let Ok(rd) = std::fs::read_dir(&dir) else { continue };
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                if name.starts_with('.') || name == "node_modules" || name == "target" {
                    continue;
                }
                let is_dir = e.file_type().map(|t| t.is_dir()).unwrap_or(false);
                if name.to_lowercase().contains(&q) {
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
    forge_ipc::Client::connect(&forge_ipc::comp_socket(), "forge-shell")
        .and_then(|mut c| c.request(forge_ipc::Request::Launch { command: format!("xdg-open '{p}' >/dev/null 2>&1") }))
        .map(|_| ())
        .map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn field_codes() {
        assert_eq!(strip_field_codes("firefox %u"), "firefox");
        assert_eq!(strip_field_codes("app --x=100%% %F"), "app --x=100%");
    }
    #[test]
    fn finds_apps() {
        let apps = desktop_apps("Papirus-Dark".into());
        assert!(!apps.is_empty());
    }
}
