//! The real backend on a private bus, the real broker, and stand-ins for
//! xdg-desktop-portal-wlr, the GTK backend and the permission store. The
//! test is the portal calling, and the user answering.

use std::{
    collections::HashMap,
    path::PathBuf,
    process::{Child, Command, Stdio},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use futures_util::StreamExt;
use touchstone::{
    clock::SystemClock,
    engine::{ARM_MS, Engine},
    ipc::{self, Event, Role},
    log::Log,
    password::PasswordCheck,
    portal_store::NoPortalStore,
    server,
    store::Store,
    types::{Permission, Term},
};
use zbus::{
    Connection, interface,
    zvariant::{ObjectPath, OwnedObjectPath, OwnedValue, Value},
};

const APP: &str = "org.example.meet";
const PATH: &str = "/org/freedesktop/portal/desktop";
type Results = HashMap<String, OwnedValue>;
type Heard = Arc<Mutex<Vec<String>>>;

struct Nobody;

impl PasswordCheck for Nobody {
    fn check(&self, _: &[u8]) -> bool {
        false
    }
}

struct Kill(Child);

impl Drop for Kill {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// The second field (bus and directory): run the chooser, when there is a
/// broker that could have asked.
struct Wlr(Heard, Option<(String, PathBuf)>);

#[interface(name = "org.freedesktop.impl.portal.ScreenCast")]
impl Wlr {
    async fn create_session(
        &self,
        _handle: ObjectPath<'_>,
        session: OwnedObjectPath,
        _app: &str,
        _options: HashMap<String, Value<'_>>,
        #[zbus(object_server)] server: &zbus::ObjectServer,
    ) -> (u32, Results) {
        server.at(&session, WlrSession(self.0.clone())).await.unwrap();
        (0, Results::new())
    }

    /// As xdg-desktop-portal-wlr does: runs the chooser and reads a line,
    /// while being told what was selected.
    async fn select_sources(&self, _handle: ObjectPath<'_>, _session: OwnedObjectPath, _app: &str, options: HashMap<String, Value<'_>>) -> (u32, Results) {
        let mut keys: Vec<&str> = options.keys().map(String::as_str).collect();
        keys.sort_unstable();
        self.0.lock().unwrap().push(format!("select {}", keys.join(",")));
        if let Some((address, dir)) = self.1.clone() {
            let said = tokio::task::spawn_blocking(move || {
                Command::new(env!("CARGO_BIN_EXE_hearth-portal"))
                    .arg("choose")
                    .env_clear()
                    .env("HOME", &dir)
                    .env("XDG_RUNTIME_DIR", dir.join("run"))
                    .env("DBUS_SESSION_BUS_ADDRESS", address)
                    .output()
                    .unwrap()
            })
            .await
            .unwrap();
            self.0.lock().unwrap().push(format!("chose {}", String::from_utf8_lossy(&said.stdout).trim()));
        }
        (0, Results::new())
    }

    async fn start(&self, _handle: ObjectPath<'_>, _session: OwnedObjectPath, app: &str, _parent: &str, _options: HashMap<String, Value<'_>>) -> (u32, Results) {
        self.0.lock().unwrap().push(format!("start {app}"));
        (0, Results::new())
    }
}

struct WlrSession(Heard);

#[interface(name = "org.freedesktop.impl.portal.Session")]
impl WlrSession {
    async fn close(&self) {
        self.0.lock().unwrap().push("close".into());
    }
}

struct Gtk(Heard);

#[interface(name = "org.freedesktop.impl.portal.Access")]
impl Gtk {
    #[allow(clippy::too_many_arguments)]
    async fn access_dialog(&self, _handle: ObjectPath<'_>, app: &str, _parent: &str, title: &str, _subtitle: &str, _body: &str, _options: HashMap<String, Value<'_>>) -> (u32, Results) {
        self.0.lock().unwrap().push(format!("gtk {app} {title}"));
        (0, Results::new())
    }
}

struct Permissions(Heard);

#[interface(name = "org.freedesktop.impl.portal.PermissionStore")]
impl Permissions {
    fn set_permission(&self, table: &str, _create: bool, id: &str, app: &str, values: Vec<String>) {
        self.0.lock().unwrap().push(format!("store {table} {id} {app} {}", values.join(",")));
    }
}

#[derive(Default)]
struct User {
    answer: Mutex<Option<Term>>,
    /// Questions about this app are left up.
    ignore: Mutex<Option<String>>,
    asked: Mutex<Vec<(String, Permission)>>,
    /// The sources offered in the last picker, and which one to take.
    offered: Mutex<Vec<String>>,
    take: Mutex<usize>,
    screen_in_use: Mutex<bool>,
}

struct Rig {
    dir: PathBuf,
    heard: Heard,
    user: Arc<User>,
    calls: Connection,
    _fakes: Connection,
    _portal: Kill,
    _bus: Kill,
}

fn wait_for(what: &str, mut ready: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ready() {
        assert!(start.elapsed() < Duration::from_secs(10), "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

async fn until(what: &str, mut ready: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ready() {
        assert!(start.elapsed() < Duration::from_secs(10), "timed out waiting for {what}");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

fn broker(dir: &std::path::Path, user: Arc<User>) {
    let portal = std::fs::canonicalize(env!("CARGO_BIN_EXE_hearth-portal")).unwrap();
    let me = std::env::current_exe().unwrap();
    let roles = server::Roles(vec![(portal, Role::Gate), (me.clone(), Role::Gate), (me.clone(), Role::Prompter), (me, Role::Admin)]);
    let socket = dir.join("run/touchstone.sock");
    let (dir, at) = (dir.to_path_buf(), socket.clone());
    std::thread::spawn(move || {
        let engine = Engine::new(Store::open(&dir.join("permissions.json")), Log::open(&dir.join("activity.json"), 0), Box::new(SystemClock::default()), Box::new(NoPortalStore), Box::new(Nobody));
        server::Server::bind(&at, roles, engine).expect("broker").run(None).expect("broker");
    });
    wait_for("the broker", || std::os::unix::net::UnixStream::connect(&socket).is_ok());
    // The compositor: one screen and one window.
    let mut comp = ipc::Client::connect(&socket, "comp").unwrap();
    comp.subscribe().unwrap();
    std::thread::spawn(move || {
        while let Ok(event) = comp.next_event() {
            if let Event::ListSources { request, .. } = event {
                let source = |id: &str, window| touchstone::engine::Source { id: id.into(), window, title: id.into(), ..Default::default() };
                let sources = vec![source("screen:TEST-1", false), source("window:abc", true)];
                comp.send(ipc::Request::Sources { request, sources }).unwrap();
            }
        }
    });
    let mut shell = ipc::Client::connect(&socket, "shell").unwrap();
    shell.subscribe().unwrap();
    std::thread::spawn(move || {
        while let Ok(event) = shell.next_event() {
            match event {
                Event::Ask(q) => {
                    user.asked.lock().unwrap().push((q.app.to_string(), q.permission));
                    if user.ignore.lock().unwrap().as_deref() == Some(q.app.as_str()) {
                        continue;
                    }
                    std::thread::sleep(Duration::from_millis(ARM_MS + 100));
                    let allow = *user.answer.lock().unwrap();
                    *user.offered.lock().unwrap() = q.pick.iter().map(|s| s.id.clone()).collect();
                    let request = match (allow, q.pick.get(*user.take.lock().unwrap())) {
                        (Some(_), Some(s)) => ipc::Request::Choose { question: q.id, nonce: q.nonce, source: s.id.clone() },
                        _ => ipc::Request::Answer { question: q.id, nonce: q.nonce, allow },
                    };
                    shell.send(request).unwrap();
                }
                Event::InUse(uses) => *user.screen_in_use.lock().unwrap() = uses.iter().any(|u| u.permission == Permission::Screen),
                _ => {}
            }
        }
    });
}

impl Rig {
    async fn new(name: &str, with_broker: bool) -> Rig {
        let dir = std::env::temp_dir().join(format!("hp-{name}-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("run")).unwrap();
        let address = format!("unix:path={}", dir.join("bus").display());
        std::fs::write(
            dir.join("bus.conf"),
            format!("<busconfig><type>session</type><listen>{address}</listen><policy context=\"default\"><allow send_destination=\"*\" eavesdrop=\"true\"/><allow eavesdrop=\"true\"/><allow own=\"*\"/></policy></busconfig>"),
        )
        .unwrap();
        let bus = Kill(Command::new("dbus-daemon").arg(format!("--config-file={}", dir.join("bus.conf").display())).arg("--nofork").stderr(Stdio::null()).spawn().expect("dbus-daemon"));
        wait_for("the bus", || dir.join("bus").exists());
        let heard = Heard::default();
        let user = Arc::new(User::default());
        if with_broker {
            broker(&dir, user.clone());
        }
        let connect = || zbus::connection::Builder::address(address.as_str()).unwrap();
        let fakes = connect()
            .serve_at(PATH, Wlr(heard.clone(), with_broker.then(|| (address.clone(), dir.clone()))))
            .unwrap()
            .serve_at(PATH, Gtk(heard.clone()))
            .unwrap()
            .serve_at("/org/freedesktop/impl/portal/PermissionStore", Permissions(heard.clone()))
            .unwrap()
            .build()
            .await
            .unwrap();
        for name in ["org.freedesktop.impl.portal.desktop.wlr", "org.freedesktop.impl.portal.desktop.gtk", "org.freedesktop.impl.portal.PermissionStore"] {
            fakes.request_name(name).await.unwrap();
        }
        let portal = Kill(
            Command::new(env!("CARGO_BIN_EXE_hearth-portal"))
                .env_clear()
                .env("HOME", &dir)
                .env("XDG_RUNTIME_DIR", dir.join("run"))
                .env("DBUS_SESSION_BUS_ADDRESS", &address)
                .spawn()
                .unwrap(),
        );
        let calls = connect().build().await.unwrap();
        let start = Instant::now();
        while calls.call_method(Some("org.freedesktop.impl.portal.desktop.forge"), PATH, Some("org.freedesktop.DBus.Peer"), "Ping", &()).await.is_err() {
            assert!(start.elapsed() < Duration::from_secs(10), "the backend never came up");
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
        Rig { dir, heard, user, calls, _fakes: fakes, _portal: portal, _bus: bus }
    }

    fn answer(&self, term: Option<Term>) {
        *self.user.answer.lock().unwrap() = term;
    }

    async fn call<A: serde::Serialize + zbus::zvariant::DynamicType>(&self, interface: &str, method: &str, args: &A) -> u32 {
        let reply = self.calls.call_method(Some("org.freedesktop.impl.portal.desktop.forge"), PATH, Some(interface), method, args).await.unwrap();
        reply.body().deserialize::<(u32, Results)>().unwrap().0
    }

    async fn screenshot(&self, app: &str) -> u32 {
        let handle = ObjectPath::from_static_str_unchecked("/request/1");
        self.call("org.freedesktop.impl.portal.Screenshot", "Screenshot", &(handle, app, "", HashMap::<&str, Value>::new())).await
    }

    async fn access(&self, app: &str, icon: &str, title: &str) -> u32 {
        let handle = ObjectPath::from_static_str_unchecked("/request/2");
        let options = HashMap::from([("icon", Value::from(icon))]);
        self.call("org.freedesktop.impl.portal.Access", "AccessDialog", &(handle, app, "", title, "", "", options)).await
    }

    async fn create(&self, app: &str, session: &str) -> OwnedObjectPath {
        let handle = ObjectPath::from_static_str_unchecked("/request/3");
        let session = OwnedObjectPath::try_from(session).unwrap();
        let code = self.call("org.freedesktop.impl.portal.ScreenCast", "CreateSession", &(handle, &session, app, HashMap::<&str, Value>::new())).await;
        assert_eq!(code, 0);
        session
    }

    async fn select(&self, app: &str, session: &OwnedObjectPath, types: u32) {
        let handle = ObjectPath::from_static_str_unchecked("/request/5");
        let options = HashMap::from([("types", Value::from(types)), ("persist_mode", Value::from(2u32))]);
        assert_eq!(self.call("org.freedesktop.impl.portal.ScreenCast", "SelectSources", &(handle, session, app, options)).await, 0);
    }

    async fn start_screen(&self, app: &str, session: &OwnedObjectPath) -> u32 {
        self.select(app, session, 1).await;
        self.start(app, session).await
    }

    async fn start(&self, app: &str, session: &OwnedObjectPath) -> u32 {
        let handle = ObjectPath::from_static_str_unchecked("/request/4");
        self.call("org.freedesktop.impl.portal.ScreenCast", "Start", &(handle, session, app, "", HashMap::<&str, Value>::new())).await
    }

    fn heard(&self, what: &str) -> usize {
        self.heard.lock().unwrap().iter().filter(|h| h.starts_with(what)).count()
    }
}

impl Drop for Rig {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

#[tokio::test]
async fn screenshots_and_the_camera_go_through_the_broker() {
    let rig = Rig::new("access", true).await;
    rig.answer(None);
    assert_eq!(rig.screenshot(APP).await, 1, "a refused screenshot");
    assert_eq!(rig.user.asked.lock().unwrap().last(), Some(&(APP.to_string(), Permission::Screen)));
    rig.answer(Some(Term::Once));
    // Past the broker, to a compositor that isn't there.
    assert_eq!(rig.screenshot("org.example.other").await, 2);

    rig.answer(None);
    assert_eq!(rig.access(APP, "camera-web-symbolic", "Camera?").await, 1);
    rig.answer(Some(Term::Once));
    assert_eq!(rig.access("org.example.other", "camera-web-symbolic", "Camera?").await, 0);
    // The portal's note is turned back to "ask", so once stays once.
    until("the note", || rig.heard("store devices camera org.example.other ask") > 0).await;
    assert_eq!(rig.heard("gtk"), 0);

    // Not ours to decide, and the host: GTK as before.
    assert_eq!(rig.access(APP, "preferences-desktop-wallpaper-symbolic", "Wallpaper?").await, 0);
    assert_eq!(rig.access("", "camera-web-symbolic", "Host?").await, 0);
    assert_eq!(rig.heard("gtk"), 2);
}

#[tokio::test]
async fn sharing_the_screen_asks_shows_and_can_be_taken_back() {
    let rig = Rig::new("cast", true).await;
    let session = rig.create(APP, "/session/1").await;
    rig.answer(None);
    assert_eq!(rig.start_screen(APP, &session).await, 1);
    assert_eq!(rig.heard("start"), 0, "a refused share reached the streamer");

    // "Screen" has no "always", and a refusal isn't kept for the next try.
    let rig2 = Rig::new("cast2", true).await;
    let session = rig2.create(APP, "/session/1").await;
    rig2.answer(Some(Term::Once));
    assert_eq!(rig2.start_screen(APP, &session).await, 0);
    assert_eq!(rig2.heard("start"), 1);
    assert_eq!(rig2.heard("chose Monitor: TEST-1"), 1, "{:?}", rig2.heard.lock().unwrap());
    until("the dot", || *rig2.user.screen_in_use.lock().unwrap()).await;

    // The user stops it: theirs is closed and the portal hears ours ended.
    let ours = zbus::Proxy::new(&rig2.calls, "org.freedesktop.impl.portal.desktop.forge", session.as_str().to_string(), "org.freedesktop.impl.portal.Session").await.unwrap();
    let mut closed = ours.receive_signal("Closed").await.unwrap();
    let socket = rig2.dir.join("run/touchstone.sock");
    tokio::task::spawn_blocking(move || {
        let mut admin = ipc::Client::connect(&socket, "admin").unwrap();
        let app = touchstone::types::AppId::new(APP).unwrap();
        admin.request(ipc::Request::Stop { app, permission: Permission::Screen, close_app: false }).unwrap();
    })
    .await
    .unwrap();
    tokio::time::timeout(Duration::from_secs(5), closed.next()).await.expect("no Closed signal");
    until("theirs to close", || rig2.heard("close") == 1).await;
    until("the dot to go", || !*rig2.user.screen_in_use.lock().unwrap()).await;

    // The portal closing it does the same.
    let session = rig2.create(APP, "/session/2").await;
    assert_eq!(rig2.start_screen(APP, &session).await, 0);
    until("the dot", || *rig2.user.screen_in_use.lock().unwrap()).await;
    rig2.calls
        .call_method(Some("org.freedesktop.impl.portal.desktop.forge"), session.as_str(), Some("org.freedesktop.impl.portal.Session"), "Close", &())
        .await
        .unwrap();
    until("theirs to close", || rig2.heard("close") == 2).await;
    until("the dot to go", || !*rig2.user.screen_in_use.lock().unwrap()).await;
}

#[tokio::test]
async fn only_what_was_picked_is_shared_and_a_closed_window_ends_it() {
    let rig = Rig::new("window", true).await;
    rig.answer(Some(Term::Once));
    // Only screens asked for: the window isn't offered.
    let session = rig.create(APP, "/session/1").await;
    rig.select(APP, &session, 1).await;
    assert_eq!(rig.start(APP, &session).await, 0);
    assert_eq!(*rig.user.offered.lock().unwrap(), ["screen:TEST-1"]);
    // Never an earlier choice brought back by the streamer.
    assert_eq!(rig.heard("select types"), 1, "{:?}", rig.heard.lock().unwrap());

    let session = rig.create(APP, "/session/2").await;
    rig.select(APP, &session, 3).await;
    *rig.user.take.lock().unwrap() = 1;
    // Asked again, though the app was just allowed.
    assert_eq!(rig.start(APP, &session).await, 0);
    assert_eq!(rig.user.asked.lock().unwrap().len(), 2);
    assert_eq!(rig.heard("chose Window: abc"), 1, "{:?}", rig.heard.lock().unwrap());

    let socket = rig.dir.join("run/touchstone.sock");
    tokio::task::spawn_blocking(move || {
        let mut comp = ipc::Client::connect(&socket, "comp").unwrap();
        comp.request(ipc::Request::SourceGone { source: "window:abc".into() }).unwrap();
    })
    .await
    .unwrap();
    until("the window's session to close", || rig.heard("close") == 1).await;
    // A program that isn't boxed picks too.
    let session = rig.create("", "/session/3").await;
    rig.select("", &session, 3).await;
    assert_eq!(rig.start("", &session).await, 0);
    assert_eq!(rig.user.asked.lock().unwrap().last().unwrap().0, "local.program.hearth-portal");
}

#[tokio::test]
async fn an_unanswered_picker_does_not_hold_up_other_shares() {
    let rig = Rig::new("stall", true).await;
    rig.answer(Some(Term::Once));
    *rig.user.ignore.lock().unwrap() = Some(APP.into());
    let waiting = rig.create(APP, "/session/1").await;
    let stuck = rig.start_screen(APP, &waiting);
    let others = async {
        until("the first picker", || !rig.user.asked.lock().unwrap().is_empty()).await;
        for (app, path) in [("org.example.other", "/session/2"), ("", "/session/3")] {
            let session = rig.create(app, path).await;
            let code = tokio::time::timeout(Duration::from_secs(8), rig.start_screen(app, &session)).await;
            assert_eq!(code.expect("held up by another app's picker"), 0);
        }
        assert_eq!(rig.heard("chose Monitor: TEST-1"), 2, "{:?}", rig.heard.lock().unwrap());
    };
    tokio::select! {
        _ = stuck => panic!("the unanswered picker ended"),
        () = others => {}
    }
}

#[tokio::test]
async fn without_a_broker_an_app_gets_nothing() {
    let rig = Rig::new("none", false).await;
    assert_eq!(rig.screenshot(APP).await, 1);
    assert_eq!(rig.access(APP, "camera-web-symbolic", "Camera?").await, 1);
    let session = rig.create(APP, "/session/1").await;
    assert_eq!(rig.start_screen(APP, &session).await, 1);
    assert_eq!(rig.heard("start"), 0);
    // The host works as before.
    let session = rig.create("", "/session/2").await;
    assert_eq!(rig.start_screen("", &session).await, 0);
}
