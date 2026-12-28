//! The Wayland protocols beyond windows and layers: frame timing
//! (presentation-time), focus stealing rules (xdg-activation), HiDPI
//! (fractional-scale, viewporter), idle (idle-inhibit, ext-idle-notify),
//! games (pointer-constraints, relative-pointer, keyboard-shortcuts-
//! inhibit), the taskbar (ext-foreign-toplevel-list), NVIDIA explicit sync
//! (linux-drm-syncobj, real screens only), the clipboard manager protocol
//! (wlr-data-control) and cursor-shape.
//!
//! Every new global needs a decision: may a sandboxed app see it? If not,
//! give it `vkeyboard::trusted` as its filter. (sandbox_tests.rs lists them.)

use std::{
    collections::HashMap,
    sync::atomic::{AtomicU8, Ordering},
};

use smithay::{
    delegate_cursor_shape, delegate_data_control, delegate_fractional_scale, delegate_idle_inhibit,
    delegate_keyboard_shortcuts_inhibit, delegate_pointer_constraints,
    delegate_presentation, delegate_relative_pointer, delegate_single_pixel_buffer, delegate_viewporter,
    delegate_xdg_activation,
    input::{
        Seat,
        pointer::{CursorImageStatus, PointerHandle},
    },
    reexports::{
        calloop::LoopHandle,
        wayland_server::{DisplayHandle, protocol::wl_surface::WlSurface},
    },
    utils::{Logical, Point, Rectangle, Size},
    wayland::{
        compositor::{get_parent, with_states},
        cursor_shape::CursorShapeManagerState,
        drm_syncobj::{DrmSyncobjHandler, DrmSyncobjState},
        foreign_toplevel_list::{ForeignToplevelHandle, ForeignToplevelListHandler, ForeignToplevelListState},
        fractional_scale::{FractionalScaleHandler, FractionalScaleManagerState, with_fractional_scale},
        idle_inhibit::{IdleInhibitHandler, IdleInhibitManagerState},
        idle_notify::{IdleNotificationUserData, IdleNotifierHandler, IdleNotifierState},
        keyboard_shortcuts_inhibit::{
            KeyboardShortcutsInhibitHandler, KeyboardShortcutsInhibitState, KeyboardShortcutsInhibitor,
        },
        pointer_constraints::{PointerConstraintsHandler, PointerConstraintsState, with_pointer_constraint},
        presentation::PresentationState,
        relative_pointer::RelativePointerManagerState,
        seat::WaylandFocus,
        selection::wlr_data_control::{DataControlHandler, DataControlState},
        single_pixel_buffer::SinglePixelBufferState,
        tablet_manager::TabletSeatHandler,
        viewporter::ViewporterState,
        xdg_activation::{XdgActivationHandler, XdgActivationState, XdgActivationToken, XdgActivationTokenData},
    },
};

use std::time::Instant;

use smithay::{
    reexports::{
        wayland_protocols::ext::idle_notify::v1::server::{ext_idle_notification_v1::ExtIdleNotificationV1, ext_idle_notifier_v1::ExtIdleNotifierV1},
        wayland_server::{Client, DataInit, GlobalDispatch, New, delegate_dispatch},
    },
    backend::{
        allocator::{Buffer as _, format::has_alpha},
        renderer::utils::{RendererSurfaceState, RendererSurfaceStateUserData},
    },
    reexports::wayland_server::protocol::wl_shm,
    wayland::{
        compositor::{TraversalAction, with_surface_tree_downward},
        dmabuf::get_dmabuf,
        shm::with_buffer_contents,
        single_pixel_buffer::get_single_pixel_buffer,
    },
};

use smithay::{
    backend::renderer::utils::with_renderer_surface_state,
    desktop::{Window, WindowSurfaceType, find_popup_root_surface, layer_map_for_output},
};

use crate::state::{ClientState, Forge, win_data};

#[allow(dead_code)] // Globals kept alive by being held.
pub struct Protocols {
    pub presentation: PresentationState,
    pub activation: XdgActivationState,
    pub fractional_scale: FractionalScaleManagerState,
    pub viewporter: ViewporterState,
    pub idle_inhibit: IdleInhibitManagerState,
    pub idle_notifier: IdleNotifierState<Forge>,
    pub pointer_constraints: PointerConstraintsState,
    pub relative_pointer: RelativePointerManagerState,
    pub foreign_toplevels: ForeignToplevelListState,
    pub foreign_handles: HashMap<u32, ForeignToplevelHandle>,
    pub shortcuts_inhibit: KeyboardShortcutsInhibitState,
    pub single_pixel: SinglePixelBufferState,
    pub cursor_shape: CursorShapeManagerState,
    /// Set by the DRM backend when the GPU supports syncobj eventfds.
    pub syncobj: Option<DrmSyncobjState>,
    /// The surfaces with an idle inhibitor, and how many each has.
    // Hashed by the object's id, which does not change.
    #[allow(clippy::mutable_key_type)]
    pub inhibitors: HashMap<WlSurface, u32>,
}

