//! What a Forge wallpaper says about itself, shared by the wallpaper engine
//! and the compositor. A dynamic wallpaper (Still Water) has one picture per
//! part of the day in `contents/times/`, and its metadata.json says which,
//! and each picture's accent and mode:
//!
//! ```json
//! "X-Forge": {
//!   "times": {"morning": "dawn", "day": "day", "evening": "dusk", "night": "night"},
//!   "tintHue": 235,
//!   "pictures": {"dusk": {"dark": true, "accent": {"dark": "#F4B08F", "light": "#9A4A2E"}}}
//! }
//! ```

use std::path::{Path, PathBuf};

use serde_json::Value;

/// The wallpaper a user who never chose one gets.
pub const DEFAULT_DYNAMIC: &str = "ForgeStillWater";

/// The parts of the day, in order (wallpapers.toml `[times]`'s names).
pub const PARTS: [&str; 4] = ["morning", "day", "evening", "night"];

/// The part of the day for an hour: morning 06-11, day 11-17, evening 17-21,
/// night 21-06.
pub fn part_of_day(h: u32) -> &'static str {
    match h {
        6..=10 => "morning",
        11..=16 => "day",
        17..=20 => "evening",
        _ => "night",
    }
}

/// Where the Forge wallpapers are (a folder per wallpaper).
pub fn system_dir() -> PathBuf {
    std::env::var_os("FORGE_SYSTEM_WALLPAPERS").map(PathBuf::from).unwrap_or_else(|| "/usr/share/wallpapers".into())
}

fn x_forge(folder: &Path) -> Option<Value> {
    let text = std::fs::read_to_string(folder.join("metadata.json")).ok()?;
    let mut json: Value = serde_json::from_str(&text).ok()?;
    json.get_mut("X-Forge").map(Value::take)
}

/// Whether `folder` is a wallpaper that changes with the time of day.
pub fn is_dynamic(folder: &Path) -> bool {
    x_forge(folder).is_some_and(|x| x["times"].is_object())
}

fn picture_file(folder: &Path, name: &str) -> Option<PathBuf> {
    // A plain name only: metadata.json can't point elsewhere.
    if name.is_empty() || name.contains(['/', '.']) {
        return None;
    }
    ["jpg", "png", "webp"].iter().map(|e| folder.join("contents/times").join(format!("{name}.{e}"))).find(|p| p.is_file())
}

/// A dynamic wallpaper's picture at `hour`. A part with no picture (not in
/// the list, or its file is missing) keeps the one before it, round the
/// clock. None if it isn't dynamic or has no picture at all.
pub fn dynamic_picture(folder: &Path, hour: u32) -> Option<PathBuf> {
    let x = x_forge(folder)?;
    let now = PARTS.iter().position(|p| *p == part_of_day(hour))?;
    (0..PARTS.len())
        .map(|back| PARTS[(now + PARTS.len() - back) % PARTS.len()])
        .find_map(|part| picture_file(folder, x["times"][part].as_str()?))
}

/// The dynamic wallpaper `picture` is one of, if any.
pub fn dynamic_folder(picture: &Path) -> Option<PathBuf> {
    let times = picture.parent()?;
    let contents = times.parent()?;
    let folder = contents.parent()?;
    (times.file_name()? == "times" && contents.file_name()? == "contents" && is_dynamic(folder)).then(|| folder.to_path_buf())
}

/// A picture's own colours.
#[derive(Clone, Debug, PartialEq)]
pub struct Declared {
    /// "#RRGGBB" for each mode.
    pub accent_dark: String,
    pub accent_light: String,
    /// The mode the picture asks for.
    pub dark: bool,
    /// The glass hue it keeps, 0-360.
    pub tint_hue: f64,
}

/// What `picture`'s wallpaper declares for it; None for any other file.
pub fn declared(picture: &Path) -> Option<Declared> {
    let folder = dynamic_folder(picture)?;
    let x = x_forge(&folder)?;
    let p = &x["pictures"][picture.file_stem()?.to_str()?];
    let hex = |mode: &str| {
        p["accent"][mode]
            .as_str()
            .filter(|s| s.len() == 7 && s.starts_with('#') && s[1..].bytes().all(|b| b.is_ascii_hexdigit()))
            .map(str::to_string)
    };
    Some(Declared {
        accent_dark: hex("dark")?,
        accent_light: hex("light")?,
        dark: p["dark"].as_bool()?,
        tint_hue: x["tintHue"].as_f64().filter(|h| (0.0..=360.0).contains(h)).unwrap_or(235.0),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wallpaper(name: &str, times: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("forge-ipc-wp-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("contents/times")).unwrap();
        for p in ["dawn", "day", "dusk", "night"] {
            std::fs::write(dir.join(format!("contents/times/{p}.jpg")), "x").unwrap();
        }
        let meta = format!(
            r##"{{"X-Forge": {{"times": {times}, "pictures": {{"dusk": {{"dark": true, "accent": {{"dark": "#F4B08F", "light": "#9A4A2E"}}}}, "day": {{"dark": false, "accent": {{"dark": "red", "light": "#1F6D6B"}}}}}}}}}}"##
        );
        std::fs::write(dir.join("metadata.json"), meta).unwrap();
        dir
    }

    fn stem(p: Option<PathBuf>) -> String {
        p.and_then(|p| p.file_stem().map(|s| s.to_string_lossy().into_owned())).unwrap_or_default()
    }

    #[test]
    fn a_picture_for_every_hour() {
        let d = wallpaper("all", r#"{"morning": "dawn", "day": "day", "evening": "dusk", "night": "night"}"#);
        let at = |h| stem(dynamic_picture(&d, h));
        assert_eq!([at(6), at(10), at(11), at(16), at(17), at(20), at(21)], ["dawn", "dawn", "day", "day", "dusk", "dusk", "night"]);
        // Round midnight.
        assert_eq!([at(23), at(0), at(5)], ["night", "night", "night"]);
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn missing_entries_keep_the_one_before() {
        let d = wallpaper("gaps", r#"{"day": "day", "evening": "nowhere", "night": "../x"}"#);
        // Morning and night have nothing: the last picture before, round the clock.
        for h in [0, 7, 12, 18, 22] {
            assert_eq!(stem(dynamic_picture(&d, h)), "day", "{h}");
        }
        std::fs::remove_file(d.join("contents/times/day.jpg")).unwrap();
        assert_eq!(dynamic_picture(&d, 12), None);
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn declared_colours() {
        let d = wallpaper("colours", r#"{"day": "day"}"#);
        let c = declared(&d.join("contents/times/dusk.jpg")).unwrap();
        assert_eq!((c.accent_dark.as_str(), c.accent_light.as_str(), c.dark, c.tint_hue), ("#F4B08F", "#9A4A2E", true, 235.0));
        // A bad colour, an unlisted picture, another file: none.
        assert_eq!(declared(&d.join("contents/times/day.jpg")), None);
        assert_eq!(declared(&d.join("contents/times/night.jpg")), None);
        assert_eq!(declared(Path::new("/tmp/photo.jpg")), None);
        std::fs::remove_dir_all(d).unwrap();
    }
}
