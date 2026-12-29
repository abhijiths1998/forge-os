//! Installing at start-up (systemd's offline update), seeing that the new
//! system works, and "Tonight at shutdown".

use super::prepare::{Plan, SYSTEM_CACHE, pacman_command, running_kernel, stage};
use super::cleanup;
use super::drivers::{self, Built};
use super::undo::{self, Top, running_from_before};
use super::{KEEP_DAYS, Phase, State, home, lock, sync_disks};
use crate::feed::{self, Release};
use crate::progress::{self, Builds, Model, Step};
use crate::sys::{Sys, plugged_in, power_ok};
use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::Stdio;
use std::sync::mpsc::RecvTimeoutError;
use std::time::{Duration, Instant, SystemTime};

const TRIGGER: &str = "system-update";
const TONIGHT: &str = "rekindle-tonight.service";
/// Starts without anyone getting in before the old system is taken.
const STARTS: u32 = 3;

fn set_trigger(sys: &Sys) -> Result<(), String> {
    let link = sys.path(TRIGGER);
    let _ = std::fs::remove_file(&link);
    std::os::unix::fs::symlink(stage(sys), link).map_err(|e| format!("cannot ask for the update at restart: {e}"))?;
    sync_disks();
    Ok(())
}

fn trigger_is_ours(sys: &Sys) -> bool {
    std::fs::read_link(sys.path(TRIGGER)).is_ok_and(|t| t == stage(sys))
}

/// Someone else's offline update is left alone.
pub fn cancel_trigger(sys: &Sys) {
    if trigger_is_ours(sys) {
        let _ = std::fs::remove_file(sys.path(TRIGGER));
        sync_disks();
    }
}

pub fn cancel(sys: &Sys) -> Result<(), String> {
    let _lock = lock(sys)?;
    cancel_trigger(sys);
    let mut state = State::load(sys);
    if state.tonight {
        // Not stopped: its stop is what installs. It finds nothing to do.
        state.tonight = false;
    }
    if state.phase == Phase::Prepared {
        state.phase = Phase::Idle;
        let _ = std::fs::remove_dir_all(stage(sys));
    }
    state.save(sys)
}

/// After a successful `prepare`: ask for the update at the next start, or keep
/// it for the next shutdown.
pub fn tonight(sys: &Sys, tonight: bool) -> Result<(), String> {
    let _lock = lock(sys)?;
    let mut state = State::load(sys);
    if state.phase != Phase::Prepared {
        return Err("Nothing is ready to install.".into());
    }
    state.tonight = tonight;
    if tonight {
        cancel_trigger(sys);
        sys.run("systemctl", &["start", TONIGHT])?;
    } else {
        set_trigger(sys)?;
    }
    state.save(sys)
}

/// ExecStop of the tonight service.
pub fn at_shutdown(sys: &Sys) -> Result<(), String> {
    let state = State::load(sys);
    if !state.tonight || state.phase != Phase::Prepared || !plugged_in(sys) {
        return Ok(());
    }
    let jobs = sys.run("systemctl", &["list-jobs", "--no-legend"])?;
    if !jobs.lines().any(|l| l.contains("poweroff.target") && l.contains("start")) {
        return Ok(());
    }
    set_trigger(sys)?;
    // The shutdown becomes a restart into the update, which powers off.
    let reboot = ["--no-block", "--job-mode=replace-irreversibly", "start", "reboot.target"];
    if let Err(e) = sys.run("systemctl", &reboot) {
        cancel_trigger(sys);
        return Err(format!("the shutdown could not be turned into a restart: {e}"));
    }
    Ok(())
}

fn plymouth(sys: &Sys, args: &[&str]) {
    let _ = sys.run("plymouth", args);
}

fn say(sys: &Sys, text: &str) {
    println!("{text}");
    plymouth(sys, &["display-message", &format!("--text={text}")]);
}

fn finish(sys: &Sys, off: bool) -> Result<(), String> {
    sync_disks();
    sys.run("systemctl", &["--no-block", if off { "poweroff" } else { "reboot" }]).map(|_| ())
}

