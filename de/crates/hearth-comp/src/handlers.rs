//! What the compositor does when clients talk to it: surfaces committing
//! new content, windows (xdg-shell) and their decoration choice, the shell's
//! layer surfaces (Forge Shell's bar, dock and wallpaper), the seat and the
//! clipboard. Window management itself is in wm.rs.

use smithay::wayland::seat::WaylandFocus as _;
use smithay::{
    backend::renderer::utils::on_commit_buffer_handler,
    delegate_compositor, delegate_data_device, delegate_kde_decoration, delegate_layer_shell,
    delegate_output, delegate_primary_selection, delegate_seat, delegate_shm, delegate_xdg_decoration,
    delegate_xdg_shell,
    desktop::{LayerSurface, PopupKind, Window, WindowSurfaceType, layer_map_for_output},
    input::{Seat, SeatHandler, SeatState, pointer::CursorImageStatus},
    output::Output,
    reexports::{
        wayland_protocols::xdg::{decoration::zv1::server::zxdg_toplevel_decoration_v1::Mode as XdgMode, shell::server::xdg_toplevel},
        wayland_protocols_misc::server_decoration::server::org_kde_kwin_server_decoration::{
            Mode as KdeMode, OrgKdeKwinServerDecoration,
        },
        wayland_server::{
            Client, Resource, WEnum,
            protocol::{wl_buffer::WlBuffer, wl_output::WlOutput, wl_seat::WlSeat, wl_surface::WlSurface},
        },
    },
    utils::Serial,
    wayland::{
        buffer::BufferHandler,
        compositor::{
            BufferAssignment, CompositorClientState, CompositorHandler, CompositorState, SurfaceAttributes, add_blocker,
            add_pre_commit_hook, get_parent, is_sync_subsurface, with_states,
        },
        dmabuf::get_dmabuf,
        drm_syncobj::DrmSyncobjCachedState,
        output::OutputHandler,
        selection::{
            SelectionHandler,
            data_device::{ClientDndGrabHandler, DataDeviceHandler, DataDeviceState, ServerDndGrabHandler, set_data_device_focus},
            primary_selection::{PrimarySelectionHandler, PrimarySelectionState, set_primary_focus},
        },
        shell::{
            kde::decoration::{KdeDecorationHandler, KdeDecorationState},
            wlr_layer::{KeyboardInteractivity, Layer, LayerSurface as WlrLayerSurface, LayerSurfaceData, WlrLayerShellHandler, WlrLayerShellState},
            xdg::{
                PopupSurface, PositionerState, ToplevelSurface, XdgShellHandler, XdgShellState, XdgToplevelSurfaceData,
                decoration::XdgDecorationHandler,
            },
        },
        shm::{ShmHandler, ShmState},
    },
};

use crate::{
    grabs::{self, ResizeEdge},
    state::{ClientState, Forge, win_data},
};

// --- Surfaces -------------------------------------------------------------------

/// Windows, and popups, one box may have at once.
pub const BOX_WINDOWS: usize = 100;

impl CompositorHandler for Forge {
    fn compositor_state(&mut self) -> &mut CompositorState {
        &mut self.compositor_state
    }

