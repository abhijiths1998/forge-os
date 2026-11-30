//! The logo pool and its rotation.
//!
//! Logos live in `logos/` in the data folders: the user's
//! (~/.local/share/forge/logos) before the system's (/usr/share/forge/logos),
//! a user's logo replacing a system one of the same name. A logo is a PNG,
//! WebP or SVG; `name.dark.png` and `name.light.png` are one logo in two
//! versions, the one matching the theme shown.
//!
//! fetch.toml's `logo` picks the next one:
//! - "sequence" (the default): the next by name after the last one shown;
//! - "random": any, but not one of the last three shown;
//! - "match": the one whose colour is nearest the theme's accent (logos.json
//!   gives the cast's own colours; others are measured once with ImageMagick
//!   and cached);
//! - "fixed:NAME": always that one.
//!
//! The last ones shown are kept in ~/.local/state/forge/fetch-logo, newest
//! first.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::settings::{self, Colour};

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Logo {
    pub name: String,
    pub dark: Option<PathBuf>,
    pub light: Option<PathBuf>,
    pub plain: Option<PathBuf>,
    /// From the user's folder.
    pub yours: bool,
}

impl Logo {
    /// The file for a dark or light theme.
    pub fn file(&self, dark: bool) -> Option<&Path> {
        let (want, other) = if dark { (&self.dark, &self.light) } else { (&self.light, &self.dark) };
        want.as_deref().or(self.plain.as_deref()).or(other.as_deref())
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum Mode {
    Sequence,
    Random,
    Match,
    Fixed(String),
}

impl Mode {
    pub fn parse(s: &str) -> Option<Mode> {
        Some(match s {
            "sequence" => Mode::Sequence,
            "random" => Mode::Random,
            "match" => Mode::Match,
            _ => Mode::Fixed(s.strip_prefix("fixed:").filter(|n| !n.is_empty())?.to_string()),
        })
    }

    pub fn name(&self) -> String {
        match self {
            Mode::Sequence => "sequence".into(),
            Mode::Random => "random".into(),
            Mode::Match => "match".into(),
            Mode::Fixed(n) => format!("fixed:{n}"),
        }
    }
}

const EXTENSIONS: [&str; 3] = ["png", "webp", "svg"];

/// `name`, `name.dark` or `name.light` and the extension, if it's a logo file.
fn parse_file(file: &str) -> Option<(String, Option<bool>)> {
    let (stem, ext) = file.rsplit_once('.')?;
    if !EXTENSIONS.contains(&ext.to_ascii_lowercase().as_str()) {
        return None;
    }
    Some(match stem.rsplit_once('.') {
        Some((name, "dark")) => (name.to_string(), Some(true)),
        Some((name, "light")) => (name.to_string(), Some(false)),
        _ => (stem.to_string(), None),
    })
}

/// The logos in `dirs` (most important first), sorted by name.
pub fn scan(dirs: &[(PathBuf, bool)]) -> Vec<Logo> {
    let mut by_name: HashMap<String, Logo> = HashMap::new();
    for (dir, yours) in dirs {
        let Ok(entries) = std::fs::read_dir(dir) else { continue };
        let mut here: HashMap<String, Logo> = HashMap::new();
        for e in entries.flatten() {
            let file = e.file_name().to_string_lossy().into_owned();
            let Some((name, variant)) = parse_file(&file) else { continue };
            let logo = here.entry(name.clone()).or_insert_with(|| Logo { name, yours: *yours, ..Default::default() });
            let slot = match variant {
                Some(true) => &mut logo.dark,
                Some(false) => &mut logo.light,
                None => &mut logo.plain,
            };
            // PNG first if a name comes in several formats.
            if slot.as_ref().is_none_or(|p| !p.extension().is_some_and(|x| x == "png")) {
                *slot = Some(e.path());
            }
        }
        for (name, logo) in here {
            by_name.entry(name).or_insert(logo);
        }
    }
    let mut out: Vec<Logo> = by_name.into_values().collect();
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// The pool from the data folders.
pub fn pool() -> Vec<Logo> {
    let user = settings::user_data_dir();
    let dirs: Vec<(PathBuf, bool)> = settings::data_dirs().into_iter().map(|d| (d.join("logos"), d == user)).collect();
    scan(&dirs)
}

pub fn state_path() -> PathBuf {
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default();
    std::env::var_os("XDG_STATE_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".local/state")).join("forge/fetch-logo")
}

/// The logos shown last, newest first.
pub fn recent() -> Vec<String> {
    std::fs::read_to_string(state_path()).map(|s| s.lines().map(str::to_string).filter(|l| !l.is_empty()).collect()).unwrap_or_default()
}

/// Remembers `name` as the one just shown (three are kept).
pub fn remember(name: &str) {
    let mut names = recent();
    names.retain(|n| n != name);
    names.insert(0, name.to_string());
    names.truncate(3);
    let path = state_path();
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    if std::fs::write(&tmp, names.join("\n") + "\n").is_ok() {
        let _ = std::fs::rename(&tmp, &path);
    }
}

/// The next by name after `last` (the first if there's none).
pub fn next_after<'a>(pool: &'a [Logo], last: Option<&str>) -> Option<&'a Logo> {
    let i = last.and_then(|l| pool.iter().position(|x| x.name == l)).map(|i| (i + 1) % pool.len()).unwrap_or(0);
    pool.get(i)
}

/// Any logo not among `recent` (when the pool is big enough), by `roll`.
pub fn random<'a>(pool: &'a [Logo], recent: &[String], roll: u64) -> Option<&'a Logo> {
    let keep_out = recent.len().min(pool.len().saturating_sub(1));
    let choices: Vec<&Logo> = pool.iter().filter(|l| !recent[..keep_out].contains(&l.name)).collect();
    if choices.is_empty() {
        return pool.first();
    }
    Some(choices[(roll % choices.len() as u64) as usize])
}

