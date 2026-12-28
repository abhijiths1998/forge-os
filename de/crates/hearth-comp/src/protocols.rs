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

use std::collections::HashMap;

use smithay::{
    delegate_cursor_shape, delegate_data_control, delegate_fractional_scale, delegate_idle_inhibit,
    delegate_idle_notify, delegate_keyboard_shortcuts_inhibit, delegate_pointer_constraints,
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
    utils::{Logical, Point},
    wayland::{
        compositor::{get_parent, with_states},
        cursor_shape::CursorShapeManagerState,
        drm_syncobj::{DrmSyncobjHandler, DrmSyncobjState},
        foreign_toplevel_list::{ForeignToplevelHandle, ForeignToplevelListHandler, ForeignToplevelListState},
        fractional_scale::{FractionalScaleHandler, FractionalScaleManagerState, with_fractional_scale},
        idle_inhibit::{IdleInhibitHandler, IdleInhibitManagerState},
        idle_notify::{IdleNotifierHandler, IdleNotifierState},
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

use crate::state::{Forge, win_data};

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
    /// Surfaces that keep the screen awake (videos, games).
    pub inhibitors: Vec<WlSurface>,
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
            inhibitors: Vec::new(),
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
impl XdgActivationHandler for Forge {
    fn activation_state(&mut self) -> &mut XdgActivationState {
        &mut self.protocols.activation
    }

    fn token_created(&mut self, _token: XdgActivationToken, data: XdgActivationTokenData) -> bool {
        // Tokens from a client that had a recent input event, or any token
        // without a serial (launchers): fine on a single-user desktop.
        match data.serial {
            Some((serial, _seat)) => {
                let keyboard = self.seat.get_keyboard().unwrap();
                keyboard.last_enter().map(|e| serial.is_no_older_than(&e)).unwrap_or(true)
            }
            None => true,
        }
    }

    fn request_activation(&mut self, _token: XdgActivationToken, token_data: XdgActivationTokenData, surface: WlSurface) {
        if token_data.timestamp.elapsed().as_secs() >= 10 {
            return;
        }
        if let Some(window) = self.window_for(&surface) {
            self.activate(&window);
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
    fn inhibit(&mut self, surface: WlSurface) {
        self.protocols.inhibitors.push(surface);
        self.update_idle_inhibit();
    }

    fn uninhibit(&mut self, surface: WlSurface) {
        self.protocols.inhibitors.retain(|s| *s != surface);
        self.update_idle_inhibit();
    }
}
delegate_idle_inhibit!(Forge);

impl IdleNotifierHandler for Forge {
    fn idle_notifier_state(&mut self) -> &mut IdleNotifierState<Self> {
        &mut self.protocols.idle_notifier
    }
}
delegate_idle_notify!(Forge);

impl Forge {
    pub fn update_idle_inhibit(&mut self) {
        use smithay::utils::IsAlive;
        self.protocols.inhibitors.retain(|s| s.alive());
        // A fullscreen window on screen also keeps it awake (games, video).
        let fullscreen = self.space.elements().any(|w| win_data(w, |d| d.fullscreen));
        let inhibited = !self.protocols.inhibitors.is_empty() || fullscreen;
        self.protocols.idle_notifier.set_is_inhibited(inhibited);
        self.idle.inhibited = inhibited;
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
        // Games and remote desktops get Super & co; Ctrl+Alt+F-keys and the
        // lock still work (they're checked before inhibitors).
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
