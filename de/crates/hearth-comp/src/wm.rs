//! Forge's window management: every window floats. New ones open in the
//! middle of the free area (the screen less the bar and dock). Windows are
//! raised and focused by a click, minimised out of the space (the dock
//! brings them back), maximised to the free area and back.

use forge_ipc::SnapEdge;
use smithay::{
    desktop::{
        PopupKind, Window, WindowSurfaceType, find_popup_root_surface, get_popup_toplevel_coords,
        layer_map_for_output,
    },
    output::Output,
    reexports::wayland_server::protocol::wl_surface::WlSurface,
    utils::{Logical, Point, Rectangle, SERIAL_COUNTER, Size},
    wayland::shell::{
        wlr_layer::{KeyboardInteractivity, Layer},
        xdg::PopupSurface,
    },
};

use crate::{
    anim,
    win,
    deco::{BAR_HEIGHT, Button, button_at},
    grabs::ResizeEdge,
    state::{Forge, win_data},
};

/// How far outside a window's frame the pointer can grab an edge to resize.
const EDGE: f64 = 8.0;

/// What's under the pointer.
pub enum Hit {
    /// A client surface, and where its origin is on screen.
    Surface(WlSurface, Point<f64, Logical>),
    /// A window's title bar, and the button there if any.
    Bar(Window, Option<Button>),
    Edge(Window, ResizeEdge),
    Nothing,
}

impl Forge {
    /// The screen area left for windows: the output less the bar's and
    /// dock's reserved space.
    pub fn usable_area(&self) -> Rectangle<i32, Logical> {
        let Some(output) = self.output.as_ref() else {
            return Rectangle::from_size((1280, 720).into());
        };
        let geo = self.space.output_geometry(output).unwrap_or_default();
        let mut zone = layer_map_for_output(output).non_exclusive_zone();
        zone.loc += geo.loc;
        zone
    }

    /// The whole window as drawn: its title bar (if Forge draws one) and
    /// its content.
    pub fn frame(&self, window: &Window) -> Option<Rectangle<i32, Logical>> {
        let loc = self.space.element_location(window)?;
        let size = window.geometry().size;
        let bar = if self.has_bar(window) { BAR_HEIGHT } else { 0 };
        Some(Rectangle::new((loc.x, loc.y - bar).into(), (size.w, size.h + bar).into()))
    }

    pub fn has_bar(&self, window: &Window) -> bool {
        win_data(window, |d| d.ssd && !d.fullscreen)
    }

    /// Minimised or on another workspace: in that list, not in the space.
    pub fn is_hidden(&self, window: &Window) -> bool {
        self.minimized.contains(window) || self.offscreen.contains(window)
    }

    /// The one way a window gets into the space. One that is minimised or on
    /// another workspace stays in its list and only remembers the place, so
    /// that a window is never in two.
    pub fn map(&mut self, window: &Window, loc: Point<i32, Logical>, activate: bool) {
        if self.offscreen.contains(window) {
            win_data(window, |d| d.ws_loc = Some(loc));
        } else if self.minimized.contains(window) {
            win_data(window, |d| if !d.fullscreen { d.parked = Some(loc) });
        } else {
            self.space.map_element(window.clone(), loc, activate);
        }
    }

    /// Puts a window at `loc` (its content's top-left), telling X11 windows
    /// where they now are.
    pub fn move_window(&mut self, window: &Window, loc: Point<i32, Logical>, activate: bool) {
        self.map(window, loc, activate);
        if window.x11_surface().is_some() {
            win::configure(window, loc, None);
        }
    }

