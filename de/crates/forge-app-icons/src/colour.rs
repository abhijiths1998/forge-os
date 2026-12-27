//! A brand colour made into a tile's two tones, always dark enough for the
//! white glyph: the rule of hearth-daemon's icons.rs (`under_white`).

type Rgb = [f64; 3];

/// White on either end of a tile's gradient is at least this.
pub const MIN_CONTRAST: f64 = 3.0;

fn linear(c: f64) -> f64 {
    if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) }
}

fn encoded(c: f64) -> f64 {
    if c <= 0.0031308 { c * 12.92 } else { 1.055 * c.powf(1.0 / 2.4) - 0.055 }
}

/// WCAG relative luminance of an sRGB colour.
fn luminance(c: Rgb) -> f64 {
    0.2126 * linear(c[0]) + 0.7152 * linear(c[1]) + 0.0722 * linear(c[2])
}

/// sRGB to (lightness, chroma, hue in degrees).
fn to_oklch(c: Rgb) -> (f64, f64, f64) {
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

fn unit(c: [u8; 3]) -> Rgb {
    c.map(|v| f64::from(v) / 255.0)
}

/// WCAG contrast of white on `c`.
pub fn contrast_with_white(c: [u8; 3]) -> f64 {
    1.05 / (luminance(unit(c)) + 0.05)
}

/// A tile's `from` and `to` for a brand colour. The hue stays; very dark
/// brands are lifted so the tile is never a hole in the dock, pale ones
/// darkened until the glyph reads.
pub fn tile_colours(brand: [u8; 3]) -> ([u8; 3], [u8; 3]) {
    let (l, c, h) = to_oklch(unit(brand));
    let grey = c < 0.025;
    let chroma = if grey { c } else { c.min(0.16) };
    let mid = l.clamp(0.42, 0.62);
    let stop = |light, chroma| under_white(light, chroma, h).map(|v| (v * 255.0).round() as u8);
    (stop(mid + 0.065, chroma * 0.9), stop(mid - 0.055, chroma))
}
