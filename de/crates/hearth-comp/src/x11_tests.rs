//! The rules for a box's X11 windows, with a real XWayland and X clients in
//! real boxes. `tests/rig_x11.sh` runs them, with an X server of their own;
//! the client is this same test program, started again.

use std::{
    collections::HashSet,
    io::{BufRead, BufReader, Read, Write},
    os::unix::{fs::PermissionsExt, net::UnixStream},
    path::{Path, PathBuf},
    process::{Child, ChildStdin, Command, Stdio},
    sync::mpsc::{Receiver, channel},
    time::{Duration, Instant},
};

use smithay::{
    desktop::Window,
    reexports::wayland_server::Resource,
    wayland::{seat::WaylandFocus, selection::{SelectionTarget, data_device::current_client_data_device_selection, primary_selection::current_client_primary_selection}},
    xwayland::{XwmHandler, xwm::XwmId},
};
use x11rb::{
    COPY_DEPTH_FROM_PARENT, COPY_FROM_PARENT,
    connection::Connection,
    protocol::xproto::{AtomEnum, ClientMessageEvent, ConfigureWindowAux, ConnectionExt, CreateWindowAux, EventMask, PropMode, StackMode, WindowClass},
    wrapper::ConnectionExt as _,
};

use super::{A, App, Server};
use crate::{
    state::{ClientState, win_data},
    xbox,
};

// --- The X client -------------------------------------------------------------------

/// Does what it is told on stdin until that closes; answers on stdout.
#[test]
#[ignore = "the X client of the tests below"]
fn x11_client_child() {
    if std::env::var_os("FORGE_X11_CHILD").is_none() {
        return;
    }
    let (conn, screen) = x11rb::connect(None).expect("X");
    let screen = conn.setup().roots[screen].clone();
    let atom = |name: &str| conn.intern_atom(false, name.as_bytes()).unwrap().reply().unwrap().atom;
    let to_root = |window: u32, name: &str, data: [u32; 5]| {
        let event = ClientMessageEvent::new(32, window, atom(name), data);
        conn.send_event(false, screen.root, EventMask::SUBSTRUCTURE_REDIRECT | EventMask::SUBSTRUCTURE_NOTIFY, event).unwrap();
    };
    let create = |or: bool, w: u16, h: u16| {
        let id = conn.generate_id().unwrap();
        let aux = CreateWindowAux::new().background_pixel(screen.white_pixel).override_redirect(u32::from(or));
        conn.create_window(COPY_DEPTH_FROM_PARENT, id, screen.root, 0, 0, w, h, 0, WindowClass::INPUT_OUTPUT, COPY_FROM_PARENT, &aux).unwrap();
        conn.change_property8(PropMode::REPLACE, id, AtomEnum::WM_CLASS, AtomEnum::STRING, b"probe\0Probe\0").unwrap();
        // What a program says about itself counts for nothing.
        conn.change_property32(PropMode::REPLACE, id, atom("_NET_WM_PID"), AtomEnum::CARDINAL, &[1]).unwrap();
        conn.map_window(id).unwrap();
        id
    };
    for line in std::io::stdin().lock().lines() {
        let line = line.unwrap();
        let mut words = line.split(' ');
        let what = words.next().unwrap();
        let n: Vec<u32> = words.map(|w| w.parse().unwrap()).collect();
        let state = |id, name: &str| to_root(id, "_NET_WM_STATE", [1, atom(name), 0, 1, 0]);
        let mut answer = 0;
        match what {
            // What the selection holds, as a number: 0 if it holds none.
            "paste" => answer = paste(&conn, n[0], if n[1] == 0 { "CLIPBOARD" } else { "PRIMARY" }),
            "map" => answer = create(false, 320, 240),
            // A window made and not shown, and showing one by its id.
            "hidden" => {
                let id = conn.generate_id().unwrap();
                conn.create_window(COPY_DEPTH_FROM_PARENT, id, screen.root, 0, 0, 320, 240, 0, WindowClass::INPUT_OUTPUT, COPY_FROM_PARENT, &CreateWindowAux::new().background_pixel(screen.white_pixel)).unwrap();
                answer = id;
            }
            "mapx" => {
                conn.map_window(n[0]).unwrap();
            }
            "many" => (0..n[0]).for_each(|_| answer = create(false, 64, 64)),
            "or" => answer = create(true, 300, 200),
            "raise" => {
                conn.configure_window(n[0], &ConfigureWindowAux::new().x(5).y(5).stack_mode(StackMode::ABOVE)).unwrap();
            }
            "activate" => to_root(n[0], "_NET_ACTIVE_WINDOW", [1, 0, 0, 0, 0]),
            "fullscreen" => state(n[0], "_NET_WM_STATE_FULLSCREEN"),
            // Both ways, or it is no maximising.
            "maximize" => to_root(n[0], "_NET_WM_STATE", [1, atom("_NET_WM_STATE_MAXIMIZED_VERT"), atom("_NET_WM_STATE_MAXIMIZED_HORZ"), 1, 0]),
            "iconify" => to_root(n[0], "WM_CHANGE_STATE", [3, 0, 0, 0, 0]),
            "deiconify" => to_root(n[0], "WM_CHANGE_STATE", [1, 0, 0, 0, 0]),
            "move" => to_root(n[0], "_NET_WM_MOVERESIZE", [0, 0, 8, 1, 1]),
            _ => panic!("{what}"),
        }
        conn.flush().unwrap();
        conn.get_input_focus().unwrap().reply().unwrap();
        println!("\nX11: {answer}");
    }
}