/// The logo whose colour is nearest `accent`.
pub fn nearest<'a>(pool: &'a [Logo], colour_of: impl Fn(&Logo) -> Option<(u8, u8, u8)>, accent: (u8, u8, u8)) -> Option<&'a Logo> {
    pool.iter()
        .filter_map(|l| Some((l, distance(colour_of(l)?, accent))))
        .min_by(|a, b| a.1.total_cmp(&b.1))
        .map(|(l, _)| l)
}

/// A rough perceptual distance ("redmean").
fn distance(a: (u8, u8, u8), b: (u8, u8, u8)) -> f64 {
    let rm = (a.0 as f64 + b.0 as f64) / 2.0;
    let (dr, dg, db) = (a.0 as f64 - b.0 as f64, a.1 as f64 - b.1 as f64, a.2 as f64 - b.2 as f64);
    ((2.0 + rm / 256.0) * dr * dr + 4.0 * dg * dg + (2.0 + (255.0 - rm) / 256.0) * db * db).sqrt()
}

/// A number that differs from run to run, for "random".
pub fn roll() -> u64 {
    let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(0);
    let mut x = t ^ ((std::process::id() as u64) << 32) ^ 0x9e37_79b9_7f4a_7c15;
    x ^= x >> 33;
    x = x.wrapping_mul(0xff51_afd7_ed55_8ccd);
    x ^ (x >> 33)
}

/// A logo's colour: logos.json beside it, else measured (and cached).
pub fn colour_of(logo: &Logo, dark: bool) -> Option<(u8, u8, u8)> {
    let file = logo.file(dark)?;
    let from_index = file
        .parent()
        .and_then(|d| std::fs::read_to_string(d.join("logos.json")).ok())
        .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
        .and_then(|v| v.get(&logo.name)?.get("colour")?.as_str().and_then(Colour::parse_hex));
    if let Some(Colour::Rgb(r, g, b)) = from_index {
        return Some((r, g, b));
    }
    measured(file)
}

