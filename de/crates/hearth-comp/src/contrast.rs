//! The contrast guard: how opaque a pane's tint has to be for its text to
//! stay readable over what is really behind it. Never an outline; the glass
//! just gets a shade denser. Sums only, so it can be tested.
//!
//! It acts only when the design's own tint would leave primary text under
//! 4.5:1, or secondary text clearly under what the reference pictures give it
//! (about 2.9:1 over the dusk sky). Once it acts it brings secondary text to
//! 4.5:1 where that can be reached.

use crate::material::Material;

/// What WCAG asks of body text.
pub const WANTED: f32 = 4.5;
/// Secondary text under this makes it act. A little under the reference's
/// ~2.9:1, so the Still Water wallpapers keep the design's tint.
pub const SECONDARY_FLOOR: f32 = 2.55;
/// Once raised, the backdrop has to be this much better than the triggers
/// before the tint comes down, so it doesn't flicker around them.
const RELEASE: f32 = 0.2;
/// Past this it would stop being glass.
pub const MAX_ALPHA: f32 = 0.93;
/// The design's inks and their secondary alphas (PROMPT.md, Colour and type).
const INK_DARK: ([f32; 3], f32) = ([243.0 / 255.0, 241.0 / 255.0, 246.0 / 255.0], 0.72);
const INK_LIGHT: ([f32; 3], f32) = ([20.0 / 255.0, 48.0 / 255.0, 47.0 / 255.0], 0.77);

fn linear(c: f32) -> f32 {
    if c <= 0.04045 { c / 12.92 } else { ((c + 0.055) / 1.055).powf(2.4) }
}

pub fn luminance(c: [f32; 3]) -> f32 {
    0.2126 * linear(c[0]) + 0.7152 * linear(c[1]) + 0.0722 * linear(c[2])
}

pub fn ratio(a: f32, b: f32) -> f32 {
    (a.max(b) + 0.05) / (a.min(b) + 0.05)
}

fn mix(under: [f32; 3], over: [f32; 3], a: f32) -> [f32; 3] {
    [0, 1, 2].map(|i| under[i] + (over[i] - under[i]) * a)
}

/// The pane's own colour: the shader's saturation, its tint, a little of the
/// sheen.
fn pane(behind: [f32; 3], m: &Material, alpha: f32) -> [f32; 3] {
    let grey = 0.213 * behind[0] + 0.715 * behind[1] + 0.072 * behind[2];
    let vivid = behind.map(|c| (grey + (c - grey) * m.saturation).clamp(0.0, 1.0));
    mix(mix(vivid, m.tint, alpha), [1.0; 3], 0.04)
}

/// The primary text's contrast on a pane of tint `alpha` over `behind`.
pub fn primary(behind: [f32; 3], m: &Material, alpha: f32, dark: bool) -> f32 {
    let ink = if dark { INK_DARK.0 } else { INK_LIGHT.0 };
    ratio(luminance(ink), luminance(pane(behind, m, alpha)))
}

/// The secondary text's contrast on a tile of that pane (white 10 % in the
/// dark, where it costs contrast).
pub fn secondary(behind: [f32; 3], m: &Material, alpha: f32, dark: bool) -> f32 {
    on_tile(behind, m, alpha, dark, if dark { INK_DARK.1 } else { INK_LIGHT.1 })
}

/// The same for ink of any strength `a`.
fn on_tile(behind: [f32; 3], m: &Material, alpha: f32, dark: bool, a: f32) -> f32 {
    let mut bg = pane(behind, m, alpha);
    let ink = if dark { INK_DARK.0 } else { INK_LIGHT.0 };
    if dark {
        bg = mix(bg, [1.0; 3], 0.10);
    }
    ratio(luminance(mix(bg, ink, a)), luminance(bg))
}

/// The tint alpha the worst of `samples` needs: 0 if the material's own is
/// enough. `raised` says the guard is already acting on this pane. A few stray
/// pixels (the worst fiftieth) don't count.
pub fn needed(samples: &[[f32; 3]], m: &Material, dark: bool, raised: bool) -> f32 {
    let a = if dark { INK_DARK.1 } else { INK_LIGHT.1 };
    guard(samples, m, dark, raised, a, SECONDARY_FLOOR)
}

