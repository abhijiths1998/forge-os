//! The compositor's state: the Wayland protocols it speaks (through
//! Smithay), the windows and where they are, the workspaces, the config,
//! and Forge's own bookkeeping for each window (its title bar, minimised,
//! maximised and snapped state).

use std::{
    cell::RefCell,
    collections::BTreeSet,
    ffi::OsString,
    sync::{
        Arc,
        atomic::{AtomicU32, Ordering},
    },
    time::Instant,
};

use smithay::{
    desktop::{PopupManager, Space, Window},
    input::{Seat, SeatState},
    output::Output,
    reexports::{
        calloop::{EventLoop, Interest, LoopHandle, LoopSignal, Mode, PostAction, generic::Generic},
        wayland_protocols_misc::server_decoration::server::org_kde_kwin_server_decoration_manager::Mode as DefaultMode,
        wayland_server::{
            Display, DisplayHandle,
            backend::{ClientData, ClientId, DisconnectReason},
            protocol::wl_surface::WlSurface,
        },
    },
    utils::{Logical, Point, Rectangle},
    wayland::{
        compositor::{CompositorClientState, CompositorState},
        output::OutputManagerState,
        selection::{data_device::DataDeviceState, primary_selection::PrimarySelectionState, wlr_data_control::DataControlState},
        shell::{
            kde::decoration::KdeDecorationState,
            wlr_layer::WlrLayerShellState,
            xdg::{XdgShellState, decoration::XdgDecorationState},
        },
        shm::ShmState,
        socket::ListeningSocketSource,
    },
};

use smithay::wayland::seat::WaylandFocus;

use crate::{
    deco::{Button, TitleBar},
    ipc::Ipc,
    lock::LockState,
    protocols::Protocols,
    theme::ThemeWatch,
};

pub struct Forge {
    pub start_time: Instant,
    pub socket_name: OsString,
    pub display_handle: DisplayHandle,
    pub loop_handle: LoopHandle<'static, Forge>,
    pub loop_signal: LoopSignal,
    pub nested: bool,

    pub space: Space<Window>,
    pub popups: PopupManager,
    /// Minimised windows, out of the space until something brings them back.
    pub minimized: Vec<Window>,
    /// Windows on other workspaces (out of the space, placed where they were).
    pub offscreen: Vec<Window>,
    /// The output the pointer is on: new windows open there.
    pub output: Option<Output>,
    /// Shell surfaces with no screen to be on yet.
    pub pending_layers: Vec<smithay::desktop::LayerSurface>,

    pub compositor_state: CompositorState,
    pub xdg_shell_state: XdgShellState,
    #[allow(dead_code)]
    pub xdg_decoration_state: XdgDecorationState,
    pub kde_decoration_state: KdeDecorationState,
    pub layer_shell_state: WlrLayerShellState,
    pub shm_state: ShmState,
    #[allow(dead_code)]
    pub output_manager_state: OutputManagerState,
    pub seat_state: SeatState<Forge>,
    pub data_device_state: DataDeviceState,
    /// Who was last offered the clipboard: see `focus_changed`.
    pub clipboard_client: Option<smithay::reexports::wayland_server::backend::ClientId>,
    pub guard: crate::guard::Guard,
    /// When each box with a security context was made: its X11 windows are
    /// that box's too (guard.rs).
    pub boxes: std::cell::RefCell<std::collections::HashMap<(String, String), Instant>>,
    /// The boxed X11 window the user typed into or clicked last: the one
    /// time its clipboard is open (xwayland.rs).
    pub x_clipboard: Option<u32>,
    /// Focus's apps and the windows waiting on its question.
    pub gate: crate::focus_gate::FocusGate,
    pub primary_selection_state: PrimarySelectionState,
    pub data_control_state: DataControlState,
    pub seat: Seat<Forge>,
    pub protocols: Protocols,

