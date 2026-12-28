//! The one thing Rekindle runs as the administrator.
//!
//! Through pkexec (action org.forgeos.rekindle.apply):
//!   rekindle-root install stable|early [--tonight] [--without-undo] < download
//!   rekindle-root restart | tonight | cancel | back
//! From its own services only:
//!   rekindle-root boot-apply | watch | at-shutdown
//!
//! Nothing here takes a path, a package name or a command from the caller.

use rekindle::root::{self, Fail, Ready};
use rekindle::sys::Sys;
use std::time::Duration;

fn main() {
    // What is made here, others may read and only root may change.
    unsafe { libc::umask(0o022) };
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let sys = Sys::new();
    #[cfg(not(feature = "test-hooks"))]
    if unsafe { libc::geteuid() } != 0 {
        eprintln!("rekindle-root: run me through pkexec");
        std::process::exit(2);
    }
    let service = matches!(args.first(), Some(&("boot-apply" | "watch" | "at-shutdown")));
    if service && std::env::var_os("PKEXEC_UID").is_some() {
        eprintln!("rekindle-root: that is for the system's own services");
        std::process::exit(2);
    }
    // Once begun, a password window closing must not stop it half way.
    unsafe {
        libc::signal(libc::SIGHUP, libc::SIG_IGN);
        libc::signal(libc::SIGPIPE, libc::SIG_IGN);
    }
    let result = match args.as_slice() {
        ["install", channel, flags @ ..] if flags.iter().all(|f| matches!(*f, "--tonight" | "--without-undo")) => {
            let mut input = std::io::stdin().lock();
            match root::prepare(&sys, channel, flags.contains(&"--without-undo"), &mut input) {
                Ok(Ready::ForRestart) => root::tonight(&sys, flags.contains(&"--tonight")),
                Ok(Ready::Applied) => Ok(()),
                Err(Fail::Forged(why)) => {
                    println!("{}", serde_json::json!({ "refused": why }));
                    std::process::exit(3);
                }
                Err(Fail::Other(why)) => Err(why),
            }
        }
        ["restart"] => root::tonight(&sys, false),
        ["tonight"] => root::tonight(&sys, true),
        ["cancel"] => root::cancel(&sys),
        ["back"] => root::back(&sys).and_then(|()| sys.run("systemctl", &["--no-block", "reboot"]).map(|_| ())),
        ["boot-apply"] => root::boot_apply(&sys),
        ["at-shutdown"] => root::at_shutdown(&sys),
        ["watch"] => root::watch(&sys, secs("GOOD", 45), secs("POLL", 5), secs("WAIT", 3600 * 24 * 7)),
        _ => Err("usage: install stable|early [--tonight] [--without-undo] | restart | tonight | cancel | back".into()),
    };
    if let Err(why) = result {
        println!("{}", serde_json::json!({ "error": why }));
        eprintln!("rekindle-root: {why}");
        std::process::exit(1);
    }
}

/// The tests shorten the waits; a package can't.
fn secs(_name: &str, usual: u64) -> Duration {
    #[cfg(feature = "test-hooks")]
    if let Some(v) = std::env::var(format!("REKINDLE_{_name}")).ok().and_then(|v| v.parse().ok()) {
        return Duration::from_secs(v);
    }
    Duration::from_secs(usual)
}
