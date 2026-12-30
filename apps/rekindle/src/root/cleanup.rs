//! A clean-up the person chose, done as part of updating: Arch's newest kernel
//! as the default, and a few large packages gone. Nothing without the choice.
//!
//! The kernel is switched by a pacman hook, after the drivers and start-up
//! images are built, so that it also works when an older Rekindle installs the
//! update. Packages go only once the new system is marked good.

use super::{drivers, login};
use super::prepare::{pacman_command, running_kernel};
use crate::sys::{Sys, output, write_atomic};
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::Read;
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

/// The only packages a clean-up may remove.
pub const REMOVABLE: [&str; 5] = ["linux-zen", "linux-zen-headers", "ollama-cuda", "cuda", "cccl"];
const ZEN: [&str; 2] = ["linux-zen", "linux-zen-headers"];
const TOP: &str = "GRUB_TOP_LEVEL=";
const LINUX: &str = "vmlinuz-linux";

/// What the person chose. All off unless there is a file.
#[derive(Serialize, Deserialize, Default, Debug, Clone, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Choices {
    pub newest_kernel: bool,
    pub remove: Vec<String>,
    /// Leave the login screen as it is (root/login.rs). Written only when set:
    /// an older Rekindle takes no choice that names it.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub keep_sddm: bool,
}

/// What was done, for the page. A file of its own: an older Rekindle that
/// installs the update writes `state.json` over without knowing these.
#[derive(Serialize, Deserialize, Default, Debug, Clone, PartialEq)]
#[serde(default)]
pub struct Record {
    /// The newest kernel was made the default once; a later change by hand stays.
    pub kernel_done: bool,
    pub kernel_why: String,
    pub removed: Vec<String>,
    pub packages_why: String,
    /// pacman is removing for the clean-up: a lock that outlives the computer's
    /// start was left by us.
    pub removing: bool,
}

fn file(sys: &Sys, name: &str) -> PathBuf {
    super::home(sys).join(name)
}

