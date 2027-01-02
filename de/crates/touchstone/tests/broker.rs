//! The broker over its socket: who may ask what, questions that wait, and
//! silence when nothing happens.

mod common;

use common::*;
use touchstone::{
    Paths,
    clock::ManualClock,
    engine::{ARM_MS, GRACE_MS, Launch, TIMEOUT_MS},
    ipc::{Client, ClientMsg, Event, PROTOCOL_VERSION, Reply, Request, Role, Secret, ServerMsg, Subject},
    types::{Effect, Kind, Origin, Permission as P, Setting, Term},
};

fn start(paths: &Paths, clock: &ManualClock, roles: Vec<(std::path::PathBuf, Role)>) -> Broker {
    Broker::start(paths, engine(paths, clock, Box::new(FakePortal::default())), roles)
}

fn check(c: &mut Client, id: &str) -> u32 {
    c.send(Request::Check { subject: Subject::Portal(id.into()), permission: P::Camera, app_words: None }).unwrap()
}

fn ask(c: &mut Client) -> touchstone::engine::Question {
    loop {
        if let Event::Ask(q) = c.next_event().unwrap() {
            return q;
        }
    }
}

#[test]
fn rule_01_and_03_a_question_goes_to_the_prompter_and_back() {
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let broker = start(&s.paths, &clock, my_roles());
    let mut gate = broker.client("gate");
    // Nobody to draw it yet.
    let id = check(&mut gate, "org.x.a");
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(false));

    let mut shell = broker.client("shell");
    shell.subscribe().unwrap();
    shell.request(Request::Apps).unwrap();
    let id = check(&mut gate, "org.x.b");
    let q = ask(&mut shell);
    let early = shell.request(Request::Answer { question: q.id, nonce: q.nonce, allow: Some(Term::Once) });
    assert!(early.unwrap_err().to_string().contains("too soon"));
    clock.advance_ms(ARM_MS);
    shell.request(Request::Answer { question: q.id, nonce: q.nonce, allow: Some(Term::Once) }).unwrap();
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(true));

    // Time-out, then a prompter that disappears.
    let id = check(&mut gate, "org.x.c");
    ask(&mut shell);
    clock.advance_ms(TIMEOUT_MS);
    shell.request(Request::Apps).unwrap();
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(false));
    // A shell that restarts is asked again, with a new nonce.
    let id = check(&mut gate, "org.x.d");
    let before = ask(&mut shell);
    drop(shell);
    let mut shell = broker.client("shell");
    // A question that never comes back is a failure, not a hang.
    shell.stream().set_read_timeout(Some(std::time::Duration::from_secs(10))).unwrap();
    shell.subscribe().unwrap();
    let after = ask(&mut shell);
    assert_eq!((after.id, after.app.clone()), (before.id, before.app));
    assert_ne!(after.nonce, before.nonce);
    clock.advance_ms(ARM_MS);
    let old = Request::Answer { question: after.id, nonce: before.nonce, allow: Some(Term::Once) };
    assert!(shell.request(old).is_err());
    shell.request(Request::Answer { question: after.id, nonce: after.nonce, allow: Some(Term::Once) }).unwrap();
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(true));
    // One that stays away is a "no".
    let id = check(&mut gate, "org.x.e");
    ask(&mut shell);
    drop(shell);
    // Two round trips: the broker has then seen the shell go.
    let mut admin = broker.client("admin");
    admin.request(Request::Apps).unwrap();
    admin.request(Request::Apps).unwrap();
    clock.advance_ms(GRACE_MS);
    admin.request(Request::Apps).unwrap();
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(false));

    let id = gate.send(Request::Check { subject: Subject::Instance("made-up".into()), permission: P::Camera, app_words: None }).unwrap();
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(false));
}

#[test]
fn rule_02_only_the_right_program_may_ask_or_answer() {
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let me = std::env::current_exe().unwrap();
    let broker = start(&s.paths, &clock, vec![(me, Role::Prompter)]);
    let mut c = broker.client("impostor");
    let launch = Launch { app: app("org.x.a"), name: "A".into(), downloaded: false, contained_by_default: true, force_contained: false };
    for req in [
        Request::Register(launch),
        Request::Check { subject: Subject::Portal(String::new()), permission: P::Camera, app_words: None },
        Request::Set { app: app("org.x.a"), permission: P::Camera, setting: Setting::Always },
        Request::ResetStore,
    ] {
        assert!(c.request(req).unwrap_err().to_string().contains("may not"));
    }
    // And a program with no role at all gets nowhere.
    drop(broker);
    let broker = start(&s.paths, &clock, Vec::new());
    assert!(broker.client("nobody").request(Request::Apps).is_err());
}