impl Protocols {
    pub fn new(dh: &DisplayHandle, handle: &LoopHandle<'static, Forge>) -> Self {
        Protocols {
            // CLOCK_MONOTONIC.
            presentation: PresentationState::new::<Forge>(dh, 1),
            activation: XdgActivationState::new::<Forge>(dh),
            fractional_scale: FractionalScaleManagerState::new::<Forge>(dh),
            viewporter: ViewporterState::new::<Forge>(dh),
            idle_inhibit: IdleInhibitManagerState::new::<Forge>(dh),
            idle_notifier: IdleNotifierState::new(dh, handle.clone()),
            pointer_constraints: PointerConstraintsState::new::<Forge>(dh),
            relative_pointer: RelativePointerManagerState::new::<Forge>(dh),
            foreign_toplevels: ForeignToplevelListState::new_with_filter::<Forge>(dh, crate::vkeyboard::trusted),
            foreign_handles: HashMap::new(),
            shortcuts_inhibit: KeyboardShortcutsInhibitState::new::<Forge>(dh),
            single_pixel: SinglePixelBufferState::new::<Forge>(dh),
            cursor_shape: CursorShapeManagerState::new::<Forge>(dh),
            syncobj: None,
            inhibitors: HashMap::new(),
        }
    }
}

// --- Presentation, viewporter, single-pixel ---------------------------------------
delegate_presentation!(Forge);
delegate_viewporter!(Forge);
delegate_single_pixel_buffer!(Forge);

// --- Clipboard managers (cliphist, wl-clipboard --watch) ----------------------------
impl DataControlHandler for Forge {
    fn data_control_state(&self) -> &DataControlState {
        &self.data_control_state
    }
}
delegate_data_control!(Forge);

// --- Cursor shape ---------------------------------------------------------------------
impl TabletSeatHandler for Forge {
    fn tablet_tool_image(&mut self, _tool: &smithay::backend::input::TabletToolDescriptor, image: CursorImageStatus) {
        self.cursor_status = image;
    }
}
delegate_cursor_shape!(Forge);

// --- xdg-activation: an app may raise another (a link opening the browser) -----------

/// Activation tokens a box may have unspent.
const TOKENS: usize = 8;

/// Left on a token that may bring a window to the front.
struct Stands(Instant);

impl XdgActivationHandler for Forge {
    fn activation_state(&mut self) -> &mut XdgActivationState {
        &mut self.protocols.activation
    }

    fn token_created(&mut self, _token: XdgActivationToken, data: XdgActivationTokenData) -> bool {
        let boxed = data
            .client_id
            .as_ref()
            .and_then(|id| self.display_handle.backend_handle().get_client_data(id.clone()).ok())
            .is_some_and(|d| d.downcast_ref::<ClientState>().is_some_and(|c| c.sandboxed));
        // Old ones are of no use, and a box may have only a few at a time.
        self.protocols.activation.retain_tokens(|_, d| d.timestamp.elapsed() < crate::guard::RECENT);
        if boxed && let Some(mine) = data.client_id.as_ref().map(|c| self.owner(c)) {
            let theirs = self.protocols.activation.tokens().filter(|(_, d)| d.client_id.as_ref().is_some_and(|c| self.owner(c) == mine));
            if theirs.count() >= TOKENS {
                return false;
            }
        }
        // A box's token stands on the user's own key or click in its window.
        // Outside a box, launchers make tokens without one: that stays.
        let stands = match (boxed, data.client_id.as_ref(), data.serial.as_ref()) {
            (true, Some(client), Some((serial, _))) => self.box_input(client, *serial),
            (true, ..) => None,
            (false, _, Some((serial, _))) => {
                let keyboard = self.seat.get_keyboard().unwrap();
                if !keyboard.last_enter().map(|e| serial.is_no_older_than(&e)).unwrap_or(true) {
                    return false;
                }
                Some(Instant::now())
            }
            (false, _, None) => Some(Instant::now()),
        };
        if let Some(at) = stands {
            data.user_data.insert_if_missing_threadsafe(|| Stands(at));
        }
        true
    }

