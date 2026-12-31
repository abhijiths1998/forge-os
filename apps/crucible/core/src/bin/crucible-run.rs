//! The part that runs as root, on the Forge OS live medium and nowhere else.
//!
//! `crucible-run inspect`: prints what the NTFS partitions allow. Reads only.
//! `crucible-run log`: prints the last install's log, which only root can read.
//! `crucible-run install`: reads a plan on the first line of stdin and the
//! password on the second, and prints one JSON event a line.
//!
//! There is no flag that lifts the two conditions.

use std::io::{BufRead, Write};
use std::path::Path;

use crucible_core::exec::{Event, Log, Places, install};
use crucible_core::plan::Plan;
use crucible_core::runner::SystemRunner;
use crucible_core::secrets::Secret;
use crucible_core::system::{LIVE_ROOT, LiveSystem, System, on_live_medium};

const LOG: &str = "/var/log/crucible.log";

fn say(value: &impl serde::Serialize) {
    let out = std::io::stdout();
    let mut out = out.lock();
    // The screens may be gone; the work goes on.
    let _ = writeln!(out, "{}", serde_json::to_string(value).unwrap_or_default());
    let _ = out.flush();
}

fn refuse(message: &str) -> ! {
    say(&Event::Failed { message: message.into(), disk_state: "Nothing on any disk was changed.".into(), log: String::new() });
    std::process::exit(1)
}

/// Gives this process a mount table of its own. The live system's services run
/// in namespaces that copy what is mounted, and keep parts of the new system
/// after it is unmounted here, which left the locked volume busy. Nothing
/// mounted from here on is seen outside, and it all goes when this process does.
fn own_mounts() -> std::io::Result<()> {
    let ok = |result: libc::c_int| if result == 0 { Ok(()) } else { Err(std::io::Error::last_os_error()) };
    // SAFETY: called while there is only one thread, and the strings outlive
    // the calls.
    unsafe {
        ok(libc::unshare(libc::CLONE_NEWNS))?;
        // Slaves: what the system mounts elsewhere is still seen from here.
        ok(libc::mount(std::ptr::null(), c"/".as_ptr(), std::ptr::null(), libc::MS_REC | libc::MS_SLAVE, std::ptr::null()))
    }
}

#[derive(serde::Deserialize)]
struct Secrets {
    password: String,
}

/// The live desktop mounts what appears on a removable disk, which would keep
/// the new system's partitions busy half way through. Whatever is made on this
/// disk, and the locked volume on it, is left alone from here on.
fn no_automount(disk: &str) {
    let Some(name) = disk.strip_prefix("/dev/").filter(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_alphanumeric())) else { return };
    let rule = format!(
        "SUBSYSTEM==\"block\", KERNEL==\"{name}*\", ENV{{UDISKS_IGNORE}}=\"1\"\nSUBSYSTEM==\"block\", ENV{{DM_NAME}}==\"{}\", ENV{{UDISKS_IGNORE}}=\"1\"\n",
        crucible_core::plan::MAPPER
    );
    let _ = std::fs::create_dir_all("/run/udev/rules.d");
    let _ = std::fs::write("/run/udev/rules.d/99-crucible.rules", rule);
    let _ = std::process::Command::new("udevadm").args(["control", "--reload"]).stdout(std::process::Stdio::null()).status();
}

fn main() {
    // SAFETY: geteuid has no preconditions.
    if unsafe { libc::geteuid() } != 0 {
        refuse("Setup needs to run as root.");
    }
    let cmdline = std::fs::read_to_string("/proc/cmdline").unwrap_or_default();
    let mounts = std::fs::read_to_string("/proc/self/mountinfo").unwrap_or_default();
    if !on_live_medium(&cmdline, &mounts) {
        refuse("Setup only runs from the Forge OS USB stick.");
    }
    let mut run = SystemRunner;
    match std::env::args().nth(1).as_deref() {
        Some("inspect") => match LiveSystem::default().machine(&mut run, true) {
            Ok(m) => say(&m.ntfs),
            Err(e) => refuse(&e),
        },
        Some("log") => match std::fs::read(LOG) {
            Ok(text) => {
                let _ = std::io::stdout().write_all(&text);
            }
            Err(e) => refuse(&format!("The log could not be read: {e}")),
        },
        Some("install") => {
            // A closed window or terminal must not stop a half-written disk.
            for signal in [libc::SIGINT, libc::SIGHUP, libc::SIGPIPE, libc::SIGTERM, libc::SIGQUIT] {
                // SAFETY: ignoring a signal installs no handler.
                unsafe { libc::signal(signal, libc::SIG_IGN) };
            }
            let lock = std::fs::File::create("/run/crucible.lock").unwrap_or_else(|e| refuse(&e.to_string()));
            if lock.try_lock().is_err() {
                refuse("Another setup is already running.");
            }
            let mut lines = std::io::stdin().lock().lines();
            let plan: Plan = lines
                .next()
                .and_then(Result::ok)
                .and_then(|l| serde_json::from_str(&l).ok())
                .unwrap_or_else(|| refuse("The plan could not be read."));
            let secrets: Secrets = lines
                .next()
                .and_then(Result::ok)
                .and_then(|l| serde_json::from_str(&l).ok())
                .unwrap_or_else(|| refuse("The password could not be read."));
            let password = Secret::new(secrets.password);
            // No sleep or lid close half way through.
            let awake = std::process::Command::new("systemd-inhibit")
                .args(["--what=sleep:shutdown:idle:handle-lid-switch:handle-power-key", "--who=Crucible", "--why=Installing Forge OS", "sleep", "infinity"])
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::null())
                .spawn()
                .ok();
            // Before anything is mounted, and before any thread is made.
            if let Err(e) = own_mounts() {
                refuse(&format!("Setup could not set itself apart from the running system: {e}"));
            }
            no_automount(&plan.choice.disk.path);
            let places = Places { target: "/run/crucible/target".into(), source: LIVE_ROOT.into(), live_etc: "/etc".into() };
            let mut log = Log::open(Path::new(LOG));
            let ok = install(&plan, &password, &mut run, &mut LiveSystem::default(), &places, &mut log, &mut |e| say(&e));
            if let Some(mut child) = awake {
                let _ = child.kill();
                let _ = child.wait();
            }
            std::process::exit(if ok { 0 } else { 1 });
        }
        _ => refuse("usage: crucible-run inspect|install|log"),
    }
}
