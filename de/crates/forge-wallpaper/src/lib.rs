//! Forge's wallpaper engine, shared by hearth-daemon (Hearth) and hearthctl
//! (which runs it itself when there's no daemon, as in the Hyprland session).
//!
//! - The library: the Forge wallpapers (/usr/share/wallpapers/Forge*, one
//!   item each, the id being the folder's name), ~/Pictures/Wallpapers,
//!   ~/.local/share/forge/wallpapers and the folders in
//!   ~/.config/forge/wallpapers.toml (two levels deep). Scanned when asked:
//!   a folder listing is cheaper than keeping watches.
//! - Setting: ~/.local/state/forge/wallpaper is written (atomically), then the
//!   picture is shown: hearth-comp over forge.sock in Hearth, else
//!   forge-wallpaper (awww) with a transition.
//! - Colour from the wallpaper: when theme.json has "accentFromWallpaper",
//!   the palette (forge-palette) sets "accent", "tintHue" and the read-only
//!   "wallpaperPalette" (and "dark", with "followWallpaperBrightness"); the
//!   rest of theme.json is kept as it was. hearth-daemon (Hearth) or forged
//!   (Hyprland) then runs forge-theme-sync, as for any theme change.
//! - Thumbnails: 512 px PNGs in ~/.cache/forge/wallpapers/, made on request.

pub mod live;
pub mod rotation;
pub mod sources;

use std::path::{Path, PathBuf};

use forge_ipc::{WallpaperInfo, WallpaperItem, WallpaperPalette};
use serde::{Deserialize, Serialize};
use serde_json::Value;

const IMAGES: [&str; 4] = ["png", "jpg", "jpeg", "webp"];

pub(crate) fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default()
}

fn xdg(var: &str, fallback: &str) -> PathBuf {
    std::env::var_os(var).map(PathBuf::from).unwrap_or_else(|| home().join(fallback))
}

pub fn state_file() -> PathBuf {
    xdg("XDG_STATE_HOME", ".local/state").join("forge/wallpaper")
}

pub fn theme_file() -> PathBuf {
    xdg("XDG_CONFIG_HOME", ".config").join("forge/theme.json")
}

use forge_ipc::wallpapers::{declared, dynamic_folder, dynamic_picture, for_mode, is_paired, system_dir, twin};

/// ~/.config/forge/wallpapers.toml.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
#[serde(default)]
pub struct Settings {
    /// More folders to show (besides ~/Pictures/Wallpapers and downloads).
    pub folders: Vec<String>,
    pub favourites: Vec<String>,
    /// Online sources' API keys (yours; this file is kept at mode 600).
    pub keys: Keys,
    /// Wallhaven beyond SFW: only with your own key, and only if you say so.
    pub wallhaven_nsfw: bool,
    /// The most the downloads folder may hold, in MB.
    pub download_cap_mb: u64,
    pub rotation: rotation::Rotation,
    pub times: rotation::Times,
    pub live: live::Live,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            folders: vec![],
            favourites: vec![],
            keys: Keys::default(),
            wallhaven_nsfw: false,
            download_cap_mb: 2048,
            rotation: rotation::Rotation::default(),
            times: rotation::Times::default(),
            live: live::Live::default(),
        }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone, Default, PartialEq)]
#[serde(default)]
pub struct Keys {
    pub wallhaven: Option<String>,
    pub nasa: Option<String>,
    pub unsplash: Option<String>,
    pub pexels: Option<String>,
}

impl Settings {
    pub fn path() -> PathBuf {
        xdg("XDG_CONFIG_HOME", ".config").join("forge/wallpapers.toml")
    }

    pub fn load() -> Settings {
        std::fs::read_to_string(Self::path()).ok().and_then(|t| toml::from_str(&t).ok()).unwrap_or_default()
    }