    fn client_compositor_state<'a>(&self, client: &'a Client) -> &'a CompositorClientState {
        // XWayland is a client too, with its own client data.
        if let Some(x) = client.get_data::<smithay::xwayland::XWaylandClientData>() {
            return &x.compositor_state;
        }
        &client.get_data::<ClientState>().unwrap().compositor_state
    }

    /// Hold a commit until its GPU work is done: the client's explicit-sync
    /// acquire point (NVIDIA 555+), else the dmabuf's implicit fence.
    /// Drawing a buffer before that is what flickers on NVIDIA.
    fn new_surface(&mut self, surface: &WlSurface) {
        add_pre_commit_hook::<Self, _>(surface, move |state, _dh, surface| {
            let mut acquire_point = None;
            let dmabuf = with_states(surface, |data| {
                acquire_point.clone_from(&data.cached_state.get::<DrmSyncobjCachedState>().pending().acquire_point);
                data.cached_state.get::<SurfaceAttributes>().pending().buffer.as_ref().and_then(|a| match a {
                    BufferAssignment::NewBuffer(buffer) => get_dmabuf(buffer).cloned().ok(),
                    _ => None,
                })
            });
            let Some(dmabuf) = dmabuf else { return };
            let Some(client) = surface.client() else { return };
            if let Some(point) = acquire_point {
                if let Ok((blocker, source)) = point.generate_blocker() {
                    let c = client.clone();
                    let ok = state.loop_handle.insert_source(source, move |_, _, data| {
                        let dh = data.display_handle.clone();
                        data.client_compositor_state(&c).blocker_cleared(data, &dh);
                        Ok(())
                    });
                    if ok.is_ok() {
                        add_blocker(surface, blocker);
                        return;
                    }
                }
            }
            if let Ok((blocker, source)) = dmabuf.generate_blocker(smithay::reexports::calloop::Interest::READ) {
                let ok = state.loop_handle.insert_source(source, move |_, _, data| {
                    let dh = data.display_handle.clone();
                    data.client_compositor_state(&client).blocker_cleared(data, &dh);
                    Ok(())
                });
                if ok.is_ok() {
                    add_blocker(surface, blocker);
                }
            }
        });
    }

    fn destroyed(&mut self, _surface: &WlSurface) {
        if !self.protocols.inhibitors.is_empty() {
            self.update_idle_inhibit();
        }
    }

    fn commit(&mut self, surface: &WlSurface) {
        self.request_redraw_all();
        // A shell layer taking its buffer away (a menu closing): keep what
        // it showed for its fade-out, before the textures go.
        self.layer_unmapping(surface);
        on_commit_buffer_handler::<Self>(surface);
        if !is_sync_subsurface(surface) {
            let mut root = surface.clone();
            while let Some(parent) = get_parent(&root) {
                root = parent;
            }
            if let Some(window) = self.window_for(&root) {
                window.on_commit();
            }
            self.overlay_committed(&root);
            self.captured_window_committed(&root);
        }

        // A window's first commits: the initial configure, then placing it
        // once it knows its size.
        if let Some(toplevel) = self.window_for(surface).as_ref().and_then(|w| w.toplevel().cloned()) {
            let window = self.window_for(surface).unwrap();
            let configured = with_states(surface, |states| {
                states.data_map.get::<XdgToplevelSurfaceData>().unwrap().lock().unwrap().initial_configure_sent
            });
            if !configured {
                toplevel.send_configure();
            } else if !win_data(&window, |d| d.placed) && window.geometry().size.w > 0 {
                win_data(&window, |d| d.placed = true);
                self.place_new_window(&window);
            }
        }

        self.note_picture(surface);
        self.popups.commit(surface);
        if let Some(PopupKind::Xdg(popup)) = self.popups.find_popup(surface) {
            if !popup.is_initial_configure_sent() {
                popup.send_configure().ok();
            }
        }

        self.layer_commit(surface);
        grabs::resize_commit(self, surface);
        if !self.protocols.inhibitors.is_empty() {
            self.update_idle_inhibit();
        }
    }
}

impl Forge {
    fn layer_unmapping(&mut self, surface: &WlSurface) {
        self.tongs_closing(surface);
        let removed = with_states(surface, |states| {
            matches!(
                states.cached_state.get::<smithay::wayland::compositor::SurfaceAttributes>().current().buffer,
                Some(smithay::wayland::compositor::BufferAssignment::Removed)
            )
        });
        if !removed {
            return;
        }
        let Some(output) = self.output.clone() else { return };
        let found = {
            let map = layer_map_for_output(&output);
            map.layer_for_surface(surface, WindowSurfaceType::TOPLEVEL)
                .cloned()
                .and_then(|l| map.layer_geometry(&l).map(|g| (l, g)))
        };
        if let Some((layer, geo)) = found {
            crate::render::start_layer_ghost(self, &layer, geo);
        }
    }

    /// Tongs never unmaps: it closes by giving up the keyboard and shrinking.
    fn tongs_closing(&mut self, surface: &WlSurface) {
        let found = self.space.outputs().find_map(|o| {
            let map = layer_map_for_output(o);
            let l = map.layer_for_surface(surface, WindowSurfaceType::TOPLEVEL)?;
            (l.namespace() == "tongs" && l.cached_state().keyboard_interactivity == KeyboardInteractivity::None)
                .then(|| map.layer_geometry(l).map(|g| (l.clone(), g)))?
        });
        if let Some((layer, geo)) = found {
            crate::render::start_rest_ghost(self, &layer, geo);
        }
    }

