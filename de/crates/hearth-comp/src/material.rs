//! The glass material's numbers (docs/design/still-water: the table in
//! PROMPT.md, s.css and g.js), how the theme's knobs scale them, and the
//! sums behind the blur and the shadows. No GL here, so it can be tested.
//! Lengths are logical pixels.

use crate::theme::Theme;

/// How thick a pane is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Thickness {
    /// Panel pills, dock, small widgets.
    Thin,
    /// Windows.
    Regular,
    /// Launcher, quick settings, menus, notifications.
    Thick,
}

pub const THICKNESSES: [Thickness; 3] = [Thickness::Thin, Thickness::Regular, Thickness::Thick];

/// The knobs' defaults: at these the table below is used as it is.
pub mod defaults {
    pub const BLUR: f32 = 7.0;
    pub const SATURATION: f32 = 1.45;
    pub const LENS_WIDTH: f32 = 2.4;
    pub const LENS_STRENGTH: f32 = 10.0;
    pub const BEVEL: f32 = 7.0;
    pub const GRAIN: f32 = 0.0;
    pub const WINDOW_OPACITY: f32 = 42.0;
    pub const MENU_OPACITY: f32 = 50.0;
}

/// CSS alpha stops, (position, alpha), of the two white gradients.
pub const SHEEN_ANGLE: f32 = 165.0;
pub const SHEEN: [(f32, f32); 2] = [(0.0, 0.13), (0.38, 0.02)];
pub const RIM_ANGLE: f32 = 150.0;
pub const RIM: [(f32, f32); 4] = [(0.0, 0.85), (0.28, 0.16), (0.62, 0.07), (1.0, 0.42)];
/// s.css says 1.3 px of padding; the browser draws the pictures' rim a shade
/// over one pixel wide, and the pictures win.
pub const RIM_WIDTH: f32 = 1.1;
/// An unfocused window keeps this much of its rim light and shadow.
pub const UNFOCUSED_RIM: f32 = 0.55;
pub const UNFOCUSED_SHADOW: f32 = 0.6;

/// One pane's numbers.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Material {
    pub sigma: f32,
    /// The lens: how far in from the rim it works, and its largest bend.
    pub band: f32,
    pub bend: f32,
    pub tint: [f32; 3],
    pub tint_alpha: f32,
    pub saturation: f32,
    /// Rim light, 1 as designed.
    pub rim: f32,
    /// Peak to peak of the dither, in 0-1 colour.
    pub grain: f32,
    /// How dark the theme is, 0 to 1 (the pale light is warmed in the dark).
    pub darkness: f32,
}

/// The inset glow along the bottom edge (CSS `inset 0 y blur spread`).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Glow {
    pub y: f32,
    pub blur: f32,
    pub spread: f32,
    pub alpha: f32,
}

/// One CSS drop shadow (`0 y blur spread`).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Shadow {
    pub y: f32,
    pub blur: f32,
    pub spread: f32,
    pub alpha: f32,
}

/// rgba(10, 14, 34): navy, never black.
pub const SHADOW_COLOUR: [f32; 3] = [10.0 / 255.0, 14.0 / 255.0, 34.0 / 255.0];

impl Thickness {
    pub fn material(self, t: &Theme) -> Material {
        let (sigma, band, bend, dark, light) = match self {
            Thickness::Thin => (5.0, 13.0, 34.0, 0.20, 0.34),
            Thickness::Regular => (15.0, 24.0, 64.0, 0.42, 0.50),
            Thickness::Thick => (20.0, 24.0, 64.0, 0.50, 0.56),
        };
        let opacity = match self {
            Thickness::Regular => t.window_opacity / defaults::WINDOW_OPACITY,
            _ => t.menu_opacity / defaults::MENU_OPACITY,
        };
        let c = |v: f32| v / 255.0;
        Material {
            sigma: sigma * t.blur / defaults::BLUR,
            band: band * t.lens_width / defaults::LENS_WIDTH,
            bend: bend * t.lens_strength / defaults::LENS_STRENGTH,
            tint: [(244.0, 24.0), (249.0, 28.0), (246.0, 52.0)].map(|(l, d)| c(l + (d - l) * t.darkness())),
            tint_alpha: ((light + (dark - light) * t.darkness()) * opacity).clamp(0.0, 0.97),
            saturation: t.saturation,
            rim: t.bevel / defaults::BEVEL,
            grain: 0.008 + t.grain * 0.004,
            darkness: t.darkness(),
        }
    }

    pub fn glow(self) -> Glow {
        match self {
            Thickness::Thin => Glow { y: -8.0, blur: 14.0, spread: -10.0, alpha: 0.30 },
            _ => Glow { y: -14.0, blur: 26.0, spread: -18.0, alpha: 0.28 },
        }
    }

    /// The large soft shadow and, for thicker glass, the small contact one.
    pub fn shadows(self) -> [Shadow; 2] {
        match self {
            Thickness::Thin => [Shadow { y: 8.0, blur: 26.0, spread: -8.0, alpha: 0.32 }, Shadow { y: 0.0, blur: 0.0, spread: 0.0, alpha: 0.0 }],
            _ => [Shadow { y: 18.0, blur: 50.0, spread: -12.0, alpha: 0.42 }, Shadow { y: 2.0, blur: 8.0, spread: 0.0, alpha: 0.12 }],
        }
    }
}