    /// Writes the file, keeping what is in it that this version doesn't know
    /// (a newer Forge's keys, or your own). A file that can't be read as
    /// settings is left alone: saving over it would lose all of it.
    pub fn save(&self) -> Result<(), String> {
        let mut new = toml::Table::try_from(self).map_err(|e| e.to_string())?;
        match std::fs::read_to_string(Self::path()) {
            Ok(text) => {
                let bad = |e: toml::de::Error| format!("{}: not saved, put it right first: {}", Self::path().display(), e.message());
                let had: toml::Table = toml::from_str(&text).map_err(bad)?;
                let read: Settings = toml::from_str(&text).map_err(bad)?;
                let known = toml::Table::try_from(&read).map_err(|e| e.to_string())?;
                keep_unknown(&mut new, &had, &known);
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(format!("{}: {e}", Self::path().display())),
        }
        let text = format!("# Forge's wallpapers (hearthctl wallpaper, Patina).\n{}", toml::to_string(&new).map_err(|e| e.to_string())?);
        write_atomic(&Self::path(), text.as_bytes())?;
        // API keys are in here: for the user only.
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(Self::path(), std::fs::Permissions::from_mode(0o600)).map_err(|e| e.to_string())
    }
}

/// Copies into `new` what `had` holds that `known` (`had`, read and written
/// back) does not: the keys nothing here understands. A known key that is now
/// unset stays unset.
fn keep_unknown(new: &mut toml::Table, had: &toml::Table, known: &toml::Table) {
    for (key, value) in had {
        match (known.get(key), value) {
            (None, _) => {
                new.entry(key.clone()).or_insert_with(|| value.clone());
            }
            (Some(toml::Value::Table(known)), toml::Value::Table(had)) => {
                if let Some(toml::Value::Table(new)) = new.get_mut(key) {
                    keep_unknown(new, had, known);
                }
            }
            _ => {}
        }
    }
}

pub(crate) fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    std::fs::write(&tmp, bytes).map_err(|e| format!("{}: {e}", tmp.display()))?;
    std::fs::rename(&tmp, path).map_err(|e| format!("{}: {e}", path.display()))
}

fn is_image(p: &Path) -> bool {
    p.extension().and_then(|e| e.to_str()).is_some_and(|e| IMAGES.contains(&e.to_ascii_lowercase().as_str()))
}

/// Images in `dir`, two levels deep, by name.
fn images_in(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let Ok(entries) = std::fs::read_dir(dir) else { return out };
    for e in entries.flatten() {
        let p = e.path();
        if p.is_dir() {
            if let Ok(inner) = std::fs::read_dir(&p) {
                out.extend(inner.flatten().map(|e| e.path()).filter(|p| p.is_file() && is_image(p)));
            }
        } else if is_image(&p) {
            out.push(p);
        }
    }
    out.sort();
    out
}

/// The mode on screen: theme.json's, unless forge.toml takes over.
fn theme_dark() -> bool {
    let appearance = forge_ipc::Config::load().0.appearance;
    if !appearance.follow_forge_theme {
        return appearance.dark;
    }
    read_theme().get("dark").and_then(Value::as_bool).unwrap_or(true)
}

/// A Forge wallpaper's picture: the dark or light set to match the theme,
/// the largest size in it (files are named WxH). A dynamic one has a picture
/// for each time of day instead.
pub fn cast_picture(dir: &Path, dark: bool) -> Option<PathBuf> {
    if let Some(now) = dynamic_picture(dir, rotation::local_hour()) {
        return Some(now);
    }
    let sets = if dark { ["contents/images_dark", "contents/images", ""] } else { ["contents/images", "contents/images_dark", ""] };
    for set in sets {
        let folder = dir.join(set);
        let mut files: Vec<PathBuf> = std::fs::read_dir(&folder).ok()?.flatten().map(|e| e.path()).filter(|p| p.is_file() && is_image(p)).collect();
        let area = |p: &PathBuf| {
            let stem = p.file_stem().and_then(|s| s.to_str()).unwrap_or("");
            stem.split_once('x').and_then(|(w, h)| Some(w.parse::<u64>().ok()? * h.parse::<u64>().ok()?)).unwrap_or(0)
        };
        files.sort_by_key(area);
        if let Some(best) = files.pop() {
            return Some(best);
        }
    }
    None
}

