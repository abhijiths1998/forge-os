//! Workspaces, snapping and optional tiling.
//!
//! Workspaces: every window carries its workspace number. Only the active
//! workspace's windows are in the space; the others wait in `offscreen`
//! where they were. Switching moves them in and out (no redraw of hidden
//! windows, no frame callbacks: hidden apps go idle).
//!
//! Snapping: drag a window's title bar to the left or right edge for that
//! half, to the top for the whole screen, to a corner for a quarter; or use
//! the shortcut panel / keys. Snapped windows remember their size and get
//! it back when dragged away.
//!
//! Tiling (per workspace, off by default): master and stack. The first
//! window fills the left part (`master_ratio`), the others share the right.

use forge_ipc::SnapEdge;
use smithay::{
    desktop::Window,
    reexports::wayland_protocols::xdg::shell::server::xdg_toplevel,
    utils::{Logical, Point, Rectangle, Size},
};

use crate::{
    deco::BAR_HEIGHT,
    recovery,
    state::{ACTIVE_WS, Forge, win_data},
    win,
};

impl Forge {
    pub fn switch_workspace(&mut self, ws: u32) {
        let ws = ws.clamp(1, crate::state::MAX_WORKSPACES);
        if ws == self.active_workspace {
            return;
        }
        self.switcher.close();
        // Windows slide a little way and fade: the new workspace's from the
        // side it is on.
        let width = self.output.as_ref().and_then(|o| self.space.output_geometry(o)).map_or(0, |g| g.size.w);
        let shift = width as f64 * if ws > self.active_workspace { 0.12 } else { -0.12 };
        let leaving: Vec<Window> = self
            .space
            .elements()
            .filter(|w| !win::is_override_redirect(w) && win_data(w, |d| d.workspace) != ws)
            .cloned()
            .collect();
        for w in leaving {
            crate::render::start_ghost(self, &w, crate::render::Leave::Slide(-shift));
            if let Some(loc) = self.space.element_location(&w) {
                win_data(&w, |d| d.ws_loc = Some(loc));
            }
            w.set_activated(false);
            win::send(&w);
            self.space.unmap_elem(&w);
            win_data(&w, |d| d.last = None);
            self.offscreen.push(w);
        }
        let (arriving, staying): (Vec<Window>, Vec<Window>) =
            std::mem::take(&mut self.offscreen).into_iter().partition(|w| win_data(w, |d| d.workspace) == ws);
        self.offscreen = staying;
        // Bottom to top, as they were stacked.
        for w in arriving {
            let loc = win_data(&w, |d| d.ws_loc.take()).unwrap_or_else(|| self.usable_area().loc);
            self.move_window(&w, loc, false);
            // Switched back mid-slide: from where it had got to.
            let ghost = self.ghosts.iter().find(|g| g.window() == Some(&w)).map(|g| g.look(std::time::Instant::now()));
            self.ghosts.retain(|g| g.window() != Some(&w));
            if let Some(frame) = self.frame(&w) {
                let from = ghost.unwrap_or_else(|| {
                    let at = (frame.loc.x as f64 + shift, frame.loc.y as f64);
                    crate::anim::Look { rect: smithay::utils::Rectangle::new(at.into(), frame.size.to_f64()), alpha: 0.0 }
                });
                self.animate(&w, crate::anim::Kind::Restore { from }, crate::anim::SLIDE_MS);
            }
        }
        self.active_workspace = ws;
        ACTIVE_WS.store(ws, std::sync::atomic::Ordering::Relaxed);
        let top = self
            .switcher
            .mru
            .iter()
            .filter_map(|&id| self.space.elements().find(|w| win_data(w, |d| d.id) == id).cloned())
            .next()
            .or_else(|| self.top_window());
        match top {
            Some(w) => self.focus_window(&w),
            None => self.unfocus(),
        }
        self.relayout();
        self.update_idle_inhibit();
        self.ipc_changed();
    }

    pub fn cycle_workspace(&mut self, delta: i32) {
        let n = self.workspace_count() as i32;
        let next = (i64::from(self.active_workspace) - 1 + i64::from(delta)).rem_euclid(i64::from(n)) + 1;
        self.switch_workspace(next as u32);
    }