/// The bar's dimmed text (temperatures, the stats' icons): the shell's ink
/// at this strength (still_water_bar.dart), and what it has to reach.
pub const PILL_DIM: f32 = 0.65;
pub const PILL_DIM_WANTED: f32 = 3.0;

/// The tint alpha a bar pill needs, its words straight on the glass (no tile):
/// 0 while the design's own tint keeps the main text at 4.5:1 and the dimmed
/// text near 3:1 (SECONDARY_FLOOR, so the Still Water wallpapers keep the
/// design's tint), else the least that gives 4.5:1 and 3:1.
pub fn needed_on_pill(samples: &[[f32; 3]], m: &Material, dark: bool, raised: bool) -> f32 {
    let Some(worst) = worst(samples, dark) else { return 0.0 };
    let ink = if dark { INK_DARK.0 } else { INK_LIGHT.0 };
    let dim = |alpha: f32| {
        let bg = pane(worst, m, alpha);
        ratio(luminance(mix(bg, ink, PILL_DIM)), luminance(bg))
    };
    let spare = if raised { RELEASE } else { 0.0 };
    if primary(worst, m, m.tint_alpha, dark) >= WANTED + spare && dim(m.tint_alpha) >= SECONDARY_FLOOR + spare {
        return 0.0;
    }
    let enough = |alpha: f32| primary(worst, m, alpha, dark) >= WANTED && dim(alpha) >= PILL_DIM_WANTED;
    least(m.tint_alpha, enough)
}

/// The least alpha from `from` to MAX_ALPHA that is `enough`, or MAX_ALPHA.
fn least(from: f32, enough: impl Fn(f32) -> bool) -> f32 {
    let (mut lo, mut hi) = (from, MAX_ALPHA.max(from));
    if !enough(hi) {
        return hi;
    }
    for _ in 0..8 {
        let mid = (lo + hi) / 2.0;
        if enough(mid) { hi = mid } else { lo = mid }
    }
    hi
}

/// The sample that reads worst (the brightest behind light text, the darkest
/// behind dark), a few stray pixels (the worst fiftieth) left out.
fn worst(samples: &[[f32; 3]], dark: bool) -> Option<[f32; 3]> {
    let mut sorted: Vec<[f32; 3]> = samples.to_vec();
    sorted.sort_by(|a, b| {
        let o = luminance(*a).total_cmp(&luminance(*b));
        if dark { o.reverse() } else { o }
    });
    sorted.get(sorted.len() / 50).copied()
}

/// The same for a widget card, where all text has to reach 4.5:1: in the
/// dark it is all the full ink, in the light its quietest (a field's hint)
/// is the secondary one.
pub fn needed_on_card(samples: &[[f32; 3]], m: &Material, dark: bool, raised: bool) -> f32 {
    guard(samples, m, dark, raised, if dark { 1.0 } else { INK_LIGHT.1 }, WANTED)
}

/// `ink` is how strong the quietest text is, `floor` what it may sink to
/// before the tint is raised.
fn guard(samples: &[[f32; 3]], m: &Material, dark: bool, raised: bool, ink: f32, floor: f32) -> f32 {
    let Some(worst) = worst(samples, dark) else { return 0.0 };
    let spare = if raised { RELEASE } else { 0.0 };
    if primary(worst, m, m.tint_alpha, dark) >= WANTED + spare && on_tile(worst, m, m.tint_alpha, dark, ink) >= floor + spare {
        return 0.0;
    }
    if on_tile(worst, m, MAX_ALPHA, dark, ink) <= WANTED {
        return MAX_ALPHA;
    }
    let (mut lo, mut hi) = (m.tint_alpha, MAX_ALPHA);
    for _ in 0..8 {
        let mid = (lo + hi) / 2.0;
        if on_tile(worst, m, mid, dark, ink) >= WANTED { hi = mid } else { lo = mid }
    }
    hi
}