/// The library: the Forge wallpapers, then each folder's pictures.
pub fn list(folder: Option<&Path>) -> Vec<WallpaperItem> {
    let settings = Settings::load();
    let fav = |p: &Path| settings.favourites.iter().any(|f| Path::new(f) == p);
    let mut out = Vec::new();
    let dark = theme_dark();
    if folder.is_none() {
        if let Ok(entries) = std::fs::read_dir(system_dir()) {
            let mut dirs: Vec<PathBuf> = entries.flatten().map(|e| e.path()).filter(|p| {
                p.is_dir() && p.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with("Forge"))
            }).collect();
            dirs.sort();
            let shown = current();
            for d in dirs {
                // A dynamic wallpaper on screen stays "the current one"
                // though the time has moved on.
                let showing = shown.clone().filter(|p| dynamic_folder(p).as_deref() == Some(d.as_path()));
                let Some(pic) = showing.or_else(|| cast_picture(&d, dark)) else { continue };
                out.push(item(&pic, &d.file_name().unwrap().to_string_lossy(), &system_dir(), true, fav(&pic)));
            }
        }
    }
    let folders: Vec<PathBuf> = match folder {
        Some(f) => vec![f.to_path_buf()],
        None => {
            let mut v = vec![home().join("Pictures/Wallpapers"), downloads_dir()];
            v.extend(settings.folders.iter().map(PathBuf::from));
            v
        }
    };
    for dir in folders {
        for pic in images_in(&dir) {
            let name = pic.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
            out.push(item(&pic, &name, &dir, false, fav(&pic)));
        }
    }
    out
}

fn item(path: &Path, name: &str, folder: &Path, cast: bool, favourite: bool) -> WallpaperItem {
    let thumb = thumbnail_path(path).filter(|t| t.is_file()).map(|t| t.display().to_string());
    WallpaperItem { path: path.display().to_string(), name: name.into(), folder: folder.display().to_string(), cast, favourite, thumbnail: thumb }
}

/// A file, or a Forge wallpaper's id ("ForgeGlass").
pub fn resolve(target: &str) -> Result<PathBuf, String> {
    let p = Path::new(target);
    if p.is_file() {
        return std::fs::canonicalize(p).map_err(|e| e.to_string());
    }
    let dir = system_dir().join(target);
    if dir.is_dir() {
        return cast_picture(&dir, theme_dark()).ok_or(format!("{target} has no pictures"));
    }
    Err(format!("{target}: no such file or Forge wallpaper (hearthctl wallpaper list)"))
}

pub fn current() -> Option<PathBuf> {
    let p = PathBuf::from(std::fs::read_to_string(state_file()).ok()?.trim());
    p.is_file().then_some(p)
}

/// What setting a wallpaper did.
#[derive(Debug, Clone)]
pub struct Outcome {
    pub path: PathBuf,
    pub palette: Option<WallpaperPalette>,
    /// theme.json was changed (accent from the wallpaper).
    pub theme_changed: bool,
}

/// Shows `target` and remembers it; the accent follows if theme.json says so.
pub fn set(target: &str) -> Result<Outcome, String> {
    // Of a light and dark pair, the one for the mode the user is in.
    let path = for_mode(&resolve(target)?, theme_dark());
    write_atomic(&state_file(), format!("{}\n", path.display()).as_bytes())?;
    show(&path)?;
    let (palette, theme_changed) = follow_wallpaper(&path)?;
    Ok(Outcome { path, palette, theme_changed })
}

/// The picture `delta` places on from the current one in the library (all
/// of it, or the favourites if there are any marked).
pub fn step(delta: i32) -> Result<Outcome, String> {
    let all = list(None);
    let favs: Vec<&WallpaperItem> = all.iter().filter(|i| i.favourite).collect();
    let pool: Vec<&WallpaperItem> = if favs.len() >= 2 { favs } else { all.iter().collect() };
    if pool.is_empty() {
        return Err("no wallpapers found (hearthctl wallpaper list)".into());
    }
    let cur = current().map(|p| p.display().to_string());
    let at = cur.and_then(|c| pool.iter().position(|i| i.path == c));
    let n = pool.len() as i32;
    let next = match at {
        Some(i) => (i as i32 + delta).rem_euclid(n) as usize,
        None => if delta >= 0 { 0 } else { pool.len() - 1 },
    };
    set(&pool[next].path)
}

pub fn favourite(path: &str, on: bool) -> Result<(), String> {
    let path = resolve(path)?.display().to_string();
    let mut s = Settings::load();
    s.favourites.retain(|f| *f != path);
    if on {
        s.favourites.push(path);
    }
    s.save()
}

