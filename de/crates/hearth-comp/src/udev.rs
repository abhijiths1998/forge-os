//! Running as the desktop (`hearth-comp`, started from the login
//! screen): the GPU's display outputs through DRM/KMS, buffers through GBM,
//! drawing through EGL/GLES, keyboard, mouse and touchpad through libinput,
//! and the seat through libseat (logind/seatd), which also switches to other
//! virtual terminals (Ctrl+Alt+F1-F12).
//!
//! One GPU: the one the seat says is primary. Forge's laptops run the
//! NVIDIA card alone (MUX), and a hybrid laptop's displays hang off its
//! integrated GPU, which is then the primary. Every connected screen gets
//! an output, side by side.

use std::{
    collections::HashMap,
    time::{Duration, Instant},
};

use smithay::{
    backend::{
        allocator::{
            Fourcc,
            gbm::{GbmAllocator, GbmBufferFlags, GbmDevice},
        },
        drm::{
            DrmDevice, DrmDeviceFd, DrmEvent, DrmNode, NodeType,
            compositor::{FrameFlags, PrimaryPlaneElement},
            exporter::gbm::GbmFramebufferExporter,
            output::{DrmOutput, DrmOutputManager, DrmOutputRenderElements},
        },
        egl::{EGLContext, EGLDevice, EGLDisplay},
        input::InputEvent,
        libinput::{LibinputInputBackend, LibinputSessionInterface},
        renderer::{
            ImportDma, ImportEgl, ImportMemWl,
            gles::GlesRenderer,
        },
        session::{Event as SessionEvent, Session, libseat::LibSeatSession},
        udev::{UdevBackend, UdevEvent, all_gpus, primary_gpu},
    },
    output::{Mode as WlMode, Output, PhysicalProperties},
    reexports::{
        calloop::{
            EventLoop,
            timer::{TimeoutAction, Timer},
        },
        drm::control::{Mode as DrmMode, ModeTypeFlags, connector, crtc},
        input::{DeviceCapability, Libinput},
        rustix::fs::OFlags,
        wayland_server::backend::GlobalId,
    },
    utils::{DeviceFd, Transform},
    wayland::{
        dmabuf::{DmabufFeedbackBuilder, DmabufState},
    },
};
use smithay::reexports::drm::Device as _;
use smithay_drm_extras::drm_scanner::{DrmScanEvent, DrmScanner};

use crate::{
    cursor::Cursors,
    glass::Glass,
    recovery::{self, Watch},
    render::{self, ForgeElement},
    state::Forge,
};

type Manager = DrmOutputManager<GbmAllocator<DrmDeviceFd>, GbmFramebufferExporter<DrmDeviceFd>, (), DrmDeviceFd>;
type Out = DrmOutput<GbmAllocator<DrmDeviceFd>, GbmFramebufferExporter<DrmDeviceFd>, (), DrmDeviceFd>;

const FORMATS: &[Fourcc] = &[Fourcc::Abgr8888, Fourcc::Argb8888];
/// How long a screen whose frames failed goes without planes.
const COMPOSITE_FOR: Duration = Duration::from_secs(60);
/// Tries at setting up a screen that wouldn't start.
const SETUP_TRIES: u32 = 5;
/// How often to look whether the machine slept.
const SLEEP_CHECK: Duration = Duration::from_secs(5);

pub struct Udev {
    pub session: LibSeatSession,
    renderer: GlesRenderer,
    manager: Manager,
    scanner: DrmScanner,
    screens: HashMap<crtc::Handle, Screen>,
    cursors: Cursors,
    libinput: Libinput,
    /// Something changed: every screen draws again.
    pub wake: bool,
    /// Input devices, to apply forge.toml's settings when they change.
    devices: Vec<smithay::reexports::input::Device>,
    screens_off: bool,
    /// The laptop panel is dark behind a closed lid (other screens on).
    internal_blank: bool,
    /// Scans in a row that left a screen dark.
    setup_failures: u32,
    clock_gap: Duration,
    /// The processor draws (no graphics driver for this card).
    software: bool,
}

