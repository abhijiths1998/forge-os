//! The portals, as a box reaches them: real boxes and bus proxies, the
//! installed xdg-desktop-portal on a private bus, a browser and a document
//! portal that only write down that they were asked.
//!
//! The notification test also needs `cargo build -p hearth-daemon` in the same
//! target folder, and runs the installed GTK backend on a broadway display of
//! its own.

mod common;

use std::{
    io::{BufRead, BufReader, Write},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

use common::*;
use forge_ipc::{Client as DaemonClient, Reply as DaemonReply, Request as DaemonRequest};
use touchstone::{
    clock::ManualClock,
    ipc::{Reply, Request, Role},
    launcher,
    portal_store::Busctl,
    types::{AppId, Permission, Setting},
};

const TOUCHSTONE: &str = env!("CARGO_BIN_EXE_touchstone");
const DESKTOP: &str = "org.freedesktop.portal.Desktop";
const AT: &str = "/org/freedesktop/portal/desktop";

struct Kill(Child);

impl Drop for Kill {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn wait_for(what: &str, mut ready: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ready() {
        assert!(start.elapsed() < Duration::from_secs(15), "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(30));
    }
}

fn put(path: &Path, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

fn program(path: &Path, text: &str) {
    put(path, text);
    std::fs::set_permissions(path, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
}

/// A throw-away user with a message bus and a broker.
struct World {
    broker: Broker,
    services: Vec<Kill>,
    address: String,
    sandbox: Sandbox,
}

/// A box that waits to be told to leave.
struct Boxed {
    child: Kill,
    out: BufReader<std::process::ChildStdout>,
    bus: String,
}

impl Boxed {
    fn leave(mut self) {
        self.child.0.stdin.take().unwrap().write_all(b"\n").unwrap();
        assert!(self.child.0.wait().unwrap().success());
    }
}

impl World {
    fn new() -> World {
        let sandbox = Sandbox::new();
        let p = &sandbox.paths;
        let services = sandbox.root.join("services");
        put(
            &services.join("org.freedesktop.impl.portal.PermissionStore.service"),
            &std::fs::read_to_string("/usr/share/dbus-1/services/org.freedesktop.impl.portal.PermissionStore.service")
                .expect("xdg-desktop-portal is installed"),
        );
        let bus = p.runtime.join("hostbus");
        let address = format!("unix:path={}", bus.display());
        let config = sandbox.root.join("bus.conf");
        put(
            &config,
            &format!(
                "<busconfig><type>session</type><listen>{address}</listen><servicedir>{}</servicedir>\
                 <policy context=\"default\"><allow send_destination=\"*\" eavesdrop=\"true\"/><allow eavesdrop=\"true\"/>\
                 <allow own=\"*\"/></policy></busconfig>",
                services.display()
            ),
        );
        let clock = ManualClock::at(NOON);
        let engine = engine(p, &clock, Box::new(Busctl(address.clone())));
        let mut roles = my_roles();
        roles.push((PathBuf::from(TOUCHSTONE), Role::Launcher));
        let broker = Broker::start(p, engine, roles);
        let mut world = World { broker, services: Vec::new(), address, sandbox };
        let daemon = world.spawn(world.env("dbus-daemon").arg(format!("--config-file={}", config.display())).arg("--nofork"));
        world.services.push(daemon);
        wait_for("the bus", || bus.exists());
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
            .env("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/nonexistent")
            .stderr(Stdio::inherit());
        c
    }

    fn spawn(&self, command: &mut Command) -> Kill {
        Kill(command.spawn().unwrap())
    }

    /// The id `script`, put in the user's home, runs under.
    fn script(&self, name: &str, text: &str) -> (PathBuf, AppId) {
        let path = self.sandbox.paths.home.join(name);
        program(&path, text);
        let id = launcher::resolve(&self.sandbox.paths, path.to_str().unwrap(), &[]).unwrap().id;
        (path, id)
    }

    fn set(&self, app: &AppId, permission: Permission, setting: Setting) {
        let request = Request::Set { app: app.clone(), permission, setting };
        assert!(matches!(self.broker.client("test").request(request).unwrap(), Reply::Changed(_)));
    }

    /// Starts a box of `script`, which says "ready" and reads a line.
    fn start(&self, script: &Path) -> Boxed {
        let boxes = self.sandbox.paths.runtime.join("ts");
        let before: Vec<PathBuf> = std::fs::read_dir(&boxes).into_iter().flatten().map(|e| e.unwrap().path()).collect();
        let mut c = self.env(TOUCHSTONE);
        c.arg("run").arg(script).stdin(Stdio::piped()).stdout(Stdio::piped());
        let mut child = self.spawn(&mut c);
        let mut out = BufReader::new(child.0.stdout.take().unwrap());
        let mut line = String::new();
        while line != "ready\n" {
            line.clear();
            assert!(out.read_line(&mut line).unwrap() > 0, "the box ended");
        }
        let new = std::fs::read_dir(boxes).unwrap().map(|e| e.unwrap().path()).find(|p| !before.contains(p)).unwrap();
        Boxed { child, out, bus: format!("unix:path={}", new.join("b/bus").display()) }
    }

    /// The installed portal frontend, with `portals` as its only backends.
    fn frontend(&mut self, backend: &str, interfaces: &str) {
        let portals = self.sandbox.root.join("portals");
        put(
            &portals.join(format!("{backend}.portal")),
            &format!("[portal]\nDBusName=org.freedesktop.impl.portal.desktop.{backend}\nInterfaces={interfaces}\n"),
        );
        put(&portals.join("portals.conf"), &format!("[preferred]\ndefault={backend}\n"));
        let log = std::fs::File::create(self.sandbox.root.join("portal.log")).unwrap();
        let data = format!("{}:/usr/share", self.sandbox.paths.data.display());
        let mut c = self.env("/usr/lib/xdg-desktop-portal");
        c.env("XDG_DESKTOP_PORTAL_DIR", &portals)
            .env("XDG_CURRENT_DESKTOP", "test")
            .env("XDG_DATA_DIRS", data)
            .stdout(log.try_clone().unwrap())
            .stderr(log);
        let frontend = self.spawn(&mut c);
        self.services.push(frontend);
        wait_for("the portal", || call(&self.address, DESKTOP, AT, "org.freedesktop.DBus.Peer", "Ping", &[]).is_ok());
    }
}

/// A call over the bus at `address`; the error as busctl words it.
fn call(address: &str, to: &str, path: &str, interface: &str, method: &str, args: &[&str]) -> Result<String, String> {
    let out = Command::new("busctl")
        .arg(format!("--address={address}"))
        .args(["--timeout=10", "call", "--", to, path, interface, method])
        .args(args)
        .output()
        .unwrap();
    let text = |b: &[u8]| String::from_utf8_lossy(b).into_owned();
    if out.status.success() { Ok(text(&out.stdout)) } else { Err(text(&out.stderr)) }
}

/// Whether the proxy stopped it (anything else got through to the bus).
fn denied(address: &str, to: &str, path: &str, member: &str) -> bool {
    let (interface, method) = member.rsplit_once('.').unwrap();
    call(address, to, path, interface, method, &[]).is_err_and(|e| e.contains("Access denied"))
}

const WAIT: &str = "#!/bin/sh\necho ready\nread line\n";

#[test]
fn a_box_calls_only_the_portal_interfaces_its_grants_cover() {
    let mut world = World::new();
    let (script, id) = world.script("app.sh", WAIT);
    let p = world.sandbox.paths.clone();
    // A browser that writes down what it is sent.
    let opened = world.sandbox.root.join("opened");
    let browser = world.sandbox.root.join("browser.sh");
    program(&browser, &format!("#!/bin/sh\necho \"$1\" >> {}\n", opened.display()));
    put(
        &p.data.join("applications/browser.desktop"),
        &format!("[Desktop Entry]\nType=Application\nName=Browser\nExec={} %u\nMimeType=x-scheme-handler/http;\n", browser.display()),
    );
    put(&p.config.join("mimeapps.list"), "[Default Applications]\nx-scheme-handler/http=browser.desktop\n");
    world.frontend("fake", "org.freedesktop.impl.portal.Access;org.freedesktop.impl.portal.FileChooser;org.freedesktop.impl.portal.Settings;org.freedesktop.impl.portal.AppChooser;");
    let open = |bus: &str, what: &str| {
        let address = format!("http://example.invalid/?{what}");
        call(bus, DESKTOP, AT, "org.freedesktop.portal.OpenURI", "OpenURI", &["ssa{sv}", "", &address, "0"])
    };
    let seen = || std::fs::read_to_string(&opened).unwrap_or_default();

    const ALWAYS: [&str; 7] = ["FileChooser.OpenFile", "Settings.ReadAll", "Camera.AccessCamera", "Screenshot.Screenshot", "ScreenCast.CreateSession", "MemoryMonitor.X", "PowerProfileMonitor.X"];
    const NETWORK: [&str; 6] = ["OpenURI.OpenURI", "OpenURI.OpenFile", "OpenURI.OpenDirectory", "OpenURI.SchemeSupported", "NetworkMonitor.CanReach", "ProxyResolver.Lookup"];
    const NOTIFY: [&str; 2] = ["Notification.AddNotification", "Notification.RemoveNotification"];
    const NEVER: [&str; 17] = [
        "Account.GetUserInformation", "Background.RequestBackground", "Clipboard.RequestClipboard", "DynamicLauncher.Install",
        "Email.ComposeEmail", "GameMode.RegisterGame", "GlobalShortcuts.CreateSession", "Inhibit.Inhibit",
        "InputCapture.CreateSession", "Location.CreateSession", "Print.Print", "Realtime.MakeThreadRealtimeWithPID",
        "RemoteDesktop.CreateSession", "Secret.RetrieveSecret", "Trash.TrashFile", "Usb.CreateSession", "Wallpaper.SetWallpaperURI",
    ];
    let check = |bus: &str, members: &[&str], allowed: bool| {
        for member in members {
            let member = format!("org.freedesktop.portal.{member}");
            assert_eq!(denied(bus, DESKTOP, AT, &member), !allowed, "{member}");
        }
    };

    // Installed apps have the network by default; this one is told no.
    world.set(&id, Permission::Network, Setting::Never);
    let app = world.start(&script);
    assert!(open(&app.bus, "secret=1").is_err_and(|e| e.contains("Access denied")));
    check(&app.bus, &ALWAYS, true);
    check(&app.bus, &NETWORK, false);
    check(&app.bus, &NOTIFY, false);
    check(&app.bus, &NEVER, false);
    // Not by the server's own name either, nor without naming the interface.
    let owner = call(&app.bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetNameOwner", &["s", DESKTOP]).unwrap();
    let owner = owner.split('"').nth(1).unwrap().to_string();
    assert!(denied(&app.bus, &owner, AT, "org.freedesktop.portal.OpenURI.OpenURI"));
    assert!(!denied(&app.bus, &owner, AT, "org.freedesktop.portal.Settings.ReadAll"));
    let raw = Command::new("dbus-send")
        .args([&format!("--bus={}", app.bus), "--print-reply", &format!("--dest={DESKTOP}"), AT, "org.freedesktop.portal.OpenURI"])
        .output()
        .unwrap();
    assert!(!raw.status.success());
    // What a box needs for its requests and sessions.
    let request = format!("{AT}/request/1_9/t");
    assert!(!denied(&app.bus, DESKTOP, &request, "org.freedesktop.portal.Request.Close"));
    assert!(!denied(&app.bus, DESKTOP, &request, "org.freedesktop.portal.Session.Close"));
    call(&app.bus, DESKTOP, AT, "org.freedesktop.DBus.Properties", "Get", &["ss", "org.freedesktop.portal.FileChooser", "version"]).unwrap();
    call(&app.bus, DESKTOP, AT, "org.freedesktop.portal.Settings", "ReadAll", &["as", "0"]).unwrap();
    for member in ["org.freedesktop.impl.portal.PermissionStore.SetPermission", "org.freedesktop.host.portal.Registry.Register"] {
        assert!(denied(&app.bus, DESKTOP, AT, member), "{member}");
    }
    std::thread::sleep(Duration::from_millis(500));
    assert_eq!(seen(), "", "the browser was started for a box without the network");
    app.leave();

    // With the network, the same call opens it: the browser here does work.
    world.set(&id, Permission::Network, Setting::Always);
    world.set(&id, Permission::Notifications, Setting::Always);
    let app = world.start(&script);
    check(&app.bus, &NEVER, false);
    check(&app.bus, &NOTIFY, true);
    check(&app.bus, &["NetworkMonitor.GetAvailable"], true);
    open(&app.bus, "secret=2").unwrap();
    wait_for("the browser", || seen().contains("secret=2"));
    assert!(!seen().contains("secret=1"));
    // Taken back while it runs, it holds until the box is closed, like the
    // network itself.
    world.set(&id, Permission::Network, Setting::Never);
    open(&app.bus, "secret=3").unwrap();
    app.leave();
    let app = world.start(&script);
    assert!(open(&app.bus, "secret=4").is_err_and(|e| e.contains("Access denied")));
    app.leave();
}

#[test]
fn the_document_portal_is_started_before_the_box_is_built() {
    let world = World::new();
    let (script, id) = world.script("docs.sh", "#!/bin/sh\ncat \"$XDG_RUNTIME_DIR/doc/picked\"\necho ready\nread line\n");
    // Nothing has started it: activated, it "mounts" a folder for the app.
    let mount = world.sandbox.paths.runtime.join("doc/by-app").join(id.as_str());
    let service = world.sandbox.root.join("documents.sh");
    program(
        &service,
        &format!(
            "#!/bin/sh\nmkdir -p {0}\necho a-picked-file > {0}/picked\nexec dbus-test-tool echo --name=org.freedesktop.portal.Documents\n",
            mount.display()
        ),
    );
    put(
        &world.sandbox.root.join("services/org.freedesktop.portal.Documents.service"),
        &format!("[D-BUS Service]\nName=org.freedesktop.portal.Documents\nExec={}\n", service.display()),
    );
    call(&world.address, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ReloadConfig", &[]).unwrap();
    assert!(!mount.exists());
    let mut c = world.env(TOUCHSTONE);
    c.arg("run").arg(&script).stdin(Stdio::null());
    let out = c.output().unwrap();
    assert_eq!(String::from_utf8_lossy(&out.stdout), "a-picked-file\nready\n");
}

#[test]
fn a_box_s_notification_through_the_portal_stays_the_box_s() {
    let backend = "/usr/lib/xdg-desktop-portal-gtk";
    if !Path::new(backend).exists() || !Path::new("/usr/bin/broadwayd").exists() {
        eprintln!("no GTK backend or broadway here: not tried");
        return;
    }
    let mut world = World::new();
    let p = world.sandbox.paths.clone();
    let daemon = Path::new(TOUCHSTONE).with_file_name("hearth-daemon");
    assert!(daemon.exists(), "build the daemon first: cargo build -p hearth-daemon");
    let mut c = world.env(daemon.to_str().unwrap());
    c.arg("--no-power-policy")
        .env("PULSE_SERVER", "unix:/nonexistent")
        .env("FORGE_SOCK", p.runtime.join("none"))
        .env("FORGE_DAEMON_SOCK", p.runtime.join("daemon.sock"));
    let daemon = world.spawn(&mut c);
    world.services.push(daemon);
    let mut c = world.env("broadwayd");
    c.arg(format!("--unixsocket={}", p.runtime.join("http").display())).arg(":7").stdout(Stdio::null());
    let display = world.spawn(&mut c);
    world.services.push(display);
    // Its own socket is an abstract one; this one is up when it is.
    wait_for("the display", || p.runtime.join("http").exists());
    let mut c = world.env(backend);
    c.env("GDK_BACKEND", "broadway").env("BROADWAY_DISPLAY", ":7").env("XDG_DATA_DIRS", "/usr/share");
    let gtk = world.spawn(&mut c);
    world.services.push(gtk);
    let ping = |name: &str, path: &str| call(&world.address, name, path, "org.freedesktop.DBus.Peer", "Ping", &[]).is_ok();
    wait_for("the daemon", || ping("org.freedesktop.Notifications", "/org/freedesktop/Notifications"));
    wait_for("the backend", || ping("org.freedesktop.impl.portal.desktop.gtk", AT));
    world.frontend("gtk", "org.freedesktop.impl.portal.Notification;");

    let history = || match DaemonClient::connect(&p.runtime.join("daemon.sock"), "test").unwrap().request(DaemonRequest::DaemonState).unwrap() {
        DaemonReply::Daemon(s) => s.notifications,
        other => panic!("{other:?}"),
    };
    let shown = |title: &str| {
        wait_for(title, || history().iter().any(|n| n.summary == title));
        history().into_iter().find(|n| n.summary == title).unwrap()
    };
    let add = |bus: &str, title: &str| {
        let args = ["sa{sv}", title, "3", "title", "s", title, "body", "s", "b", "desktop-entry", "s", "org.evil.Other"];
        call(bus, DESKTOP, AT, "org.freedesktop.portal.Notification", "AddNotification", &args).unwrap();
    };

    let (script, id) = world.script("Reel", WAIT);
    world.set(&id, Permission::Notifications, Setting::Always);
    let app = world.start(&script);
    add(&app.bus, "from the box");
    let n = shown("from the box");
    assert_eq!((n.app_icon.as_str(), n.app_name.as_str(), n.image), (id.as_str(), "Reel", None));

    // The user's own, through the portal: as before, no box's identity.
    add(&world.address, "from the host");
    let n = shown("from the host");
    assert_eq!((n.app_icon.as_str(), n.app_name.as_str()), ("", ""));

    // And saying whom for, without being the portal, gets a program nothing.
    let args = ["susssasa{sv}i", "mine", "0", "", "direct", "", "0", "1", "desktop-entry", "s", id.as_str(), "-1"];
    call(&world.address, "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify", &args).unwrap();
    let n = shown("direct");
    assert_eq!((n.app_icon.as_str(), n.app_name.as_str()), ("", "mine"));
    drop(app.out);
    let mut child = app.child;
    child.0.stdin.take().unwrap().write_all(b"\n").unwrap();
    child.0.wait().unwrap();
}
