//! Against the real broker (engine and socket), and a bare listener for what
//! a real one would never do.

use std::{
    io::Write,
    os::unix::net::UnixListener,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicUsize, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};

use forge_ipc::{read_frame, write_frame};
use touchstone::{
    clock::SystemClock,
    engine::{ARM_MS, Engine, Source},
    ipc::{Client, ClientMsg, Reply, Request, Role, ServerMsg, Subject},
    log::Log,
    password::PasswordCheck,
    portal_store::NoPortalStore,
    server::{Roles, Server},
    store::Store,
    types::{Permission, Term},
};

use super::{Msg, request, run};

const WAIT: Duration = Duration::from_secs(10);

struct No;
impl PasswordCheck for No {
    fn check(&self, _: &[u8]) -> bool {
        false
    }
}

fn dir() -> PathBuf {
    static N: AtomicUsize = AtomicUsize::new(0);
    let d = std::env::temp_dir().join(format!("pr-{}-{}", std::process::id(), N.fetch_add(1, Ordering::SeqCst)));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// A real broker that stops when the returned end is dropped.
struct Broker {
    stop: Option<std::os::unix::net::UnixStream>,
    thread: Option<thread::JoinHandle<()>>,
}

impl Broker {
    fn start(dir: &Path) -> Broker {
        let me = std::env::current_exe().unwrap();
        let roles = Roles(vec![(me.clone(), Role::Prompter), (me, Role::Gate)]);
        let engine = Engine::new(
            Store::open(&dir.join("permissions.json")),
            Log::open(&dir.join("activity.json"), 0),
            Box::new(SystemClock::default()),
            Box::new(NoPortalStore),
            Box::new(No),
        );
        let mut server = Server::bind(&dir.join("touchstone.sock"), roles, engine).unwrap();
        let (stop, theirs) = std::os::unix::net::UnixStream::pair().unwrap();
        let thread = thread::spawn(move || {
            use std::os::fd::AsRawFd;
            server.run(Some(theirs.as_raw_fd())).unwrap();
        });
        Broker { stop: Some(stop), thread: Some(thread) }
    }
}

impl Drop for Broker {
    fn drop(&mut self) {
        self.stop.take();
        self.thread.take().unwrap().join().unwrap();
    }
}

fn listen(path: PathBuf) -> mpsc::Receiver<Msg> {
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || run(&path, |m| tx.send(m).is_ok()));
    rx
}

fn next(rx: &mpsc::Receiver<Msg>) -> Msg {
    rx.recv_timeout(WAIT).expect("nothing came")
}

