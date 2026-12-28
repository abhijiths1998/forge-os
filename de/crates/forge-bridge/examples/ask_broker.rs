//! A private Touchstone broker for pictures of the shell (tools/shot.sh
//! --stub): the real engine and protocol, trusting one shell binary as its
//! Prompter, with this program as the gate that asks.
//!
//!   ask_broker SHELL_BINARY [use:APP:PERMISSION]… [ask:APP:PERMISSION[:WORDS]]…
//!     [share:APP:TITLE|TITLE…[:PREVIEWS]]
//!
//! APP is `org.example.<name>`; the name shown is <name>, capitalised.
//! `churn:N` puts a question up and takes it down N times, at uneven intervals,
//! so the shell makes and destroys its surface over and over.
//! `held:APP:PERMISSION` asks, waits for the answer however long, and prints it.
//! `wait:SECONDS` pauses before the next one. `share` raises the picker (only
//! one a run): a screen and a window per title, with PREVIEWS/<n>.png beside
//! them if there; the app `host` is a program that isn't boxed.

use std::{
    path::{Path, PathBuf},
    thread,
    time::Duration,
};

use touchstone::{
    clock::SystemClock,
    engine::{Engine, Source},
    ipc::{Client, Request, Role, Subject},
    log::Log,
    password::PasswordCheck,
    portal_store::NoPortalStore,
    server::{Roles, Server},
    store::Store,
};