    /// Centres a new window in the free area, its title bar included, and
    /// nudges it down-right if another window sits exactly there.
    pub fn place_new_window(&mut self, window: &Window) {
        let rule = self.rule_for(window);
        if let Some(r) = &rule {
            if r.no_decorations == Some(true) {
                win_data(window, |d| d.ssd = false);
            }
            if let Some(f) = r.float {
                win_data(window, |d| d.floating = f);
            }
            if let Some((w, h)) = r.size {
                win::configure(window, self.space.element_location(window).unwrap_or_default(), Some((w, h).into()));
            }
        }
        if crate::layout::is_dialog(window) {
            win_data(window, |d| d.floating = true);
        }
        let zone = self.usable_area();
        let mut size = match rule.as_ref().and_then(|r| r.size) {
            Some((w, h)) => (w, h).into(),
            None => window.geometry().size,
        };
        let bar = if self.has_bar(window) { BAR_HEIGHT } else { 0 };
        // A window that opened bigger than the free area (Chromium, or a
        // large one at a high scale) is asked to fit it: else it runs under
        // the dock. One that can't be that small keeps its own size.
        let gap = self.gaps();
        let room: smithay::utils::Size<i32, Logical> = (zone.size.w - gap * 2, zone.size.h - gap * 2 - bar).into();
        if !win_data(window, |d| d.fullscreen) && (size.w > zone.size.w || size.h + bar > zone.size.h) {
            size = (size.w.min(room.w), size.h.min(room.h)).into();
            win::configure(window, self.space.element_location(window).unwrap_or_default(), Some(size));
        }
        let mut loc = Point::<i32, Logical>::from((
            zone.loc.x + (zone.size.w - size.w).max(0) / 2,
            zone.loc.y + bar + (zone.size.h - size.h - bar).max(0) / 2,
        ));
        while self.space.elements().any(|w| w != window && self.space.element_location(w) == Some(loc)) {
            loc += Point::from((28, 28));
        }
        if self.gate_holds(window) {
            win_data(window, |d| d.deferred = false);
            if let Some(ws) = rule.and_then(|r| r.workspace) {
                win_data(window, |d| d.workspace = ws.clamp(1, crate::state::MAX_WORKSPACES));
            }
            self.hold_new(window, loc);
            return;
        }
        // The keyboard it was not given as it opened.
        let deferred = win_data(window, |d| std::mem::take(&mut d.deferred));
        let may = deferred && win::surface(window).is_none_or(|s| self.may_take_focus(&s));
        if deferred && !may {
            self.wants_attention(window);
        }
        // Asked for the whole screen before it had a size: it stays there,
        // and `loc` is where leaving fullscreen puts it.
        let behind = win_data(window, |d| d.attention);
        if win_data(window, |d| d.fullscreen) {
            win_data(window, |d| d.parked = Some(loc));
        } else {
            self.move_window(window, loc, !behind);
            if behind {
                self.keep_behind(window);
            }
        }
        if !self.is_hidden(window) && !self.show_open(window) {
            self.animate(window, anim::Kind::Open, anim::OPEN_MS);
        }
        if may {
            self.focus_window(window);
        }
        if let Some(ws) = rule.and_then(|r| r.workspace) {
            self.move_to_workspace(window, ws);
        }
        self.relayout();
        self.ipc_changed();
    }

    /// A new window Focus asks about waits where the minimised ones are: in
    /// the dock, without the keyboard.
    fn hold_new(&mut self, window: &Window, loc: Point<i32, Logical>) {
        let at = self.space.element_location(window).filter(|_| win_data(window, |d| d.fullscreen)).unwrap_or(loc);
        win_data(window, |d| d.parked = Some(at));
        window.set_activated(false);
        win::send(window);
        self.space.unmap_elem(window);
        self.minimized.push(window.clone());
        // It may have been given the keyboard before its app id was known.
        if self.focused_window().as_ref() == Some(window) {
            match self.top_window() {
                Some(top) => self.focus_window(&top),
                None => self.unfocus(),
            }
        }
        self.ask_focus(window, true);
        self.relayout();
        self.ipc_changed();
    }

    /// The first forge.toml window rule that matches a window.
    pub fn rule_for(&self, window: &Window) -> Option<forge_ipc::config::WindowRule> {
        // The rules were read under the new ids; a binary from before 2.0 still says the old one.
        let app = forge_ipc::legacy::app_id(&win::app_id(window));
        let title = win::title(window);
        self.config.window_rules.iter().find(|r| {
            let app_ok = match r.app_id.strip_suffix('*') {
                Some(prefix) => app.starts_with(prefix),
                None => r.app_id.is_empty() || app == r.app_id,
            };
            let title_ok = r.title_contains.as_ref().is_none_or(|t| title.contains(t.as_str()));
            app_ok && title_ok
        }).cloned()
    }

    /// Starts an animation on a window (nothing when they're off).
    pub fn animate(&mut self, window: &Window, kind: anim::Kind, ms: u64) {
        let a = anim::Anim::new(kind, ms, self.theme.theme.animations as f64);
        win_data(window, |d| d.anim = a);
    }