struct Screen {
    output: Output,
    drm: Out,
    global: GlobalId,
    glass: Option<Glass>,
    /// A frame is on its way to the screen; the next waits for its vblank.
    queued: bool,
    /// Needs a new frame.
    dirty: bool,
    connector: connector::Handle,
    mode: DrmMode,
    /// Frames that failed in a row.
    streak: recovery::Streak,
    /// The next try after a failure is waiting for its timer.
    retry_wait: bool,
    /// Until when no planes are used (frames failed with them).
    composite_until: Option<Instant>,
    queued_at: Instant,
    /// The vblank watchdog's timer is set.
    watching: bool,
}

impl Screen {
    /// Whatever was on its way to the screen is forgotten and the next frame
    /// is drawn whole, with the CRTC set up afresh.
    fn start_over(&mut self) {
        // A page flip whose vblank never came would otherwise hold back every
        // frame queued after it.
        let _ = self.drm.frame_submitted();
        self.queued = false;
        self.dirty = true;
        self.redraw_whole();
    }

    fn redraw_whole(&mut self) {
        let reset = self.drm.with_compositor(|c| {
            c.reset_buffer_ages();
            c.reset_state()
        });
        if let Err(e) = reset {
            tracing::debug!("{}: couldn't reset the screen's state: {e}", self.output.name());
        }
    }
}

/// What came of drawing a screen.
enum Drawn {
    Queued,
    /// Nothing new to show.
    Idle,
    Failed(String),
}

