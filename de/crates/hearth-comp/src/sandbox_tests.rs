//! What a client can see and do, checked over real Wayland connections to a
//! whole compositor (without screens drawn): sandboxed apps don't see the
//! privileged globals, and no client can get past the lock.

use std::{
    io::{ErrorKind, Read, Write},
    os::unix::net::UnixStream,
    sync::Arc,
    time::{Duration, Instant},
};

use smithay::{
    output::{Mode, Output, PhysicalProperties, Subpixel},
    reexports::{calloop::EventLoop, wayland_server::Display},
};

use forge_ipc::Request;
use smithay::desktop::Window;

use crate::state::{ClientState, Forge, win_data};

/// What a sandboxed app may use. A new global goes here or in `PRIVILEGED`.
const ORDINARY: &[&str] = &[
    "org_kde_kwin_server_decoration_manager",
    "wl_compositor",
    "wl_data_device_manager",
    "wl_output",
    "wl_seat",
    "wl_shm",
    "wl_subcompositor",
    "wp_cursor_shape_manager_v1",
    "wp_fractional_scale_manager_v1",
    "wp_presentation",
    "wp_single_pixel_buffer_manager_v1",
    "wp_viewporter",
    "xdg_activation_v1",
    "xdg_wm_base",
    "zwp_idle_inhibit_manager_v1",
    "zwp_keyboard_shortcuts_inhibit_manager_v1",
    "zwp_pointer_constraints_v1",
    "zwp_primary_selection_device_manager_v1",
    "zwp_relative_pointer_manager_v1",
    "zxdg_decoration_manager_v1",
    "zxdg_output_manager_v1",
];

/// Only for the session's own programs.
const PRIVILEGED: &[&str] = &[
    "ext_foreign_toplevel_list_v1",
    "ext_idle_notifier_v1",
    "wp_security_context_manager_v1",
    "zwlr_data_control_manager_v1",
    "zwlr_layer_shell_v1",
    "zwlr_screencopy_manager_v1",
    "zwp_virtual_keyboard_manager_v1",
];

/// Sharing windows and screens: for the shell and the screen-cast portal, by
/// the program they are, and for no other client, boxed or not.
const CAPTURE: &[&str] = &[
    "ext_foreign_toplevel_image_capture_source_manager_v1",
    "ext_image_copy_capture_manager_v1",
    "ext_output_image_capture_source_manager_v1",
];

struct Server {
    event_loop: EventLoop<'static, Forge>,
    forge: Forge,
    _output: Output,
}

impl Server {
    fn new() -> Self {
        crate::state::ACTIVE_WS.set(1);
        let mut event_loop = EventLoop::try_new().expect("event loop");
        let display = Display::new().expect("display");
        let mut forge = Forge::new(&mut event_loop, display, true);
        let properties = PhysicalProperties { size: (0, 0).into(), subpixel: Subpixel::Unknown, make: "test".into(), model: "test".into() };
        let output = Output::new("test".into(), properties);
        let mode = Mode { size: (800, 600).into(), refresh: 60_000 };
        output.change_current_state(Some(mode), None, None, Some((0, 0).into()));
        output.create_global::<Forge>(&forge.display_handle);
        forge.space.map_output(&output, (0, 0));
        forge.output = Some(output.clone());
        Server { event_loop, forge, _output: output }
    }

    fn turn(&mut self) {
        self.event_loop.dispatch(Some(Duration::from_millis(5)), &mut self.forge).expect("dispatch");
        self.forge.display_handle.flush_clients().expect("flush");
    }

    fn client(&mut self, sandboxed: bool) -> Client {
        self.connect(ClientState { sandboxed, since: sandboxed.then(Instant::now), ..Default::default() })
    }

    fn connect(&mut self, data: ClientState) -> Client {
        let (ours, theirs) = UnixStream::pair().expect("socket pair");
        self.forge.display_handle.insert_client(theirs, Arc::new(data)).expect("client");
        ours.set_nonblocking(true).expect("nonblocking");
        let mut client = Client { stream: ours, next: 2, registry: 0, globals: Vec::new(), buffer: Vec::new(), events: Vec::new(), messages: Vec::new() };
        client.registry = client.id();
        client.send(1, 1, &client.registry.to_ne_bytes());
        client.roundtrip(self).expect("registry");
        client
    }
}

/// The few requests needed, written by hand.
struct Client {
    stream: UnixStream,
    next: u32,
    registry: u32,
    /// (name, interface, version)
    globals: Vec<(u32, String, u32)>,
    buffer: Vec<u8>,
    /// (object, opcode) of everything heard.
    events: Vec<(u32, u32)>,
    /// The same, whole.
    messages: Vec<Vec<u8>>,
}

fn word(bytes: &[u8], at: usize) -> u32 {
    u32::from_ne_bytes(bytes[at..at + 4].try_into().unwrap())
}

fn string(text: &str) -> Vec<u8> {
    let mut out = (text.len() as u32 + 1).to_ne_bytes().to_vec();
    out.extend_from_slice(text.as_bytes());
    out.push(0);
    out.resize(out.len().next_multiple_of(4), 0);
    out
}

impl Client {
    fn id(&mut self) -> u32 {
        self.next += 1;
        self.next - 1
    }

    fn send(&mut self, object: u32, opcode: u16, args: &[u8]) {
        let mut message = object.to_ne_bytes().to_vec();
        message.extend_from_slice(&((8 + args.len() as u32) << 16 | u32::from(opcode)).to_ne_bytes());
        message.extend_from_slice(args);
        self.stream.write_all(&message).expect("send");
    }

    /// Waits until the server has handled all that was sent. Err: it ended
    /// the connection over a protocol error.
    fn roundtrip(&mut self, server: &mut Server) -> Result<(), ()> {
        let callback = self.id();
        self.send(1, 0, &callback.to_ne_bytes());
        for _ in 0..200 {
            server.turn();
            let mut chunk = [0; 4096];
            loop {
                match self.stream.read(&mut chunk) {
                    Ok(0) => return Err(()),
                    Ok(n) => self.buffer.extend_from_slice(&chunk[..n]),
                    Err(e) if e.kind() == ErrorKind::WouldBlock => break,
                    Err(_) => return Err(()),
                }
            }
            while self.buffer.len() >= 8 {
                let size = (word(&self.buffer, 4) >> 16) as usize;
                if self.buffer.len() < size {
                    break;
                }
                let message: Vec<u8> = self.buffer.drain(..size).collect();
                let (object, opcode) = (word(&message, 0), word(&message, 4) & 0xffff);
                self.events.push((object, opcode));
                self.messages.push(message.clone());
                if object == 1 && opcode == 0 {
                    return Err(());
                }
                if object == self.registry && opcode == 0 {
                    let length = word(&message, 12) as usize;
                    let interface = String::from_utf8_lossy(&message[16..16 + length - 1]).into_owned();
                    let version = word(&message, 16 + length.next_multiple_of(4));
                    self.globals.push((word(&message, 8), interface, version));
                }
                if object == callback {
                    return Ok(());
                }
            }
        }
        panic!("the compositor didn't answer");
    }

    fn names(&self) -> Vec<&str> {
        let mut names: Vec<&str> = self.globals.iter().map(|g| g.1.as_str()).collect();
        names.sort_unstable();
        names
    }

    fn bind_name(&mut self, name: u32, interface: &str, version: u32) -> u32 {
        let id = self.id();
        let mut args = name.to_ne_bytes().to_vec();
        args.extend(string(interface));
        args.extend(version.to_ne_bytes());
        args.extend(id.to_ne_bytes());
        self.send(self.registry, 0, &args);
        id
    }

    fn bind(&mut self, interface: &str) -> u32 {
        let (name, _, version) = self.globals.iter().find(|g| g.1 == interface).expect(interface).clone();
        self.bind_name(name, interface, version.min(4))
    }
}

#[test]
fn a_sandboxed_app_sees_only_the_ordinary_globals() {
    let mut server = Server::new();
    let normal = server.client(false);
    let sandboxed = server.client(true);
    let mut all = [ORDINARY, PRIVILEGED].concat();
    all.sort_unstable();
    assert_eq!(normal.names(), all);
    assert_eq!(sandboxed.names(), ORDINARY);
}