    pub fn move_to_workspace(&mut self, window: &Window, ws: u32) {
        let ws = ws.clamp(1, crate::state::MAX_WORKSPACES);
        let old = win_data(window, |d| std::mem::replace(&mut d.workspace, ws));
        if old == ws {
            return;
        }
        if ws != self.active_workspace && self.space.elements().any(|w| w == window) {
            if let Some(loc) = self.space.element_location(window) {
                win_data(window, |d| d.ws_loc = Some(loc));
            }
            window.set_activated(false);
            win::send(window);
            self.space.unmap_elem(window);
            win_data(window, |d| d.last = None);
            self.offscreen.push(window.clone());
            if let Some(top) = self.top_window() {
                self.focus_window(&top);
            } else {
                self.unfocus();
            }
        } else if ws == self.active_workspace {
            if let Some(i) = self.offscreen.iter().position(|w| w == window) {
                let w = self.offscreen.remove(i);
                let loc = win_data(&w, |d| d.ws_loc.take()).unwrap_or_else(|| self.usable_area().loc);
                self.move_window(&w, loc, true);
                self.focus_window(&w);
            }
        }
        self.relayout();
        self.ipc_changed();
    }

    // --- Snapping -----------------------------------------------------------------

    /// Where a window snapped to `edge` goes: its whole frame, title bar
    /// included, in the free area of the output it's on, less the gaps.
    pub fn snap_rect(&self, edge: SnapEdge) -> Rectangle<i32, Logical> {
        frame_in(self.usable_area(), self.gaps(), edge)
    }

    /// forge.toml's gaps, kept to something a screen can hold.
    pub fn gaps(&self) -> i32 {
        self.config.appearance.gaps.min(200) as i32
    }

    /// A maximised window that stands clear of the screen's edges keeps its
    /// corners, rim and shadow.
    pub fn edge_to_edge(&self) -> bool {
        self.config.appearance.gaps == 0
    }

    /// Puts maximised and snapped windows back in the free area after it
    /// changed (the dock shown or hidden, the screen's scale or size, the
    /// gaps). True if it had.
    pub fn refit(&mut self) -> bool {
        // With no screen there is no free area: windows keep their places.
        if self.output.is_none() {
            return false;
        }
        let area = self.snap_rect(SnapEdge::Top);
        if area == self.fitted {
            return false;
        }
        let smaller = area.size.w < self.fitted.size.w || area.size.h < self.fitted.size.h;
        self.fitted = area;
        if smaller {
            self.refit_floating();
        }
        for window in self.all_windows().cloned().collect::<Vec<_>>() {
            let (held, snapped, tiled) = win_data(&window, |d| {
                (d.restore.is_some() && !d.fullscreen, d.snapped, self.tiled_workspaces.contains(&d.workspace) && !d.floating)
            });
            if !held || tiled {
                continue;
            }
            let frame = snapped.map_or(area, |edge| self.snap_rect(edge));
            let bar = if self.has_bar(&window) { BAR_HEIGHT } else { 0 };
            let loc = Point::from((frame.loc.x, frame.loc.y + bar));
            win::configure(&window, loc, Some((frame.size.w.max(1), (frame.size.h - bar).max(1)).into()));
            if self.space.elements().any(|w| *w == window) {
                self.move_window(&window, loc, false);
            } else if self.minimized.contains(&window) {
                win_data(&window, |d| d.parked = Some(loc));
            } else {
                win_data(&window, |d| d.ws_loc = Some(loc));
            }
        }
        true
    }

