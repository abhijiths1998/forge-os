//! Running inside another desktop, as a window (`hearth-comp --nested`, or
//! automatically when WAYLAND_DISPLAY/DISPLAY is set): for development
//! without logging out. One output the size of the window; input comes from
//! that window. Frames are drawn only when something changed.

use std::time::{Duration, Instant};

use smithay::{
    backend::{
        renderer::{damage::OutputDamageTracker, gles::GlesRenderer},
        winit::{self, WinitEvent, WinitGraphicsBackend},
    },
    desktop::layer_map_for_output,
    output::{Mode, Output, PhysicalProperties, Subpixel},
    reexports::calloop::{
        EventLoop,
        timer::{TimeoutAction, Timer},
    },
    reexports::wayland_server::backend::GlobalId,
    utils::{Physical, Rectangle, Size, Transform},
};

use crate::{render, state::Forge};

pub struct Winit {
    backend: WinitGraphicsBackend<GlesRenderer>,
    damage_tracker: OutputDamageTracker,
    glass: Option<crate::glass::Glass>,
    output: Output,
    /// The output's global; None while the test has it unplugged.
    global: Option<GlobalId>,
    last_render: Instant,
    scheduled: bool,
    /// FORGE_FRAME_STATS=1 (tools/shot.sh --bench): every frame is drawn in
    /// full, waited for on the GPU and its time logged. =damage times the
    /// frames as they are really drawn, only what changed.
    stats: bool,
    full: bool,
    /// How old the next back buffer is, asked right after the swap: the
    /// window's surface is current only then (the glass and screenshots
    /// bind textures, and EGL then can't say).
    age: usize,
    /// Test input only: a second screen that is never drawn, so that what
    /// happens with two can be tried (FORGE_TEST_SECOND_OUTPUT=WxH).
    second: Option<Output>,
}

pub fn run(event_loop: &mut EventLoop<'static, Forge>, state: &mut Forge) -> Result<(), Box<dyn std::error::Error>> {
    let (mut backend, winit) = winit::init::<GlesRenderer>()?;
    backend.window().set_title("Hearth (nested)");

    let mode = Mode { size: backend.window_size(), refresh: 60_000 };
    let output = Output::new(
        "nested".to_string(),
        PhysicalProperties { size: (0, 0).into(), subpixel: Subpixel::Unknown, make: "Forge".into(), model: "Nested".into() },
    );
    let global = Some(output.create_global::<Forge>(&state.display_handle));
    output.change_current_state(Some(mode), Some(Transform::Flipped180), None, Some((0, 0).into()));
    output.set_preferred(mode);
    state.space.map_output(&output, (0, 0));
    state.output = Some(output.clone());
    // forge.toml's scale, as on real hardware (udev.rs).
    state.apply_output_configs();
    let second = second_output(state, mode.size.w);

    state.render_ctx = Some(smithay::backend::renderer::Renderer::context_id(backend.renderer()));
    // dmabuf v4 with the GPU named (Mesa clients need it or they fall back
    // to software rendering), else v3.
    {
        use smithay::backend::{egl::EGLDevice, renderer::{ImportDma, ImportEgl}};
        let formats = backend.renderer().dmabuf_formats();
        let node = EGLDevice::device_for_display(backend.renderer().egl_context().display())
            .ok()
            .and_then(|d| d.try_get_render_node().ok().flatten());
        let mut dmabuf = smithay::wayland::dmabuf::DmabufState::new();
        let global = match node.and_then(|n| smithay::wayland::dmabuf::DmabufFeedbackBuilder::new(n.dev_id(), formats.clone()).build().ok()) {
            Some(feedback) => dmabuf.create_global_with_default_feedback::<Forge>(&state.display_handle, &feedback),
            None => {
                tracing::warn!("no render node: dmabuf v3 only");
                dmabuf.create_global::<Forge>(&state.display_handle, formats)
            }
        };
        state.dmabuf = Some((dmabuf, global));
        // EGL's own wl_drm too, for older clients.
        let _ = backend.renderer().bind_wl_display(&state.display_handle);
    }
    let glass = Some(crate::glass::Glass::new(backend.renderer()));
    let damage_tracker = OutputDamageTracker::from_output(&output);
    state.winit = Some(Winit { backend, damage_tracker, glass, output, global, last_render: Instant::now(), scheduled: false, stats: std::env::var_os("FORGE_FRAME_STATS").is_some(), full: std::env::var_os("FORGE_FRAME_STATS").is_some_and(|v| v != "damage"), age: 0, second });

    event_loop.handle().insert_source(winit, move |event, _, state| match event {
        WinitEvent::Resized { size, .. } => state.winit_resized(size),
        WinitEvent::Input(event) => state.process_input_event(event),
        WinitEvent::Redraw => state.request_redraw_all(),
        WinitEvent::CloseRequested => state.loop_signal.stop(),
        _ => {}
    })?;
    Ok(())
}