    pub config: forge_ipc::Config,
    pub theme: ThemeWatch,
    pub active_workspace: u32,
    pub tiled_workspaces: BTreeSet<u32>,
    /// The title-bar button the pointer is over.
    pub hover: Option<(Window, Button)>,
    /// Pointer buttons held down (evdev codes).
    pub buttons_down: Vec<u32>,
    /// Super is down and nothing else has happened since: releasing it
    /// opens the launcher.
    pub super_alone: bool,
    /// When and where the last title-bar click was, for double-clicks.
    pub last_bar_click: Option<(Instant, Window)>,
    pub ipc: Ipc,
    /// Where to save the next frame as a PNG, and which part (IPC).
    pub screenshot: Option<(std::path::PathBuf, Option<forge_ipc::Rect>)>,
    /// Who asked for it over IPC and waits to hear that it's written.
    pub screenshot_waiting: Option<crate::ipc::Waiting>,
    /// What the pointer looks like, as the client under it asked.
    pub cursor_status: smithay::input::pointer::CursorImageStatus,
    pub dmabuf: Option<(smithay::wayland::dmabuf::DmabufState, smithay::wayland::dmabuf::DmabufGlobal)>,
    /// The real-screen backend, when running as the desktop.
    pub udev: Option<crate::udev::Udev>,
    /// X11 apps: the window manager side of XWayland, and its display.
    pub xwm: Option<smithay::xwayland::X11Wm>,
    pub xdisplay: Option<u32>,
    pub xwayland_shell_state: smithay::wayland::xwayland_shell::XWaylandShellState,
    #[allow(dead_code)]
    pub screencopy_state: crate::capture::ScreencopyState,
    /// Screen copies waiting for their output's next frame.
    pub screencopies: Vec<crate::capture::PendingCopy>,
    pub window_captures: crate::window_capture::WindowCaptures,
    /// Windows and shell layers on their way out (closing, minimising).
    pub ghosts: Vec<crate::anim::Ghost>,
    /// Windows moving with a theme.json effect (motion_draw.rs).
    pub stage: crate::motion_draw::Stage,
    /// Each window's icon in the dock (surface-local), from hearth-shell.
    pub dock_targets: std::collections::HashMap<u32, forge_ipc::Rect>,
    /// The renderer's context, for keeping a closing window's textures.
    pub render_ctx: Option<smithay::backend::renderer::ContextId<smithay::backend::renderer::gles::GlesTexture>>,
    /// When the last frame was drawn (for animations that follow time).
    pub last_frame: Instant,
    /// The time this frame's wallpaper fade is drawn at.
    pub frame_now: Instant,
    /// Something changed: the outputs draw a new frame.
    pub redraw: bool,
    /// While a window is dragged towards an edge: where it would snap.
    pub snap_preview: Option<(Rectangle<i32, Logical>, forge_ipc::SnapEdge)>,
    /// Where maximised windows were last put (`refit`).
    pub fitted: Rectangle<i32, Logical>,
    pub switcher: crate::switcher::Switcher,
    pub lock: LockState,
    /// The login screen's side, when this is the greeter (greeter/).
    pub greeter: Option<Box<crate::greeter::Greeter>>,
    pub wallpaper: crate::wallpaper::Wallpaper,
    pub idle: crate::idle::Idle,
    pub keybinds: Vec<crate::input::KeyBind>,
    pub in_hot_corner: bool,
    pub snap_preview_id: smithay::backend::renderer::element::Id,
    pub snap_preview_commit: smithay::backend::renderer::utils::CommitCounter,
    pub lock_dim_id: smithay::backend::renderer::element::Id,
    pub winit: Option<crate::winit::Winit>,
    /// Set while drawing if something is mid-animation: draw again next frame.
    pub animating_now: bool,
    /// The panels open on the shell's overlay.
    pub panes: crate::panes::Panes,
    /// Keys waiting for the launcher to be there.
    /// Keys whose press we took, and what their release runs.
    pub swallowed: Vec<(smithay::backend::input::Keycode, Option<String>)>,
    pub held: crate::input::Held,
    /// Keys held by virtual keyboards (vkeyboard.rs).
    pub virtual_keys: crate::vkeyboard::Held,
    pub permissions: crate::permissions::Permissions,
    /// The permission question is up: see `permissions.rs`.
    pub asking: bool,
    /// Blur and animations off after repeated crashes (crash.rs).
    pub safe_effects: bool,
    pub shadow_shader: Option<Option<smithay::backend::renderer::gles::GlesPixelProgram>>,
}

