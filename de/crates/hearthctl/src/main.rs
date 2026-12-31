//! hearthctl: Hearth from the command line.
//!
//! `hearthctl --help` lists the commands (the table [`COMMANDS`] below);
//! `hearthctl <command> --help` shows one.
//!
//! Output is human-readable; `--json` is offered by `wallpaper` alone (use
//! the forge-ipc crate for programs).

use forge_ipc::{Client, Config, MediaAction, PowerAction, Reply, Request, SnapEdge, TEST_KEY_PRESS, TEST_KEY_RELEASE, comp_socket, daemon_socket};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if let Err(e) = run(&args) {
        eprintln!("hearthctl: {e}");
        std::process::exit(1);
    }
}

/// One command: how it's used, and the options it knows (`valued` ones take
/// the word after them).
struct Command {
    name: &'static str,
    usage: &'static [&'static str],
    flags: &'static [&'static str],
    valued: &'static [&'static str],
}

const fn command(name: &'static str, usage: &'static [&'static str]) -> Command {
    Command { name, usage, flags: &[], valued: &[] }
}

const COMMANDS: &[Command] = &[
    command("state", &["state                      compositor state (windows, workspaces, outputs)"]),
    command("fetch", &["fetch [options]            the fetch screen (hearthctl fetch --help)"]),
    command("system", &["system                     daemon state (network, audio, battery, thermal, stats)"]),
    command("watch", &["watch [comp|daemon]        print events as they happen"]),
    command("workspace", &["workspace <n> | next | prev"]),
    command("move-to", &["move-to <n> [window]       move a window (default: focused) to a workspace"]),
    Command { name: "focus", usage: &["focus [window]             focus a window", "focus on [PROFILE] [--for 45m|--until 17:30] | off | status"], flags: &[], valued: &["--for", "--until"] },
    command("close", &["close [window]"]),
    command("minimize", &["minimize [window]"]),
    command("maximize", &["maximize [window]"]),
    command("fullscreen", &["fullscreen [window]"]),
    command("snap", &["snap left|right|top|top-left|top-right|bottom-left|bottom-right|center|restore [window]"]),
    command("tiling", &["tiling [workspace]         toggle tiling"]),
    command("launch", &["launch <command…>"]),
    Command { name: "screenshot", usage: &["screenshot [path] [--window id] [--region x,y,w,h]"], flags: &[], valued: &["--window", "--region"] },
    Command {
        name: "wallpaper",
        usage: &[
            "wallpaper set <file|id> | next | prev | current | list [folder] [--json]",
            "wallpaper fav [file] [--off] | palette <file> | folders [add|remove <dir>]   (--json)",
            "wallpaper search <wallhaven|nasa|unsplash|pexels> [words] [--anime] [--page N]",
            "wallpaper download <source> <id> [--set] | key [<source> <key|--clear>]",
            "wallpaper rotate [--timer|--login|--now] | rotation [key=value…]",
            "wallpaper live [list] | <shader|file> | off | set key=value…",
        ],
        flags: &["--json", "--off", "--anime", "--set", "--clear", "--timer", "--login", "--now"],
        valued: &["--page"],
    },
    command("lock", &["lock"]),
    command("reload", &["reload                     read forge.toml again"]),
    command("quit", &["quit                       end the session"]),
    command("keep-awake", &["keep-awake on|off"]),
    command("lid", &["lid open|closed"]),
    command("on-battery", &["on-battery on|off"]),
    command("volume", &["volume <0-150|+N|-N|mute|unmute|toggle>"]),
    command("brightness", &["brightness <0-100|+N|-N>"]),
    command("power-profile", &["power-profile <name>"]),
    command("thermal", &["thermal <profile>"]),
    command("wifi", &["wifi on|off|scan"]),
    command("bluetooth", &["bluetooth on|off", "bluetooth scan on|off | pair <addr> | forget <addr>"]),
    command("dnd", &["dnd on|off"]),
    command("dark", &["dark on|off"]),
    command("media", &["media play-pause|next|previous|stop"]),
    command("power", &["power suspend|hibernate|reboot|shutdown|logout|lock"]),
    command("sound", &["sound <id>                 one of the system sounds, if sounds are on"]),
    command("config", &["config path|print|defaults"]),
    command("test", &["test pointer x y | button press|release [right] | key <evdev>[+<evdev>…] | hold|let-go <evdev> | size <w> <h>"]),
];

fn usage<'a>(commands: impl IntoIterator<Item = &'a Command>) -> String {
    commands.into_iter().flat_map(|c| c.usage).map(|u| format!("  hearthctl {u}\n")).collect()
}