    /// The free area shrank: floating windows move, and shrink where their
    /// app allows, so that all of each, title bar first, is inside it. Those
    /// on another screen stay there.
    fn refit_floating(&mut self) {
        let area = self.usable_area();
        let others: Vec<_> = self
            .space
            .outputs()
            .filter(|o| self.output.as_ref() != Some(*o))
            .filter_map(|o| self.space.output_geometry(o))
            .collect();
        // Bottom first: mapping a window again raises it, so going through all
        // of them in order keeps the order.
        let mapped: Vec<Window> = self.space.elements().cloned().collect();
        let away: Vec<Window> = self.offscreen.iter().chain(self.minimized.iter()).cloned().collect();
        for (window, on_screen) in mapped.iter().map(|w| (w, true)).chain(away.iter().map(|w| (w, false))) {
            if win::is_override_redirect(window) {
                continue;
            }
            let bar = if self.has_bar(window) { BAR_HEIGHT } else { 0 };
            let (min, _) = win::size_limits(window);
            let least = Size::from((min.w, if min.h > 0 { min.h + bar } else { 0 }));
            let fit = |loc: Point<i32, Logical>, size: Size<i32, Logical>| {
                let frame = Rectangle::new((loc.x, loc.y - bar).into(), (size.w, size.h + bar).into());
                let to = recovery::fit(frame, area, least);
                (Point::<i32, Logical>::from((to.loc.x, to.loc.y + bar)), Size::<i32, Logical>::from((to.size.w, to.size.h - bar)))
            };
            // Where a maximised or snapped one goes back to.
            win_data(window, |d| {
                if let Some(r) = d.restore.as_mut() {
                    let (loc, size) = fit(r.loc, r.size);
                    *r = Rectangle::new(loc, size);
                }
            });
            let (held, parked) = win_data(window, |d| {
                let tiled = self.tiled_workspaces.contains(&d.workspace) && !d.floating;
                (d.restore.is_some() || d.fullscreen || tiled || !d.placed, d.parked.or(d.ws_loc))
            });
            let Some(loc) = (if on_screen { self.space.element_location(window) } else { parked }) else { continue };
            let size = window.geometry().size;
            let elsewhere = on_screen && self.frame(window).is_some_and(|f| others.iter().any(|o| o.overlaps(f)));
            let (to, new) = if held || elsewhere { (loc, size) } else { fit(loc, size) };
            if new != size {
                win::configure(window, to, Some(new));
            }
            if on_screen {
                self.move_window(window, to, false);
            } else if !held {
                win_data(window, |d| {
                    if d.parked.is_some() {
                        d.parked = Some(to);
                    } else {
                        d.ws_loc = Some(to);
                    }
                });
            }
        }
    }

    pub fn snap(&mut self, window: &Window, edge: SnapEdge) {
        if win_data(window, |d| d.fullscreen) {
            self.set_fullscreen(window, false);
        }
        match edge {
            SnapEdge::Top => {
                if win_data(window, |d| d.snapped.is_some()) {
                    self.unsnap(window, None);
                }
                if win_data(window, |d| d.restore.is_none()) {
                    self.toggle_maximize(window);
                }
                return;
            }
            SnapEdge::Restore => {
                if win_data(window, |d| d.snapped.is_some()) {
                    self.unsnap(window, None);
                } else if win_data(window, |d| d.restore.is_some()) {
                    self.toggle_maximize(window);
                }
                return;
            }
            _ => {}
        }
        let before = self.frame(window);
        // Already maximised: forget that, keep its pre-maximise size.
        let was_max = win_data(window, |d| d.snapped.is_none() && d.restore.is_some());
        if was_max {
            win::set_state(window, win::State::Maximized, false);
        }
        if win_data(window, |d| d.restore.is_none()) {
            if let Some(loc) = self.space.element_location(window) {
                let size = window.geometry().size;
                win_data(window, |d| d.restore = Some(Rectangle::new(loc, size)));
            }
        }
        win_data(window, |d| {
            d.snapped = Some(edge);
            d.floating = true;
        });
        let frame = self.snap_rect(edge);
        self.place_frame(window, frame, tiled_states(edge));
        self.glide(window, before);
        self.focus_window(window);
        self.ipc_changed();
    }

    /// Back to its own size, at `at` (its content's top-left) or where it was.
    pub fn unsnap(&mut self, window: &Window, at: Option<Point<i32, Logical>>) {
        let restore = win_data(window, |d| {
            d.snapped = None;
            d.restore.take()
        });
        if let Some(t) = window.toplevel() {
            t.with_pending_state(|s| {
                for st in TILED {
                    s.states.unset(st);
                }
            });
        }
        if let Some(rect) = restore {
            let loc = at.unwrap_or(rect.loc);
            win::configure(window, loc, Some(rect.size));
            self.move_window(window, loc, true);
        }
    }

    /// Puts a window's frame (title bar + content) in `frame`.
    pub fn place_frame(&mut self, window: &Window, frame: Rectangle<i32, Logical>, states: &[xdg_toplevel::State]) {
        let bar = if self.has_bar(window) { BAR_HEIGHT } else { 0 };
        let loc = Point::from((frame.loc.x, frame.loc.y + bar));
        let size = Size::from((frame.size.w.max(1), (frame.size.h - bar).max(1)));
        if let Some(t) = window.toplevel() {
            t.with_pending_state(|s| {
                for st in TILED {
                    s.states.unset(st);
                }
                for st in states {
                    s.states.set(*st);
                }
            });
        }
        win::configure(window, loc, Some(size));
        self.move_window(window, loc, false);
    }