pub fn record(sys: &Sys) -> Record {
    std::fs::read(file(sys, "cleanup.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

fn keep(sys: &Sys, record: &Record) {
    let done = serde_json::to_vec(record).map_err(|e| e.to_string());
    if let Err(e) = done.and_then(|d| write_atomic(&file(sys, "cleanup.json"), &d).map_err(|e| e.to_string())) {
        println!("The clean-up could not be noted: {e}");
    }
}

pub fn parse(bytes: &[u8]) -> Result<Choices, String> {
    let c: Choices = serde_json::from_slice(bytes).map_err(|e| e.to_string())?;
    match c.remove.iter().find(|n| !REMOVABLE.contains(&n.as_str())) {
        Some(other) => Err(format!("{other:?} is not something a clean-up may remove")),
        None => Ok(c),
    }
}

/// After the first good start since an update the homes are not asked again:
/// root's copy is written, also where nobody chose anything.
pub(super) fn settle(sys: &Sys) {
    clear_our_lock(sys);
    let own = file(sys, "choices.json");
    if choices(sys) == Choices::default()
        && !own.exists()
        && let Err(e) = write_atomic(&own, br#"{"newest_kernel":false,"remove":[]}"#)
    {
        println!("The clean-up choices could not be kept: {e}");
    }
}

/// pacman's lock after a power cut in the middle of the clean-up. Nobody else
/// takes it away, and no update or removal gets past it.
fn clear_our_lock(sys: &Sys) {
    let mut note = record(sys);
    if !note.removing {
        return;
    }
    let lock = sys.path("var/lib/pacman/db.lck");
    let up = std::fs::read_to_string("/proc/uptime")
        .ok()
        .and_then(|u| u.split(['.', ' ']).next()?.parse::<u64>().ok());
    let age = lock.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok());
    match (up, age) {
        // Made since this start: somebody may be holding it.
        (Some(up), Some(age)) if age.as_secs() <= up => return,
        (Some(_), Some(_)) => {
            println!("Removing pacman's lock, left when the computer stopped during the clean-up.");
            let _ = std::fs::remove_file(&lock);
        }
        _ => {}
    }
    note.removing = false;
    keep(sys, &note);
}

/// Root's copy. The first time there is none, it is taken from what an
/// administrator of this computer left in their home: an older Rekindle cannot
/// hand a choice on. Once root has it, the home is not read again.
pub fn choices(sys: &Sys) -> Choices {
    let own = file(sys, "choices.json");
    if let Ok(b) = std::fs::read(&own) {
        return parse(&b).unwrap_or_default();
    }
    let mut got: Option<Choices> = None;
    for (uid, home) in admins(sys) {
        match request(&sys.path(&home), uid) {
            Ok(Some(c)) => {
                let all = got.get_or_insert_default();
                all.newest_kernel |= c.newest_kernel;
                all.keep_sddm |= c.keep_sddm;
                all.remove.extend(c.remove);
                all.remove.sort();
                all.remove.dedup();
            }
            Ok(None) => {}
            Err(why) => println!("The clean-up asked for in {home}/.config/rekindle/choices.json is not taken: {why}."),
        }
    }
    let Some(c) = got else { return Choices::default() };
    let kept = serde_json::to_vec(&c).map_err(|e| e.to_string());
    if let Err(e) = kept.and_then(|d| write_atomic(&own, &d).map_err(|e| e.to_string())) {
        println!("The clean-up choices could not be kept: {e}");
    }
    c
}

/// Root's copy as it is, readable by anyone; nothing is taken from a home.
pub fn kept_choices(sys: &Sys) -> Option<Choices> {
    std::fs::read(file(sys, "choices.json")).ok().map(|b| parse(&b).unwrap_or_default())
}

/// The choice handed over with an update, under its password: the only way
/// root's copy is replaced. One that names anything else is not taken, the
/// page says why, and the update goes on.
pub(super) fn take(sys: &Sys, asked: &[u8]) -> Result<(), String> {
    let mut record = record(sys);
    match parse(asked) {
        Ok(new) => {
            let data = serde_json::to_vec(&new).map_err(|e| e.to_string())?;
            write_atomic(&file(sys, "choices.json"), &data).map_err(|e| format!("cannot keep the clean-up choice: {e}"))?;
            // Asked for again after it was done once: it is done again.
            if new.newest_kernel {
                record.kernel_done = false;
            }
            record.kernel_why.clear();
            record.packages_why.clear();
        }
        Err(why) => {
            println!("The clean-up choice is not taken: {why}.");
            record.packages_why = format!("the choice was not taken, {why}");
        }
    }
    keep(sys, &record);
    Ok(())
}

/// What could be cleaned up here: whether Arch's newest kernel is installed but
/// not the default, and which of the removable packages are installed, with
/// the room each takes.
pub fn offer(sys: &Sys) -> (bool, Vec<(String, u64)>) {
    let grub = std::fs::read_to_string(sys.path("etc/default/grub"));
    let kernel = installed(sys, "linux")
        && running_kernel(sys) != "linux"
        && grub.is_ok_and(|g| !g.lines().any(|l| l.trim() == format!("{TOP}\"/boot/{LINUX}\"")));
    let db = sys.path("var/lib/pacman/local");
    let mut packages: Vec<(String, u64)> = std::fs::read_dir(db)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let folder = e.file_name().to_string_lossy().into_owned();
            let name = folder.rsplitn(3, '-').nth(2)?;
            let name = REMOVABLE.iter().find(|r| **r == name)?.to_string();
            let desc = std::fs::read_to_string(e.path().join("desc")).unwrap_or_default();
            let size = desc.lines().skip_while(|l| *l != "%SIZE%").nth(1).and_then(|s| s.parse().ok());
            Some((name, size.unwrap_or(0)))
        })
        .collect();
    packages.sort_by_key(|(_, size)| std::cmp::Reverse(*size));
    (kernel, packages)
}

/// (uid, home) of the members of `wheel`.
fn admins(sys: &Sys) -> Vec<(u32, String)> {
    let read = |p: &str| std::fs::read_to_string(sys.path(p)).unwrap_or_default();
    let group = read("etc/group");
    let Some(wheel) = group.lines().map(|l| l.split(':').collect::<Vec<_>>()).find(|f| f.len() == 4 && f[0] == "wheel")
    else {
        return vec![];
    };
    let members: Vec<&str> = wheel[3].split(',').collect();
    read("etc/passwd")
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            (f.len() == 7 && f[5].starts_with('/') && (members.contains(&f[0]) || f[3] == wheel[2]))
                .then(|| Some((f[2].parse().ok()?, f[5].to_string())))?
        })
        .collect()
}

