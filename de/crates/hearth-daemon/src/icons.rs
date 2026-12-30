//! Forge's app icons in the accent's colours (appearance.app_icons =
//! "accent", the default). The drawings are templates made by
//! branding-source/icons/generate.py; each app gets its own two tones derived
//! from the accent in OKLCH, so neighbours stay apart and the set stays calm.
//!
//! They are written over the packaged icons in the user's own
//! ~/.local/share/icons/hicolor, only under Forge's names, and listed with
//! their hashes in a manifest: a file the user put there (or edited) is never
//! touched, and "original" takes ours away again, leaving the packaged set.

use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    time::SystemTime,
};

use forge_ipc::Config;

use crate::util::{config_dir, state_dir};

/// Bump when the drawings or the colour function change, to write them anew.
const VERSION: u32 = 4;

macro_rules! icon {
    ($name:literal, $dh:literal, $dl:literal, $chroma:literal) => {
        Family {
            name: $name,
            hue: $dh,
            light: $dl,
            chroma: $chroma,
            full: include_str!(concat!("../icons/", $name, ".svg")),
            small: include_str!(concat!("../icons/", $name, ".small.svg")),
        }
    };
}

pub(crate) struct Family {
    pub(crate) name: &'static str,
    /// Degrees from the accent's hue, a step in OKLab lightness, and a
    /// share of the accent's chroma.
    pub(crate) hue: f64,
    pub(crate) light: f64,
    pub(crate) chroma: f64,
    pub(crate) full: &'static str,
    pub(crate) small: &'static str,
}

/// Scales every hue step: modest, so the set stays calm.
const HUE_SPREAD: f64 = 0.7;

/// The dock's usual neighbours get the biggest steps from each other.
pub(crate) const FAMILY: &[Family] = &[
    icon!("org.forgeos.ingot", 0.0, 0.0, 1.0),
    icon!("org.forgeos.prospector", 40.0, 0.04, 1.0),
    icon!("org.forgeos.meniscus", 0.0, -0.23, 0.35),
    icon!("org.forgeos.smithy", -40.0, -0.07, 1.0),
    icon!("org.forgeos.music", 70.0, -0.04, 0.95),
    icon!("org.forgeos.etch", 55.0, 0.06, 0.9),
    icon!("org.forgeos.firebrand", -70.0, -0.05, 0.9),
    icon!("org.forgeos.bloomery", -25.0, 0.04, 0.85),
    icon!("org.forgeos.temper", 0.0, 0.02, 0.28),
    icon!("org.forgeos.daymark", 45.0, -0.05, 1.05),
    icon!("org.forgeos.quench", 20.0, -0.08, 1.15),
    icon!("org.forgeos.patina", -55.0, 0.04, 0.85),
    icon!("org.forgeos.wallpapers", -15.0, -0.08, 1.0),
    icon!("org.forgeos.hallmark", -30.0, 0.01, 1.1),
    icon!("org.forgeos.firstheat", 20.0, 0.06, 0.75),
    icon!("org.forgeos.firesteel", -50.0, -0.03, 0.5),
    icon!("org.forgeos.cinder", 90.0, 0.02, 0.8),
    icon!("org.forgeos.drophammer", -90.0, -0.09, 0.8),
    icon!("org.forgeos.tongs", -80.0, 0.04, 0.6),
    icon!("org.forgeos.bellows", 105.0, 0.02, 0.85),
    icon!("org.forgeos.striker", 35.0, 0.07, 1.15),
    icon!("org.forgeos.diecast", -35.0, 0.0, 1.05),
    icon!("org.forgeos.weld", 5.0, -0.09, 1.1),
    icon!("org.forgeos.smelter", 60.0, -0.09, 1.1),
    // Foundry and the three it opens as.
    icon!("org.forgeos.foundry", 10.0, 0.05, 1.1),
    icon!("org.forgeos.lattice", -100.0, -0.04, 0.9),
    icon!("org.forgeos.showpiece", 110.0, 0.03, 1.0),
    icon!("org.forgeos.typecast", -12.0, -0.02, 1.15),
    // The games, spread over the same steps.
    icon!("bramble-bound", 30.0, 0.02, 1.1),
    icon!("hardlight", -45.0, -0.08, 0.55),
    icon!("lumen-drift", -25.0, -0.1, 0.8),
    icon!("orbit-golf", -75.0, 0.0, 1.0),
    icon!("port-calder", 15.0, 0.05, 0.95),
    icon!("prism-smash", 80.0, 0.03, 1.1),
    icon!("deep-delve", 50.0, -0.09, 0.45),
    icon!("ember-isle", -20.0, 0.03, 1.15),
    icon!("nova-lancer", -60.0, -0.05, 1.15),
    icon!("relic-runner", 65.0, 0.06, 1.0),
];

