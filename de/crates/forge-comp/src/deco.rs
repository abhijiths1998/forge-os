//! Forge title bars: drawn by the compositor for every window that lets it
//! (server-side decorations), as one image per window, redrawn only when
//! its title, width, focus, hover or the theme change.
//!
//!   ┌ ● ○ ○ ──────────────── Konsole ───────────────────────────┐
//!
//! On the window's glass pane, the title centred in Plus Jakarta Sans, and
//! three plain dots at the top left: close (in the accent), minimise,
//! maximise. Their symbols show while the pointer is over any of them.
//! Forge's own apps draw the same dots (forge_ui's WindowDots).

use std::sync::OnceLock;

use smithay::{
    backend::{allocator::Fourcc, renderer::element::memory::MemoryRenderBuffer},
    utils::{Logical, Point, Transform},
};
use tiny_skia::{FillRule, LineCap, Paint, PathBuilder, Pixmap, Stroke, Transform as Tf};

use crate::theme::{Rgba, Theme};

pub const BAR_HEIGHT: i32 = 36;
const DOT: f32 = 12.0;
const DOT_GAP: f32 = 9.0;
/// The first dot's centre, from the bar's left edge.
const DOT_X: f32 = 28.0;
/// A dot's hit area is 28 px high and reaches as far sideways, up to half way
/// to its neighbour.
const HIT: f64 = 28.0;
const TITLE_SIZE: f32 = 13.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Button {
    Close,
    Maximize,
    Minimize,
}

/// Left to right, as they sit on the bar.
const BUTTONS: [Button; 3] = [Button::Close, Button::Minimize, Button::Maximize];

/// The centre of the `i`th dot in bar coordinates.
fn dot_centre(i: usize) -> (f32, f32) {
    (DOT_X + i as f32 * (DOT + DOT_GAP), BAR_HEIGHT as f32 / 2.0)
}

/// The button under a point in bar coordinates.
pub fn button_at(bar_width: i32, p: Point<f64, Logical>) -> Option<Button> {
    let pitch = (DOT + DOT_GAP) as f64;
    BUTTONS.iter().enumerate().find_map(|(i, &b)| {
        let (cx, cy) = dot_centre(i);
        let (dx, dy) = (p.x - cx as f64, p.y - cy as f64);
        let left = if i == 0 { HIT / 2.0 } else { pitch / 2.0 };
        let right = if i == BUTTONS.len() - 1 { HIT / 2.0 } else { pitch / 2.0 };
        (p.x < bar_width as f64 && dx >= -left && dx < right && dy.abs() <= HIT / 2.0).then_some(b)
    })
}

pub fn font() -> Option<&'static fontdue::Font> {
    static FONT: OnceLock<Option<fontdue::Font>> = OnceLock::new();
    FONT.get_or_init(|| {
        [
            "/usr/share/fonts/plus-jakarta-sans/PlusJakartaSans-Variable.ttf",
            "/usr/share/fonts/TTF/DejaVuSans.ttf",
            "/usr/share/fonts/noto/NotoSans-Regular.ttf",
        ]
        .iter()
        .find_map(|path| {
            let bytes = std::fs::read(path).ok()?;
            fontdue::Font::from_bytes(bytes, fontdue::FontSettings::default()).ok()
        })
    })
    .as_ref()
}

pub fn paint(c: Rgba) -> Paint<'static> {
    let mut p = Paint::default();
    p.set_color_rgba8(
        (c.0 * 255.0) as u8,
        (c.1 * 255.0) as u8,
        (c.2 * 255.0) as u8,
        (c.3 * 255.0) as u8,
    );
    p.anti_alias = true;
    p
}

/// What a bar looks like; the cache key for its image.
#[derive(Clone, Debug, PartialEq)]
pub struct BarLook {
    pub title: String,
    pub width: i32,
    pub scale: i32,
    pub focused: bool,
    pub hover: Option<Button>,
    pub maximized: bool,
    pub theme: Theme,
}

pub struct TitleBar {
    look: Option<BarLook>,
    pub buffer: Option<MemoryRenderBuffer>,
}

impl TitleBar {
    pub fn new() -> Self {
        TitleBar { look: None, buffer: None }
    }