/// The offline update. Every way out restarts into a system that works.
pub fn boot_apply(sys: &Sys) -> Result<(), String> {
    if !trigger_is_ours(sys) {
        return Ok(());
    }
    // First, so that nothing that goes wrong can make a loop of it.
    cancel_trigger(sys);
    let _lock = lock(sys)?;
    let mut state = State::load(sys);
    let off = state.tonight;
    state.tonight = false;
    if state.phase != Phase::Prepared {
        return finish(sys, off);
    }
    if let Err(why) = install(sys, &mut state) {
        state.phase = if state.phase == Phase::WentBack { Phase::WentBack } else { Phase::Failed };
        state.message = why;
        state.when = feed::now();
        state.save(sys)?;
    }
    finish(sys, off)
}

fn installed_list(sys: &Sys, config: &Path) -> String {
    let db = sys.path("var/lib/pacman");
    crate::sys::output(pacman_command(sys, config, &db).arg("-Q")).unwrap_or_default()
}

/// "name version" of each installed package that the release has too.
pub(super) fn forge_installed(sys: &Sys, config: &Path, release: &Release) -> Vec<String> {
    installed_list(sys, config)
        .lines()
        .filter(|l| l.split_once(' ').is_some_and(|(n, _)| release.packages.iter().any(|p| p.name == n)))
        .map(str::to_string)
        .collect()
}

fn install(sys: &Sys, state: &mut State) -> Result<(), String> {
    let dir = stage(sys);
    let e = |e: std::io::Error| e.to_string();
    let plan: Plan = serde_json::from_slice(&std::fs::read(dir.join("plan.json")).map_err(e)?).map_err(|e| e.to_string())?;
    let release: Release =
        serde_json::from_slice(&std::fs::read(dir.join("release.json")).map_err(e)?).map_err(|e| e.to_string())?;
    if !power_ok(sys) {
        return Err("Not installed: the battery was below 30 %.".into());
    }
    let started = SystemTime::now();
    let what = format!("Updating to Forge {}", plan.version);
    plymouth(sys, &["change-mode", "--system-upgrade"]);
    say(sys, &what);

    // Nothing else runs in system-update.target: a lock here was left behind.
    let _ = std::fs::remove_file(sys.path("var/lib/pacman/db.lck"));
    let config = dir.join("pacman.conf");
    let before = installed_list(sys, &config);
    if !plan.forge.is_empty() && plan.forge != forge_installed(sys, &config, &release) {
        let _ = std::fs::remove_dir_all(&dir);
        return Err("Forge was changed by pacman after this update was prepared. Nothing was done; look for updates again.".into());
    }

    let had = drivers::built(sys);
    let mut screen = Screen::new(sys, &plan, &had);
    screen.show(Step::Install, 0.0);
    state.undo = false;
    // An entry left from last time holds a kernel older than today's.
    undo::disarm(sys);
    match undo::possible(sys) {
        Ok(()) => {
            undo::make_before(sys, state).inspect_err(|_| undo::forget(sys))?;
            if undo::arm(sys, "tried") {
                state.undo = true;
            } else {
                // Without the start-up entry nothing would bring the old one back.
                undo::disarm(sys);
                undo::forget(sys);
                if !state.without_undo {
                    return Err("The way back could not be set up at start-up. Nothing was installed.".into());
                }
            }
        }
        Err(why) if !state.without_undo => return Err(why),
        Err(_) => {}
    }
    state.phase = Phase::Installing;
    state.when = feed::now();
    state.save(sys)?;

    // The databases the transaction was worked out with become the system's.
    let synced = sys.path("var/lib/pacman/sync");
    std::fs::create_dir_all(&synced).map_err(e)?;
    // A signature that `pacman -Sy` left here is of the database before; beside
    // the new one pacman would call that invalid.
    for f in std::fs::read_dir(dir.join("db/sync")).map_err(e)?.flatten() {
        let mut sig = synced.join(f.file_name()).into_os_string();
        sig.push(".sig");
        let _ = std::fs::remove_file(sig);
    }
    for f in std::fs::read_dir(dir.join("db/sync")).map_err(e)?.flatten() {
        std::fs::copy(f.path(), synced.join(f.file_name())).map_err(e)?;
    }

    let mut c = pacman_command(sys, &config, &sys.path("var/lib/pacman"));
    c.args([if plan.alone { "-S" } else { "-Su" }, "--noconfirm", "--cachedir"]).arg(dir.join("cache")).arg("--cachedir").arg(sys.path(SYSTEM_CACHE));
    for name in &plan.ignore {
        c.args(["--ignore", name]);
    }
    c.args(&plan.targets);
    let (ok, log) = run_logged(sys, c, &mut screen);
    if ok {
        screen.show(Step::Finish, 0.0);
    }
    // The next `pacman -Sy` fetches the signed database and its signature.
    let _ = std::fs::remove_file(synced.join(format!("{}.db", feed::REPO)));
    let mut trouble = if !ok {
        Some(format!("Installing stopped: {}", last_error(&log)))
    } else {
        boot_trouble(sys, &log, &had)
    };
    // A driver that was there for a kernel must be there for its successor.
    let lost = drivers::lost(&had, &drivers::built(sys));
    if ok && !lost.is_empty() {
        trouble = Some(format!("The driver {} could not be built for the new kernel.", lost.join(", ")));
        state.blocked =
            crate::plan::Blocked { packages: plan.kernels.clone(), held: plan.held.clone(), drivers: plan.drivers.clone() };
        // The restored system must remember what to wait for.
        state.save(sys)?;
    }
    sync_disks();

    if let Some(why) = trouble {
        if !state.undo {
            return Err(format!("{why} There is no way back on this computer; check it before going on."));
        }
        // An untouched system needs no going back.
        if !ok && installed_list(sys, &config) == before {
            undo::disarm(sys);
            undo::forget(sys);
            state.undo = false;
            return Err(format!("{why} Nothing was changed."));
        }
        say(sys, "Something went wrong. Going back.");
        undo::restore(sys, &why, false)?;
        state.phase = Phase::WentBack;
        state.undo = false;
        return Err(why);
    }

    let built = serde_json::to_vec(&drivers::built(sys)).map_err(|e| e.to_string())?;
    crate::sys::write_atomic(&home(sys).join("drivers.json"), &built).map_err(e)?;
    state.phase = Phase::Installed;
    state.installed = plan.version.clone();
    state.live = false;
    state.starts = 0;
    state.when = feed::now();
    state.message.clear();
    state.packages = release.packages.iter().map(|p| p.name.clone()).collect();
    state.pacnew = new_pacnew(&sys.path("etc"), started);
    state.save(sys)?;
    let _ = std::fs::remove_dir_all(&dir);
    if state.undo {
        undo::arm(sys, "new");
    }
    screen.builds.learn(sys);
    screen.done();
    Ok(())
}

