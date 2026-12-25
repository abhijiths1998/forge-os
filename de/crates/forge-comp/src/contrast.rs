//! The contrast guard: how opaque a pane's tint has to be for its text to
//! keep 4.5:1 over what is really behind it. Never an outline; the glass
//! just gets a shade denser. Sums only, so it can be tested.

use crate::material::Material;

/// What WCAG asks of body text.
pub const WANTED: f32 = 4.5;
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

/// The secondary text's contrast on a pane of tint `alpha` over `behind`,
/// on a tile (white 10 % in the dark, where it costs contrast).
pub fn secondary(behind: [f32; 3], m: &Material, alpha: f32, dark: bool) -> f32 {
    // The pane shader's saturation, its tint, a little of the sheen.
    let grey = 0.213 * behind[0] + 0.715 * behind[1] + 0.072 * behind[2];
    let vivid = behind.map(|c| (grey + (c - grey) * m.saturation).clamp(0.0, 1.0));
    let mut bg = mix(mix(vivid, m.tint, alpha), [1.0; 3], 0.04);
    let (ink, a) = if dark { INK_DARK } else { INK_LIGHT };
    if dark {
        bg = mix(bg, [1.0; 3], 0.10);
    }
    ratio(luminance(mix(bg, ink, a)), luminance(bg))
}

/// The tint alpha the worst of `samples` needs: 0 if the material's own is
/// enough. A few stray pixels (the worst fiftieth) don't count.
pub fn needed(samples: &[[f32; 3]], m: &Material, dark: bool) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let mut sorted: Vec<[f32; 3]> = samples.to_vec();
    // Worst first: the brightest behind light text, the darkest behind dark.
    sorted.sort_by(|a, b| {
        let o = luminance(*a).total_cmp(&luminance(*b));
        if dark { o.reverse() } else { o }
    });
    let worst = sorted[sorted.len() / 50];
    if secondary(worst, m, m.tint_alpha, dark) >= WANTED {
        return 0.0;
    }
    let (mut lo, mut hi) = (m.tint_alpha, MAX_ALPHA);
    for _ in 0..8 {
        let mid = (lo + hi) / 2.0;
        if secondary(worst, m, mid, dark) >= WANTED { hi = mid } else { lo = mid }
    }
    hi
}

/// The floor to aim for, given what it was and what the backdrop now asks:
/// up at once when it needs clearly more, down only when it needs much
/// less, so a flickering backdrop doesn't make the glass flicker.
pub fn settle(current: f32, needed: f32) -> f32 {
    if needed > current + 0.02 || needed < current - 0.08 || (needed == 0.0 && current > 0.0 && current < 0.6) {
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
        let a = needed(&white, &m, true);
        assert!(a > m.tint_alpha && a <= MAX_ALPHA, "{a}");
        assert!(secondary(white[0], &m, a, true) >= WANTED - 0.05);
        // The base tint alone would not do.
        assert!(secondary(white[0], &m, m.tint_alpha, true) < WANTED);
    }

    #[test]
    fn black_behind_light_glass_needs_more_tint() {
        let m = thick(false);
        let black = [[0.0; 3]; 100];
        let a = needed(&black, &m, false);
        assert!(a > m.tint_alpha && a <= MAX_ALPHA, "{a}");
        assert!(secondary(black[0], &m, a, false) >= WANTED - 0.05);
    }

    #[test]
    fn calm_backdrops_keep_the_design() {
        assert_eq!(needed(&[[0.1, 0.1, 0.2]; 64], &thick(true), true), 0.0);
        assert_eq!(needed(&[[0.8, 0.85, 0.9]; 64], &thick(false), false), 0.0);
        assert_eq!(needed(&[], &thick(true), true), 0.0);
        // One bright speck isn't a bright backdrop.
        let mut speck = [[0.05; 3]; 256];
        speck[0] = [1.0; 3];
        assert_eq!(needed(&speck, &thick(true), true), 0.0);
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