    fn request_activation(&mut self, _token: XdgActivationToken, token_data: XdgActivationTokenData, surface: WlSurface) {
        if token_data.timestamp.elapsed().as_secs() >= 10 {
            return;
        }
        let Some(window) = self.window_for(&surface) else { return };
        // Asked again here: what stood when the token was made may not now.
        let stands = |s: &Stands| s.0.elapsed() < crate::guard::RECENT && !(self.is_boxed(&surface) && self.used_elsewhere_since(&surface, s.0));
        if token_data.user_data.get::<Stands>().is_some_and(stands) {
            self.activate(&window);
        } else {
            self.wants_attention(&window);
        }
    }
}
delegate_xdg_activation!(Forge);

// --- Fractional scale -------------------------------------------------------------------
impl FractionalScaleHandler for Forge {
    fn new_fractional_scale(&mut self, surface: WlSurface) {
        let mut root = surface.clone();
        while let Some(parent) = get_parent(&root) {
            root = parent;
        }
        let output = self
            .window_for(&root)
            .and_then(|w| self.space.outputs_for_element(&w).first().cloned())
            .or_else(|| self.output.clone());
        if let Some(output) = output {
            let scale = output.current_scale().fractional_scale();
            with_states(&surface, |states| {
                with_fractional_scale(states, |fs| fs.set_preferred_scale(scale));
            });
        }
    }
}
delegate_fractional_scale!(Forge);

// --- Idle --------------------------------------------------------------------------------
impl IdleInhibitHandler for Forge {
    // Counted by surface, and only a change in the surfaces is looked into:
    // a program may make and drop these as fast as it likes.
    fn inhibit(&mut self, surface: WlSurface) {
        if let Some(n) = self.protocols.inhibitors.get_mut(&surface) {
            *n += 1;
            return;
        }
        let mine = self.owner_of(&surface);
        let theirs = self.protocols.inhibitors.keys().filter(|s| self.owner_of(s) == mine).count();
        if theirs >= INHIBITED_SURFACES {
            return;
        }
        self.protocols.inhibitors.insert(surface, 1);
        self.update_idle_inhibit();
    }

    fn uninhibit(&mut self, surface: WlSurface) {
        let Some(n) = self.protocols.inhibitors.get_mut(&surface) else { return };
        *n -= 1;
        if *n == 0 {
            self.protocols.inhibitors.remove(&surface);
            self.update_idle_inhibit();
        }
    }
}
delegate_idle_inhibit!(Forge);

impl IdleNotifierHandler for Forge {
    fn idle_notifier_state(&mut self) -> &mut IdleNotifierState<Self> {
        &mut self.protocols.idle_notifier
    }
}
// Not for boxes: it says when the user is at the keyboard, and smithay sets
// no bound to it. So the global's filter is ours, not `delegate_idle_notify`.
impl GlobalDispatch<ExtIdleNotifierV1, ()> for Forge {
    fn bind(_: &mut Forge, _: &DisplayHandle, _: &Client, resource: New<ExtIdleNotifierV1>, _: &(), init: &mut DataInit<'_, Forge>) {
        init.init(resource, ());
    }

    fn can_view(client: Client, _: &()) -> bool {
        crate::vkeyboard::trusted(&client)
    }
}
delegate_dispatch!(Forge: [ExtIdleNotifierV1: ()] => IdleNotifierState<Forge>);
delegate_dispatch!(Forge: [ExtIdleNotificationV1: IdleNotificationUserData] => IdleNotifierState<Forge>);

/// Surfaces one box, or program, may hold the screen awake with.
const INHIBITED_SURFACES: usize = 8;
/// A window narrower or lower than this is not one anybody watches.
const SEEN: i32 = 64;
/// What of a box's window without the keyboard must show: this much in one
/// piece, and a quarter of it in all.
const PART: (i32, i32) = (200, 150);

/// What a surface's last picture is known to show, from the least.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Picture {
    /// Nothing, or nothing to speak of.
    Clear,
    /// It may be see-through all over, and that cannot be known cheaply.
    Unknown,
    Shown,
}

/// Left on a box's surface at each commit.
struct Committed(AtomicU8);

/// Of 256 points, how many must be at least half opaque for a picture to count.
const OPAQUE_POINTS: usize = 128;
const OPAQUE: u8 = 128;