/// The restart screen: the same steps and number as the page had.
struct Screen<'a> {
    sys: &'a Sys,
    what: String,
    model: Model,
    builds: Builds,
    /// How many times a driver gets built in this update, as far as known.
    expected: u32,
    graphics: bool,
    kernels: usize,
    images: usize,
    shown: (u8, Option<Step>),
}

impl<'a> Screen<'a> {
    fn new(sys: &'a Sys, plan: &Plan, had: &Built) -> Screen<'a> {
        // A driver that changes is built for every kernel, a kernel that
        // changes gets every driver.
        let changing = |base: &str| !plan.drivers.is_empty() || plan.kernels.iter().any(|k| crate::plan::name_of(k) == base);
        let expected = had.iter().filter(|(k, _)| changing(k)).map(|(_, d)| d.len() as u32).sum::<u32>();
        Screen {
            sys,
            what: format!("Updating to Forge {}", plan.version),
            model: Model::new(true, progress::has_drivers(sys)),
            builds: Builds::new(sys.path("var/lib/dkms")),
            expected: expected.max(1),
            graphics: had.values().flatten().any(|(n, _)| n.starts_with("nvidia")),
            kernels: drivers::kernels(sys).len().max(1),
            images: 0,
            shown: (0, None),
        }
    }

    fn show(&mut self, step: Step, fraction: f64) {
        let at = self.model.at(step, fraction);
        self.say(at.percent, step);
    }

    fn say(&mut self, percent: u8, step: Step) {
        if self.shown == (percent, Some(step)) {
            return;
        }
        self.shown = (percent, Some(step));
        plymouth(self.sys, &["system-update", &format!("--progress={percent}")]);
        let text = format!("{}: {} ({percent} %)", self.what, step.sentence(self.graphics));
        plymouth(self.sys, &["display-message", &format!("--text={text}")]);
    }

    fn done(&mut self) {
        let at = self.model.done();
        self.say(at.percent, Step::Finish);
    }

    /// One line of what pacman and its hooks say.
    fn line(&mut self, line: &str) {
        // A hook's line by its whole name: before the packages, pacman has hooks
        // that remove drivers and start-up images.
        let hook = |name: &str| line.starts_with('(') && line.split_once(") ").is_some_and(|(_, d)| d.starts_with(name));
        if let Some((n, m)) = percent(line) {
            self.show(Step::Install, f64::from(n) / f64::from(m));
        } else if line.starts_with("==> dkms install ") || hook("Install DKMS modules") {
            self.show(Step::Build, 0.0);
        } else if hook("Updating linux initcpios") {
            self.show(Step::Images, 0.0);
        } else if line.starts_with("==> Building image from preset") {
            self.images += 1;
            self.show(Step::Images, (self.images - 1) as f64 / self.kernels as f64);
        }
    }

    /// A driver that is being built says so only in its own log.
    fn look(&mut self) {
        let (finished, current) = self.builds.look(self.sys);
        let Some((driver, share)) = current else { return };
        self.graphics = driver.starts_with("nvidia");
        let all = self.expected.max(finished + 1);
        self.show(Step::Build, (f64::from(finished) + share) / f64::from(all));
    }
}

/// Runs pacman, keeping what it says and moving the progress screen.
fn run_logged(sys: &Sys, mut c: std::process::Command, screen: &mut Screen) -> (bool, String) {
    let mut log = std::fs::OpenOptions::new().create(true).append(true).open(sys.path("var/log/rekindle.log")).ok();
    let mut said = String::new();
    // One pipe for both, so that the order is kept.
    let Ok((read, write)) = std::io::pipe() else { return (false, "no pipe".into()) };
    let Ok(write2) = write.try_clone() else { return (false, "no pipe".into()) };
    c.stdin(Stdio::null()).stdout(write).stderr(write2);
    let child = c.spawn();
    drop(c);
    let mut child = match child {
        Ok(c) => c,
        Err(e) => return (false, format!("error: {e}")),
    };
    // Read apart: minutes can pass with nothing said, while a driver is built.
    let (send, lines) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        for line in BufReader::new(read).split(b'\n').map_while(Result::ok) {
            if send.send(line).is_err() {
                break;
            }
        }
    });
    let mut looked = Instant::now();
    loop {
        match lines.recv_timeout(Duration::from_millis(500)) {
            Ok(line) => {
                let line = String::from_utf8_lossy(&line).into_owned();
                println!("{line}");
                if let Some(f) = log.as_mut() {
                    let _ = writeln!(f, "{line}");
                }
                screen.line(&line);
                said.push_str(&line);
                said.push('\n');
                if said.len() > 1 << 20 {
                    let cut = said.ceil_char_boundary(said.len() / 2);
                    said.drain(..cut);
                }
            }
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => break,
        }
        if looked.elapsed() >= Duration::from_secs(1) {
            looked = Instant::now();
            screen.look();
        }
    }
    (child.wait().is_ok_and(|s| s.success()), said)
}

