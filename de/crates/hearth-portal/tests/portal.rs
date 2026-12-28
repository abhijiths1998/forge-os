//! The real backend on a private bus, the real broker, and stand-ins for
//! the process that streams (rig_share.sh has the real one), the GTK backend
//! and the permission store. The test is the portal calling, and the user
//! answering.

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

/// Stands in for `hearth-portal cast`: notes what it was asked for and who it
/// is, says it has a node, and lasts until its input closes.
fn producer(dir: &std::path::Path) -> PathBuf {
    let path = dir.join("cast");
    let script = format!("#!/bin/sh\nread source pointer\necho \"$source $pointer $$\" >>'{}'\necho 'node 42 640 480'\ncat >/dev/null\n:\n", dir.join("casts").display());
    std::fs::write(&path, script).unwrap();
    std::fs::set_permissions(&path, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    path
}

/// Still running (a zombie is not).
fn runs(pid: u32) -> bool {
    std::fs::read_to_string(format!("/proc/{pid}/stat")).is_ok_and(|s| !s.rsplit(')').next().is_some_and(|rest| rest.trim_start().starts_with('Z')))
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
    /// What the compositor was told of picked shares.
    shared: Mutex<Vec<i32>>,
}

struct Rig {
    dir: PathBuf,
    broker: Option<std::os::unix::net::UnixStream>,
    heard: Heard,
    user: Arc<User>,
    calls: Connection,
    _fakes: Connection,
    portal: Kill,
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

/// Serves until what it returns is dropped.
fn broker(dir: &std::path::Path, user: Arc<User>) -> std::os::unix::net::UnixStream {
    let portal = std::fs::canonicalize(env!("CARGO_BIN_EXE_hearth-portal")).unwrap();
    let me = std::env::current_exe().unwrap();
    let roles = server::Roles(vec![(portal, Role::Gate), (me.clone(), Role::Gate), (me.clone(), Role::Prompter), (me, Role::Admin)]);
    let socket = dir.join("run/touchstone.sock");
    let (dir, at) = (dir.to_path_buf(), socket.clone());
    let (stop, stopped) = std::os::unix::net::UnixStream::pair().unwrap();
    std::thread::spawn(move || {
        let engine = Engine::new(Store::open(&dir.join("permissions.json")), Log::open(&dir.join("activity.json"), 0), Box::new(SystemClock::default()), Box::new(NoPortalStore), Box::new(Nobody));
        server::Server::bind(&at, roles, engine).expect("broker").run(Some(std::os::fd::AsRawFd::as_raw_fd(&stopped))).expect("broker");
    });
    wait_for("the broker", || std::os::unix::net::UnixStream::connect(&socket).is_ok());
    // The compositor: one screen and one window.
    let mut comp = ipc::Client::connect(&socket, "comp").unwrap();
    comp.subscribe().unwrap();
    let heard = user.clone();
    std::thread::spawn(move || {
        while let Ok(event) = comp.next_event() {
            if let Event::Shared { pid } = event {
                heard.shared.lock().unwrap().push(pid);
            }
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
    stop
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
        let broker = with_broker.then(|| broker(&dir, user.clone()));
        let connect = || zbus::connection::Builder::address(address.as_str()).unwrap();
        let fakes = connect()
            .serve_at(PATH, Gtk(heard.clone()))
            .unwrap()
            .serve_at("/org/freedesktop/impl/portal/PermissionStore", Permissions(heard.clone()))
            .unwrap()
            .build()
            .await
            .unwrap();
        for name in ["org.freedesktop.impl.portal.desktop.gtk", "org.freedesktop.impl.portal.PermissionStore"] {
            fakes.request_name(name).await.unwrap();
        }
        let portal = Kill(
            Command::new(env!("CARGO_BIN_EXE_hearth-portal"))
                .env_clear()
                .env("HOME", &dir)
                .env("XDG_RUNTIME_DIR", dir.join("run"))
                .env("DBUS_SESSION_BUS_ADDRESS", &address)
                .env("HEARTH_CAST_BIN", producer(&dir))
                .spawn()
                .unwrap(),
        );
        let calls = connect().build().await.unwrap();
        let start = Instant::now();
        while calls.call_method(Some("org.freedesktop.impl.portal.desktop.forge"), PATH, Some("org.freedesktop.DBus.Peer"), "Ping", &()).await.is_err() {
            assert!(start.elapsed() < Duration::from_secs(10), "the backend never came up");
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
        Rig { dir, heard, user, calls, broker, _fakes: fakes, portal, _bus: bus }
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
        self.started(app, session).await.0
    }

    async fn started(&self, app: &str, session: &OwnedObjectPath) -> (u32, Results) {
        let handle = ObjectPath::from_static_str_unchecked("/request/4");
        let args = (handle, session, app, "", HashMap::<&str, Value>::new());
        let reply = self.calls.call_method(Some("org.freedesktop.impl.portal.desktop.forge"), PATH, Some("org.freedesktop.impl.portal.ScreenCast"), "Start", &args).await.unwrap();
        reply.body().deserialize().unwrap()
    }

    /// What each producer started was asked for, and its process.
    fn casts(&self) -> Vec<(String, u32)> {
        let said = std::fs::read_to_string(self.dir.join("casts")).unwrap_or_default();
        said.lines().filter_map(|l| l.rsplit_once(' ').map(|(what, pid)| (what.to_string(), pid.parse().unwrap()))).collect()
    }

    async fn close(&self, session: &OwnedObjectPath) {
        self.calls
            .call_method(Some("org.freedesktop.impl.portal.desktop.forge"), session.as_str(), Some("org.freedesktop.impl.portal.Session"), "Close", &())
            .await
            .unwrap();
    }

    async fn closed(&self, session: &OwnedObjectPath) -> zbus::proxy::SignalStream<'static> {
        let ours = zbus::Proxy::new(&self.calls, "org.freedesktop.impl.portal.desktop.forge", session.as_str().to_string(), "org.freedesktop.impl.portal.Session").await.unwrap();
        ours.receive_signal("Closed").await.unwrap()
    }

    async fn dot(&self, on: bool) {
        until(if on { "the dot" } else { "the dot to go" }, || *self.user.screen_in_use.lock().unwrap() == on).await;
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

async fn heard_closed(signal: &mut zbus::proxy::SignalStream<'_>) {
    tokio::time::timeout(Duration::from_secs(5), signal.next()).await.expect("no Closed signal");
}

#[tokio::test]
async fn a_share_ends_with_the_broker() {
    let mut rig = Rig::new("cast-broker", true).await;
    let session = rig.create(APP, "/session/1").await;
    rig.answer(Some(Term::Once));
    rig.select(APP, &session, 1).await;
    assert_eq!(rig.started(APP, &session).await.0, 0);
    let pid = rig.casts()[0].1;
    let mut closed = rig.closed(&session).await;
    // Nothing could show the share any more, or take it back.
    rig.broker.take();
    heard_closed(&mut closed).await;
    until("the producer to end", || !runs(pid)).await;
}

#[tokio::test]
async fn sharing_the_screen_asks_shows_and_can_be_taken_back() {
    let rig = Rig::new("cast", true).await;
    let session = rig.create(APP, "/session/1").await;
    rig.answer(None);
    assert_eq!(rig.start_screen(APP, &session).await, 1);
    assert!(rig.casts().is_empty(), "a refused share was streamed");

    // "Screen" has no "always", and a refusal isn't kept for the next try.
    let rig2 = Rig::new("cast2", true).await;
    let session = rig2.create(APP, "/session/1").await;
    rig2.answer(Some(Term::Once));
    rig2.select(APP, &session, 1).await;
    let (code, results) = rig2.started(APP, &session).await;
    assert_eq!(code, 0);
    // The node, and nothing that would bring the choice back.
    assert_eq!(results.keys().collect::<Vec<_>>(), ["streams"]);
    let streams: Vec<(u32, HashMap<String, OwnedValue>)> = results["streams"].try_clone().unwrap().try_into().unwrap();
    assert_eq!(streams[0].0, 42);
    assert_eq!(<(i32, i32)>::try_from(streams[0].1["size"].try_clone().unwrap()).unwrap(), (640, 480));
    let (what, pid) = rig2.casts()[0].clone();
    assert_eq!(what, "screen:TEST-1 0");
    rig2.dot(true).await;
    // The compositor knows whose producer to leave unmarked: one, for one.
    assert_eq!(*rig2.user.shared.lock().unwrap(), [rig2.portal.0.id() as i32]);

    // The user stops it: the producer ends and the portal hears.
    let mut closed = rig2.closed(&session).await;
    let socket = rig2.dir.join("run/touchstone.sock");
    tokio::task::spawn_blocking(move || {
        let mut admin = ipc::Client::connect(&socket, "admin").unwrap();
        let app = touchstone::types::AppId::new(APP).unwrap();
        admin.request(ipc::Request::Stop { app, permission: Permission::Screen, close_app: false }).unwrap();
    })
    .await
    .unwrap();
    heard_closed(&mut closed).await;
    until("the producer to end", || !runs(pid)).await;
    rig2.dot(false).await;

    // The portal closing it does the same.
    let session = rig2.create(APP, "/session/2").await;
    assert_eq!(rig2.start_screen(APP, &session).await, 0);
    let pid = rig2.casts()[1].1;
    rig2.dot(true).await;
    rig2.close(&session).await;
    until("the producer to end", || !runs(pid)).await;
    rig2.dot(false).await;

    // A producer that ends by itself ends the session.
    let session = rig2.create(APP, "/session/3").await;
    assert_eq!(rig2.start_screen(APP, &session).await, 0);
    let pid = rig2.casts()[2].1;
    rig2.dot(true).await;
    let mut closed = rig2.closed(&session).await;
    assert!(Command::new("kill").arg(pid.to_string()).status().unwrap().success());
    heard_closed(&mut closed).await;
    rig2.dot(false).await;
}

#[tokio::test]
async fn only_what_was_picked_is_shared_and_a_closed_window_ends_it() {
    let rig = Rig::new("window", true).await;
    rig.answer(Some(Term::Once));
    // Only screens asked for: the window isn't offered. The pointer asked for.
    let session = rig.create(APP, "/session/1").await;
    let handle = ObjectPath::from_static_str_unchecked("/request/5");
    let options = HashMap::from([("types", Value::from(1u32)), ("cursor_mode", Value::from(2u32))]);
    assert_eq!(rig.call("org.freedesktop.impl.portal.ScreenCast", "SelectSources", &(handle, &session, APP, options)).await, 0);
    assert_eq!(rig.start(APP, &session).await, 0);
    assert_eq!(*rig.user.offered.lock().unwrap(), ["screen:TEST-1"]);
    assert_eq!(rig.casts()[0].0, "screen:TEST-1 1");

    let session = rig.create(APP, "/session/2").await;
    rig.select(APP, &session, 3).await;
    *rig.user.take.lock().unwrap() = 1;
    // Asked again, though the app was just allowed.
    assert_eq!(rig.start(APP, &session).await, 0);
    assert_eq!(rig.user.asked.lock().unwrap().len(), 2);
    let casts = rig.casts();
    assert_eq!(casts[1].0, "window:abc 0");

    // The window closes: its session ends, the screen's goes on.
    let mut closed = rig.closed(&session).await;
    let socket = rig.dir.join("run/touchstone.sock");
    tokio::task::spawn_blocking(move || {
        let mut comp = ipc::Client::connect(&socket, "comp").unwrap();
        comp.request(ipc::Request::SourceGone { source: "window:abc".into() }).unwrap();
    })
    .await
    .unwrap();
    heard_closed(&mut closed).await;
    until("the window's producer to end", || !runs(casts[1].1)).await;
    assert!(runs(casts[0].1), "the screen's share ended with the window");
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
        assert_eq!(rig.casts().len(), 2);
    };
    tokio::select! {
        _ = stuck => panic!("the unanswered picker ended"),
        () = others => {}
    }
}

/// The mark that the screen is shared stays while any of an app's shares runs.
#[tokio::test]
async fn ending_one_of_two_shares_keeps_the_mark() {
    let rig = Rig::new("two", true).await;
    rig.answer(Some(Term::Once));
    let one = rig.create("org.example.cast", "/session/one").await;
    assert_eq!(rig.start_screen("org.example.cast", &one).await, 0);
    let two = rig.create("org.example.cast", "/session/two").await;
    assert_eq!(rig.start_screen("org.example.cast", &two).await, 0);
    rig.dot(true).await;
    rig.close(&one).await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert!(*rig.user.screen_in_use.lock().unwrap(), "the other share still runs");
    rig.close(&two).await;
    rig.dot(false).await;
}

#[tokio::test]
async fn a_session_closed_while_the_user_is_asked_shares_nothing() {
    let rig = Rig::new("early", true).await;
    rig.answer(Some(Term::Once));
    let session = rig.create(APP, "/session/1").await;
    let start = rig.start_screen(APP, &session);
    let close = async {
        until("the picker", || !rig.user.asked.lock().unwrap().is_empty()).await;
        rig.close(&session).await;
    };
    assert_eq!(tokio::join!(start, close).0, 1);
    for (_, pid) in rig.casts() {
        until("the producer to end", || !runs(pid)).await;
    }
    // The broker's word that it ended arrives on its own.
    until("the screen out of use", || !*rig.user.screen_in_use.lock().unwrap()).await;
}

#[tokio::test]
async fn the_producer_does_not_outlive_the_portal() {
    let mut rig = Rig::new("died", true).await;
    rig.answer(Some(Term::Once));
    let session = rig.create(APP, "/session/1").await;
    assert_eq!(rig.start_screen(APP, &session).await, 0);
    let pid = rig.casts()[0].1;
    rig.portal.0.kill().unwrap();
    until("the producer to end", || !runs(pid)).await;
}

#[tokio::test]
async fn without_a_broker_nothing_is_shared() {
    let rig = Rig::new("none", false).await;
    assert_eq!(rig.screenshot(APP).await, 1);
    assert_eq!(rig.access(APP, "camera-web-symbolic", "Camera?").await, 1);
    // Not for the host either: without the question nothing was picked.
    for (app, path) in [(APP, "/session/1"), ("", "/session/2")] {
        let session = rig.create(app, path).await;
        assert_eq!(rig.start_screen(app, &session).await, 1);
    }
    assert!(rig.casts().is_empty());
}
