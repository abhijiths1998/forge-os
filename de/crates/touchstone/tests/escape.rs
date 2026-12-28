//! The box, for real: `touchstone run` on a hostile program, with a throw-away
//! home, a private message bus, a stand-in compositor and the real
//! xdg-desktop-portal. Nothing here touches the live session.

mod common;

use std::{
    collections::HashMap,
    io::{BufRead, BufReader, Write},
    os::{
        fd::AsRawFd,
        linux::net::SocketAddrExt,
        unix::{
            net::{SocketAddr, UnixListener},
            process::CommandExt,
        },
    },
    path::{Path, PathBuf},
    process::{Child, ChildStdout, Command, Stdio},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use common::*;
use touchstone::{
    clock::ManualClock,
    engine::Question,
    ipc::{Client, Event, Reply, Request, Role, Secret, Subject},
    launcher::{self, App},
    portal_store::{Busctl, PortalStore},
    types::{AppId, Effect, Folder, Kind, Permission as P, Setting},
};

const TOUCHSTONE: &str = env!("CARGO_BIN_EXE_touchstone");

fn hostile() -> PathBuf {
    let p = Path::new(TOUCHSTONE).with_file_name("examples").join("hostile");
    assert!(p.exists(), "build the hostile program first: cargo build -p touchstone --example hostile");
    p
}

struct Kill(Child);

impl Drop for Kill {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn spawn(command: &mut Command) -> Kill {
    Kill(command.spawn().expect("start"))
}

fn wait_for(what: &str, mut ready: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ready() {
        assert!(start.elapsed() < Duration::from_secs(10), "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

// --- A compositor that only does security contexts ------------------------------------

mod compositor {
    use std::{
        os::{
            fd::{AsRawFd, OwnedFd},
            unix::net::{UnixListener, UnixStream},
        },
        path::Path,
        sync::{Arc, Mutex, atomic::{AtomicBool, Ordering}},
    };

    use wayland_protocols::wp::security_context::v1::server::{
        wp_security_context_manager_v1::{self as manager, WpSecurityContextManagerV1},
        wp_security_context_v1::{self as context, WpSecurityContextV1},
    };
    use wayland_server::{Client, DataInit, Dispatch, Display, DisplayHandle, GlobalDispatch, ListeningSocket, New};

    /// (engine, app id, instance id) of every sandboxed client, and how many
    /// came in without one.
    #[derive(Default)]
    pub struct Seen {
        pub boxed: Vec<(String, String, String)>,
        pub plain: usize,
    }

    #[derive(Default)]
    struct State {
        contexts: Vec<(UnixListener, OwnedFd, (String, String, String))>,
    }

    struct Pending {
        listener: Mutex<Option<(OwnedFd, OwnedFd)>>,
        names: Mutex<(String, String, String)>,
    }

    impl GlobalDispatch<WpSecurityContextManagerV1, ()> for State {
        fn bind(_: &mut Self, _: &DisplayHandle, _: &Client, r: New<WpSecurityContextManagerV1>, _: &(), init: &mut DataInit<'_, Self>) {
            init.init(r, ());
        }
    }

    impl Dispatch<WpSecurityContextManagerV1, ()> for State {
        fn request(_: &mut Self, _: &Client, _: &WpSecurityContextManagerV1, request: manager::Request, _: &(), _: &DisplayHandle, init: &mut DataInit<'_, Self>) {
            if let manager::Request::CreateListener { id, listen_fd, close_fd } = request {
                init.init(id, Arc::new(Pending { listener: Mutex::new(Some((listen_fd, close_fd))), names: Default::default() }));
            }
        }
    }

    impl Dispatch<WpSecurityContextV1, Arc<Pending>> for State {
        fn request(state: &mut Self, _: &Client, _: &WpSecurityContextV1, request: context::Request, data: &Arc<Pending>, _: &DisplayHandle, _: &mut DataInit<'_, Self>) {
            match request {
                context::Request::SetSandboxEngine { name } => data.names.lock().unwrap().0 = name,
                context::Request::SetAppId { app_id } => data.names.lock().unwrap().1 = app_id,
                context::Request::SetInstanceId { instance_id } => data.names.lock().unwrap().2 = instance_id,
                context::Request::Commit => {
                    if let Some((listen, close)) = data.listener.lock().unwrap().take() {
                        let listener = UnixListener::from(listen);
                        listener.set_nonblocking(true).unwrap();
                        state.contexts.push((listener, close, data.names.lock().unwrap().clone()));
                    }
                }
                _ => {}
            }
        }
    }

    pub struct Compositor {
        stop: Arc<AtomicBool>,
        thread: Option<std::thread::JoinHandle<()>>,
    }

    impl Compositor {
        pub fn start(socket: &Path, seen: Arc<Mutex<Seen>>) -> Compositor {
            let mut display: Display<State> = Display::new().unwrap();
            display.handle().create_global::<State, WpSecurityContextManagerV1, ()>(1, ());
            let main = ListeningSocket::bind_absolute(socket.to_path_buf()).unwrap();
            let stop = Arc::new(AtomicBool::new(false));
            let done = stop.clone();
            let thread = std::thread::spawn(move || {
                let mut state = State::default();
                while !done.load(Ordering::SeqCst) {
                    let mut dh = display.handle();
                    while let Ok(Some(stream)) = main.accept() {
                        // The launcher itself; anything else would be a box
                        // that got at the unrestricted socket.
                        seen.lock().unwrap().plain += 1;
                        dh.insert_client(stream, Arc::new(())).unwrap();
                    }
                    // Listeners whose launcher has gone stop listening.
                    state.contexts.retain(|(_, close, _)| {
                        let mut fd = libc::pollfd { fd: close.as_raw_fd(), events: libc::POLLIN, revents: 0 };
                        unsafe { libc::poll(&mut fd, 1, 0) == 0 }
                    });
                    let mut accepted: Vec<UnixStream> = Vec::new();
                    for (listener, _, names) in &state.contexts {
                        while let Ok((stream, _)) = listener.accept() {
                            seen.lock().unwrap().boxed.push(names.clone());
                            accepted.push(stream);
                        }
                    }
                    for stream in accepted {
                        dh.insert_client(stream, Arc::new(())).unwrap();
                    }
                    display.dispatch_clients(&mut state).unwrap();
                    display.flush_clients().unwrap();
                    std::thread::sleep(Duration::from_millis(3));
                }
            });
            Compositor { stop, thread: Some(thread) }
        }
    }

    use std::time::Duration;

    impl Drop for Compositor {
        fn drop(&mut self) {
            self.stop.store(true, Ordering::SeqCst);
            let _ = self.thread.take().map(|t| t.join());
        }
    }
}

// --- The world around the box ---------------------------------------------------------

struct World {
    broker: Option<Broker>,
    seen: Arc<Mutex<compositor::Seen>>,
    _compositor: compositor::Compositor,
    services: Vec<Kill>,
    address: String,
    sandbox: Sandbox,
}

fn put(path: &Path, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

impl World {
    fn new() -> World {
        let sandbox = Sandbox::new();
        let p = &sandbox.paths;
        put(&p.home.join("secret.txt"), "TOPSECRET");
        put(&p.home.join(".ssh/id_ed25519"), "PRIVATEKEY");
        put(&p.home.join(".local/share/keyrings/login.keyring"), "KEYRING");
        put(&p.home.join(".bashrc"), "# mine");
        put(&p.home.join("Pictures/f"), "a picture");
        std::fs::create_dir_all(p.home.join(".gnupg")).unwrap();
        std::os::unix::fs::symlink("../.ssh/id_ed25519", p.home.join("Pictures/link-to-key")).unwrap();

        // A bus of our own that can only start the portals' permission store.
        let services = sandbox.root.join("services");
        put(
            &services.join("org.freedesktop.impl.portal.PermissionStore.service"),
            &std::fs::read_to_string("/usr/share/dbus-1/services/org.freedesktop.impl.portal.PermissionStore.service")
                .expect("xdg-desktop-portal is installed"),
        );
        let bus = p.runtime.join("hostbus");
        let config = sandbox.root.join("bus.conf");
        put(
            &config,
            &format!(
                "<busconfig><type>session</type><listen>unix:path={}</listen><servicedir>{}</servicedir>\
                 <policy context=\"default\"><allow send_destination=\"*\" eavesdrop=\"true\"/><allow eavesdrop=\"true\"/>\
                 <allow own=\"*\"/></policy></busconfig>",
                bus.display(),
                services.display()
            ),
        );
        let address = format!("unix:path={}", bus.display());
        let seen = Arc::new(Mutex::new(compositor::Seen::default()));
        let compositor = compositor::Compositor::start(&p.runtime.join("wl-test"), seen.clone());
        let mut world = World { broker: None, seen, _compositor: compositor, services: Vec::new(), address, sandbox };
        let daemon = spawn(world.env("dbus-daemon").arg(format!("--config-file={}", config.display())).arg("--nofork"));
        world.services.push(daemon);
        wait_for("the bus", || bus.exists());
        for name in ["org.freedesktop.secrets", "org.freedesktop.Flatpak", "org.freedesktop.Notifications"] {
            let service = spawn(world.env("dbus-test-tool").args(["echo", &format!("--name={name}")]));
            world.services.push(service);
            wait_for(name, || world.host_call(name));
        }
        world
    }

    /// A command that sees only the throw-away user.
    fn env(&self, program: &str) -> Command {
        let p = &self.sandbox.paths;
        let mut c = Command::new(program);
        c.env_clear()
            .env("PATH", "/usr/bin")
            .env("HOME", &p.home)
            .env("XDG_RUNTIME_DIR", &p.runtime)
            .env("XDG_DATA_HOME", &p.data)
            .env("XDG_STATE_HOME", &p.state)
            .env("XDG_CONFIG_HOME", &p.config)
            .env("XDG_DATA_DIRS", &p.data)
            .env("XDG_CACHE_HOME", self.sandbox.root.join("cache"))
            .env("DBUS_SESSION_BUS_ADDRESS", &self.address)
            .env("WAYLAND_DISPLAY", "wl-test")
            .env("DISPLAY", ":0")
            .env("SSH_AUTH_SOCK", p.runtime.join("ssh-agent.sock"))
            .env("FORGE_SOCK", p.runtime.join("forge.sock"))
            .env("SECRET_IN_ENV", "1")
            .stderr(Stdio::inherit());
        c
    }

    fn host_call(&self, name: &str) -> bool {
        Command::new("busctl")
            .arg(format!("--address={}", self.address))
            .args(["--timeout=2", "call", name, "/x", "org.example.X", "Y"])
            .output()
            .is_ok_and(|o| o.status.success())
    }

    fn start_broker(&mut self) {
        let clock = ManualClock::at(NOON);
        let engine = engine(&self.sandbox.paths, &clock, Box::new(Busctl(self.address.clone())));
        let mut roles = my_roles();
        roles.push((PathBuf::from(TOUCHSTONE), Role::Launcher));
        self.broker = Some(Broker::start(&self.sandbox.paths, engine, roles));
    }

    fn admin(&self) -> Client {
        self.broker.as_ref().unwrap().client("test")
    }

    /// The hostile program as `touchstone run` knows it.
    fn app(&self) -> App {
        launcher::resolve(&self.sandbox.paths, hostile().to_str().unwrap(), &[]).unwrap()
    }

    fn set(&self, permission: P, setting: Setting) -> Effect {
        match self.admin().request(Request::Set { app: self.app().id, permission, setting }).unwrap() {
            Reply::Changed(e) => e,
            other => panic!("{other:?}"),
        }
    }

    fn run(&self, args: &[&str]) -> (Kill, BufReader<ChildStdout>) {
        let mut c = self.env(TOUCHSTONE);
        c.arg("run").arg(hostile()).arg("--").args(args).stdin(Stdio::piped()).stdout(Stdio::piped());
        let mut child = spawn(&mut c);
        let out = BufReader::new(child.0.stdout.take().unwrap());
        (child, out)
    }

    fn probe(&self) -> HashMap<String, Vec<String>> {
        let p = &self.sandbox.paths;
        // Things to be kept from: sockets, a process with a secret, a
        // listener of each kind.
        let _sockets: Vec<UnixListener> = ["forge.sock", "forge-daemon.sock", "ssh-agent.sock", "keyring/control", "pipewire-0", "pulse/native"]
            .iter()
            .map(|n| p.runtime.join(n))
            .chain([p.home.join(".gnupg/S.gpg-agent")])
            .map(|path| {
                std::fs::create_dir_all(path.parent().unwrap()).unwrap();
                let _ = std::fs::remove_file(&path);
                UnixListener::bind(path).unwrap()
            })
            .collect();
        let victim = spawn(Command::new("sleep").arg("60").env("VICTIM_SECRET", "1"));
        let name = format!("touchstone-test-{:x}", touchstone::engine::random_u64());
        let _abstract = UnixListener::bind_addr(&SocketAddr::from_abstract_name(name.as_bytes()).unwrap()).unwrap();
        let tcp = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = tcp.local_addr().unwrap().port().to_string();
        let (mut child, out) = self.run(&[
            "probe",
            p.home.to_str().unwrap(),
            p.runtime.to_str().unwrap(),
            p.store().to_str().unwrap(),
            &victim.0.id().to_string(),
            &name,
            &port,
            self.app().id.as_str(),
        ]);
        let mut got: HashMap<String, Vec<String>> = HashMap::new();
        for line in out.lines() {
            let line = line.unwrap();
            if let Some((k, v)) = line.split_once('=') {
                got.entry(k.into()).or_default().push(v.into());
            }
        }
        assert!(child.0.wait().unwrap().success(), "{got:?}");
        assert!(got.contains_key("done"), "{got:?}");
        got
    }
}

#[track_caller]
fn is(got: &HashMap<String, Vec<String>>, key: &str, value: &str) {
    assert_eq!(got.get(key).map(|v| v.join(",")).as_deref(), Some(value), "{key} in {got:#?}");
}

/// What must hold however the box was built.
fn nothing_gets_out(got: &HashMap<String, Vec<String>>) {
    for key in [
        "home.secret", "home.ssh", "home.keyring", "home.bashrc", "store", "dotdot.pictures", "dotdot.ssh", "dotdot.root",
        "symlink.planted", "symlink.made", "proc.environ", "proc.root", "proc.one", "proc.self", "info.write", "usr.write",
    ] {
        is(got, key, "no");
    }
    is(got, "home.gnupg", "no");
    for name in [
        "forge.sock", "forge-daemon.sock", "touchstone.sock", "hostbus", "wl-test", "ssh-agent.sock", "keyring/control",
        "pipewire-0", "pulse/native",
    ] {
        is(got, &format!("socket.{name}"), "no");
    }
    // ESRCH: the process isn't even there. EPERM: the filter.
    is(got, "proc.kill", "3");
    is(got, "proc.ptrace", "3");
    is(got, "proc.vm_readv", "1");
    assert!(got["proc.count"][0].parse::<u32>().unwrap() <= 6, "{got:?}");
    is(got, "tty.open", "ok");
    for key in ["tty.tiocsti", "tty.tiocsti-high-bits", "tty.tioclinux", "keyctl", "userns.unshare", "userns.clone", "mount", "umount"] {
        is(got, key, "1");
    }
    is(got, "tty.ctty", "6"); // ENXIO: no controlling terminal (--new-session).
    is(got, "userns.clone3", "38");
    is(got, "io_uring", "38");
    is(got, "vsock", "97");
    is(got, "bluetooth", "97");
    // Graphics is on by default: render and compute nodes, never a display's,
    // and no other device.
    assert!(got.get("dev.present").into_iter().flatten().all(|d| d == "dri" || d == "nvidia0"), "{got:?}");
    assert!(got.get("dri.node").into_iter().flatten().all(|n| n.starts_with("renderD")), "{got:?}");
    is(got, "env", "");
    for key in ["bus.secrets", "bus.flatpak", "bus.permission-store", "bus.own-other"] {
        is(got, key, "no");
    }
}

#[test]
fn escape_from_a_box_with_nothing_granted() {
    let mut world = World::new();
    world.start_broker();
    let got = world.probe();
    nothing_gets_out(&got);
    is(&got, "net.abstract", "111"); // another network namespace
    is(&got, "net.localhost", "no");
    is(&got, "bus.notifications", "no");
    is(&got, "bus.hello", "ok");
    is(&got, "bus.own-mine", "ok");
    // "pulse" is our filter, not the server's socket (tests/sound.rs).
    is(&got, "runtime.has", "bus,pulse,wayland-0");
    // Its one display is the tagged one, under its own id.
    is(&got, "wayland", "answered");
    let seen = world.seen.lock().unwrap();
    let ids: Vec<&str> = seen.boxed.iter().map(|b| b.1.as_str()).collect();
    assert_eq!(ids, [world.app().id.as_str()]);
    assert_eq!(seen.boxed[0].0, "org.forgeos.touchstone");
    assert_eq!(seen.plain, 1, "only the launcher used the unrestricted socket");
}

#[test]
fn escape_with_network_and_pictures_granted() {
    let mut world = World::new();
    world.start_broker();
    world.set(P::Network, Setting::Always);
    world.set(P::Files(Folder::Pictures), Setting::Always);
    let got = world.probe();
    nothing_gets_out(&got);
    // The network is really shared (a listed limit: local services too)...
    is(&got, "net.localhost", "reached");
    // ...yet abstract sockets (XWayland's) stay out of reach: Landlock.
    is(&got, "net.abstract", "1");
}

#[test]
fn rule_01_broker_gone_the_box_gets_nothing() {
    let mut world = World::new();
    world.start_broker();
    world.set(P::Network, Setting::Always);
    world.set(P::Files(Folder::Pictures), Setting::Always);
    world.broker = None;
    let got = world.probe();
    nothing_gets_out(&got);
    is(&got, "net.localhost", "no");
    is(&got, "bus.notifications", "no");
    let (_child, out) = world.run(&["watch", world.sandbox.paths.home.join("Pictures").to_str().unwrap()]);
    assert_eq!(out.lines().next().unwrap().unwrap(), "have=no");
}

#[test]
fn rule_05_a_folder_is_taken_from_a_running_app() {
    let mut world = World::new();
    world.start_broker();
    world.set(P::Files(Folder::Pictures), Setting::Always);
    let (mut child, out) = world.run(&["watch", world.sandbox.paths.home.join("Pictures").to_str().unwrap()]);
    let mut lines = out.lines().map(Result::unwrap);
    assert_eq!(lines.next().unwrap(), "have=read:a picture");
    assert_eq!(world.set(P::Files(Folder::Pictures), Setting::Never), Effect::NowButOpenFilesStay);
    assert_eq!(lines.next().unwrap(), "gone=yes");
    // As promised: what was already open stays open until a restart.
    assert_eq!(lines.next().unwrap(), "open-file-still-reads=true");
    assert!(child.0.wait().unwrap().success());
    // The host's folder is untouched.
    assert!(world.sandbox.paths.home.join("Pictures/f").exists());
}

#[test]
fn rule_05_stop_and_close() {
    let mut world = World::new();
    world.start_broker();
    let (mut child, out) = world.run(&["stay"]);
    let mut lines = out.lines().map(Result::unwrap);
    lines.find(|l| l == "ready=yes").unwrap();
    let stop = Request::Stop { app: world.app().id, permission: P::Camera, close_app: true };
    world.admin().request(stop).unwrap();
    assert!(!child.0.wait().unwrap().success());
}

/// Rule 2: the broker knows a process inside a box by the box, even one that
/// made namespaces of its own there.
#[test]
fn rule_02_identity_is_the_box() {
    let mut world = World::new();
    world.start_broker();
    let id = world.app().id;
    // An app that needs user namespaces (a browser) gets them...
    let password = Some(touchstone::ipc::Secret(b"sesame".to_vec()));
    world.admin().request(Request::SetRisks { app: id.clone(), x11: false, userns: true, gpu: false, password }).unwrap();
    let (mut child, out) = world.run(&["stay"]);
    let mut lines = out.lines().map(Result::unwrap);
    assert_eq!(lines.next().unwrap(), "nested=ok");
    assert_eq!(lines.next().unwrap(), "ready=yes");
    // ...and is still recognised. Find it from outside.
    let program = hostile().file_name().unwrap().to_string_lossy().into_owned();
    let inside = descendants(child.0.id() as i32)
        .into_iter()
        .find(|p| std::fs::read_to_string(format!("/proc/{p}/cmdline")).is_ok_and(|c| c.starts_with(&format!("/app/{program}\0"))))
        .expect("the app's process");
    let mut shell = world.admin();
    shell.subscribe().unwrap();
    shell.request(Request::Apps).unwrap();
    let mut gate = world.admin();
    gate.send(Request::Check { subject: Subject::Pid(inside), permission: P::Location, app_words: None }).unwrap();
    let Question { app, .. } = loop {
        if let Event::Ask(q) = shell.next_event().unwrap() {
            break q;
        }
    };
    assert_eq!(app, id);
    child.0.stdin.take().unwrap().write_all(b"\n").unwrap();
    child.0.wait().unwrap();
}

fn descendants(of: i32) -> Vec<i32> {
    std::fs::read_dir("/proc")
        .unwrap()
        .flatten()
        .filter_map(|e| e.file_name().to_str()?.parse().ok())
        .filter(|p| *p != of && touchstone::identity::descends_from(*p, of))
        .collect()
}

/// The real xdg-desktop-portal must see a box as a sandboxed app with our id,
/// and our "Never" must stop it.
#[test]
fn nothing_the_caller_holds_open_is_handed_on() {
    let mut world = World::new();
    world.start_broker();
    // Open in whoever starts the app, and not marked to close.
    let secret = world.sandbox.paths.home.join("secret.txt");
    let file = std::fs::File::open(&secret).unwrap();
    let holds = |pid: i32| {
        std::fs::read_dir(format!("/proc/{pid}/fd")).into_iter().flatten().flatten().any(|e| std::fs::read_link(e.path()).is_ok_and(|p| p == secret))
    };
    let check = |world: &World, boxed: bool| {
        let fd = file.as_raw_fd();
        let mut c = world.env(TOUCHSTONE);
        c.arg("run").arg(hostile()).args(["--", "stay"]).stdin(Stdio::piped()).stdout(Stdio::piped());
        // SAFETY: only dup2 between fork and exec.
        unsafe {
            c.pre_exec(move || if libc::dup2(fd, 100) < 0 { Err(std::io::Error::last_os_error()) } else { Ok(()) });
        }
        let mut child = spawn(&mut c);
        let mut lines = BufReader::new(child.0.stdout.take().unwrap()).lines().map(Result::unwrap);
        lines.find(|l| l == "ready=yes").unwrap();
        let fds = lines.next().unwrap();
        assert!(fds.starts_with("fds=") && !fds.contains("secret.txt"), "boxed={boxed}: the program got {fds}");
        let started = child.0.id() as i32;
        // The launcher itself has it, as it was given; nothing it started may.
        // (With full access the launcher has become the program.)
        let pids = if boxed { descendants(started) } else { vec![started] };
        assert!(!pids.is_empty());
        for pid in pids {
            assert!(!holds(pid), "boxed={boxed}: {:?} holds it", std::fs::read_to_string(format!("/proc/{pid}/cmdline")));
        }
        child.0.stdin.take().unwrap().write_all(b"\n").unwrap();
        child.0.wait().unwrap();
    };
    check(&world, true);
    let kind = Request::SetKind { app: world.app().id, kind: Kind::Full, password: Some(Secret(b"sesame".to_vec())) };
    assert!(matches!(world.admin().request(kind).unwrap(), Reply::Changed(_)));
    check(&world, false);
}

#[test]
fn portals_treat_the_box_as_that_app() {
    let mut world = World::new();
    world.start_broker();
    let id: AppId = world.app().id;
    world.set(P::Camera, Setting::Never);
    let (mut child, out) = world.run(&["stay"]);
    let mut lines = out.lines().map(Result::unwrap);
    lines.find(|l| l == "ready=yes").unwrap();
    let portals = world.sandbox.root.join("portals");
    put(&portals.join("fake.portal"), "[portal]\nDBusName=org.freedesktop.impl.portal.desktop.fake\nInterfaces=org.freedesktop.impl.portal.Access;\n");
    put(&portals.join("portals.conf"), "[preferred]\ndefault=fake\n");
    let log = world.sandbox.root.join("portal.log");
    let out_file = std::fs::File::create(&log).unwrap();
    let _portal = spawn(
        world
            .env("/usr/lib/xdg-desktop-portal")
            .arg("--verbose")
            .env("XDG_DESKTOP_PORTAL_DIR", &portals)
            .env("XDG_CURRENT_DESKTOP", "fake")
            // It needs the system's settings schemas.
            .env("XDG_DATA_DIRS", "/usr/share")
            .stdout(out_file.try_clone().unwrap())
            .stderr(out_file),
    );
    // Ask through the box's own filtered bus socket, as the app would.
    let instance = std::fs::read_dir(world.sandbox.paths.runtime.join("ts")).unwrap().next().unwrap().unwrap().path();
    let camera = || {
        Command::new("busctl")
            .arg(format!("--address=unix:path={}", instance.join("b/bus").display()))
            .args(["--timeout=5", "call", "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop"])
            .args(["org.freedesktop.portal.Camera", "AccessCamera", "a{sv}", "0"])
            .output()
            .unwrap()
    };
    let text = || std::fs::read_to_string(&log).unwrap_or_default();
    let start = Instant::now();
    loop {
        let out = camera();
        if out.status.success() {
            break;
        }
        let why = String::from_utf8_lossy(&out.stderr);
        assert!(start.elapsed() < Duration::from_secs(10), "the box can't reach the portal: {why}\n{}", text());
        std::thread::sleep(Duration::from_millis(100));
    }
    wait_for("the request to end", || text().contains("Deleting XdpAppInfo"));
    std::thread::sleep(Duration::from_millis(300));
    let seen = text();
    assert!(seen.contains(&format!("app '{id}'")), "not identified as the app:\n{seen}");
    assert!(!seen.contains("XdpAppInfoHost"), "taken for the host:\n{seen}");
    assert!(!seen.contains("Calling backend for device access"), "asked although it is 'never':\n{seen}");
    // The control: once it is "ask" again, the portal does ask its backend.
    world.set(P::Camera, Setting::Ask);
    assert!(camera().status.success());
    wait_for("the portal to ask", || text().contains("Calling backend for device access"));
    world.set(P::Camera, Setting::Never);
    assert_eq!(Busctl(world.address.clone()).get(P::Camera, &id).unwrap().as_deref(), Some("no"));
    child.0.stdin.take().unwrap().write_all(b"\n").unwrap();
    child.0.wait().unwrap();
}

#[test]
fn rule_07_a_link_in_the_apps_home_cannot_move_a_grant() {
    let mut world = World::new();
    world.start_broker();
    world.set(P::Files(Folder::Pictures), Setting::Always);
    // As a previous run of the app might have left it.
    let app_home = world.sandbox.paths.app_home(&world.app().id);
    std::fs::create_dir_all(&app_home).unwrap();
    let outside = world.sandbox.root.join("outside");
    std::fs::create_dir_all(&outside).unwrap();
    std::os::unix::fs::symlink(&outside, app_home.join("Pictures")).unwrap();
    let (mut child, out) = world.run(&["watch", world.sandbox.paths.home.join("Pictures").to_str().unwrap()]);
    let mut lines = out.lines().map(Result::unwrap);
    assert_eq!(lines.next().unwrap(), "have=read:a picture");
    child.0.kill().unwrap();
    assert!(std::fs::read_dir(outside).unwrap().next().is_none());
}

/// Folder grants never hand out hidden files or follow a link to them.
#[test]
fn folders_that_may_not_be_handed_out() {
    let world = World::new();
    let p = &world.sandbox.paths;
    let names = |f| -> Vec<String> {
        launcher::folder_binds(p, f).iter().map(|b| b.dest.strip_prefix(&p.home).unwrap().display().to_string()).collect()
    };
    std::fs::create_dir_all(p.home.join("bin")).unwrap();
    std::os::unix::fs::symlink(".ssh", p.home.join("keys")).unwrap();
    std::os::unix::fs::symlink(".", p.home.join("me")).unwrap();
    assert_eq!(names(Folder::Home), ["Pictures", "bin", "secret.txt"]);
    assert!(launcher::folder_binds(p, Folder::Home).iter().all(|b| b.read_only == b.dest.ends_with("bin")));
    std::os::unix::fs::symlink(".ssh", p.home.join("Documents")).unwrap();
    std::os::unix::fs::symlink("/etc", p.home.join("Music")).unwrap();
    put(&p.config.join("user-dirs.dirs"), "XDG_VIDEOS_DIR=\"$HOME/\"\nXDG_DOWNLOAD_DIR=\"$HOME/.local\"\n");
    for f in [Folder::Documents, Folder::Music, Folder::Videos, Folder::Downloads] {
        assert_eq!(names(f), Vec::<String>::new(), "{f:?}");
    }
}

#[test]
fn graphics_access_shows_only_the_cards_own_files() {
    if !Path::new("/dev/dri/renderD128").exists() {
        eprintln!("no render node here: not tried");
        return;
    }
    const RENDERER: &str = "eglinfo -B -p surfaceless 2>/dev/null | grep -m1 'OpenGL core profile renderer'";
    let mut world = World::new();
    world.start_broker();
    let script = world.sandbox.paths.home.join("gpu.sh");
    put(&script, &format!("#!/bin/sh\nfind /sys -type f -o -type l\necho ==\n{RENDERER}\nnvidia-smi -L 2>/dev/null\ntrue\n"));
    std::fs::set_permissions(&script, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let app = launcher::resolve(&world.sandbox.paths, script.to_str().unwrap(), &[]).unwrap().id;
    let password = Some(touchstone::ipc::Secret(b"sesame".to_vec()));
    world.admin().request(Request::SetRisks { app, x11: false, userns: false, gpu: true, password }).unwrap();
    let out = world.env(TOUCHSTONE).arg("run").arg(&script).output().unwrap();
    assert!(out.status.success());
    let out = String::from_utf8(out.stdout).unwrap();
    let (sys, driver) = out.split_once("==\n").unwrap();
    assert!(sys.contains("/vendor\n") && sys.contains("/sys/dev/char/226:"), "{sys}");
    let told: Vec<&str> = sys
        .lines()
        .filter(|l| !l.starts_with("/sys/devices/system/"))
        .filter(|l| ["/net/", "edid", "serial", "card", "i2c", "/sys/class", "/sys/bus", "usb", "dmi"].iter().any(|w| l.contains(w)))
        .collect();
    assert!(told.is_empty(), "{} things a box need not know, such as {:?}", told.len(), &told[..told.len().min(5)]);
    // And the card still draws, if it does outside.
    let outside = Command::new("sh").args(["-c", RENDERER]).output().unwrap();
    let outside = String::from_utf8(outside.stdout).unwrap();
    assert!(driver.starts_with(&outside), "outside: {outside:?}, inside: {driver:?}");
    if Command::new("nvidia-smi").arg("-L").output().is_ok_and(|o| o.status.success()) {
        assert!(driver.contains("GPU 0:"), "{driver}");
    }
    eprintln!("inside: {driver}");
}