/// Looks at the whole line before anything is done: the help to print, or
/// None to carry on; an unknown command or option is refused.
fn check(args: &[String]) -> Result<Option<String>, String> {
    let help = |a: &str| a == "--help" || a == "-h";
    let cmd = args.first().map(String::as_str);
    let Some(name) = cmd.filter(|c| !help(c) && *c != "help") else {
        let one = args.get(1).and_then(|n| COMMANDS.iter().find(|c| c.name == n));
        return Ok(Some(match one {
            Some(c) => usage([c]),
            None => format!("hearthctl: Hearth from the command line.\n\n{}", usage(COMMANDS)),
        }));
    };
    let Some(command) = COMMANDS.iter().find(|c| c.name == name) else {
        return Err(format!("unknown command {name} (hearthctl --help)"));
    };
    let mut rest = args[1..].iter().map(String::as_str);
    // What follows these belongs to the other program, past its name.
    if name == "fetch" {
        return Ok(None);
    }
    if name == "launch" {
        return match rest.next() {
            Some(a) if help(a) => Ok(Some(usage([command]))),
            Some(a) if a.starts_with('-') => Err(format!("unknown option {a} (hearthctl launch --help)")),
            _ => Ok(None),
        };
    }
    if args[1..].iter().any(|a| help(a)) {
        return Ok(Some(usage([command])));
    }
    while let Some(a) = rest.next() {
        if command.valued.contains(&a) {
            rest.next();
        } else if a.len() > 1 && a.starts_with('-') && a.parse::<f64>().is_err() && !command.flags.contains(&a) {
            // (A number is a value: `brightness -10`.)
            return Err(format!("unknown option {a} (hearthctl {name} --help)"));
        }
    }
    Ok(None)
}

enum Target {
    Comp,
    Daemon,
}

fn on_off(s: Option<&String>) -> Result<bool, String> {
    match s.map(String::as_str) {
        Some("on") | Some("true") | Some("1") => Ok(true),
        Some("off") | Some("false") | Some("0") => Ok(false),
        other => Err(format!("expected on|off, got {other:?}")),
    }
}

fn win(s: Option<&String>) -> Result<Option<u32>, String> {
    s.map(|s| s.parse().map_err(|_| format!("not a window id: {s}"))).transpose()
}

fn num<T: std::str::FromStr>(s: Option<&String>, what: &str) -> Result<T, String> {
    s.and_then(|s| s.parse().ok()).ok_or_else(|| format!("expected {what}"))
}

