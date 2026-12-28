//! What a client can see and do, checked over real Wayland connections to a
//! whole compositor (without screens drawn): sandboxed apps don't see the
//! privileged globals, and no client can get past the lock.

use std::{
    io::{ErrorKind, Read, Write},
    os::unix::net::UnixStream,
    sync::Arc,
    time::Duration,
};

use smithay::{
    output::{Mode, Output, PhysicalProperties, Subpixel},
    reexports::{calloop::EventLoop, wayland_server::Display},
};

use crate::state::{ClientState, Forge};

/// What a sandboxed app may use. A new global goes here or in `PRIVILEGED`.
const ORDINARY: &[&str] = &[
    "ext_idle_notifier_v1",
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
        self.connect(ClientState { sandboxed, ..Default::default() })
    }

    fn connect(&mut self, data: ClientState) -> Client {
        let (ours, theirs) = UnixStream::pair().expect("socket pair");
        self.forge.display_handle.insert_client(theirs, Arc::new(data)).expect("client");
        ours.set_nonblocking(true).expect("nonblocking");
        let mut client = Client { stream: ours, next: 2, registry: 0, globals: Vec::new(), buffer: Vec::new(), events: Vec::new() };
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
    let portal = server.connect(program(false, crate::window_capture::CAPTURE_PORTAL));
    for name in CAPTURE {
        assert!(portal.names().contains(name), "the portal doesn't see {name}");
    }
    // Some other program, one with the portal's file name, and a box.
    let others = [
        program(false, "/usr/bin/grim"),
        program(false, "/tmp/xdg-desktop-portal-wlr"),
        program(true, crate::window_capture::CAPTURE_PORTAL),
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

    /// An shm buffer.
    fn buffer_of(&mut self, width: u32, height: u32) -> u32 {
        use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
        let shm = self.bind("wl_shm");
        let size = width * height * 4;
        // SAFETY: a fresh memfd, owned from here.
        let file = unsafe { OwnedFd::from_raw_fd(libc::memfd_create(c"buffer".as_ptr(), 0)) };
        assert_eq!(unsafe { libc::ftruncate(file.as_raw_fd(), size.into()) }, 0);
        let pool = self.id();
        self.send_file(shm, 0, &[pool.to_ne_bytes(), size.to_ne_bytes()].concat(), file.as_raw_fd());
        let buffer = self.id();
        let args: Vec<u8> = [buffer, 0, width, height, width * 4, 1].iter().flat_map(|v| v.to_ne_bytes()).collect();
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
    let mut press = |typist: &mut Client, server: &mut Server, key: u32| {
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