    /// A click brought `window` forward: a small press, if it wasn't
    /// already in front.
    pub fn click_focus(&mut self, window: &Window) {
        let was = self.focused_window();
        self.focus_window(window);
        if was.as_ref() != Some(window) && win_data(window, |d| d.anim.is_none()) {
            self.animate(window, anim::Kind::Pop, anim::POP_MS);
        }
    }

    /// Raises a window, gives it the keyboard and marks it active.
    pub fn focus_window(&mut self, window: &Window) {
        if win::is_override_redirect(window) || self.is_hidden(window) || win_data(window, |d| d.deferred) {
            return;
        }
        win_data(window, |d| d.attention = false);
        self.space.raise_element(window, true);
        if let (Some(xwm), Some(x)) = (self.xwm.as_mut(), window.x11_surface()) {
            let _ = xwm.raise_window(x);
        }
        let id = win_data(window, |d| d.id);
        self.switcher.focused(id);
        self.give_keyboard(win::focus(window));
        for w in self.space.elements() {
            win::send(w);
        }
        self.ipc_changed();
    }

    pub fn unfocus(&mut self) {
        for w in self.space.elements() {
            w.set_activated(false);
            win::send(w);
        }
        let keyboard = self.seat.get_keyboard().unwrap();
        keyboard.set_focus(self, None, SERIAL_COUNTER.next_serial());
        self.ipc_changed();
    }

    /// The focused window, if a window has the keyboard.
    pub fn focused_window(&self) -> Option<Window> {
        match self.seat.get_keyboard()?.current_focus()? {
            crate::focus::KbFocus::X11(x) => self.all_windows().find(|w| w.x11_surface() == Some(&x)).cloned(),
            crate::focus::KbFocus::Surface(s) => self.window_for(&s),
        }
    }

    /// The window on top that can take focus.
    pub fn top_window(&self) -> Option<Window> {
        self.space.elements().rev().find(|w| !win::is_override_redirect(w)).cloned()
    }

    pub fn minimize(&mut self, window: &Window) {
        let Some(loc) = self.space.element_location(window) else { return };
        crate::render::start_ghost(self, window, crate::render::Leave::Minimize);
        win_data(window, |d| d.parked = Some(loc));
        window.set_activated(false);
        self.space.unmap_elem(window);
        win_data(window, |d| d.last = None);
        self.minimized.push(window.clone());
        match self.top_window() {
            Some(top) => self.focus_window(&top),
            None => self.unfocus(),
        }
    }

    /// Something asks for this window to come forward: the user's Alt-Tab,
    /// dock, minimap or key, or a program. Focus may ask first.
    pub fn activate(&mut self, window: &Window) {
        if self.focused_window().as_ref() != Some(window) && self.gate_holds(window) {
            self.ask_focus(window, false);
            return;
        }
        self.activate_now(window);
    }

    /// Back from minimised (if it was) and focused.
    pub fn activate_now(&mut self, window: &Window) {
        // On another workspace: go there.
        let ws = win_data(window, |d| d.workspace);
        if ws != self.active_workspace {
            self.switch_workspace(ws);
        }
        if let Some(i) = self.minimized.iter().position(|w| w == window) {
            let window = self.minimized.remove(i);
            let loc = win_data(&window, |d| d.parked.take()).unwrap_or(self.usable_area().loc);
            // Back from wherever its minimise got to (or the dock).
            let from = self.ghosts.iter().find(|g| g.window() == Some(&window)).map(|g| g.look(std::time::Instant::now()));
            self.ghosts.retain(|g| g.window() != Some(&window));
            self.move_window(&window, loc, true);
            if self.show_restore(&window) {
                win_data(&window, |d| d.anim = None);
            } else if let Some(frame) = self.frame(&window) {
                let from = from.unwrap_or_else(|| {
                    let at = self.dock_point(win_data(&window, |d| d.id), frame);
                    anim::Look { rect: anim::shrunk_at(frame.to_f64(), at), alpha: 0.0 }
                });
                self.animate(&window, anim::Kind::Restore { from }, anim::RESTORE_MS);
            }
        }
        self.focus_window(window);
    }

    pub fn close(&mut self, window: &Window) {
        win::close(window);
    }

