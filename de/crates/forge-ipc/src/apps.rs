//! Installed apps (.desktop files) and icon theme lookup, shared by
//! forge-bridge (the shell's app list) and hearth-daemon (the app icon tiles),
//! so both show and hide the same apps.

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
};

/// One app to show.
#[derive(Clone, Debug, Default)]
pub struct App {
    /// The desktop file id ("org.forgeos.meniscus").
    pub id: String,
    pub name: String,
    pub generic_name: String,
    pub comment: String,
    /// The Exec line, field codes removed.
    pub exec: String,
    /// `Icon=` as written: a theme name, a path or "".
    pub icon: String,
    pub keywords: Vec<String>,
    pub categories: Vec<String>,
    pub terminal: bool,
    /// StartupWMClass, to match running windows to the app.
    pub wm_class: String,
}

/// `$XDG_DATA_HOME`, or `~/.local/share`.
pub fn data_home() -> PathBuf {
    std::env::var_os("XDG_DATA_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/share"))
}

/// Where hearth-daemon writes the app icon tiles (not an icon theme folder).
pub fn tiles_dir() -> PathBuf {
    data_home().join("forge/app-icons")
}

/// The data folders, the user's first.
pub fn data_dirs() -> Vec<PathBuf> {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let mut dirs = vec![data_home()];
    let sys = std::env::var("XDG_DATA_DIRS").unwrap_or_else(|_| "/usr/local/share:/usr/share".into());
    dirs.extend(sys.split(':').filter(|s| !s.is_empty()).map(PathBuf::from));
    dirs.push(home.join(".local/share/flatpak/exports/share"));
    dirs.push(PathBuf::from("/var/lib/flatpak/exports/share"));
    dirs
}

/// Every app to show, in no particular order. Hidden/NoDisplay ones and those
/// for other desktops are left out; the user's own files win over the
/// system's.
pub fn scan() -> Vec<App> {
    scan_in(&data_dirs())
}

/// `scan` over these data folders.
pub fn scan_in(dirs: &[PathBuf]) -> Vec<App> {
    let mut seen: HashMap<String, Option<App>> = HashMap::new();
    for dir in dirs {
        let apps = dir.join("applications");
        let mut stack = vec![apps.clone()];
        while let Some(d) = stack.pop() {
            let Ok(rd) = std::fs::read_dir(&d) else { continue };
            for e in rd.flatten() {
                let p = e.path();
                if p.is_dir() {
                    // Never round a linked folder: it may lead back here.
                    if !e.file_type().is_ok_and(|t| t.is_symlink()) {
                        stack.push(p);
                    }
                    continue;
                }
                if p.extension().and_then(|e| e.to_str()) != Some("desktop") {
                    continue;
                }
                let id = p.strip_prefix(&apps).unwrap_or(&p).to_string_lossy().replace('/', "-");
                let id = id.trim_end_matches(".desktop").to_string();
                // A hidden entry still shadows the system's copy.
                seen.entry(id).or_insert_with_key(|id| parse(&p, id));
            }
        }
    }
    let mut found: Vec<App> = seen.into_values().flatten().collect();
    // A leftover entry under an app's old id (a user's own copy) beside the
    // new one would show the app twice.
    let ids: std::collections::HashSet<String> = found.iter().map(|a| a.id.clone()).collect();
    found.retain(|a| {
        let now = crate::legacy::app_id(&a.id);
        now == a.id || !ids.contains(&now)
    });
    found
}

fn parse(path: &Path, id: &str) -> Option<App> {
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
    Some(App {
        id: id.to_string(),
        name: get("Name"),
        generic_name: get("GenericName"),
        comment: get("Comment"),
        exec,
        icon: kv.get("Icon").cloned().unwrap_or_default(),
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
pub struct IconLookup {
    dirs: Vec<PathBuf>,
}

impl IconLookup {
    pub fn new(theme: &str) -> Self {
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

    pub fn find(&self, name: &str) -> Option<String> {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_old_entry_beside_the_new_one_is_left_out() {
        let dir = std::env::temp_dir().join(format!("forge-apps-old-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("applications")).unwrap();
        let entry = |id: &str| std::fs::write(dir.join(format!("applications/{id}.desktop")), "[Desktop Entry]\nType=Application\nName=X\nExec=true\n").unwrap();
        entry("org.forgeos.files");
        let ids = || scan_in(std::slice::from_ref(&dir)).into_iter().map(|a| a.id).collect::<Vec<_>>();
        assert_eq!(ids(), ["org.forgeos.files"], "alone, it is the app");
        entry("org.forgeos.ingot");
        assert_eq!(ids(), ["org.forgeos.ingot"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn field_codes() {
        assert_eq!(strip_field_codes("firefox %u"), "firefox");
        assert_eq!(strip_field_codes("app --x=100%% %F"), "app --x=100%");
    }
}