    /// Tongs keeps its surfaces for good: as it opens they move to the screen
    /// the pointer is on.
    fn tongs_follows_pointer(&mut self, surface: &WlSurface) {
        let Some(to) = self.output.clone() else { return };
        let opening = self.space.outputs().filter(|o| **o != to).find_map(|o| {
            let map = layer_map_for_output(o);
            let l = map.layer_for_surface(surface, WindowSurfaceType::TOPLEVEL)?;
            (l.namespace() == "tongs" && l.cached_state().keyboard_interactivity == KeyboardInteractivity::Exclusive).then(|| o.clone())
        });
        let Some(from) = opening else { return };
        let mut layers: Vec<_> = layer_map_for_output(&from).layers().filter(|l| l.namespace().starts_with("tongs")).cloned().collect();
        // The click-catching sheet first: the panel stays above it.
        layers.sort_by_key(|l| l.namespace() == "tongs");
        for layer in layers {
            layer_map_for_output(&from).unmap_layer(&layer);
            if let Err(e) = layer_map_for_output(&to).map_layer(&layer) {
                tracing::warn!("moving {}: {e}", layer.namespace());
                continue;
            }
            tracing::debug!("{} moved to {}", layer.namespace(), to.name());
            layer.layer_surface().send_pending_configure();
        }
    }

    /// Layer surfaces: arrange their output and answer the first commit.
    fn layer_commit(&mut self, surface: &WlSurface) {
        self.tongs_follows_pointer(surface);
        let Some(output) = self.space.outputs().find(|o| {
            layer_map_for_output(o).layer_for_surface(surface, WindowSurfaceType::TOPLEVEL).is_some()
        }) else {
            return;
        };
        let configured = with_states(surface, |states| {
            states.data_map.get::<LayerSurfaceData>().unwrap().lock().unwrap().initial_configure_sent
        });
        let mut map = layer_map_for_output(output);
        map.arrange();
        if !configured {
            if let Some(layer) = map.layer_for_surface(surface, WindowSurfaceType::TOPLEVEL) {
                layer.layer_surface().send_configure();
            }
        }
        drop(map);
        // The dock or bar took or gave back room.
        if self.refit() {
            self.relayout();
        }
        self.question_committed(surface);
        // A layer that wants the keyboard when it appears (a launcher) gets
        // it; one that stops wanting it gives it back.
        self.focus_exclusive_layer();
        self.release_layer_focus();
    }
}

impl BufferHandler for Forge {
    fn buffer_destroyed(&mut self, _buffer: &WlBuffer) {}
}

impl ShmHandler for Forge {
    fn shm_state(&self) -> &ShmState {
        &self.shm_state
    }
}

delegate_compositor!(Forge);
delegate_shm!(Forge);

// --- Seat and clipboard -----------------------------------------------------------

impl SeatHandler for Forge {
    type KeyboardFocus = crate::focus::KbFocus;
    type PointerFocus = WlSurface;
    type TouchFocus = WlSurface;

    fn seat_state(&mut self) -> &mut SeatState<Forge> {
        &mut self.seat_state
    }

    fn cursor_image(&mut self, _seat: &Seat<Self>, image: CursorImageStatus) {
        self.cursor_status = image;
    }

    fn focus_changed(&mut self, seat: &Seat<Self>, focused: Option<&crate::focus::KbFocus>) {
        self.x_clipboard = None;
        let dh = &self.display_handle;
        let mut client = focused.and_then(|f| f.wl()).and_then(|s| dh.get_client(s.id()).ok());
        // A box's window may take the keyboard just by appearing: it reads
        // the clipboard only once the user types into it or clicks it.
        if client.as_ref().is_some_and(|c| boxed(c) && self.clipboard_client != Some(c.id())) {
            client = None;
        }
        self.clipboard_client = client.as_ref().map(|c| c.id());
        set_data_device_focus(dh, seat, client.clone());
        set_primary_focus(dh, seat, client);
    }
}

/// Came in through a security context (XWayland didn't: it has its own
/// kind of client data, and X11's clipboard goes through the window manager).
fn boxed(client: &Client) -> bool {
    client.get_data::<ClientState>().is_some_and(|c| c.sandboxed)
}

impl Forge {
    /// The user's own key or click went to the focused window: a box's gets
    /// the clipboard now, before the key arrives after it.
    pub fn grant_clipboard(&mut self) {
        let Some(focus) = self.seat.get_keyboard().and_then(|k| k.current_focus()) else { return };
        if let crate::focus::KbFocus::X11(x) = &focus {
            self.x_clipboard = self.boxed_x11(x).map(|_| x.window_id());
            return;
        }
        let Some(surface) = focus.wl() else { return };
        let dh = self.display_handle.clone();
        let Ok(client) = dh.get_client(surface.id()) else { return };
        if !boxed(&client) || self.clipboard_client == Some(client.id()) {
            return;
        }
        self.clipboard_client = Some(client.id());
        set_data_device_focus(&dh, &self.seat, Some(client.clone()));
        set_primary_focus(&dh, &self.seat, Some(client));
    }
}