/// The most common clearly coloured colour of an image, by ImageMagick,
/// remembered per file and date in ~/.cache/forge/fetch/colours.json.
fn measured(file: &Path) -> Option<(u8, u8, u8)> {
    let stamp = std::fs::metadata(file).ok()?.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_secs();
    let key = format!("{}@{stamp}", file.display());
    let cache = settings::cache_dir().join("colours.json");
    let mut known: serde_json::Map<String, serde_json::Value> =
        std::fs::read_to_string(&cache).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    if let Some(Colour::Rgb(r, g, b)) = known.get(&key).and_then(|v| v.as_str()).and_then(Colour::parse_hex) {
        return Some((r, g, b));
    }
    let out = Command::new("magick")
        .arg(file)
        .args(["-background", "none", "-resize", "48x48", "-colors", "8", "-format", "%c", "histogram:info:-"])
        .output()
        .ok()?;
    let found = dominant(&String::from_utf8_lossy(&out.stdout))?;
    known.insert(key, serde_json::Value::String(Colour::Rgb(found.0, found.1, found.2).spec()));
    if let Some(dir) = cache.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let _ = std::fs::write(&cache, serde_json::to_string(&known).unwrap_or_default());
    Some(found)
}

/// From ImageMagick's histogram ("  412: (127,142,245,255) #7F8EF5FF …"):
/// the most frequent colour that's opaque and clearly coloured (greys,
/// near-black and near-white count for little).
fn dominant(histogram: &str) -> Option<(u8, u8, u8)> {
    histogram
        .lines()
        .filter_map(|l| {
            let (count, rest) = l.trim().split_once(':')?;
            let count: f64 = count.trim().parse().ok()?;
            let inner = rest.trim().strip_prefix('(')?.split(')').next()?;
            let v: Vec<f64> = inner.split(',').filter_map(|x| x.trim().parse().ok()).collect();
            if v.len() >= 4 && v[3] < 128.0 {
                return None;
            }
            let (r, g, b) = (*v.first()?, *v.get(1)?, *v.get(2)?);
            let (hi, lo) = (r.max(g).max(b), r.min(g).min(b));
            let saturation = if hi == 0.0 { 0.0 } else { (hi - lo) / hi };
            Some((count * (0.05 + saturation * saturation), (r as u8, g as u8, b as u8)))
        })
        .max_by(|a, b| a.0.total_cmp(&b.0))
        .map(|(_, c)| c)
}