impl Shadow {
    /// How far it reaches past the pane's sides and above and below it
    /// (three sigmas; a CSS blur radius is two).
    pub fn reach(&self) -> (f32, f32, f32) {
        if self.alpha <= 0.0 {
            return (0.0, 0.0, 0.0);
        }
        let r = (self.blur * 1.5 + self.spread).max(0.0);
        (r, (r - self.y).max(0.0), (r + self.y).max(0.0))
    }
}

/// (side, top, bottom) margins a pane's shadows need around it.
pub fn shadow_margins(shadows: &[Shadow]) -> (i32, i32, i32) {
    let m = shadows.iter().map(Shadow::reach).fold((0.0f32, 0.0f32, 0.0f32), |a, b| (a.0.max(b.0), a.1.max(b.1), a.2.max(b.2)));
    (m.0.ceil() as i32, m.1.ceil() as i32, m.2.ceil() as i32)
}

/// Where a pixel is along a CSS `linear-gradient(<angle>deg, …)` over a
/// w×h box, `p` from the box's centre (y down): 0 at the start, 1 at the
/// end. The gradient line is |w·sin a| + |h·cos a| long, so the corners are
/// exactly 0 and 1 whatever the box's shape. The shaders do the same.
#[cfg(test)]
pub fn gradient_t(angle: f32, w: f32, h: f32, p: (f32, f32)) -> f32 {
    let (dx, dy) = gradient_dir(angle);
    let len = (w * dx).abs() + (h * dy).abs();
    (p.0 * dx + p.1 * dy) / len.max(1e-3) + 0.5
}

pub fn gradient_dir(angle: f32) -> (f32, f32) {
    let a = angle.to_radians();
    (a.sin(), -a.cos())
}

/// The alpha at `t` of CSS stops (the ends extend).
#[cfg(test)]
pub fn stops_alpha(stops: &[(f32, f32)], t: f32) -> f32 {
    let mut last = stops[0];
    if t <= last.0 {
        return last.1;
    }
    for &(p, a) in &stops[1..] {
        if t <= p {
            return last.1 + (a - last.1) * (t - last.0) / (p - last.0);
        }
        last = (p, a);
    }
    last.1
}

/// How a Gaussian of `sigma` screen pixels is made: the picture halved
/// `levels` times, then blurred across and down by `low_sigma` pixels of
/// that size. The halving (boxes) and the bilinear scaling back up blur a
/// little themselves; `low_sigma` leaves room for that.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct BlurPlan {
    pub levels: usize,
    pub low_sigma: f32,
}

/// The widest blur one pass does (its 16 texels either side are 3 sigmas).
pub const PASS_SIGMA: f32 = 5.3;
pub const MAX_LEVELS: usize = 5;

pub fn blur_plan(sigma: f32) -> BlurPlan {
    let mut levels = 0;
    loop {
        let f = (1u32 << levels) as f32;
        // Variances: the boxes (f²-1)/12, the upscale's triangle f²/6.
        let own = if levels == 0 { 0.0 } else { (f * f - 1.0) / 12.0 + f * f / 6.0 };
        let low = (sigma * sigma - own).max(0.0).sqrt() / f;
        if low <= PASS_SIGMA || levels == MAX_LEVELS {
            return BlurPlan { levels, low_sigma: low.clamp(0.1, PASS_SIGMA) };
        }
        levels += 1;
    }
}