pub fn run(event_loop: &mut EventLoop<'static, Forge>, state: &mut Forge) -> Result<(), Box<dyn std::error::Error>> {
    let (mut session, notifier) = LibSeatSession::new()?;
    let seat = session.seat();

    let gpu_path = primary_gpu(&seat)?
        .or_else(|| all_gpus(&seat).ok()?.into_iter().next())
        .ok_or("no GPU")?;
    let node = DrmNode::from_path(&gpu_path)?;
    let primary = node.node_with_type(NodeType::Primary).and_then(|n| n.ok()).unwrap_or(node);
    tracing::info!("GPU {}", primary);

    let udev = UdevBackend::new(&seat)?;
    let path = udev
        .device_list()
        .find(|(id, _)| *id == primary.dev_id())
        .map(|(_, p)| p.to_path_buf())
        .unwrap_or(gpu_path);

    let fd = session.open(&path, OFlags::RDWR | OFlags::CLOEXEC | OFlags::NOCTTY | OFlags::NONBLOCK)?;
    let fd = DrmDeviceFd::new(DeviceFd::from(fd));
    let (drm, drm_events) = DrmDevice::new(fd.clone(), true)?;
    let gbm = GbmDevice::new(fd.clone())?;
    let display = unsafe { EGLDisplay::new(gbm.clone())? };
    let render_node = EGLDevice::device_for_display(&display).ok().and_then(|d| d.try_get_render_node().ok().flatten());
    let software = EGLDevice::device_for_display(&display).is_ok_and(|d| d.is_software());
    let context = EGLContext::new(&display)?;
    let mut renderer = unsafe { GlesRenderer::new(context)? };

    // Clients' GPU buffers: dmabuf, and EGL's own wl_drm where it's there.
    let _ = renderer.bind_wl_display(&state.display_handle);
    state.render_ctx = Some(smithay::backend::renderer::Renderer::context_id(&renderer));
    state.shm_state.update_formats(renderer.shm_formats());
    // NVIDIA explicit sync (driver 555+), when the GPU can signal through eventfds.
    if smithay::wayland::drm_syncobj::supports_syncobj_eventfd(&fd) {
        state.protocols.syncobj = Some(smithay::wayland::drm_syncobj::DrmSyncobjState::new::<Forge>(&state.display_handle, fd.clone()));
        tracing::info!("explicit sync (linux-drm-syncobj) on");
    }
    let feedback = DmabufFeedbackBuilder::new(render_node.unwrap_or(primary).dev_id(), renderer.dmabuf_formats()).build()?;
    let mut dmabuf = DmabufState::new();
    let global = dmabuf.create_global_with_default_feedback::<Forge>(&state.display_handle, &feedback);
    state.dmabuf = Some((dmabuf, global));

    let render_formats = renderer.egl_context().dmabuf_render_formats().clone();
    let manager = DrmOutputManager::new(
        drm,
        GbmAllocator::new(gbm.clone(), GbmBufferFlags::RENDERING | GbmBufferFlags::SCANOUT),
        GbmFramebufferExporter::new(gbm.clone(), render_node),
        Some(gbm),
        FORMATS.iter().copied(),
        render_formats,
    );

    let handle = event_loop.handle();
    handle.insert_source(drm_events, |event, _, state| match event {
        DrmEvent::VBlank(crtc) => state.vblank(crtc),
        DrmEvent::Error(e) => tracing::warn!("DRM: {e}"),
    })?;

    // Input.
    let mut libinput = Libinput::new_with_udev::<LibinputSessionInterface<LibSeatSession>>(session.clone().into());
    libinput.udev_assign_seat(&seat).map_err(|_| "libinput couldn't take the seat")?;
    handle.insert_source(LibinputInputBackend::new(libinput.clone()), |mut event, _, state| {
        if let InputEvent::DeviceAdded { device } = &mut event {
            let input = state.config.input.clone();
            configure_device(device, &input);
            if let Some(udev) = state.udev.as_mut() {
                udev.devices.push(device.clone());
            }
        }
        if let InputEvent::DeviceRemoved { device } = &event {
            if let Some(udev) = state.udev.as_mut() {
                udev.devices.retain(|d| d != device);
            }
        }
        // A mouse back from a Bluetooth drop: what's under the pointer says
        // again how it should look (and it is on a screen).
        let came_or_went = matches!(&event, InputEvent::DeviceAdded { device } | InputEvent::DeviceRemoved { device } if device.has_capability(DeviceCapability::Pointer));
        state.process_input_event(event);
        if came_or_went {
            state.refresh_pointer();
        }
    })?;

    // Switching away to another virtual terminal and back.
    handle.insert_source(notifier, |event, _, state| {
        let Some(udev) = state.udev.as_mut() else { return };
        match event {
            SessionEvent::PauseSession => {
                udev.libinput.suspend();
                udev.manager.pause();
                // Keys held now are let go somewhere we can't hear it.
                state.reset_input();
            }
            SessionEvent::ActivateSession => {
                if udev.libinput.resume().is_err() {
                    tracing::warn!("libinput didn't resume");
                }
                if let Err(e) = udev.manager.activate(false) {
                    tracing::warn!("DRM didn't resume: {e}; resetting the device");
                    if let Err(e) = udev.manager.activate(true) {
                        tracing::warn!("DRM didn't resume: {e}");
                    }
                }
                state.after_resume();
            }
        }
    })?;

    // A suspend that left the session active says nothing: the clocks do.
    handle.insert_source(Timer::from_duration(SLEEP_CHECK), |_, _, state| {
        // While the session is away, `ActivateSession` will see to it.
        let slept = state.udev.as_ref().is_some_and(|u| u.session.is_active() && recovery::slept(u.clock_gap, recovery::clock_gap()));
        if slept {
            tracing::info!("the machine slept: starting the screens over");
            state.after_resume();
        }
        TimeoutAction::ToDuration(SLEEP_CHECK)
    })?;

    // Screens plugged in and out.
    handle.insert_source(udev, |event, _, state| {
        if let UdevEvent::Changed { .. } = event {
            state.scan_screens();
        }
    })?;

    state.udev = Some(Udev {
        session,
        renderer,
        manager,
        scanner: DrmScanner::new(),
        screens: HashMap::new(),
        cursors: Cursors::new(),
        libinput,
        wake: true,
        devices: Vec::new(),
        screens_off: false,
        internal_blank: false,
        setup_failures: 0,
        clock_gap: recovery::clock_gap(),
        software,
    });
    state.scan_screens();
    if state.output.is_none() {
        tracing::warn!("no screen connected: waiting for one");
    }
    Ok(())
}

impl Forge {
    pub fn change_vt(&mut self, vt: i32) {
        if let Some(udev) = self.udev.as_mut() {
            if let Err(e) = udev.session.change_vt(vt) {
                tracing::warn!("couldn't switch to VT {vt}: {e}");
            }
        }
    }