fn run(args: &[String]) -> Result<(), String> {
    if let Some(help) = check(args)? {
        print!("{help}");
        return Ok(());
    }
    let cmd = args.first().map(String::as_str).unwrap_or_default();
    let a = |i: usize| args.get(i);
    use Request as R;
    let (target, req) = match cmd {
        "state" => (Target::Comp, R::CompState),
        "system" => (Target::Daemon, R::DaemonState),
        // The fetch screen (forge-fetch), with the rest of the line.
        "fetch" => {
            let status = std::process::Command::new("forge-fetch").args(&args[1..]).status().map_err(|e| format!("forge-fetch: {e}"))?;
            std::process::exit(status.code().unwrap_or(1));
        }
        "watch" => return watch(a(1).map(String::as_str).unwrap_or("comp")),
        "workspace" => match a(1).map(String::as_str) {
            Some("next") => (Target::Comp, R::CycleWorkspace { delta: 1 }),
            Some("prev") => (Target::Comp, R::CycleWorkspace { delta: -1 }),
            _ => (Target::Comp, R::SwitchWorkspace { workspace: num(a(1), "a workspace number")? }),
        },
        "move-to" => (Target::Comp, R::MoveToWorkspace { workspace: num(a(1), "a workspace number")?, window: win(a(2))? }),
        // A window by its number; Focus mode by a word.
        "focus" => match a(1).map(String::as_str) {
            Some("status") | None => return focus_status(),
            Some("on" | "off") => (Target::Daemon, focus_request(&args[1..], now_ms())?),
            _ => (Target::Comp, R::FocusWindow { window: num(a(1), "a window id, or on|off|status")? }),
        },
        "close" => (Target::Comp, R::CloseWindow { window: win(a(1))? }),
        "minimize" => (Target::Comp, R::MinimizeWindow { window: win(a(1))? }),
        "maximize" => (Target::Comp, R::ToggleMaximize { window: win(a(1))? }),
        "fullscreen" => (Target::Comp, R::ToggleFullscreen { window: win(a(1))? }),
        "snap" => {
            let edge = match a(1).map(String::as_str) {
                Some("left") => SnapEdge::Left,
                Some("right") => SnapEdge::Right,
                Some("top") | Some("max") => SnapEdge::Top,
                Some("top-left") => SnapEdge::TopLeft,
                Some("top-right") => SnapEdge::TopRight,
                Some("bottom-left") => SnapEdge::BottomLeft,
                Some("bottom-right") => SnapEdge::BottomRight,
                Some("center") => SnapEdge::Center,
                Some("restore") => SnapEdge::Restore,
                other => return Err(format!("unknown edge {other:?}")),
            };
            (Target::Comp, R::Snap { window: win(a(2))?, edge })
        }
        "tiling" => (Target::Comp, R::ToggleTiling { workspace: a(1).map(|s| s.parse().map_err(|_| "bad workspace")).transpose()? }),
        "launch" => {
            let command = args[1..].join(" ");
            if command.is_empty() {
                return Err("launch what?".into());
            }
            (Target::Comp, R::Launch { command })
        }
        "screenshot" => {
            let mut path = None;
            let mut window = None;
            let mut region = None;
            let mut i = 1;
            while let Some(arg) = a(i) {
                match arg.as_str() {
                    "--window" => {
                        window = Some(num(a(i + 1), "a window id")?);
                        i += 1;
                    }
                    "--region" => {
                        let v: Vec<i32> = a(i + 1).ok_or("region x,y,w,h")?.split(',').filter_map(|p| p.trim().parse().ok()).collect();
                        if v.len() != 4 {
                            return Err("region is x,y,w,h".into());
                        }
                        region = Some(forge_ipc::Rect { x: v[0], y: v[1], w: v[2], h: v[3] });
                        i += 1;
                    }
                    p if path.is_none() => path = Some(std::path::absolute(p).map_err(|e| e.to_string())?.to_string_lossy().into_owned()),
                    p => return Err(format!("one path only, not also {p}")),
                }
                i += 1;
            }
            (Target::Comp, R::Screenshot { path, region, window })
        }
        "wallpaper" => return wallpaper(&args[1..]),
        "lock" => (Target::Comp, R::Lock),
        "keep-awake" => (Target::Comp, R::SetKeepAwake { enabled: on_off(a(1))? }),
        // What hearth-daemon reports; by hand for testing the power settings.
        "lid" => (Target::Comp, R::Lid { closed: matches!(a(1).map(String::as_str), Some("closed" | "close")) }),
        "on-battery" => (Target::Comp, R::OnBattery { on_battery: on_off(a(1))? }),
        "reload" => (Target::Comp, R::ReloadConfig),
        "quit" => (Target::Comp, R::Quit),
        "volume" => {
            let v = a(1).ok_or("volume what?")?;
            let req = match v.as_str() {
                "mute" => R::SetMuted { muted: true },
                "unmute" => R::SetMuted { muted: false },
                "toggle" => R::ToggleMute,
                s if s.starts_with('+') || s.starts_with('-') => R::ChangeVolume { delta: s.parse().map_err(|_| "bad step")? },
                s => R::SetVolume { percent: s.parse().map_err(|_| "bad volume")? },
            };
            (Target::Daemon, req)
        }
        "brightness" => {
            let v = a(1).ok_or("brightness what?")?;
            let req = if v.starts_with('+') || v.starts_with('-') {
                R::ChangeBrightness { delta: v.parse().map_err(|_| "bad step")? }
            } else {
                R::SetBrightness { percent: v.parse().map_err(|_| "bad brightness")? }
            };
            (Target::Daemon, req)
        }
        "power-profile" => (Target::Daemon, R::SetPowerProfile { profile: a(1).ok_or("which profile?")?.clone() }),
        "thermal" => (Target::Daemon, R::SetThermalProfile { profile: a(1).ok_or("which profile?")?.clone() }),
        "wifi" if a(1).map(String::as_str) == Some("scan") => (Target::Daemon, R::WifiScan),
        "wifi" => (Target::Daemon, R::SetWifi { enabled: on_off(a(1))? }),
        "bluetooth" => match a(1).map(String::as_str) {
            Some("scan") => (Target::Daemon, R::BluetoothScan { enabled: on_off(a(2))? }),
            Some("pair") => (Target::Daemon, R::BluetoothPair { address: a(2).ok_or("which address?")?.clone() }),
            Some("forget") => (Target::Daemon, R::BluetoothForget { address: a(2).ok_or("which address?")?.clone() }),
            _ => (Target::Daemon, R::SetBluetooth { enabled: on_off(a(1))? }),
        },
        "dnd" => (Target::Daemon, R::SetDnd { enabled: on_off(a(1))? }),
        "dark" => (Target::Daemon, R::SetDark { enabled: on_off(a(1))? }),
        "media" => {
            let action = match a(1).map(String::as_str) {
                Some("play-pause") | Some("play") | Some("pause") => MediaAction::PlayPause,
                Some("next") => MediaAction::Next,
                Some("previous") | Some("prev") => MediaAction::Previous,
                Some("stop") => MediaAction::Stop,
                other => return Err(format!("unknown media action {other:?}")),
            };
            (Target::Daemon, R::Media { action })
        }
        "sound" => (Target::Daemon, R::PlaySound { id: a(1).ok_or("which sound?")?.clone(), preview: false }),
        "power" => {
            let action = match a(1).map(String::as_str) {
                Some("suspend") => PowerAction::Suspend,
                Some("hibernate") => PowerAction::Hibernate,
                Some("reboot") => PowerAction::Reboot,
                Some("shutdown") | Some("poweroff") => PowerAction::Shutdown,
                Some("logout") => PowerAction::Logout,
                Some("lock") => PowerAction::Lock,
                other => return Err(format!("unknown power action {other:?}")),
            };
            (Target::Daemon, R::Power { action })
        }
        "config" => {
            match a(1).map(String::as_str) {
                Some("path") => println!("{}", Config::path().display()),
                Some("defaults") => print!("{}", Config::default().to_toml()),
                _ => {
                    let (c, err) = Config::load();
                    if let Some(e) = err {
                        eprintln!("hearthctl: {}: {e} (showing defaults)", Config::path().display());
                    }
                    print!("{}", c.to_toml());
                }
            }
            return Ok(());
        }
        "test" => match a(1).map(String::as_str) {
            Some("pointer") => (Target::Comp, R::TestPointer { x: num(a(2), "x")?, y: num(a(3), "y")? }),
            Some("button") => (
                Target::Comp,
                R::TestButton { press: a(2).map(String::as_str) != Some("release"), right: a(3).map(String::as_str) == Some("right") },
            ),
            Some("key") => {
                // "125+28" (Super+Return): the first keys are held while the last
                // is tapped, then let go in reverse.
                let codes: Vec<u32> = a(2).ok_or("expected an evdev key code")?.split('+').map(|c| c.parse().map_err(|_| format!("bad key code {c}"))).collect::<Result<_, _>>()?;
                let (last, held) = codes.split_last().ok_or("expected an evdev key code")?;
                let mut client = Client::connect(&comp_socket(), "hearthctl").map_err(|e| e.to_string())?;
                let mut send = |code: u32| client.request(R::TestKey { code }).map(|_| ()).map_err(|e| e.to_string());
                for c in held {
                    send(c | TEST_KEY_PRESS)?;
                }
                send(*last)?;
                for c in held.iter().rev() {
                    send(c | TEST_KEY_RELEASE)?;
                }
                return Ok(());
            }
            Some("hold") => (Target::Comp, R::TestKey { code: num::<u32>(a(2), "key")? | TEST_KEY_PRESS }),
            Some("let-go") => (Target::Comp, R::TestKey { code: num::<u32>(a(2), "key")? | TEST_KEY_RELEASE }),
            Some("size") => (Target::Comp, R::TestOutputSize { width: num(a(2), "width")?, height: num(a(3), "height")? }),
            _ => return Err("test pointer|button|key|hold|let-go|size".into()),
        },
        other => return Err(format!("unknown command {other} (hearthctl --help)")),
    };
    let path = match target {
        Target::Comp => comp_socket(),
        Target::Daemon => daemon_socket(),
    };
    let mut client = Client::connect(&path, "hearthctl").map_err(|e| format!("{}: {e}", path.display()))?;
    match client.request(req).map_err(|e| e.to_string())? {
        Reply::Ok => {}
        Reply::Path(p) => println!("{p}"),
        Reply::Comp(s) => print_comp(&s),
        Reply::Daemon(s) => println!("{s:#?}"),
        other => print_wallpaper_reply(&other, false),
    }
    Ok(())
}

fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

const FOCUS_USE: &str = "focus on [PROFILE] [--for 45m|--until 17:30] | off | status";

/// `on [PROFILE] [--for 45m|--until 17:30]` or `off`.
fn focus_request(args: &[String], now: i64) -> Result<Request, String> {
    let on = match args.first().map(String::as_str) {
        Some("on") => true,
        Some("off") => false,
        _ => return Err(FOCUS_USE.into()),
    };
    let (mut words, mut minutes, mut until_ms) = (Vec::new(), None, None);
    let mut rest = args[1..].iter();
    while let Some(a) = rest.next() {
        match a.as_str() {
            "--for" => minutes = Some(rest.next().and_then(|v| forge_ipc::focus::parse_minutes(v)).ok_or("--for takes 45m, 1h30m or minutes")?),
            "--until" => {
                let (h, m) = rest.next().and_then(|v| forge_ipc::focus::parse_hm(v)).ok_or("--until takes a time, like 17:30")?;
                until_ms = Some(forge_ipc::focus::next_at(now, h, m));
            }
            x if x.starts_with('-') => return Err(FOCUS_USE.into()),
            x => words.push(x),
        }
    }
    if minutes.is_some() && until_ms.is_some() || !on && (!words.is_empty() || minutes.is_some() || until_ms.is_some()) {
        return Err(FOCUS_USE.into());
    }
    Ok(Request::SetFocus { enabled: on, profile: words.join(" "), minutes, until_ms })
}

/// What `focus status` says.
fn focus_words(focus: Option<&forge_ipc::FocusMode>) -> String {
    let Some(f) = focus else { return "off".into() };
    let mut parts = vec![format!("on: {}", f.profile)];
    if let (Some(left), Some(until)) = (f.minutes_left, f.until_ms) {
        let t = forge_ipc::focus::local(until);
        parts.push(format!("{left} min left (until {:02}:{:02})", t.hour, t.minute));
    } else {
        parts.push("until turned off".into());
    }
    if let Some(m) = f.phase_minutes_left {
        parts.push(if f.on_break { format!("on a break for {m} min") } else { format!("break in {m} min") });
    }
    parts.push(format!("{} held", f.held));
    parts.join(", ")
}

