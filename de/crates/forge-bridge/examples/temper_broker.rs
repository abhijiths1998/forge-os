//! A private Touchstone broker for Temper's tests and pictures: the real
//! engine and protocol, trusting one program as its Admin.
//!
//!   temper_broker DIR ADMIN_BINARY [seed] [broken] [running:APP]… [until-eof]
//!
//! Everything (socket, store, log) is in DIR, never the session's own. The
//! password is "hunter2"; the portals' store is kept in memory.

use std::{
    collections::HashMap,
    io::{self, Read},
    path::PathBuf,
    sync::Mutex,
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use touchstone::{
    clock::SystemClock,
    engine::{Engine, Launch},
    ipc::{Client, Request, Role},
    log::{Entry, Log, Outcome},
    password::PasswordCheck,
    portal_store::PortalStore,
    server::{Roles, Server},
    store::Store,
    types::{AppId, Permission},
};

struct Stub;
impl PasswordCheck for Stub {
    fn check(&self, password: &[u8]) -> bool {
        password == b"hunter2"
    }
}

#[derive(Default)]
struct Memory(Mutex<HashMap<(Permission, AppId), String>>);
impl PortalStore for Memory {
    fn get(&self, p: Permission, app: &AppId) -> io::Result<Option<String>> {
        Ok(self.0.lock().unwrap().get(&(p, app.clone())).cloned())
    }
    fn set(&self, p: Permission, app: &AppId, value: &str) -> io::Result<()> {
        self.0.lock().unwrap().insert((p, app.clone()), value.into());
        Ok(())
    }
}

const STORE: &str = r#"{"version": 1, "apps": {
  "org.example.huddle": {"name": "Huddle", "downloaded": false, "packaged": true, "grants": {"camera": "always", "microphone": "always", "network": "always"}},
  "org.example.darkroom": {"name": "Darkroom", "grants": {"files:pictures": "always"}},
  "org.example.pastebuddy": {"name": "PasteBuddy", "downloaded": true, "grants": {"network": "never"}},
  "file.Reel_AppImage.h0123456789abcdef": {"name": "Reel", "downloaded": true}
}}"#;

fn seed(dir: &std::path::Path) {
    std::fs::write(dir.join("permissions.json"), STORE).unwrap();
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs();
    let entry = |ago: u64, app: &str, what: &str, outcome| Entry { at: now - ago, app: AppId::new(app).unwrap(), what: what.parse().unwrap(), outcome };
    let day = 24 * 3600;
    // Oldest first, as the broker writes them.
    let log = [
        entry(3 * day, "org.example.darkroom", "files:pictures", Outcome::Allowed),
        entry(day + 120, "org.example.draw", "screen", Outcome::Used(125)),
        entry(day, "org.example.pastebuddy", "location", Outcome::Blocked),
        entry(900, "org.example.huddle", "camera", Outcome::Used(840)),
        entry(899, "org.example.huddle", "microphone", Outcome::Used(840)),
        entry(240, "org.example.pastebuddy", "network", Outcome::Blocked),
        entry(120, "org.example.pastebuddy", "clipboard", Outcome::Blocked),
    ];
    std::fs::write(dir.join("activity.json"), serde_json::to_vec(&log).unwrap()).unwrap();
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [dir, admin, rest @ ..] = args.as_slice() else { panic!("temper_broker DIR ADMIN_BINARY …") };
    let dir = PathBuf::from(dir);
    std::fs::create_dir_all(&dir).unwrap();
    let admin = PathBuf::from(admin).canonicalize().expect("the admin's binary");
    let me = std::env::current_exe().unwrap();
    if rest.iter().any(|a| a == "seed") {
        seed(&dir);
    }
    if rest.iter().any(|a| a == "broken") {
        std::fs::write(dir.join("permissions.json"), "not a store").unwrap();
    }
    let engine = Engine::new(
        Store::open(&dir.join("permissions.json")),
        Log::open(&dir.join("activity.json"), 0),
        Box::new(SystemClock::default()),
        Box::new(Memory::default()),
        Box::new(Stub),
    );
    let socket = dir.join("touchstone.sock");
    let roles = Roles(vec![(admin, Role::Admin), (me, Role::Launcher)]);
    let mut server = Server::bind(&socket, roles, engine).unwrap();
    thread::spawn(move || server.run(None).unwrap());

    // "Running" apps: a launcher connection that stays open.
    let mut held = Vec::new();
    for id in rest.iter().filter_map(|a| a.strip_prefix("running:")) {
        let mut launcher = Client::connect(&socket, "launcher").unwrap();
        let app = AppId::new(id).expect("an app id");
        let name = id.rsplit('.').next().unwrap().to_string();
        let launch = Launch { app, name, downloaded: false, contained_by_default: true, force_contained: false };
        launcher.request(Request::Register(launch)).unwrap();
        held.push(launcher);
    }
    println!("ready");
    if rest.iter().any(|a| a == "until-eof") {
        // The test that started this is gone.
        let _ = io::stdin().read_to_end(&mut Vec::new());
    } else {
        loop {
            thread::sleep(Duration::from_secs(3600));
        }
    }
}