struct No;
impl PasswordCheck for No {
    fn check(&self, _: &[u8]) -> bool {
        false
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let shell = PathBuf::from(&args[0]).canonicalize().expect("the shell's binary");
    let me = std::env::current_exe().unwrap();
    let runtime = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").expect("XDG_RUNTIME_DIR"));
    // Never the session's own.
    assert!(std::env::var_os("FORGE_SHOT_ID").is_some(), "only inside tools/shot.sh");
    let dir = runtime.join("ask-broker");
    std::fs::create_dir_all(&dir).unwrap();

    let apps: Vec<String> = args[1..]
        .iter()
        .filter(|a| !a.starts_with("wait:") && !a.starts_with("churn:") && !a.starts_with("share:host:"))
        .filter_map(|a| a.split(':').nth(1))
        .map(|id| {
            let last = id.rsplit('.').next().unwrap();
            let name = format!("{}{}", last[..1].to_uppercase(), &last[1..]);
            format!("\"{id}\": {{\"name\": \"{name}\"}}")
        })
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .collect();
    std::fs::write(dir.join("permissions.json"), format!("{{\"version\": 1, \"apps\": {{{}}}}}", apps.join(","))).unwrap();

    let engine = Engine::new(
        Store::open(&dir.join("permissions.json")),
        Log::open(&dir.join("activity.json"), 0),
        Box::new(SystemClock::default()),
        Box::new(NoPortalStore),
        Box::new(No),
    );
    let socket = runtime.join("touchstone.sock");
    let mut server = Server::bind(&socket, Roles(vec![(shell, Role::Prompter), (me, Role::Gate)]), engine).unwrap();
    thread::spawn(move || server.run(None).unwrap());

    let mut gates = Vec::new();
    for arg in &args[1..] {
        if let Some(secs) = arg.strip_prefix("wait:") {
            thread::sleep(Duration::from_secs(secs.parse().expect("seconds")));
            continue;
        }
        if let Some(cycles) = arg.strip_prefix("churn:") {
            churn(&socket, cycles.parse().expect("cycles"));
            continue;
        }
        // "held:APP:PERMISSION": asks and waits for the answer, to be printed.
        if let Some(what) = arg.strip_prefix("held:") {
            let (app, permission) = what.split_once(':').expect("held:APP:PERMISSION");
            let subject = Subject::Portal(app.to_string());
            let permission = permission.parse().expect("a permission");
            let mut gate = Client::connect(&socket, "gate").unwrap();
            thread::spawn(move || {
                loop {
                    let asked = std::time::Instant::now();
                    let reply = gate.request(Request::Check { subject: subject.clone(), permission, app_words: None });
                    // Refused at once until the shell is there to ask.
                    if asked.elapsed() > Duration::from_secs(1) {
                        println!("answered {reply:?}");
                        break;
                    }
                    thread::sleep(Duration::from_millis(200));
                }
            });
            continue;
        }
        if let Some(share_args) = arg.strip_prefix("share:") {
            gates.push(share(&socket, share_args));
            continue;
        }
        let mut part = arg.splitn(4, ':');
        let (what, app, permission) = (part.next().unwrap(), part.next().unwrap(), part.next().unwrap());
        // "files:pictures" comes as "files-pictures".
        let permission = permission.replacen('-', ":", 1).parse().expect("a permission");
        let words = part.next().map(str::to_string);
        let subject = Subject::Portal(app.to_string());
        let mut gate = Client::connect(&socket, "gate").unwrap();
        if what == "use" {
            gate.request(Request::InUse { subject, permission, on: true }).unwrap();
        } else {
            // Refused at once until the shell is there to ask.
            gate.stream().set_read_timeout(Some(Duration::from_millis(400))).unwrap();
            while gate.request(Request::Check { subject: subject.clone(), permission, app_words: words.clone() }).is_ok() {
                thread::sleep(Duration::from_millis(200));
            }
        }
        gates.push(gate);
    }
    loop {
        thread::park();
    }
}

fn churn(socket: &Path, cycles: u32) {
    let mut gate = Client::connect(socket, "gate").unwrap();
    // Uneven, so the surface comes and goes at every point of a frame.
    let mut n: u64 = 0x2545_f491_4f6c_dd1d;
    let mut pause = |most: u64| {
        n ^= n << 13;
        n ^= n >> 7;
        n ^= n << 17;
        thread::sleep(Duration::from_millis(n % most));
    };
    for i in 0..cycles {
        let subject = Subject::Portal(format!("org.example.churn{i}"));
        let check = Request::Check { subject, permission: "camera".parse().unwrap(), app_words: None };
        gate.send(check).unwrap();
        pause(250);
        gate.send(Request::Locked(true)).unwrap();
        pause(60);
        gate.send(Request::Locked(false)).unwrap();
        pause(120);
        if i % 50 == 49 {
            println!("churned {}", i + 1);
        }
    }
    // Wait until the broker has read all of it: what is asked next comes on
    // another connection, and a lock still on its way here would deny it.
    gate.request(Request::Locked(false)).unwrap();
}

/// The portal asking to share, and the compositor's list of what there is.
fn share(socket: &Path, args: &str) -> Client {
    let mut part = args.splitn(3, ':');
    let (app, titles, previews) = (part.next().unwrap(), part.next().expect("titles"), part.next());
    let app = if app == "host" { String::new() } else { app.to_string() };
    let preview = |n: usize| previews.map(|dir| format!("{dir}/{n}.png")).filter(|p| Path::new(p).exists());
    let mut sources = vec![Source { id: "screen:eDP-1".into(), window: false, title: "eDP-1".into(), app: String::new(), preview: preview(0) }];
    sources.extend(titles.split('|').enumerate().map(|(i, title)| Source {
        id: format!("window:{i}"),
        window: true,
        title: title.into(),
        app: "org.example.slides".into(),
        preview: preview(i + 1),
    }));
    let mut gate = Client::connect(socket, "gate").unwrap();
    // Refused at once until the shell is there to ask.
    gate.stream().set_read_timeout(Some(Duration::from_millis(400))).unwrap();
    while gate.request(Request::Share { subject: Subject::Portal(app.clone()), types: 3 }).is_ok() {
        thread::sleep(Duration::from_millis(200));
    }
    // The first list this broker asked for.
    gate.send(Request::Sources { request: 1, sources }).unwrap();
    gate
}