#[test]
fn a_question_is_asked_answered_and_taken_down_and_use_is_listed() {
    let d = dir();
    let path = d.join("touchstone.sock");
    // The shell first: it waits for a broker that isn't there yet.
    let rx = listen(path.clone());
    thread::sleep(Duration::from_millis(200));
    assert!(rx.try_recv().is_err(), "nothing to say without a broker");
    let broker = Broker::start(&d);
    assert_eq!(next(&rx), Msg::InUse(Vec::new()));

    let mut gate = Client::connect(&path, "gate").unwrap();
    let app = "org.example.huddle";
    let id = gate
        .send(Request::Check {
            subject: Subject::Portal(app.into()),
            permission: Permission::Camera,
            app_words: Some("Join\u{202e} the call".into()),
        })
        .unwrap();
    let Msg::Ask(q) = next(&rx) else { panic!("no question") };
    assert_eq!((q.app.as_str(), q.permission), (app, Permission::Camera));
    assert_eq!(q.app_words.as_deref(), Some("Join the call"));
    // Nobody sees this app close, so nothing is offered "while open".
    assert_eq!(q.terms, [Term::Once, Term::Always]);

    // Too soon is refused, and the question stays.
    let allow = Request::Answer { question: q.id, nonce: q.nonce, allow: Some(Term::Once) };
    assert!(request(&path, allow.clone()).unwrap_err().contains("too soon"));
    thread::sleep(Duration::from_millis(ARM_MS + 100));
    assert_eq!(request(&path, allow).unwrap(), Reply::Ok);
    assert_eq!(next(&rx), Msg::Withdrawn(q.id));
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(true));

    let use_it = Request::InUse { subject: Subject::Portal(app.into()), permission: Permission::Camera, on: true };
    gate.request(use_it).unwrap();
    let Msg::InUse(uses) = next(&rx) else { panic!("no use") };
    assert_eq!(uses[0].app.as_str(), app);
    let stop = Request::Stop { app: uses[0].app.clone(), permission: Permission::Camera, close_app: false };
    assert!(matches!(request(&path, stop).unwrap(), Reply::Changed(_)));
    // Taken back, and listed as ending until its gate says it is over.
    let Msg::InUse(uses) = next(&rx) else { panic!("no use") };
    assert!(uses[0].ending);
    let over = Request::InUse { subject: Subject::Portal(app.into()), permission: Permission::Camera, on: false };
    gate.request(over).unwrap();
    assert_eq!(next(&rx), Msg::InUse(Vec::new()));

    // The broker goes, and comes back.
    drop(broker);
    assert_eq!(next(&rx), Msg::Disconnected);
    std::fs::remove_file(&path).unwrap();
    let _again = Broker::start(&d);
    assert_eq!(next(&rx), Msg::InUse(Vec::new()));
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn a_locked_screen_withdraws_the_question() {
    let d = dir();
    let path = d.join("touchstone.sock");
    let _broker = Broker::start(&d);
    let rx = listen(path.clone());
    assert_eq!(next(&rx), Msg::InUse(Vec::new()));
    let mut gate = Client::connect(&path, "gate").unwrap();
    let id = gate
        .send(Request::Check { subject: Subject::Portal("org.example.reel".into()), permission: Permission::Screen, app_words: None })
        .unwrap();
    let Msg::Ask(q) = next(&rx) else { panic!("no question") };
    assert!(!q.terms.contains(&Term::Always));
    gate.send(Request::Locked(true)).unwrap();
    assert_eq!(next(&rx), Msg::Withdrawn(q.id));
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(false));
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn a_share_is_a_picker_and_the_choice_reaches_the_gate() {
    let d = dir();
    let path = d.join("touchstone.sock");
    let _broker = Broker::start(&d);
    let rx = listen(path.clone());
    assert_eq!(next(&rx), Msg::InUse(Vec::new()));
    let mut gate = Client::connect(&path, "gate").unwrap();
    let id = gate.send(Request::Share { subject: Subject::Portal("org.example.reel".into()), types: 3 }).unwrap();
    let window = Source { id: "window:a1".into(), window: true, title: "Slides".into(), app: "org.example.slides".into(), preview: None };
    // The compositor's answer; the broker numbers its lists from 1.
    let second = Source { id: "window:b2".into(), ..window.clone() };
    gate.send(Request::Sources { request: 1, sources: vec![window.clone(), second.clone()] }).unwrap();
    let Msg::Ask(q) = next(&rx) else { panic!("no question") };
    assert_eq!((q.permission, q.terms.clone(), q.pick.clone()), (Permission::Screen, vec![Term::Once], vec![window, second]));
    gate.send(Request::SourceGone { source: "window:b2".into() }).unwrap();
    assert_eq!(next(&rx), Msg::SourceGone("window:b2".into()));
    let choose = Request::Choose { question: q.id, nonce: q.nonce, source: "window:a1".into() };
    assert!(request(&path, choose.clone()).unwrap_err().contains("too soon"));
    thread::sleep(Duration::from_millis(ARM_MS + 100));
    assert_eq!(request(&path, choose).unwrap(), Reply::Ok);
    assert_eq!(next(&rx), Msg::Withdrawn(q.id));
    assert_eq!(gate.wait(id).unwrap(), Reply::Picked(Some("window:a1".into())));
    let _ = std::fs::remove_dir_all(&d);
}

/// A broker that greets and then hangs up, or talks nonsense, is not
/// hammered: the next try waits for a new socket.
#[test]
fn a_broker_that_drops_us_is_not_hammered() {
    let d = dir();
    let path = d.join("touchstone.sock");
    let listener = UnixListener::bind(&path).unwrap();
    let count = std::sync::Arc::new(AtomicUsize::new(0));
    let seen = count.clone();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut s) = stream else { return };
            seen.fetch_add(1, Ordering::SeqCst);
            let _: Result<ClientMsg, _> = read_frame(&mut s);
            let _ = write_frame(&mut s, &ServerMsg::Welcome { version: 1, token: 7 });
            let _: Result<ClientMsg, _> = read_frame(&mut s);
            let _ = s.write_all(&[255, 255, 255, 127]);
        }
    });
    let rx = listen(path.clone());
    assert_eq!(next(&rx), Msg::Disconnected);
    thread::sleep(Duration::from_millis(500));
    assert_eq!(count.load(Ordering::SeqCst), 1);
    let _ = std::fs::remove_dir_all(&d);
}
