//! Screens coming and going, whichever backend draws them: the shell's
//! surfaces move to a screen that is there (or wait for one), windows left
//! off screen come back, and the pointer stays somewhere it can be seen.

use smithay::{
    desktop::{LayerSurface, WindowSurfaceType, layer_map_for_output},
    output::Output,
    utils::{Logical, Rectangle, SERIAL_COUNTER},
    wayland::{compositor::with_states, shell::wlr_layer::LayerSurfaceData},
};

use crate::{recovery, state::Forge};

impl Forge {
    fn screen_areas(&self) -> Vec<Rectangle<i32, Logical>> {
        self.space.outputs().filter_map(|o| self.space.output_geometry(o)).collect()
    }

    /// A screen is mapped in the space.
    pub fn output_added(&mut self, output: &Output) {
        if self.output.is_none() {
            self.output = Some(output.clone());
        }
        self.apply_output_configs();
        for layer in std::mem::take(&mut self.pending_layers) {
            if layer.layer_surface().alive() {
                self.place_layer(output, &layer);
            }
        }
        self.screens_settled();
    }

    /// A screen is gone from the space (its global too).
    pub fn output_removed(&mut self, output: &Output) {
        let layers: Vec<LayerSurface> = layer_map_for_output(output).layers().cloned().collect();
        {
            let mut map = layer_map_for_output(output);
            for layer in &layers {
                map.unmap_layer(layer);
            }
        }
        self.space.unmap_output(output);
        if self.output.as_ref() == Some(output) {
            self.output = self.space.outputs().next().cloned();
        }
        self.apply_output_configs();
        match self.output.clone() {
            Some(other) => layers.iter().for_each(|l| self.place_layer(&other, l)),
            None => self.pending_layers.extend(layers),
        }
        // A copy waiting for this screen's next frame would wait for ever.
        self.fail_screencopies(output);
        self.screens_settled();
    }

    /// Puts a shell surface on `output` (its first configure too, if it has
    /// asked and not been answered).
    fn place_layer(&mut self, output: &Output, layer: &LayerSurface) {
        let mut map = layer_map_for_output(output);
        if let Err(e) = map.map_layer(layer) {
            tracing::warn!("layer surface refused: {e}");
            return;
        }
        map.arrange();
        let surface = layer.wl_surface();
        // It has committed what it wants to be: a layer surface must name a
        // size or anchors before its first configure.
        let asked = layer.cached_state().size.w != 0 || layer.cached_state().size.h != 0 || !layer.cached_state().anchor.is_empty();
        let sent = with_states(surface, |s| {
            s.data_map.get::<LayerSurfaceData>().and_then(|d| d.lock().ok().map(|d| d.initial_configure_sent))
        });
        if asked && sent == Some(false) {
            if let Some(l) = map.layer_for_surface(surface, WindowSurfaceType::TOPLEVEL) {
                l.layer_surface().send_configure();
            }
        }
    }

    /// Windows and the pointer, after the screens changed.
    fn screens_settled(&mut self) {
        let screens = self.screen_areas();
        if !screens.is_empty() {
            for window in self.space.elements().cloned().collect::<Vec<_>>() {
                if crate::win::is_override_redirect(&window) {
                    continue;
                }
                if crate::state::win_data(&window, |d| d.fullscreen) {
                    self.refill(&window, &screens);
                    continue;
                }
                let (Some(frame), Some(loc)) = (self.frame(&window), self.space.element_location(&window)) else { continue };
                if let Some(to) = recovery::rescue(frame, &screens) {
                    self.move_window(&window, to + (loc - frame.loc), false);
                }
            }
            self.relayout();
            self.refresh_pointer();
            self.focus_exclusive_layer();
        }
        self.ipc_changed();
    }

    /// A fullscreen window covers its screen as that is now; if the screen is
    /// gone (a projector unplugged), the one the pointer is on.
    fn refill(&mut self, window: &smithay::desktop::Window, screens: &[Rectangle<i32, Logical>]) {
        let Some(at) = self.space.element_location(window) else { return };
        let own = screens.iter().find(|s| s.contains(at)).copied();
        let Some(area) = own.or_else(|| self.output.as_ref().and_then(|o| self.space.output_geometry(o))) else { return };
        crate::win::configure(window, area.loc, Some(area.size));
        self.move_window(window, area.loc, false);
    }

    /// Keeps the pointer on a screen and has what's under it enter it afresh,
    /// so the client says again what the pointer should look like.
    pub fn refresh_pointer(&mut self) {
        let Some(pointer) = self.seat.get_pointer() else { return };
        let here = pointer.current_location();
        let pos = recovery::pointer_home(here, &self.screen_areas()).unwrap_or(here);
        self.cursor_status = smithay::input::pointer::CursorImageStatus::default_named();
        let time = self.start_time.elapsed().as_millis() as u32;
        if !pointer.is_grabbed() {
            pointer.motion(self, None, &smithay::input::pointer::MotionEvent { location: pos, serial: SERIAL_COUNTER.next_serial(), time });
        }
        self.pointer_to(pos, time);
    }
}
