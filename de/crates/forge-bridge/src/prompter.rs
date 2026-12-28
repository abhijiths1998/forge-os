//! This side of Touchstone's broker (`touchstone::ipc`), for the shell and
//! for Temper: a standing subscription and one-shot requests. Nothing polls: without a broker the thread sleeps in inotify
//! until its socket appears.

use std::{
    ffi::CString,
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd},
        unix::ffi::OsStrExt,
    },
    path::{Path, PathBuf},
    thread,
    time::{Duration, Instant},
};

use touchstone::{
    engine::{Question, Use},
    ipc::{Client, Event, Reply, Request},
};

#[derive(Debug, PartialEq)]
pub enum Msg {
    Ask(Question),
    Withdrawn(u64),
    InUse(Vec<Use>),
    /// A window or screen a picker offered is gone.
    SourceGone(String),
    /// An app asked to share and there was no list to pick from in time.
    ShareFailed,
    /// The broker is gone: nothing it said still holds.
    Disconnected,
}

/// Where the broker listens.
pub fn socket() -> Option<PathBuf> {
    let runtime = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR")?);
    runtime.is_absolute().then(|| runtime.join(format!("{}.sock", touchstone::NAME)))
}

/// What a standing subscription sees.
pub enum Signal {
    /// (Re)connected: whatever was read before may be out of date.
    Connected,
    Event(Event),
    Disconnected,
}

/// Feeds `sink` until it returns false, reconnecting whenever the broker does.
pub fn follow(path: &Path, mut sink: impl FnMut(Signal) -> bool) {
    let watch = Watch::new(path);
    loop {
        if let Some(w) = &watch {
            w.drain();
        }
        let started = Instant::now();
        if let Ok(mut c) = Client::connect(path, "forge-bridge")
            && c.subscribe().is_ok()
        {
            if !sink(Signal::Connected) {
                return;
            }
            while let Ok(event) = c.next_event() {
                if !sink(Signal::Event(event)) {
                    return;
                }
            }
            if !sink(Signal::Disconnected) {
                return;
            }
            // One that lived a while is tried again at once; one that keeps
            // dropping us waits for its socket to be made anew.
            if started.elapsed() > Duration::from_secs(5) {
                thread::sleep(Duration::from_millis(200));
                continue;
            }
        }
        match &watch {
            Some(w) => w.wait(),
            // No inotify at all (the watch limit): the one place that waits
            // by the clock.
            None => thread::sleep(Duration::from_secs(10)),
        }
    }
}

/// [`follow`], for the prompter: only what the shell draws.
pub fn run(path: &Path, mut sink: impl FnMut(Msg) -> bool) {
    follow(path, |signal| match signal {
        Signal::Event(Event::Ask(q)) => sink(Msg::Ask(q)),
        Signal::Event(Event::Withdrawn(id)) => sink(Msg::Withdrawn(id)),
        Signal::Event(Event::InUse(uses)) => sink(Msg::InUse(uses)),
        Signal::Event(Event::SourceGone { source }) => sink(Msg::SourceGone(source)),
        Signal::Event(Event::ShareFailed) => sink(Msg::ShareFailed),
        Signal::Disconnected => sink(Msg::Disconnected),
        _ => true,
    });
}

/// One request on a connection of its own.
pub fn request(path: &Path, req: Request) -> Result<Reply, String> {
    request_within(path, req, Duration::from_secs(5))
}

/// [`request`] with its own limit: checking a password takes its time.
pub fn request_within(path: &Path, req: Request, limit: Duration) -> Result<Reply, String> {
    let mut c = Client::connect(path, "forge-bridge").map_err(|e| e.to_string())?;
    // A hung broker must not leave the person waiting for ever.
    c.stream().set_read_timeout(Some(limit)).map_err(|e| e.to_string())?;
    c.request(req).map_err(|e| e.to_string())
}

/// Waits for the socket to appear (or be made again) in its directory.
struct Watch {
    fd: OwnedFd,
    name: Vec<u8>,
}

impl Watch {
    fn new(socket: &Path) -> Option<Watch> {
        let dir = CString::new(socket.parent()?.as_os_str().as_bytes()).ok()?;
        let name = socket.file_name()?.as_bytes().to_vec();
        // SAFETY: plain inotify calls on a NUL-terminated path.
        unsafe {
            let fd = libc::inotify_init1(libc::IN_CLOEXEC);
            if fd < 0 {
                return None;
            }
            let fd = OwnedFd::from_raw_fd(fd);
            // IN_ATTRIB: the broker chmods its socket once it listens.
            let mask = libc::IN_CREATE | libc::IN_ATTRIB | libc::IN_MOVED_TO;
            (libc::inotify_add_watch(fd.as_raw_fd(), dir.as_ptr(), mask) >= 0).then_some(Watch { fd, name })
        }
    }

    /// Reads what is queued, blocking if `block` and nothing is. True if any
    /// of it was about the socket.
    fn read(&self, block: bool) -> bool {
        let mut about_us = false;
        let mut first = block;
        loop {
            let mut ready = libc::pollfd { fd: self.fd.as_raw_fd(), events: libc::POLLIN, revents: 0 };
            // SAFETY: one valid pollfd.
            let n = unsafe { libc::poll(&mut ready, 1, if first { -1 } else { 0 }) };
            if n <= 0 {
                return about_us;
            }
            first = false;
            let mut buf = [0u8; 4096];
            // SAFETY: reading into our own buffer of this length.
            let len = unsafe { libc::read(self.fd.as_raw_fd(), buf.as_mut_ptr().cast(), buf.len()) };
            if len <= 0 {
                return about_us;
            }
            let head = size_of::<libc::inotify_event>();
            let mut at = 0;
            while at + head <= len as usize {
                // SAFETY: the kernel wrote a whole event here.
                let event: libc::inotify_event = unsafe { std::ptr::read_unaligned(buf[at..].as_ptr().cast()) };
                let end = (at + head + event.len as usize).min(len as usize);
                let name = buf[at + head..end].split(|b| *b == 0).next().unwrap_or_default();
                // An overflow may have swallowed ours.
                about_us |= name == self.name || event.mask & libc::IN_Q_OVERFLOW != 0;
                at = end;
            }
        }
    }

    fn drain(&self) {
        self.read(false);
    }

    fn wait(&self) {
        while !self.read(true) {}
    }
}

#[cfg(test)]
mod tests;