/// The file as a PNG (for the kitty and sixel protocols, which can't take an
/// SVG or a WebP); converted once and cached.
pub fn as_png(file: &Path) -> Option<PathBuf> {
    if file.extension().is_some_and(|x| x.eq_ignore_ascii_case("png")) {
        return Some(file.to_path_buf());
    }
    let stamp = std::fs::metadata(file).ok()?.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_secs();
    let stem = file.file_stem()?.to_string_lossy();
    let out = settings::cache_dir().join(format!("{stem}-{stamp}.png"));
    if out.is_file() {
        return Some(out);
    }
    std::fs::create_dir_all(out.parent()?).ok()?;
    let ok = if file.extension().is_some_and(|x| x.eq_ignore_ascii_case("svg")) {
        Command::new("rsvg-convert").args(["-w", "512", "-h", "512", "-a", "-o"]).arg(&out).arg(file).status()
    } else {
        Command::new("magick").arg(file).arg(&out).status()
    };
    ok.ok()?.success().then_some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(pool: &[Logo]) -> Vec<&str> {
        pool.iter().map(|l| l.name.as_str()).collect()
    }

    #[test]
    fn files_make_logos() {
        assert_eq!(parse_file("ronin.dark.png"), Some(("ronin".into(), Some(true))));
        assert_eq!(parse_file("ronin.light.webp"), Some(("ronin".into(), Some(false))));
        assert_eq!(parse_file("mine.SVG"), Some(("mine".into(), None)));
        assert_eq!(parse_file("notes.txt"), None);
        assert_eq!(parse_file("logos.json"), None);
    }

    #[test]
    fn yours_win_and_variants_pair_up() {
        let tmp = std::env::temp_dir().join(format!("forge-fetch-pool-{}", std::process::id()));
        let (user, system) = (tmp.join("user"), tmp.join("system"));
        std::fs::create_dir_all(&user).unwrap();
        std::fs::create_dir_all(&system).unwrap();
        for f in ["ronin.dark.png", "ronin.light.png", "pirate.png", "logos.json"] {
            std::fs::write(system.join(f), b"").unwrap();
        }
        std::fs::write(user.join("pirate.webp"), b"").unwrap();
        std::fs::write(user.join("cat.svg"), b"").unwrap();
        let pool = scan(&[(user.clone(), true), (system.clone(), false)]);
        assert_eq!(names(&pool), ["cat", "pirate", "ronin"]);
        let pirate = &pool[1];
        assert!(pirate.yours && pirate.file(true).unwrap().ends_with("pirate.webp"));
        let ronin = &pool[2];
        assert!(ronin.file(true).unwrap().ends_with("ronin.dark.png"));
        assert!(ronin.file(false).unwrap().ends_with("ronin.light.png"));
        std::fs::remove_dir_all(&tmp).unwrap();
    }

    fn logos(n: &[&str]) -> Vec<Logo> {
        n.iter().map(|x| Logo { name: x.to_string(), ..Default::default() }).collect()
    }

    #[test]
    fn sequence_cycles() {
        let pool = logos(&["a", "b", "c"]);
        assert_eq!(next_after(&pool, None).unwrap().name, "a");
        assert_eq!(next_after(&pool, Some("a")).unwrap().name, "b");
        assert_eq!(next_after(&pool, Some("c")).unwrap().name, "a");
        assert_eq!(next_after(&pool, Some("gone")).unwrap().name, "a");
        assert!(next_after(&[], None).is_none());
    }

    #[test]
    fn random_skips_the_last_three() {
        let pool = logos(&["a", "b", "c", "d", "e"]);
        let recent = vec!["a".to_string(), "b".into(), "c".into()];
        for roll in 0..50 {
            let pick = &random(&pool, &recent, roll).unwrap().name;
            assert!(pick == "d" || pick == "e");
        }
        // A pool of two still changes each time.
        let two = logos(&["a", "b"]);
        assert_eq!(random(&two, &["a".into(), "b".into()], 7).unwrap().name, "b");
    }

    #[test]
    fn match_picks_the_nearest_colour() {
        let pool = logos(&["red", "teal", "violet"]);
        let colour = |l: &Logo| match l.name.as_str() {
            "red" => Some((229, 72, 77)),
            "teal" => Some((71, 195, 181)),
            _ => Some((185, 163, 240)),
        };
        assert_eq!(nearest(&pool, colour, (127, 142, 245)).unwrap().name, "violet");
        assert_eq!(nearest(&pool, colour, (48, 164, 108)).unwrap().name, "teal");
    }

    #[test]
    fn modes() {
        for m in ["sequence", "random", "match", "fixed:ronin"] {
            assert_eq!(Mode::parse(m).unwrap().name(), m);
        }
        assert_eq!(Mode::parse("fixed:"), None);
        assert_eq!(Mode::parse("bogus"), None);
    }

    #[test]
    fn histogram() {
        let h = "  900: (240,240,240,255) #F0F0F0FF srgba(240,240,240,1)\n  300: (71,195,181,255) #47C3B5FF srgba()\n  2000: (0,0,0,0) #00000000 none\n";
        assert_eq!(dominant(h), Some((71, 195, 181)));
    }
}
