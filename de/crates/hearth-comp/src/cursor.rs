//! The pointer on a real screen: the cursor theme's images (Adwaita, as
//! the rest of Forge; $XCURSOR_THEME), by the name a client or the compositor asks for
//! ("default", "text", "pointer", "ew-resize"...), cached.

use std::collections::{HashMap, HashSet};

use smithay::{
    backend::{allocator::Fourcc, renderer::element::memory::MemoryRenderBuffer},
    utils::{Logical, Point, Transform},
};
use tiny_skia::{FillRule, Paint, PathBuilder, Pixmap, Stroke, Transform as Tf};
use xcursor::{CursorTheme, parser::parse_xcursor};

/// Does what a client asked the pointer to look like (its own image, or
/// none) still count? Only while its surface lives and the pointer is its:
/// otherwise the pointer could stay invisible for good.
pub fn client_still_decides(surface_alive: bool, has_pointer: bool, grabbed: bool) -> bool {
    surface_alive && (has_pointer || grabbed)
}

pub struct Cursors {
    theme: CursorTheme,
    size: u32,
    cache: HashMap<String, Option<(MemoryRenderBuffer, Point<i32, Logical>)>>,
    /// What has been warned about already.
    warned: HashSet<&'static str>,
    /// Our own arrow, once it has been needed.
    own: Option<MemoryRenderBuffer>,
}

/// The arrow drawn here, for when nothing else can be: a pointer that can't
/// be seen locks the user out of their own session.
fn arrow() -> Option<Pixmap> {
    let mut path = PathBuilder::new();
    path.move_to(2.0, 1.0);
    for (x, y) in [(2.0, 19.0), (6.5, 15.0), (9.5, 22.0), (13.0, 20.5), (10.0, 14.0), (16.0, 14.0)] {
        path.line_to(x, y);
    }
    path.close();
    let path = path.finish()?;
    let mut map = Pixmap::new(24, 24)?;
    let mut paint = Paint { anti_alias: true, ..Paint::default() };
    paint.set_color_rgba8(0, 0, 0, 255);
    map.fill_path(&path, &paint, FillRule::Winding, Tf::identity(), None);
    paint.set_color_rgba8(255, 255, 255, 255);
    map.stroke_path(&path, &paint, &Stroke { width: 1.4, ..Stroke::default() }, Tf::identity(), None);
    Some(map)
}

impl Cursors {
    pub fn new() -> Self {
        let name = std::env::var("XCURSOR_THEME").unwrap_or_else(|_| "Adwaita".into());
        let size = std::env::var("XCURSOR_SIZE").ok().and_then(|s| s.parse().ok()).unwrap_or(24);
        Cursors { theme: CursorTheme::load(&name), size, cache: HashMap::new(), warned: HashSet::new(), own: None }
    }

    /// The image and its hotspot for a cursor name, trying the theme's
    /// other spellings, then its arrow, then ours.
    pub fn get(&mut self, names: &[&str]) -> Option<(MemoryRenderBuffer, Point<i32, Logical>)> {
        for name in names.iter().chain(["default", "left_ptr"].iter()) {
            if let Some(found) = self.load(name) {
                return Some(found);
            }
        }
        self.warn_once("the cursor theme has no arrow; drawing our own");
        if self.own.is_none() {
            // Premultiplied, which is what tiny-skia keeps.
            self.own = Some(MemoryRenderBuffer::from_slice(arrow()?.data(), Fourcc::Abgr8888, (24, 24), 1, Transform::Normal, None));
        }
        Some((self.own.clone()?, Point::from((2, 1))))
    }

    pub fn warn_once(&mut self, what: &'static str) {
        if self.warned.insert(what) {
            tracing::warn!("cursor: {what}");
        }
    }

    fn load(&mut self, name: &str) -> Option<(MemoryRenderBuffer, Point<i32, Logical>)> {
        if let Some(cached) = self.cache.get(name) {
            return cached.clone();
        }
        let Some(path) = self.theme.load_icon(name) else {
            // An arrow that wasn't found (a moment without file descriptors
            // or memory) is looked for again, not given up on for the session.
            if !matches!(name, "default" | "left_ptr") {
                self.cache.insert(name.to_string(), None);
            }
            return None;
        };
        // A file that didn't read is tried again, not remembered as missing.
        let data = std::fs::read(path).ok()?;
        let images = parse_xcursor(&data)?;
        let image = images.iter().min_by_key(|i| (i.size as i32 - self.size as i32).abs())?;
        let buffer = MemoryRenderBuffer::from_slice(
            &image.pixels_rgba,
            Fourcc::Abgr8888,
            (image.width as i32, image.height as i32),
            1,
            Transform::Normal,
            None,
        );
        let loaded = (buffer, Point::from((image.xhot as i32, image.yhot as i32)));
        self.cache.insert(name.to_string(), Some(loaded.clone()));
        Some(loaded)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_client_decides_the_pointer_only_while_it_has_it() {
        assert!(client_still_decides(true, true, false));
        assert!(client_still_decides(true, false, true), "drag and drop");
        assert!(!client_still_decides(true, false, false), "hidden by a window the pointer left");
        assert!(!client_still_decides(false, true, true), "a dead cursor surface");
    }

    #[test]
    fn there_is_always_an_arrow() {
        let map = arrow().unwrap();
        let alpha = |x: u32, y: u32| map.pixel(x, y).unwrap().alpha();
        assert!(alpha(4, 8) == 255, "solid where the arrow is");
        assert!(alpha(20, 3) == 0, "clear beside it");
        let mut none = Cursors { theme: CursorTheme::load("no-such-theme"), size: 24, cache: HashMap::new(), warned: HashSet::new(), own: None };
        for name in ["default", "left_ptr", "text"] {
            none.cache.insert(name.into(), None);
        }
        assert_eq!(none.get(&["text"]).unwrap().1, Point::from((2, 1)));
    }
}
