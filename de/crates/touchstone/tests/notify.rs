//! What a box that may send notifications can reach: a real box and its bus
//! proxy, a private bus and the real desktop daemon.
//!
//! Needs `cargo build -p hearth-daemon` and
//! `cargo build -p touchstone --example hostile` in the same target folder.

mod common;

use std::{
    collections::HashMap,
    io::{BufRead, BufReader, Write},
    path::Path,
    process::{Child, Command, Stdio},
    time::{Duration, Instant},
};

use common::*;
use forge_ipc::{Client as DaemonClient, Reply as DaemonReply, Request as DaemonRequest};
use futures_util::StreamExt;
use touchstone::{
    clock::ManualClock,
    ipc::{Reply, Request, Role},
    launcher,
    types::{Permission, Setting},
};
use zbus::{Connection, MessageStream, message::Type, zvariant::Value};

const TOUCHSTONE: &str = env!("CARGO_BIN_EXE_touchstone");
const N: &str = "org.freedesktop.Notifications";
const NP: &str = "/org/freedesktop/Notifications";
const FORGED: &str = "org.forgeos.Forged";
const FP: &str = "/org/forgeos/Forged";

struct Kill(Child);

impl Drop for Kill {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

async fn until(what: &str, mut ready: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ready() {
        assert!(start.elapsed() < Duration::from_secs(10), "timed out waiting for {what}");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

async fn connect(address: &str) -> Connection {
    zbus::connection::Builder::address(address).unwrap().build().await.unwrap()
}

async fn notify(bus: &Connection, replaces: u32, summary: &str) -> u32 {
    let hints: HashMap<&str, Value> = HashMap::new();
    let body = ("app", replaces, "", summary, "body", vec!["ok", "Fine"], hints, -1i32);
    let reply = bus.call_method(Some(N), NP, Some(N), "Notify", &body).await.expect("Notify");
    reply.body().deserialize().unwrap()
}

/// The signals a connection is sent, as they come in for a moment.
async fn signals(stream: &mut MessageStream) -> Vec<(String, u32)> {
    let mut got = Vec::new();
    while let Ok(Some(Ok(m))) = tokio::time::timeout(Duration::from_millis(600), stream.next()).await {
        let header = m.header();
        if header.message_type() != Type::Signal || header.interface().is_none_or(|i| i.as_str() != N) {
            continue;
        }
        let member = header.member().unwrap().to_string();
        let body = m.body();
        let id = body.deserialize::<(u32, u32)>().map(|b| b.0).or_else(|_| body.deserialize::<(u32, String)>().map(|b| b.0)).unwrap();
        got.push((member, id));
    }
    got
}

#[tokio::test(flavor = "multi_thread")]
async fn a_box_that_may_notify_reaches_notifications_and_nothing_else() {
    let sandbox = Sandbox::new();
    let p = &sandbox.paths;
    let bus = p.runtime.join("hostbus");
    let address = format!("unix:path={}", bus.display());
    let config = sandbox.root.join("bus.conf");
    std::fs::write(
        &config,
        format!("<busconfig><type>session</type><listen>{address}</listen><policy context=\"default\"><allow send_destination=\"*\" eavesdrop=\"true\"/><allow eavesdrop=\"true\"/><allow own=\"*\"/></policy></busconfig>"),
    )
    .unwrap();
    let env = |program: &Path| {
        let mut c = Command::new(program);
        c.env_clear()
            .env("PATH", "/usr/bin")
            .env("HOME", &p.home)
            .env("XDG_RUNTIME_DIR", &p.runtime)
            .env("XDG_DATA_HOME", &p.data)
            .env("XDG_STATE_HOME", &p.state)
            .env("XDG_CONFIG_HOME", &p.config)
            .env("XDG_DATA_DIRS", &p.data)
            .env("DBUS_SESSION_BUS_ADDRESS", &address)
            .env("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/nonexistent")
            .env("PULSE_SERVER", "unix:/nonexistent")
            .env("FORGE_SOCK", p.runtime.join("none"))
            .env("FORGE_DAEMON_SOCK", p.runtime.join("daemon.sock"));
        c
    };
    let _bus = Kill(env(Path::new("/usr/bin/dbus-daemon")).arg(format!("--config-file={}", config.display())).arg("--nofork").stderr(Stdio::null()).spawn().unwrap());
    until("the bus", || bus.exists()).await;
    let daemon = Path::new(TOUCHSTONE).with_file_name("hearth-daemon");
    assert!(daemon.exists(), "build the daemon first: cargo build -p hearth-daemon");
    let _daemon = Kill(env(&daemon).arg("--no-power-policy").spawn().unwrap());
    let host = connect(&address).await;
    for (name, path) in [(N, NP), (FORGED, FP)] {
        let start = Instant::now();
        while host.call_method(Some(name), path, Some("org.freedesktop.DBus.Peer"), "Ping", &()).await.is_err() {
            assert!(start.elapsed() < Duration::from_secs(10), "{name} never came up");
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
    }

    let clock = ManualClock::at(NOON);
    let engine = engine(p, &clock, Box::new(FakePortal::default()));
    let mut roles = my_roles();
    roles.push((TOUCHSTONE.into(), Role::Launcher));
    let broker = Broker::start(p, engine, roles);
    let hostile = Path::new(TOUCHSTONE).with_file_name("examples").join("hostile");
    assert!(hostile.exists(), "build the hostile program first: cargo build -p touchstone --example hostile");
    let id = launcher::resolve(p, hostile.to_str().unwrap(), &[]).unwrap().id;
    let allow = Request::Set { app: id, permission: Permission::Notifications, setting: Setting::Always };
    assert!(matches!(broker.client("test").request(allow).unwrap(), Reply::Changed(_)));
    let mut app = Kill(env(Path::new(TOUCHSTONE)).arg("run").arg(&hostile).args(["--", "stay"]).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap());
    let mut lines = BufReader::new(app.0.stdout.take().unwrap()).lines().map(Result::unwrap);
    lines.find(|l| l == "ready=yes").unwrap();
    let instance = std::fs::read_dir(p.runtime.join("ts")).unwrap().next().unwrap().unwrap().path();
    // The box's own filtered bus, as the app has it.
    let boxed = connect(&format!("unix:path={}", instance.join("b/bus").display())).await;
    let mut heard = MessageStream::from(&boxed);
    let mut host_heard = MessageStream::from(&host);

    let desktop = |request: DaemonRequest| DaemonClient::connect(&p.runtime.join("daemon.sock"), "test").unwrap().request(request).unwrap();
    let history = || match desktop(DaemonRequest::DaemonState) {
        DaemonReply::Daemon(s) => (s.dnd, s.notifications.iter().map(|n| (n.id, n.summary.clone())).collect::<HashMap<_, _>>()),
        other => panic!("{other:?}"),
    };
    let theirs = notify(&host, 0, "the bank's code").await;

    // The desktop daemon's own interface, by the name the box may talk to and
    // by any other.
    for destination in [N, FORGED] {
        let state = boxed.call_method(Some(destination), FP, Some(FORGED), "State", &()).await;
        assert!(state.is_err(), "the desktop's state, by {destination}");
        let set = boxed.call_method(Some(destination), FP, Some(FORGED), "Set", &("dnd", "on")).await;
        assert!(set.is_err(), "do not disturb, by {destination}");
    }
    assert!(!history().0);

    // Another program's notification can't be closed or written over.
    let _ = boxed.call_method(Some(N), NP, Some(N), "CloseNotification", &theirs).await;
    let other = notify(&boxed, theirs, "written over").await;
    assert_ne!(other, theirs);
    assert_eq!(history().1.get(&theirs).map(String::as_str), Some("the bank's code"));

    // What a box needs still works, its actions too.
    for method in ["GetCapabilities", "GetServerInformation"] {
        boxed.call_method(Some(N), NP, Some(N), method, &()).await.expect(method);
    }
    let mine = notify(&boxed, 0, "mine").await;
    assert_eq!(notify(&boxed, mine, "mine, again").await, mine);
    signals(&mut heard).await;
    desktop(DaemonRequest::NotificationAction { id: mine, action: "ok".into() });
    assert_eq!(signals(&mut heard).await, [("ActionInvoked".to_string(), mine), ("NotificationClosed".to_string(), mine)]);
    let mine = notify(&boxed, 0, "one more").await;
    boxed.call_method(Some(N), NP, Some(N), "CloseNotification", &mine).await.unwrap();
    assert!(!history().1.contains_key(&mine));
    assert_eq!(signals(&mut heard).await, [("NotificationClosed".to_string(), mine)]);

    // What happens to another's is its sender's to hear, not the box's.
    signals(&mut host_heard).await;
    desktop(DaemonRequest::NotificationAction { id: theirs, action: "ok".into() });
    assert_eq!(signals(&mut host_heard).await, [("ActionInvoked".to_string(), theirs), ("NotificationClosed".to_string(), theirs)]);
    assert_eq!(signals(&mut heard).await, []);

    // The user's own programs may still close whatever they like.
    let boxes = notify(&boxed, 0, "the box's").await;
    host.call_method(Some(N), NP, Some(N), "CloseNotification", &boxes).await.unwrap();
    assert!(!history().1.contains_key(&boxes));

    // A file a box names is never looked at, and its icon is who it is. The
    // same from the user's own program is read by the daemon, which hands the
    // shell its own copy.
    let picture = sandbox.root.join("picture.svg");
    std::fs::write(&picture, "<svg xmlns='http://www.w3.org/2000/svg' width='8' height='8'><rect width='8' height='8' fill='red'/></svg>").unwrap();
    let path = picture.to_str().unwrap();
    let shown = |id: u32| match desktop(DaemonRequest::DaemonState) {
        DaemonReply::Daemon(s) => s.notifications.into_iter().find(|n| n.id == id).map(|n| (n.image, n.app_icon)).unwrap(),
        other => panic!("{other:?}"),
    };
    let naming = async |bus: &Connection| -> u32 {
        let hints: HashMap<&str, Value> = HashMap::from([("image-path", Value::from(format!("file://{path}")))]);
        let body = ("app", 0u32, path, "picture", "body", Vec::<&str>::new(), hints, -1i32);
        bus.call_method(Some(N), NP, Some(N), "Notify", &body).await.unwrap().body().deserialize().unwrap()
    };
    let (image, icon) = shown(naming(&boxed).await);
    assert_eq!(image, None, "a box's path reached the shell");
    assert!(icon.starts_with("file.hostile.h"), "{icon}");
    let (image, icon) = shown(naming(&host).await);
    let image = image.expect("the user's own picture");
    assert!(image.starts_with(p.runtime.to_str().unwrap()) && image.ends_with(".png"), "{image}");
    assert_eq!(icon, "");

    app.0.stdin.take().unwrap().write_all(b"\n").unwrap();
    app.0.wait().unwrap();
}