    /// Back from another VT or from sleep: nothing that was in flight counts,
    /// keys may have been let go unheard and screens may have changed.
    fn after_resume(&mut self) {
        let Some(udev) = self.udev.as_mut() else { return };
        // A sleep counted here is not counted again by the check for it.
        udev.clock_gap = recovery::clock_gap();
        for screen in udev.screens.values_mut() {
            screen.streak.worked();
            screen.retry_wait = false;
            screen.start_over();
        }
        self.reset_input();
        self.scan_screens();
        self.idle.activity();
        self.wake_screens();
        self.refresh_pointer();
        self.request_redraw_all();
    }

    pub fn scan_screens(&mut self) {
        let Some(udev) = self.udev.as_mut() else { return };
        // Not ours to set up while on another VT: `after_resume` looks again.
        if !udev.session.is_active() {
            return;
        }
        let events = match udev.scanner.scan_connectors(udev.manager.device()) {
            Ok(r) => r.into_iter().collect::<Vec<_>>(),
            Err(e) => {
                tracing::warn!("couldn't scan screens: {e}");
                return;
            }
        };
        for event in events {
            if let DrmScanEvent::Disconnected { crtc: Some(crtc), .. } = event {
                self.screen_disconnected(crtc);
            }
        }
        // Another screen on the same connector (swapped while we were away)
        // without the mode in use: set it up afresh.
        let Some(udev) = self.udev.as_ref() else { return };
        let stale: Vec<_> = udev
            .screens
            .iter()
            .filter(|(_, s)| udev.scanner.connectors().get(&s.connector).is_some_and(|c| !c.modes().is_empty() && !c.modes().contains(&s.mode)))
            .map(|(crtc, _)| *crtc)
            .collect();
        for crtc in stale {
            self.screen_disconnected(crtc);
        }
        // Everything connected that has no screen yet: the new ones, and any
        // that didn't start last time.
        let Some(udev) = self.udev.as_ref() else { return };
        let missing: Vec<_> = udev
            .scanner
            .crtcs()
            .filter(|(c, crtc)| c.state() == connector::State::Connected && !udev.screens.contains_key(crtc))
            .map(|(c, crtc)| (c.clone(), crtc))
            .collect();
        let (off, on): (Vec<_>, Vec<_>) = missing.into_iter().partition(|(c, _)| self.screen_off_in_config(&connector_name(c)));
        let mut failed = false;
        for (connector, crtc) in on {
            failed |= !self.screen_connected(connector, crtc);
        }
        self.stand_in_screen(off);
        self.screens_changed();
        let Some(udev) = self.udev.as_mut() else { return };
        if !failed {
            udev.setup_failures = 0;
        } else if udev.setup_failures < SETUP_TRIES {
            udev.setup_failures += 1;
            let wait = Duration::from_secs(1 << (udev.setup_failures - 1));
            let _ = self.loop_handle.insert_source(Timer::from_duration(wait), |_, _, state| {
                state.scan_screens();
                TimeoutAction::Drop
            });
        }
    }

    fn screen_off_in_config(&self, name: &str) -> bool {
        self.config.outputs.iter().any(|o| o.name == name && o.enabled == Some(false))
    }

    /// Never no screen at all: with every other one gone, one that is switched
    /// off in forge.toml comes on (`off`: those that are connected and dark).
    /// It goes dark again when a screen that is switched on is back.
    fn stand_in_screen(&mut self, mut off: Vec<(connector::Info, crtc::Handle)>) {
        let Some(udev) = self.udev.as_ref() else { return };
        let running: Vec<_> = udev.screens.iter().map(|(crtc, s)| (*crtc, self.screen_off_in_config(&s.output.name()))).collect();
        if running.is_empty() {
            off.sort_by_key(|(c, _)| stand_in_order(&connector_name(c)));
            for (connector, crtc) in off {
                let name = connector_name(&connector);
                if self.screen_connected(connector, crtc) {
                    tracing::info!("{name} is switched off in forge.toml, but it is the only screen: on until another is there");
                    return;
                }
            }
        } else if running.iter().any(|(_, off)| !off) {
            for (crtc, _) in running.into_iter().filter(|(_, off)| *off) {
                self.screen_disconnected(crtc);
            }
        }
    }