    /// Fills the free area (title bar included), as clear of the bar, the
    /// dock and the sides as snapped windows are, or goes back to where it
    /// was before.
    pub fn toggle_maximize(&mut self, window: &Window) {
        if win_data(window, |d| d.snapped.is_some()) {
            self.unsnap(window, None);
        }
        let before = self.frame(window);
        let restore = win_data(window, |d| d.restore.take());
        match restore {
            Some(rect) => {
                win::set_state(window, win::State::Maximized, false);
                win::configure(window, rect.loc, Some(rect.size));
                self.map(window, rect.loc, true);
            }
            None => {
                let Some(loc) = self.space.element_location(window) else { return };
                win_data(window, |d| d.restore = Some(Rectangle::new(loc, window.geometry().size)));
                let zone = self.snap_rect(SnapEdge::Top);
                self.fitted = zone;
                let bar = if self.has_bar(window) { BAR_HEIGHT } else { 0 };
                let at = Point::from((zone.loc.x, zone.loc.y + bar));
                win::set_state(window, win::State::Maximized, true);
                win::configure(window, at, Some((zone.size.w, zone.size.h - bar).into()));
                self.map(window, at, true);
            }
        }
        self.glide(window, before);
        self.focus_window(window);
    }

    /// The frame glides from `before` to the size the window was just
    /// asked to take.
    pub fn glide(&mut self, window: &Window, before: Option<Rectangle<i32, Logical>>) {
        let Some(before) = before else { return };
        let Some(loc) = self.space.element_location(window) else { return };
        let size = match window.toplevel() {
            Some(t) => t.with_pending_state(|s| s.size).unwrap_or(window.geometry().size),
            None => window.geometry().size,
        };
        let bar = if self.has_bar(window) { BAR_HEIGHT } else { 0 };
        let to = Rectangle::<i32, Logical>::new((loc.x, loc.y - bar).into(), (size.w, size.h + bar).into());
        if self.spring_to(window, before, to) {
            return;
        }
        // Mid-glide: from where it's drawn now.
        let now = std::time::Instant::now();
        let from = match win_data(window, |d| d.anim) {
            Some(a) if !a.done(now) => anim::window_look(before, Some(&a), 0.0, now).rect,
            _ => before.to_f64(),
        };
        self.animate(window, anim::Kind::Morph { from, to: to.to_f64() }, anim::MORPH_MS);
    }

    /// Where a minimised window goes: its icon in the dock (the shell says
    /// where each is), else the dock's middle, else the screen's bottom.
    pub fn dock_point(&self, window: u32, fallback: Rectangle<i32, Logical>) -> Point<f64, Logical> {
        let Some(output) = self.output.as_ref() else { return fallback.loc.to_f64() };
        let out = self.space.output_geometry(output).unwrap_or_default();
        match crate::render::find_layer(output, "forge-dock") {
            Some((_, g)) => {
                // Icon places are relative to the dock's surface.
                let (x, y) = match self.dock_targets.get(&window) {
                    Some(r) => (r.x as f64 + r.w as f64 / 2.0, r.y as f64 + r.h as f64 / 2.0),
                    None => (g.size.w as f64 / 2.0, g.size.h as f64 / 2.0),
                };
                Point::from(((out.loc.x + g.loc.x) as f64 + x, (out.loc.y + g.loc.y) as f64 + y))
            }
            None => Point::from((out.loc.x as f64 + out.size.w as f64 / 2.0, (out.loc.y + out.size.h) as f64)),
        }
    }

    /// Fullscreen covers the whole screen, bar and dock too (games, video).
    pub fn set_fullscreen(&mut self, window: &Window, on: bool) {
        let Some(output) = self.output.clone() else { return };
        self.fullscreen_at(window, on, &output, false);
    }

    /// The same, on the screen the app names (slides on the projector); one
    /// that is fullscreen already moves there.
    pub fn fill_screen(&mut self, window: &Window, output: Option<Output>) {
        match output.filter(|o| self.space.outputs().any(|mapped| mapped == o)) {
            Some(output) => self.fullscreen_at(window, true, &output, true),
            None => self.set_fullscreen(window, true),
        }
    }

    /// Whether the front window on this screen is a fullscreen one: it covers
    /// the bar and dock there, whatever is in front on another screen.
    pub fn fullscreen_on(&self, output: &Output) -> bool {
        let Some(area) = self.space.output_geometry(output) else { return false };
        let front = self.space.elements().rev().find(|w| self.frame(w).is_some_and(|f| f.overlaps(area)));
        front.is_some_and(|w| win_data(w, |d| d.fullscreen))
    }