/// Forge's own data for a window, kept in its user data.
pub struct WinData {
    pub id: u32,
    /// The compositor draws its title bar.
    pub ssd: bool,
    /// Where it was before it was maximised or snapped.
    pub restore: Option<Rectangle<i32, Logical>>,
    /// Snapped to a half or quarter of the screen.
    pub snapped: Option<forge_ipc::SnapEdge>,
    /// Placed on screen yet (done on its first commit, once it has a size).
    pub placed: bool,
    /// A box's window that asked for the front and was not given it.
    pub attention: bool,
    /// Opened while Focus may ask: the keyboard waits until it is placed,
    /// when its app id is known.
    pub deferred: bool,
    /// Let through Focus's question, for this session of it.
    pub passed: bool,
    /// Where it was when it was minimised, to come back to.
    pub parked: Option<Point<i32, Logical>>,
    pub fullscreen: bool,
    pub bar: TitleBar,
    pub anim: Option<crate::anim::Anim>,
    /// The spring, the lean and the drag's speed (motion_draw.rs).
    pub motion: crate::motion_draw::Glide,
    pub moving: bool,
    pub lift: f64,
    pub workspace: u32,
    /// Floats even on a tiled workspace (dialogs, rules).
    pub floating: bool,
    /// Where it was on its workspace while that workspace is hidden.
    pub ws_loc: Option<Point<i32, Logical>>,
    pub shadow: Option<crate::shadow::Slot>,
    /// What it last showed and its geometry then, for the close animation
    /// of an app that just hangs up: its surfaces are gone before anyone
    /// hears the window closed.
    ///
    /// Textures only, no wl_buffer (a client gets its buffers back as ever),
    /// replaced each frame, and dropped when the window leaves the screen:
    /// at most one set for each window on show.
    pub last: Option<(Vec<crate::anim::Snap>, Rectangle<i32, Logical>)>,
}

static NEXT_ID: AtomicU32 = AtomicU32::new(1);
/// The workspace new windows go to (set from the state; WinData's default).
thread_local! {
    /// Of the thread that runs the compositor (each test has its own).
    pub static ACTIVE_WS: std::cell::Cell<u32> = const { std::cell::Cell::new(1) };
}

pub fn win_data<T>(window: &Window, f: impl FnOnce(&mut WinData) -> T) -> T {
    let map = window.user_data();
    map.insert_if_missing(|| {
        RefCell::new(WinData {
            id: NEXT_ID.fetch_add(1, Ordering::Relaxed),
            ssd: false,
            restore: None,
            snapped: None,
            placed: false,
            attention: false,
            deferred: false,
            passed: false,
            parked: None,
            fullscreen: false,
            bar: TitleBar::new(),
            anim: None,
            motion: Default::default(),
            moving: false,
            lift: 0.0,
            workspace: ACTIVE_WS.get(),
            floating: false,
            ws_loc: None,
            shadow: None,
            last: None,
        })
    });
    f(&mut map.get::<RefCell<WinData>>().unwrap().borrow_mut())
}

pub const MAX_WORKSPACES: u32 = 10;

impl Forge {
    pub fn new(event_loop: &mut EventLoop<'static, Forge>, display: Display<Forge>, nested: bool) -> Self {
        Self::build(event_loop, display, nested, false)
    }

    /// The login screen's: with no Wayland or IPC socket, so that no program
    /// can connect.
    pub fn new_greeter(event_loop: &mut EventLoop<'static, Forge>, display: Display<Forge>, nested: bool) -> Self {
        Self::build(event_loop, display, nested, true)
    }