    /// While a window is dragged: the snap target under the pointer.
    pub fn snap_target(&self, pointer: Point<f64, Logical>) -> Option<SnapEdge> {
        if !self.config.general.snap_to_edges {
            return None;
        }
        let output = self.space.outputs().find(|o| self.space.output_geometry(o).is_some_and(|g| g.to_f64().contains(pointer)))?;
        let geo = self.space.output_geometry(output)?.to_f64();
        let t = self.config.general.snap_threshold.max(2) as f64;
        let corner = 120.0_f64.min(geo.size.h / 4.0);
        let (left, right) = (pointer.x <= geo.loc.x + t, pointer.x >= geo.loc.x + geo.size.w - t);
        let (top, bottom) = (pointer.y <= geo.loc.y + t, pointer.y >= geo.loc.y + geo.size.h - t);
        let near_top = pointer.y <= geo.loc.y + corner;
        let near_bottom = pointer.y >= geo.loc.y + geo.size.h - corner;
        Some(match () {
            _ if left && near_top => SnapEdge::TopLeft,
            _ if left && near_bottom => SnapEdge::BottomLeft,
            _ if right && near_top => SnapEdge::TopRight,
            _ if right && near_bottom => SnapEdge::BottomRight,
            _ if left => SnapEdge::Left,
            _ if right => SnapEdge::Right,
            _ if top => SnapEdge::Top,
            _ if bottom => return None,
            _ => return None,
        })
    }

    // --- Tiling ---------------------------------------------------------------------

    pub fn toggle_tiling(&mut self, ws: u32) {
        if !self.tiled_workspaces.remove(&ws) {
            self.tiled_workspaces.insert(ws);
            // Everything on it joins the layout.
            for w in self.all_windows().cloned().collect::<Vec<_>>() {
                if win_data(&w, |d| d.workspace == ws) {
                    win_data(&w, |d| {
                        d.floating = false;
                        d.snapped = None;
                    });
                }
            }
        } else {
            // Back to floating: each window gets its own size back.
            for w in self.space.elements().cloned().collect::<Vec<_>>() {
                if win_data(&w, |d| d.workspace == ws && d.restore.is_some() && d.snapped.is_none()) {
                    let rect = win_data(&w, |d| d.restore.take()).unwrap();
                    if let Some(t) = w.toplevel() {
                        t.with_pending_state(|s| {
                            for st in TILED {
                                s.states.unset(st);
                            }
                        });
                    }
                    win::configure(&w, rect.loc, Some(rect.size));
                    self.move_window(&w, rect.loc, false);
                }
            }
        }
        self.relayout();
        self.ipc_changed();
    }

    /// Lays out the active workspace if it's tiled.
    pub fn relayout(&mut self) {
        self.refit();
        let ws = self.active_workspace;
        if self.output.is_none() || !self.tiled_workspaces.contains(&ws) {
            return;
        }
        let tiles: Vec<Window> = self
            .space
            .elements()
            .filter(|w| {
                !win::is_override_redirect(w)
                    && win_data(w, |d| d.workspace == ws && !d.floating && !d.fullscreen && d.placed)
                    && !is_dialog(w)
            })
            .cloned()
            .collect();
        if tiles.is_empty() {
            return;
        }
        // The stacking order puts the newest last; the oldest is master.
        let mut ordered = tiles.clone();
        ordered.sort_by_key(|w| win_data(w, |d| d.id));
        let zone = self.usable_area();
        let g = self.gaps();
        let (x, y, w, h) = (zone.loc.x + g, zone.loc.y + g, zone.size.w - 2 * g, zone.size.h - 2 * g);
        let n = ordered.len() as i32;
        let ratio = self.config.workspaces.master_ratio.clamp(0.2, 0.8);
        for (i, win) in ordered.iter().enumerate() {
            if win_data(win, |d| d.restore.is_none()) {
                if let Some(loc) = self.space.element_location(win) {
                    let size = win.geometry().size;
                    win_data(win, |d| d.restore = Some(Rectangle::new(loc, size)));
                }
            }
            let i = i as i32;
            let rect = if n == 1 {
                Rectangle::new((x, y).into(), (w, h).into())
            } else if i == 0 {
                let mw = ((w - g) as f64 * ratio) as i32;
                Rectangle::new((x, y).into(), (mw, h).into())
            } else {
                let mw = ((w - g) as f64 * ratio) as i32;
                let sx = x + mw + g;
                let sw = w - mw - g;
                let count = n - 1;
                let sh = ((h - g * (count - 1)) / count).max(1);
                Rectangle::new((sx, y + (i - 1) * (sh + g)).into(), (sw, sh).into())
            };
            self.place_frame(win, rect, &TILED);
        }
    }
}

