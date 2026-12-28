//! touchstone broker | run [--contained] <desktop id | file> [-- args] …

use std::{
    ffi::OsString,
    io::{self, IsTerminal},
    os::unix::process::CommandExt,
    path::{Path, PathBuf},
    process::Command,
    process::ExitCode,
};

use touchstone::{
    Paths,
    clock::{Clock, SystemClock},
    engine::Engine,
    landlock, launcher,
    log::Log,
    password::UnixChkpwd,
    portal_store::{Busctl, NoPortalStore, PortalStore},
    refusal,
    server::{Roles, Server},
    store::Store,
};

const USAGE: &str = "usage: touchstone broker\n       touchstone run [--contained] <desktop id | file> [-- arguments]\n       touchstone id <desktop id | file>";

fn main() -> ExitCode {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let result = match args.first().and_then(|a| a.to_str()) {
        Some("broker") => broker(),
        Some("run") => run(&args[1..]),
        Some("id") => id(&args[1..]),
        Some("box-init") => box_init(&args[1..]),
        Some("detach") => detach(&args[1..]),
        _ => Err(USAGE.into()),
    };
    match result {
        Ok(code) => ExitCode::from(code),
        Err(e) => {
            eprintln!("touchstone: {e}");
            ExitCode::FAILURE
        }
    }
}

type Outcome = Result<u8, Box<dyn std::error::Error>>;

fn broker() -> Outcome {
    let paths = Paths::from_env().ok_or("HOME and XDG_RUNTIME_DIR must be set")?;
    // Passwords pass through: no core dumps, no peeking by other programs.
    // SAFETY: a plain prctl.
    unsafe { libc::prctl(libc::PR_SET_DUMPABLE, 0) };
    let clock = SystemClock::default();
    let store = Store::open(&paths.store());
    if let Some(why) = store.broken() {
        eprintln!("touchstone: the permission store is broken ({why}): everything is denied until it is reset");
    }
    let log = Log::open(&paths.log(), clock.unix());
    let portal: Box<dyn PortalStore> = match std::env::var("DBUS_SESSION_BUS_ADDRESS") {
        Ok(address) => Box::new(Busctl(address)),
        Err(_) => Box::new(NoPortalStore),
    };
    let engine = Engine::new(store, log, Box::new(clock), portal, Box::new(UnixChkpwd));
    let mut server = Server::bind(&paths.socket(), Roles::installed(&std::env::current_exe()?), engine)?;
    server.set_homes(paths.homes());
    server.watch_media("/usr/bin/pw-dump".into());
    server.run(None)?;
    Ok(0)
}

fn run(args: &[OsString]) -> Outcome {
    let force = args.first().is_some_and(|a| a == "--contained");
    let args = &args[usize::from(force)..];
    let target = args.first().and_then(|a| a.to_str()).ok_or(USAGE)?;
    let rest = match args.get(1) {
        Some(a) if a == "--" => &args[2..],
        _ => &args[1..],
    };
    let session = launcher::Session::from_env().ok_or("HOME and XDG_RUNTIME_DIR must be set")?;
    let started = launcher::resolve(&session.paths, target, rest).and_then(|app| launcher::run(&session, &app, force));
    match started {
        Ok(code) => Ok(code as u8),
        Err(e) => {
            // Started from a menu, nothing would show.
            if !io::stderr().is_terminal() {
                refusal::tell(&session.paths, target, &e.to_string(), Path::new("/usr/bin/busctl"));
            }
            Err(e.into())
        }
    }
}

/// The id a program will run under, so that it can be set up beforehand.
fn id(args: &[OsString]) -> Outcome {
    let target = args.first().and_then(|a| a.to_str()).ok_or(USAGE)?;
    let paths = Paths::from_env().ok_or("HOME and XDG_RUNTIME_DIR must be set")?;
    println!("{}", launcher::resolve(&paths, target, &[])?.id);
    Ok(0)
}

/// Inside the box, last thing before the app.
fn box_init(args: &[OsString]) -> Outcome {
    let args = match args.first() {
        Some(a) if a == "--" => &args[1..],
        _ => args,
    };
    let program = args.first().ok_or("nothing to run")?;
    landlock::scope_self()?;
    Err(Command::new(program).args(&args[1..]).exec().into())
}

fn detach(args: &[OsString]) -> Outcome {
    let pid = args.first().and_then(|a| a.to_str()).and_then(|a| a.parse().ok()).ok_or("no process")?;
    let targets: Vec<PathBuf> = args[1..].iter().map(PathBuf::from).collect();
    launcher::detach_in_box(pid, &targets)?;
    Ok(0)
}