/// The trick a path check alone falls for: connect, let another process write
/// on the same socket (and `exec` something trusted meanwhile).
#[test]
fn rule_02_another_process_cannot_use_a_trusted_connection() {
    use std::{os::fd::OwnedFd, process::Command};
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let broker = start(&s.paths, &clock, my_roles());
    // A trusted connection, by hand so that the test holds its token.
    let hello = || {
        let mut c = std::os::unix::net::UnixStream::connect(&broker.socket).unwrap();
        forge_ipc::write_frame(&mut c, &ClientMsg::Hello { name: "x".into(), version: PROTOCOL_VERSION }).unwrap();
        let ServerMsg::Welcome { token, .. } = forge_ipc::read_frame(&mut c).unwrap() else { panic!() };
        (c, token)
    };
    let request = |token| ClientMsg::Request { id: 1, token, req: Request::Apps };
    let (mut c, token) = hello();
    forge_ipc::write_frame(&mut c, &request(token)).unwrap();
    assert!(forge_ipc::read_frame::<_, ServerMsg>(&mut c).is_ok(), "the connection works for its owner");
    // Now a child writes the very same, correct request on it.
    let frame = s.root.join("frame");
    std::fs::write(&frame, forge_ipc::encode(&request(token)).unwrap()).unwrap();
    let socket: OwnedFd = c.try_clone().unwrap().into();
    assert!(Command::new("cat").arg(&frame).stdout(socket).status().unwrap().success());
    // No reply: the broker hangs up on the whole connection.
    assert!(forge_ipc::read_frame::<_, ServerMsg>(&mut c).is_err());

    // And without the token handed out after the check, nothing is heard.
    let (mut c, token) = hello();
    forge_ipc::write_frame(&mut c, &request(token ^ 1)).unwrap();
    assert!(forge_ipc::read_frame::<_, ServerMsg>(&mut c).is_err());
}

#[test]
fn rule_07_the_socket_is_private_and_one_broker() {
    use std::os::unix::fs::MetadataExt;
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let broker = start(&s.paths, &clock, my_roles());
    assert_eq!(std::fs::metadata(&broker.socket).unwrap().mode() & 0o777, 0o600);
    let second = touchstone::server::Server::bind(
        &broker.socket,
        touchstone::server::Roles(Vec::new()),
        engine(&s.paths, &clock, Box::new(FakePortal::default())),
    );
    assert!(second.is_err());
    // Rubbish and huge frames only cost the sender its connection.
    use std::io::{Read, Write};
    let mut raw = std::os::unix::net::UnixStream::connect(&broker.socket).unwrap();
    raw.write_all(&u32::MAX.to_le_bytes()).unwrap();
    assert_eq!(raw.read(&mut [0; 8]).unwrap(), 0);
    broker.client("still-there").request(Request::Apps).unwrap();
}

#[test]
fn rule_10_an_idle_broker_never_wakes() {
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let broker = start(&s.paths, &clock, my_roles());
    let mut shell = broker.client("shell");
    shell.subscribe().unwrap();
    shell.request(Request::Apps).unwrap();
    // How often the broker's thread has gone to sleep and been woken.
    let switches = || -> Vec<(String, u64)> {
        std::fs::read_dir("/proc/self/task")
            .unwrap()
            .flatten()
            .filter_map(|t| {
                let status = std::fs::read_to_string(t.path().join("status")).ok()?;
                let line = status.lines().find_map(|l| l.strip_prefix("voluntary_ctxt_switches:"))?;
                let wchan = std::fs::read_to_string(t.path().join("wchan")).ok()?;
                let ours = std::fs::read_to_string(t.path().join("comm")).ok()?.trim() == broker.thread_name;
                (ours && wchan.contains("poll")).then(|| (t.file_name().to_string_lossy().into_owned(), line.trim().parse().unwrap()))
            })
            .collect()
    };
    std::thread::sleep(std::time::Duration::from_millis(100));
    let before = switches();
    assert!(!before.is_empty(), "the broker thread sleeps in poll");
    std::thread::sleep(std::time::Duration::from_millis(600));
    assert_eq!(switches(), before);
}