fn focus_status() -> Result<(), String> {
    let path = daemon_socket();
    let mut client = Client::connect(&path, "hearthctl").map_err(|e| format!("{}: {e}", path.display()))?;
    match client.request(Request::DaemonState).map_err(|e| e.to_string())? {
        Reply::Daemon(s) => println!("{}", focus_words(s.focus.as_ref())),
        other => return Err(format!("unexpected reply {other:?}")),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(words: &str) -> Result<Request, String> {
        focus_request(&words.split(' ').map(String::from).collect::<Vec<_>>(), 1_800_000_000_000)
    }

    #[test]
    fn focus_is_asked_for_in_words() {
        let set = |profile: &str, minutes, until_ms| Request::SetFocus { enabled: true, profile: profile.into(), minutes, until_ms };
        assert_eq!(ask("on"), Ok(set("", None, None)));
        assert_eq!(ask("on Deep work --for 45m"), Ok(set("Deep work", Some(45), None)));
        let until = forge_ipc::focus::next_at(1_800_000_000_000, 17, 30);
        assert_eq!(ask("on --until 17:30 Study"), Ok(set("Study", None, Some(until))));
        assert_eq!(ask("off"), Ok(Request::SetFocus { enabled: false, profile: String::new(), minutes: None, until_ms: None }));
        for bad in ["on --for", "on --for soon", "on --until 25:00", "on --for 5 --until 17:00", "off Study", "maybe", "on --x"] {
            assert!(ask(bad).is_err(), "{bad}");
        }
    }

    fn line(words: &str) -> Result<Option<String>, String> {
        check(&words.split(' ').map(String::from).collect::<Vec<_>>())
    }

    #[test]
    fn every_command_answers_help_and_refuses_unknown_options() {
        for c in COMMANDS {
            let name = c.name;
            // fetch hands its line to forge-fetch, which answers itself.
            if name == "fetch" {
                assert_eq!(line("fetch --help"), Ok(None));
                continue;
            }
            for asked in [format!("{name} --help"), format!("{name} -h"), format!("help {name}")] {
                let help = line(&asked).unwrap().unwrap_or_else(|| panic!("{asked} would run"));
                assert!(help.contains(&format!("hearthctl {name}")), "{asked}: {help}");
            }
            for bad in [format!("{name} --bogus"), format!("{name} -x")] {
                assert!(line(&bad).is_err(), "{bad}");
            }
            assert_eq!(line(name), Ok(None), "{name}");
        }
    }

    #[test]
    fn help_and_options_anywhere_on_the_line() {
        for asked in ["--help", "-h", "help"] {
            assert!(line(asked).unwrap().unwrap().contains("hearthctl screenshot"), "{asked}");
        }
        assert!(check(&[]).unwrap().is_some());
        for asked in ["screenshot /tmp/a.png --help", "screenshot --window 3 -h", "wallpaper set --help", "power reboot --help", "test key 30 -h", "quit now --help"] {
            assert!(line(asked).unwrap().is_some(), "{asked}");
        }
        for bad in ["screenshot --windw 3", "power reboot --force", "wallpaper next --jsn", "frobnicate", "frobnicate --help", "launch --wait foot"] {
            assert!(line(bad).is_err(), "{bad}");
        }
        // Values and other programs' options are left alone.
        for good in [
            "brightness -10", "volume +5", "test pointer -5 3", "screenshot --region -1920,0,10,10 a.png",
            "launch foot --help", "launch env -u X foot", "focus on Study --for 45m",
            "wallpaper search nasa mars --anime --page 2 --json", "wallpaper rotate --login", "wallpaper key nasa --clear",
        ] {
            assert_eq!(line(good), Ok(None), "{good}");
        }
    }

    #[test]
    fn status_in_words() {
        assert_eq!(focus_words(None), "off");
        let mut f = forge_ipc::FocusMode { profile: "Study".into(), held: 2, ..Default::default() };
        assert_eq!(focus_words(Some(&f)), "on: Study, until turned off, 2 held");
        (f.on_break, f.phase_minutes_left) = (true, Some(4));
        assert_eq!(focus_words(Some(&f)), "on: Study, until turned off, on a break for 4 min, 2 held");
    }
}

/// `hearthctl wallpaper …`: through hearth-daemon when it runs (Hearth),
/// else the same engine here (the Hyprland session has no hearth-daemon).
fn wallpaper(args: &[String]) -> Result<(), String> {
    let a = |i: usize| args.get(i).map(String::as_str);
    let json = args.iter().any(|x| x == "--json");
    let abs = |p: &str| std::path::absolute(p).map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|_| p.to_string());
    let req = match a(0) {
        Some("set") => Request::WallpaperSet { target: a(1).map(|t| if std::path::Path::new(t).exists() { abs(t) } else { t.to_string() }).ok_or("hearthctl wallpaper set <file|id>")? },
        Some("next") => Request::WallpaperNext,
        Some("prev") => Request::WallpaperPrev,
        Some("current") | None => Request::WallpaperCurrent,
        Some("list") => Request::WallpaperList { folder: a(1).filter(|f| !f.starts_with("--")).map(abs) },
        Some("fav") => {
            let path = match a(1).filter(|f| !f.starts_with("--")) {
                Some(p) => abs(p),
                None => forge_wallpaper::current().ok_or("no wallpaper set yet")?.display().to_string(),
            };
            Request::WallpaperFavourite { path, favourite: !args.iter().any(|x| x == "--off") }
        }
        Some("palette") => Request::WallpaperPalette { path: abs(a(1).ok_or("hearthctl wallpaper palette <file>")?) },
        Some("search") => {
            let source = a(1).ok_or("hearthctl wallpaper search <wallhaven|nasa|unsplash|pexels> [words] [--anime] [--page N]")?.to_string();
            let mut words = Vec::new();
            let mut page = 1;
            let mut i = 2;
            while let Some(w) = a(i) {
                match w {
                    "--anime" | "--json" => {}
                    "--page" => {
                        page = a(i + 1).and_then(|p| p.parse().ok()).ok_or("--page needs a number")?;
                        i += 1;
                    }
                    w => words.push(w.to_string()),
                }
                i += 1;
            }
            Request::WallpaperSearch { source, query: words.join(" "), anime: args.iter().any(|x| x == "--anime"), page }
        }
        Some("download") => {
            let (source, id) = (a(1).ok_or("hearthctl wallpaper download <source> <id> [--set]")?, a(2).ok_or("which id?")?);
            let item = forge_wallpaper::sources::find_cached(source, id).ok_or(format!("{source} {id}: search for it first"))?;
            Request::WallpaperDownload { item }
        }
        // Keys live in wallpapers.toml (mode 600) and are never shown.
        Some("key") => {
            let mut st = forge_wallpaper::Settings::load();
            match (a(1), a(2)) {
                (Some(src), Some(v)) => {
                    let value = (v != "--clear").then(|| v.to_string());
                    match src {
                        "wallhaven" => st.keys.wallhaven = value,
                        "nasa" => st.keys.nasa = value,
                        "unsplash" => st.keys.unsplash = value,
                        "pexels" => st.keys.pexels = value,
                        "wallhaven-nsfw" => st.wallhaven_nsfw = v == "on",
                        other => return Err(format!("no source called {other}")),
                    }
                    st.save()?;
                }
                (None, _) => {}
                _ => return Err("hearthctl wallpaper key [<source> <key|--clear>] | key wallhaven-nsfw on|off".into()),
            }
            let k = &st.keys;
            for (name, v) in [("wallhaven", &k.wallhaven), ("nasa", &k.nasa), ("unsplash", &k.unsplash), ("pexels", &k.pexels)] {
                println!("{name:<10} {}", if v.as_deref().is_some_and(|x| !x.is_empty()) { "key set" } else { "no key" });
            }
            println!("wallhaven beyond SFW: {}", if st.wallhaven_nsfw && k.wallhaven.is_some() { "on" } else { "off" });
            return Ok(());
        }
        // The timer and login run this; it decides, then sets as `set` does.
        Some("rotate") => {
            use forge_wallpaper::rotation::{Decision, Trigger, decide};
            let trigger = if args.iter().any(|x| x == "--login") {
                Trigger::Login
            } else if args.iter().any(|x| x == "--now") {
                Trigger::Now
            } else {
                Trigger::Timer
            };
            match decide(trigger)? {
                Decision::Skip(why) => {
                    println!("{why}");
                    return Ok(());
                }
                Decision::Set(path) => Request::WallpaperSet { target: path },
            }
        }
        Some("rotation") => {
            let mut st = forge_wallpaper::Settings::load();
            let on = |v: &str| matches!(v, "on" | "true" | "yes" | "1");
            let pairs: Vec<&String> = args[1..].iter().filter(|a| *a != "--json").collect();
            for kv in &pairs {
                let (k, v) = kv.split_once('=').ok_or(format!("{kv}: key=value (hearthctl wallpaper rotation)"))?;
                let (r, t) = (&mut st.rotation, &mut st.times);
                let opt = |v: &str| (!v.is_empty()).then(|| v.to_string());
                match k {
                    "source" => r.source = v.into(),
                    "order" if matches!(v, "shuffle" | "order") => r.order = v.into(),
                    "interval" if matches!(v, "off" | "15m" | "30m" | "hourly") || v.starts_with("daily@") => r.interval = v.into(),
                    "login" => r.on_login = on(v),
                    "fullscreen" => r.pause_fullscreen = on(v),
                    "games" => r.pause_games = on(v),
                    "dnd" => r.pause_dnd = on(v),
                    "morning" => t.morning = opt(v),
                    "day" => t.day = opt(v),
                    "evening" => t.evening = opt(v),
                    "night" => t.night = opt(v),
                    "dark" => t.dark_follows = on(v),
                    _ => return Err(format!("{kv}? source, order=shuffle|order, interval=off|15m|30m|hourly|daily@HH:MM, login, fullscreen, games, dnd (=on|off), morning/day/evening/night=<file|id>, dark=on|off")),
                }
            }
            if !pairs.is_empty() {
                st.save()?;
            }
            let (r, t) = (&st.rotation, &st.times);
            let yes = |b: bool| if b { "on" } else { "off" };
            println!("source={} order={} interval={} login={}", r.source, r.order, r.interval, yes(r.on_login));
            println!("pause: fullscreen={} games={} dnd={}", yes(r.pause_fullscreen), yes(r.pause_games), yes(r.pause_dnd));
            for (name, v) in [("morning", &t.morning), ("day", &t.day), ("evening", &t.evening), ("night", &t.night)] {
                if let Some(v) = v {
                    println!("{name}={v}");
                }
            }
            if t.dark_follows {
                println!("dark follows the time of day");
            }
            return Ok(());
        }
        // Live wallpapers: forge-livewall, started and stopped through systemd.
        Some("live") => {
            use forge_wallpaper::live;
            match a(1) {
                None | Some("list") => {
                    let l = forge_wallpaper::Settings::load().live;
                    println!("now: {}  ({} fps, scale {})", if l.source.is_empty() { "off" } else { &l.source }, l.fps, l.scale);
                    let yes = |b: bool| if b { "on" } else { "off" };
                    println!(
                        "pause: fullscreen={} games={} battery={} low_battery={} battery_below={} low_power={}",
                        yes(l.pause_fullscreen), yes(l.pause_games), yes(l.pause_on_battery), yes(l.pause_low_battery), l.battery_below, yes(l.pause_low_power)
                    );
                    println!("place: {}", l.place.as_deref().unwrap_or("auto (the timezone's)"));
                    if let Some(why) = live::status() {
                        println!("status: {why}");
                    }
                    for (name, path) in live::shaders() {
                        println!("  {name:<14} {}", path.display());
                    }
                }
                Some("off") => live::stop()?,
                Some("set") => {
                    let mut st = forge_wallpaper::Settings::load();
                    let on = |v: &str| matches!(v, "on" | "true" | "yes" | "1");
                    for kv in args[2..].iter().filter(|a| *a != "--json") {
                        let (k, v) = kv.split_once('=').ok_or(format!("{kv}: key=value"))?;
                        let l = &mut st.live;
                        match k {
                            "fps" => l.fps = v.parse().map_err(|_| "fps: a number")?,
                            "scale" => l.scale = v.parse().map_err(|_| "scale: 0.1-2")?,
                            "fullscreen" => l.pause_fullscreen = on(v),
                            "games" => l.pause_games = on(v),
                            "battery" => l.pause_on_battery = on(v),
                            "low_battery" => l.pause_low_battery = on(v),
                            "battery_below" => l.battery_below = v.parse().map_err(|_| "battery_below: a percent")?,
                            "low_power" => l.pause_low_power = on(v),
                            "place" if v.is_empty() || v == "auto" => l.place = None,
                            "place" => {
                                live::parse_place(v)?;
                                l.place = Some(v.to_string());
                            }
                            _ => return Err(format!("{k}? fps, scale, fullscreen, games, battery, low_battery, battery_below, low_power, place")),
                        }
                    }
                    st.save()?;
                    // A running one picks the new settings up when restarted.
                    if !st.live.source.is_empty() {
                        live::start(&st.live.source)?;
                    }
                }
                Some(source) => {
                    let source = if std::path::Path::new(source).is_file() { abs(source) } else { source.to_string() };
                    live::start(&source)?;
                    println!("live: {source}");
                }
            }
            return Ok(());
        }
        // Folders live in wallpapers.toml: no daemon needed.
        Some("folders") => {
            let folders = match (a(1), a(2)) {
                (Some(op @ ("add" | "remove")), Some(dir)) => forge_wallpaper::folder(&abs(dir), op == "add")?,
                (None, _) => forge_wallpaper::Settings::load().folders,
                _ => return Err("hearthctl wallpaper folders [add|remove <dir>]".into()),
            };
            for f in folders {
                println!("{f}");
            }
            return Ok(());
        }
        // An older form: hearthctl wallpaper <file>.
        Some(p) if std::path::Path::new(p).is_file() => Request::WallpaperSet { target: abs(p) },
        Some(other) => return Err(format!("wallpaper {other}? set, next, prev, current, list, fav, palette, folders")),
    };
    let sock = daemon_socket();
    let reply = match Client::connect(&sock, "hearthctl") {
        Ok(mut c) => c.request(req).map_err(|e| e.to_string())?,
        Err(_) => local_wallpaper(req)?,
    };
    // download --set: show it straight away.
    if let (Reply::Path(p), Some("download"), true) = (&reply, a(0), args.iter().any(|x| x == "--set")) {
        println!("{p}");
        return wallpaper(&["set".into(), p.clone()]);
    }
    print_wallpaper_reply(&reply, json);
    Ok(())
}