    /// Repaints if the look changed.
    pub fn update(&mut self, look: BarLook) {
        if self.look.as_ref() == Some(&look) || look.width <= 0 {
            return;
        }
        self.buffer = draw(&look);
        self.look = Some(look);
    }
}

fn draw(look: &BarLook) -> Option<MemoryRenderBuffer> {
    let s = look.scale as f32;
    let (w, h) = (look.width as f32, BAR_HEIGHT as f32);
    // Wider than any screen: nothing to gain, and a lot of memory to lose.
    let w = w.min(16384.0);
    let mut pixmap = Pixmap::new((w * s) as u32, (h * s) as u32)?;
    let t = &look.theme;
    let to = Tf::from_scale(s, s);

    // No fill: the bar is part of the window's one sheet of glass, which the
    // compositor draws behind it (tint, rim and all).

    // The dots: close in the accent, the others a faint fill; quieter on a
    // window that isn't focused. Their symbols while the pointer is over them.
    let dark = t.darkness() > 0.5;
    // (White all but vanishes on light glass: a little of the ink there.)
    let faint = if dark { Rgba(1.0, 1.0, 1.0, 0.18) } else { t.text().with_alpha(0.2) };
    for (i, &b) in BUTTONS.iter().enumerate() {
        let (cx, cy) = dot_centre(i);
        let mut fill = match b {
            Button::Close => t.accent,
            _ => faint,
        };
        if !look.focused && look.hover.is_none() {
            fill = fill.with_alpha(fill.3 * if b == Button::Close { 0.5 } else { 0.7 });
        }
        if let Some(circle) = PathBuilder::from_circle(cx, cy, DOT / 2.0) {
            pixmap.fill_path(&circle, &paint(fill), FillRule::Winding, to, None);
        }
        if look.hover.is_none() {
            continue;
        }
        // Dark ink on the accent (bright at dusk), the text colour on the
        // faint ones.
        let ink = match b {
            Button::Close if dark => Rgba(0.16, 0.10, 0.13, 0.9),
            Button::Close => Rgba(1.0, 1.0, 1.0, 0.95),
            _ => t.text().with_alpha(0.9),
        };
        let a = 2.6;
        let mut g = PathBuilder::new();
        match b {
            Button::Close => {
                g.move_to(cx - a, cy - a);
                g.line_to(cx + a, cy + a);
                g.move_to(cx + a, cy - a);
                g.line_to(cx - a, cy + a);
            }
            Button::Maximize => {
                g.move_to(cx - a, cy);
                g.line_to(cx + a, cy);
                g.move_to(cx, cy - a);
                g.line_to(cx, cy + a);
            }
            Button::Minimize => {
                g.move_to(cx - a, cy);
                g.line_to(cx + a, cy);
            }
        }
        if let Some(path) = g.finish() {
            let stroke = Stroke { width: 1.4, line_cap: LineCap::Round, ..Stroke::default() };
            pixmap.stroke_path(&path, &paint(ink), &stroke, to, None);
        }
    }

    // The title, centred on the whole bar, cut short before the dots.
    let dots_width = DOT_X + 2.0 * (DOT + DOT_GAP) + DOT + 8.0;
    let room = w - 2.0 * dots_width;
    let ink = t.text().with_alpha(if look.focused { 0.86 } else { 0.62 });
    if let Some(font) = font() {
        if room > 20.0 {
            draw_text(&mut pixmap, font, &look.title, w / 2.0, h / 2.0, room, s, ink);
        }
    }

    // tiny-skia's premultiplied RGBA bytes are ABGR8888 in DRM's naming.
    Some(MemoryRenderBuffer::from_slice(
        pixmap.data(),
        Fourcc::Abgr8888,
        (pixmap.width() as i32, pixmap.height() as i32),
        look.scale,
        Transform::Normal,
        None,
    ))
}

/// Draws `text` centred on (cx, cy), ending in "…" if it's wider than
/// `room`. Glyph coverage is blended straight into the premultiplied pixels.
#[allow(clippy::too_many_arguments)]
pub fn draw_text(pixmap: &mut Pixmap, font: &fontdue::Font, text: &str, cx: f32, cy: f32, room: f32, s: f32, ink: Rgba) {
    draw_text_sized(pixmap, font, text, cx, cy, room, s, ink, TITLE_SIZE);
}