/// Adds or removes a folder in wallpapers.toml.
pub fn folder(dir: &str, add: bool) -> Result<Vec<String>, String> {
    let dir = std::fs::canonicalize(dir).map(|p| p.display().to_string()).unwrap_or_else(|_| dir.to_string());
    let mut s = Settings::load();
    s.folders.retain(|f| *f != dir);
    if add {
        if !Path::new(&dir).is_dir() {
            return Err(format!("{dir}: not a folder"));
        }
        s.folders.push(dir);
    }
    s.save()?;
    Ok(s.folders)
}

/// Where downloaded wallpapers go.
pub fn downloads_dir() -> PathBuf {
    xdg("XDG_DATA_HOME", ".local/share").join("forge/wallpapers")
}

/// The picture's colours: what its wallpaper declares, else (and for the
/// rest of the scheme) what forge-palette reads from it.
pub fn palette(path: &Path) -> Result<WallpaperPalette, String> {
    // A pair's broken picture is shown as its twin: read that one's.
    let mut p = forge_palette::for_file(path).or_else(|e| twin(path).ok_or(e.clone()).and_then(|t| forge_palette::for_file(&t)))?;
    if let Some(d) = declared(path) {
        p.source = d.accent_dark.to_lowercase();
        p.hue = d.tint_hue;
        p.mostly_dark = d.dark;
        p.dark.primary = d.accent_dark;
        p.light.primary = d.accent_light;
    }
    serde_json::from_value(serde_json::to_value(p).map_err(|e| e.to_string())?).map_err(|e| e.to_string())
}

pub fn info() -> WallpaperInfo {
    let path = current();
    let palette = path.as_deref().and_then(|p| palette(p).ok());
    WallpaperInfo { path: path.map(|p| p.display().to_string()), palette }
}

/// Puts the picture on screen.
fn show(path: &Path) -> Result<(), String> {
    // Hearth: the compositor draws it.
    let sock = forge_ipc::comp_socket();
    if sock.exists() {
        if let Ok(mut c) = forge_ipc::Client::connect(&sock, "forge-wallpaper") {
            return c.request(forge_ipc::Request::SetWallpaper { path: path.display().to_string() }).map(|_| ()).map_err(|e| e.to_string());
        }
    }
    // Elsewhere: awww through forge-wallpaper (told not to come back here).
    match std::process::Command::new("forge-wallpaper").arg("set").arg(path).env("FORGE_WALLPAPER_DIRECT", "1").status() {
        Ok(s) if s.success() => Ok(()),
        Ok(_) => Err("forge-wallpaper couldn't show it".into()),
        // No way to show it: it's remembered for the next login.
        Err(_) => Ok(()),
    }
}

