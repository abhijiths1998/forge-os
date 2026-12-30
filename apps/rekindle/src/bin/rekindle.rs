//! `rekindle`: updates, as the user. With `--json` every answer ends with the
//! status the page reads (progress steps come as their own lines before it).

use rekindle::client::Client;

const USAGE: &str = "usage: rekindle [--json] COMMAND
  status                     where things stand
  update [--without-undo]    the whole update: one password, then by itself
  restart | later | tonight | resume   answers to an update under way
  check                      look for updates
  download | pause           fetch them (goes on where it stopped)
  apply [--tonight] [--no-restart] [--without-undo]
                             install: apps at once; the rest with a restart,
                             now or at the next shutdown when plugged in
  cancel                     not after all
  back                       return to the version before the last update
  skip                       wait for the next version
  choose kernel|remove on|off
                             a clean-up, done with the next update
  settings [look daily|weekly|asked] [download on|off] [early on|off]
           [security on|off]";

fn main() {
    // Its own group, so that "pause" stops curl with it.
    unsafe { libc::setpgid(0, 0) };
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let json = args.iter().any(|a| a == "--json");
    args.retain(|a| a != "--json");
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let client = Client::new();
    let result = run(&client, &args, json);
    if json {
        let mut status = client.status();
        if let Err(why) = &result {
            status["error"] = why.trim_start_matches("NO-UNDO ").into();
            if why.starts_with("NO-UNDO ") {
                status["needs_no_undo_consent"] = true.into();
            }
        }
        println!("{status}");
    } else if matches!(args.first(), Some(&("status" | "check" | "download"))) && result.is_ok() {
        print_status(&client.status());
    }
    if let Err(why) = result {
        if !json {
            eprintln!("rekindle: {}", why.trim_start_matches("NO-UNDO "));
            if why.starts_with("NO-UNDO ") {
                eprintln!("To update all the same: rekindle apply --without-undo");
            }
        }
        std::process::exit(1);
    }
}

fn run(client: &Client, args: &[&str], json: bool) -> Result<(), String> {
    match args {
        ["status"] => {
            if json {
                client.seen();
            }
            Ok(())
        }
        [] => Ok(()),
        ["update", flags @ ..] if flags.iter().all(|f| matches!(*f, "--without-undo" | "--here")) => {
            let without_undo = flags.contains(&"--without-undo");
            if flags.contains(&"--here") { client.update(without_undo) } else { start_update(client, without_undo) }
        }
        ["check"] => {
            let checked = client.check();
            if checked.is_ok()
                && client.settings().security
                && let Err(e) = client.security_refresh()
            {
                eprintln!("rekindle: {e}");
            }
            checked
        }
        ["check", "--scheduled"] => client.scheduled(),
        ["download"] => client.download(),
        ["pause"] => {
            client.tell_run("pause")?;
            client.pause()
        }
        ["apply", flags @ ..] if flags.iter().all(|f| matches!(*f, "--tonight" | "--no-restart" | "--without-undo")) => {
            let tonight = flags.contains(&"--tonight");
            let restart = client.apply(tonight, flags.contains(&"--without-undo"), &mut |step| {
                if json {
                    println!("{}", serde_json::json!({ "step": step }));
                } else {
                    println!("{step}");
                }
            })?;
            if !restart || tonight || flags.contains(&"--no-restart") {
                Ok(())
            } else {
                client.sys.run("systemctl", &["reboot"]).map(|_| ())
            }
        }
        ["cancel"] => told(client, "cancel", || client.cancel()),
        [word @ ("restart" | "later")] => client.answer(word, None),
        // From the countdown's notification.
        [word @ ("restart" | "later"), "--for", update] => client.answer(word, Some(update)),
        ["tonight"] => told(client, "tonight", || client.tonight()),
        [word @ ("resume" | "without-undo")] => told(client, word, || Ok(())),
        // The helper restarts by itself: the running system is no longer the one on disk.
        ["back"] => client.back(),
        ["skip"] => client.skip(),
        ["choose", what @ ("kernel" | "remove"), v @ ("on" | "off")] => client.choose(what, *v == "on"),
        ["welcome"] => client.welcome(),
        ["settings", rest @ ..] => settings(client, rest, json),
        _ => Err(USAGE.into()),
    }
}

/// The word goes to the run that is under way; without one, `alone` is done.
fn told(client: &Client, word: &str, alone: impl FnOnce() -> Result<(), String>) -> Result<(), String> {
    if client.tell_run(word)? { Ok(()) } else { alone() }
}

/// The run is a process of its own group with nothing of ours to hold on to, so
/// that it outlives the window that started it.
fn start_update(client: &Client, without_undo: bool) -> Result<(), String> {
    use std::os::unix::process::CommandExt;
    use std::process::{Command, Stdio};
    if client.running().is_some() {
        return Ok(());
    }
    let mut c = Command::new(std::env::current_exe().map_err(|e| e.to_string())?);
    c.args(["update", "--here"]);
    if without_undo {
        c.arg("--without-undo");
    }
    c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).process_group(0);
    let mut child = c.spawn().map_err(|e| format!("cannot start the update: {e}"))?;
    for _ in 0..200 {
        // The run takes its lock a moment before it says where it is.
        if client.running().is_some_and(|r| !r.state.is_empty()) || child.try_wait().map_err(|e| e.to_string())?.is_some() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(25));
    }
    Ok(())
}

fn settings(client: &Client, args: &[&str], json: bool) -> Result<(), String> {
    let mut s = client.settings();
    match args {
        [] => {}
        ["look", v @ ("daily" | "weekly" | "asked")] => s.look = v.to_string(),
        ["download", v @ ("on" | "off")] => s.download = *v == "on",
        ["early", v @ ("on" | "off")] => s.early = *v == "on",
        ["security", v @ ("on" | "off")] => s.security = *v == "on",
        _ => return Err(USAGE.into()),
    }
    if !args.is_empty() {
        client.save_settings(&s)?;
    } else if !json {
        let on = |v| if v { "on" } else { "off" };
        println!("look {}\ndownload {}\nearly {}\nsecurity {}", s.look, on(s.download), on(s.early), on(s.security));
    }
    Ok(())
}

fn print_status(s: &serde_json::Value) {
    let a = &s["available"];
    println!("{}: Forge {}", s["state"].as_str().unwrap_or(""), s["installed"].as_str().unwrap_or(""));
    let names = |v: &serde_json::Value| -> Vec<String> {
        v.as_array().into_iter().flatten().filter_map(|v| v.as_str().map(str::to_string)).collect()
    };
    if let Some(v) = a["version"].as_str() {
        println!(
            "{}: {} MB to download, {} system packages, Forge: {}{}",
            if a["forge"] == true { format!("Forge {v}") } else { "Updates".into() },
            a["download_bytes"].as_u64().unwrap_or(0).div_ceil(1_000_000),
            a["system_packages"],
            names(&a["forge_packages"]).join(" "),
            if a["restart"] == true { ", restart needed" } else { ", no restart" }
        );
    }
    if let Some(m) = s["message"].as_str().filter(|m| !m.is_empty()) {
        println!("{m}");
    }
    let held = names(&s["held"]);
    if !held.is_empty() {
        println!("held back by IgnorePkg: {}", held.join(" "));
    }
}
