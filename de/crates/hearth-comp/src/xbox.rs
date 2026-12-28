//! Which box, if any, the program behind an X11 window is in. X11 programs all
//! reach the compositor through XWayland, so their windows carry no security
//! context. What XWayland does know is the process that connected, which it
//! reads from the socket (XRes): no window property the program sets.
//!
//! From that process the parents are followed up to the first process of its
//! outermost pid namespace below ours, and the box is named by the
//! `.flatpak-info` in that process's root. Not the connecting process's own
//! root: with user namespaces a program can mount over it or pivot away, but
//! it cannot leave its pid namespace nor change what its box's first process
//! sees. A program in our own pid namespace is in no box, whatever it has.

use std::{
    fs, io,
    os::unix::fs::MetadataExt,
    path::Path,
    time::{Duration, Instant},
};

/// What was found for a process.
#[derive(Debug, PartialEq)]
pub enum Found {
    /// Outside every box: ordinary programs, containers that are no boxes.
    Host,
    Box { app: String, instance: String, age: Duration },
    /// No process to look at, or it could not be looked at: held for boxed.
    Unknown,
}

/// The processes looked through, at most: a deeper tree is not ours.
const DEEPEST: usize = 512;

/// (how many pid namespaces deep, parent)
fn status(pid: u32) -> Option<(usize, u32)> {
    let text = fs::read_to_string(format!("/proc/{pid}/status")).ok()?;
    let field = |name| text.lines().find_map(|l| l.strip_prefix(name));
    Some((field("NSpid:")?.split_whitespace().count(), field("PPid:")?.trim().parse().ok()?))
}

/// How long the process has run, never more than it has: the kernel says when
/// it began only to the tick, and a box must not seem older than the key that
/// started it.
fn age(pid: u32) -> Option<Duration> {
    let stat = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    let started: u64 = stat.rsplit_once(") ")?.1.split(' ').nth(19)?.parse().ok()?;
    let mut up = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: writes the one timespec given.
    if unsafe { libc::clock_gettime(libc::CLOCK_BOOTTIME, &mut up) } != 0 {
        return None;
    }
    // SAFETY: only reads a constant of the system.
    let ticks = unsafe { libc::sysconf(libc::_SC_CLK_TCK) }.max(1) as u64;
    Some(Duration::new(up.tv_sec as u64, up.tv_nsec as u32).saturating_sub(Duration::from_millis((started + 1) * 1000 / ticks)))
}

/// `[Application] name` and `[Instance] instance-id`.
fn parse(info: &str) -> (String, String) {
    let (mut section, mut app, mut instance) = ("", "", "");
    for line in info.lines().map(str::trim) {
        if line.starts_with('[') {
            section = line;
        } else if let Some((key, value)) = line.split_once('=') {
            match (section, key) {
                ("[Application]" | "[Runtime]", "name") => app = value,
                ("[Instance]", "instance-id") => instance = value,
                _ => {}
            }
        }
    }
    (app.into(), instance.into())
}

pub fn find(pid: u32) -> Found {
    let Some((ours, _)) = status(std::process::id()) else { return Found::Unknown };
    if pid == 0 {
        return Found::Unknown;
    }
    let Some((depth, mut parent)) = status(pid) else { return Found::Unknown };
    if depth <= ours {
        return Found::Host;
    }
    let mut first = pid;
    for _ in 0..DEEPEST {
        match status(parent) {
            Some((depth, next)) if depth > ours => (first, parent) = (parent, next),
            Some(_) => return info(first),
            None => return Found::Unknown,
        }
    }
    Found::Unknown
}

fn info(first: u32) -> Found {
    let root = format!("/proc/{first}");
    match fs::read_to_string(Path::new(&root).join("root/.flatpak-info")) {
        Ok(text) => {
            let (app, instance) = parse(&text);
            match age(first) {
                Some(age) => Found::Box { app, instance, age },
                None => Found::Unknown,
            }
        }
        // Somebody's container (not a box of ours or Flatpak's).
        Err(e) if e.kind() == io::ErrorKind::NotFound && status(first).is_some() => Found::Host,
        // Another user's, say a container run by root: boxes are ours.
        // SAFETY: getuid can't fail.
        Err(_) if fs::metadata(&root).is_ok_and(|m| m.uid() != unsafe { libc::getuid() }) => Found::Host,
        Err(_) => Found::Unknown,
    }
}

/// When something of this age began.
pub fn began(age: Duration) -> Instant {
    let now = Instant::now();
    now.checked_sub(age).unwrap_or(now)
}