fn local_wallpaper(req: Request) -> Result<Reply, String> {
    let set = |o: forge_wallpaper::Outcome| Reply::Wallpaper(forge_ipc::WallpaperInfo { path: Some(o.path.display().to_string()), palette: o.palette });
    Ok(match req {
        Request::WallpaperSet { target } => set(forge_wallpaper::set(&target)?),
        Request::WallpaperNext => set(forge_wallpaper::step(1)?),
        Request::WallpaperPrev => set(forge_wallpaper::step(-1)?),
        Request::WallpaperCurrent => Reply::Wallpaper(forge_wallpaper::info()),
        Request::WallpaperList { folder } => {
            let items = forge_wallpaper::list(folder.as_deref().map(std::path::Path::new));
            forge_wallpaper::make_thumbnails(&items);
            Reply::Wallpapers(forge_wallpaper::list(folder.as_deref().map(std::path::Path::new)))
        }
        Request::WallpaperFavourite { path, favourite } => {
            forge_wallpaper::favourite(&path, favourite)?;
            Reply::Ok
        }
        Request::WallpaperPalette { path } => Reply::Palette(forge_wallpaper::palette(std::path::Path::new(&path))?),
        Request::WallpaperSearch { source, query, anime, page } => {
            let q = forge_wallpaper::sources::Query { text: query, anime, page, at_least: None };
            Reply::Online(forge_wallpaper::sources::search(&source, &q)?)
        }
        Request::WallpaperDownload { item } => Reply::Path(forge_wallpaper::sources::download(&item)?.display().to_string()),
        _ => Reply::Ok,
    })
}

