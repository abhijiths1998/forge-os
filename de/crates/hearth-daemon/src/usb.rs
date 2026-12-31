//! USB devices a person plugs in and pulls out, from the kernel's own
//! announcements (a netlink socket anyone may listen on): nothing is polled,
//! and nothing that was there already is announced.

use std::{
    collections::HashMap,
    os::fd::{AsRawFd, FromRawFd, OwnedFd},
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

use tokio::io::unix::AsyncFd;

use crate::state::Hub;

/// A hub, a dock or a drive brings several devices, one after another: a
/// change within this of the last one the same way is part of the same plug.
const ONE_PLUG: Duration = Duration::from_millis(1500);
/// Devices still turning up as the session starts.
const STARTING: Duration = Duration::from_secs(5);

#[derive(Debug, PartialEq)]
pub struct Uevent<'a> {
    pub add: bool,
    pub devpath: &'a str,
}

/// A kernel message about a whole USB device coming or going.
pub fn parse(message: &[u8]) -> Option<Uevent<'_>> {
    let mut fields = HashMap::new();
    for part in message.split(|b| *b == 0) {
        if let Some((k, v)) = std::str::from_utf8(part).ok().and_then(|p| p.split_once('=')) {
            fields.insert(k, v);
        }
    }
    if fields.get("SUBSYSTEM") != Some(&"usb") || fields.get("DEVTYPE") != Some(&"usb_device") {
        return None;
    }
    let add = match *fields.get("ACTION")? {
        "add" => true,
        "remove" => false,
        _ => return None,
    };
    let devpath = fields.get("DEVPATH")?;
    // A root hub is the computer's own.
    let name = devpath.rsplit('/').next()?;
    (!name.starts_with("usb")).then_some(Uevent { add, devpath })
}

/// What is plugged in, as far as it decides what is heard.
pub struct Plugs {
    /// Devices soldered or built in: a webcam, the Bluetooth radio.
    fixed: HashMap<String, bool>,
    since: Instant,
    last_in: Option<Instant>,
    last_out: Option<Instant>,
}

impl Plugs {
    pub fn new(now: Instant) -> Plugs {
        Plugs { fixed: HashMap::new(), since: now, last_in: None, last_out: None }
    }

    /// A device that was there before anyone listened.
    pub fn known(&mut self, devpath: &str, removable: &str) {
        self.fixed.insert(devpath.into(), removable.trim() == "fixed");
    }

    /// The sound for an announcement; `removable` is the device's sysfs word
    /// for it (gone by the time it is removed).
    pub fn event(&mut self, e: &Uevent, removable: Option<&str>, now: Instant) -> Option<&'static str> {
        let fixed = if e.add {
            let fixed = removable.is_some_and(|r| r.trim() == "fixed");
            self.fixed.insert(e.devpath.into(), fixed);
            fixed
        } else {
            self.fixed.remove(e.devpath).unwrap_or(false)
        };
        if fixed || now.duration_since(self.since) < STARTING {
            return None;
        }
        let last = if e.add { &mut self.last_in } else { &mut self.last_out };
        let same = last.replace(now).is_some_and(|t| now.duration_since(t) < ONE_PLUG);
        (!same).then_some(if e.add { "device-in" } else { "device-out" })
    }
}