#[test]
fn a_sandboxed_app_cannot_bind_a_hidden_global_by_its_number() {
    let mut server = Server::new();
    let normal = server.client(false);
    for hidden in PRIVILEGED {
        let (name, _, _) = normal.globals.iter().find(|g| g.1 == *hidden).expect(hidden).clone();
        let mut sandboxed = server.client(true);
        sandboxed.bind_name(name, hidden, 1);
        assert!(sandboxed.roundtrip(&mut server).is_err(), "{hidden} was bound");
    }
}

#[test]
fn capture_is_for_the_portal_and_the_shell_alone() {
    let mut server = Server::new();
    let program = |sandboxed, exe: &str| ClientState { sandboxed, exe: Some(exe.into()), ..Default::default() };
    let portal = server.connect(program(false, crate::window_capture::PRODUCER));
    for name in CAPTURE {
        assert!(portal.names().contains(name), "the portal doesn't see {name}");
    }
    // Some other program, one with the portal's file name, and a box.
    let others = [
        program(false, "/usr/bin/grim"),
        program(false, "/tmp/hearth-portal"),
        program(true, crate::window_capture::PRODUCER),
        ClientState::default(),
    ];
    for other in others {
        let client = server.connect(other);
        for name in CAPTURE {
            assert!(!client.names().contains(name), "{name} is shown");
            let number = portal.globals.iter().find(|g| g.1 == *name).unwrap().0;
            let mut knocking = server.client(false);
            knocking.bind_name(number, name, 1);
            assert!(knocking.roundtrip(&mut server).is_err(), "{name} was bound");
        }
    }
}

#[test]
fn no_client_can_lift_the_lock() {
    let mut server = Server::new();
    server.forge.lock_screen();
    let mut client = server.client(false);
    assert!(!client.names().contains(&"ext_session_lock_manager_v1"));
    // Asking for it anyway, by every number there could be.
    for name in 0..64 {
        let mut other = server.client(false);
        other.bind_name(name, "ext_session_lock_manager_v1", 1);
        assert!(other.roundtrip(&mut server).is_err());
    }
    server.forge.lock_screen();
    client.roundtrip(&mut server).expect("still connected");
    assert!(server.forge.lock.is_locked());
    drop(client);
    server.turn();
    server.turn();
    assert!(server.forge.lock.is_locked());
}

impl Client {
    fn has(&self, object: u32, opcode: u32) -> bool {
        self.events.contains(&(object, opcode))
    }

    /// A request that carries a file.
    fn send_file(&mut self, object: u32, opcode: u16, args: &[u8], file: std::os::fd::RawFd) {
        use std::os::fd::AsRawFd;
        let mut message = object.to_ne_bytes().to_vec();
        message.extend(((8 + args.len() as u32) << 16 | u32::from(opcode)).to_ne_bytes());
        message.extend_from_slice(args);
        let mut iov = libc::iovec { iov_base: message.as_mut_ptr().cast(), iov_len: message.len() };
        let mut space = [0u64; 4];
        // SAFETY: a message with one descriptor, in buffers that live past it.
        unsafe {
            let mut header: libc::msghdr = std::mem::zeroed();
            header.msg_iov = &mut iov;
            header.msg_iovlen = 1;
            header.msg_control = space.as_mut_ptr().cast();
            header.msg_controllen = libc::CMSG_SPACE(4) as _;
            let c = libc::CMSG_FIRSTHDR(&header);
            (*c).cmsg_level = libc::SOL_SOCKET;
            (*c).cmsg_type = libc::SCM_RIGHTS;
            (*c).cmsg_len = libc::CMSG_LEN(4) as _;
            libc::CMSG_DATA(c).cast::<i32>().write_unaligned(file);
            assert!(libc::sendmsg(self.stream.as_raw_fd(), &header, 0) > 0);
        }
    }

    /// An shm buffer, without alpha.
    fn buffer_of(&mut self, width: u32, height: u32) -> u32 {
        self.buffer_in(1, width, height)
    }

    /// An shm buffer of zeros in this `wl_shm` format.
    fn buffer_in(&mut self, format: u32, width: u32, height: u32) -> u32 {
        self.buffer_with(format, width, height, |_| 0)
    }

    /// An shm buffer with this alpha in each column, else zero.
    fn buffer_with(&mut self, format: u32, width: u32, height: u32, alpha: impl Fn(u32) -> u8) -> u32 {
        use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
        let shm = self.bind("wl_shm");
        let size = width * height * 4;
        // SAFETY: a fresh memfd, owned from here.
        let file = unsafe { OwnedFd::from_raw_fd(libc::memfd_create(c"buffer".as_ptr(), 0)) };
        assert_eq!(unsafe { libc::ftruncate(file.as_raw_fd(), size.into()) }, 0);
        let row: Vec<u8> = (0..width).flat_map(|x| [0, 0, 0, alpha(x)]).collect();
        std::fs::File::from(file.try_clone().expect("memfd")).write_all(&row.repeat(height as usize)).expect("pixels");
        let pool = self.id();
        self.send_file(shm, 0, &[pool.to_ne_bytes(), size.to_ne_bytes()].concat(), file.as_raw_fd());
        let buffer = self.id();
        let args: Vec<u8> = [buffer, 0, width, height, width * 4, format].iter().flat_map(|v| v.to_ne_bytes()).collect();
        self.send(pool, 0, &args);
        buffer
    }
}

/// A layer that asks for the keyboard alone, as a launcher does; with a
/// 100×100 picture. Returns its surface and layer object.
fn map_layer(client: &mut Client, server: &mut Server, namespace: &str) -> (u32, u32) {
    let compositor = client.bind("wl_compositor");
    let shell = client.bind("zwlr_layer_shell_v1");
    let surface = client.id();
    client.send(compositor, 0, &surface.to_ne_bytes());
    let layer = client.id();
    let mut args = Vec::new();
    for value in [layer, surface, 0, 3] {
        args.extend(value.to_ne_bytes());
    }
    args.extend(string(namespace));
    client.send(shell, 0, &args);
    client.send(layer, 0, &[100u32.to_ne_bytes(), 100u32.to_ne_bytes()].concat());
    client.send(layer, 4, &1u32.to_ne_bytes());
    client.send(surface, 6, &[]);
    client.roundtrip(server).expect("layer surface");
    let buffer = client.buffer_of(100, 100);
    client.send(surface, 1, &[buffer.to_ne_bytes(), [0; 4], [0; 4]].concat());
    client.send(surface, 6, &[]);
    client.roundtrip(server).expect("picture");
    (surface, layer)
}

fn map_exclusive_layer(client: &mut Client, server: &mut Server) {
    map_layer(client, server, "test");
}

fn hit_surface(server: &Server) -> Option<smithay::reexports::wayland_server::protocol::wl_surface::WlSurface> {
    match server.forge.under((400.0, 300.0).into()) {
        crate::wm::Hit::Surface(s, _) => Some(s),
        _ => None,
    }
}

