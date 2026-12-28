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
        let (ours, theirs) = UnixStream::pair().expect("socket pair");
        let data = ClientState { sandboxed, ..Default::default() };
        self.forge.display_handle.insert_client(theirs, Arc::new(data)).expect("client");
        ours.set_nonblocking(true).expect("nonblocking");
        let mut client = Client { stream: ours, next: 2, registry: 0, globals: Vec::new(), buffer: Vec::new() };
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

/// A layer that asks for the keyboard alone, as a launcher does.
fn map_exclusive_layer(client: &mut Client, server: &mut Server) {
    let compositor = client.bind("wl_compositor");
    let shell = client.bind("zwlr_layer_shell_v1");
    let surface = client.id();
    client.send(compositor, 0, &surface.to_ne_bytes());
    let layer = client.id();
    let mut args = Vec::new();
    for value in [layer, surface, 0, 3] {
        args.extend(value.to_ne_bytes());
    }
    args.extend(string("test"));
    client.send(shell, 0, &args);
    client.send(layer, 0, &[100u32.to_ne_bytes(), 100u32.to_ne_bytes()].concat());
    client.send(layer, 4, &1u32.to_ne_bytes());
    client.send(surface, 6, &[]);
    client.roundtrip(server).expect("layer surface");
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