/// A launcher may ask for the box it started (the microphone, through its
/// sound filter) and for nothing else.
#[test]
fn rule_02_a_launcher_asks_only_for_its_own_box() {
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let me = std::env::current_exe().unwrap();
    let broker = start(&s.paths, &clock, vec![(me, Role::Launcher)]);
    let mut launcher = broker.client("run");
    let launch = Launch { app: app("org.x.a"), name: "A".into(), downloaded: false, contained_by_default: true, force_contained: false };
    let Reply::Registered { instance, grants } = launcher.request(Request::Register(launch)).unwrap() else { panic!() };
    // Installed, so the network is on; graphics too.
    assert!(grants.network && grants.gpu);
    let ask = |i: &str| Request::Check { subject: Subject::Instance(i.into()), permission: P::Microphone, app_words: None };
    // Its second connection, as the sound filter makes.
    let mut sound = broker.client("sound");
    assert_eq!(sound.request(ask(&instance)).unwrap(), Reply::Decision(false), "nobody to ask: no");
    assert!(sound.request(ask("another")).unwrap_err().to_string().contains("may not"));
    let other = Request::Check { subject: Subject::Portal("org.x.a".into()), permission: P::Microphone, app_words: None };
    assert!(sound.request(other).unwrap_err().to_string().contains("may not"));

    let launch = Launch { app: app("org.x.got"), name: "G".into(), downloaded: true, contained_by_default: true, force_contained: false };
    let Reply::Registered { grants, .. } = broker.client("run2").request(Request::Register(launch)).unwrap() else { panic!() };
    assert!(!grants.network, "a downloaded file starts without the network");
}