    fn fullscreen_at(&mut self, window: &Window, on: bool, output: &Output, named: bool) {
        let was = win_data(window, |d| d.fullscreen);
        let geo = self.space.output_geometry(output).unwrap_or_default();
        if on && was && named && self.space.element_location(window).is_some_and(|at| at != geo.loc) {
            win::configure(window, geo.loc, Some(geo.size));
            self.map(window, geo.loc, true);
            self.focus_window(window);
            self.relayout();
            return;
        }
        if on == was {
            win::send(window);
            return;
        }
        let before = self.frame(window);
        if on {
            let loc = self.space.element_location(window).or_else(|| win_data(window, |d| d.ws_loc.or(d.parked))).unwrap_or_default();
            win_data(window, |d| {
                d.fullscreen = true;
                d.parked = Some(loc);
            });
            win::set_state(window, win::State::Fullscreen, true);
            win::configure(window, geo.loc, Some(geo.size));
            self.map(window, geo.loc, true);
        } else {
            let loc = win_data(window, |d| {
                d.fullscreen = false;
                d.parked.take()
            });
            win::set_state(window, win::State::Fullscreen, false);
            // One that was maximised or snapped is so again, in the free area as
            // it is now; any other picks its old size itself.
            let held = win_data(window, |d| d.restore.is_some().then_some(d.snapped));
            let (loc, size) = match held {
                Some(snapped) => {
                    let frame = self.snap_rect(snapped.unwrap_or(SnapEdge::Top));
                    let bar = if self.has_bar(window) { BAR_HEIGHT } else { 0 };
                    let size = Size::from((frame.size.w.max(1), (frame.size.h - bar).max(1)));
                    (Point::from((frame.loc.x, frame.loc.y + bar)), Some(size))
                }
                None => (loc.unwrap_or_else(|| self.usable_area().loc), None),
            };
            win::configure(window, loc, size);
            self.map(window, loc, true);
        }
        // No glide in or out of fullscreen: games and videos would stretch
        // for a moment, and the size it comes back to isn't known yet.
        let _ = before;
        win_data(window, |d| d.anim = None);
        self.focus_window(window);
        self.update_idle_inhibit();
        self.relayout();
    }

    /// A layer surface that asks for the keyboard outright (a launcher, a
    /// lock screen) gets it as soon as it's there.
    pub fn focus_exclusive_layer(&mut self) {
        let Some(output) = self.output.clone() else { return };
        let surface = {
            let map = layer_map_for_output(&output);
            map.layers()
                .rev()
                .find(|l| {
                    matches!(l.layer(), Layer::Top | Layer::Overlay)
                        && l.cached_state().keyboard_interactivity == KeyboardInteractivity::Exclusive
                })
                .map(|l| l.wl_surface().clone())
        };
        if let Some(surface) = surface.map(crate::focus::KbFocus::from) {
            let keyboard = self.seat.get_keyboard().unwrap();
            if keyboard.current_focus().as_ref() != Some(&surface) {
                self.give_keyboard(Some(surface));
            }
        }
    }

    /// A shell layer holding the keyboard that no longer takes it (the
    /// shell's overlay when its launcher or panel closes: the surface stays,
    /// only its keyboard mode goes to none) hands it back to the top window,
    /// so Super+Q and friends act on that window again.
    pub fn release_layer_focus(&mut self) {
        let keyboard = self.seat.get_keyboard().unwrap();
        let Some(crate::focus::KbFocus::Surface(focus)) = keyboard.current_focus() else { return };
        let released = self.space.outputs().any(|output| {
            layer_map_for_output(output)
                .layer_for_surface(&focus, WindowSurfaceType::TOPLEVEL)
                .is_some_and(|l| l.cached_state().keyboard_interactivity == KeyboardInteractivity::None)
        });
        if !released {
            return;
        }
        match self.top_window() {
            Some(top) => self.focus_window(&top),
            None => keyboard.set_focus(self, None, SERIAL_COUNTER.next_serial()),
        }
    }

