//! Alt+Tab: the window switcher, drawn by the compositor so it opens
//! instantly even if the shell is busy or gone. Windows in the order they
//! were last used, across workspaces; let go of Alt to switch.

use smithay::{
    backend::{allocator::Fourcc, renderer::element::memory::MemoryRenderBuffer},
    utils::{Rectangle, Transform},
};
use tiny_skia::{FillRule, Pixmap, Transform as Tf};

use crate::{
    deco::{draw_text_sized, font, paint},
    state::{Forge, win_data},
    theme::{Rgba, Theme},
};

const ROW: f32 = 46.0;
/// The rows' gap to the pane's edge: concentric with its corners.
const INSET: f32 = 12.0;
const WIDTH: f32 = 560.0;
const MAX_ROWS: usize = 10;
pub const RADIUS: f32 = 26.0;

#[derive(Default)]
pub struct Switcher {
    pub open: bool,
    /// The least tint its glass may have (the contrast guard).
    pub tint: f32,
    pub index: usize,
    /// Window ids in the list, most recently used first.
    pub list: Vec<u32>,
    /// Most recently focused windows first.
    pub mru: Vec<u32>,
    view: Option<(Key, MemoryRenderBuffer)>,
}

#[derive(Clone, PartialEq)]
struct Key {
    rows: Vec<(String, String, u32)>,
    index: usize,
    scale: i32,
    dark: bool,
    glass: bool,
}

impl Switcher {
    pub fn close(&mut self) {
        self.open = false;
        self.view = None;
        self.tint = 0.0;
    }

    pub fn focused(&mut self, id: u32) {
        self.mru.retain(|&w| w != id);
        self.mru.insert(0, id);
        self.mru.truncate(64);
    }
}

impl Forge {
    /// Alt+Tab pressed: open, or move to the next (previous) window.
    pub fn switcher_open(&mut self, reverse: bool) {
        if !self.switcher.open {
            let alive: Vec<u32> = self.all_windows().filter(|w| !crate::win::is_override_redirect(w)).map(|w| win_data(w, |d| d.id)).collect();
            let mut list: Vec<u32> = self.switcher.mru.iter().copied().filter(|id| alive.contains(id)).collect();
            let rest: Vec<u32> = alive.iter().copied().filter(|id| !list.contains(id)).collect();
            list.extend(rest);
            if list.is_empty() {
                return;
            }
            self.switcher.list = list;
            self.switcher.open = true;
            self.switcher.index = 0;
        }
        let n = self.switcher.list.len();
        self.switcher.index = if reverse { (self.switcher.index + n - 1) % n } else { (self.switcher.index + 1) % n };
        self.request_redraw_all();
    }

    /// Alt let go: switch to the chosen window.
    pub fn switcher_commit(&mut self) {
        if !self.switcher.open {
            return;
        }
        let id = self.switcher.list.get(self.switcher.index).copied();
        self.switcher.close();
        if let Some(w) = id.and_then(|id| self.window_by_id(id)) {
            self.activate(&w);
        }
        self.request_redraw_all();
    }

    /// The rows as a picture; the background too unless `glass` draws it.
    pub fn switcher_view(&mut self, scale: i32, glass: bool) -> Option<MemoryRenderBuffer> {
        if !self.switcher.open {
            return None;
        }
        let rows: Vec<(String, String, u32)> = self
            .switcher
            .list
            .iter()
            .filter_map(|&id| self.window_by_id(id))
            .map(|w| {
                let ws = win_data(&w, |d| d.workspace);
                let title = crate::win::title(&w);
                let app = crate::win::app_id(&w);
                (if title.is_empty() { app.clone() } else { title }, app, ws)
            })
            .collect();
        let key = Key { rows, index: self.switcher.index, scale, dark: self.theme.theme.dark, glass };
        if let Some((k, b)) = &self.switcher.view {
            if *k == key {
                return Some(b.clone());
            }
        }
        let buf = draw(&key, &self.theme.theme)?;
        self.switcher.view = Some((key, buf.clone()));
        Some(buf)
    }
}

/// The switcher's logical size for `n` windows.
pub fn size(n: usize) -> (i32, i32) {
    (WIDTH as i32, (2.0 * INSET - 6.0 + ROW * n.min(MAX_ROWS) as f32) as i32)
}

