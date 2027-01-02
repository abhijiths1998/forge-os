//! Test scaffolding: a throw-away user (home and XDG folders) that never
//! touches the real session, and a broker on its own thread.

#![allow(dead_code)]

use std::{
    collections::HashMap,
    io,
    os::fd::{AsRawFd, OwnedFd},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    thread::JoinHandle,
};

use touchstone::{
    Paths,
    clock::{Clock, ManualClock},
    engine::Engine,
    ipc::{Client, Role},
    log::Log,
    password::PasswordCheck,
    portal_store::PortalStore,
    server::{Roles, Server},
    store::Store,
    types::{AppId, Permission},
};

pub struct Sandbox {
    pub root: PathBuf,
    pub paths: Paths,
}

impl Sandbox {
    pub fn new() -> Sandbox {
        // Short, so that sockets fit in sun_path.
        let root = Path::new(env!("CARGO_MANIFEST_DIR"))
            .ancestors()
            .nth(2)
            .unwrap()
            .join("target/ts")
            .join(format!("{:08x}", touchstone::engine::random_u64() as u32));
        let paths = Paths {
            home: root.join("h"),
            runtime: root.join("r"),
            data: root.join("d"),
            state: root.join("s"),
            config: root.join("c"),
            data_dirs: vec![root.join("d")],
        };
        for d in [&paths.home, &paths.runtime, &paths.data, &paths.state, &paths.config] {
            std::fs::create_dir_all(d).unwrap();
        }
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&paths.runtime, std::fs::Permissions::from_mode(0o700)).unwrap();
        Sandbox { root, paths }
    }
}

impl Drop for Sandbox {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.root);
    }
}

/// The permission store, in memory. `fail` makes it unreachable.
#[derive(Clone, Default)]
pub struct FakePortal {
    pub values: Arc<Mutex<HashMap<(Permission, AppId), String>>>,
    pub fail: Arc<std::sync::atomic::AtomicBool>,
}

impl FakePortal {
    fn up(&self) -> io::Result<()> {
        if self.fail.load(std::sync::atomic::Ordering::SeqCst) { Err(io::Error::other("down")) } else { Ok(()) }
    }
    pub fn value(&self, p: Permission, app: &AppId) -> Option<String> {
        self.values.lock().unwrap().get(&(p, app.clone())).cloned()
    }
}

impl PortalStore for FakePortal {
    fn get(&self, p: Permission, app: &AppId) -> io::Result<Option<String>> {
        self.up()?;
        Ok(self.value(p, app))
    }
    fn set(&self, p: Permission, app: &AppId, value: &str) -> io::Result<()> {
        self.up()?;
        self.values.lock().unwrap().insert((p, app.clone()), value.into());
        Ok(())
    }
}

pub struct Secretly(pub &'static str);

impl PasswordCheck for Secretly {
    fn check(&self, password: &[u8]) -> bool {
        password == self.0.as_bytes()
    }
}

pub fn engine(paths: &Paths, clock: &ManualClock, portal: Box<dyn PortalStore>) -> Engine {
    let log = Log::open(&paths.log(), clock.unix());
    Engine::new(Store::open(&paths.store()), log, Box::new(clock.clone()), portal, Box::new(Secretly("sesame")))
}

/// 2026-12-28 12:00 UTC.
pub const NOON: u64 = 1_798_459_200;

pub struct Broker {
    stop: Option<OwnedFd>,
    thread: Option<JoinHandle<()>>,
    pub socket: PathBuf,
    /// Its thread's name, so a test can watch that one and no other test's.
    pub thread_name: String,
}

impl Broker {
    pub fn start(paths: &Paths, engine: Engine, roles: Vec<(PathBuf, Role)>) -> Broker {
        Broker::start_watching(paths, engine, roles, None)
    }

    /// Also watching a PipeWire graph, as the installed broker does.
    pub fn start_watching(paths: &Paths, engine: Engine, roles: Vec<(PathBuf, Role)>, pw_dump: Option<PathBuf>) -> Broker {
        let socket = paths.socket();
        let mut server = Server::bind(&socket, Roles(roles), engine).unwrap();
        server.set_homes(paths.homes());
        if let Some(command) = pw_dump {
            server.watch_media(command);
        }
        let (read, write) = io::pipe().unwrap();
        static NEXT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let thread_name = format!("broker-{}", NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed));
        let thread = std::thread::Builder::new()
            .name(thread_name.clone())
            .spawn(move || server.run(Some(read.as_raw_fd())).unwrap())
            .unwrap();
        Broker { stop: Some(write.into()), thread: Some(thread), socket, thread_name }
    }

    pub fn client(&self, name: &str) -> Client {
        Client::connect(&self.socket, name).unwrap()
    }
}

impl Drop for Broker {
    fn drop(&mut self) {
        self.stop.take();
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
        // A program another test is just starting can still hold a copy of the
        // listener: until it lets go, the next broker finds this one "running".
        let by = std::time::Instant::now() + std::time::Duration::from_secs(5);
        while std::os::unix::net::UnixStream::connect(&self.socket).is_ok() && std::time::Instant::now() < by {
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
    }
}

/// This test program, in every role but the launcher's.
pub fn my_roles() -> Vec<(PathBuf, Role)> {
    let me = std::env::current_exe().unwrap();
    [Role::Gate, Role::Prompter, Role::Admin].into_iter().map(|r| (me.clone(), r)).collect()
}

pub fn app(id: &str) -> AppId {
    AppId::new(id).unwrap()
}