/// The floor to aim for, given what it was and what the backdrop now asks:
/// up at once when it needs clearly more, down only when it needs much
/// less, so a flickering backdrop doesn't make the glass flicker.
pub fn settle(current: f32, needed: f32) -> f32 {
    if needed > current + 0.02 || needed < current - 0.08 || needed == 0.0 {
        needed
    } else {
        current
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{material::Thickness, theme::Theme};

    fn thick(dark: bool) -> Material {
        Thickness::Thick.material(&Theme { dark, ..Theme::default() })
    }

    #[test]
    fn white_behind_dark_glass_needs_more_tint() {
        let m = thick(true);
        let white = [[1.0; 3]; 100];
        let a = needed(&white, &m, true, false);
        assert!(a > m.tint_alpha && a <= MAX_ALPHA, "{a}");
        assert!(secondary(white[0], &m, a, true) >= WANTED - 0.05);
        assert!(primary(white[0], &m, a, true) >= WANTED);
        // The base tint alone would not do.
        assert!(primary(white[0], &m, m.tint_alpha, true) < WANTED);
    }

    #[test]
    fn black_behind_light_glass_needs_more_tint() {
        let m = thick(false);
        let black = [[0.0; 3]; 100];
        let a = needed(&black, &m, false, false);
        assert!(a > m.tint_alpha && a <= MAX_ALPHA, "{a}");
        assert!(secondary(black[0], &m, a, false) >= WANTED - 0.05);
    }

    /// Where panes pop up on a 1920x1080 screen: quick settings, launcher,
    /// toasts, the centre, the power menu, the dock's menu, the OSD.
    const PLACES: [[u32; 4]; 10] = [
        [1522, 62, 383, 430],
        [620, 250, 680, 588],
        [1500, 56, 406, 344],
        [700, 50, 520, 650],
        [700, 350, 520, 350],
        [640, 780, 260, 200],
        [800, 880, 320, 100],
        // The shortcut panel, the switcher and the widget board.
        [570, 193, 780, 694],
        [680, 474, 560, 132],
        [14, 62, 400, 1006],
    ];

    /// The Still Water wallpapers leave the design's tint alone: dark glass
    /// over dusk and night, light over dawn and day.
    #[test]
    fn still_water_keeps_the_design() {
        for (name, dark) in [("dawn", false), ("day", false), ("dusk", true), ("night", true)] {
            let path = format!("{}/../../session/wallpapers/ForgeStillWater/contents/times/{name}.jpg", env!("CARGO_MANIFEST_DIR"));
            let picture = image::open(path).unwrap().resize_exact(480, 270, image::imageops::FilterType::Triangle);
            // Sigma 20 on the screen, at a quarter of its size.
            let picture = picture.blur(5.0).to_rgb8();
            for place in PLACES {
                let [x, y, w, h] = place.map(|v| v / 4);
                let part = image::imageops::crop_imm(&picture, x, y, w, h).to_image();
                let probe = image::imageops::resize(&part, 16, 16, image::imageops::FilterType::Triangle);
                let samples: Vec<[f32; 3]> = probe.pixels().map(|p| p.0.map(|c| c as f32 / 255.0)).collect();
                assert_eq!(needed(&samples, &thick(dark), dark, false), 0.0, "{name} at {place:?}");
            }
            // The bar's three pills, on the picture's own side of the mode.
            for place in [[14u32, 12, 90, 38], [878, 12, 180, 38], [1520, 12, 386, 38]] {
                let [x, y, w, h] = place.map(|v| v / 4);
                let part = image::imageops::crop_imm(&picture, x, y, w, h.max(1)).to_image();
                let probe = image::imageops::resize(&part, 16, 16, image::imageops::FilterType::Triangle);
                let samples: Vec<[f32; 3]> = probe.pixels().map(|p| p.0.map(|c| c as f32 / 255.0)).collect();
                let thin = Thickness::Thin.material(&Theme { dark, ..Theme::default() });
                assert_eq!(needed_on_pill(&samples, &thin, dark, false), 0.0, "{name} pill at {place:?}");
            }
        }
    }

    /// Over the sunlit pink of the dusk wallpaper a card's glass is a shade
    /// denser, a pane's isn't; over a dark backdrop neither is.
    #[test]
    fn a_card_asks_more_than_a_pane() {
        let m = Thickness::Thin.material(&Theme { dark: true, ..Theme::default() });
        let pink = [[0.8, 0.52, 0.5]; 64];
        let a = needed_on_card(&pink, &m, true, false);
        assert!(a > m.tint_alpha && a < MAX_ALPHA, "{a}");
        assert!(on_tile(pink[0], &m, a, true, 1.0) >= WANTED - 0.05);
        assert_eq!(needed_on_card(&[[0.1, 0.1, 0.2]; 64], &m, true, false), 0.0);
    }

    #[test]
    fn a_pill_on_the_wrong_picture_reads() {
        // Light mode over the night sky, dark mode over the day sky, and
        // both over mid grey.
        for (behind, dark) in [([0.10, 0.13, 0.25], false), ([0.60, 0.80, 0.92], true), ([0.5, 0.5, 0.5], false), ([0.5, 0.5, 0.5], true)] {
            let m = Thickness::Thin.material(&Theme { dark, ..Theme::default() });
            let ink = if dark { INK_DARK.0 } else { INK_LIGHT.0 };
            let read = |a: f32| {
                let bg = pane(behind, &m, a);
                (primary(behind, &m, a, dark), ratio(luminance(mix(bg, ink, PILL_DIM)), luminance(bg)))
            };
            let a = needed_on_pill(&[behind; 64], &m, dark, false);
            let (main, dim) = read(a.max(m.tint_alpha));
            assert!(main >= WANTED && dim >= PILL_DIM_WANTED, "{behind:?} {dark}: {a} {main} {dim}");
            // And no denser than it has to be.
            if a > 0.0 {
                let (main, dim) = read(a - 0.02);
                assert!(main < WANTED || dim < PILL_DIM_WANTED, "{behind:?} {dark}: {a}");
            }
        }
    }

    #[test]
    fn a_pill_on_the_right_picture_keeps_the_design() {
        for (behind, dark) in [([0.10, 0.13, 0.25], true), ([0.60, 0.80, 0.92], false)] {
            let m = Thickness::Thin.material(&Theme { dark, ..Theme::default() });
            assert_eq!(needed_on_pill(&[behind; 64], &m, dark, false), 0.0, "{behind:?}");
        }
        assert_eq!(needed_on_pill(&[], &thick(true), true, false), 0.0);
    }

    #[test]
    fn calm_backdrops_keep_the_design() {
        assert_eq!(needed(&[[0.1, 0.1, 0.2]; 64], &thick(true), true, false), 0.0);
        assert_eq!(needed(&[[0.8, 0.85, 0.9]; 64], &thick(false), false, false), 0.0);
        assert_eq!(needed(&[], &thick(true), true, false), 0.0);
        // One bright speck isn't a bright backdrop.
        let mut speck = [[0.05; 3]; 256];
        speck[0] = [1.0; 3];
        assert_eq!(needed(&speck, &thick(true), true, false), 0.0);
    }

    #[test]
    fn hovering_around_the_threshold_does_not_flicker() {
        let m = thick(true);
        // The dimmest grey that makes it act.
        let edge = (0..=1000).map(|i| i as f32 / 1000.0).find(|&v| needed(&[[v; 3]; 64], &m, true, false) > 0.0).unwrap();
        let mut tint = 0.0;
        let mut changes = 0;
        for i in 0..20 {
            let v = edge + if i % 2 == 0 { 0.005 } else { -0.005 };
            let next = settle(tint, needed(&[[v; 3]; 64], &m, true, tint > 0.0));
            changes += (next != tint) as u32;
            tint = next;
        }
        assert_eq!(changes, 1);
        // Clearly better lets it go.
        assert_eq!(settle(tint, needed(&[[0.1; 3]; 64], &m, true, true)), 0.0);
    }

    #[test]
    fn small_changes_do_not_move_the_tint() {
        assert_eq!(settle(0.0, 0.7), 0.7);
        assert_eq!(settle(0.7, 0.71), 0.7);
        assert_eq!(settle(0.7, 0.66), 0.7);
        assert_eq!(settle(0.7, 0.75), 0.75);
        assert_eq!(settle(0.7, 0.55), 0.55);
    }
}

/// The lock and login screens' shade over the wallpaper (lockview.rs's Veil):
/// its strength `y` of the way down the screen.
fn veil_at(y: f32, dark: bool) -> f32 {
    let mix = |a: f32, b: f32, t: f32| a + (b - a) * t.clamp(0.0, 1.0);
    match (dark, y) {
        (true, y) if y < 0.45 => mix(0.32, 0.0, y / 0.45),
        (true, y) => mix(0.0, 0.25, (y - 0.45) / 0.55),
        (false, y) => mix(0.15, 0.0, y / 0.5),
    }
}

/// The two inks of words straight on the wallpaper (lockview.rs), and the two
/// shades that go behind them: relative luminance for the inks, encoded
/// values for the shades.
const BARE_LIGHT: f32 = 0.89;
const BARE_DARK: f32 = 0.027;
const BARE_SHADE_DARK: f32 = 0.055;
const BARE_SHADE_LIGHT: f32 = 1.0;

fn encode(l: f32) -> f32 {
    if l <= 0.0031308 { l * 12.92 } else { 1.055 * l.powf(1.0 / 2.4) - 0.055 }
}

/// What is behind words in that ink, encoded, where the wallpaper's relative
/// luminance is `luma`, `y` of the way down, under the ink's own veil.
/// Blending is done on the encoded values.
fn veiled(luma: f32, y: f64, ink_light: bool) -> f32 {
    let veil = veil_at(y as f32, ink_light);
    encode(luma) * (1.0 - veil) + if ink_light { BARE_SHADE_DARK } else { BARE_SHADE_LIGHT } * veil
}

/// Words on the wallpaper: what is behind them, where down the screen they
/// are, and the contrast they need.
#[derive(Clone, Copy, Debug)]
pub struct Behind {
    /// On average: what the ink is chosen by.
    pub mean: f32,
    /// The brightest there, for light ink, and the darkest, for dark: what
    /// the shade is made for.
    pub for_light: f32,
    pub for_dark: f32,
    pub y: f64,
    /// How much of the screen they take, to weigh them against each other.
    pub area: f32,
    pub floor: f32,
}

/// The ink for words that go together: the one that stands out better from
/// everything behind them. True is light.
pub fn light_ink(words: &[Behind]) -> bool {
    let area: f32 = words.iter().map(|w| w.area).sum();
    let stands = |light: bool| {
        let behind = words.iter().map(|w| linear(veiled(w.mean, w.y, light)) * w.area).sum::<f32>() / area.max(f32::MIN_POSITIVE);
        ratio(if light { BARE_LIGHT } else { BARE_DARK }, behind)
    };
    stands(true) >= stands(false)
}

/// How much shade words in that ink need to stand out by their floor: 0 where
/// they do already.
pub fn shade_needed(w: Behind, ink_light: bool) -> f32 {
    let under = veiled(if ink_light { w.for_light } else { w.for_dark }, w.y, ink_light);
    let (ink, shade) = if ink_light { (BARE_LIGHT, BARE_SHADE_DARK) } else { (BARE_DARK, BARE_SHADE_LIGHT) };
    let wanted = if ink_light { (ink + 0.05) / w.floor - 0.05 } else { w.floor * (ink + 0.05) - 0.05 };
    let wanted = encode(wanted.clamp(0.0, 1.0));
    let short = if ink_light { under > wanted } else { under < wanted };
    if !short || (shade - under).abs() < 1e-3 {
        return 0.0;
    }
    ((wanted - under) / (shade - under)).clamp(0.0, 0.75)
}

#[cfg(test)]
mod shade_tests {
    use super::*;

    fn behind(luma: f32, floor: f32) -> Behind {
        Behind { mean: luma, for_light: luma, for_dark: luma, y: 0.3, area: 1.0, floor }
    }

    #[test]
    fn the_ink_that_stands_out_better() {
        assert!(light_ink(&[behind(0.03, 4.5)]));
        assert!(!light_ink(&[behind(0.8, 4.5)]));
        // A small bright line under a large dark sky: one ink for both, by
        // what most of the words are on.
        let sky = Behind { area: 9.0, ..behind(0.05, 3.0) };
        assert!(light_ink(&[sky, behind(0.5, 4.5)]));
    }

    #[test]
    fn shade_only_where_the_ink_would_be_lost() {
        assert_eq!(shade_needed(behind(0.05, 4.5), true), 0.0);
        assert_eq!(shade_needed(behind(0.8, 4.5), false), 0.0);
        for luma in [0.3, 0.4, 0.9] {
            assert!(shade_needed(behind(luma, 4.5), true) > 0.0, "white on {luma}");
        }
        assert!(shade_needed(behind(0.1, 4.5), false) > 0.0);
    }
}