fn second_output(state: &mut Forge, x: i32) -> Option<Output> {
    std::env::var_os("FORGE_TEST_INPUT")?;
    let size = std::env::var("FORGE_TEST_SECOND_OUTPUT").ok()?;
    let (w, h) = size.split_once('x')?;
    let mode = Mode { size: (w.parse().ok()?, h.parse().ok()?).into(), refresh: 60_000 };
    let output = Output::new(
        "nested-2".to_string(),
        PhysicalProperties { size: (0, 0).into(), subpixel: Subpixel::Unknown, make: "Forge".into(), model: "Second".into() },
    );
    output.create_global::<Forge>(&state.display_handle);
    output.change_current_state(Some(mode), None, None, Some((x, 0).into()));
    output.set_preferred(mode);
    state.space.map_output(&output, (x, 0));
    Some(output)
}

impl Forge {
    /// Called after every event-loop dispatch: draws if something changed,
    /// at most once per 60 Hz frame.
    pub fn winit_maybe_render(&mut self) {
        if !self.redraw || self.winit.as_ref().is_none_or(|w| w.global.is_none()) {
            return;
        }
        // Idle "screens off" draws nothing here either, as on a real screen.
        if self.idle.screens_off {
            self.redraw = false;
            return;
        }
        let Some(w) = self.winit.as_mut() else { return };
        let frame = Duration::from_micros(16_667);
        let since = w.last_render.elapsed();
        if since < frame {
            if !w.scheduled {
                w.scheduled = true;
                let _ = self.loop_handle.insert_source(Timer::from_duration(frame - since), |_, _, state| {
                    if let Some(w) = state.winit.as_mut() {
                        w.scheduled = false;
                    }
                    state.winit_maybe_render();
                    TimeoutAction::Drop
                });
            }
            return;
        }
        self.redraw = false;
        let Some(mut w) = self.winit.take() else { return };
        self.animating_now = false;
        w.last_render = Instant::now();
        let stats = w.stats;
        let output = w.output.clone();
        // FORGE_FRAME_STATS: where the time goes (since the frame started).
        let start = w.last_render;
        let ms = move || start.elapsed().as_secs_f64() * 1000.0;
        if let Some(g) = w.glass.as_mut() {
            render::update_glass(self, w.backend.renderer(), &output, g);
        }
        let glass_done = ms();
        // Before the window is bound: popups draw into textures of their own.
        let elements = render::elements(self, w.backend.renderer(), &output, w.glass.as_ref());
        let built = ms();
        let age = if w.full { 0 } else { w.age };
        let damage = match w.backend.bind() {
            Ok((renderer, mut framebuffer)) => {
                let bound = ms();
                let clear = clear_colour(self);
                match w.damage_tracker.render_output(renderer, &mut framebuffer, age, &elements, clear) {
                    Ok(result) => {
                        if stats {
                            // The draw calls return once the host has handed
                            // over a buffer; the fence then waits for the GPU.
                            let drawn = ms();
                            let _ = result.sync.wait();
                            let done = ms();
                            tracing::info!(
                                "frame {done:.3} ms (glass {glass_done:.3}, elements {:.3}, bind {:.3}, draw {:.3}, gpu {:.3}, blur passes so far {}, {} pixels)",
                                built - glass_done,
                                bound - built,
                                drawn - bound,
                                done - drawn,
                                w.glass.as_ref().map_or(0, |g| g.blur_passes()),
                                result.damage.map_or(0, |d| d.iter().map(|r| r.size.w as i64 * r.size.h as i64).sum::<i64>())
                            );
                        }
                        result.damage.cloned()
                    }
                    Err(e) => {
                        tracing::warn!("render failed: {e:?}");
                        None
                    }
                }
            }
            Err(e) => {
                tracing::warn!("bind failed: {e}");
                None
            }
        };
        // Nothing drawn, nothing to swap (and the window's surface may not be
        // current then, which EGL takes badly).
        if let Some(damage) = damage {
            match w.backend.submit(Some(&damage)) {
                Ok(()) => w.age = w.backend.buffer_age().unwrap_or(0),
                Err(e) => {
                    w.age = 0;
                    tracing::warn!("submit failed: {e}");
                }
            }
        }
        if let Some((path, region)) = self.screenshot.take() {
            if let Err(e) = screenshot(self, w.backend.renderer(), &output, w.glass.as_ref(), &path, region) {
                tracing::warn!("screenshot failed: {e}");
            }
        }
        if !self.screencopies.is_empty() {
            self.fulfil_screencopies(w.backend.renderer(), &output, w.glass.as_ref());
        }
        if self.window_captures_wanted() {
            self.fulfil_window_captures(w.backend.renderer(), &output, w.glass.as_ref());
        }
        let second = w.second.clone();
        self.winit = Some(w);
        self.after_frame(&output);
        if let Some(second) = second {
            self.after_frame(&second);
        }
        if self.animating_now {
            self.redraw = true;
        }
    }
}