impl SelectionHandler for Forge {
    type SelectionUserData = ();

    // The clipboard reaches X11 apps through XWayland.
    fn new_selection(&mut self, ty: smithay::wayland::selection::SelectionTarget, source: Option<smithay::wayland::selection::SelectionSource>, _seat: Seat<Self>) {
        if let Some(xwm) = self.xwm.as_mut() {
            if let Err(e) = xwm.new_selection(ty, source.map(|s| s.mime_types())) {
                tracing::warn!("X11 clipboard: {e}");
            }
        }
    }

    fn send_selection(&mut self, ty: smithay::wayland::selection::SelectionTarget, mime_type: String, fd: std::os::fd::OwnedFd, _seat: Seat<Self>, _user_data: &()) {
        if let Some(xwm) = self.xwm.as_mut() {
            if let Err(e) = xwm.send_selection(ty, mime_type, fd, self.loop_handle.clone()) {
                tracing::warn!("X11 clipboard: {e}");
            }
        }
    }
}

impl DataDeviceHandler for Forge {
    fn data_device_state(&self) -> &DataDeviceState {
        &self.data_device_state
    }
}

impl ClientDndGrabHandler for Forge {}
impl ServerDndGrabHandler for Forge {}

impl PrimarySelectionHandler for Forge {
    fn primary_selection_state(&self) -> &PrimarySelectionState {
        &self.primary_selection_state
    }
}

impl OutputHandler for Forge {}

delegate_seat!(Forge);

// Clients' GPU buffers.
impl smithay::wayland::dmabuf::DmabufHandler for Forge {
    fn dmabuf_state(&mut self) -> &mut smithay::wayland::dmabuf::DmabufState {
        &mut self.dmabuf.as_mut().expect("dmabuf global without state").0
    }

    fn dmabuf_imported(
        &mut self,
        _global: &smithay::wayland::dmabuf::DmabufGlobal,
        _dmabuf: smithay::backend::allocator::dmabuf::Dmabuf,
        notifier: smithay::wayland::dmabuf::ImportNotifier,
    ) {
        // The renderer imports it when it's first drawn.
        let _ = notifier.successful::<Forge>();
    }
}
smithay::delegate_dmabuf!(Forge);
delegate_data_device!(Forge);
delegate_primary_selection!(Forge);
delegate_output!(Forge);

// --- Windows ------------------------------------------------------------------------

impl XdgShellHandler for Forge {
    fn xdg_shell_state(&mut self) -> &mut XdgShellState {
        &mut self.xdg_shell_state
    }

    fn new_toplevel(&mut self, surface: ToplevelSurface) {
        let mine = self.owner_of(surface.wl_surface());
        let theirs = self.xdg_shell_state.toplevel_surfaces().iter().filter(|t| self.owner_of(t.wl_surface()) == mine).count();
        if theirs > BOX_WINDOWS && self.is_boxed(surface.wl_surface()) {
            surface.xdg_toplevel().post_error(0u32, "too many windows");
            return;
        }
        // Windows float; it's placed properly once it has a size.
        surface.with_pending_state(|state| {
            for s in [
                xdg_toplevel::State::TiledLeft,
                xdg_toplevel::State::TiledRight,
                xdg_toplevel::State::TiledTop,
                xdg_toplevel::State::TiledBottom,
            ] {
                state.states.unset(s);
            }
        });
        let window = Window::new_wayland_window(surface);
        let zone = self.usable_area();
        self.space.map_element(window.clone(), zone.loc, false);
        if self.gate_on() {
            // Focus may hold it: nothing is given before its app id is known.
            win_data(&window, |d| d.deferred = true);
            self.keep_behind(&window);
        } else if window.wl_surface().is_some_and(|s| !self.may_take_focus(&s)) {
            self.keep_behind(&window);
            self.wants_attention(&window);
        } else {
            self.focus_window(&window);
        }
        self.ipc_changed();
    }