#[test]
fn only_the_shell_can_ask_and_nothing_goes_over_the_question() {
    use smithay::reexports::wayland_server::Resource;
    let mut server = Server::new();

    // Not the shell: closed (the layer surface's event 1), never shown.
    server.forge.permissions.shells = Vec::new();
    let mut other = server.client(false);
    let compositor = other.bind("wl_compositor");
    let shell = other.bind("zwlr_layer_shell_v1");
    let surface = other.id();
    other.send(compositor, 0, &surface.to_ne_bytes());
    let layer = other.id();
    let args: Vec<u8> = [layer, surface, 0, 3].iter().flat_map(|v| v.to_ne_bytes()).chain(string(crate::permissions::ASK)).collect();
    other.send(shell, 0, &args);
    other.roundtrip(&mut server).expect("still connected");
    assert!(other.has(layer, 1), "not told to close");
    assert!(server.forge.question().is_none());

    server.forge.permissions.shells = vec![std::fs::canonicalize(std::env::current_exe().unwrap()).unwrap()];
    let mut shell = server.client(false);
    map_layer(&mut shell, &mut server, crate::permissions::ASK);
    let question = server.forge.question().expect("the question").wl_surface().clone();
    let keyboard = server.forge.seat.get_keyboard().unwrap();
    let focused = |k: &smithay::input::keyboard::KeyboardHandle<Forge>| k.current_focus().and_then(|f| smithay::wayland::seat::WaylandFocus::wl_surface(&f).map(|s| s.id()));
    assert_eq!(focused(&keyboard), Some(question.id()));
    assert_eq!(hit_surface(&server), Some(question.clone()));

    // Another program's overlay, mapped later, asks for the keyboard too: it
    // gets neither the keyboard nor the pointer.
    let mut late = server.client(false);
    map_exclusive_layer(&mut late, &mut server);
    assert_eq!(focused(&keyboard), Some(question.id()), "the keyboard was taken");
    assert_eq!(hit_surface(&server), Some(question.clone()), "drawn over");

    // The lock is the one thing above it.
    server.forge.lock_screen();
    assert!(server.forge.question().is_none());
    assert!(keyboard.current_focus().is_none());
}

/// A real broker on a thread, in a folder of its own. This program is its
/// compositor and its shell.
struct Broker {
    dir: std::path::PathBuf,
    socket: std::path::PathBuf,
}