/// "(3/10) upgrading hearth" is 3 of 10.
fn percent(line: &str) -> Option<(u32, u32)> {
    let (n, rest) = line.trim_start().strip_prefix('(')?.split_once('/')?;
    let (m, rest) = rest.split_once(')')?;
    let rest = rest.trim_start();
    if !["upgrading", "installing", "reinstalling", "removing"].iter().any(|w| rest.starts_with(w)) {
        return None;
    }
    let (n, m): (u32, u32) = (n.trim().parse().ok()?, m.parse().ok()?);
    (m > 0).then_some((n.min(m), m))
}

fn last_error(log: &str) -> String {
    log.lines()
        .rfind(|l| l.starts_with("error:"))
        .map(|l| l.trim_start_matches("error: ").to_string())
        .unwrap_or_else(|| "pacman failed".into())
}

/// The running kernel has its drivers, as the update left them.
fn drivers_present(sys: &Sys) -> bool {
    let Ok(want) = std::fs::read(home(sys).join("drivers.json")) else { return true };
    let mut want: Built = serde_json::from_slice(&want).unwrap_or_default();
    let kernel = running_kernel(sys);
    want.retain(|k, _| *k == kernel);
    drivers::lost(&want, &drivers::built(sys)).is_empty()
}

/// pacman counts a kernel image or a driver that could not be built as success.
/// The one failure that is no trouble is a driver that a kernel did not have
/// before either, such as NVIDIA's on a kernel it has never compiled for.
fn boot_trouble(sys: &Sys, log: &str, had: &Built) -> Option<String> {
    if unexplained(log, &drivers::kernels(sys), had) {
        return Some("The start-up image or a driver could not be built.".into());
    }
    for e in std::fs::read_dir(sys.path("usr/lib/modules")).into_iter().flatten().flatten() {
        let Ok(base) = std::fs::read_to_string(e.path().join("pkgbase")) else { continue };
        let base = base.trim();
        for f in [format!("vmlinuz-{base}"), format!("initramfs-{base}.img")] {
            if sys.path("boot").join(&f).metadata().map_or(true, |m| m.len() == 0) {
                return Some(format!("/boot/{f} is missing after the update."));
            }
        }
    }
    None
}