    fn toplevel_destroyed(&mut self, surface: ToplevelSurface) {
        // Gone while minimised or on its way: its effect goes on without it.
        if let Some(window) = self.window_for(surface.wl_surface()).filter(|w| self.space.element_location(w).is_none()) {
            self.show_orphan(&window);
        }
        self.minimized.retain(|w| w.toplevel().is_none_or(|t| t != &surface));
        self.offscreen.retain(|w| w.toplevel().is_none_or(|t| t != &surface));
        self.ghosts.retain(|g| g.window().and_then(|w| w.toplevel()) != Some(&surface));
        if let Some(window) = self.window_for(surface.wl_surface()) {
            // What it last showed shrinks and fades away.
            if self.space.element_location(&window).is_some() {
                crate::render::start_ghost(self, &window, crate::render::Leave::Close);
            }
            self.space.unmap_elem(&window);
        }
        // Focus what's now on top.
        match self.space.elements().last().cloned() {
            Some(top) => self.focus_window(&top),
            None => self.unfocus(),
        }
        self.relayout();
        self.update_idle_inhibit();
        self.ipc_changed();
    }

    fn title_changed(&mut self, _surface: ToplevelSurface) {
        self.ipc_changed();
    }

    fn app_id_changed(&mut self, _surface: ToplevelSurface) {
        self.ipc_changed();
    }

    fn new_popup(&mut self, surface: PopupSurface, _positioner: PositionerState) {
        // Every commit looks through them all.
        let mine = self.owner_of(surface.wl_surface());
        let theirs = self.xdg_shell_state.popup_surfaces().iter().filter(|p| self.owner_of(p.wl_surface()) == mine).count();
        if theirs > BOX_WINDOWS && self.is_boxed(surface.wl_surface()) {
            surface.xdg_popup().post_error(0u32, "too many popups");
            return;
        }
        self.unconstrain_popup(&surface);
        let _ = self.popups.track_popup(PopupKind::Xdg(surface));
    }

    fn reposition_request(&mut self, surface: PopupSurface, positioner: PositionerState, token: u32) {
        surface.with_pending_state(|state| {
            state.geometry = positioner.get_geometry();
            state.positioner = positioner;
        });
        self.unconstrain_popup(&surface);
        surface.send_repositioned(token);
    }

    fn grab(&mut self, _surface: PopupSurface, _seat: WlSeat, _serial: Serial) {}

    // Clients that draw their own title bar ask to be moved and resized.
    fn move_request(&mut self, surface: ToplevelSurface, _seat: WlSeat, serial: Serial) {
        if let Some(window) = self.window_for(surface.wl_surface()) {
            grabs::start_move(self, &window, serial);
        }
    }

    fn resize_request(&mut self, surface: ToplevelSurface, _seat: WlSeat, serial: Serial, edges: xdg_toplevel::ResizeEdge) {
        if let Some(window) = self.window_for(surface.wl_surface()) {
            grabs::start_resize(self, &window, ResizeEdge::from(edges), serial);
        }
    }

    fn maximize_request(&mut self, surface: ToplevelSurface) {
        if let Some(window) = self.window_for(surface.wl_surface()).filter(|w| self.may_come_forward(w)) {
            if win_data(&window, |d| d.restore.is_none()) {
                self.toggle_maximize(&window);
            }
        }
        surface.send_configure();
    }

    fn unmaximize_request(&mut self, surface: ToplevelSurface) {
        if let Some(window) = self.window_for(surface.wl_surface()).filter(|w| self.may_come_forward(w)) {
            if win_data(&window, |d| d.restore.is_some()) {
                self.toggle_maximize(&window);
            }
        }
    }

    fn minimize_request(&mut self, surface: ToplevelSurface) {
        if let Some(window) = self.window_for(surface.wl_surface()) {
            self.minimize(&window);
        }
    }

    fn fullscreen_request(&mut self, surface: ToplevelSurface, output: Option<WlOutput>) {
        if let Some(window) = self.window_for(surface.wl_surface()).filter(|w| self.may_come_forward(w)) {
            self.fill_screen(&window, output.as_ref().and_then(Output::from_resource));
        }
    }

    fn unfullscreen_request(&mut self, surface: ToplevelSurface) {
        if let Some(window) = self.window_for(surface.wl_surface()).filter(|w| self.may_come_forward(w)) {
            self.set_fullscreen(&window, false);
        }
    }
}

delegate_xdg_shell!(Forge);

// --- Title bars: who draws them -----------------------------------------------------
// Forge draws them unless the client says it draws its own (GTK 4, Chromium
// with its own tabs). Windows that never say anything draw their own too.

impl XdgDecorationHandler for Forge {
    fn new_decoration(&mut self, toplevel: ToplevelSurface) {
        self.set_ssd(&toplevel, true);
    }