    /// Sets a screen up; false if it should have started and didn't, with
    /// nothing of it left behind.
    fn screen_connected(&mut self, connector: connector::Info, crtc: crtc::Handle) -> bool {
        let outputs_cfg = self.config.outputs.clone();
        let x = self.space.outputs().map(|o| self.space.output_geometry(o).map(|g| g.size.w).unwrap_or(0)).sum::<i32>();
        let Some(udev) = self.udev.as_mut() else { return true };
        let name = connector_name(&connector);
        let cfg = outputs_cfg.iter().find(|o| o.name == name).cloned();
        // forge.toml's mode (closest refresh), else the screen's preferred one.
        let wanted = cfg.as_ref().and_then(|c| c.mode.as_deref()).and_then(crate::settings::parse_mode);
        let chosen = wanted.and_then(|(w, h, hz)| {
            connector
                .modes()
                .iter()
                .filter(|m| m.size() == (w, h))
                .min_by_key(|m| hz.map(|hz| (m.vrefresh() as i64 - hz as i64).abs()).unwrap_or(-(m.vrefresh() as i64)))
                .copied()
        });
        let Some(mode) = chosen.or_else(|| {
            connector
                .modes()
                .iter()
                .find(|m| m.mode_type().contains(ModeTypeFlags::PREFERRED))
                .or_else(|| connector.modes().first())
                .copied()
        }) else {
            tracing::warn!("{name}: no modes");
            return false;
        };
        let wl_mode = WlMode::from(mode);
        let (w, h) = connector.size().unwrap_or((0, 0));
        let output = Output::new(
            name.clone(),
            PhysicalProperties { size: (w as i32, h as i32).into(), subpixel: connector.subpixel().into(), make: "Forge".into(), model: name.clone() },
        );
        output.set_preferred(wl_mode);
        output.change_current_state(Some(wl_mode), Some(Transform::Normal), None, Some((x, 0).into()));

        let device = udev.manager.device();
        let mut planes = match device.planes(&crtc) {
            Ok(p) => p,
            Err(e) => {
                tracing::warn!("{name}: no planes: {e}");
                return false;
            }
        };
        // Overlay planes misbehave on NVIDIA.
        let nvidia = device.get_driver().map(|d| d.name().to_string_lossy().to_lowercase().contains("nvidia")).unwrap_or(false);
        if nvidia {
            planes.overlay.clear();
        }
        let drm = match udev.manager.initialize_output::<_, ForgeElement>(
            crtc,
            mode,
            &[connector.handle()],
            &output,
            Some(planes),
            &mut udev.renderer,
            &DrmOutputRenderElements::default(),
        ) {
            Ok(d) => d,
            Err(e) => {
                tracing::warn!("{name}: couldn't start the screen: {e}");
                return false;
            }
        };
        let glass = Some(Glass::new(&mut udev.renderer));
        tracing::info!("screen {name}: {}x{}@{}", wl_mode.size.w, wl_mode.size.h, wl_mode.refresh / 1000);
        // Only now that it works do clients and the space hear of it.
        let global = output.create_global::<Forge>(&self.display_handle);
        self.space.map_output(&output, (x, 0));
        udev.screens.insert(
            crtc,
            Screen {
                output: output.clone(),
                drm,
                global,
                glass,
                queued: false,
                dirty: true,
                connector: connector.handle(),
                mode,
                streak: Default::default(),
                retry_wait: false,
                composite_until: None,
                queued_at: Instant::now(),
                watching: false,
            },
        );
        self.output_added(&output);
        self.loop_handle.insert_idle(move |state| state.render_screen(crtc));
        true
    }

    fn screen_disconnected(&mut self, crtc: crtc::Handle) {
        let Some(udev) = self.udev.as_mut() else { return };
        let Some(screen) = udev.screens.remove(&crtc) else { return };
        tracing::info!("screen {} is gone", screen.output.name());
        self.display_handle.remove_global::<Forge>(screen.global);
        self.output_removed(&screen.output);
    }

    fn vblank(&mut self, crtc: crtc::Handle) {
        let Some(udev) = self.udev.as_mut() else { return };
        let Some(screen) = udev.screens.get_mut(&crtc) else { return };
        if let Err(e) = screen.drm.frame_submitted() {
            tracing::warn!("frame not submitted: {e}");
        }
        screen.queued = false;
        let output = screen.output.clone();
        let dirty = screen.dirty;
        self.greeter_frame_shown();
        self.presentation_feedback(&output);
        self.after_frame(&output);
        if dirty {
            self.render_screen(crtc);
        }
    }