/// Rules 5 and 6: nothing says a stream stopped before its gate does, and the
/// question says where the app came from, with "while open" only for an app
/// that can be seen to close.
#[test]
fn rule_05_stop_says_now_only_once_the_stream_is_over() {
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let mut roles = my_roles();
    roles.push((std::env::current_exe().unwrap(), Role::Launcher));
    let broker = start(&s.paths, &clock, roles);
    let mut shell = broker.client("shell");
    shell.subscribe().unwrap();
    shell.request(Request::Apps).unwrap();
    let mut gate = broker.client("gate");
    let id = app("org.x.boxed");

    let portal = check(&mut gate, "org.x.flat");
    let q = ask(&mut shell);
    assert_eq!((q.origin, q.terms), (Origin::Flatpak, vec![Term::Once, Term::Always]), "no while open without an instance");
    clock.advance_ms(ARM_MS);
    let while_open = Request::Answer { question: q.id, nonce: q.nonce, allow: Some(Term::WhileOpen) };
    assert!(shell.request(while_open).is_err());
    shell.request(Request::Answer { question: q.id, nonce: q.nonce, allow: None }).unwrap();
    assert_eq!(gate.wait(portal).unwrap(), Reply::Decision(false));

    let launch = Launch { app: id.clone(), name: "B".into(), downloaded: true, contained_by_default: true, force_contained: false };
    let mut run = broker.client("run");
    run.request(Request::Register(launch)).unwrap();

    let subject = Subject::Portal(id.as_str().into());
    let on = |on| Request::InUse { subject: subject.clone(), permission: P::Screen, on };
    let stop = Request::Stop { app: id.clone(), permission: P::Screen, close_app: false };
    let ending = |shell: &mut Client| loop {
        if let Event::InUse(uses) = shell.next_event().unwrap() {
            if uses.first().is_some_and(|u| u.ending) {
                return uses.len();
            }
        }
    };

    // The gate confirms: now.
    gate.request(on(true)).unwrap();
    let mut admin = broker.client("admin");
    let stopped = admin.send(stop.clone()).unwrap();
    assert_eq!(ending(&mut shell), 1, "still listed, as ending");
    gate.request(on(false)).unwrap();
    assert_eq!(admin.wait(stopped).unwrap(), Reply::Changed(Effect::Now));

    // It says nothing: not now, and the dot stays.
    gate.request(on(true)).unwrap();
    assert_eq!(admin.request(stop.clone()).unwrap(), Reply::Changed(Effect::NeedsRestart));
    // What the dot shows now: the last of everything said so far.
    let listed = |shell: &mut Client| {
        shell.backlog.clear();
        shell.subscribe().unwrap();
        shell.request(Request::Apps).unwrap();
        let last = shell.backlog.iter().rev().find_map(|e| match e {
            Event::InUse(uses) => Some(uses.len()),
            _ => None,
        });
        last.expect("a subscriber is told what is in use")
    };
    // A gate that goes away takes its streams with it.
    drop(gate);
    let mut left = 1;
    for _ in 0..50 {
        left = listed(&mut shell);
        if left == 0 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    assert_eq!(left, 0);

    // A program that has exited can still be reported done.
    let mut gate = broker.client("gate");
    let mut child = std::process::Command::new("sleep").arg("30").spawn().unwrap();
    let screen = |on| Request::InUse { subject: Subject::Pid(child.id() as i32), permission: P::Screen, on };
    let (begin, end) = (screen(true), screen(false));
    gate.request(begin).unwrap();
    assert_eq!(listed(&mut shell), 1);
    child.kill().unwrap();
    child.wait().unwrap();
    gate.request(end).unwrap();
    assert_eq!(listed(&mut shell), 0);
}

#[test]
fn rule_08_over_the_socket_a_record_without_a_launch_takes_the_password() {
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let broker = start(&s.paths, &clock, my_roles());
    let mut shell = broker.client("shell");
    shell.subscribe().unwrap();
    shell.request(Request::Apps).unwrap();
    let mut admin = broker.client("admin");
    let full = |id: &str| Request::SetKind { app: app(id), kind: Kind::Full, password: None };
    let asks = [
        ("org.b.set", Request::Set { app: app("org.b.set"), permission: P::Network, setting: Setting::Always }),
        ("org.b.flags", Request::SetFlags { app: app("org.b.flags"), x11: false, userns: false, gpu: true }),
        ("org.b.all", Request::TakeEverything { app: app("org.b.all") }),
        ("org.b.boxed", Request::SetKind { app: app("org.b.boxed"), kind: Kind::Contained, password: None }),
    ];
    for (id, request) in asks {
        admin.request(request).unwrap();
        assert!(admin.request(full(id)).is_err(), "{id}");
    }
    let mut gate = broker.client("gate");
    let asked = check(&mut gate, "org.b.asked");
    let q = ask(&mut shell);
    shell.request(Request::Answer { question: q.id, nonce: q.nonce, allow: None }).unwrap();
    assert_eq!(gate.wait(asked).unwrap(), Reply::Decision(false));
    assert!(admin.request(full("org.b.asked")).is_err());
    let risks = Request::SetFlags { app: app("org.b.set"), x11: true, userns: false, gpu: true };
    assert!(admin.request(risks).is_err());
    let with = Request::SetRisks { app: app("org.b.set"), x11: true, userns: false, gpu: true, password: Some(Secret(b"sesame".to_vec())) };
    assert!(admin.request(with).is_ok());
}

#[test]
fn a_source_that_is_gone_cannot_be_chosen_and_an_unanswered_list_is_said() {
    use touchstone::engine::Source;
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let broker = start(&s.paths, &clock, my_roles());
    let mut shell = broker.client("shell");
    shell.subscribe().unwrap();
    shell.request(Request::Apps).unwrap();
    let mut gate = broker.client("gate");
    let share = |c: &mut Client| c.send(Request::Share { subject: Subject::Portal("org.x.a".into()), types: 3 }).unwrap();
    let windows = ["window:1", "window:2"].map(|id| Source { id: id.into(), window: true, ..Default::default() });

    // The compositor never says what there is: nothing shared, and the shell
    // is told.
    let id = share(&mut gate);
    assert_eq!(gate.wait(id).unwrap(), Reply::Picked(None));
    while shell.next_event().unwrap() != Event::ShareFailed {}

    // The broker numbers its lists from 1.
    let id = share(&mut gate);
    gate.send(Request::Sources { request: 2, sources: windows.to_vec() }).unwrap();
    let q = ask(&mut shell);
    gate.send(Request::SourceGone { source: "window:1".into() }).unwrap();
    while shell.next_event().unwrap() != (Event::SourceGone { source: "window:1".into() }) {}
    clock.advance_ms(ARM_MS);
    let choose = |source: &str| Request::Choose { question: q.id, nonce: q.nonce, source: source.into() };
    assert!(shell.request(choose("window:1")).unwrap_err().to_string().contains("isn't there"));
    // The last one goes: the question with it.
    gate.send(Request::SourceGone { source: "window:2".into() }).unwrap();
    while shell.next_event().unwrap() != Event::Withdrawn(q.id) {}
    assert!(shell.request(choose("window:2")).is_err());
    assert_eq!(gate.wait(id).unwrap(), Reply::Picked(None));
}

/// Programs waiting for the broker connect the moment its socket appears. One
/// that does is heard, never dropped for having been too quick.
#[test]
fn whoever_connects_the_moment_the_socket_appears_is_greeted() {
    for _ in 0..200 {
        let s = Sandbox::new();
        let socket = s.paths.socket();
        let eager = std::thread::spawn(move || loop {
            match Client::connect(&socket, "eager") {
                Ok(_) => break None,
                // Not there, or not listening yet.
                Err(e) if e.to_string().contains("No such file") || e.to_string().contains("refused") => {}
                Err(e) => break Some(e.to_string()),
            }
        });
        let _broker = start(&s.paths, &ManualClock::at(NOON), my_roles());
        assert_eq!(eager.join().unwrap(), None);
    }
}

#[test]
fn only_an_admin_may_forget_an_app_and_its_data_stays() {
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let me = std::env::current_exe().unwrap();
    let a = app("org.x.a");
    let forget = || Request::Forget { app: a.clone() };
    let broker = start(&s.paths, &clock, vec![(me.clone(), Role::Prompter), (me.clone(), Role::Gate)]);
    assert!(broker.client("shell").request(forget()).unwrap_err().to_string().contains("may not"));
    drop(broker);
    let broker = start(&s.paths, &clock, vec![(me, Role::Admin)]);
    let mut admin = broker.client("admin");
    admin.request(Request::Set { app: a.clone(), permission: P::Camera, setting: Setting::Always }).unwrap();
    assert_eq!(admin.request(forget()).unwrap(), Reply::Forgotten { data_kept: None });
    std::fs::create_dir_all(s.paths.app_home(&a)).unwrap();
    std::fs::write(s.paths.app_home(&a).join("saved"), "work").unwrap();
    let kept = s.paths.app_home(&a).to_string_lossy().into_owned();
    assert_eq!(admin.request(forget()).unwrap(), Reply::Forgotten { data_kept: Some(kept) });
    assert!(s.paths.app_home(&a).join("saved").exists(), "the data is not the broker's to delete");
    let Reply::Apps { apps, .. } = admin.request(Request::Apps).unwrap() else { panic!() };
    assert!(apps.is_empty(), "{apps:?}");
}

/// The old shell's socket can outlive it: a program it was just starting
/// still holds a copy. The new shell's questions are new all the same.
#[test]
fn rule_03_a_new_shell_gets_new_questions_while_the_old_socket_lingers() {
    let s = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let broker = start(&s.paths, &clock, my_roles());
    let mut gate = broker.client("gate");
    let mut shell = broker.client("shell");
    shell.subscribe().unwrap();
    shell.request(Request::Apps).unwrap();
    let id = check(&mut gate, "org.x.a");
    let before = ask(&mut shell);
    clock.advance_ms(ARM_MS);
    let lingering = shell.stream().try_clone().unwrap();
    drop(shell);

    let mut shell = broker.client("shell");
    shell.stream().set_read_timeout(Some(std::time::Duration::from_secs(10))).unwrap();
    shell.subscribe().unwrap();
    let after = ask(&mut shell);
    assert_eq!(after.id, before.id);
    assert_ne!(after.nonce, before.nonce);
    // Just drawn, so it takes no answer yet.
    let answer = Request::Answer { question: after.id, nonce: after.nonce, allow: Some(Term::Once) };
    assert!(shell.request(answer.clone()).unwrap_err().to_string().contains("too soon"));
    clock.advance_ms(ARM_MS);
    // The old socket closing now changes nothing for the new shell.
    drop(lingering);
    shell.request(Request::Apps).unwrap();
    shell.request(answer).unwrap();
    assert_eq!(gate.wait(id).unwrap(), Reply::Decision(true));
}
