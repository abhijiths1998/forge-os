//! Who is this process? Answered by the kernel: the PID namespace it lives in
//! (our boxes each have one, registered by the launcher), or the
//! `.flatpak-info` Flatpak puts where the app can't change it. Never a name
//! the app gives.

use std::{
    collections::HashMap,
    fs::File,
    io::Read,
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd},
        unix::fs::MetadataExt,
    },
};

use crate::{engine::Who, types::AppId};

const NS_GET_PARENT: libc::c_ulong = 0xb702;

/// The inode of a process's PID namespace.
pub fn pid_namespace(pid: i32) -> Option<u64> {
    std::fs::metadata(format!("/proc/{pid}/ns/pid")).ok().map(|m| m.ino())
}

pub fn parent_pid(pid: i32) -> Option<i32> {
    let stat = std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    stat.rsplit_once(')')?.1.split_whitespace().nth(1)?.parse().ok()
}

/// Whether `pid` is `ancestor` or started by it, however far down.
pub fn descends_from(mut pid: i32, ancestor: i32) -> bool {
    for _ in 0..64 {
        if pid == ancestor {
            return true;
        }
        match parent_pid(pid) {
            Some(p) if p > 0 => pid = p,
            _ => return false,
        }
    }
    false
}

/// The instance whose box `pid` is in, looking outwards through namespaces
/// the app may have made inside its box.
fn boxed_as(pid: i32, boxes: &HashMap<u64, String>) -> Option<&String> {
    let mut ns: File = File::open(format!("/proc/{pid}/ns/pid")).ok()?;
    for _ in 0..32 {
        if let Some(instance) = boxes.get(&ns.metadata().ok()?.ino()) {
            return Some(instance);
        }
        let parent = unsafe { libc::ioctl(ns.as_raw_fd(), NS_GET_PARENT as _) };
        if parent < 0 {
            return None;
        }
        ns = File::from(unsafe { OwnedFd::from_raw_fd(parent) });
    }
    None
}

fn flatpak_name(pid: i32) -> Option<AppId> {
    let mut text = String::new();
    File::open(format!("/proc/{pid}/root/.flatpak-info")).ok()?.take(64 * 1024).read_to_string(&mut text).ok()?;
    AppId::new(ini_value(&text, "Application", "name")?)
}

pub fn ini_value<'a>(text: &'a str, section: &str, key: &str) -> Option<&'a str> {
    let mut inside = false;
    for line in text.lines() {
        let line = line.trim();
        if let Some(head) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            inside = head == section;
        } else if inside && let Some((k, v)) = line.split_once('=') && k.trim() == key {
            return Some(v.trim());
        }
    }
    None
}

/// The instance (if one of our boxes) and who that makes it. `boxes` maps a
/// PID namespace to an instance, `app_of` an instance to its app.
pub fn resolve(pid: i32, boxes: &HashMap<u64, String>, app_of: impl Fn(&str) -> Option<AppId>) -> (Option<String>, Who) {
    // Our own boxes first: nothing inside one can talk its way out of it.
    if let Some(instance) = boxed_as(pid, boxes) {
        let who = app_of(instance).map_or(Who::Unknown, |app| Who::App { app, flatpak: false });
        return (Some(instance.clone()), who);
    }
    if let Some(app) = flatpak_name(pid) {
        return (None, Who::App { app, flatpak: true });
    }
    let ours = pid_namespace(std::process::id() as i32);
    match (pid_namespace(pid), ours) {
        (Some(theirs), Some(ours)) if theirs == ours => (None, Who::Host),
        // Another sandbox, or gone: not someone we know.
        _ => (None, Who::Unknown),
    }
}