    /// Called after every event-loop dispatch: screens with news draw.
    pub fn udev_maybe_render(&mut self) {
        let Some(udev) = self.udev.as_mut() else { return };
        if !udev.wake {
            return;
        }
        udev.wake = false;
        for s in udev.screens.values_mut() {
            s.dirty = true;
        }
        let crtcs: Vec<_> = udev.screens.iter().filter(|(_, s)| !s.queued).map(|(c, _)| *c).collect();
        for crtc in crtcs {
            self.render_screen(crtc);
        }
    }

    /// Draws a screen if it needs it and isn't waiting for a vblank. No
    /// timers: an idle desktop draws nothing and wakes for nothing.
    pub fn render_screen(&mut self, crtc: crtc::Handle) {
        let Some(mut udev) = self.udev.take() else { return };
        let ready = udev.screens.get(&crtc).is_some_and(|s| {
            s.dirty && !s.queued && !s.retry_wait && !(udev.internal_blank && crate::idle::is_internal(&s.output.name()))
        })
            && !udev.screens_off;
        if !ready {
            self.udev = Some(udev);
            return;
        }
        if let Some(s) = udev.screens.get_mut(&crtc) {
            s.dirty = false;
        }
        self.animating_now = false;
        #[cfg(feature = "profile")]
        let _zone = tracy_client::span!("render_screen");
        let drawn = self.draw(&mut udev, crtc);
        if let Some(screen) = udev.screens.get_mut(&crtc) {
            if self.animating_now {
                screen.dirty = true;
            }
            let output = screen.output.clone();
            if let Some((path, region)) = self.screenshot.take() {
                if let Err(e) = crate::winit::screenshot(self, &mut udev.renderer, &output, screen.glass.as_ref(), &path, region) {
                    tracing::warn!("screenshot failed: {e}");
                }
            }
            if !self.screencopies.is_empty() {
                self.fulfil_screencopies(&mut udev.renderer, &output, screen.glass.as_ref());
            }
            if self.window_captures_wanted() {
                self.fulfil_window_captures(&mut udev.renderer, &output, screen.glass.as_ref());
            }
        }
        let output = udev.screens.get(&crtc).map(|s| s.output.clone());
        self.udev = Some(udev);
        match drawn {
            Drawn::Queued => self.frame_queued(crtc),
            // Nothing new reached the screen: clients still get their frame
            // callbacks (no vblank will come to send them).
            Drawn::Idle => {
                if let Some(output) = output {
                    self.after_frame(&output);
                }
            }
            Drawn::Failed(e) => self.frame_failed(crtc, &e),
        }
        #[cfg(feature = "profile")]
        tracy_client::frame_mark();
    }

    /// A frame is on its way: note when, for the watchdog.
    fn frame_queued(&mut self, crtc: crtc::Handle) {
        let Some(screen) = self.udev.as_mut().and_then(|u| u.screens.get_mut(&crtc)) else { return };
        if let Some(failures) = screen.streak.worked() {
            tracing::info!("{}: drawing again after {failures} failed frames", screen.output.name());
        }
        screen.queued_at = Instant::now();
        if !std::mem::replace(&mut screen.watching, true) {
            self.watch_vblank(crtc, recovery::VBLANK_LIMIT);
        }
    }

    /// Fires once after the screen goes quiet; no wakeups after that.
    fn watch_vblank(&mut self, crtc: crtc::Handle, after: Duration) {
        let watched = self.loop_handle.insert_source(Timer::from_duration(after), move |_, _, state| {
            let Some(screen) = state.udev.as_mut().and_then(|u| u.screens.get_mut(&crtc)) else { return TimeoutAction::Drop };
            match recovery::vblank_watch(screen.queued.then(|| screen.queued_at.elapsed())) {
                Watch::Again(wait) => TimeoutAction::ToDuration(wait),
                Watch::Done => {
                    screen.watching = false;
                    TimeoutAction::Drop
                }
                Watch::Recover => {
                    tracing::warn!("{}: no vblank for a frame; drawing afresh", screen.output.name());
                    screen.watching = false;
                    screen.start_over();
                    state.render_screen(crtc);
                    TimeoutAction::Drop
                }
            }
        });
        if watched.is_err() {
            if let Some(screen) = self.udev.as_mut().and_then(|u| u.screens.get_mut(&crtc)) {
                screen.watching = false;
            }
        }
    }