    fn build(event_loop: &mut EventLoop<'static, Forge>, display: Display<Forge>, nested: bool, greeter: bool) -> Self {
        let dh = display.handle();
        // Not from a nested compositor: that is somebody trying something out.
        if !nested && !greeter {
            if let Err(e) = forge_ipc::Config::migrate_keybinds() {
                tracing::warn!("new key bindings not added: {e}");
            }
        }
        let (config, err) = forge_ipc::Config::load();
        if let Some(e) = err {
            tracing::warn!("{}: {e} (using defaults)", forge_ipc::Config::path().display());
        }

        let compositor_state = CompositorState::new::<Self>(&dh);
        let xdg_shell_state = XdgShellState::new::<Self>(&dh);
        let xdg_decoration_state = XdgDecorationState::new::<Self>(&dh);
        let kde_decoration_state = KdeDecorationState::new::<Self>(&dh, DefaultMode::Server);
        let layer_shell_state = WlrLayerShellState::new_with_filter::<Self, _>(&dh, crate::vkeyboard::trusted);
        let shm_state = ShmState::new::<Self>(&dh, vec![]);
        let output_manager_state = OutputManagerState::new_with_xdg_output::<Self>(&dh);
        let data_device_state = DataDeviceState::new::<Self>(&dh);
        let primary_selection_state = PrimarySelectionState::new::<Self>(&dh);
        let data_control_state = DataControlState::new::<Self, _>(&dh, Some(&primary_selection_state), crate::vkeyboard::trusted);
        let mut seat_state = SeatState::new();
        let mut seat: Seat<Self> = seat_state.new_wl_seat(&dh, "seat0");
        let xkb = crate::input::xkb_config(&config.input);
        seat.add_keyboard(xkb, config.input.repeat_delay as i32, config.input.repeat_rate as i32)
            .or_else(|_| seat.add_keyboard(Default::default(), 300, 30))
            .expect("no keyboard");
        seat.add_pointer();
        let protocols = Protocols::new(&dh, &event_loop.handle());

        let socket_name = Self::listen(display, event_loop, !greeter);
        // The test rig alone takes pictures of a greeter and types at it.
        let rig = cfg!(feature = "fake-auth") && nested && std::env::var_os("FORGE_TEST_INPUT").is_some();
        let ipc = match greeter {
            false => Ipc::new(&event_loop.handle(), &socket_name, nested),
            true if rig => Ipc::new(&event_loop.handle(), std::ffi::OsStr::new("greeter"), nested),
            true => Ipc::closed(),
        };
        let tiled_workspaces = config.workspaces.tiled.iter().copied().collect();
        let wallpaper = crate::wallpaper::Wallpaper::new(&config.appearance.wallpaper);

        let mut forge = Forge {
            start_time: Instant::now(),
            socket_name,
            display_handle: dh.clone(),
            loop_handle: event_loop.handle(),
            loop_signal: event_loop.get_signal(),
            nested,
            space: Space::default(),
            popups: PopupManager::default(),
            minimized: Vec::new(),
            offscreen: Vec::new(),
            output: None,
            pending_layers: Vec::new(),
            compositor_state,
            xdg_shell_state,
            xdg_decoration_state,
            kde_decoration_state,
            layer_shell_state,
            shm_state,
            output_manager_state,
            seat_state,
            data_device_state,
            clipboard_client: None,
            guard: Default::default(),
            primary_selection_state,
            data_control_state,
            seat,
            protocols,
            config,
            theme: ThemeWatch::new(),
            active_workspace: 1,
            tiled_workspaces,
            hover: None,
            buttons_down: Vec::new(),
            super_alone: false,
            last_bar_click: None,
            ipc,
            screenshot: None,
            screenshot_waiting: None,
            cursor_status: smithay::input::pointer::CursorImageStatus::default_named(),
            dmabuf: None,
            udev: None,
            xwm: None,
            xdisplay: None,
            xwayland_shell_state: smithay::wayland::xwayland_shell::XWaylandShellState::new::<Self>(&dh),
            screencopy_state: crate::capture::ScreencopyState::new(&dh),
            screencopies: Vec::new(),
            window_captures: Default::default(),
            ghosts: Vec::new(),
            stage: crate::motion_draw::Stage::new(),
            dock_targets: Default::default(),
            render_ctx: None,
            last_frame: Instant::now(),
            frame_now: Instant::now(),
            redraw: true,
            snap_preview: None,
            fitted: Default::default(),
            switcher: Default::default(),
            lock: LockState::default(),
            greeter: None,
            wallpaper,
            idle: Default::default(),
            keybinds: Vec::new(),
            in_hot_corner: false,
            snap_preview_id: smithay::backend::renderer::element::Id::new(),
            snap_preview_commit: Default::default(),
            lock_dim_id: smithay::backend::renderer::element::Id::new(),
            winit: None,
            animating_now: false,
            panes: Default::default(),
            swallowed: Vec::new(),
            held: Default::default(),
            virtual_keys: Default::default(),
            permissions: crate::permissions::Permissions::new(),
            asking: false,
            boxes: Default::default(),
            x_clipboard: None,
            gate: Default::default(),
            shadow_shader: None,
            safe_effects: false,
        };
        forge.rebuild_keybinds();
        crate::vkeyboard::init(&dh);
        crate::window_capture::init(&dh, &forge.permissions.shells, &forge.permissions.producers);
        forge.apply_theme_overrides();
        forge
    }

