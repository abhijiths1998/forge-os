//! `rekindle`: updates, as the user. With `--json` every answer ends with the
//! status the page reads (progress steps come as their own lines before it).

use rekindle::client::Client;

const USAGE: &str = "usage: rekindle [--json] COMMAND
  status                     where things stand
  check                      look for updates
  download | pause           fetch them (goes on where it stopped)
  apply [--tonight] [--no-restart] [--without-undo]
                             install: apps at once; the rest with a restart,
                             now or at the next shutdown when plugged in
  cancel                     not after all
  back                       return to the version before the last update
  skip                       wait for the next version
  settings [look daily|weekly|asked] [download on|off] [early on|off]";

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
        ["status"] | [] => Ok(()),
        ["check"] => client.check(),
        ["check", "--scheduled"] => client.scheduled(),
        ["download"] => client.download(),
        ["pause"] => client.pause(),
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
        ["cancel"] => client.cancel(),
        // The helper restarts by itself: the running system is no longer the one on disk.
        ["back"] => client.back(),
        ["skip"] => client.skip(),
        ["welcome"] => client.welcome(),
        ["settings", rest @ ..] => settings(client, rest, json),
        _ => Err(USAGE.into()),
    }
}

fn settings(client: &Client, args: &[&str], json: bool) -> Result<(), String> {
    let mut s = client.settings();
    match args {
        [] => {}
        ["look", v @ ("daily" | "weekly" | "asked")] => s.look = v.to_string(),
        ["download", v @ ("on" | "off")] => s.download = *v == "on",
        ["early", v @ ("on" | "off")] => s.early = *v == "on",
        _ => return Err(USAGE.into()),
    }
    if !args.is_empty() {
        client.save_settings(&s)?;
    } else if !json {
        println!("look {}\ndownload {}\nearly {}", s.look, if s.download { "on" } else { "off" }, if s.early { "on" } else { "off" });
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
