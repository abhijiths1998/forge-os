//! The desktop's look, from the Forge theme (~/.config/forge/theme.json,
//! written by the Theming Kit): light or dark, the accent, corners and how
//! see-through the glass is. Re-read every couple of seconds, so a theme
//! change reaches the title bars without a restart.

use std::{
    path::PathBuf,
    time::{Duration, Instant, SystemTime},
};

use crate::{
    fade::{Tone, ToneFade},
    material::defaults,
};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rgba(pub f32, pub f32, pub f32, pub f32);

impl Rgba {
    pub fn hex(s: &str, a: f32) -> Option<Self> {
        let h = s.trim_start_matches('#');
        let n = u32::from_str_radix(h.get(0..6)?, 16).ok()?;
        Some(Rgba(
            ((n >> 16) & 0xff) as f32 / 255.0,
            ((n >> 8) & 0xff) as f32 / 255.0,
            (n & 0xff) as f32 / 255.0,
            a,
        ))
    }

    pub fn with_alpha(self, a: f32) -> Self {
        Rgba(self.0, self.1, self.2, a)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Theme {
    pub dark: bool,
    pub accent: Rgba,
    pub corner_radius: f32,
    /// The glass knobs, in theme.json's own units (the Theming Kit's);
    /// material.rs says what they do to the glass.
    pub window_opacity: f32,
    pub menu_opacity: f32,
    pub blur: f32,
    pub saturation: f32,
    pub lens_width: f32,
    pub lens_strength: f32,
    pub bevel: f32,
    pub grain: f32,
    /// How fast windows animate: 1 normal, 0 off (theme.json `animations`,
    /// a number or true/false; Forge Settings sets it).
    pub animations: f32,
    /// Between light and dark while they blend (1 dark); None otherwise.
    pub mix: Option<f32>,
}

impl Default for Theme {
    /// Forge Glass, dark.
    fn default() -> Self {
        Theme {
            dark: true,
            accent: Rgba::hex("#7F8EF5", 1.0).unwrap(),
            corner_radius: 14.0,
            window_opacity: defaults::WINDOW_OPACITY,
            menu_opacity: defaults::MENU_OPACITY,
            blur: defaults::BLUR,
            saturation: defaults::SATURATION,
            lens_width: defaults::LENS_WIDTH,
            lens_strength: defaults::LENS_STRENGTH,
            bevel: defaults::BEVEL,
            grain: defaults::GRAIN,
            animations: 1.0,
            mix: None,
        }
    }
}

impl Theme {
    /// How dark: 1 dark, 0 light, between while the two blend.
    pub fn darkness(&self) -> f32 {
        self.mix.unwrap_or(if self.dark { 1.0 } else { 0.0 })
    }

    /// colors.py's window colour for the mode.
    pub fn window(&self) -> Rgba {
        if self.dark {
            Rgba::hex("#1A1C33", 1.0).unwrap()
        } else {
            Rgba::hex("#F3F2FA", 1.0).unwrap()
        }
    }

    pub fn text(&self) -> Rgba {
        if self.dark {
            Rgba::hex("#E4E6F4", 1.0).unwrap()
        } else {
            Rgba::hex("#1E2140", 1.0).unwrap()
        }
    }

    pub fn dim_text(&self) -> Rgba {
        if self.dark {
            Rgba::hex("#9296B5", 1.0).unwrap()
        } else {
            Rgba::hex("#6E7391", 1.0).unwrap()
        }
    }

    /// Close, maximise, minimise: forge_ui's negative, positive and neutral.
    pub fn buttons(&self) -> [Rgba; 3] {
        let c = |h| Rgba::hex(h, 1.0).unwrap();
        if self.dark {
            [c("#F28B9B"), c("#8FD3A8"), c("#F6CFA8")]
        } else {
            [c("#D9576E"), c("#3E9E6C"), c("#D98A3E")]
        }
    }
}

impl Theme {
    /// theme.json's values, kept in range; anything missing or of the wrong
    /// type is the default.
    pub fn from_json(json: &serde_json::Value) -> Self {
        let d = Theme::default();
        let n = |key: &str, default: f32, lo: f32, hi: f32| json[key].as_f64().map(|v| (v as f32).clamp(lo, hi)).unwrap_or(default);
        Theme {
            dark: json["dark"].as_bool().unwrap_or(d.dark),
            accent: json["accent"].as_str().and_then(|s| Rgba::hex(s, 1.0)).unwrap_or(d.accent),
            corner_radius: n("cornerRadius", d.corner_radius, 0.0, 64.0),
            window_opacity: n("windowOpacity", d.window_opacity, 0.0, 100.0),
            menu_opacity: n("menuOpacity", d.menu_opacity, 0.0, 100.0),
            blur: n("blur", d.blur, 1.0, 15.0),
            saturation: n("saturation", d.saturation, 0.5, 2.5),
            lens_width: n("lensWidth", d.lens_width, 0.0, 4.0),
            lens_strength: n("lensStrength", d.lens_strength, 0.0, 20.0),
            bevel: n("bevel", d.bevel, 0.0, 15.0),
            grain: n("grain", d.grain, 0.0, 14.0),
            animations: match &json["animations"] {
                serde_json::Value::Bool(on) => if *on { 1.0 } else { 0.0 },
                v => v.as_f64().map(|v| v.clamp(0.0, 4.0) as f32).unwrap_or(d.animations),
            },
            mix: None,
        }
    }
}

fn theme_file() -> PathBuf {
    let config = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config"));
    config.join("forge/theme.json")
}

/// Keeps the theme in step with theme.json.
pub struct ThemeWatch {
    pub theme: Theme,
    /// As theme.json has it, before forge.toml's overrides.
    pub base: Theme,
    seen: Option<SystemTime>,
    /// The accent and light/dark on their way to `theme`'s.
    fade: Option<ToneFade>,
}

impl ThemeWatch {
    pub fn new() -> Self {
        let mut watch = ThemeWatch { theme: Theme::default(), base: Theme::default(), seen: None, fade: None };
        watch.reload();
        watch
    }

    /// Re-reads theme.json if it changed; true if the theme did.
    pub fn reload(&mut self) -> bool {
        let path = theme_file();
        let modified = std::fs::metadata(&path).and_then(|m| m.modified()).ok();
        if modified.is_some() && modified == self.seen {
            return false;
        }
        self.seen = modified;
        let Some(json) = std::fs::read_to_string(&path)
            .ok()
            .and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok())
        else {
            return false;
        };
        let theme = Theme::from_json(&json);
        let changed = theme != self.base;
        self.base = theme.clone();
        self.theme = theme;
        changed
    }

    /// `theme` now holds new colours (from theme.json or forge.toml): they
    /// are blended to from what's on screen (at once, the first time).
    pub fn retarget(&mut self) {
        let to = Tone { accent: self.theme.accent, dark: if self.theme.dark { 1.0 } else { 0.0 } };
        match &mut self.fade {
            Some(fade) => {
                fade.retarget(to, Instant::now());
                let shown = fade.shown();
                self.show(shown);
            }
            None => self.fade = Some(ToneFade::new(to)),
        }
    }

    /// The blend moved on for this frame; true while it needs more frames.
    pub fn step(&mut self, now: Instant, picture_pending: bool, picture_left: Option<Duration>, full: Duration) -> bool {
        let Some(fade) = &mut self.fade else { return false };
        let (tone, more) = fade.step(now, picture_pending, picture_left, full);
        self.show(tone);
        more
    }

    fn show(&mut self, tone: Tone) {
        self.theme.accent = tone.accent;
        self.theme.dark = tone.dark >= 0.5;
        self.theme.mix = (tone.dark > 0.0 && tone.dark < 1.0).then_some(tone.dark);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn knobs_are_clamped_and_bad_types_fall_back() {
        let j = serde_json::json!({
            "blur": 900, "saturation": -2, "lensWidth": "wide", "lensStrength": null,
            "bevel": 1e9, "grain": -1, "windowOpacity": 250, "menuOpacity": [1],
        });
        let t = Theme::from_json(&j);
        let d = Theme::default();
        assert_eq!((t.blur, t.saturation, t.bevel, t.grain, t.window_opacity), (15.0, 0.5, 15.0, 0.0, 100.0));
        assert_eq!((t.lens_width, t.lens_strength, t.menu_opacity), (d.lens_width, d.lens_strength, d.menu_opacity));
        assert_eq!(Theme::from_json(&serde_json::json!("nonsense")), d);
    }
}