impl Forge {
    fn winit_resized(&mut self, size: Size<i32, Physical>) {
        if let Some(w) = self.winit.as_ref() {
            let output = w.output.clone();
            output.change_current_state(Some(Mode { size, refresh: 60_000 }), None, None, None);
            layer_map_for_output(&output).arrange();
        }
        self.relayout();
        self.ipc_changed();
        self.request_redraw_all();
    }

    /// Test input: the screen at another size. The host's window stays as it
    /// is, so only what fits is seen. 0x0 unplugs the screen, the next size
    /// plugs it in again.
    pub fn test_output_size(&mut self, width: i32, height: i32) -> Result<(), String> {
        let unplug = (width, height) == (0, 0);
        if self.winit.is_none() || !(unplug || ((320..=7680).contains(&width) && (240..=4320).contains(&height))) {
            return Err("test size needs a nested screen and a sane size".into());
        }
        let Some(w) = self.winit.as_mut() else { return Ok(()) };
        let output = w.output.clone();
        if unplug {
            if let Some(global) = w.global.take() {
                self.display_handle.remove_global::<Forge>(global);
                self.output_removed(&output);
            }
            return Ok(());
        }
        if w.global.is_none() {
            w.global = Some(output.create_global::<Forge>(&self.display_handle));
            output.change_current_state(Some(Mode { size: (width, height).into(), refresh: 60_000 }), None, None, None);
            self.space.map_output(&output, (0, 0));
            self.output_added(&output);
        }
        self.winit_resized((width, height).into());
        Ok(())
    }
}

pub fn clear_colour(state: &Forge) -> [f32; 4] {
    if state.theme.theme.dark { [0.10, 0.11, 0.20, 1.0] } else { [0.90, 0.91, 0.96, 1.0] }
}

/// The IPC screenshot: the output, or a region of it (logical, global), as a PNG.
/// Whoever asked over IPC hears how it went.
pub fn screenshot(
    state: &mut Forge,
    renderer: &mut GlesRenderer,
    output: &Output,
    glass: Option<&crate::glass::Glass>,
    path: &std::path::Path,
    region: Option<forge_ipc::Rect>,
) -> Result<(), Box<dyn std::error::Error>> {
    let result = save_screenshot(state, renderer, output, glass, path, region);
    state.screenshot_done(path, result.as_ref().copied().map_err(|e| e.to_string()));
    result
}

fn save_screenshot(
    state: &mut Forge,
    renderer: &mut GlesRenderer,
    output: &Output,
    glass: Option<&crate::glass::Glass>,
    path: &std::path::Path,
    region: Option<forge_ipc::Rect>,
) -> Result<(), Box<dyn std::error::Error>> {
    let size = output.current_mode().map(|m| m.size).ok_or("no mode")?;
    let scale = output.current_scale().fractional_scale();
    let out_loc = state.space.output_geometry(output).map(|g| g.loc).unwrap_or_default();
    let rect = match region {
        Some(r) => Rectangle::<i32, smithay::utils::Logical>::new((r.x.saturating_sub(out_loc.x), r.y.saturating_sub(out_loc.y)).into(), (r.w.max(0), r.h.max(0)).into())
            .to_physical_precise_round(scale),
        None => Rectangle::from_size(size),
    };
    let rgba = crate::capture::capture(state, renderer, output, glass, rect)?;
    let rect = rect.intersection(Rectangle::from_size(size)).ok_or("off screen")?;
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    crate::capture::save_png(rgba, rect.size.w as u32, rect.size.h as u32, path)?;
    tracing::info!("screenshot saved to {}", path.display());
    let p = path.display().to_string().replace('\'', "'\\''");
    // The shutter is the sound of it: the notification stays quiet.
    crate::input::sound("screenshot");
    state.spawn_child(&format!(
        "wl-copy --type image/png < '{p}' 2>/dev/null; notify-send -a Forge -h boolean:suppress-sound:true -i '{p}' 'Screenshot saved' '{p}' 2>/dev/null"
    ));
    Ok(())
}

impl Forge {
    /// After a frame is shown: tell clients to draw their next one, tidy up,
    /// and send what's waiting.
    pub fn after_frame(&mut self, output: &Output) {
        let time = self.start_time.elapsed();
        let throttle = Some(Duration::from_secs(1));
        for window in self.space.elements() {
            window.send_frame(output, time, throttle, |_, _| Some(output.clone()));
        }
        for layer in layer_map_for_output(output).layers() {
            layer.send_frame(output, time, throttle, |_, _| Some(output.clone()));
        }
        if let smithay::input::pointer::CursorImageStatus::Surface(s) = &self.cursor_status {
            smithay::desktop::utils::send_frames_surface_tree(s, output, time, throttle, |_, _| Some(output.clone()));
        }
        self.space.refresh();
        self.popups.cleanup();
        layer_map_for_output(output).cleanup();
        self.protocols.foreign_toplevels.cleanup_closed_handles();
        self.ipc_flush();
        let _ = self.display_handle.flush_clients();
    }
}