/// Asks for a selection as any X program pasting does.
fn paste(conn: &impl Connection, window: u32, selection: &str) -> u32 {
    let atom = |name: &str| conn.intern_atom(false, name.as_bytes()).unwrap().reply().unwrap().atom;
    let into = atom("FORGE_PASTE");
    conn.convert_selection(window, atom(selection), atom("UTF8_STRING"), into, x11rb::CURRENT_TIME).unwrap();
    conn.flush().unwrap();
    loop {
        if let x11rb::protocol::Event::SelectionNotify(n) = conn.wait_for_event().unwrap() {
            if n.property == x11rb::NONE {
                return 0;
            }
            let text = conn.get_property(false, window, into, AtomEnum::ANY, 0, 64).unwrap().reply().unwrap().value;
            return String::from_utf8(text).ok().and_then(|t| t.parse().ok()).unwrap_or(0);
        }
    }
}

/// Where a client is started.
#[derive(Clone, Copy, PartialEq)]
enum Where {
    /// As any program of the user's.
    Outside,
    /// In a box: its own pid namespace and `.flatpak-info`.
    Box(&'static str),
    /// A container that is no box.
    Container,
    /// In a box, from a user namespace that has put nothing over the file.
    Hiding(&'static str),
}

struct X {
    child: Child,
    to: ChildStdin,
    from: Receiver<u32>,
}

impl Drop for X {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn info_file(app: &str) -> PathBuf {
    let path = std::env::temp_dir().join(format!("info-{app}-{}", std::process::id()));
    std::fs::write(&path, format!("[Application]\nname={app}\n\n[Instance]\ninstance-id=i-{app}\n")).unwrap();
    path
}

/// `program` as it is started `at`.
fn placed(at: Where, program: &Path, display: u32) -> Command {
    let boxed = |info: Option<PathBuf>| {
        let mut c = Command::new("bwrap");
        c.args(["--unshare-user", "--unshare-pid", "--die-with-parent", "--tmpfs", "/"]);
        c.args(["--ro-bind", "/usr", "/usr", "--symlink", "usr/bin", "/bin", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib", "/lib64"]);
        c.args(["--ro-bind-try", "/etc/ld.so.cache", "/etc/ld.so.cache", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp"]);
        let dir = program.parent().unwrap();
        c.arg("--ro-bind").arg(dir).arg(dir);
        c.args(["--ro-bind", "/tmp/.X11-unix", "/tmp/.X11-unix"]);
        if let Some(info) = info {
            c.arg("--ro-bind").arg(info).arg("/.flatpak-info");
        }
        c.arg("--");
        c
    };
    let mut c = match at {
        Where::Outside => Command::new(program),
        Where::Container => {
            let mut c = boxed(None);
            c.arg(program);
            c
        }
        Where::Box(app) => {
            let mut c = boxed(Some(info_file(app)));
            c.arg(program);
            c
        }
        Where::Hiding(app) => {
            let mut c = boxed(Some(info_file(app)));
            // Its own mounts, the file emptied; and another pid namespace.
            c.args(["/usr/bin/unshare", "-Urmpf", "--mount-proc", "/bin/sh", "-c"]);
            c.arg("mount --bind /dev/null /.flatpak-info && test ! -s /.flatpak-info && exec \"$0\" \"$@\"").arg(program);
            c
        }
    };
    c.env("DISPLAY", format!(":{display}")).env_remove("XAUTHORITY").env("FORGE_X11_CHILD", "1");
    c
}

impl X {
    fn start(server: &mut Server, at: Where) -> X {
        let me = std::env::current_exe().unwrap();
        let mut child = placed(at, &me, server.forge.xdisplay.unwrap())
            .args(["--exact", "sandbox_tests::x11::x11_client_child", "--ignored", "--nocapture", "--test-threads=1"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .expect("X client");
        let to = child.stdin.take().unwrap();
        let out = BufReader::new(child.stdout.take().unwrap());
        let (send, from) = channel();
        std::thread::spawn(move || {
            for line in out.lines().map_while(Result::ok) {
                if let Some(answer) = line.strip_prefix("X11: ") {
                    let _ = send.send(answer.parse().unwrap());
                }
            }
        });
        X { child, to, from }
    }

    /// Has the client do something, and the compositor hear of it.
    fn ask(&mut self, server: &mut Server, what: &str) -> u32 {
        writeln!(self.to, "{what}").unwrap();
        let end = Instant::now() + Duration::from_secs(20);
        loop {
            server.turn();
            if let Ok(answer) = self.from.try_recv() {
                settle(server, 300);
                return answer;
            }
            assert!(Instant::now() < end, "no answer to {what}");
        }
    }

    /// A new window, once the compositor has it.
    fn window(&mut self, server: &mut Server) -> (u32, Window) {
        let id = self.ask(server, "map");
        (id, shown(server, id))
    }
}

fn settle(server: &mut Server, ms: u64) {
    let end = Instant::now() + Duration::from_millis(ms);
    while Instant::now() < end {
        server.turn();
    }
}

fn find(server: &Server, id: u32) -> Option<Window> {
    server.forge.all_windows().chain(server.forge.space.elements()).find(|w| w.x11_surface().is_some_and(|x| x.window_id() == id)).cloned()
}

fn shown(server: &mut Server, id: u32) -> Window {
    let end = Instant::now() + Duration::from_secs(10);
    loop {
        server.turn();
        if let Some(w) = find(server, id).filter(|w| w.wl_surface().is_some()) {
            settle(server, 300);
            return w;
        }
        assert!(Instant::now() < end, "window {id:#x} never came");
    }
}

fn server() -> Server {
    assert!(std::env::var_os("FORGE_X11_RIG").is_some(), "run tests/rig_x11.sh");
    let mut server = Server::new();
    server.forge.start_xwayland();
    // It starts for whoever connects first; this one says nothing and leaves.
    drop(connect(&server));
    let end = Instant::now() + Duration::from_secs(20);
    while server.forge.xwm.is_none() {
        server.turn();
        assert!(Instant::now() < end, "XWayland didn't start");
    }
    server
}

fn boxed_as(server: &Server, window: &Window) -> Option<String> {
    let id = win_data(window, |d| d.id);
    server.forge.comp_state().toplevels.into_iter().find(|t| t.id == id).expect("listed").boxed
}

fn xwm_of(window: &Window) -> XwmId {
    window.x11_surface().unwrap().xwm_id().unwrap()
}

/// An ordinary Wayland window the user is typing into.
fn editor(server: &mut Server) -> Window {
    let mut editor = App::new(server, ClientState::default());
    editor.window(server);
    let window = server.forge.focused_window().expect("the editor");
    server.forge.test_key(A);
    // Its connection stays for the test.
    std::mem::forget(editor);
    window
}

// --- The tests ----------------------------------------------------------------------

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_is_told_by_the_process_that_connected_and_nothing_it_says() {
    let mut server = server();
    for (at, expected) in [
        (Where::Outside, None),
        (Where::Container, None),
        (Where::Box("org.example.Boxed"), Some("org.example.Boxed")),
        (Where::Hiding("org.example.Hider"), Some("org.example.Hider")),
    ] {
        let mut x = X::start(&mut server, at);
        let (_, window) = x.window(&mut server);
        assert_eq!(boxed_as(&server, &window).as_deref(), expected);
    }
}

#[test]
fn a_process_that_cannot_be_looked_at_is_held_for_boxed() {
    assert_eq!(xbox::find(std::process::id()), xbox::Found::Host);
    assert_eq!(xbox::find(0), xbox::Found::Unknown);
    let mut gone = Command::new("true").spawn().unwrap();
    let pid = gone.id();
    gone.wait().unwrap();
    assert_eq!(xbox::find(pid), xbox::Found::Unknown);
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_s_x11_window_cannot_come_before_what_the_user_types_into() {
    let mut server = server();
    // Started before the user typed.
    let mut boxed = X::start(&mut server, Where::Box("org.example.Boxed"));
    boxed.ask(&mut server, "many 0");
    server.forge.boxes.get_mut().insert(("org.example.Boxed".into(), "i-org.example.Boxed".into()), Instant::now());
    let typing = editor(&mut server);

    let (id, window) = boxed.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(typing.clone()), "a new window took the keyboard");
    assert_eq!(server.forge.top_window(), Some(typing.clone()), "a new window came in front");
    assert!(win_data(&window, |d| d.attention));
    for ask in ["activate", "fullscreen", "maximize", "move", "raise"] {
        boxed.ask(&mut server, &format!("{ask} {id}"));
        assert_eq!(server.forge.focused_window(), Some(typing.clone()), "{ask}");
        assert_eq!(server.forge.top_window(), Some(typing.clone()), "{ask}");
    }
    assert!(!win_data(&window, |d| d.fullscreen || d.restore.is_some()));
    assert!(!server.forge.seat.get_pointer().unwrap().is_grabbed(), "it took the pointer to be moved");
    boxed.ask(&mut server, &format!("iconify {id}"));
    boxed.ask(&mut server, &format!("deiconify {id}"));
    assert_eq!(server.forge.focused_window(), Some(typing.clone()), "back from minimised");
    assert!(server.forge.minimized.contains(&window));

    // Outside a box it is as it was, once no box is on X11.
    drop(boxed);
    settle(&mut server, 300);
    let mut ordinary = X::start(&mut server, Where::Outside);
    let (_, window) = ordinary.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(window));
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_s_x11_window_waits_without_the_keyboard_on_an_empty_desktop_too() {
    let mut server = server();
    let mut boxed = X::start(&mut server, Where::Box("org.example.Boxed"));
    boxed.ask(&mut server, "many 0");
    server.forge.boxes.get_mut().insert(("org.example.Boxed".into(), "i-org.example.Boxed".into()), Instant::now());
    server.forge.note_input();
    let (_, window) = boxed.window(&mut server);
    assert_eq!(server.forge.focused_window(), None);
    assert!(win_data(&window, |d| d.attention));
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_just_started_comes_forward_and_may_then_fill_the_screen() {
    let mut server = server();
    let typing = editor(&mut server);
    let mut boxed = X::start(&mut server, Where::Box("org.example.Boxed"));
    let (id, window) = boxed.window(&mut server);
    assert_ne!(server.forge.focused_window(), Some(typing));
    assert_eq!(server.forge.focused_window(), Some(window.clone()));
    boxed.ask(&mut server, &format!("fullscreen {id}"));
    assert!(win_data(&window, |d| d.fullscreen));
    // Its second window too.
    let (_, second) = boxed.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(second));
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_s_menu_lies_over_others_only_while_the_box_is_in_front() {
    let mut server = server();
    let mut boxed = X::start(&mut server, Where::Box("org.example.Boxed"));
    let (_, own) = boxed.window(&mut server);
    let typing = editor(&mut server);
    let top = |server: &Server| server.forge.space.elements().last().cloned().unwrap();

    let id = boxed.ask(&mut server, "or");
    let menu = shown(&mut server, id);
    assert_eq!(top(&server), typing, "a box's menu over what the user types into");
    boxed.ask(&mut server, &format!("raise {id}"));
    assert_eq!(top(&server), typing, "moved, it came up");

    server.forge.focus_window(&own);
    let id = boxed.ask(&mut server, "or");
    assert_eq!(top(&server), shown(&mut server, id), "its own menu");
    let _ = menu;
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_s_x11_window_opens_the_clipboard_only_once_the_user_touches_it() {
    let mut server = server();
    let open = |server: &mut Server, w: &Window| server.forge.allow_selection_access(xwm_of(w), SelectionTarget::Clipboard);
    let mut boxed = X::start(&mut server, Where::Box("org.example.Boxed"));
    let (_, own) = boxed.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(own.clone()));
    assert!(!open(&mut server, &own), "by appearing");
    server.forge.test_key(A);
    assert!(open(&mut server, &own), "typed into");
    let mut ordinary = X::start(&mut server, Where::Outside);
    let (_, other) = ordinary.window(&mut server);
    // With a box on X11 the user goes to it: it isn't handed the keyboard.
    server.forge.focus_window(&other);
    assert!(open(&mut server, &other), "outside a box, as before");
    server.forge.focus_window(&own);
    assert!(!open(&mut server, &own), "the key was another time");
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_s_x11_window_holds_off_the_lock_no_longer_than_a_box_may() {
    let mut server = server();
    server.forge.idle.box_hold = Duration::ZERO;
    for (at, holds) in [(Where::Box("org.example.Boxed"), false), (Where::Outside, true)] {
        let mut x = X::start(&mut server, at);
        let (id, window) = x.window(&mut server);
        x.ask(&mut server, &format!("fullscreen {id}"));
        assert!(win_data(&window, |d| d.fullscreen));
        server.forge.update_idle_inhibit();
        assert_eq!(server.forge.idle.inhibited, holds);
    }
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_has_only_so_many_x11_windows() {
    let mut server = server();
    let mut boxed = X::start(&mut server, Where::Box("org.example.Boxed"));
    boxed.ask(&mut server, "many 110");
    settle(&mut server, 2000);
    assert_eq!(server.forge.all_windows().count(), crate::handlers::BOX_WINDOWS);
    let mut ordinary = X::start(&mut server, Where::Outside);
    ordinary.ask(&mut server, "many 110");
    settle(&mut server, 2000);
    assert_eq!(server.forge.all_windows().count(), crate::handlers::BOX_WINDOWS + 110);
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn focus_holds_an_x11_window_until_the_answer() {
    let mut server = server();
    let typing = editor(&mut server);
    let mut mail = X::start(&mut server, Where::Box("org.example.Mail"));
    server.forge.set_focus_gate(std::process::id(), vec!["org.example.Mail".into()]).expect("gate");
    let (_, window) = mail.window(&mut server);
    let id = win_data(&window, |d| d.id);
    assert_eq!(server.forge.ipc.asks.last(), Some(&id), "not asked about");
    assert!(server.forge.is_hidden(&window), "it is shown");
    assert_eq!(server.forge.focused_window(), Some(typing));
    server.forge.answer_focus(id, Some(true));
    settle(&mut server, 200);
    assert_eq!(server.forge.focused_window(), Some(window), "open anyway");
}

/// X doesn't say which client asked: with a box connected, even without a
/// window, nobody's window is brought under the user's typing.
#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_box_cannot_bring_a_host_window_under_the_typing() {
    for way in ["deiconify", "mapx", "fullscreen", "maximize", "move"] {
        let mut server = server();
        let mut host = X::start(&mut server, Where::Outside);
        let id = match way {
            "mapx" => host.ask(&mut server, "hidden"),
            _ => host.window(&mut server).0,
        };
        if way == "deiconify" {
            host.ask(&mut server, &format!("iconify {id}"));
        }
        let mut boxed = X::start(&mut server, Where::Box("org.example.Boxed"));
        boxed.ask(&mut server, "hidden");
        let typing = editor(&mut server);
        let top = server.forge.top_window();
        boxed.ask(&mut server, &format!("{way} {id}"));
        settle(&mut server, 500);
        assert_eq!(server.forge.focused_window(), Some(typing.clone()), "{way} moved the keyboard");
        assert_eq!(server.forge.top_window(), top, "{way} raised a window");
        let window = find(&server, id).expect("the host's window");
        assert!(win_data(&window, |d| d.attention && !d.fullscreen && d.restore.is_none()), "{way}");
    }
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn a_new_host_window_has_the_keyboard_unless_a_box_is_on_x11() {
    let mut server = server();
    let typing = editor(&mut server);
    let mut host = X::start(&mut server, Where::Outside);
    let (_, first) = host.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(first.clone()));

    let mut boxed = X::start(&mut server, Where::Box("org.example.Boxed"));
    boxed.ask(&mut server, "hidden");
    // The program the user is in still opens its own.
    let (_, dialog) = host.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(dialog));
    // Another one, with the user back in a Wayland window, waits.
    server.forge.focus_window(&typing);
    let mut other = X::start(&mut server, Where::Outside);
    let (_, late) = other.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(typing));
    assert!(win_data(&late, |d| d.attention));

    drop(boxed);
    settle(&mut server, 300);
    let (_, after) = other.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(after), "the box is gone");
}

// --- XWayland starts when it is first used ------------------------------------------

/// The XWayland processes this test has started and that still run.
fn xwaylands() -> HashSet<i32> {
    let me = std::process::id().to_string();
    std::fs::read_dir("/proc")
        .unwrap()
        .filter_map(|e| e.ok()?.file_name().to_str()?.parse().ok())
        .filter(|pid: &i32| {
            std::fs::read_to_string(format!("/proc/{pid}/stat")).is_ok_and(|s| {
                let Some((name, rest)) = s.rsplit_once(") ") else { return false };
                let mut rest = rest.split(' ');
                name.ends_with("(Xwayland") && rest.next() != Some("Z") && rest.next() == Some(me.as_str())
            })
        })
        .collect()
}

/// Those started since `before`.
fn started(before: &HashSet<i32>) -> Vec<i32> {
    xwaylands().difference(before).copied().collect()
}

fn lazy() -> Server {
    assert!(std::env::var_os("FORGE_X11_RIG").is_some(), "run tests/rig_x11.sh");
    let mut server = Server::new();
    server.forge.start_xwayland();
    server
}

fn files(display: u32) -> [PathBuf; 2] {
    [format!("/tmp/.X11-unix/X{display}").into(), format!("/tmp/.X{display}-lock").into()]
}

fn connect(server: &Server) -> UnixStream {
    UnixStream::connect(&files(server.forge.xdisplay.unwrap())[0]).expect("the display's socket")
}

fn wait_until(server: &mut Server, what: &str, mut done: impl FnMut(&mut Server) -> bool) {
    let end = Instant::now() + Duration::from_secs(20);
    while !done(server) {
        assert!(Instant::now() < end, "{what}");
        server.turn();
    }
}

/// How often the event loop wakes in a second with nothing to do.
fn wakes(server: &mut Server) -> u32 {
    let end = Instant::now() + Duration::from_secs(1);
    let mut n = 0;
    while Instant::now() < end {
        server.event_loop.dispatch(Some(Duration::from_millis(100)), &mut server.forge).expect("dispatch");
        server.forge.display_handle.flush_clients().expect("flush");
        n += 1;
    }
    n
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn lazy_no_xwayland_runs_until_the_first_program_which_has_the_keyboard() {
    let before = xwaylands();
    let mut server = lazy();
    settle(&mut server, 1500);
    assert!(server.forge.xdisplay.is_some(), "DISPLAY is not set at once");
    assert!(server.forge.xwm.is_none());
    assert_eq!(started(&before), [0i32; 0], "XWayland runs with nobody connected");

    let mut x = X::start(&mut server, Where::Outside);
    let (_, window) = x.window(&mut server);
    assert_eq!(server.forge.focused_window(), Some(window));
    assert_eq!(started(&before).len(), 1);
    // It stays when its last program leaves.
    drop(x);
    settle(&mut server, 1500);
    assert_eq!(started(&before).len(), 1);
    assert!(server.forge.xwm.is_some());
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn lazy_two_programs_at_the_same_moment_get_one_xwayland() {
    let before = xwaylands();
    let mut server = lazy();
    let mut first = X::start(&mut server, Where::Outside);
    let mut second = X::start(&mut server, Where::Outside);
    // Both waiting at the socket before the compositor looks.
    std::thread::sleep(Duration::from_millis(500));
    writeln!(first.to, "map").unwrap();
    writeln!(second.to, "map").unwrap();
    let mut ids = Vec::new();
    wait_until(&mut server, "both windows", |_| {
        ids.extend(first.from.try_recv());
        ids.extend(second.from.try_recv());
        ids.len() == 2
    });
    for id in ids {
        shown(&mut server, id);
    }
    assert_eq!(started(&before).len(), 1);
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn lazy_what_was_copied_before_pastes_into_the_first_x11_program() {
    let before = xwaylands();
    let mut server = lazy();
    let copy = |server: &Server, args: &[&str]| {
        Command::new("wl-copy")
            .args(["--foreground", "--type", "text/plain;charset=utf-8"])
            .args(args)
            .env("WAYLAND_DISPLAY", &server.forge.socket_name)
            .spawn()
            .expect("wl-copy")
    };
    let mut clipboard = copy(&server, &["12345"]);
    let mut primary = copy(&server, &["--primary", "67890"]);
    wait_until(&mut server, "copied", |s| {
        current_client_data_device_selection(&s.forge.seat).is_some() && current_client_primary_selection(&s.forge.seat).is_some()
    });
    assert_eq!(started(&before), [0i32; 0], "copying started it");

    let mut x = X::start(&mut server, Where::Outside);
    let (id, _) = x.window(&mut server);
    assert_eq!(x.ask(&mut server, &format!("paste {id} 0")), 12345);
    assert_eq!(x.ask(&mut server, &format!("paste {id} 1")), 67890);
    for c in [&mut clipboard, &mut primary] {
        let _ = c.kill();
        let _ = c.wait();
    }
}

/// With no Xwayland that works, a program is turned away rather than kept
/// waiting, the loop rests, and after three tries X11 is given up.
#[test]
#[ignore = "tests/rig_x11.sh"]
fn lazy_an_xwayland_that_cannot_start_neither_spins_nor_hangs() {
    let path = std::env::var_os("PATH").unwrap();
    let broken = std::env::temp_dir().join(format!("broken-{}", std::process::id()));
    std::fs::create_dir_all(&broken).unwrap();
    std::fs::write(broken.join("Xwayland"), "#!/bin/sh\nexit 1\n").unwrap();
    std::fs::set_permissions(broken.join("Xwayland"), std::fs::Permissions::from_mode(0o755)).unwrap();
    // Not there at all, and one that ends as it starts.
    for instead in [PathBuf::from("/nonexistent"), broken] {
        let mut server = lazy();
        let display = server.forge.xdisplay.unwrap();
        // SAFETY: the rig runs one test at a time.
        unsafe { std::env::set_var("PATH", &instead) };
        for tried in 1..=3 {
            let mut client = connect(&server);
            client.set_nonblocking(true).unwrap();
            wait_until(&mut server, "left waiting", |_| {
                !matches!(client.read(&mut [0; 1]), Err(e) if e.kind() == std::io::ErrorKind::WouldBlock)
            });
            settle(&mut server, 200);
            let n = wakes(&mut server);
            assert!(n < 30, "the loop woke {n} times in a second");
            assert_eq!(server.forge.xdisplay.is_some(), tried < 3, "after try {tried}");
        }
        assert!(files(display).iter().all(|f| !f.exists()));
        // SAFETY: as above.
        unsafe { std::env::set_var("PATH", &path) };
    }
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn lazy_after_xwayland_ends_its_windows_go_and_the_next_program_starts_another() {
    let before = xwaylands();
    let mut server = lazy();
    let display = server.forge.xdisplay.unwrap();
    let typing = editor(&mut server);
    for round in 0..2 {
        let mut x = X::start(&mut server, Where::Outside);
        let (_, window) = x.window(&mut server);
        // A surface of this server, not one of the last one's.
        assert!(window.wl_surface().is_some_and(|s| s.is_alive()), "round {round}");
        assert_eq!(server.forge.focused_window(), Some(window), "round {round}");
        let running = started(&before);
        assert_eq!(running.len(), 1);
        // SAFETY: a process this test started.
        unsafe { libc::kill(running[0], libc::SIGKILL) };
        wait_until(&mut server, "its end was not noticed", |s| s.forge.xwm.is_none());
        settle(&mut server, 500);
        assert!(server.forge.all_windows().chain(server.forge.space.elements()).all(|w| w.x11_surface().is_none()));
        assert_eq!(server.forge.focused_window(), Some(typing.clone()));
        assert_eq!(server.forge.xdisplay, Some(display));
        assert!(files(display).iter().all(|f| f.exists()), "the display's files went with it");
        assert!(started(&before).is_empty(), "started again with nobody there");
    }
}

#[test]
#[ignore = "tests/rig_x11.sh"]
fn lazy_the_lock_and_socket_go_with_hearth() {
    for used in [false, true] {
        let mut server = lazy();
        let display = server.forge.xdisplay.unwrap();
        if used {
            drop(connect(&server));
            wait_until(&mut server, "XWayland didn't start", |s| s.forge.xwm.is_some());
        }
        assert!(files(display).iter().all(|f| f.exists()));
        drop(server);
        assert!(files(display).iter().all(|f| !f.exists()), "left behind (used: {used})");
    }
}

/// A box that is the first to connect, before there is a server to ask, is
/// judged by its process like any other.
#[test]
#[ignore = "tests/rig_x11.sh"]
fn lazy_a_box_that_starts_xwayland_is_still_told_for_one() {
    for (at, app) in [(Where::Box("org.example.Boxed"), "org.example.Boxed"), (Where::Hiding("org.example.Hider"), "org.example.Hider")] {
        let before = xwaylands();
        let mut server = lazy();
        let mut x = X::start(&mut server, at);
        std::thread::sleep(Duration::from_millis(500));
        assert!(started(&before).is_empty());
        let (_, window) = x.window(&mut server);
        assert_eq!(boxed_as(&server, &window).as_deref(), Some(app));
    }
}