const TILED: [xdg_toplevel::State; 4] = [
    xdg_toplevel::State::TiledLeft,
    xdg_toplevel::State::TiledRight,
    xdg_toplevel::State::TiledTop,
    xdg_toplevel::State::TiledBottom,
];

fn tiled_states(edge: SnapEdge) -> &'static [xdg_toplevel::State] {
    use xdg_toplevel::State as S;
    match edge {
        SnapEdge::Left => &[S::TiledLeft, S::TiledTop, S::TiledBottom],
        SnapEdge::Right => &[S::TiledRight, S::TiledTop, S::TiledBottom],
        SnapEdge::TopLeft => &[S::TiledLeft, S::TiledTop],
        SnapEdge::TopRight => &[S::TiledRight, S::TiledTop],
        SnapEdge::BottomLeft => &[S::TiledLeft, S::TiledBottom],
        SnapEdge::BottomRight => &[S::TiledRight, S::TiledBottom],
        _ => &[],
    }
}

/// Dialogs (a parent, or a fixed size) float even on tiled workspaces.
pub fn is_dialog(w: &Window) -> bool {
    if let Some(t) = w.toplevel() {
        if t.parent().is_some() {
            return true;
        }
    }
    let (min, max) = win::size_limits(w);
    min.w > 0 && min == max
}

/// The frame `edge` gives in the free area `zone`, `g` clear of its sides.
/// Maximising is `Top`.
fn frame_in(zone: Rectangle<i32, Logical>, g: i32, edge: SnapEdge) -> Rectangle<i32, Logical> {
    let (x, y, w, h) = (zone.loc.x + g, zone.loc.y + g, zone.size.w - 2 * g, zone.size.h - 2 * g);
    let (hw, hh) = ((w - g) / 2, (h - g) / 2);
    let (rx, by) = (x + w - hw, y + h - hh);
    let r = |x, y, w, h| Rectangle::new((x, y).into(), (w, h).into());
    match edge {
        SnapEdge::Left => r(x, y, hw, h),
        SnapEdge::Right => r(rx, y, hw, h),
        SnapEdge::Top | SnapEdge::Restore => r(x, y, w, h),
        SnapEdge::TopLeft => r(x, y, hw, hh),
        SnapEdge::TopRight => r(rx, y, hw, hh),
        SnapEdge::BottomLeft => r(x, by, hw, hh),
        SnapEdge::BottomRight => r(rx, by, hw, hh),
        SnapEdge::Center => {
            let (cw, ch) = (w * 2 / 3, h * 3 / 4);
            r(x + (w - cw) / 2, y + (h - ch) / 2, cw, ch)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The free area with the bar (50) and the dock (92) out of it, on
    /// screens of several scales, and with the dock hidden.
    #[test]
    fn maximised_and_snapped_windows_stay_clear_of_the_dock() {
        let edges = [SnapEdge::Top, SnapEdge::Left, SnapEdge::Right, SnapEdge::TopLeft, SnapEdge::TopRight, SnapEdge::BottomLeft, SnapEdge::BottomRight, SnapEdge::Center];
        for (w, h) in [(1920, 1080), (1536, 864), (1280, 720), (960, 540)] {
            for dock in [92, 0] {
                let zone = Rectangle::<i32, Logical>::new((0, 50).into(), (w, h - 50 - dock).into());
                for g in [0, 8, 24] {
                    for edge in edges {
                        let f = frame_in(zone, g, edge);
                        assert!(f.loc.x >= g && f.loc.x + f.size.w <= w - g, "{w}x{h} {edge:?} {f:?}");
                        assert!(f.loc.y >= 50 + g && f.loc.y + f.size.h <= h - dock - g, "{w}x{h} dock {dock} {edge:?} {f:?}");
                    }
                    // Maximised: exactly the gap above the dock.
                    let max = frame_in(zone, g, SnapEdge::Top);
                    assert_eq!(h - dock - (max.loc.y + max.size.h), g);
                }
            }
        }
    }
}
