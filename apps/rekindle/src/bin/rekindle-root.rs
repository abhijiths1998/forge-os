//! The one thing Rekindle runs as the administrator.
//!
//! Through pkexec (action org.forgeos.rekindle.apply):
//!   rekindle-root install stable|early [--tonight] [--without-undo] < download
//!     then, on the same input, what to do with it: restart | tonight | cancel
//!   rekindle-root restart | tonight | cancel | back
//! From its own services only:
//!   rekindle-root boot-apply | watch | at-shutdown
//! From pacman hooks only:
//!   rekindle-root kernel-default | removes PACKAGE | screen
//!
//! Nothing here takes a path or a command from the caller. Package names only
//! as the clean-up choice sent with a download, held to a fixed set.

use rekindle::root::{self, Fail, Phase, Ready, State};
use rekindle::sys::Sys;
use std::io::{BufRead, Read, Write};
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
    let service = matches!(args.first(), Some(&("boot-apply" | "watch" | "at-shutdown" | "kernel-default" | "removes" | "screen")));
    if service && std::env::var_os("PKEXEC_UID").is_some() {
        eprintln!("rekindle-root: that is for the system itself");
        std::process::exit(2);
    }
    // Once begun, a password window closing must not stop it half way.
    unsafe {
        libc::signal(libc::SIGHUP, libc::SIG_IGN);
        libc::signal(libc::SIGPIPE, libc::SIG_IGN);
    }
    let result = match args.as_slice() {
        ["install", channel, flags @ ..] if flags.iter().all(|f| matches!(*f, "--tonight" | "--without-undo")) => {
            install(&sys, channel, flags.contains(&"--tonight"), flags.contains(&"--without-undo"))
        }
        ["restart"] => root::tonight(&sys, false),
        ["tonight"] => root::tonight(&sys, true),
        ["cancel"] => root::cancel(&sys),
        ["back"] => root::back(&sys).and_then(|()| sys.run("systemctl", &["--no-block", "reboot"]).map(|_| ())),
        ["boot-apply"] => root::boot_apply(&sys),
        ["at-shutdown"] => root::at_shutdown(&sys),
        ["watch"] => root::watch(&sys, secs("GOOD", 45), secs("POLL", 5), secs("WAIT", 3600 * 24 * 7)),
        ["screen"] => {
            root::screen(&sys);
            Ok(())
        }
        ["kernel-default"] => {
            root::kernel_default(&sys);
            Ok(())
        }
        // Asked by forge-nvidia: the answer is the exit code.
        ["removes", name] => std::process::exit(i32::from(!root::removes(&sys, name))),
        _ => Err("usage: install stable|early [--tonight] [--without-undo] | restart | tonight | cancel | back".into()),
    };
    if let Err(why) = result {
        println!("{}", serde_json::json!({ "error": why }));
        eprintln!("rekindle-root: {why}");
        std::process::exit(1);
    }
}

/// The password is asked for when the user's side starts this, which may be
/// long before the download is done: nothing is touched until it arrives, and
/// the permission ends with this process, when the user's side goes away.
fn install(sys: &Sys, channel: &str, tonight: bool, mut without_undo: bool) -> Result<(), String> {
    say("ready", true.into());
    let mut input = std::io::stdin().lock();
    loop {
        if input.fill_buf().map_err(|e| e.to_string())?.is_empty() {
            return Err("Nothing was handed over.".into());
        }
        match root::prepare(sys, channel, without_undo, &mut input) {
            Ok(Ready::ForRestart) => break,
            Ok(Ready::Applied) => return Ok(()),
            Err(Fail::Forged(why)) => {
                say("refused", why.into());
                std::process::exit(3);
            }
            // Asked here, so that a yes needs no second password.
            Err(Fail::Other(why)) if why.starts_with("NO-UNDO ") && !without_undo => {
                say("ask", why.clone().into());
                if word(&mut input) != "without-undo" {
                    return Err(why);
                }
                without_undo = true;
            }
            Err(Fail::Other(why)) => return Err(why),
        }
    }
    root::tonight(sys, tonight)?;
    // What to do with this one prepared update, and nothing else.
    let prepared = State::load(sys).when;
    say("waiting", true.into());
    loop {
        let word = word(&mut input);
        if !matches!(word.as_str(), "restart" | "tonight" | "cancel") {
            return Ok(());
        }
        let state = State::load(sys);
        if state.when != prepared || state.phase != Phase::Prepared {
            return Err("That update is no longer the one that is ready.".into());
        }
        match word.as_str() {
            "cancel" => return root::cancel(sys),
            // Restarting is the user's side's to do.
            "restart" => return root::tonight(sys, false),
            _ => root::tonight(sys, true)?,
        }
        say("done", word.into());
    }
}

fn say(key: &str, value: serde_json::Value) {
    println!("{}", serde_json::json!({ key: value }));
    let _ = std::io::stdout().flush();
}

/// One line from the user's side; empty when it has gone.
fn word(input: &mut impl BufRead) -> String {
    let mut line = String::new();
    let _ = input.take(32).read_line(&mut line);
    line.trim().to_string()
}

/// The tests shorten the waits; a package can't.
fn secs(_name: &str, usual: u64) -> Duration {
    #[cfg(feature = "test-hooks")]
    if let Some(v) = std::env::var(format!("REKINDLE_{_name}")).ok().and_then(|v| v.parse().ok()) {
        return Duration::from_secs(v);
    }
    Duration::from_secs(usual)
}