impl Broker {
    fn folder() -> Broker {
        let dir = std::env::temp_dir().join(format!("hc-ts-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let socket = dir.join("touchstone.sock");
        let _ = std::fs::remove_file(&socket);
        Broker { dir, socket }
    }

    fn start(&self) {
        use touchstone::{clock::SystemClock, engine::Engine, ipc::Role, log::Log, portal_store::NoPortalStore, server, store::Store};
        struct Nobody;
        impl touchstone::password::PasswordCheck for Nobody {
            fn check(&self, _: &[u8]) -> bool {
                false
            }
        }
        let me = std::env::current_exe().unwrap();
        let roles = server::Roles(vec![(me.clone(), Role::Gate), (me.clone(), Role::Prompter), (me, Role::Admin)]);
        let (dir, socket) = (self.dir.clone(), self.socket.clone());
        std::thread::spawn(move || {
            let engine = Engine::new(Store::open(&dir.join("permissions.json")), Log::open(&dir.join("activity.json"), 0), Box::new(SystemClock::default()), Box::new(NoPortalStore), Box::new(Nobody));
            server::Server::bind(&socket, roles, engine).expect("broker").run(None).expect("broker");
        });
    }
}

#[test]
fn a_capture_is_reported_stopped_on_request_and_a_late_broker_is_found() {
    use touchstone::{ipc, types::Permission};
    let mut server = Server::new();
    server.forge.permissions.shells = Vec::new();
    let broker = Broker::folder();
    // Nothing there: nothing waits, capturing works as ever.
    server.forge.start_permissions(broker.socket.clone());
    let mut client = server.client(false);
    let output = client.bind("wl_output");
    let manager = client.bind("zwlr_screencopy_manager_v1");
    let buffer = client.buffer_of(800, 600);
    let capture = |client: &mut Client, server: &mut Server| {
        let frame = client.id();
        client.send(manager, 0, &[frame.to_ne_bytes(), 0u32.to_ne_bytes(), output.to_ne_bytes()].concat());
        client.send(frame, 0, &buffer.to_ne_bytes());
        client.roundtrip(server).expect("capture");
        frame
    };
    let first = capture(&mut client, &mut server);
    assert!(!client.has(first, 3), "a capture failed without a broker");

    broker.start();
    let mut shell = loop {
        server.turn();
        if let Ok(c) = ipc::Client::connect(&broker.socket, "shell") {
            break c;
        }
    };
    shell.subscribe().unwrap();
    shell.stream().set_read_timeout(Some(Duration::from_millis(20))).unwrap();
    let wait_use = |server: &mut Server, shell: &mut ipc::Client, want: bool| {
        for _ in 0..300 {
            server.turn();
            if let Ok(ipc::Event::InUse(uses)) = shell.next_event() {
                if uses.iter().any(|u| u.permission == Permission::Screen) == want {
                    return uses;
                }
            }
        }
        panic!("the broker never heard");
    };
    // Found, and told what is already going on.
    let uses = wait_use(&mut server, &mut shell, true);
    let app = uses[0].app.clone();
    assert!(app.as_str().starts_with("local.program."), "{}", app.as_str());

    // The user says stop: this connection gets no more frames.
    shell.stream().set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let id = shell.send(ipc::Request::Stop { app, permission: Permission::Screen, close_app: false }).unwrap();
    for _ in 0..20 {
        server.turn();
    }
    shell.wait(id).expect("stopped");
    for _ in 0..20 {
        server.turn();
    }
    let after = capture(&mut client, &mut server);
    assert!(client.has(first, 3), "the waiting frame didn't fail");
    assert!(client.has(after, 3), "a new frame didn't fail");
}

#[test]
fn a_layer_that_appears_behind_the_lock_gets_no_keyboard() {
    let mut server = Server::new();
    let keyboard = server.forge.seat.get_keyboard().unwrap();

    // Unlocked it does, so the test would notice.
    let mut launcher = server.client(false);
    map_exclusive_layer(&mut launcher, &mut server);
    assert!(keyboard.current_focus().is_some());

    server.forge.lock_screen();
    assert!(keyboard.current_focus().is_none());
    let mut late = server.client(false);
    map_exclusive_layer(&mut late, &mut server);
    assert!(keyboard.current_focus().is_none());
}

/// A window with a picture: enough to be given the keyboard.
fn map_window(client: &mut Client, server: &mut Server) {
    let compositor = client.bind("wl_compositor");
    let wm = client.bind("xdg_wm_base");
    let surface = client.id();
    client.send(compositor, 0, &surface.to_ne_bytes());
    let xdg = client.id();
    client.send(wm, 2, &[xdg.to_ne_bytes(), surface.to_ne_bytes()].concat());
    let toplevel = client.id();
    client.send(xdg, 1, &toplevel.to_ne_bytes());
    client.send(surface, 6, &[]);
    client.roundtrip(server).expect("window");
    let buffer = client.buffer_of(100, 100);
    client.send(surface, 1, &[buffer.to_ne_bytes(), [0; 4], [0; 4]].concat());
    client.send(surface, 6, &[]);
    client.roundtrip(server).expect("picture");
}

/// The data device of a client, with a window: it hears `data_offer`
/// (event 0) when it is given the clipboard.
fn with_data_device(client: &mut Client, server: &mut Server) -> u32 {
    let seat = client.bind("wl_seat");
    let manager = client.bind("wl_data_device_manager");
    let device = client.id();
    client.send(manager, 1, &[device.to_ne_bytes(), seat.to_ne_bytes()].concat());
    map_window(client, server);
    client.roundtrip(server).expect("data device");
    device
}

#[test]
fn a_box_reads_the_clipboard_only_after_the_user_touches_its_window() {
    let mut server = Server::new();
    let (dh, seat) = (server.forge.display_handle.clone(), server.forge.seat.clone());
    smithay::wayland::selection::data_device::set_data_device_selection(&dh, &seat, vec!["text/plain".into()], ());

    let mut ours = server.client(false);
    let device = with_data_device(&mut ours, &mut server);
    assert!(ours.has(device, 0), "a program of the session got no clipboard: the test is wrong");

    let mut boxed = server.client(true);
    let device = with_data_device(&mut boxed, &mut server);
    assert!(server.forge.seat.get_keyboard().unwrap().current_focus().is_some());
    assert!(!boxed.has(device, 0), "offered on appearing");

    server.forge.test_key(30);
    boxed.roundtrip(&mut server).expect("key");
    assert!(boxed.has(device, 0), "not offered after a key");
}

/// A program that types (voice typing, wtype): returns its keyboard object.
fn virtual_keyboard(client: &mut Client, server: &mut Server) -> u32 {
    use smithay::input::keyboard::xkb;
    use std::{io::Seek, os::fd::{AsRawFd, FromRawFd}};
    let context = xkb::Context::new(xkb::CONTEXT_NO_FLAGS);
    let keymap = xkb::Keymap::new_from_names(&context, "", "", "us", "", None, xkb::KEYMAP_COMPILE_NO_FLAGS).expect("keymap");
    let text = keymap.get_as_string(xkb::KEYMAP_FORMAT_TEXT_V1);
    // SAFETY: a fresh memfd, owned from here.
    let mut file = unsafe { std::fs::File::from_raw_fd(libc::memfd_create(c"keymap".as_ptr(), 0)) };
    file.write_all(text.as_bytes()).unwrap();
    file.write_all(&[0]).unwrap();
    file.rewind().unwrap();
    let seat = client.bind("wl_seat");
    let manager = client.bind("zwp_virtual_keyboard_manager_v1");
    let keyboard = client.id();
    client.send(manager, 0, &[seat.to_ne_bytes(), keyboard.to_ne_bytes()].concat());
    client.send_file(keyboard, 0, &[1u32.to_ne_bytes(), (text.len() as u32 + 1).to_ne_bytes()].concat(), file.as_raw_fd());
    client.roundtrip(server).expect("virtual keyboard");
    keyboard
}

#[test]
fn typing_by_another_program_does_not_reach_the_question() {
    let mut server = Server::new();
    server.forge.permissions.shells = vec![std::fs::canonicalize(std::env::current_exe().unwrap()).unwrap()];
    let mut typist = server.client(false);
    let typing = virtual_keyboard(&mut typist, &mut server);
    let press = |typist: &mut Client, server: &mut Server, key: u32| {
        for state in [1u32, 0] {
            typist.send(typing, 1, &[0u32.to_ne_bytes(), key.to_ne_bytes(), state.to_ne_bytes()].concat());
        }
        typist.roundtrip(server).expect("typed");
    };

    // The control: it types into an ordinary window (wl_keyboard.key is 3).
    let mut window = server.client(false);
    let seat = window.bind("wl_seat");
    let heard = window.id();
    window.send(seat, 1, &heard.to_ne_bytes());
    map_window(&mut window, &mut server);
    press(&mut typist, &mut server, 30);
    window.roundtrip(&mut server).expect("window");
    assert!(window.has(heard, 3), "the virtual keyboard types nowhere: the test is wrong");

    let mut shell = server.client(false);
    let seat = shell.bind("wl_seat");
    let listening = shell.id();
    shell.send(seat, 1, &listening.to_ne_bytes());
    map_layer(&mut shell, &mut server, crate::permissions::ASK);
    press(&mut typist, &mut server, 57);
    shell.roundtrip(&mut server).expect("shell");
    assert!(shell.has(listening, 1), "the question never got the keyboard");
    assert!(!shell.has(listening, 3), "typed into the question");
    // A real key does reach it.
    server.forge.test_key(57);
    shell.roundtrip(&mut server).expect("shell");
    assert!(shell.has(listening, 3));
}

/// A buffer left from before a resize fails for its size, which the client
/// can mend, not for an unknown reason, which ends a share.
#[test]
fn a_buffer_of_the_old_size_is_refused_for_its_size() {
    let mut server = Server::new();
    let mut portal = server.connect(ClientState { exe: Some(crate::window_capture::PRODUCER.into()), ..Default::default() });
    let output = portal.bind("wl_output");
    let sources = portal.bind("ext_output_image_capture_source_manager_v1");
    let copies = portal.bind("ext_image_copy_capture_manager_v1");
    let pixels = portal.bind("wp_single_pixel_buffer_manager_v1");
    let [source, session, buffer, frame] = [portal.id(), portal.id(), portal.id(), portal.id()];
    let words = |w: &[u32]| w.iter().flat_map(|w| w.to_ne_bytes()).collect::<Vec<u8>>();
    portal.send(sources, 0, &words(&[source, output]));
    portal.send(copies, 0, &words(&[session, source, 0]));
    // One pixel: not the screen's size.
    portal.send(pixels, 1, &words(&[buffer, 0, 0, 0, 0]));
    portal.send(session, 0, &words(&[frame]));
    portal.send(frame, 1, &words(&[buffer]));
    portal.send(frame, 3, &[]);
    portal.roundtrip(&mut server).expect("capture");
    portal.events.clear();

    assert!(!server.forge.frame_fits(0, (800, 600).into()));
    portal.roundtrip(&mut server).expect("refused");
    // failed (4)
    assert!(portal.events.contains(&(frame, 4)), "{:?}", portal.events);
}

// --- Who may come to the front, hold every key, keep the screen awake --------

fn words(w: &[u32]) -> Vec<u8> {
    w.iter().flat_map(|w| w.to_ne_bytes()).collect()
}

/// A client with what a program with windows binds.
struct App {
    client: Client,
    compositor: u32,
    wm: u32,
    pixels: u32,
    seat: u32,
    keyboard: u32,
    viewporter: u32,
}

/// The wayland objects of one of its windows.
#[derive(Clone, Copy)]
struct Win {
    surface: u32,
    toplevel: u32,
}

impl App {
    fn new(server: &mut Server, data: ClientState) -> App {
        let mut client = server.connect(data);
        let compositor = client.bind("wl_compositor");
        let wm = client.bind("xdg_wm_base");
        let pixels = client.bind("wp_single_pixel_buffer_manager_v1");
        let seat = client.bind("wl_seat");
        let keyboard = client.id();
        client.send(seat, 1, &words(&[keyboard]));
        let viewporter = client.bind("wp_viewporter");
        client.roundtrip(server).expect("bound");
        App { client, compositor, wm, pixels, seat, keyboard, viewporter }
    }

    /// A program in a box that was started now.
    fn boxed(server: &mut Server) -> App {
        App::new(server, ClientState { sandboxed: true, since: Some(Instant::now()), ..Default::default() })
    }

    fn send(&mut self, object: u32, opcode: u16, args: &[u32]) {
        self.client.send(object, opcode, &words(args));
    }

    fn surface(&mut self) -> u32 {
        let surface = self.client.id();
        self.send(self.compositor, 0, &[surface]);
        surface
    }

    fn paint(&mut self, surface: u32) {
        let buffer = self.client.id();
        self.send(self.pixels, 1, &[buffer, 0, 0, 0, u32::MAX]);
        self.send(surface, 1, &[buffer, 0, 0]);
        self.send(surface, 6, &[]);
    }

    /// A window, shown.
    fn window(&mut self, server: &mut Server) -> Win {
        self.sized(server, 200, 150)
    }

    fn sized(&mut self, server: &mut Server, w: u32, h: u32) -> Win {
        let window = self.unshown(server);
        self.show(server, window, w, h);
        window
    }

    fn named(&mut self, server: &mut Server, app_id: &str) -> Win {
        let window = self.unshown_as(server, app_id);
        self.show(server, window, 200, 150);
        window
    }

    fn show(&mut self, server: &mut Server, window: Win, w: u32, h: u32) {
        // The one pixel, stretched.
        let viewport = self.client.id();
        self.send(self.viewporter, 1, &[viewport, window.surface]);
        self.send(viewport, 2, &[w, h]);
        self.paint(window.surface);
        self.client.roundtrip(server).expect("shown");
    }

    /// A window configured, its first picture still to come.
    fn unshown(&mut self, server: &mut Server) -> Win {
        self.unshown_as(server, "")
    }

    /// The same, saying its app id.
    fn unshown_as(&mut self, server: &mut Server, app_id: &str) -> Win {
        let surface = self.surface();
        let xdg = self.client.id();
        self.send(self.wm, 2, &[xdg, surface]);
        let toplevel = self.client.id();
        self.send(xdg, 1, &[toplevel]);
        if !app_id.is_empty() {
            self.client.send(toplevel, 3, &string(app_id));
        }
        self.send(surface, 6, &[]);
        self.client.roundtrip(server).expect("window");
        let serial = self.last(xdg, 0).expect("configure");
        self.send(xdg, 4, &[serial]);
        Win { surface, toplevel }
    }

    /// The first word of the last event of this kind.
    fn last(&self, object: u32, opcode: u32) -> Option<u32> {
        let m = self.client.messages.iter().rev().find(|m| word(m, 0) == object && word(m, 4) & 0xffff == opcode)?;
        Some(word(m, 8))
    }

    /// A token made from `serial`, and the object to use it with.
    fn token(&mut self, server: &mut Server, serial: Option<u32>) -> (u32, Vec<u8>) {
        let activation = self.client.bind("xdg_activation_v1");
        let token = self.client.id();
        self.send(activation, 1, &[token]);
        if let Some(serial) = serial {
            self.send(token, 0, &[serial, self.seat]);
        }
        self.send(token, 3, &[]);
        self.client.roundtrip(server).expect("token");
        let done = self.client.messages.iter().rev().find(|m| word(m, 0) == token).expect("done");
        (activation, string(std::str::from_utf8(&done[12..12 + word(done, 8) as usize - 1]).unwrap()))
    }

    /// Asks to bring `window` forward with a token.
    fn activate_with(&mut self, server: &mut Server, window: Win, (activation, mut args): (u32, Vec<u8>)) {
        args.extend(window.surface.to_ne_bytes());
        self.client.send(activation, 2, &args);
        self.client.roundtrip(server).expect("activate");
    }

    fn activate(&mut self, server: &mut Server, window: Win, serial: Option<u32>) {
        let token = self.token(server, serial);
        self.activate_with(server, window, token);
    }

    fn hold_every_key(&mut self, server: &mut Server, window: Win) {
        let manager = self.client.bind("zwp_keyboard_shortcuts_inhibit_manager_v1");
        let inhibitor = self.client.id();
        self.send(manager, 1, &[inhibitor, window.surface, self.seat]);
        self.client.roundtrip(server).expect("inhibitor");
    }

    fn keep_awake(&mut self, server: &mut Server, surface: u32) {
        let manager = self.client.bind("zwp_idle_inhibit_manager_v1");
        let inhibitor = self.client.id();
        self.send(manager, 1, &[inhibitor, surface]);
        self.client.roundtrip(server).expect("idle inhibitor");
    }
}

const A: u32 = 30;
const L: u32 = 38;
const SUPER: u32 = 125;

#[test]
fn a_window_fills_the_screen_it_names_and_covers_the_panel_there_alone() {
    let mut server = Server::new();
    let properties = PhysicalProperties { size: (0, 0).into(), subpixel: Subpixel::Unknown, make: "test".into(), model: "projector".into() };
    let second = Output::new("projector".into(), properties);
    second.change_current_state(Some(Mode { size: (1024, 768).into(), refresh: 60_000 }), None, None, Some((800, 0).into()));
    second.create_global::<Forge>(&server.forge.display_handle);
    server.forge.space.map_output(&second, (800, 0));
    let first = server._output.clone();

    let mut app = App::new(&mut server, ClientState::default());
    let slides = app.window(&mut server);
    let slides_window = server.forge.focused_window().expect("the slides");
    let before = server.forge.space.element_location(&slides_window);
    let named: Vec<_> = app.client.globals.iter().filter(|g| g.1 == "wl_output").cloned().collect();
    assert_eq!(named.len(), 2);
    let screens: Vec<u32> = named.iter().map(|g| app.client.bind_name(g.0, "wl_output", g.2.min(4))).collect();
    app.client.roundtrip(&mut server).expect("screens");

    let at = |server: &Server| server.forge.space.element_location(&slides_window).unwrap();
    app.send(slides.toplevel, 11, &[screens[1]]);
    app.client.roundtrip(&mut server).expect("fullscreen");
    assert!(win_data(&slides_window, |d| d.fullscreen));
    assert_eq!(at(&server), (800, 0).into());
    assert!(server.forge.fullscreen_on(&second) && !server.forge.fullscreen_on(&first));

    // The presenter goes on working on the first screen.
    app.window(&mut server);
    assert_ne!(server.forge.focused_window(), Some(slides_window.clone()));
    assert!(server.forge.fullscreen_on(&second) && !server.forge.fullscreen_on(&first));

    // The screens swapped, no screen named (it stays), and back to a window.
    app.send(slides.toplevel, 11, &[screens[0]]);
    app.client.roundtrip(&mut server).expect("swapped");
    assert_eq!(at(&server), (0, 0).into());
    assert!(server.forge.fullscreen_on(&first) && !server.forge.fullscreen_on(&second));
    app.send(slides.toplevel, 11, &[0]);
    app.client.roundtrip(&mut server).expect("again");
    assert_eq!(at(&server), (0, 0).into());
    app.send(slides.toplevel, 12, &[]);
    app.client.roundtrip(&mut server).expect("a window again");
    assert!(!win_data(&slides_window, |d| d.fullscreen));
    assert_eq!(server.forge.space.element_location(&slides_window), before);

    // The projector is unplugged in the middle of the show.
    app.send(slides.toplevel, 11, &[screens[1]]);
    app.client.roundtrip(&mut server).expect("on the projector");
    let asked = |w: &Window| w.toplevel().unwrap().with_pending_state(|s| s.size);
    assert_eq!((at(&server), asked(&slides_window)), ((800, 0).into(), Some((1024, 768).into())));
    server.forge.output_removed(&second);
    assert!(win_data(&slides_window, |d| d.fullscreen));
    assert_eq!((at(&server), asked(&slides_window)), ((0, 0).into(), Some((800, 600).into())));
    // Plugged in again: the show stays where it is until it asks.
    server.forge.space.map_output(&second, (800, 0));
    server.forge.output_added(&second);
    assert_eq!((at(&server), asked(&slides_window)), ((0, 0).into(), Some((800, 600).into())));
}

#[test]
fn a_maximised_window_is_maximised_again_after_fullscreen() {
    let mut server = Server::new();
    let mut app = App::new(&mut server, ClientState::default());
    let shown = app.window(&mut server);
    let window = server.forge.focused_window().expect("the window");
    let now = |server: &Server| (server.forge.space.element_location(&window), window.toplevel().unwrap().with_pending_state(|s| s.size));
    app.send(shown.toplevel, 9, &[]);
    app.client.roundtrip(&mut server).expect("maximised");
    let maximised = now(&server);
    assert!(maximised.1.is_some() && win_data(&window, |d| d.restore.is_some()));
    app.send(shown.toplevel, 11, &[0]);
    app.client.roundtrip(&mut server).expect("fullscreen");
    assert_eq!(now(&server), (Some((0, 0).into()), Some((800, 600).into())));
    app.send(shown.toplevel, 12, &[]);
    app.client.roundtrip(&mut server).expect("back");
    assert_eq!(now(&server), maximised);
    assert!(win_data(&window, |d| d.restore.is_some() && !d.fullscreen));
}

#[test]
fn a_box_cannot_put_its_window_before_what_the_user_types_into() {
    let mut server = Server::new();
    // Started before the user went on typing elsewhere.
    let mut boxed = App::boxed(&mut server);
    let mut editor = App::new(&mut server, ClientState::default());
    editor.window(&mut server);
    let typing = server.forge.focused_window().expect("the editor");
    server.forge.test_key(A);

    let window = boxed.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(typing.clone()), "a new window took the keyboard");
    assert_eq!(server.forge.top_window(), Some(typing.clone()), "a new window came in front");
    let other = server.forge.space.elements().find(|w| **w != typing).cloned().expect("mapped behind");
    assert!(win_data(&other, |d| d.attention));

    // No serial, a made-up one, filling the screen, maximising: none of it.
    boxed.activate(&mut server, window, None);
    assert_eq!(server.forge.focused_window(), Some(typing.clone()), "a token without a serial");
    boxed.activate(&mut server, window, Some(1));
    assert_eq!(server.forge.focused_window(), Some(typing.clone()), "a token with a made-up serial");
    boxed.send(window.toplevel, 11, &[0]);
    boxed.send(window.toplevel, 9, &[]);
    boxed.client.roundtrip(&mut server).expect("asked");
    assert_eq!(server.forge.focused_window(), Some(typing.clone()), "fullscreen or maximise");
    assert!(!win_data(&other, |d| d.fullscreen));

    // The user goes to it and types: its token from that key counts.
    server.forge.focus_window(&other);
    server.forge.test_key(A);
    boxed.client.roundtrip(&mut server).expect("key");
    let serial = boxed.last(boxed.keyboard, 3).expect("a key event");
    let token = boxed.token(&mut server, Some(serial));
    server.forge.focus_window(&typing);
    boxed.activate_with(&mut server, window, token);
    assert_eq!(server.forge.focused_window(), Some(other.clone()), "its own recent key");
}

#[test]
fn a_started_box_and_programs_outside_one_still_come_forward() {
    let mut server = Server::new();
    let mut editor = App::new(&mut server, ClientState::default());
    let first = editor.window(&mut server);
    let typing = server.forge.focused_window().expect("the editor");
    server.forge.test_key(A);

    // Started just now, nothing typed since.
    let mut boxed = App::boxed(&mut server);
    boxed.window(&mut server);
    assert_ne!(server.forge.focused_window(), Some(typing.clone()), "a window just started has no keyboard");
    // And a second window of the one in front.
    let started = server.forge.focused_window();
    boxed.window(&mut server);
    assert_ne!(server.forge.focused_window(), started);

    // Outside a box a launcher's token, without a serial, raises as ever.
    editor.activate(&mut server, first, None);
    assert_eq!(server.forge.focused_window(), Some(typing));
}

#[test]
fn the_lock_key_works_whoever_holds_the_keys() {
    for boxed in [false, true] {
        let mut server = Server::new();
        let mut app = if boxed { App::boxed(&mut server) } else { App::new(&mut server, ClientState::default()) };
        let window = app.window(&mut server);
        app.hold_every_key(&mut server, window);
        // A box holds them only full screen.
        assert_eq!(server.forge.shortcuts_inhibited(), !boxed);
        app.send(window.toplevel, 11, &[0]);
        app.client.roundtrip(&mut server).expect("fullscreen");
        assert!(server.forge.shortcuts_inhibited());
        server.forge.test_key(SUPER | forge_ipc::TEST_KEY_PRESS);
        server.forge.test_key(L | forge_ipc::TEST_KEY_PRESS);
        // Nothing more is typed: this compositor would ask PAM.
        assert!(server.forge.lock.is_locked(), "boxed: {boxed}");
    }
}

#[test]
fn only_what_is_seen_keeps_the_screen_awake() {
    let mut server = Server::new();
    let mut app = App::boxed(&mut server);
    let never_shown = app.surface();
    app.keep_awake(&mut server, never_shown);
    assert!(!server.forge.idle.inhibited, "a surface never shown");
    app.paint(never_shown);
    app.client.roundtrip(&mut server).expect("painted");
    assert!(!server.forge.idle.inhibited, "a picture in no window");

    let window = app.window(&mut server);
    app.keep_awake(&mut server, window.surface);
    assert!(server.forge.idle.inhibited, "a window on screen");
    let shown = server.forge.focused_window().expect("it");
    server.forge.minimize(&shown);
    assert!(!server.forge.idle.inhibited, "minimised");
    server.forge.activate(&shown);
    assert!(server.forge.idle.inhibited, "back");
    server.forge.move_to_workspace(&shown, 2);
    assert!(!server.forge.idle.inhibited, "on another workspace");
    server.forge.switch_workspace(2);
    assert!(server.forge.idle.inhibited, "its workspace");
    server.forge.lock_screen();
    assert!(!server.forge.idle.inhibited, "locked");
}

#[test]
fn an_inhibitor_goes_with_its_program() {
    let mut server = Server::new();
    let mut app = App::new(&mut server, ClientState::default());
    let window = app.window(&mut server);
    app.keep_awake(&mut server, window.surface);
    assert!(server.forge.idle.inhibited);
    drop(app);
    for _ in 0..20 {
        server.turn();
    }
    assert!(!server.forge.idle.inhibited);
}

/// Sent away, or minimised, before its first picture: it is placed when that
/// comes, and stays in the one list it is in.
#[test]
fn a_window_gone_before_its_first_picture_is_in_one_list() {
    for away in ["switched", "sent", "minimised"] {
        let mut server = Server::new();
        let mut app = App::new(&mut server, ClientState::default());
        let late = app.unshown(&mut server);
        let window = server.forge.all_windows().next().cloned().expect(away);
        match away {
            "switched" => server.forge.switch_workspace(2),
            "sent" => server.forge.move_to_workspace(&window, 2),
            _ => server.forge.minimize(&window),
        }
        app.paint(late.surface);
        app.client.roundtrip(&mut server).expect("first picture");
        assert_eq!(server.forge.all_windows().count(), 1, "{away}: listed twice");
        assert!(server.forge.space.elements().next().is_none(), "{away}: mapped here");
        assert_eq!(server.forge.focused_window(), None, "{away}: took the keyboard");
        // And it has its place for when it comes back.
        assert!(win_data(&window, |d| d.placed && d.ws_loc.or(d.parked).is_some()), "{away}");
    }
}

#[test]
fn a_box_keeps_the_screen_awake_only_with_a_window_that_can_be_seen() {
    for boxed in [true, false] {
        let mut server = Server::new();
        let mut app = if boxed { App::boxed(&mut server) } else { App::new(&mut server, ClientState::default()) };
        let speck = app.sized(&mut server, 1, 1);
        app.keep_awake(&mut server, speck.surface);
        assert_eq!(server.forge.idle.inhibited, !boxed, "a window of one pixel");

        let mut server = Server::new();
        let mut app = if boxed { App::boxed(&mut server) } else { App::new(&mut server, ClientState::default()) };
        let window = app.window(&mut server);
        app.keep_awake(&mut server, window.surface);
        assert!(server.forge.idle.inhibited);
        let mut editor = App::new(&mut server, ClientState::default());
        editor.sized(&mut server, 600, 450);
        assert_eq!(server.forge.idle.inhibited, !boxed, "a covered window");
    }
}

#[test]
fn a_window_held_back_asks_for_attention_until_it_has_the_keyboard() {
    let mut server = Server::new();
    let mut boxed = App::boxed(&mut server);
    let mut editor = App::new(&mut server, ClientState::default());
    editor.window(&mut server);
    server.forge.test_key(A);
    boxed.window(&mut server);
    let asking = |server: &Server| server.forge.comp_state().toplevels.iter().filter(|t| t.attention).count();
    assert_eq!(asking(&server), 1);
    let behind = server.forge.space.elements().find(|w| win_data(w, |d| d.attention)).cloned().expect("it");
    server.forge.focus_window(&behind);
    assert_eq!(asking(&server), 0);
}

/// A box's token is good only while the user has not gone on to something
/// else in another program: asked when it is used, not only when it is made.
#[test]
fn a_box_token_is_void_once_the_user_works_elsewhere() {
    for how in ["types", "scrolls or touches"] {
        let mut server = Server::new();
        let mut boxed = App::boxed(&mut server);
        let mut editor = App::new(&mut server, ClientState::default());
        let window = boxed.window(&mut server);
        let theirs = server.forge.focused_window().expect("the box");
        server.forge.test_key(A);
        boxed.client.roundtrip(&mut server).expect("key");
        let serial = boxed.last(boxed.keyboard, 3).expect("a key event");
        let token = boxed.token(&mut server, Some(serial));
        editor.window(&mut server);
        let typing = server.forge.focused_window().filter(|w| *w != theirs);
        let typing = typing.unwrap_or_else(|| {
            let other = server.forge.space.elements().find(|w| **w != theirs).cloned().expect("the editor");
            server.forge.focus_window(&other);
            other
        });
        std::thread::sleep(Duration::from_millis(2));
        if how == "types" {
            server.forge.test_key(A);
        } else {
            server.forge.note_input();
        }
        boxed.activate_with(&mut server, window, token);
        assert_eq!(server.forge.focused_window(), Some(typing), "the user {how} elsewhere");
    }
}

#[test]
fn a_see_through_window_of_a_box_does_not_keep_the_screen_awake() {
    for boxed in [true, false] {
        // One clear pixel stretched, and a clear shm picture with alpha.
        for shm in [false, true] {
            let mut server = Server::new();
            let mut app = if boxed { App::boxed(&mut server) } else { App::new(&mut server, ClientState::default()) };
            let window = app.unshown(&mut server);
            let buffer = if shm {
                app.client.buffer_in(0, 200, 150)
            } else {
                let buffer = app.client.id();
                app.send(app.pixels, 1, &[buffer, 0, 0, 0, 0]);
                let viewport = app.client.id();
                app.send(app.viewporter, 1, &[viewport, window.surface]);
                app.send(viewport, 2, &[200, 150]);
                buffer
            };
            app.send(window.surface, 1, &[buffer, 0, 0]);
            app.send(window.surface, 6, &[]);
            app.client.roundtrip(&mut server).expect("shown");
            app.keep_awake(&mut server, window.surface);
            assert_eq!(server.forge.idle.inhibited, !boxed, "shm: {shm}");
        }
    }
}

/// A video beside an editor keeps the screen awake; a sliver does not.
#[test]
fn a_box_needs_a_good_part_of_its_window_showing() {
    for (shown, counts) in [(1, false), (80, false), (250, true)] {
        let mut server = Server::new();
        let mut app = App::boxed(&mut server);
        let video = app.sized(&mut server, 400, 300);
        app.keep_awake(&mut server, video.surface);
        let video = server.forge.focused_window().expect("it");
        let mut editor = App::new(&mut server, ClientState::default());
        editor.sized(&mut server, 500, 500);
        let beside = server.forge.space.elements().find(|w| **w != video).cloned().expect("the editor");
        server.forge.space.map_element(video.clone(), (10, 100), false);
        server.forge.space.map_element(beside.clone(), (10 + shown, 50), false);
        server.forge.focus_window(&beside);
        server.forge.update_idle_inhibit();
        assert_eq!(server.forge.idle.inhibited, counts, "{shown} columns showing");
    }
}

#[test]
fn a_box_alone_holds_off_the_lock_only_so_long() {
    for boxed in [true, false] {
        let mut server = Server::new();
        let mut app = if boxed { App::boxed(&mut server) } else { App::new(&mut server, ClientState::default()) };
        let window = app.window(&mut server);
        app.keep_awake(&mut server, window.surface);
        assert!(server.forge.idle.inhibited);
        assert_eq!(server.forge.idle.box_hold, Duration::from_secs(4 * 3600));
        // As after that long with nobody there.
        server.forge.idle.box_hold = Duration::ZERO;
        server.forge.update_idle_inhibit();
        assert_eq!(server.forge.idle.inhibited, !boxed);
    }
}

#[test]
fn what_a_box_can_pile_up_is_bounded() {
    let mut server = Server::new();
    let mut app = App::boxed(&mut server);
    let window = app.window(&mut server);
    for _ in 0..50 {
        app.keep_awake(&mut server, window.surface);
    }
    for _ in 0..50 {
        let surface = app.surface();
        app.keep_awake(&mut server, surface);
    }
    assert_eq!(server.forge.protocols.inhibitors.len(), 8);
    for _ in 0..30 {
        app.token(&mut server, None);
    }
    assert_eq!(server.forge.protocols.activation.tokens().count(), 8);
    let mut made = 1;
    while made < 120 {
        let surface = app.surface();
        let xdg = app.client.id();
        app.send(app.wm, 2, &[xdg, surface]);
        let toplevel = app.client.id();
        app.send(xdg, 1, &[toplevel]);
        if app.client.roundtrip(&mut server).is_err() {
            break;
        }
        made += 1;
    }
    assert!((100..=101).contains(&made), "{made} windows");
}

/// A click or key in one program that opens another: the second comes forward,
/// with the release arrived before it or not.
#[test]
fn a_token_from_the_press_itself_raises_another_box() {
    for released in [false, true] {
        let mut server = Server::new();
        // Both started before the user's key, so neither is just started.
        let mut browser = App::boxed(&mut server);
        let mut chat = App::boxed(&mut server);
        chat.window(&mut server);
        server.forge.test_key(A | forge_ipc::TEST_KEY_PRESS);
        chat.client.roundtrip(&mut server).expect("key");
        let serial = chat.last(chat.keyboard, 3).expect("a key event");
        let (_, token) = chat.token(&mut server, Some(serial));
        if released {
            server.forge.test_key(A | forge_ipc::TEST_KEY_RELEASE);
        }
        let in_chat = server.forge.focused_window().expect("the chat");
        let page = browser.window(&mut server);
        assert_eq!(server.forge.focused_window(), Some(in_chat.clone()), "came up by itself");
        let activation = browser.client.bind("xdg_activation_v1");
        browser.activate_with(&mut server, page, (activation, token));
        assert_ne!(server.forge.focused_window(), Some(in_chat), "released: {released}");
    }
}

#[test]
fn the_limits_count_a_box_not_its_connections() {
    let mut server = Server::new();
    let since = Some(Instant::now());
    let connection = || ClientState { sandboxed: true, since, ..Default::default() };
    let mut one = App::new(&mut server, connection());
    let mut two = App::new(&mut server, connection());
    for app in [&mut one, &mut two] {
        for _ in 0..6 {
            let surface = app.surface();
            app.keep_awake(&mut server, surface);
            app.token(&mut server, None);
        }
    }
    assert_eq!(server.forge.protocols.inhibitors.len(), 8);
    assert_eq!(server.forge.protocols.activation.tokens().count(), 8);
    for _ in 0..100 {
        one.unshown(&mut server);
    }
    let surface = two.surface();
    let xdg = two.client.id();
    two.send(two.wm, 2, &[xdg, surface]);
    let toplevel = two.client.id();
    two.send(xdg, 1, &[toplevel]);
    assert!(two.client.roundtrip(&mut server).is_err(), "a second connection had windows of its own");
}

/// What the user types into the shell, or clicks there, is theirs as much as
/// what goes to a window: a box's token from before it is void.
#[test]
fn input_to_the_shell_voids_a_box_token_too() {
    for how in ["types", "clicks"] {
        let mut server = Server::new();
        let mut boxed = App::boxed(&mut server);
        let mut editor = App::new(&mut server, ClientState::default());
        let window = boxed.window(&mut server);
        server.forge.test_key(A | forge_ipc::TEST_KEY_PRESS);
        boxed.client.roundtrip(&mut server).expect("key");
        let serial = boxed.last(boxed.keyboard, 3).expect("a key event");
        let token = boxed.token(&mut server, Some(serial));
        server.forge.test_key(A | forge_ipc::TEST_KEY_RELEASE);
        editor.window(&mut server);
        let typing = server.forge.focused_window();
        let mut shell = server.client(false);
        let (_, layer) = map_layer(&mut shell, &mut server, "launcher");
        std::thread::sleep(Duration::from_millis(2));
        if how == "types" {
            server.forge.test_key(A);
        } else {
            server.forge.test_button(true, false);
            server.forge.test_button(false, false);
        }
        shell.send(layer, 7, &[]);
        shell.roundtrip(&mut server).expect("closed");
        assert_eq!(server.forge.focused_window(), typing, "back at the editor");
        boxed.activate_with(&mut server, window, token);
        assert_eq!(server.forge.focused_window(), typing, "after the user {how} in the shell");
    }
}

/// A program the user starts from the launcher or dock is made after that key
/// or click, and comes forward.
#[test]
fn what_is_started_from_the_shell_comes_forward() {
    let mut server = Server::new();
    let mut editor = App::new(&mut server, ClientState::default());
    editor.window(&mut server);
    let mut shell = server.client(false);
    let (_, layer) = map_layer(&mut shell, &mut server, "launcher");
    server.forge.test_key(A);
    std::thread::sleep(Duration::from_millis(2));
    let mut boxed = App::boxed(&mut server);
    // The launcher goes: the keyboard is back with a window.
    shell.send(layer, 7, &[]);
    shell.roundtrip(&mut server).expect("closed");
    let before = server.forge.focused_window();
    boxed.window(&mut server);
    assert_ne!(server.forge.focused_window(), before, "the app just started");
}

#[test]
fn a_nearly_clear_window_of_a_box_does_not_keep_the_screen_awake() {
    // Alpha per column of 16: faint all over, three eighths solid, five.
    for (solid, alpha, counts) in [(16, 100, false), (6, 255, false), (10, 128, true)] {
        let mut server = Server::new();
        let mut app = App::boxed(&mut server);
        let window = app.unshown(&mut server);
        let buffer = app.client.buffer_with(0, 320, 240, |x| if x / 20 < solid { alpha } else { 0 });
        app.send(window.surface, 1, &[buffer, 0, 0]);
        app.send(window.surface, 6, &[]);
        app.client.roundtrip(&mut server).expect("shown");
        app.keep_awake(&mut server, window.surface);
        assert_eq!(server.forge.idle.inhibited, counts, "{solid}/16 at {alpha}");
    }
}

/// A desktop with an editor in use and Focus asking about "Mail".
fn in_focus(shell: u32) -> (Server, App, Window) {
    let mut server = Server::new();
    let mut editor = App::new(&mut server, ClientState::default());
    editor.window(&mut server);
    let typing = server.forge.focused_window().expect("the editor");
    server.forge.set_focus_gate(shell, vec!["org.example.Mail".into()]).expect("gate");
    (server, editor, typing)
}

/// The window Focus last asked about.
fn asked(server: &Server) -> Window {
    server.forge.window_by_id(*server.forge.ipc.asks.last().expect("nothing was asked")).expect("its window")
}

fn id(window: &Window) -> u32 {
    win_data(window, |d| d.id)
}

fn run_for(server: &mut Server, time: Duration) {
    let end = Instant::now() + time;
    while Instant::now() < end {
        server.turn();
    }
}

#[test]
fn focus_holds_a_listed_app_s_new_window_until_the_answer() {
    let (mut server, _editor, typing) = in_focus(std::process::id());
    let mut mail = App::new(&mut server, ClientState::default());
    // Spelled as the dock might: the last part of the id.
    mail.named(&mut server, "mail");
    let first = asked(&server);
    assert!(server.forge.is_hidden(&first) && server.forge.space.element_location(&first).is_none(), "it is shown");
    assert_eq!(server.forge.focused_window(), Some(typing.clone()), "it has the keyboard");
    // Back: it stays where it is.
    server.forge.answer_focus(id(&first), None);
    server.forge.answer_focus(id(&first), Some(false));
    assert!(server.forge.is_hidden(&first));
    // And asked again when something wants it forward.
    server.forge.ipc.asks.clear();
    server.forge.activate(&first);
    assert_eq!(asked(&server), first);
    server.forge.answer_focus(id(&first), Some(true));
    assert_eq!(server.forge.focused_window(), Some(first.clone()), "open anyway");
    // Then it is as any window.
    server.forge.focus_window(&typing);
    server.forge.ipc.asks.clear();
    server.forge.activate(&first);
    assert!(server.forge.ipc.asks.is_empty() && server.forge.focused_window() == Some(first));
}

#[test]
fn focus_leaves_other_apps_alone() {
    let (mut server, _editor, typing) = in_focus(std::process::id());
    let mut other = App::new(&mut server, ClientState::default());
    other.named(&mut server, "org.example.Notes");
    assert_ne!(server.forge.focused_window(), Some(typing), "a window not listed has no keyboard");
    assert!(server.forge.ipc.asks.is_empty());
}

#[test]
fn focus_asks_before_an_open_window_comes_forward() {
    let mut server = Server::new();
    let mut mail = App::new(&mut server, ClientState::default());
    mail.named(&mut server, "org.example.Mail");
    let listed = server.forge.focused_window().expect("mail");
    let mut editor = App::new(&mut server, ClientState::default());
    editor.window(&mut server);
    let typing = server.forge.focused_window().expect("the editor");
    server.forge.set_focus_gate(std::process::id(), vec!["org.example.Mail".into()]).expect("gate");
    // Alt-Tab, the dock, the minimap and a program's token all come here.
    server.forge.activate(&listed);
    assert_eq!(server.forge.focused_window(), Some(typing.clone()), "it came forward unasked");
    assert_eq!(asked(&server), listed);
    // Focus ends: it may, and what asked is answered by itself.
    server.forge.set_focus_gate(std::process::id(), Vec::new()).expect("off");
    assert_eq!(server.forge.focused_window(), Some(listed));
}

#[test]
fn focus_never_swallows_a_window() {
    // A shell that says nothing.
    let (mut server, _editor, _) = in_focus(std::process::id());
    let mut mail = App::new(&mut server, ClientState::default());
    mail.named(&mut server, "org.example.Mail");
    let window = asked(&server);
    run_for(&mut server, crate::focus_gate::ANSWER + Duration::from_millis(100));
    assert!(!server.forge.is_hidden(&window), "still hidden without an answer");

    // One that is asking is waited for, until it ends.
    let mut shell = std::process::Command::new("sleep").arg("60").spawn().expect("a process");
    let (mut server, _editor, _) = in_focus(shell.id());
    let mut mail = App::new(&mut server, ClientState::default());
    mail.named(&mut server, "org.example.Mail");
    let window = asked(&server);
    server.forge.answer_focus(id(&window), None);
    run_for(&mut server, crate::focus_gate::ANSWER + Duration::from_millis(100));
    assert!(server.forge.is_hidden(&window), "shown while the question is up");
    shell.kill().and_then(|()| shell.wait()).expect("end it");
    run_for(&mut server, Duration::from_millis(50));
    assert!(!server.forge.is_hidden(&window), "hidden after the shell ended");
    assert!(!server.forge.gate_on());
}

#[test]
fn only_the_shell_may_speak_for_focus() {
    let mut server = Server::new();
    let gate = || Request::FocusGate { apps: vec!["mail".into()] };
    let answer = Request::FocusAnswer { window: 1, open: Some(true) };
    let me = Some(std::process::id());
    assert!(server.forge.ipc_request(gate(), me).is_err(), "any program closed the gate");
    assert!(server.forge.ipc_request(gate(), None).is_err());
    assert!(server.forge.ipc_request(answer.clone(), me).is_err(), "any program answered");
    assert!(!server.forge.gate_on());
    server.forge.permissions.shells.push(std::env::current_exe().expect("this program"));
    assert!(server.forge.ipc_request(gate(), me).is_ok() && server.forge.gate_on());
    assert!(server.forge.ipc_request(answer, me).is_ok());
}

/// The producer is anybody's to run: its capture goes unmarked only under
/// the portal the user just picked a share for.
#[test]
fn only_a_picked_share_s_producer_goes_unreported() {
    let mut server = Server::new();
    server.forge.permissions.producers.push(std::env::current_exe().expect("this program"));
    let client = |server: &mut Server| {
        let (ours, theirs) = UnixStream::pair().expect("socket pair");
        let client = server.forge.display_handle.insert_client(theirs, Arc::new(ClientState::default())).expect("client");
        (ours, client)
    };
    // Run by hand.
    let (_a, by_hand) = client(&mut server);
    assert!(server.forge.screen_captured(&by_hand));
    assert_eq!(server.forge.permissions.capturing(), 1);
    // For a share: these clients are this process, so its parent is the portal.
    server.forge.permissions.share_picked(std::os::unix::process::parent_id() as i32);
    let (_b, cast) = client(&mut server);
    assert!(server.forge.screen_captured(&cast) && server.forge.screen_captured(&cast));
    assert_eq!(server.forge.permissions.capturing(), 1);
    // Once: the next one is somebody else's.
    let (_c, next) = client(&mut server);
    assert!(server.forge.screen_captured(&next));
    assert_eq!(server.forge.permissions.capturing(), 2);
}

#[path = "x11_tests.rs"]
mod x11;