    /// The Wayland socket clients connect to (wayland-N).
    fn listen(display: Display<Forge>, event_loop: &mut EventLoop<'static, Forge>, open: bool) -> OsString {
        let handle = event_loop.handle();
        let mut name = OsString::new();
        if open {
            let socket = ListeningSocketSource::new_auto().expect("no Wayland socket");
            name = socket.socket_name().to_os_string();
            handle
                .insert_source(socket, |stream, _, state| {
                    let data = ClientState { exe: peer_program(&stream), ..Default::default() };
                    if let Err(e) = state.display_handle.insert_client(stream, Arc::new(data)) {
                        tracing::warn!("client refused: {e}");
                    }
                })
                .expect("socket source");
        }
        handle
            .insert_source(Generic::new(display, Interest::READ, Mode::Level), |_, display, state| {
                // Safety: the display isn't dropped while it's being dispatched.
                unsafe {
                    // A client that misbehaves is cut off by libwayland; an
                    // error here must never end the session.
                    if let Err(e) = display.get_mut().dispatch_clients(state) {
                        tracing::warn!("wayland dispatch: {e}");
                    }
                }
                Ok(PostAction::Continue)
            })
            .expect("display source");
        name
    }

    /// Every managed window: on screen, on other workspaces, minimised.
    pub fn all_windows(&self) -> impl Iterator<Item = &Window> {
        self.space.elements().chain(self.offscreen.iter()).chain(self.minimized.iter())
    }

    /// The window a surface (or one of its subsurfaces' root) belongs to.
    pub fn window_for(&self, surface: &WlSurface) -> Option<Window> {
        self.all_windows().find(|w| w.wl_surface().is_some_and(|s| *s == *surface)).cloned()
    }

    /// The configured workspaces, and more while they're in use (the
    /// panel's plus opens up to ten).
    pub fn workspace_count(&self) -> u32 {
        let used = self.all_windows().map(|w| win_data(w, |d| d.workspace)).max().unwrap_or(1);
        self.config.workspaces.count.clamp(1, 9).max(used).max(self.active_workspace).min(MAX_WORKSPACES)
    }

    /// Something on screen changed; draw again.
    pub fn request_redraw_all(&mut self) {
        self.redraw = true;
        if let Some(udev) = self.udev.as_mut() {
            udev.wake = true;
        }
    }

    /// Starts a program in this session, with this compositor's display.
    /// A role ("terminal", "files", …) runs the configured program, or the
    /// first installed fallback when that one isn't there; a program
    /// that's missing altogether says so in a notification instead of
    /// failing silently.
    pub fn spawn(&self, command: &str) {
        let name = command.trim();
        let configured = self.config.default_apps.resolve(name).to_string();
        let installed = |c: &str| crate::apps::program_of(c).is_some_and(|p| crate::apps::find_program(p).is_some());
        let chosen = if installed(&configured) {
            Some(configured.clone())
        } else {
            forge_ipc::config::DefaultApps::fallbacks(name).iter().find(|c| installed(c)).map(|c| c.to_string())
        };
        match chosen {
            Some(c) => {
                if c != configured {
                    tracing::info!("{configured} isn't installed; using {c}");
                }
                self.spawn_child(&c);
            }
            // Shell snippets (pipes, ||) are left to the shell.
            None if configured.contains(['|', '&', ';', '$', '(']) => {
                self.spawn_child(&configured);
            }
            None => {
                let program = crate::apps::program_of(&configured).unwrap_or("").to_string();
                tracing::warn!("{program}: not installed");
                self.spawn_child(&format!(
                    "notify-send -a Hearth -i dialog-warning {} {}",
                    crate::apps::shell_quote(&format!("{program} isn't installed")),
                    crate::apps::shell_quote("Set another program in Settings → Default apps, or install it."),
                ));
            }
        }
    }