/// "org.forgeos.ingot" as people say it: "Ingot" (also under its old id).
fn app_name(id: &str) -> String {
    let id = &forge_ipc::legacy::app_id(id);
    let last = id.rsplit('.').find(|p| !p.is_empty() && *p != "desktop").unwrap_or(id);
    let mut c = last.chars();
    c.next().map(|f| f.to_uppercase().chain(c).collect()).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    #[test]
    fn app_ids_read_as_names() {
        for (id, name) in [("org.forgeos.ingot", "Ingot"), ("org.forgeos.files", "Ingot"), ("firefox", "Firefox"), ("org.gnome.Nautilus", "Nautilus"), ("x.desktop", "X"), ("", "")] {
            assert_eq!(super::app_name(id), name);
        }
    }
}

fn draw(key: &Key, theme: &Theme) -> Option<MemoryRenderBuffer> {
    let s = key.scale as f32;
    let (w, h) = size(key.rows.len());
    let mut pixmap = Pixmap::new((w as f32 * s) as u32, (h as f32 * s) as u32)?;
    let font = font()?;
    let tf = Tf::from_scale(s, s);
    let rect = |pixmap: &mut Pixmap, x: f32, y: f32, w: f32, h: f32, r: f32, c: Rgba| {
        if let Some(path) = crate::deco::rounded_rect(x, y, w, h, r) {
            pixmap.fill_path(&path, &paint(c), FillRule::Winding, tf, None);
        }
    };
    if !key.glass {
        rect(&mut pixmap, 0.0, 0.0, w as f32, h as f32, RADIUS, theme.window().with_alpha(0.94));
    }
    // The design's selected fill: white, on the glass or off it.
    let selected = Rgba(1.0, 1.0, 1.0, if key.dark { 0.18 } else { 0.55 });
    let first = key.index.saturating_sub(MAX_ROWS - 1);
    for (i, (title, app, ws)) in key.rows.iter().enumerate().skip(first).take(MAX_ROWS) {
        let y = INSET + (i - first) as f32 * ROW;
        if i == key.index {
            rect(&mut pixmap, INSET, y, w as f32 - 2.0 * INSET, ROW - 6.0, RADIUS - INSET, selected);
        }
        let base = if key.dark { Rgba::hex("#F3F1F6", 1.0) } else { Rgba::hex("#14302F", 1.0) }.unwrap_or_else(|| theme.text());
        let soft = base.with_alpha(if key.dark { 0.72 } else { 0.77 });
        let ink = if i == key.index { base } else { soft };
        // The app under the title, unless the title already says it.
        let name = app_name(app);
        let one = name.eq_ignore_ascii_case(title) || title == app;
        let title = if title == app { &name } else { title };
        let mid = y + ROW / 2.0 - 3.0;
        draw_text_sized(&mut pixmap, font, title, w as f32 / 2.0 - 30.0, if one { mid } else { mid - 8.0 }, w as f32 - 140.0, s, ink, 14.0);
        if !one {
            draw_text_sized(&mut pixmap, font, &name, w as f32 / 2.0 - 30.0, mid + 9.0, w as f32 - 140.0, s, soft, 11.5);
        }
        // The workspace number as a badge on the right.
        rect(&mut pixmap, w as f32 - 62.0, y + 8.0, 34.0, 24.0, 8.0, if i == key.index { theme.accent } else { selected });
        draw_text_sized(&mut pixmap, font, &ws.to_string(), w as f32 - 45.0, y + 20.0, 30.0, s, if i == key.index { Rgba(0.165, 0.102, 0.133, 1.0) } else { base }, 12.0);
    }
    let (pw, ph) = (pixmap.width() as i32, pixmap.height() as i32);
    let mut buffer = MemoryRenderBuffer::new(Fourcc::Abgr8888, (pw, ph), key.scale, Transform::Normal, None);
    {
        let mut ctx = buffer.render();
        let _ = ctx.draw(|mem| {
            mem.copy_from_slice(pixmap.data());
            Ok::<_, std::convert::Infallible>(vec![Rectangle::from_size((pw, ph).into())])
        });
    }
    Some(buffer)
}