    /// What's at a point: the shell's top layers first, then windows front
    /// to back (their edges, title bars, then content), then the layers
    /// under the windows (the wallpaper).
    pub fn under(&self, pos: Point<f64, Logical>) -> Hit {
        let Some(output) = self.output.as_ref() else { return Hit::Nothing };
        let out_loc = self.space.output_geometry(output).unwrap_or_default().loc.to_f64();

        // The permission question is over everything.
        if !self.lock.is_locked() {
            let map = layer_map_for_output(output);
            for layer in map.layers().rev().filter(|l| l.namespace() == crate::permissions::ASK) {
                let geo = map.layer_geometry(layer).unwrap_or_default();
                if let Some((surface, at)) = layer.surface_under(pos - out_loc - geo.loc.to_f64(), WindowSurfaceType::ALL) {
                    return Hit::Surface(surface, (at + geo.loc).to_f64() + out_loc);
                }
            }
        }

        let layer_hit = |layers: &[Layer]| {
            let map = layer_map_for_output(output);
            for layer in map.layers().rev().filter(|l| layers.contains(&l.layer())) {
                let geo = map.layer_geometry(layer).unwrap_or_default();
                let local = pos - out_loc - geo.loc.to_f64();
                if let Some((surface, at)) = layer.surface_under(local, WindowSurfaceType::ALL) {
                    return Some(Hit::Surface(surface, (at + geo.loc).to_f64() + out_loc));
                }
            }
            None
        };

        // A fullscreen window on top covers the bar and dock.
        let fullscreen_top = self.fullscreen_on(output);
        if !fullscreen_top {
            if let Some(hit) = layer_hit(&[Layer::Overlay, Layer::Top]) {
                return hit;
            }
        } else if let Some(hit) = layer_hit(&[Layer::Overlay]) {
            return hit;
        }

        for window in self.space.elements().rev() {
            let Some(frame) = self.frame(window) else { continue };
            let loc = self.space.element_location(window).unwrap();
            let bar = self.has_bar(window);
            // Forge's own apps draw no frame at all, so their edges are ours too.
            let framed = bar || (crate::render::is_forge_app(window) && win_data(window, |d| !d.fullscreen));
            let resizable = framed && win_data(window, |d| d.restore.is_none());

            // Content (and popups, which can reach outside the frame).
            let origin = (loc - window.geometry().loc).to_f64();
            if let Some((surface, at)) = window.surface_under(pos - origin, WindowSurfaceType::ALL) {
                return Hit::Surface(surface, at.to_f64() + origin);
            }
            let f = frame.to_f64();
            if bar && pos.x >= f.loc.x && pos.x < f.loc.x + f.size.w && pos.y >= f.loc.y && pos.y < f.loc.y + BAR_HEIGHT as f64 {
                let local = pos - f.loc;
                // The top edge stays grabbable along the bar's top few pixels.
                if resizable && local.y < 3.0 {
                    return Hit::Edge(window.clone(), ResizeEdge::TOP);
                }
                return Hit::Bar(window.clone(), button_at(frame.size.w, local));
            }
            if resizable {
                let grown = Rectangle::new(f.loc - Point::from((EDGE, EDGE)), f.size + (2.0 * EDGE, 2.0 * EDGE).into());
                if grown.contains(pos) && !f.contains(pos) {
                    let mut edges = ResizeEdge::empty();
                    if pos.x < f.loc.x + EDGE {
                        edges |= ResizeEdge::LEFT;
                    } else if pos.x > f.loc.x + f.size.w - EDGE {
                        edges |= ResizeEdge::RIGHT;
                    }
                    if pos.y < f.loc.y + EDGE {
                        edges |= ResizeEdge::TOP;
                    } else if pos.y > f.loc.y + f.size.h - EDGE {
                        edges |= ResizeEdge::BOTTOM;
                    }
                    return Hit::Edge(window.clone(), edges);
                }
            }
        }

        layer_hit(&[Layer::Bottom, Layer::Background]).unwrap_or(Hit::Nothing)
    }

    /// Keeps a popup (a menu) on screen.
    pub fn unconstrain_popup(&self, popup: &PopupSurface) {
        let Ok(root) = find_popup_root_surface(&PopupKind::Xdg(popup.clone())) else { return };
        let Some(window) = self.window_for(&root) else { return };
        let Some(output) = self.output.as_ref() else { return };
        let Some(window_geo) = self.space.element_geometry(&window) else { return };
        let mut target = self.space.output_geometry(output).unwrap_or_default();
        target.loc -= get_popup_toplevel_coords(&PopupKind::Xdg(popup.clone()));
        target.loc -= window_geo.loc;
        popup.with_pending_state(|state| {
            state.geometry = state.positioner.get_unconstrained_geometry(target);
        });
    }
}