    /// Starts a program in Forge's environment; false if it couldn't.
    pub fn spawn_child(&self, command: &str) -> bool {
        // The login screen starts nothing, whoever asks.
        if self.greeter.is_some() {
            return false;
        }
        let mut cmd = std::process::Command::new("/bin/sh");
        cmd.arg("-c")
            .arg(command)
            .env("PATH", crate::apps::search_path())
            .env("WAYLAND_DISPLAY", &self.socket_name)
            .env("FORGE_SOCK", self.ipc.path())
            .env("XDG_CURRENT_DESKTOP", "Forge")
            .env("XDG_SESSION_DESKTOP", "forge")
            .env("XDG_SESSION_TYPE", "wayland")
            .env("GDK_BACKEND", "wayland,x11")
            .env("QT_QPA_PLATFORM", "wayland;xcb")
            .env("SDL_VIDEODRIVER", "wayland,x11")
            .env("MOZ_ENABLE_WAYLAND", "1")
            .env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
            .env_remove("HYPRLAND_INSTANCE_SIGNATURE");
        match self.xdisplay {
            Some(n) => {
                cmd.env("DISPLAY", format!(":{n}"));
            }
            None => {
                cmd.env_remove("DISPLAY");
            }
        }
        // Children don't inherit our stdio noise; they get their own group
        // so a shell crash doesn't take them along.
        use std::os::unix::process::CommandExt;
        cmd.process_group(0);
        crate::rlimit::restore_for(&mut cmd);
        match cmd.spawn() {
            Ok(mut child) => {
                // A small thread waits for it, so a program that exits
                // doesn't stay behind as a zombie.
                let reaper = std::thread::Builder::new().name("reaper".into()).stack_size(64 * 1024);
                if reaper.spawn(move || drop(child.wait())).is_err() {
                    tracing::warn!("no thread to wait for {command}");
                }
                true
            }
            Err(e) => {
                tracing::warn!("couldn't start {command}: {e}");
                false
            }
        }
    }

    pub fn quit(&mut self) {
        tracing::info!("quitting");
        self.loop_signal.stop();
    }
}

fn peer_program(stream: &std::os::unix::net::UnixStream) -> Option<std::path::PathBuf> {
    let mut cred = libc::ucred { pid: 0, uid: 0, gid: 0 };
    let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    let fd = std::os::fd::AsRawFd::as_raw_fd(stream);
    // SAFETY: a ucred and its size, as SO_PEERCRED writes it.
    if unsafe { libc::getsockopt(fd, libc::SOL_SOCKET, libc::SO_PEERCRED, (&raw mut cred).cast(), &mut len) } != 0 {
        return None;
    }
    std::fs::read_link(format!("/proc/{}/exe", cred.pid)).ok()
}

#[derive(Default)]
pub struct ClientState {
    pub compositor_state: CompositorClientState,
    /// Came in through a security context: see `vkeyboard::trusted`.
    pub sandboxed: bool,
    /// When that context was made: when the box was started.
    pub since: Option<std::time::Instant>,
    /// The app and instance a box's context named, when touchstone or
    /// Flatpak made it.
    pub app: Option<(String, Option<String>)>,
    /// The program that connected to the session's socket.
    pub exe: Option<std::path::PathBuf>,
}

impl ClientData for ClientState {
    fn initialized(&self, _client_id: ClientId) {}
    fn disconnected(&self, _client_id: ClientId, reason: DisconnectReason) {
        if let Some((app, instance)) = &self.app {
            tracing::debug!("a window of {app} (box {instance:?}) left: {reason:?}");
        }
    }
}