/// An error in what the dkms and mkinitcpio hooks said that is not about a
/// driver some kernel never had. What cannot be told apart counts.
fn unexplained(log: &str, kernels: &BTreeMap<String, String>, had: &Built) -> bool {
    let never_had = |kernel: &str, module: &str| {
        let driver = module.split('/').next().unwrap_or_default();
        kernels.get(kernel).and_then(|base| had.get(base)).is_some_and(|had| {
            !driver.is_empty() && !had.iter().any(|(n, _)| n.starts_with(driver) || driver.starts_with(n.as_str()))
        })
    };
    // The module dkms is on, per kernel, and the image mkinitcpio is on.
    let mut building = BTreeMap::new();
    let mut image = "";
    for line in log.lines() {
        if let Some(run) = line.strip_prefix("==> dkms install ") {
            let mut words = run.split_whitespace().skip_while(|w| w.starts_with('-'));
            if let (Some(module), Some("-k"), Some(kernel)) = (words.next(), words.next(), words.next()) {
                building.insert(kernel, module);
            }
        } else if let Some(k) = line.strip_prefix("==> Starting build: ") {
            image = k.trim_matches('\'');
        } else if line.starts_with("==> Building image") {
            image = "";
        } else if let Some((_, rest)) = line.split_once("Bad return status for module build on kernel: ") {
            let kernel = rest.split_whitespace().next().unwrap_or_default();
            if !building.get(kernel).is_some_and(|m| never_had(kernel, m)) {
                return true;
            }
        } else if let Some(error) = line.strip_prefix("==> ERROR: ") {
            let words: Vec<&str> = error.trim_end_matches('.').split_whitespace().collect();
            let passed = match words.as_slice() {
                ["Missing", kernel, "kernel", "headers", "for", "module", module] => never_had(kernel, module),
                ["Missing", "dependencies", "to", "install", "module", module, "for", "kernel", kernel] => {
                    never_had(kernel, module)
                }
                ["module", "not", "found:", module] => {
                    let module = module.trim_matches('\'');
                    module.starts_with("nvidia") && never_had(image, "nvidia")
                }
                _ => false,
            };
            if !passed {
                return true;
            }
        }
    }
    false
}

fn new_pacnew(dir: &Path, since: SystemTime) -> Vec<String> {
    let mut out = Vec::new();
    let mut left = vec![dir.to_path_buf()];
    while let Some(d) = left.pop() {
        for e in std::fs::read_dir(d).into_iter().flatten().flatten() {
            let Ok(m) = e.metadata() else { continue };
            if m.is_dir() {
                left.push(e.path());
            } else if e.path().extension().is_some_and(|x| x == "pacnew")
                // ctime: the file keeps the time it was packaged with.
                && std::os::unix::fs::MetadataExt::ctime(&m) as u64 + 2 >= since.duration_since(SystemTime::UNIX_EPOCH).map_or(0, |d| d.as_secs())
            {
                out.push(e.path().to_string_lossy().into_owned());
            }
        }
    }
    out.sort();
    out
}