    /// Tries again after a wait that grows; says so once per run of failures.
    fn frame_failed(&mut self, crtc: crtc::Handle, error: &str) {
        let Some(screen) = self.udev.as_mut().and_then(|u| u.screens.get_mut(&crtc)) else { return };
        let (wait, first) = screen.streak.failed();
        if first {
            tracing::warn!("{}: {error}; trying again", screen.output.name());
        }
        if screen.streak.suspects_planes() {
            screen.composite_until = Some(Instant::now() + COMPOSITE_FOR);
        }
        screen.dirty = true;
        screen.redraw_whole();
        screen.retry_wait = true;
        let timer = self.loop_handle.insert_source(Timer::from_duration(wait), move |_, _, state| {
            if let Some(screen) = state.udev.as_mut().and_then(|u| u.screens.get_mut(&crtc)) {
                screen.retry_wait = false;
            }
            state.render_screen(crtc);
            TimeoutAction::Drop
        });
        if timer.is_err() {
            screen_retry_now(self, crtc);
        }
    }

    fn draw(&mut self, udev: &mut Udev, crtc: crtc::Handle) -> Drawn {
        if !udev.session.is_active() {
            return Drawn::Idle;
        }
        let Some(screen) = udev.screens.get_mut(&crtc) else { return Drawn::Idle };
        if screen.queued {
            return Drawn::Idle;
        }
        let output = screen.output.clone();
        if let Some(glass) = screen.glass.as_mut() {
            render::update_glass(self, &mut udev.renderer, &output, glass);
        }
        let mut elements = self.cursor_elements(&mut udev.renderer, &mut udev.cursors, &output);
        elements.extend(render::elements(self, &mut udev.renderer, &output, screen.glass.as_ref()));
        let clear = crate::winit::clear_colour(self);
        // Fullscreen games with nothing on top go straight to the screen
        // (direct scanout) when the client's buffer allows it.
        // Planes off: after failed frames, or for good with FORGE_NO_PLANES=1
        // (a hardware pointer that doesn't show).
        let composite = screen.composite_until.is_some_and(|t| Instant::now() < t) || std::env::var_os("FORGE_NO_PLANES").is_some();
        let flags = if composite { FrameFlags::empty() } else { FrameFlags::DEFAULT };
        match screen.drm.render_frame(&mut udev.renderer, &elements, clear, flags) {
            Ok(result) if !result.is_empty => {
                // With no fence the kernel can wait on (the processor drawing,
                // older drivers), a frame queued now may be shown, or copied
                // to the screen's memory, half drawn and stay like that.
                if result.needs_sync() {
                    if let PrimaryPlaneElement::Swapchain(element) = &result.primary_element {
                        let _ = element.sync.wait();
                    }
                }
                match screen.drm.queue_frame(()) {
                    Ok(()) => {
                        screen.queued = true;
                        Drawn::Queued
                    }
                    Err(e) => Drawn::Failed(format!("couldn't queue a frame: {e}")),
                }
            }
            Ok(_) => Drawn::Idle,
            Err(e) => Drawn::Failed(format!("render failed: {e}")),
        }
    }

    /// presentation-time: tell clients when their frame actually showed.
    fn presentation_feedback(&mut self, output: &Output) {
        use smithay::desktop::layer_map_for_output;
        use smithay::{
            desktop::utils::take_presentation_feedback_surface_tree,
            reexports::wayland_protocols::wp::presentation_time::server::wp_presentation_feedback::Kind as Pf,
            wayland::presentation::Refresh,
        };
        let o = output.clone();
        let scanout = |_: &_, _: &_| Some(o.clone());
        let flags = |_: &_, _: &_| Pf::Vsync;
        let mut feedback = smithay::desktop::utils::OutputPresentationFeedback::new(output);
        for window in self.space.elements() {
            if self.space.outputs_for_element(window).contains(output) {
                window.take_presentation_feedback(&mut feedback, scanout.clone(), flags);
            }
        }
        let map = layer_map_for_output(output);
        for layer in map.layers() {
            take_presentation_feedback_surface_tree(layer.wl_surface(), &mut feedback, scanout.clone(), flags);
        }
        drop(map);
        let refresh = output.current_mode().map(|m| Duration::from_secs_f64(1000.0 / m.refresh as f64)).map(Refresh::fixed).unwrap_or(Refresh::Unknown);
        let now = smithay::utils::Clock::<smithay::utils::Monotonic>::new().now();
        feedback.presented::<_, smithay::utils::Monotonic>(now, refresh, 0, Pf::Vsync);
    }