fn open() -> std::io::Result<OwnedFd> {
    // SAFETY: a new socket, owned from here on.
    let fd = unsafe { libc::socket(libc::AF_NETLINK, libc::SOCK_DGRAM | libc::SOCK_CLOEXEC | libc::SOCK_NONBLOCK, libc::NETLINK_KOBJECT_UEVENT) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    // SAFETY: just made, nobody else's.
    let fd = unsafe { OwnedFd::from_raw_fd(fd) };
    // SAFETY: a zeroed sockaddr_nl with the family and group set is valid.
    let mut to: libc::sockaddr_nl = unsafe { std::mem::zeroed() };
    to.nl_family = libc::AF_NETLINK as u16;
    // Group 1: the kernel's own.
    to.nl_groups = 1;
    // SAFETY: the address and its size.
    let r = unsafe { libc::bind(fd.as_raw_fd(), (&raw const to).cast(), size_of_val(&to) as libc::socklen_t) };
    if r < 0 { Err(std::io::Error::last_os_error()) } else { Ok(fd) }
}

/// The next message, and whether the kernel sent it.
fn receive(fd: i32, buf: &mut [u8]) -> std::io::Result<(usize, bool)> {
    // SAFETY: the buffer and the address are as large as said.
    let mut from: libc::sockaddr_nl = unsafe { std::mem::zeroed() };
    let mut len = size_of_val(&from) as libc::socklen_t;
    let n = unsafe { libc::recvfrom(fd, buf.as_mut_ptr().cast(), buf.len(), 0, (&raw mut from).cast(), &mut len) };
    if n < 0 { Err(std::io::Error::last_os_error()) } else { Ok((n as usize, from.nl_pid == 0)) }
}

fn removable(sys: &Path, devpath: &str) -> Option<String> {
    std::fs::read_to_string(sys.join(devpath.trim_start_matches('/')).join("removable")).ok()
}

/// What is plugged in now.
fn scan(plugs: &mut Plugs) {
    let Ok(all) = std::fs::read_dir("/sys/bus/usb/devices") else { return };
    for e in all.flatten() {
        let Ok(real) = std::fs::canonicalize(e.path()) else { continue };
        let real: PathBuf = real;
        let Ok(devpath) = real.strip_prefix("/sys") else { continue };
        if let Ok(r) = std::fs::read_to_string(real.join("removable")) {
            plugs.known(&format!("/{}", devpath.display()), &r);
        }
    }
}

pub async fn run(hub: Arc<Hub>) {
    // SAFETY: an OwnedFd stays open, and the same, for as long as it is held.
    let fd = match open().and_then(|fd| Ok(unsafe { AsyncFd::register(fd) }?)) {
        Ok(fd) => fd,
        Err(e) => {
            tracing::warn!("no device sounds: {e}");
            return;
        }
    };
    let mut plugs = Plugs::new(Instant::now());
    scan(&mut plugs);
    let mut buf = vec![0u8; 8192];
    loop {
        let Ok(mut ready) = fd.readable().await else { return };
        match ready.try_io(|fd| receive(fd.as_raw_fd(), &mut buf)) {
            Ok(Ok((n, true))) => {
                if let Some(e) = parse(&buf[..n]) {
                    let word = e.add.then(|| removable(Path::new("/sys"), e.devpath)).flatten();
                    if let Some(id) = plugs.event(&e, word.as_deref(), Instant::now()) {
                        hub.sound(id);
                    }
                }
            }
            // Too many at once were dropped: the next ones still come.
            Ok(Err(e)) if e.raw_os_error() != Some(libc::ENOBUFS) => {
                tracing::warn!("device sounds stopped: {e}");
                return;
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn msg(action: &str, path: &str, subsystem: &str, devtype: &str) -> Vec<u8> {
        format!("{action}@{path}\0ACTION={action}\0DEVPATH={path}\0SUBSYSTEM={subsystem}\0DEVTYPE={devtype}\0SEQNUM=1\0").into_bytes()
    }

    #[test]
    fn only_whole_usb_devices_are_read() {
        let m = msg("add", "/devices/pci0/usb1/1-2", "usb", "usb_device");
        assert_eq!(parse(&m), Some(Uevent { add: true, devpath: "/devices/pci0/usb1/1-2" }));
        for m in [
            msg("add", "/devices/pci0/usb1/1-2/1-2:1.0", "usb", "usb_interface"),
            msg("bind", "/devices/pci0/usb1/1-2", "usb", "usb_device"),
            msg("add", "/devices/pci0/usb1", "usb", "usb_device"),
            msg("add", "/devices/virtual/x", "block", "disk"),
        ] {
            assert_eq!(parse(&m), None);
        }
    }

    fn at(add: bool, devpath: &str) -> Uevent<'_> {
        Uevent { add, devpath }
    }

    #[test]
    fn a_hub_is_one_plug() {
        let t = Instant::now();
        let mut p = Plugs::new(t);
        let t = t + Duration::from_secs(60);
        let hub = ["/d/usb1/1-2", "/d/usb1/1-2/1-2.1", "/d/usb1/1-2/1-2.2", "/d/usb2/2-2", "/d/usb1/1-2/1-2.3"];
        let heard: Vec<_> = hub.iter().enumerate().filter_map(|(i, d)| p.event(&at(true, d), Some("unknown\n"), t + Duration::from_millis(900 * i as u64))).collect();
        assert_eq!(heard, ["device-in"]);
        let t = t + Duration::from_secs(60);
        let heard: Vec<_> = hub.iter().filter_map(|d| p.event(&at(false, d), None, t)).collect();
        assert_eq!(heard, ["device-out"]);
        // Another, later, is another plug.
        assert_eq!(p.event(&at(true, "/d/usb1/1-3"), Some("removable"), t + Duration::from_secs(9)), Some("device-in"));
    }

    #[test]
    fn built_in_things_and_the_start_are_silent() {
        let t = Instant::now();
        let mut p = Plugs::new(t);
        assert_eq!(p.event(&at(true, "/d/usb1/1-4"), Some("removable"), t + Duration::from_secs(1)), None);
        p.known("/d/usb1/1-5", "fixed\n");
        let later = t + Duration::from_secs(60);
        assert_eq!(p.event(&at(false, "/d/usb1/1-5"), None, later), None);
        assert_eq!(p.event(&at(true, "/d/usb1/1-5"), Some("fixed\n"), later), None);
        assert_eq!(p.event(&at(false, "/d/usb1/1-4"), None, later), Some("device-out"));
    }

    #[test]
    fn the_socket_opens_without_rights() {
        open().unwrap();
    }
}