/// Whether a person has been on the desktop long enough for it to count.
fn someone_is_in(sys: &Sys, long_enough: Duration) -> bool {
    let up = std::fs::read_to_string(sys.path("proc/uptime"))
        .ok()
        .and_then(|s| s.split(' ').next()?.parse::<f64>().ok())
        .unwrap_or(0.0);
    let sessions = sys.run("loginctl", &["list-sessions", "--no-legend"]).unwrap_or_default();
    sessions.lines().filter_map(|l| l.split_whitespace().next()).any(|id| {
        let Ok(p) = sys.run("loginctl", &["show-session", id, "-pClass", "-pType", "-pState", "-pTimestampMonotonic"]) else {
            return false;
        };
        let has = |k: &str| p.lines().any(|l| l == k);
        let since = p
            .lines()
            .find_map(|l| l.strip_prefix("TimestampMonotonic="))
            .and_then(|v| v.parse::<u64>().ok())
            .unwrap_or(u64::MAX);
        has("Class=user")
            && (has("Type=wayland") || has("Type=x11"))
            && has("State=active")
            && up - since as f64 / 1e6 >= long_enough.as_secs_f64()
    })
}

/// The service that runs at every start.
pub fn watch(sys: &Sys, long_enough: Duration, poll: Duration, give_up: Duration) -> Result<(), String> {
    let state = State::load(sys);
    // A power cut while installing says nothing about the kernel.
    let tried = state.phase != Phase::Installing;
    let back = |why: &str| -> Result<(), String> {
        let _lock = lock(sys)?;
        undo::restore(sys, why, tried)?;
        finish(sys, false)
    };
    // Started from the old entry: the new system did not come up.
    if running_from_before(sys) {
        return back("The new version did not start, so Forge went back.");
    }
    match state.phase {
        Phase::Installing => {
            if state.undo {
                back("The computer stopped while the update was being installed, so Forge went back.")
            } else {
                let mut s = state;
                s.phase = Phase::Failed;
                s.message = "The computer stopped while the update was being installed. There is no way back on it.".into();
                s.save(sys)
            }
        }
        Phase::Installed => {
            let mut s = state;
            s.starts += 1;
            s.save(sys)?;
            if s.undo {
                if s.starts >= STARTS {
                    return back("The new version did not start properly, so Forge went back.");
                }
                undo::arm(sys, "seen");
            }
            let from = Instant::now();
            while from.elapsed() < give_up {
                if someone_is_in(sys, long_enough) && drivers_present(sys) {
                    // Busy is not broken: try again.
                    let Ok(_lock) = lock(sys) else {
                        std::thread::sleep(poll);
                        continue;
                    };
                    let mut s = State::load(sys);
                    if s.phase == Phase::Installed {
                        s.phase = Phase::Good;
                        s.save(sys)?;
                        // Gives /boot its room back; "Go back" makes it again.
                        undo::disarm(sys);
                    }
                    if s.phase == Phase::Good {
                        cleanup::after_update(sys);
                    }
                    return Ok(());
                }
                std::thread::sleep(poll);
            }
            Ok(())
        }
        Phase::Prepared if state.tonight => sys.run("systemctl", &["start", TONIGHT]).map(|_| ()),
        _ => {
            let good = state.phase == Phase::Good;
            if good && let Ok(_lock) = lock(sys) {
                cleanup::settle(sys);
            }
            tidy(sys, state);

            // Left over from an earlier start. Once somebody is in, the network is up.
            let from = Instant::now();
            while good && cleanup::pending(sys) && from.elapsed() < give_up {
                if someone_is_in(sys, long_enough) {
                    let Ok(_lock) = lock(sys) else {
                        std::thread::sleep(poll);
                        continue;
                    };
                    if State::load(sys).phase == Phase::Good {
                        cleanup::after_update(sys);
                    }
                    break;
                }
                std::thread::sleep(poll);
            }
            Ok(())
        }
    }
}

/// Throws away what is no longer offered.
fn tidy(sys: &Sys, mut state: State) {
    let Ok(_lock) = lock(sys) else { return };
    if state.phase == Phase::WentBack {
        undo::disarm(sys);
    }
    let expired = state.undo && feed::now() > state.when + KEEP_DAYS * 86400;
    if expired || state.phase == Phase::WentBack {
        if expired {
            state.undo = false;
            let _ = state.save(sys);
        }
        if home(sys).join("boot-before").exists() {
            undo::forget(sys);
        }
    }
    if let Ok(top) = Top::mount(sys) {
        top.sweep(false);
    }
}
