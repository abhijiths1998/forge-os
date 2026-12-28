//! The broker for the headless rig (tests/rig.sh): the real one, told which
//! build-tree programs are the launcher, the compositor and the shell. Never
//! installed.

use std::path::PathBuf;

use touchstone::{
    Paths,
    clock::SystemClock,
    engine::Engine,
    ipc::Role,
    log::Log,
    password::PasswordCheck,
    portal_store::{Busctl, NoPortalStore, PortalStore},
    server::{Roles, Server},
    store::Store,
};

struct Nobody;

impl PasswordCheck for Nobody {
    fn check(&self, _: &[u8]) -> bool {
        false
    }
}

fn main() {
    let paths = Paths::from_env().expect("HOME and XDG_RUNTIME_DIR");
    let roles = std::env::args()
        .skip(1)
        .map(|a| {
            let (role, path) = a.split_once('=').expect("role=path");
            let role = match role {
                "launcher" => Role::Launcher,
                "gate" => Role::Gate,
                "prompter" => Role::Prompter,
                _ => panic!("role {role}"),
            };
            (std::fs::canonicalize(PathBuf::from(path)).expect("program"), role)
        })
        .collect();
    let engine = Engine::new(
        Store::open(&paths.store()),
        Log::open(&paths.log(), 0),
        Box::new(SystemClock::default()),
        // With RIG_STORE, the portals' own store on the rig's bus: without it
        // a box doesn't get to speak to the portals.
        match std::env::var("DBUS_SESSION_BUS_ADDRESS") {
            Ok(bus) if std::env::var_os("RIG_STORE").is_some() => Box::new(Busctl(bus)) as Box<dyn PortalStore>,
            _ => Box::new(NoPortalStore),
        },
        Box::new(Nobody),
    );
    Server::bind(&paths.socket(), Roles(roles), engine).expect("bind").run(None).expect("run");
}
