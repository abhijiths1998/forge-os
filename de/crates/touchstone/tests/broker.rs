//! The broker over its socket: who may ask what, questions that wait, and
//! silence when nothing happens.

mod common;

use common::*;
use touchstone::{
    Paths,
    clock::ManualClock,
    engine::{ARM_MS, Launch, TIMEOUT_MS},
    ipc::{Client, ClientMsg, Event, PROTOCOL_VERSION, Reply, Request, Role, ServerMsg, Subject},
    types::{Permission as P, Setting, Term},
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
    let id = check(&mut gate, "org.x.d");
    ask(&mut shell);
    drop(shell);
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
    // How often each of our threads has gone to sleep and been woken.
    let switches = || -> Vec<(String, u64)> {
        std::fs::read_dir("/proc/self/task")
            .unwrap()
            .flatten()
            .filter_map(|t| {
                let status = std::fs::read_to_string(t.path().join("status")).ok()?;
                let line = status.lines().find_map(|l| l.strip_prefix("voluntary_ctxt_switches:"))?;
                let wchan = std::fs::read_to_string(t.path().join("wchan")).ok()?;
                wchan.contains("poll").then(|| (t.file_name().to_string_lossy().into_owned(), line.trim().parse().unwrap()))
            })
            .collect()
    };
    std::thread::sleep(std::time::Duration::from_millis(100));
    let before = switches();
    assert!(!before.is_empty(), "the broker thread sleeps in poll");
    std::thread::sleep(std::time::Duration::from_millis(600));
    assert_eq!(switches(), before);
}