const FOLDER: &str = include_str!("../icons/folder.svg");

pub(crate) type Rgb = [f64; 3];

fn linear(c: f64) -> f64 {
    if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) }
}

fn encoded(c: f64) -> f64 {
    if c <= 0.0031308 { c * 12.92 } else { 1.055 * c.powf(1.0 / 2.4) - 0.055 }
}

/// WCAG relative luminance of an sRGB colour.
pub(crate) fn luminance(c: Rgb) -> f64 {
    0.2126 * linear(c[0]) + 0.7152 * linear(c[1]) + 0.0722 * linear(c[2])
}

/// sRGB to (lightness, chroma, hue in degrees).
pub(crate) fn to_oklch(c: Rgb) -> (f64, f64, f64) {
    let [r, g, b] = c.map(linear);
    let l = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b).cbrt();
    let m = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b).cbrt();
    let s = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b).cbrt();
    let light = 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s;
    let a = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s;
    let b = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s;
    (light, a.hypot(b), b.atan2(a).to_degrees())
}

/// Back to sRGB, giving up chroma until it fits the gamut.
fn from_oklch(light: f64, chroma: f64, hue: f64) -> Rgb {
    let mut chroma = chroma;
    loop {
        let (a, b) = (chroma * hue.to_radians().cos(), chroma * hue.to_radians().sin());
        let l = (light + 0.3963377774 * a + 0.2158037573 * b).powi(3);
        let m = (light - 0.1055613458 * a - 0.0638541728 * b).powi(3);
        let s = (light - 0.0894841775 * a - 1.291485548 * b).powi(3);
        let rgb = [
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s,
        ];
        if chroma <= 0.0 || rgb.iter().all(|v| (-0.0005..=1.0005).contains(v)) {
            return rgb.map(|v| encoded(v.clamp(0.0, 1.0)));
        }
        chroma = (chroma - 0.004).max(0.0);
    }
}

pub(crate) fn hex(c: Rgb) -> String {
    let [r, g, b] = c.map(|v| (v * 255.0).round() as u8);
    format!("#{r:02x}{g:02x}{b:02x}")
}

