//! Colours from a wallpaper, Material 3 style: the image is shrunk to at most
//! 128 px, quantised (Celebi), scored for the colour that best represents it
//! (the "source"), and light and dark schemes are made from that. Also says
//! whether the picture is mostly dark (to suggest dark mode).
//!
//! Results are cached in ~/.cache/forge/wallpapers/ by the file's path, size
//! and date (hashing a 4K picture's bytes every time would cost more than
//! the cache saves), so a second look is a small JSON read.

use std::path::{Path, PathBuf};

use material_colors::color::Argb;
use material_colors::quantize::{Quantizer, QuantizerCelebi};
use material_colors::score::Score;
use material_colors::theme::ThemeBuilder;
use serde::{Deserialize, Serialize};

/// A few roles of a Material 3 scheme, as "#rrggbb".
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct Scheme {
    pub primary: String,
    pub secondary: String,
    pub tertiary: String,
    pub surface: String,
    pub on_surface: String,
    pub outline: String,
}

#[derive(Serialize, Deserialize, Debug, Clone, PartialEq, Default)]
pub struct Palette {
    /// The colour that best represents the picture.
    pub source: String,
    /// Its hue, 0-360 (for theme.json's tintHue).
    pub hue: f64,
    /// Most of the picture is dark (mean luminance under 0.4).
    pub mostly_dark: bool,
    pub light: Scheme,
    pub dark: Scheme,
}

fn hex(c: Argb) -> String {
    format!("#{:02x}{:02x}{:02x}", c.red, c.green, c.blue)
}

fn scheme(s: &material_colors::scheme::Scheme) -> Scheme {
    Scheme {
        primary: hex(s.primary),
        secondary: hex(s.secondary),
        tertiary: hex(s.tertiary),
        surface: hex(s.surface),
        on_surface: hex(s.on_surface),
        outline: hex(s.outline),
    }
}

/// The palette of RGBA pixels (transparent ones are skipped).
pub fn from_rgba(rgba: &[u8]) -> Palette {
    let mut pixels = Vec::with_capacity(rgba.len() / 4);
    let mut lum = 0.0;
    for p in rgba.chunks_exact(4) {
        if p[3] < 128 {
            continue;
        }
        pixels.push(Argb::new(255, p[0], p[1], p[2]));
        lum += (0.2126 * p[0] as f64 + 0.7152 * p[1] as f64 + 0.0722 * p[2] as f64) / 255.0;
    }
    let mostly_dark = pixels.is_empty() || lum / (pixels.len() as f64) < 0.4;
    let counts = QuantizerCelebi::quantize(&pixels, 128).color_to_count;
    // Forge's own accent when nothing in the picture is colourful enough.
    let fallback = Argb::new(255, 0x7f, 0x8e, 0xf5);
    let source = Score::score(&counts, Some(4), Some(fallback), None).first().copied().unwrap_or(fallback);
    let theme = ThemeBuilder::with_source(source).build();
    let hue = material_colors::hct::Hct::new(source).get_hue();
    Palette { source: hex(source), hue, mostly_dark, light: scheme(&theme.schemes.light), dark: scheme(&theme.schemes.dark) }
}

/// The palette of an image file (PNG, JPEG or WebP), shrunk first.
pub fn from_image(path: &Path) -> Result<Palette, String> {
    let img = image::ImageReader::open(path)
        .map_err(|e| format!("{}: {e}", path.display()))?
        .with_guessed_format()
        .map_err(|e| e.to_string())?
        .decode()
        .map_err(|e| format!("{}: {e}", path.display()))?;
    let small = img.thumbnail(128, 128).to_rgba8();
    Ok(from_rgba(small.as_raw()))
}

pub fn cache_dir() -> PathBuf {
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default();
    std::env::var_os("XDG_CACHE_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".cache")).join("forge/wallpapers")
}

/// A stable cache name for a file: its path, size and date.
pub fn file_key(path: &Path) -> Option<String> {
    let meta = std::fs::metadata(path).ok()?;
    let stamp = meta.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_secs();
    let text = format!("{}|{}|{stamp}", path.display(), meta.len());
    // FNV-1a.
    let h = text.bytes().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ b as u64).wrapping_mul(0x0100_0000_01b3));
    Some(format!("{h:016x}"))
}

/// The palette of a file, from the cache when it's there.
pub fn for_file(path: &Path) -> Result<Palette, String> {
    let key = file_key(path).ok_or_else(|| format!("{}: can't read it", path.display()))?;
    let cached = cache_dir().join(format!("palette-{key}.json"));
    if let Some(p) = std::fs::read_to_string(&cached).ok().and_then(|t| serde_json::from_str(&t).ok()) {
        return Ok(p);
    }
    let p = from_image(path)?;
    if std::fs::create_dir_all(cache_dir()).is_ok() {
        let tmp = cached.with_extension(format!("tmp{}", std::process::id()));
        if std::fs::write(&tmp, serde_json::to_string(&p).unwrap_or_default()).is_ok() {
            let _ = std::fs::rename(&tmp, &cached);
        }
    }
    Ok(p)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn solid(r: u8, g: u8, b: u8) -> Vec<u8> {
        [r, g, b, 255].repeat(64 * 64)
    }

    fn rgb(h: &str) -> (i32, i32, i32) {
        let v = |i: usize| i32::from_str_radix(&h[i..i + 2], 16).unwrap();
        (v(1), v(3), v(5))
    }

    #[test]
    fn a_red_picture_gives_a_red_source() {
        let p = from_rgba(&solid(240, 80, 80));
        let (r, g, b) = rgb(&p.source);
        assert!(r > g + 60 && r > b + 60, "{}", p.source);
        assert!(p.hue < 40.0 || p.hue > 330.0, "{}", p.hue);
        assert!(!p.mostly_dark);
    }

    #[test]
    fn the_colourful_part_wins_over_grey() {
        // Three quarters grey, a quarter teal: the source is the teal.
        let mut px = [120u8, 120, 120, 255].repeat(48 * 64);
        px.extend([20u8, 170, 150, 255].repeat(16 * 64));
        let p = from_rgba(&px);
        let (r, g, b) = rgb(&p.source);
        assert!(g > r + 40 && b > r + 30, "{}", p.source);
    }

    #[test]
    fn dark_pictures_are_dark() {
        assert!(from_rgba(&solid(18, 20, 40)).mostly_dark);
        assert!(!from_rgba(&solid(230, 230, 240)).mostly_dark);
    }

    #[test]
    fn schemes_have_readable_surfaces() {
        let p = from_rgba(&solid(60, 90, 200));
        // Dark surfaces are dark, light ones light.
        assert!(rgb(&p.dark.surface).0 < 60 && rgb(&p.light.surface).0 > 200, "{p:?}");
    }

    #[test]
    fn grey_falls_back_to_forge() {
        let p = from_rgba(&solid(128, 128, 128));
        assert_eq!(p.source, "#7f8ef5");
    }

    #[test]
    fn files_are_cached() {
        let dir = std::env::temp_dir().join(format!("forge-palette-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        // SAFETY: tests in this crate don't read XDG_CACHE_HOME concurrently with this one changing it.
        unsafe { std::env::set_var("XDG_CACHE_HOME", dir.join("cache")) };
        let file = dir.join("w.png");
        image::RgbaImage::from_raw(64, 64, solid(30, 160, 90)).unwrap().save(&file).unwrap();
        let first = for_file(&file).unwrap();
        assert_eq!(std::fs::read_dir(dir.join("cache/forge/wallpapers")).unwrap().count(), 1);
        assert_eq!(for_file(&file).unwrap(), first);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