    fn request_mode(&mut self, toplevel: ToplevelSurface, mode: XdgMode) {
        self.set_ssd(&toplevel, mode == XdgMode::ServerSide);
    }

    fn unset_mode(&mut self, toplevel: ToplevelSurface) {
        self.set_ssd(&toplevel, true);
    }
}

impl KdeDecorationHandler for Forge {
    fn kde_decoration_state(&self) -> &KdeDecorationState {
        &self.kde_decoration_state
    }

    fn request_mode(&mut self, surface: &WlSurface, decoration: &OrgKdeKwinServerDecoration, mode: WEnum<KdeMode>) {
        if let WEnum::Value(mode) = mode {
            decoration.mode(mode);
            if let Some(window) = self.window_for(surface) {
                win_data(&window, |d| d.ssd = mode == KdeMode::Server);
            }
        }
    }
}

impl Forge {
    fn set_ssd(&mut self, toplevel: &ToplevelSurface, ssd: bool) {
        toplevel.with_pending_state(|state| {
            state.decoration_mode = Some(if ssd { XdgMode::ServerSide } else { XdgMode::ClientSide });
        });
        if toplevel.is_initial_configure_sent() {
            toplevel.send_pending_configure();
        }
        if let Some(window) = self.window_for(toplevel.wl_surface()) {
            win_data(&window, |d| d.ssd = ssd);
        }
    }
}

delegate_xdg_decoration!(Forge);
delegate_kde_decoration!(Forge);

// --- The shell's surfaces (wlr-layer-shell) ----------------------------------------------

impl WlrLayerShellHandler for Forge {
    fn shell_state(&mut self) -> &mut WlrLayerShellState {
        &mut self.layer_shell_state
    }

    fn new_layer_surface(&mut self, surface: WlrLayerSurface, output: Option<WlOutput>, _layer: Layer, namespace: String) {
        let layer = LayerSurface::new(surface, namespace);
        // Only the shell draws the permission question.
        if layer.namespace() == crate::permissions::ASK {
            let client = layer.wl_surface().client();
            if !client.is_some_and(|c| self.may_ask(&c)) {
                tracing::warn!("a program that isn't the shell asked to draw a permission question");
                layer.layer_surface().send_close();
                return;
            }
        }
        let Some(output) = output
            .as_ref()
            .and_then(Output::from_resource)
            .filter(|o| self.space.outputs().any(|mapped| mapped == o))
            // Forge's own panels open where the pointer is.
            .or_else(|| crate::render::FOLLOWS_POINTER.contains(&layer.namespace()).then(|| self.output.clone()).flatten())
            .or_else(|| self.space.outputs().next().cloned())
        else {
            // No screen just now: it gets the next one.
            self.pending_layers.push(layer);
            return;
        };
        let mut map = layer_map_for_output(&output);
        if let Err(e) = map.map_layer(&layer) {
            tracing::warn!("layer surface refused: {e}");
        }
    }

    fn layer_destroyed(&mut self, surface: WlrLayerSurface) {
        // Whether the question is still up is seen once this one is gone.
        if self.asking {
            self.loop_handle.insert_idle(|state| state.asking = state.question().is_some());
        }
        self.pending_layers.retain(|l| l.layer_surface() != &surface);
        for output in &self.space.outputs().cloned().collect::<Vec<_>>() {
            let mut map = layer_map_for_output(output);
            let layer = map.layers().find(|l| l.layer_surface() == &surface).cloned();
            let geo = layer.as_ref().and_then(|l| map.layer_geometry(l));
            if let Some(layer) = layer {
                // A panel destroyed without first taking its picture away
                // (GTK hiding a window) still fades out.
                if let Some(geo) = geo.filter(|_| crate::render::FOLLOWS_POINTER.contains(&layer.namespace())) {
                    drop(map);
                    crate::render::start_layer_ghost(self, &layer, geo);
                    map = layer_map_for_output(output);
                }
                map.unmap_layer(&layer);
            }
        }
        if self.refit() {
            self.relayout();
        }
        // Whatever had the keyboard before a launcher-like layer gets it back.
        if let Some(top) = self.space.elements().last().cloned() {
            self.focus_window(&top);
        }
    }

    fn new_popup(&mut self, _parent: WlrLayerSurface, popup: PopupSurface) {
        let _ = self.popups.track_popup(PopupKind::Xdg(popup));
    }
}

delegate_layer_shell!(Forge);