/// Whether these cover a quarter of a surface of this size, each part once.
fn covers_quarter(size: Size<i32, Logical>, regions: &[Rectangle<i32, Logical>]) -> bool {
    let area = |r: &Rectangle<i32, Logical>| i64::from(r.size.w) * i64::from(r.size.h);
    let whole = Rectangle::from_size(size);
    let left: i64 = whole.subtract_rects(regions.iter().copied()).iter().map(area).sum();
    area(&whole) > 0 && 4 * (area(&whole) - left) >= area(&whole)
}

fn look(state: &RendererSurfaceState) -> Picture {
    let Some(buffer) = state.buffer() else { return Picture::Clear };
    if let Ok(pixel) = get_single_pixel_buffer(buffer) {
        return if pixel.rgba8888()[3] >= OPAQUE { Picture::Shown } else { Picture::Clear };
    }
    // SAFETY: read within the length given, while smithay holds the pool.
    let shm = with_buffer_contents(buffer, |ptr, len, data| {
        match data.format {
            wl_shm::Format::Xrgb8888 | wl_shm::Format::Xbgr8888 => return Picture::Shown,
            wl_shm::Format::Argb8888 | wl_shm::Format::Abgr8888 => {}
            _ => return Picture::Unknown,
        }
        let (w, h, stride, start) = (data.width.max(0) as usize, data.height.max(0) as usize, data.stride.max(0) as usize, data.offset.max(0) as usize);
        let opaque = (0..256)
            .filter(|i| {
                let (x, y) = ((2 * (i % 16) + 1) * w / 32, (2 * (i / 16) + 1) * h / 32);
                let at = start + y * stride + x * 4 + 3;
                at < len && unsafe { ptr.add(at).read_volatile() } >= OPAQUE
            })
            .count();
        if opaque >= OPAQUE_POINTS { Picture::Shown } else { Picture::Clear }
    });
    if let Ok(picture) = shm {
        return picture;
    }
    let see_through = get_dmabuf(buffer).map_or(true, |d| has_alpha(d.format().code));
    // What the program calls opaque is drawn so.
    let said = state.view().zip(state.opaque_regions()).is_some_and(|(v, r)| covers_quarter(v.dst, r));
    if !see_through || said { Picture::Shown } else { Picture::Unknown }
}

impl Forge {
    /// Keeps what a box's surfaces show as they commit it: looked at later,
    /// the memory could hold something else than what is on the screen.
    pub fn note_picture(&mut self, surface: &WlSurface) {
        if !self.is_boxed(surface) {
            return;
        }
        with_surface_tree_downward(
            surface,
            (),
            |_, _, _| TraversalAction::DoChildren(()),
            |_, states, _| {
                let Some(state) = states.data_map.get::<RendererSurfaceStateUserData>() else { return };
                let state = state.lock().unwrap();
                let big = state.view().is_some_and(|v| v.dst.w >= SEEN && v.dst.h >= SEEN);
                let picture = if big { look(&state) } else { Picture::Clear };
                states.data_map.insert_if_missing_threadsafe(|| Committed(AtomicU8::new(0)));
                states.data_map.get::<Committed>().unwrap().0.store(picture as u8, Ordering::Relaxed);
            },
            |_, _, _| true,
        );
    }

    /// The most any surface of this window shows.
    fn window_picture(&self, window: &Window) -> Picture {
        let mut most = Picture::Clear as u8;
        if let Some(root) = window.wl_surface() {
            with_surface_tree_downward(
                &root,
                (),
                |_, _, _| TraversalAction::DoChildren(()),
                |_, states, _| most = most.max(states.data_map.get::<Committed>().map_or(0, |c| c.0.load(Ordering::Relaxed))),
                |_, _, _| true,
            );
        }
        [Picture::Clear, Picture::Unknown, Picture::Shown][most as usize]
    }

    pub fn update_idle_inhibit(&mut self) {
        use smithay::utils::IsAlive;
        self.protocols.inhibitors.retain(|s, _| s.alive());
        // A box alone holds it off only so long with nobody there.
        let box_may = self.idle.last_activity.elapsed() < self.idle.box_hold;
        let holds = |s: &WlSurface| self.on_screen(s) && (box_may || !self.is_boxed(s));
        // Only what can be seen keeps the screen awake: else any program, with
        // a surface it never shows, would keep it from ever locking.
        let inhibited = !self.lock.is_locked()
            && (self.protocols.inhibitors.keys().any(&holds)
                // A fullscreen window on screen also does (games, video).
                || self.space.elements().any(|w| win_data(w, |d| d.fullscreen) && w.wl_surface().map_or_else(|| !self.window_boxed(w), |s| holds(&s))));
        self.protocols.idle_notifier.set_is_inhibited(inhibited);
        self.idle.inhibited = inhibited;
    }