/// The pane shader's saturation and the warming of pale light in the dark.
#[cfg(test)]
pub fn warm(b: [f32; 3], saturation: f32, darkness: f32) -> [f32; 3] {
    let smooth = |a: f32, z: f32, x: f32| {
        let t = ((x - a) / (z - a)).clamp(0.0, 1.0);
        t * t * (3.0 - 2.0 * t)
    };
    let grey = 0.213 * b[0] + 0.715 * b[1] + 0.072 * b[2];
    let mut c = b.map(|v| (grey + (v - grey) * saturation).clamp(0.0, 1.0));
    let pale = smooth(0.75, 0.92, grey) * (1.0 - smooth(0.35, 0.6, b[0] - b[2])) * darkness;
    c[1] = (c[1] - pale * (c[0] - c[2]).max(0.0) * 0.35).max(0.0);
    c
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The dusk sun behind a window: a warm glow, not an olive one. The sky
    /// around it and the pure colours are left as the design has them.
    #[test]
    fn the_sun_stays_warm_through_glass() {
        let m = Thickness::Regular.material(&Theme::default());
        let through = |rgb: [f32; 3]| {
            let c = warm(rgb.map(|v| v / 255.0), m.saturation, 1.0);
            [0, 1, 2].map(|i| c[i] * 255.0 * (1.0 - m.tint_alpha) + m.tint[i] * 255.0 * m.tint_alpha)
        };
        let [r, g, b] = through([254.0, 239.0, 206.0]);
        assert!(r - g > 15.0 && g > b, "{r} {g} {b}");
        for same in [[212.0, 175.0, 173.0], [220.0, 154.0, 146.0], [255.0, 255.0, 255.0], [255.0, 255.0, 0.0]] {
            let c = same.map(|v: f32| v / 255.0);
            let grey = 0.213 * c[0] + 0.715 * c[1] + 0.072 * c[2];
            let plain = c.map(|v| (grey + (v - grey) * m.saturation).clamp(0.0, 1.0));
            let got = warm(c, m.saturation, 1.0);
            assert!((0..3).all(|i| (got[i] - plain[i]).abs() < 0.004), "{same:?} {got:?}");
        }
    }

    #[test]
    fn defaults_give_the_table() {
        let dark = Theme::default();
        let light = Theme { dark: false, ..Theme::default() };
        let thin = Thickness::Thin.material(&dark);
        assert_eq!((thin.sigma, thin.band, thin.bend, thin.tint_alpha), (5.0, 13.0, 34.0, 0.20));
        let regular = Thickness::Regular.material(&dark);
        assert_eq!((regular.sigma, regular.band, regular.bend, regular.tint_alpha), (15.0, 24.0, 64.0, 0.42));
        let thick = Thickness::Thick.material(&light);
        assert_eq!((thick.sigma, thick.tint_alpha), (20.0, 0.56));
        assert_eq!((regular.saturation, regular.rim), (1.45, 1.0));
        assert!(regular.grain < 0.01);
    }

    #[test]
    fn knobs_scale_the_table() {
        let t = Theme { blur: 14.0, lens_width: 1.2, lens_strength: 5.0, bevel: 14.0, window_opacity: 84.0, menu_opacity: 25.0, ..Theme::default() };
        let regular = Thickness::Regular.material(&t);
        assert_eq!((regular.sigma, regular.band, regular.bend, regular.rim), (30.0, 12.0, 32.0, 2.0));
        assert!((regular.tint_alpha - 0.84).abs() < 1e-6);
        assert!((Thickness::Thin.material(&t).tint_alpha - 0.10).abs() < 1e-6);
        assert!((Thickness::Thick.material(&t).tint_alpha - 0.25).abs() < 1e-6);
        let solid = Theme { window_opacity: 100.0, ..Theme::default() };
        assert!(Thickness::Regular.material(&solid).tint_alpha <= 0.97);
    }

    #[test]
    fn gradients_follow_css() {
        // Wide pill or tall window: the start and end corners are 0 and 1.
        for (w, h) in [(400.0, 38.0), (1010.0, 640.0), (50.0, 300.0)] {
            assert!(gradient_t(150.0, w, h, (-w / 2.0, -h / 2.0)).abs() < 1e-4);
            assert!((gradient_t(150.0, w, h, (w / 2.0, h / 2.0)) - 1.0).abs() < 1e-4);
            assert!((gradient_t(165.0, w, h, (0.0, 0.0)) - 0.5).abs() < 1e-4);
        }
        // Straight down is 180deg.
        assert!((gradient_t(180.0, 100.0, 40.0, (30.0, 10.0)) - 0.75).abs() < 1e-4);
        assert_eq!(stops_alpha(&RIM, -1.0), 0.85);
        assert!((stops_alpha(&RIM, 0.28) - 0.16).abs() < 1e-6);
        assert!((stops_alpha(&RIM, 0.14) - 0.505).abs() < 1e-4);
        assert_eq!(stops_alpha(&RIM, 2.0), 0.42);
        assert_eq!(stops_alpha(&SHEEN, 0.7), 0.02);
    }

    #[test]
    fn shadow_reach_is_css_blur_and_spread() {
        let [big, contact] = Thickness::Regular.shadows();
        // 3 sigma = 1.5 × blur, shrunk by the spread, moved down.
        assert_eq!(big.reach(), (63.0, 45.0, 81.0));
        assert_eq!(contact.reach(), (12.0, 10.0, 14.0));
        assert_eq!(shadow_margins(&Thickness::Regular.shadows()), (63, 45, 81));
        assert_eq!(shadow_margins(&Thickness::Thin.shadows()), (31, 23, 39));
    }

    #[test]
    fn blur_plans_keep_the_sigma() {
        for sigma in [5.0f32, 15.0, 20.0, 40.0, 86.0] {
            let p = blur_plan(sigma);
            let f = (1u32 << p.levels) as f32;
            let own = if p.levels == 0 { 0.0 } else { (f * f - 1.0) / 12.0 + f * f / 6.0 };
            let got = ((p.low_sigma * f).powi(2) + own).sqrt();
            assert!((got - sigma).abs() / sigma < 0.01, "{sigma}: {got}");
            assert!(p.low_sigma <= PASS_SIGMA);
        }
        assert_eq!(blur_plan(5.0).levels, 0);
        assert_eq!(blur_plan(15.0).levels, 2);
        assert_eq!(blur_plan(20.0).levels, 2);
    }
}