pub fn read_theme() -> serde_json::Map<String, Value> {
    std::fs::read_to_string(theme_file()).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

/// The light and dark switch: only theme.json's "dark" changes. The wallpaper,
/// where the accent comes from and the look stay as they are (a whole theme,
/// as `forge theme dark` applies, would bring its own). The accent of a
/// wallpaper it is taken from follows, as does the picture of a light and dark
/// pair. Chosen by hand, the mode holds until the picture next changes.
pub fn set_mode(dark: bool) -> Result<(), String> {
    // A first theme starts with what the wallpaper declares.
    if !theme_file().exists() {
        if let Some(p) = current() {
            follow_wallpaper(&p)?;
        }
    }
    let mut theme = read_theme();
    theme.insert("dark".into(), Value::Bool(dark));
    // "Light or dark from the wallpaper" has had its say on this picture.
    if theme.get("followWallpaperBrightness").and_then(Value::as_bool) == Some(true) {
        if let Some(p) = current() {
            theme.insert("wallpaperBrightnessOf".into(), Value::String(p.display().to_string()));
        }
    }
    let text = serde_json::to_string_pretty(&Value::Object(theme)).map_err(|e| e.to_string())? + "\n";
    write_atomic(&theme_file(), text.as_bytes())
}

/// The accent (and tint, and light/dark if asked) from the wallpaper, when
/// theme.json's "accentFromWallpaper" is on. Other fields are kept.
///
/// A light and dark pair works the other way round: the picture follows the
/// mode (and the state file is kept on the one showing), never the mode the
/// picture. This runs on every change of theme.json, and writes only what is
/// different, so it settles at once.
///
/// Light or dark ("followWallpaperBrightness") moves only when the picture
/// does, so switching it by hand holds until then. A user with no theme yet
/// and a picture that declares its colours (Still Water) starts with both on.
pub fn follow_wallpaper(path: &Path) -> Result<(Option<WallpaperPalette>, bool), String> {
    let paired = is_paired(path);
    let shown = if paired { for_mode(path, theme_dark()) } else { path.to_path_buf() };
    if shown != path && current().is_some_and(|c| c == path) {
        write_atomic(&state_file(), format!("{}\n", shown.display()).as_bytes())?;
    }
    let path = shown.as_path();
    let mut theme = read_theme();
    if !theme_file().exists() && declared(path).is_some() {
        theme.insert("accentFromWallpaper".into(), Value::Bool(true));
        theme.insert("followWallpaperBrightness".into(), Value::Bool(true));
    }
    if theme.get("accentFromWallpaper").and_then(Value::as_bool) != Some(true) {
        return Ok((None, false));
    }
    let p = palette(path)?;
    let before = if theme_file().exists() { theme.clone() } else { Default::default() };
    let follow = theme.get("followWallpaperBrightness").and_then(Value::as_bool) == Some(true);
    let name = path.display().to_string();
    if !follow {
        theme.remove("wallpaperBrightnessOf");
    } else if theme.get("wallpaperBrightnessOf").and_then(Value::as_str) != Some(name.as_str()) {
        if !paired {
            theme.insert("dark".into(), Value::Bool(p.mostly_dark));
        }
        theme.insert("wallpaperBrightnessOf".into(), Value::String(name));
    }
    let dark = theme.get("dark").and_then(Value::as_bool).unwrap_or(true);
    let primary = if dark { &p.dark.primary } else { &p.light.primary };
    theme.insert("accent".into(), Value::String(primary.to_uppercase()));
    theme.insert("tintHue".into(), serde_json::json!((p.hue * 10.0).round() / 10.0));
    theme.insert("wallpaperPalette".into(), serde_json::to_value(&p).map_err(|e| e.to_string())?);
    let changed = theme != before;
    if changed {
        let text = serde_json::to_string_pretty(&Value::Object(theme)).map_err(|e| e.to_string())? + "\n";
        write_atomic(&theme_file(), text.as_bytes())?;
    }
    Ok((Some(p), changed))
}

pub fn thumbnail_path(path: &Path) -> Option<PathBuf> {
    Some(forge_palette::cache_dir().join(format!("thumb-{}.png", forge_palette::file_key(path)?)))
}

/// Makes the 512 px thumbnails that are missing (slow: run off the main thread).
pub fn make_thumbnails(items: &[WallpaperItem]) {
    for i in items {
        let src = Path::new(&i.path);
        let Some(thumb) = thumbnail_path(src) else { continue };
        if thumb.is_file() {
            continue;
        }
        let Ok(img) = image::open(src) else { continue };
        let _ = std::fs::create_dir_all(forge_palette::cache_dir());
        let tmp = thumb.with_extension(format!("tmp{}.png", std::process::id()));
        if img.thumbnail(512, 512).save(&tmp).is_ok() {
            let _ = std::fs::rename(&tmp, &thumb);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// One test, as the engine reads HOME and XDG_* from the environment.
    #[test]
    fn library_set_step_and_colour() {
        let root = std::env::temp_dir().join(format!("forge-wallpaper-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        // SAFETY: this crate's only test that touches the environment.
        unsafe {
            std::env::set_var("HOME", &root);
            std::env::set_var("XDG_CONFIG_HOME", root.join("cfg"));
            std::env::set_var("XDG_STATE_HOME", root.join("state"));
            std::env::set_var("XDG_DATA_HOME", root.join("data"));
            std::env::set_var("XDG_CACHE_HOME", root.join("cache"));
            std::env::set_var("FORGE_SYSTEM_WALLPAPERS", root.join("sys"));
            std::env::set_var("FORGE_SOCK", root.join("no-comp.sock"));
            std::env::set_var("PATH", root.join("no-bin"));
        }
        let pics = root.join("Pictures/Wallpapers");
        std::fs::create_dir_all(&pics).unwrap();
        let save = |p: &Path, rgb: [u8; 3]| image::RgbImage::from_pixel(32, 32, image::Rgb(rgb)).save(p).unwrap();
        save(&pics.join("a-green.png"), [40, 170, 90]);
        save(&pics.join("b-red.png"), [230, 70, 70]);
        std::fs::write(pics.join("notes.txt"), "x").unwrap();
        let glass = root.join("sys/ForgeGlass/contents");
        std::fs::create_dir_all(glass.join("images")).unwrap();
        std::fs::create_dir_all(glass.join("images_dark")).unwrap();
        save(&glass.join("images/1920x1080.png"), [230, 230, 240]);
        save(&glass.join("images_dark/1920x1080.png"), [20, 22, 40]);
        save(&glass.join("images_dark/3840x2160.png"), [20, 22, 40]);
        std::fs::create_dir_all(root.join("sys/Other")).unwrap();

        // The library: the Forge wallpaper (dark, largest), then the folder.
        let all = list(None);
        let names: Vec<&str> = all.iter().map(|i| i.name.as_str()).collect();
        assert_eq!(names, ["ForgeGlass", "a-green", "b-red"]);
        assert!(all[0].cast && all[0].path.ends_with("images_dark/3840x2160.png"));

        // Setting one remembers it; without accentFromWallpaper the theme stays.
        std::fs::create_dir_all(root.join("cfg/forge")).unwrap();
        std::fs::write(theme_file(), r##"{"name": "Mine", "accent": "#7F8EF5", "dark": true, "custom": [1, 2]}"##).unwrap();
        let out = set(&pics.join("a-green.png").display().to_string()).unwrap();
        assert!(!out.theme_changed && out.palette.is_none());
        assert_eq!(current().unwrap(), std::fs::canonicalize(pics.join("a-green.png")).unwrap());

        // With it on, the accent follows and other fields stay.
        std::fs::write(theme_file(), r##"{"name": "Mine", "accent": "#7F8EF5", "dark": true, "accentFromWallpaper": true, "custom": [1, 2]}"##).unwrap();
        let out = step(1).unwrap();
        assert!(out.path.ends_with("b-red.png") && out.theme_changed);
        let theme = read_theme();
        let accent = theme["accent"].as_str().unwrap();
        let r = u8::from_str_radix(&accent[1..3], 16).unwrap();
        let g = u8::from_str_radix(&accent[3..5], 16).unwrap();
        assert!(r > g, "a red wallpaper gives a reddish accent: {accent}");
        assert_eq!(theme["custom"], serde_json::json!([1, 2]));
        assert_eq!(theme["name"], "Mine");
        assert!(theme["wallpaperPalette"]["source"].is_string());
        // Keys keep their order.
        assert_eq!(theme.keys().next().map(String::as_str), Some("name"));

        // Round the end, back to the start; and by id.
        assert!(step(1).unwrap().path.ends_with("3840x2160.png"));
        assert!(step(-1).unwrap().path.ends_with("b-red.png"));
        assert!(set("ForgeGlass").unwrap().path.ends_with("3840x2160.png"));
        assert!(set("Nope").is_err());

        // Favourites, and stepping among them.
        favourite(&pics.join("a-green.png").display().to_string(), true).unwrap();
        favourite("ForgeGlass", true).unwrap();
        assert_eq!(list(None).iter().filter(|i| i.favourite).count(), 2);
        assert!(step(1).unwrap().path.ends_with("a-green.png"));
        favourite("ForgeGlass", false).unwrap();
        assert_eq!(Settings::load().favourites.len(), 1);

        // Thumbnails.
        make_thumbnails(&list(None));
        assert!(list(None).iter().all(|i| i.thumbnail.is_some()));

        // The dynamic wallpaper: the default for a user who never chose one.
        let still = root.join("sys/ForgeStillWater");
        std::fs::create_dir_all(still.join("contents/times")).unwrap();
        for p in ["dawn", "day", "dusk", "night"] {
            save(&still.join(format!("contents/times/{p}.png")), [40, 60, 120]);
        }
        let colour = r##"{"dark": true, "accent": {"dark": "#F4B08F", "light": "#9A4A2E"}}"##;
        std::fs::write(
            still.join("metadata.json"),
            format!(r#"{{"X-Forge": {{"times": {{"morning": "dawn", "day": "day", "evening": "dusk", "night": "night"}}, "pictures": {{"dawn": {colour}, "day": {colour}, "dusk": {colour}, "night": {colour}}}}}}}"#),
        )
        .unwrap();
        let chose = |what: &str| std::fs::write(state_file(), what).unwrap();
        let now = |t| rotation::decide(t).unwrap();
        use rotation::{Decision, Trigger};
        // Chosen something else: kept, even if the file has gone.
        chose("/nowhere/mine.png\n");
        assert!(matches!(now(Trigger::Timer), Decision::Skip(_)));
        assert!(matches!(now(Trigger::Login), Decision::Skip(_)));
        std::fs::remove_file(state_file()).unwrap();
        let Decision::Set(first) = now(Trigger::Login) else { panic!("no default") };
        assert!(first.contains("ForgeStillWater/contents/times/"), "{first}");

        // A new user (no theme.json): accent and mode from the picture.
        std::fs::remove_file(theme_file()).unwrap();
        let out = set(&first).unwrap();
        assert!(out.theme_changed);
        let theme = read_theme();
        assert_eq!(theme["accent"], "#F4B08F");
        assert_eq!(theme["accentFromWallpaper"], true);
        assert_eq!(theme["followWallpaperBrightness"], true);
        assert_eq!(theme["dark"], true);
        assert!(matches!(now(Trigger::Timer), Decision::Skip(_)), "already on screen");
        // Light by hand: stays until the picture changes, with the light accent.
        let mut edited = read_theme();
        edited.insert("dark".into(), Value::Bool(false));
        std::fs::write(theme_file(), serde_json::to_string(&edited).unwrap()).unwrap();
        follow_wallpaper(Path::new(&first)).unwrap();
        assert_eq!((read_theme()["dark"].clone(), read_theme()["accent"].clone()), (Value::Bool(false), "#9A4A2E".into()));
        // The one library entry for it is what's on screen.
        assert!(list(None).iter().any(|i| i.name == "ForgeStillWater" && i.path == first));
        // A light and dark pair: the picture follows the mode, never the
        // other way. (Still Water above is as it was.)
        let pair = root.join("sys/ForgePair");
        std::fs::create_dir_all(pair.join("contents/images")).unwrap();
        std::fs::create_dir_all(pair.join("contents/images_dark")).unwrap();
        let (light, dark) = (pair.join("contents/images/32x32.png"), pair.join("contents/images_dark/32x32.png"));
        save(&light, [230, 230, 240]);
        save(&dark, [20, 22, 40]);
        let both = r##"{"light": {"dark": false, "accent": {"dark": "#AAAAAA", "light": "#111111"}}, "dark": {"dark": true, "accent": {"dark": "#AAAAAA", "light": "#111111"}}}"##;
        std::fs::write(pair.join("metadata.json"), format!(r#"{{"X-Forge": {{"pictures": {both}}}}}"#)).unwrap();
        let ends = |p: Option<PathBuf>, set: &str| p.is_some_and(|p| p.parent().unwrap().ends_with(set));
        let seen = |k: &str| read_theme()[k].clone();
        // The theme is light by hand: by name or by its dark file, the
        // light picture, and the mode stays.
        for target in ["ForgePair", dark.to_str().unwrap()] {
            let out = set(target).unwrap();
            assert!(ends(Some(out.path), "images"), "{target}");
            assert_eq!((seen("dark"), seen("accent")), (Value::Bool(false), "#111111".into()));
        }
        let flip = |to: bool| {
            let mut t = read_theme();
            t.insert("dark".into(), Value::Bool(to));
            std::fs::write(theme_file(), serde_json::to_string(&t).unwrap()).unwrap();
            follow_wallpaper(&current().unwrap()).unwrap().1
        };
        assert!(flip(true));
        assert!(ends(current(), "images_dark"));
        assert_eq!((seen("dark"), seen("accent")), (Value::Bool(true), "#AAAAAA".into()));
        // Settled: running it again writes nothing.
        assert!(!follow_wallpaper(&current().unwrap()).unwrap().1);
        // The dark mode switch itself touches only "dark": the theme stays.
        set_mode(false).unwrap();
        assert_eq!(read_theme()["dark"], false);
        assert_eq!(read_theme()["accentFromWallpaper"], true);
        follow_wallpaper(&current().unwrap()).unwrap();
        assert!(ends(current(), "images"));
        assert_eq!(seen("accent"), "#111111");
        // The dark one broken or gone: the light one stands in.
        std::fs::write(&dark, "not a picture").unwrap();
        assert!(flip(true) && palette(&dark).is_ok());
        std::fs::remove_file(&dark).unwrap();
        assert!(ends(Some(set("ForgePair").unwrap().path), "images"));
        set(&first).unwrap();
        // Over any other wallpaper too, only the mode changes, and it holds
        // while that picture stays up.
        let mut t = read_theme();
        t.insert("accentFromWallpaper".into(), Value::Bool(true));
        t.insert("followWallpaperBrightness".into(), Value::Bool(true));
        t.insert("cornerRadius".into(), 7.into());
        t.remove("wallpaperBrightnessOf");
        std::fs::write(theme_file(), serde_json::to_string(&t).unwrap()).unwrap();
        let before = current().unwrap();
        for dark in [true, false] {
            set_mode(dark).unwrap();
            follow_wallpaper(&before).unwrap();
            assert_eq!((seen("dark"), seen("cornerRadius")), (Value::Bool(dark), 7.into()));
            assert_eq!((seen("accentFromWallpaper"), current().unwrap()), (Value::Bool(true), before.clone()));
        }
        // A rotation of the user's own wins.
        let mut s = Settings::load();
        s.rotation.interval = "hourly".into();
        s.save().unwrap();
        assert!(matches!(now(Trigger::Timer), Decision::Skip(_)));
        // Live posters: a refresh replaces only a poster, and a newer one as
        // bright as the last leaves a light or dark chosen by hand.
        let poster = |second, rgb| {
            let p = live::poster_path(second);
            save(&p, rgb);
            p
        };
        let a = poster(false, [20, 22, 40]);
        assert!(!live::show_poster(&a, true).unwrap() && !live::poster_is_current());
        assert!(live::show_poster(&a, false).unwrap() && live::poster_is_current());
        assert_eq!(read_theme()["dark"], true);
        set_mode(false).unwrap();
        let b = poster(true, [24, 26, 48]);
        assert!(live::show_poster(&b, true).unwrap());
        assert_eq!((current().unwrap(), read_theme()["dark"].clone()), (b.clone(), Value::Bool(false)));
        live::prune_posters(&b);
        assert!(!a.exists() && b.exists());
        // Night to day does move it.
        let day = poster(false, [230, 230, 240]);
        set_mode(true).unwrap();
        assert!(live::show_poster(&day, true).unwrap());
        assert_eq!(read_theme()["dark"], false);
        // Saving keeps what this version doesn't know, and only that.
        std::fs::write(
            Settings::path(),
            "from_later = 7\n[live]\nplace = \"1,2\"\nsource = \"aurora\"\ntilt = \"new\"\n[later]\nx = true\n[keys]\nmine = \"k\"\n",
        )
        .unwrap();
        let mut s = Settings::load();
        assert_eq!(s.live.place.as_deref(), Some("1,2"));
        s.live.place = None;
        s.live.fps = 15;
        s.save().unwrap();
        let t: toml::Table = toml::from_str(&std::fs::read_to_string(Settings::path()).unwrap()).unwrap();
        assert_eq!(t["from_later"].as_integer(), Some(7));
        assert_eq!(t["live"]["tilt"].as_str(), Some("new"));
        assert_eq!(t["later"]["x"].as_bool(), Some(true));
        assert_eq!(t["keys"]["mine"].as_str(), Some("k"));
        assert_eq!(t["live"]["fps"].as_integer(), Some(15));
        assert!(t["live"].get("place").is_none());
        // What can't be read isn't written over.
        for bad in ["[live]\nfps = \"fast\"\n", "[live\n"] {
            std::fs::write(Settings::path(), bad).unwrap();
            assert!(Settings::default().save().is_err());
            assert_eq!(std::fs::read_to_string(Settings::path()).unwrap(), bad);
        }
        std::fs::remove_dir_all(&root).unwrap();
    }
}
