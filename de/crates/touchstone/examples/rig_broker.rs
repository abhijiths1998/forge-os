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
    portal_store::NoPortalStore,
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
        Box::new(NoPortalStore),
        Box::new(Nobody),
    );
    Server::bind(&paths.socket(), Roles(roles), engine).expect("bind").run(None).expect("run");
}