    /// The pointer on `output`, if it is there.
    fn cursor_elements(&mut self, renderer: &mut GlesRenderer, cursors: &mut Cursors, output: &Output) -> Vec<ForgeElement> {
        let Some(geo) = self.space.output_geometry(output) else { return Vec::new() };
        let Some(pointer) = self.seat.get_pointer() else { return Vec::new() };
        if !geo.to_f64().contains(pointer.current_location()) {
            return Vec::new();
        }
        self.pointer_elements(renderer, cursors, geo.loc.to_f64(), output.current_scale().fractional_scale())
    }
}

/// No timer to be had: the retry waits for the next wake instead.
fn screen_retry_now(state: &mut Forge, crtc: crtc::Handle) {
    if let Some(screen) = state.udev.as_mut().and_then(|u| u.screens.get_mut(&crtc)) {
        screen.retry_wait = false;
    }
}

/// forge.toml's [input] on one libinput device.
fn connector_name(c: &connector::Info) -> String {
    format!("{}-{}", c.interface().as_str(), c.interface_id())
}

/// Which switched-off screen stands in first: the laptop's own.
fn stand_in_order(name: &str) -> (bool, String) {
    (!crate::idle::is_internal(name), name.into())
}

fn configure_device(device: &mut smithay::reexports::input::Device, input: &forge_ipc::config::Input) {
    if device.config_tap_finger_count() > 0 {
        let _ = device.config_tap_set_enabled(input.tap_to_click);
        let _ = device.config_dwt_set_enabled(input.disable_while_typing);
    }
    if device.config_scroll_has_natural_scroll() {
        let _ = device.config_scroll_set_natural_scroll_enabled(input.natural_scroll);
    }
    if device.config_accel_is_available() {
        let _ = device.config_accel_set_speed(input.pointer_accel.clamp(-1.0, 1.0));
    }
    let _ = device.has_capability(DeviceCapability::Keyboard);
}

impl Udev {
    pub fn software(&self) -> bool {
        self.software
    }

    pub fn has_connected_screen(&self) -> bool {
        self.scanner.connectors().values().any(|c| c.state() == connector::State::Connected)
    }

    pub fn configure_devices(&mut self, input: &forge_ipc::config::Input) {
        for d in &mut self.devices {
            configure_device(d, input);
        }
    }

    /// Screens off (idle) or back on.
    pub fn set_screens_active(&mut self, on: bool) {
        self.screens_off = !on;
        for s in self.screens.values_mut() {
            if on {
                if self.internal_blank && crate::idle::is_internal(&s.output.name()) {
                    continue;
                }
                let _ = s.drm.with_compositor(|c| c.reset_state());
                s.dirty = true;
            } else {
                let _ = s.drm.with_compositor(|c| c.clear());
                s.queued = false;
                s.retry_wait = false;
            }
        }
        self.wake = on;
    }
}

impl Udev {
    /// Dark (or back on) just the laptop's own panel: the lid closed while
    /// another screen carries on.
    pub fn set_internal_blank(&mut self, blank: bool) {
        self.internal_blank = blank;
        for s in self.screens.values_mut() {
            if !crate::idle::is_internal(&s.output.name()) {
                continue;
            }
            if blank {
                let _ = s.drm.with_compositor(|c| c.clear());
                s.queued = false;
            } else if !self.screens_off {
                let _ = s.drm.with_compositor(|c| c.reset_state());
                s.dirty = true;
            }
        }
        if !blank {
            self.wake = true;
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_laptops_own_screen_stands_in_first() {
        let mut names = ["DP-1", "HDMI-A-1", "eDP-1"];
        names.sort_by_key(|n| super::stand_in_order(n));
        assert_eq!(names, ["eDP-1", "DP-1", "HDMI-A-1"]);
    }
}