fn open_in(dir: &File, name: &str, flags: i32) -> std::io::Result<File> {
    let name = std::ffi::CString::new(name).map_err(std::io::Error::other)?;
    let flags = flags | libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    let fd = unsafe { libc::openat(dir.as_raw_fd(), name.as_ptr(), flags) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(unsafe { File::from_raw_fd(fd) })
}

/// The user's request. No link is followed below the home, and everything is
/// asked of the file that was opened, not of its name.
fn request(home: &Path, uid: u32) -> Result<Option<Choices>, String> {
    let step = |r: std::io::Result<File>| match r {
        Ok(f) => Ok(Some(f)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) if matches!(e.raw_os_error(), Some(libc::ELOOP | libc::ENOTDIR)) => Err("there is a link on the way to it".to_string()),
        Err(e) => Err(e.to_string()),
    };
    let meta = |f: &File| f.metadata().map_err(|e| e.to_string());
    let Some(mut at) = step(File::open(home))? else { return Ok(None) };
    for part in [".config", "rekindle"] {
        let Some(next) = step(open_in(&at, part, libc::O_DIRECTORY))? else { return Ok(None) };
        let m = meta(&next)?;
        if m.uid() != uid || m.mode() & 0o002 != 0 {
            return Err(format!("{part} is not that person's own folder"));
        }
        at = next;
    }
    // Not blocking, should it be a pipe.
    let Some(f) = step(open_in(&at, "choices.json", libc::O_NONBLOCK))? else { return Ok(None) };
    let m = meta(&f)?;
    if !m.is_file() {
        return Err("it is not a file".into());
    }
    if m.uid() != uid {
        return Err("it belongs to someone else".into());
    }
    if m.mode() & 0o022 != 0 {
        return Err("others may write it".into());
    }
    let mut text = Vec::new();
    f.take(4097).read_to_end(&mut text).map_err(|e| e.to_string())?;
    if text.len() > 4096 {
        return Err("it is too large".into());
    }
    parse(&text).map(Some)
}

/// Going back: `target`, the system gone back to, does not change its kernel
/// again. Removing what was chosen stays. Errors must not stop going back.
pub(super) fn stay(sys: &Sys, target: &Sys) {
    let mut chosen = choices(sys);
    let mut record = record(target);
    if !chosen.newest_kernel || record.kernel_done {
        return;
    }
    chosen.newest_kernel = false;
    record.kernel_why = "you went back to the version before, so the kernel is left as it is".into();
    if let Ok(data) = serde_json::to_vec(&chosen) {
        let _ = write_atomic(&file(target, "choices.json"), &data);
    }
    keep(target, &record);
}

/// Whether this package is about to go, so that nothing is built for it.
pub fn removes(sys: &Sys, name: &str) -> bool {
    choices(sys).remove.iter().any(|n| n == name) && !(ZEN.contains(&name) && running_kernel(sys) == "linux-zen")
}

/// The kernel release of an installed kernel package.
fn release_of(sys: &Sys, base: &str) -> Option<String> {
    drivers::kernels(sys).into_iter().find(|(_, b)| b == base).map(|(release, _)| release)
}

/// Makes the newest kernel the default, if chosen and it is safe to. Says why
/// when not, and leaves everything as it was. Takes no lock: it runs inside
/// pacman, inside a run that holds it.
pub fn kernel_default(sys: &Sys) {
    if !choices(sys).newest_kernel || record(sys).kernel_done {
        return;
    }
    let done = switch(sys);
    let mut record = record(sys);
    match done {
        Ok(()) => {
            println!("The newest kernel now starts by default.");
            record.kernel_done = true;
            record.kernel_why.clear();
        }
        Err(why) => {
            println!("The newest kernel does not start by default yet: {why}.");
            record.kernel_why = why;
        }
    }
    keep(sys, &record);
}

fn switch(sys: &Sys) -> Result<(), String> {
    let release = release_of(sys, "linux").ok_or("Arch's linux kernel is not installed")?;
    let module = drivers::has_module(&sys.path("usr/lib/modules").join(&release));
    if drivers::uses_nvidia(sys) && !module {
        return Err(format!("there is no NVIDIA driver for {release} yet"));
    }
    if !sys.path("boot/grub/grub.cfg").exists() {
        return Err("this computer does not start through GRUB".into());
    }
    first_entry_starts(sys)?;
    // A driver built just now is not in the image made before it. The output is
    // kept to ourselves: an older Rekindle reads errors in pacman's as its own.
    sys.run("mkinitcpio", &["-p", "linux"]).map_err(|_| "the start-up image of the new kernel could not be made")?;
    for f in [LINUX, "initramfs-linux.img"] {
        if sys.path("boot").join(f).metadata().map_or(true, |m| m.len() == 0) {
            return Err(format!("/boot/{f} is missing"));
        }
    }
    top_level(sys, LINUX)
}

/// GRUB_TOP_LEVEL says which entry comes first; that one starts by itself only
/// where GRUB_DEFAULT is 0 or not set.
fn first_entry_starts(sys: &Sys) -> Result<(), String> {
    let conf = std::fs::read_to_string(sys.path("etc/default/grub")).map_err(|e| format!("/etc/default/grub: {e}"))?;
    let set = conf.lines().rev().find_map(|l| l.trim().strip_prefix("GRUB_DEFAULT="));
    match set.map(|v| v.trim_matches(['"', '\''])) {
        None | Some("0") => Ok(()),
        Some(other) => Err(format!("GRUB_DEFAULT is {other}, so the start menu does not start its first entry")),
    }
}

/// Puts `image` first in the start menu, or leaves everything as it was.
fn top_level(sys: &Sys, image: &str) -> Result<(), String> {
    let conf = sys.path("etc/default/grub");
    let was = std::fs::read_to_string(&conf).map_err(|e| format!("/etc/default/grub: {e}"))?;
    let mut now: String = was.lines().filter(|l| !l.trim_start().starts_with(TOP)).map(|l| format!("{l}\n")).collect();
    now.push_str(&format!("{TOP}\"/boot/{image}\"\n"));
    write_atomic(&conf, now.as_bytes()).map_err(|e| e.to_string())?;
    menu(sys, Some(image)).inspect_err(|_| {
        let _ = write_atomic(&conf, was.as_bytes());
    })
}

/// Before Zen's images go: the start menu must be GRUB's and must start another
/// kernel by itself. Else it is made to, with the kernel the person runs, or
/// with `linux`.
fn start_without_zen(sys: &Sys) -> Result<(), String> {
    let menu = std::fs::read_to_string(sys.path("boot/grub/grub.cfg")).map_err(|_| "this computer does not start through GRUB")?;
    first_entry_starts(sys)?;
    if images(&menu).first().is_some_and(|f| *f != "vmlinuz-linux-zen") {
        return Ok(());
    }
    let running = running_kernel(sys);
    let fits = |base: &str| {
        base != "linux-zen"
            && drivers::kernels(sys).iter().any(|(release, b)| {
                b == base && (!drivers::uses_nvidia(sys) || drivers::has_module(&sys.path("usr/lib/modules").join(release)))
            })
            && [format!("vmlinuz-{base}"), format!("initramfs-{base}.img")]
                .iter()
                .all(|f| sys.path("boot").join(f).metadata().is_ok_and(|m| m.len() > 0))
    };
    let base = [running.as_str(), "linux"]
        .into_iter()
        .find(|b| fits(b))
        .ok_or("no other kernel is complete enough to start by default")?;
    top_level(sys, &format!("vmlinuz-{base}"))
}

/// Holds off the signal a shutdown sends, until dropped. Programs started
/// meanwhile do not see it either.
struct Uncut(libc::sighandler_t);

impl Uncut {
    fn new() -> Uncut {
        Uncut(unsafe { libc::signal(libc::SIGTERM, libc::SIG_IGN) })
    }
}

impl Drop for Uncut {
    fn drop(&mut self) {
        unsafe { libc::signal(libc::SIGTERM, self.0) };
    }
}

/// The kernels a start menu names, in its order.
fn images(menu: &str) -> Vec<&str> {
    menu.lines()
        .filter_map(|l| {
            let mut words = l.split_whitespace();
            matches!(words.next(), Some("linux" | "linux16" | "linuxefi"))
                .then(|| words.next()?.rsplit('/').next())?
        })
        .collect()
}

/// Makes the start menu beside the one in use and puts it in its place only if
/// it starts `first`, still has the spare, and still reads `custom.cfg`, where
/// the way back is.
fn menu(sys: &Sys, first: Option<&str>) -> Result<(), String> {
    let at = sys.path("boot/grub/grub.cfg");
    let new = sys.path("boot/grub/grub.cfg.rekindle");
    let old = std::fs::read_to_string(&at).map_err(|e| format!("the start menu cannot be read: {e}"))?;
    let made = (|| {
        sys.run("grub-mkconfig", &["-o", &new.to_string_lossy()]).map_err(|_| "the start menu could not be made")?;
        let text = std::fs::read_to_string(&new).map_err(|_| "the start menu could not be made")?;
        let found = images(&text);
        match found.first() {
            None => return Err("the new start menu would be empty".into()),
            Some(f) if first.is_some_and(|want| want != *f) => return Err(format!("the start menu would start {f}")),
            Some(_) => {}
        }
        if release_of(sys, "linux-lts").is_some() && !found.contains(&"vmlinuz-linux-lts") {
            return Err("the LTS spare would be missing from the start menu".into());
        }
        if old.contains("custom.cfg") && !text.contains("custom.cfg") {
            return Err("the new start menu would not hold the way back".into());
        }
        File::open(&new).and_then(|f| f.sync_all()).map_err(|e| e.to_string())?;
        std::fs::rename(&new, &at).map_err(|e| e.to_string())
    })();
    if made.is_err() {
        let _ = std::fs::remove_file(&new);
    }
    super::sync_disks();
    made
}

/// An update takes the database of [forge-os] away, because the one that it
/// was worked out with has no signature. Until the signed one is fetched,
/// pacman warns at every run that it "does not exist".
fn database_missing(sys: &Sys) -> bool {
    let conf = std::fs::read_to_string(sys.path("etc/pacman.conf")).unwrap_or_default();
    conf.lines().any(|l| l.trim() == format!("[{}]", crate::feed::REPO))
        && sys.path("var/lib/pacman/sync").is_dir()
        && !sys.path("var/lib/pacman/sync").join(format!("{}.db", crate::feed::REPO)).exists()
}

/// pacman.conf with nothing but its options and [forge-os].
fn only_forge(system: &str) -> String {
    let mut keep = false;
    let mut only = String::new();
    for line in system.lines() {
        let t = line.trim();
        if t.starts_with('[') {
            keep = matches!(t.trim_matches(['[', ']']), "options" | crate::feed::REPO);
        }
        if keep {
            only.push_str(line);
            only.push('\n');
        }
    }
    only
}

/// Fetches that one database and its signature. No other: a newer list of
/// Arch's packages without an upgrade is what leads to a partial one.
fn fetch_database(sys: &Sys) {
    if !database_missing(sys) || sys.path("var/lib/pacman/db.lck").exists() {
        return;
    }
    let system = std::fs::read_to_string(sys.path("etc/pacman.conf")).unwrap_or_default();
    let only = only_forge(&system);
    let path = file(sys, "pacman-forge.conf");
    if write_atomic(&path, only.as_bytes()).is_err() {
        return;
    }
    // Without a network it is tried again at the next start.
    if output(pacman_command(sys, &path, &sys.path("var/lib/pacman")).arg("-Sy")).is_err() {
        println!("The list of Forge's packages could not be fetched yet.");
    }
}

/// Whether the service that runs at every start has something left to do.
pub(super) fn pending(sys: &Sys) -> bool {
    let chosen = choices(sys);
    let record = record(sys);
    (chosen.newest_kernel && !record.kernel_done)
        || chosen.remove.iter().any(|n| installed(sys, n))
        || stale_menu(sys, &chosen)
        || database_missing(sys)
        || login::pending(sys)
}

fn installed(sys: &Sys, package: &str) -> bool {
    drivers::is_installed(sys, package)
}

/// Zen is gone and the start menu still offers it.
fn stale_menu(sys: &Sys, chosen: &Choices) -> bool {
    chosen.remove.iter().any(|n| n == "linux-zen")
        && !installed(sys, "linux-zen")
        && std::fs::read_to_string(sys.path("boot/grub/grub.cfg")).is_ok_and(|t| images(&t).contains(&"vmlinuz-linux-zen"))
}

/// Run by the watch service once the new system is good, under its lock.
/// Whatever goes wrong is noted and tried again at the next start.
pub(super) fn after_update(sys: &Sys) {
    settle(sys);
    fetch_database(sys);
    {
        // mkinitcpio, grub-mkconfig and forge-login are not to be cut off half way.
        let _whole = Uncut::new();
        kernel_default(sys);
        login::switch(sys);
    }
    let chosen = choices(sys);
    if chosen.remove.is_empty() {
        return;
    }
    let done = tidy(sys, &chosen);
    let mut record = record(sys);
    match done {
        Ok(why) => record.packages_why = why,
        Err(why) => {
            println!("The clean-up is not finished: {why}. It is tried again at the next start.");
            record.packages_why = why;
        }
    }
    keep(sys, &record);
}

/// The system's own settings without [forge-os], whose database is only there
/// after somebody's `pacman -Sy`.
fn config(sys: &Sys) -> Result<PathBuf, String> {
    let system = std::fs::read_to_string(sys.path("etc/pacman.conf")).map_err(|e| format!("pacman.conf: {e}"))?;
    let mut skip = false;
    let mut out = String::new();
    for line in system.lines() {
        let t = line.trim();
        if t.starts_with('[') {
            skip = matches!(t.trim_matches(['[', ']']), crate::feed::REPO | "forge-os-local");
        }
        if !skip {
            out.push_str(line);
            out.push('\n');
        }
    }
    let path = file(sys, "pacman.conf");
    write_atomic(&path, out.as_bytes()).map_err(|e| e.to_string())?;
    Ok(path)
}

/// Removes what was chosen. Gives why something of it stays, if it does.
fn tidy(sys: &Sys, chosen: &Choices) -> Result<String, String> {
    let mut targets: Vec<&str> = chosen.remove.iter().map(String::as_str).filter(|n| installed(sys, n)).collect();
    let mut stays = String::new();
    if targets.contains(&"linux-zen") || targets.contains(&"linux-zen-headers") {
        let running = running_kernel(sys);
        // Never the running kernel, and never the last that has the driver.
        let another = drivers::kernels(sys).iter().any(|(release, base)| {
            base != "linux-zen"
                && (!drivers::uses_nvidia(sys) || drivers::has_module(&sys.path("usr/lib/modules").join(release)))
        });
        if running.is_empty() || running == "linux-zen" || !another {
            targets.retain(|n| !ZEN.contains(n));
            stays = if another { "Zen is the kernel in use, so it stays for now" } else { "No other kernel has the driver, so Zen stays" }.into();
        } else if targets.contains(&"linux-zen") {
            let _whole = Uncut::new();
            if let Err(why) = start_without_zen(sys) {
                targets.retain(|n| !ZEN.contains(n));
                stays = format!("Zen stays: {why}");
            }
        }
    }
    if !targets.is_empty() {
        let mark = |on: bool| {
            let mut note = record(sys);
            note.removing = on;
            keep(sys, &note);
        };
        mark(true);
        let done = remove(sys, &targets);
        mark(false);
        done?;
    }

    if stale_menu(sys, chosen) {
        let _whole = Uncut::new();
        menu(sys, None)?;
    }
    Ok(stays)
}

fn remove(sys: &Sys, targets: &[&str]) -> Result<(), String> {
    if sys.path("var/lib/pacman/db.lck").exists() {
        return Err("Another program is installing or removing software".into());
    }
    let config = config(sys)?;
    let db = sys.path("var/lib/pacman");
    let pacman = |args: &[&str]| output(pacman_command(sys, &config, &db).args(args));
    let version = |said: String| said.lines().find_map(|l| l.strip_prefix("Version").map(|v| v.trim_start_matches([' ', ':']).to_string()));
    if targets.contains(&"ollama-cuda") && !installed(sys, "ollama-vulkan") {
        // Only beside the ollama it was built with: nothing else is upgraded here.
        let ours = version(pacman(&["-Qi", "ollama"]).map_err(|_| "Ollama is not installed")?);
        if version(pacman(&["-Si", "ollama-vulkan"]).map_err(|_| "ollama-vulkan is not known yet")?) != ours {
            return Err("ollama-vulkan does not match the installed Ollama until the next update".into());
        }
        // Fetched first, which a shutdown may cut off: with a database folder
        // of its own, so that no lock of the system's is left behind.
        let own = file(sys, "fetch-db");
        let link = |name: &str| match std::os::unix::fs::symlink(db.join(name), own.join(name)) {
            Err(e) if e.kind() != std::io::ErrorKind::AlreadyExists => Err(e.to_string()),
            _ => Ok(()),
        };
        std::fs::create_dir_all(&own).map_err(|e| e.to_string())?;
        link("local")?;
        link("sync")?;
        let _ = std::fs::remove_file(own.join("db.lck"));
        output(pacman_command(sys, &config, &own).args(["-Sw", "--needed", "--noconfirm", "ollama-vulkan"]))
            .map_err(|_| "ollama-vulkan could not be downloaded or installed")?;
    }
    // From here on the system changes, and a shutdown waits for pacman.
    let _whole = Uncut::new();
    if targets.contains(&"ollama-cuda") && !installed(sys, "ollama-vulkan") {
        pacman(&["-S", "--needed", "--noconfirm", "ollama-vulkan"])
            .map_err(|_| "ollama-vulkan could not be downloaded or installed")?;
    }
    // Otherwise they would go along with CUDA.
    let stay: Vec<&str> = ["ollama", "opencl-nvidia"].into_iter().filter(|p| installed(sys, p)).collect();
    if !stay.is_empty() {
        pacman(&[&["-D", "--asexplicit"], &stay[..]].concat()).map_err(|_| "pacman's database could not be changed")?;
    }
    let args = |first: &[&'static str]| -> Vec<String> {
        first.iter().map(|s| s.to_string()).chain(targets.iter().map(|s| s.to_string())).collect()
    };
    let run = |args: Vec<String>| pacman(&args.iter().map(String::as_str).collect::<Vec<_>>());
    let would = run(args(&["-Rs", "--print", "--print-format", "%n"]))
        .map_err(|_| "Other programs still need what was to be removed")?;
    if let Some(other) = would.lines().find(|n| !REMOVABLE.contains(n)) {
        return Err(format!("Removing it would also take {other} along, so nothing was removed"));
    }
    run(args(&["-Rs", "--noconfirm"])).map_err(|_| "pacman could not remove them")?;
    let gone: Vec<String> = would.lines().map(str::to_string).collect();
    println!("Removed: {}.", gone.join(", "));
    let mut note = record(sys);
    note.removed.extend(gone.iter().cloned());
    keep(sys, &note);
    for e in std::fs::read_dir(sys.path(super::prepare::SYSTEM_CACHE)).into_iter().flatten().flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        let old = ["cuda", "ollama-cuda"].iter().any(|p| {
            !installed(sys, p)
                && name.strip_prefix(p).and_then(|r| r.strip_prefix('-')).is_some_and(|r| r.starts_with(|c: char| c.is_ascii_digit()))
        });
        if old {
            let _ = std::fs::remove_file(e.path());
        }
    }
    if gone.iter().any(|n| n == "ollama-cuda") && sys.run("systemctl", &["try-restart", "ollama"]).is_err() {
        println!("Ollama did not restart; it will at the next start.");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn only_forge_is_asked_for_its_database() {
        let conf = "[options]\nArchitecture = auto\n[forge-os]\nInclude = /m\n[core]\nInclude = /c\n[forge-os-local]\nServer = x\n";
        assert_eq!(super::only_forge(conf), "[options]\nArchitecture = auto\n[forge-os]\nInclude = /m\n");
    }
}