pub(crate) fn parse_hex(s: &str) -> Option<Rgb> {
    let h = s.strip_prefix('#').unwrap_or(s);
    let n = u32::from_str_radix(h.get(0..6).filter(|_| h.len() == 6)?, 16).ok()?;
    Some([(n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff].map(|v| v as f64 / 255.0))
}

/// The lightest a tile may be and still hold its white glyph at 3:1
/// (1.05 / (0.29 + 0.05) = 3.09).
const MAX_LUMINANCE: f64 = 0.29;

fn under_white(mut light: f64, chroma: f64, hue: f64) -> Rgb {
    loop {
        let c = from_oklch(light, chroma, hue);
        if luminance(c) <= MAX_LUMINANCE {
            return c;
        }
        light -= 0.004;
    }
}

/// A hue moved out of olive and brown: under a white glyph a tile can't be
/// light enough for yellow to look like yellow. The yellows are folded into
/// coral-to-amber and the yellow-greens pushed on to green; hues keep their
/// order, so neighbours stay apart.
fn clean_hue(h: f64) -> f64 {
    match h.rem_euclid(360.0) {
        h if h < 20.0 => h,
        h if h < 115.0 => 20.0 + (h - 20.0) * 0.4,
        h if h < 180.0 => 150.0 + (h - 115.0) * 30.0 / 65.0,
        h => h,
    }
}

/// An app's two gradient stops for this accent.
pub(crate) fn tones(accent: Rgb, dark: bool, f: &Family) -> (Rgb, Rgb) {
    let (_, c, h) = to_oklch(accent);
    // A grey accent stays grey: its family differs in lightness alone, so
    // by more of it.
    let grey = c < 0.025;
    let mut chroma = if grey { c } else { c.clamp(0.075, 0.13) } * f.chroma;
    let mut hue = if grey { h } else { clean_hue(h + f.hue * HUE_SPREAD) };
    // Light mode's tiles sit on pale glass: a shade deeper, not washed out.
    // Never so dark that the tile reads as a hole in the dock.
    let mut mid = (if dark { 0.565 } else { 0.545 } + f.light * if grey { 1.6 } else { 1.0 }).max(0.34);
    // Warm hues turn to mud when dull or dim: lighter and fuller. The
    // terminal stays dark, so it takes plum instead of brown.
    if !grey && (10.0..=75.0).contains(&hue) {
        if f.light < -0.2 {
            hue = 350.0;
        } else {
            mid = if dark { 0.63 } else { 0.615 } + f.light * 0.5;
            chroma = c.clamp(0.115, 0.14) * f.chroma.max(0.6);
        }
    }
    (under_white(mid + 0.065, chroma * 0.9, hue), under_white(mid - 0.055, chroma, hue))
}

/// The Files folder: the accent itself, kept off black and white.
fn folder_colours(accent: Rgb, dark: bool) -> (Rgb, Rgb) {
    let (l, c, h) = to_oklch(accent);
    let l = if dark { l.clamp(0.62, 0.86) } else { l.clamp(0.48, 0.74) };
    (from_oklch(l, c, h), from_oklch((l + 0.1).min(0.95), c * 0.6, h))
}

/// Every file of the accent set: path below icons/hicolor, and contents.
fn render(accent: Rgb, dark: bool) -> Vec<(&'static str, Vec<(String, String)>)> {
    let mut out = Vec::new();
    for f in FAMILY {
        let (from, to) = tones(accent, dark, f);
        let fill = |t: &str| t.replace("@FROM@", &hex(from)).replace("@TO@", &hex(to));
        let mut files = vec![(format!("scalable/apps/{}.svg", f.name), fill(f.full))];
        // The packaged PNGs' folders too: some toolkits prefer an exact size.
        for size in [16, 24, 32, 48, 64, 128, 256] {
            files.push((format!("{size}x{size}/apps/{}.svg", f.name), fill(if size <= 24 { f.small } else { f.full })));
        }
        out.push((f.name, files));
    }
    let (fill, edge) = folder_colours(accent, dark);
    let folder = FOLDER.replace("@FOLDER@", &hex(fill)).replace("@EDGE@", &hex(edge));
    out.push(("org.forgeos.folder", vec![("scalable/places/org.forgeos.folder.svg".into(), folder)]));
    out
}

pub(crate) fn hash(bytes: &[u8]) -> String {
    // FNV-1a: the manifest outlives builds, so no std hasher.
    let h = bytes.iter().fold(0xcbf29ce484222325u64, |h, &b| (h ^ b as u64).wrapping_mul(0x100000001b3));
    format!("{h:016x}")
}

#[derive(serde::Serialize, serde::Deserialize, Default)]
pub(crate) struct Manifest {
    pub(crate) key: String,
    /// Path below icons/hicolor -> hash of what we wrote there.
    pub(crate) files: BTreeMap<String, String>,
}

/// Where the set goes and what remembers it.
pub struct Places {
    pub hicolor: PathBuf,
    pub manifest: PathBuf,
}

impl Places {
    fn user() -> Places {
        let data = std::env::var_os("XDG_DATA_HOME")
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/share"));
        Places { hicolor: data.join("icons/hicolor"), manifest: state_dir().join("accent-icons.json") }
    }
}

/// Is what's at `path` something we may replace or remove?
pub(crate) fn ours(path: &Path, rel: &str, manifest: &Manifest) -> bool {
    match std::fs::read(path) {
        Ok(bytes) => manifest.files.get(rel) == Some(&hash(&bytes)),
        Err(e) => e.kind() == std::io::ErrorKind::NotFound && path.symlink_metadata().is_err(),
    }
}

pub(crate) fn write_atomic(path: &Path, text: &str) -> std::io::Result<()> {
    std::fs::create_dir_all(path.parent().unwrap_or(Path::new(".")))?;
    let tmp = path.with_extension("forge-tmp");
    std::fs::write(&tmp, text)?;
    std::fs::rename(&tmp, path)
}

/// Brings the user's folder to `want` (accent and mode; None: take ours
/// away). True if anything changed.
pub fn apply(places: &Places, want: Option<(&str, bool)>) -> std::io::Result<bool> {
    let old: Manifest = std::fs::read_to_string(&places.manifest).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    let want = want.and_then(|(accent, dark)| Some((parse_hex(accent)?, dark)));
    let mut new = Manifest::default();
    let mut changed = false;
    if let Some((accent, dark)) = want {
        new.key = format!("{VERSION} {} {dark}", hex(accent));
        if new.key == old.key && old.files.keys().all(|rel| places.hicolor.join(rel).exists()) {
            return Ok(false);
        }
        for (_, files) in render(accent, dark) {
            // One foreign file and the whole icon is the user's: ours at
            // other sizes would take over from theirs.
            if !files.iter().all(|(rel, _)| ours(&places.hicolor.join(rel), rel, &old)) {
                continue;
            }
            for (rel, text) in files {
                let h = hash(text.as_bytes());
                if old.files.get(&rel) != Some(&h) || !places.hicolor.join(&rel).exists() {
                    write_atomic(&places.hicolor.join(&rel), &text)?;
                    changed = true;
                }
                new.files.insert(rel, h);
            }
        }
    }
    for rel in old.files.keys().filter(|rel| !new.files.contains_key(*rel)) {
        let path = places.hicolor.join(rel);
        if ours(&path, rel, &old) && std::fs::remove_file(&path).is_ok() {
            changed = true;
        }
    }
    if new.files.is_empty() {
        let _ = std::fs::remove_file(&places.manifest);
    } else {
        write_atomic(&places.manifest, &serde_json::to_string(&new).unwrap_or_default())?;
    }
    if changed {
        // GTK looks at the theme folder's time to see that icons changed.
        for dir in [Some(places.hicolor.as_path()), places.hicolor.parent()].into_iter().flatten() {
            if let Ok(d) = std::fs::File::open(dir) {
                let _ = d.set_modified(SystemTime::now());
            }
        }
    }
    Ok(changed)
}

/// The accent and mode the desktop shows, if the icons should follow them.
fn wanted(config: &Config, theme: Option<&str>) -> Option<(String, bool)> {
    (config.appearance.app_icons != "original").then(|| shown(config, theme))
}

/// The accent and mode the desktop shows.
pub(crate) fn shown(config: &Config, theme: Option<&str>) -> (String, bool) {
    let mut accent = config.appearance.accent.clone();
    let mut dark = config.appearance.dark;
    if config.appearance.follow_forge_theme {
        let theme: serde_json::Value = theme.and_then(|t| serde_json::from_str(t).ok()).unwrap_or_default();
        if let Some(a) = theme.get("accent").and_then(|a| a.as_str()) {
            accent = a.into();
        }
        dark = theme.get("dark").and_then(|d| d.as_bool()).unwrap_or(true);
    }
    (accent, dark)
}

/// Reads the settings and brings the icons up to date. Blocking.
pub fn refresh() -> bool {
    let (config, error) = Config::load();
    if error.is_some() {
        // Half-written or broken: leave what there is.
        return false;
    }
    let theme = std::fs::read_to_string(config_dir().join("theme.json")).ok();
    let want = wanted(&config, theme.as_deref());
    match apply(&Places::user(), want.as_ref().map(|(a, d)| (a.as_str(), *d))) {
        Ok(changed) => changed,
        Err(e) => {
            // The packaged icons still show.
            tracing::warn!("accent icons: {e}");
            false
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) const ACCENTS: [&str; 14] = [
        "#f4b08f", "#1f6d6b", "#ff7aa8", "#ffe600", "#0b1a6b", "#808080", "#ffffff", "#000000", "#7f8ef5", "#00ff00",
        "#ff0000", "#c9b8ff", "#8fd3a8", "#3a3a3a",
    ];

    #[test]
    fn the_white_glyph_keeps_3_to_1_on_every_tile() {
        for a in ACCENTS {
            for dark in [true, false] {
                for f in FAMILY {
                    let (from, to) = tones(parse_hex(a).unwrap(), dark, f);
                    for c in [from, to] {
                        let ratio = 1.05 / (luminance(c) + 0.05);
                        assert!(ratio >= 3.0, "{a} {dark} {}: {} {ratio:.2}", f.name, hex(c));
                        // And never so dark it's a hole in the dock.
                        assert!(luminance(c) > 0.015, "{a} {dark} {}: {}", f.name, hex(c));
                    }
                }
            }
        }
    }

    #[test]
    fn no_tile_is_olive_or_brown() {
        for a in ACCENTS {
            for dark in [true, false] {
                for f in FAMILY {
                    let (from, to) = tones(parse_hex(a).unwrap(), dark, f);
                    for c in [from, to] {
                        let (l, chroma, h) = to_oklch(c);
                        assert!(chroma < 0.03 || !(70.0..140.0).contains(&h.rem_euclid(360.0)), "{a} {dark} {}: {} olive (L {l:.2}, hue {h:.0})", f.name, hex(c));
                    }
                }
            }
        }
    }

    #[test]
    fn neighbours_in_the_dock_differ() {
        let dock = ["ingot", "prospector", "meniscus", "smithy", "music", "etch", "firebrand", "bloomery", "temper"];
        for a in ACCENTS {
            let of = |n: &str| tones(parse_hex(a).unwrap(), true, FAMILY.iter().find(|f| f.name.ends_with(n)).unwrap()).1;
            for pair in dock.windows(2) {
                let (x, y) = (of(pair[0]), of(pair[1]));
                let d: f64 = x.iter().zip(y).map(|(a, b)| (a - b).abs()).sum();
                assert!(d > 0.05, "{a}: {pair:?} {} {}", hex(x), hex(y));
            }
        }
    }

    /// Every app and game the drawings were made for has a colour.
    #[test]
    fn the_whole_set_follows_the_accent() {
        let templates = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("icons");
        for entry in std::fs::read_dir(templates).unwrap() {
            let file = entry.unwrap().file_name().into_string().unwrap();
            let name = file.trim_end_matches(".svg").trim_end_matches(".small");
            assert!(name == "folder" || FAMILY.iter().any(|f| f.name == name), "{name}");
        }
        assert_eq!(FAMILY.len(), 38);
    }

    #[test]
    fn colour_round_trip() {
        for a in ACCENTS {
            let c = parse_hex(a).unwrap();
            let (l, ch, h) = to_oklch(c);
            assert_eq!(hex(from_oklch(l, ch, h)), a);
        }
    }

    fn places(name: &str) -> Places {
        let root = std::env::temp_dir().join(format!("forge-icons-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        Places { hicolor: root.join("icons/hicolor"), manifest: root.join("state/accent-icons.json") }
    }

    #[test]
    fn writes_once_and_takes_back_only_its_own() {
        let p = places("own");
        let users = p.hicolor.join("scalable/apps/org.forgeos.etch.svg");
        write_atomic(&users, "the user's").unwrap();
        assert!(apply(&p, Some(("#f4b08f", true))).unwrap());
        assert!(!apply(&p, Some(("#F4B08F", true))).unwrap(), "same accent: nothing written");
        let files = p.hicolor.join("scalable/apps/org.forgeos.ingot.svg");
        let dusk = std::fs::read_to_string(&files).unwrap();
        assert!(!dusk.contains("@FROM@"));
        assert_eq!(std::fs::read_to_string(&users).unwrap(), "the user's");
        assert!(!p.hicolor.join("48x48/apps/org.forgeos.etch.svg").exists());

        assert!(apply(&p, Some(("#1f6d6b", false))).unwrap());
        assert_ne!(std::fs::read_to_string(&files).unwrap(), dusk);
        // Edited by the user since: theirs now.
        let code = p.hicolor.join("scalable/apps/org.forgeos.smithy.svg");
        std::fs::write(&code, "edited").unwrap();

        assert!(apply(&p, None).unwrap());
        assert!(!files.exists() && users.exists() && code.exists());
        assert!(!p.manifest.exists());
        assert!(!apply(&p, None).unwrap());
    }

    #[test]
    fn what_the_settings_ask_for() {
        let mut c = Config::default();
        assert_eq!(wanted(&c, None), Some(("#7F8EF5".into(), true)));
        assert_eq!(wanted(&c, Some(r##"{"accent":"#112233","dark":false}"##)), Some(("#112233".into(), false)));
        c.appearance.follow_forge_theme = false;
        c.appearance.accent = "#445566".into();
        assert_eq!(wanted(&c, Some(r##"{"accent":"#112233"}"##)), Some(("#445566".into(), true)));
        c.appearance.app_icons = "original".into();
        assert_eq!(wanted(&c, None), None);
        assert_eq!(parse_hex("nonsense"), None);
    }
}