fn print_palette(p: &forge_ipc::WallpaperPalette) {
    println!("source {}  hue {:.0}  {}", p.source, p.hue, if p.mostly_dark { "mostly dark" } else { "mostly light" });
    for (name, s) in [("light", &p.light), ("dark", &p.dark)] {
        println!("  {name:<5} primary {} secondary {} tertiary {} surface {}", s.primary, s.secondary, s.tertiary, s.surface);
    }
}

/// println! that stops quietly when the reader has gone (`… | head`).
macro_rules! out {
    ($($t:tt)*) => {{
        use std::io::Write;
        let _ = writeln!(std::io::stdout(), $($t)*);
    }};
}

fn print_wallpaper_reply(reply: &Reply, json: bool) {
    if json {
        let text = match reply {
            Reply::Wallpapers(items) => serde_json::to_string(items),
            Reply::Wallpaper(w) => serde_json::to_string(w),
            Reply::Palette(p) => serde_json::to_string(p),
            Reply::Online(items) => serde_json::to_string(items),
            Reply::Path(p) => serde_json::to_string(p),
            _ => return,
        };
        out!("{}", text.unwrap_or_default());
        return;
    }
    match reply {
        Reply::Wallpapers(items) => {
            for i in items {
                out!("{}{} {:<28} {}", if i.favourite { "*" } else { " " }, if i.cast { "F" } else { " " }, i.name, i.path);
            }
        }
        Reply::Wallpaper(w) => {
            out!("{}", w.path.as_deref().unwrap_or("no wallpaper set"));
            if let Some(p) = &w.palette {
                print_palette(p);
            }
        }
        Reply::Palette(p) => print_palette(p),
        Reply::Online(items) => {
            for i in items {
                let by = if i.author.is_empty() { String::new() } else { format!(" by {}", i.author) };
                out!("{:<14} {:<40} {}x{}{by}  {}", i.id, i.title.chars().take(40).collect::<String>(), i.width, i.height, i.page_url);
            }
        }
        Reply::Path(p) => out!("{p}"),
        _ => {}
    }
}