/// [`draw_text`] at a given point size.
#[allow(clippy::too_many_arguments)]
pub fn draw_text_sized(pixmap: &mut Pixmap, font: &fontdue::Font, text: &str, cx: f32, cy: f32, room: f32, s: f32, ink: Rgba, pt: f32) {
    let size = pt * s;
    let advance = |c: char| font.metrics(c, size).advance_width;
    // Titles are the client's: cutting a huge one down a letter at a time
    // would stall the desktop.
    let mut shown: String = text.chars().take(512).collect();
    let width = |t: &str| t.chars().map(advance).sum::<f32>();
    if width(&shown) > room * s {
        while !shown.is_empty() && width(&shown) + advance('…') > room * s {
            shown.pop();
        }
        shown = shown.trim_end().to_string() + "…";
    }
    let Some(lines) = font.horizontal_line_metrics(size) else { return };
    let mut x = cx * s - width(&shown) / 2.0;
    let baseline = cy * s + (lines.ascent + lines.descent) / 2.0;
    let (pw, ph) = (pixmap.width() as i32, pixmap.height() as i32);
    let data = pixmap.data_mut();
    for c in shown.chars() {
        let (m, bitmap) = font.rasterize(c, size);
        let gx = (x + m.xmin as f32).round() as i32;
        let gy = (baseline - m.height as f32 - m.ymin as f32).round() as i32;
        for row in 0..m.height as i32 {
            for col in 0..m.width as i32 {
                let (px, py) = (gx + col, gy + row);
                if px < 0 || py < 0 || px >= pw || py >= ph {
                    continue;
                }
                let cov = bitmap[(row * m.width as i32 + col) as usize] as f32 / 255.0 * ink.3;
                if cov <= 0.0 {
                    continue;
                }
                let i = ((py * pw + px) * 4) as usize;
                let under = &mut data[i..i + 4];
                for (k, ch) in [ink.0, ink.1, ink.2, 1.0].into_iter().enumerate() {
                    let src = ch * cov * 255.0;
                    under[k] = (src + under[k] as f32 * (1.0 - cov)).round().min(255.0) as u8;
                }
            }
        }
        x += m.advance_width;
    }
}

/// A rounded rectangle path (tiny-skia has none built in).
pub fn rounded_rect(x: f32, y: f32, w: f32, h: f32, r: f32) -> Option<tiny_skia::Path> {
    let r = r.min(w / 2.0).min(h / 2.0).max(0.0);
    let mut pb = PathBuilder::new();
    pb.move_to(x + r, y);
    pb.line_to(x + w - r, y);
    pb.quad_to(x + w, y, x + w, y + r);
    pb.line_to(x + w, y + h - r);
    pb.quad_to(x + w, y + h, x + w - r, y + h);
    pb.line_to(x + r, y + h);
    pb.quad_to(x, y + h, x, y + h - r);
    pb.line_to(x, y + r);
    pb.quad_to(x, y, x + r, y);
    pb.close();
    pb.finish()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(x: f64, y: f64) -> Option<Button> {
        button_at(600, (x, y).into())
    }

    #[test]
    fn dots_sit_at_the_left_close_first() {
        assert_eq!(at(28.0, 18.0), Some(Button::Close));
        assert_eq!(at(49.0, 18.0), Some(Button::Minimize));
        assert_eq!(at(70.0, 18.0), Some(Button::Maximize));
        assert_eq!(at(580.0, 18.0), None);
    }

    #[test]
    fn dots_are_easy_to_hit() {
        // 28 px high, out to 14 px past the end dots, no gaps between.
        assert_eq!(at(14.0, 4.0), Some(Button::Close));
        assert_eq!(at(38.4, 31.0), Some(Button::Close));
        assert_eq!(at(38.6, 18.0), Some(Button::Minimize));
        assert_eq!(at(83.9, 18.0), Some(Button::Maximize));
        assert_eq!(at(84.1, 18.0), None);
        assert_eq!(at(13.9, 18.0), None);
        assert_eq!(at(28.0, 33.0), None);
    }
}