    /// Whether this surface is shown: it has a picture, and belongs to a
    /// window or a shell layer that is on a screen now.
    fn on_screen(&self, surface: &WlSurface) -> bool {
        let shown = |s: &WlSurface| with_renderer_surface_state(s, |state| state.buffer().is_some()).unwrap_or(false);
        let mut root = surface.clone();
        while let Some(parent) = get_parent(&root) {
            root = parent;
        }
        if let Some(popup) = self.popups.find_popup(&root) {
            match find_popup_root_surface(&popup) {
                Ok(s) => root = s,
                Err(_) => return false,
            }
        }
        if !shown(surface) || !shown(&root) {
            return false;
        }
        let outputs: Vec<_> = self.space.outputs().cloned().collect();
        if let Some(window) = self.window_for(&root) {
            let on = |at| outputs.iter().any(|o| self.space.output_geometry(o).is_some_and(|g| g.overlaps(at)));
            return self.space.element_bbox(&window).is_some_and(on) && (!self.is_boxed(&root) || self.in_view(&window));
        }
        outputs.iter().any(|o| layer_map_for_output(o).layer_for_surface(&root, WindowSurfaceType::TOPLEVEL).is_some())
    }

    /// What a box's window must be for it to count: of a size to be seen, not
    /// see-through, on a screen and uncovered; and then the one the user is
    /// at, one that fills a screen, or one with a good part showing.
    fn in_view(&self, window: &Window) -> bool {
        let size = window.geometry().size;
        if size.w < SEEN || size.h < SEEN {
            return false;
        }
        let Some(frame) = self.frame(window) else { return false };
        let above: Vec<_> = self.space.elements().skip_while(|w| *w != window).skip(1).filter_map(|w| self.frame(w)).collect();
        let outputs: Vec<_> = self.space.outputs().filter_map(|o| self.space.output_geometry(o)).collect();
        let parts: Vec<_> = outputs.iter().filter_map(|o| o.intersection(frame)).flat_map(|shown| shown.subtract_rects(above.iter().copied())).collect();
        let focused = self.focused_window().as_ref() == Some(window);
        match self.window_picture(window) {
            Picture::Clear => false,
            Picture::Unknown => focused && !parts.is_empty(),
            Picture::Shown if parts.is_empty() => false,
            Picture::Shown => {
                let area = |w: i32, h: i32| i64::from(w) * i64::from(h);
                focused
                    || outputs.iter().any(|o| frame.contains_rect(*o))
                    || (parts.iter().any(|r| r.size.w >= PART.0 && r.size.h >= PART.1)
                        && 4 * parts.iter().map(|r| area(r.size.w, r.size.h)).sum::<i64>() >= area(frame.size.w, frame.size.h))
            }
        }
    }
}

// --- Games: pointer lock and raw motion ---------------------------------------------------
impl PointerConstraintsHandler for Forge {
    fn new_constraint(&mut self, surface: &WlSurface, pointer: &PointerHandle<Self>) {
        if pointer.current_focus().as_ref() == Some(surface) {
            with_pointer_constraint(surface, pointer, |c| {
                if let Some(c) = c {
                    c.activate();
                }
            });
        }
    }

    fn cursor_position_hint(&mut self, surface: &WlSurface, pointer: &PointerHandle<Self>, location: Point<f64, Logical>) {
        let active = with_pointer_constraint(surface, pointer, |c| c.is_some_and(|c| c.is_active()));
        if !active {
            return;
        }
        let origin = self
            .space
            .elements()
            .find(|w| w.wl_surface().as_deref() == Some(surface))
            .and_then(|w| self.space.element_location(w).map(|l| l - w.geometry().loc))
            .unwrap_or_default()
            .to_f64();
        // A hint off every screen would leave the pointer out of sight.
        let to = origin + location;
        let screens: Vec<_> = self.space.outputs().filter_map(|o| self.space.output_geometry(o)).collect();
        pointer.set_location(crate::recovery::pointer_home(to, &screens).unwrap_or(to));
    }
}
delegate_pointer_constraints!(Forge);
delegate_relative_pointer!(Forge);