fn print_comp(s: &forge_ipc::CompState) {
    let ws: Vec<String> = s
        .workspaces
        .iter()
        .map(|w| format!("{}{}{}({})", if w.active { "*" } else { "" }, w.name, if w.tiling { "T" } else { "" }, w.windows))
        .collect();
    println!("workspaces: {}{}", ws.join(" "), if s.locked { "   [locked]" } else { "" });
    for o in &s.outputs {
        println!("output {}: {}x{}@{:.0}Hz at {},{} scale {}{}", o.name, o.width, o.height, o.refresh_mhz as f64 / 1000.0, o.x, o.y, o.scale, if o.primary { " (primary)" } else { "" });
    }
    for t in &s.toplevels {
        let mut flags = Vec::new();
        for (on, f) in [(t.focused, "focused"), (t.minimized, "minimized"), (t.maximized, "maximized"), (t.fullscreen, "fullscreen"), (t.xwayland, "x11")] {
            if on {
                flags.push(f);
            }
        }
        println!("  [{}] ws{} {} — {} {}", t.id, t.workspace, t.app_id, t.title, flags.join(","));
    }
}

fn watch(which: &str) -> Result<(), String> {
    let path = if which == "daemon" { daemon_socket() } else { comp_socket() };
    let mut client = Client::connect(&path, "hearthctl").map_err(|e| format!("{}: {e}", path.display()))?;
    client.subscribe().map_err(|e| e.to_string())?;
    loop {
        let ev = client.next_event().map_err(|e| e.to_string())?;
        println!("{ev:?}");
    }
}