impl KeyboardShortcutsInhibitHandler for Forge {
    fn keyboard_shortcuts_inhibit_state(&mut self) -> &mut KeyboardShortcutsInhibitState {
        &mut self.protocols.shortcuts_inhibit
    }

    fn new_inhibitor(&mut self, inhibitor: KeyboardShortcutsInhibitor) {
        // Games and remote desktops get Super & co. Never theirs: the lock's
        // key binding (Super+L) and Ctrl+Alt+F1-F12, the ways out of a program
        // that holds every key. A box's holds them only while it fills the
        // screen and has the keyboard (`shortcuts_inhibited`).
        inhibitor.activate();
    }
}
delegate_keyboard_shortcuts_inhibit!(Forge);

impl Forge {
    /// The focused surface asked for every key (and still has focus).
    pub fn shortcuts_inhibited(&self) -> bool {
        let Some(focus) = self.seat.get_keyboard().and_then(|k| k.current_focus()).and_then(|f| f.wl()) else { return false };
        smithay::wayland::keyboard_shortcuts_inhibit::KeyboardShortcutsInhibitorSeat::keyboard_shortcuts_inhibitor_for_surface(&self.seat, &focus)
            .is_some_and(|i| i.is_active())
            && (!self.is_boxed(&focus) || self.focused_window().is_some_and(|w| win_data(&w, |d| d.fullscreen)))
    }
}

// --- Explicit sync (NVIDIA 555+) ------------------------------------------------------------
impl DrmSyncobjHandler for Forge {
    fn drm_syncobj_state(&mut self) -> Option<&mut DrmSyncobjState> {
        self.protocols.syncobj.as_mut()
    }
}
smithay::delegate_drm_syncobj!(Forge);

// --- The taskbar's window list (ext-foreign-toplevel-list) ----------------------------------
impl ForeignToplevelListHandler for Forge {
    fn foreign_toplevel_list_state(&mut self) -> &mut ForeignToplevelListState {
        &mut self.protocols.foreign_toplevels
    }
}
smithay::delegate_foreign_toplevel_list!(Forge);

impl Forge {
    /// Brings ext-foreign-toplevel-list in line with the window list.
    pub fn foreign_toplevels_update(&mut self) {
        let windows: Vec<(u32, String, String)> = self
            .all_windows()
            .filter(|w| !crate::win::is_override_redirect(w))
            .map(|w| (win_data(w, |d| d.id), crate::win::title(w), crate::win::app_id(w)))
            .collect();
        let mut closed = Vec::new();
        let p = &mut self.protocols;
        let alive: std::collections::HashSet<u32> = windows.iter().map(|w| w.0).collect();
        let gone: Vec<u32> = p.foreign_handles.keys().filter(|id| !alive.contains(id)).copied().collect();
        for id in gone {
            if let Some(h) = p.foreign_handles.remove(&id) {
                p.foreign_toplevels.remove_toplevel(&h);
                closed.push(h);
            }
        }
        for (id, title, app_id) in windows {
            match p.foreign_handles.get(&id) {
                Some(h) => {
                    let mut changed = false;
                    if h.title() != title {
                        h.send_title(&title);
                        changed = true;
                    }
                    if h.app_id() != app_id {
                        h.send_app_id(&app_id);
                        changed = true;
                    }
                    if changed {
                        h.send_done();
                    }
                }
                None => {
                    let h = p.foreign_toplevels.new_toplevel::<Forge>(title, app_id);
                    p.foreign_handles.insert(id, h);
                }
            }
        }
        for h in closed {
            self.window_capture_gone(&h);
        }
    }
}

/// Seat focus for the idle notifier, and pointer motion that counts as activity.
impl Forge {
    pub fn notify_activity(&mut self) {
        let seat: Seat<Forge> = self.seat.clone();
        self.protocols.idle_notifier.notify_activity(&seat);
        self.idle.activity();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_opaque_region_counts_by_how_much_it_covers() {
        let size = Size::from((400, 400));
        let rect = |x, y, w, h| Rectangle::new((x, y).into(), (w, h).into());
        assert!(!covers_quarter(size, &[rect(0, 0, 64, 64)]));
        // The same part twice is one part.
        assert!(!covers_quarter(size, &[rect(0, 0, 100, 300), rect(0, 0, 100, 300)]));
        assert!(covers_quarter(size, &[rect(0, 0, 200, 200)]));
        assert!(covers_quarter(size, &[rect(-100, -100, i32::MAX, i32::MAX)]));
        assert!(!covers_quarter(size, &[rect(500, 0, 400, 400)]));
    }
}
