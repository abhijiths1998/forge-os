//! The compositor's side of the permission broker (touchstone): it says when
//! the session locks and who is capturing the screen, stops a capture the
//! user took back, and knows which surface is the permission question.
//!
//! The broker is never waited for: the socket is non-blocking, a slow or
//! missing broker is simply not there, and its socket appearing is watched
//! for (only while there is none). Nothing here draws or wakes on its own,
//! except once every two seconds while something captures.

use std::{
    collections::{HashMap, HashSet},
    io::Read,
    os::{
        fd::{AsFd, FromRawFd, OwnedFd},
        unix::{ffi::OsStrExt, net::UnixStream},
    },
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

use forge_ipc::{FrameDecoder, write_frame};
use inotify::{Inotify, WatchMask};
use smithay::{
    desktop::{LayerSurface, WindowSurfaceType, layer_map_for_output},
    reexports::{
        calloop::{
            Interest, Mode, PostAction, RegistrationToken,
            generic::Generic,
            timer::{TimeoutAction, Timer},
        },
        wayland_server::{Client, backend::ClientId, protocol::wl_surface::WlSurface},
    },
    wayland::shell::wlr_layer::Layer,
};
use touchstone::{
    ipc::{ClientMsg, Event, PROTOCOL_VERSION, Request, ServerMsg, Subject},
    types::{AppId, Permission, element},
};

use crate::state::Forge;

/// The layer namespace of the permission question.
pub const ASK: &str = "touchstone-ask";
/// A capture that hasn't asked for a frame this long is over.
const IDLE: Duration = Duration::from_secs(2);

/// Where the installed shell is.
const SHELL: &str = "/usr/lib/hearth/shell/hearth-shell";

/// The programs that may draw the question: the installed shell. A
/// compositor that isn't itself installed, told it is under test
/// (FORGE_TEST_INPUT=1), also takes the build it is pointed at.
fn programs(installed: &str, comp: Option<&Path>, testing: bool, built: Option<PathBuf>) -> Vec<PathBuf> {
    let mut v = vec![PathBuf::from(installed)];
    if testing && comp.is_some_and(|c| !c.starts_with("/usr")) {
        v.extend(built);
    }
    v
}

struct Link {
    stream: UnixStream,
    source: RegistrationToken,
    frames: FrameDecoder,
    /// From Welcome; nothing is said before it.
    token: Option<u64>,
    next: u32,
}

struct Capture {
    pid: i32,
    app: AppId,
    last: Instant,
}

#[derive(Default)]
pub struct Permissions {
    socket: Option<PathBuf>,
    link: Option<Link>,
    /// Watching for the broker's socket.
    watch: Option<RegistrationToken>,
    captures: HashMap<ClientId, Capture>,
    /// Told to stop: no more frames for this connection.
    stopped: HashSet<ClientId>,
    ticking: bool,
    /// Programs that may map the question surface.
    pub shells: Vec<PathBuf>,
    /// The programs that may capture for a share the user picked.
    pub producers: Vec<PathBuf>,
    /// The portals with a share just picked, once for each.
    picked: Vec<i32>,
    /// The producers' connections that are capturing for one.
    casting: HashSet<ClientId>,
}

/// The parent of a process.
fn parent(pid: i32) -> Option<i32> {
    let status = std::fs::read_to_string(format!("/proc/{pid}/status")).ok()?;
    status.lines().find_map(|l| l.strip_prefix("PPid:"))?.trim().parse().ok()
}

impl Permissions {
    pub fn new() -> Self {
        let comp = std::env::current_exe().ok();
        let testing = std::env::var_os("FORGE_TEST_INPUT").is_some_and(|v| v == "1");
        let built = |name| std::env::var_os(name).and_then(|p| std::fs::canonicalize(p).ok());
        let comp = comp.as_deref();
        Permissions {
            shells: programs(SHELL, comp, testing, built("HEARTH_SHELL_BIN")),
            producers: programs(crate::window_capture::PRODUCER, comp, testing, built("HEARTH_PORTAL_BIN")),
            ..Default::default()
        }
    }
}

impl Permissions {
    /// The portal `pid` may start one producer for a share the user picked.
    pub fn share_picked(&mut self, pid: i32) {
        // A few at most can be waiting for their producer.
        self.picked.truncate(15);
        self.picked.insert(0, pid);
    }

    #[cfg(test)]
    pub fn capturing(&self) -> usize {
        self.captures.len()
    }

    /// Beside the broker's socket, where it looks for them.
    pub fn preview_dir(&self) -> Option<PathBuf> {
        self.socket.as_ref().map(|s| s.with_file_name("previews"))
    }
}

struct Watch(Inotify);

impl AsFd for Watch {
    fn as_fd(&self) -> std::os::fd::BorrowedFd<'_> {
        self.0.as_fd()
    }
}

/// `connect` that can't wait: a broker with a full queue is not there.
fn connect(path: &Path) -> std::io::Result<UnixStream> {
    // SAFETY: a plain socket, owned from the next line on.
    let fd = unsafe { libc::socket(libc::AF_UNIX, libc::SOCK_STREAM | libc::SOCK_NONBLOCK | libc::SOCK_CLOEXEC, 0) };
    if fd < 0 {
        return Err(std::io::Error::last_os_error());
    }
    let fd = unsafe { OwnedFd::from_raw_fd(fd) };
    let mut addr: libc::sockaddr_un = unsafe { std::mem::zeroed() };
    addr.sun_family = libc::AF_UNIX as libc::sa_family_t;
    let bytes = path.as_os_str().as_bytes();
    if bytes.len() >= addr.sun_path.len() {
        return Err(std::io::ErrorKind::InvalidInput.into());
    }
    for (to, from) in addr.sun_path.iter_mut().zip(bytes) {
        *to = *from as libc::c_char;
    }
    let size = std::mem::size_of::<libc::sockaddr_un>() as libc::socklen_t;
    // SAFETY: a valid address of that size.
    if unsafe { libc::connect(std::os::fd::AsRawFd::as_raw_fd(&fd), (&raw const addr).cast(), size) } != 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(UnixStream::from(fd))
}

pub fn program(pid: i32) -> Option<PathBuf> {
    std::fs::read_link(format!("/proc/{pid}/exe")).ok()
}

impl Forge {
    /// Connects to the broker at `socket`, now or when it appears.
    pub fn start_permissions(&mut self, socket: PathBuf) {
        self.permissions.socket = Some(socket);
        self.watch_broker();
        self.connect_broker();
    }

    fn watch_broker(&mut self) {
        if self.permissions.watch.is_some() {
            return;
        }
        let Some(socket) = &self.permissions.socket else { return };
        let (Some(dir), Some(name)) = (socket.parent(), socket.file_name().map(|n| n.to_os_string())) else { return };
        let Ok(inotify) = Inotify::init() else { return };
        if inotify.watches().add(dir, WatchMask::CREATE | WatchMask::MOVED_TO).is_err() {
            tracing::warn!("can't watch {} for the permission broker", dir.display());
            return;
        }
        let source = Generic::new(Watch(inotify), Interest::READ, Mode::Level);
        let added = self.loop_handle.insert_source(source, move |_, watch, state| {
            let mut buf = [0u8; 4096];
            // SAFETY: the inotify instance isn't replaced while it's read.
            let inotify = unsafe { &mut watch.get_mut().0 };
            let appeared = inotify.read_events(&mut buf).is_ok_and(|mut e| e.any(|e| e.name == Some(name.as_os_str())));
            if appeared {
                state.connect_broker();
                // It is bound a moment before it listens.
                let _ = state.loop_handle.insert_source(Timer::from_duration(Duration::from_millis(200)), |_, _, state| {
                    state.connect_broker();
                    TimeoutAction::Drop
                });
            }
            Ok(PostAction::Continue)
        });
        self.permissions.watch = added.ok();
    }

    fn connect_broker(&mut self) {
        if self.permissions.link.is_some() {
            return;
        }
        let Some(socket) = self.permissions.socket.clone() else { return };
        let Ok(mut stream) = connect(&socket) else { return };
        if write_frame(&mut stream, &ClientMsg::Hello { name: "hearth-comp".into(), version: PROTOCOL_VERSION }).is_err() {
            return;
        }
        let Ok(polled) = stream.try_clone() else { return };
        let source = Generic::new(polled, Interest::READ, Mode::Level);
        let added = self.loop_handle.insert_source(source, |_, _, state| {
            Ok(if state.read_broker() { PostAction::Continue } else { PostAction::Remove })
        });
        let Ok(source) = added else { return };
        if let Some(watch) = self.permissions.watch.take() {
            self.loop_handle.remove(watch);
        }
        self.permissions.link = Some(Link { stream, source, frames: FrameDecoder::default(), token: None, next: 1 });
    }

    /// Forgets the broker and waits for another. `remove`: take its source
    /// out too (false from inside it).
    fn lose_broker(&mut self, remove: bool) {
        let Some(link) = self.permissions.link.take() else { return };
        if remove {
            self.loop_handle.remove(link.source);
        }
        self.watch_broker();
    }

    /// False once the connection is gone.
    fn read_broker(&mut self) -> bool {
        let Some(link) = self.permissions.link.as_mut() else { return false };
        let mut buf = [0u8; 4096];
        let n = match link.stream.read(&mut buf) {
            Ok(n) => n,
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => return true,
            Err(_) => 0,
        };
        if n == 0 {
            self.lose_broker(false);
            return false;
        }
        link.frames.push(&buf[..n]);
        loop {
            let Some(link) = self.permissions.link.as_mut() else { return false };
            match link.frames.next::<ServerMsg>() {
                None => return true,
                Some(Ok(ServerMsg::Welcome { version: PROTOCOL_VERSION, token })) => {
                    link.token = Some(token);
                    let _ = write_frame(&mut link.stream, &ClientMsg::Subscribe);
                    self.tell_broker(Request::Locked(self.lock.is_locked()));
                    let using: Vec<i32> = self.permissions.captures.values().map(|c| c.pid).collect();
                    for pid in using {
                        self.report_screen(pid, true);
                    }
                }
                Some(Ok(ServerMsg::Event(Event::Revoked { app, permission: Permission::Screen, .. }))) => self.stop_captures(&app),
                Some(Ok(ServerMsg::Event(Event::ListSources { request, types }))) => self.list_sources(request, types),
                Some(Ok(ServerMsg::Event(Event::Shared { pid }))) => self.permissions.share_picked(pid),
                Some(Ok(ServerMsg::Welcome { .. })) | Some(Err(_)) => {
                    self.lose_broker(false);
                    return false;
                }
                Some(Ok(_)) => {}
            }
        }
    }

    /// Says something to the broker, if there is one; never waits.
    pub fn tell_broker(&mut self, req: Request) {
        let Some(link) = self.permissions.link.as_mut() else { return };
        let Some(token) = link.token else { return };
        let id = link.next;
        link.next = link.next.wrapping_add(1);
        if write_frame(&mut link.stream, &ClientMsg::Request { id, token, req }).is_err() {
            self.lose_broker(true);
        }
    }

    fn report_screen(&mut self, pid: i32, on: bool) {
        self.tell_broker(Request::InUse { subject: Subject::Pid(pid), permission: Permission::Screen, on });
    }

    /// A client wants a frame of the screen. False if it was told to stop.
    pub fn screen_captured(&mut self, client: &Client) -> bool {
        let id = client.id();
        if self.permissions.stopped.contains(&id) {
            return false;
        }
        if let Some(c) = self.permissions.captures.get_mut(&id) {
            c.last = Instant::now();
            return true;
        }
        if self.permissions.casting.contains(&id) {
            return true;
        }
        let Ok(credentials) = client.get_credentials(&self.display_handle) else { return true };
        let pid = credentials.pid;
        let Some(exe) = program(pid) else { return true };
        // The shell's own previews aren't news.
        if self.permissions.shells.contains(&exe) {
            return true;
        }
        // Nor a portal cast, which hearth-portal reports under the app it is
        // for: but only the one it started for a share the user picked.
        // Anybody can run the producer by hand.
        if self.permissions.producers.contains(&exe) {
            // What the broker said before the portal could start this one.
            if self.permissions.link.is_some() {
                self.read_broker();
            }
            let by = parent(pid);
            if let Some(i) = self.permissions.picked.iter().position(|p| Some(*p) == by) {
                self.permissions.picked.remove(i);
                self.permissions.casting.insert(id);
                return true;
            }
        }
        let name = exe.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        let Some(app) = AppId::new(&format!("local.program.{}", element(&name))) else { return true };
        self.permissions.captures.insert(id, Capture { pid, app, last: Instant::now() });
        self.report_screen(pid, true);
        self.tick_captures();
        true
    }

    fn tick_captures(&mut self) {
        if std::mem::replace(&mut self.permissions.ticking, true) {
            return;
        }
        let added = self.loop_handle.insert_source(Timer::from_duration(IDLE), |_, _, state| state.end_idle_captures());
        if added.is_err() {
            self.permissions.ticking = false;
        }
    }

    fn end_idle_captures(&mut self) -> TimeoutAction {
        // A frame still waiting (a recorder of a still screen) is in use.
        let waiting: HashSet<ClientId> = self.screencopies.iter().filter_map(|c| c.client()).collect();
        let over: Vec<ClientId> = self
            .permissions
            .captures
            .iter()
            .filter(|(id, c)| c.last.elapsed() >= IDLE && !waiting.contains(id))
            .map(|(id, _)| id.clone())
            .collect();
        for id in over {
            self.end_capture(&id);
        }
        if self.permissions.captures.is_empty() {
            self.permissions.ticking = false;
            TimeoutAction::Drop
        } else {
            TimeoutAction::ToDuration(IDLE)
        }
    }

    fn end_capture(&mut self, id: &ClientId) {
        let Some(gone) = self.permissions.captures.remove(id) else { return };
        // The same program's other connection still counts.
        if !self.permissions.captures.values().any(|c| c.app == gone.app) {
            self.report_screen(gone.pid, false);
        }
    }

    fn stop_captures(&mut self, app: &AppId) {
        let ids: Vec<ClientId> = self.permissions.captures.iter().filter(|(_, c)| &c.app == app).map(|(id, _)| id.clone()).collect();
        for id in ids {
            self.permissions.stopped.insert(id.clone());
            self.fail_copies_of(&id);
            self.end_capture(&id);
        }
    }

    // --- The question ------------------------------------------------------------

    /// Whether this surface may be the permission question: the shell's.
    pub fn may_ask(&self, client: &Client) -> bool {
        crate::vkeyboard::trusted(client)
            && client.get_credentials(&self.display_handle).ok().and_then(|c| program(c.pid)).is_some_and(|exe| self.permissions.shells.contains(&exe))
    }

    /// The question on screen, the newest first, if it is up (it has a
    /// picture and the session isn't locked).
    pub fn question(&self) -> Option<LayerSurface> {
        if self.lock.is_locked() {
            return None;
        }
        self.space.outputs().find_map(|o| {
            let map = layer_map_for_output(o);
            map.layers()
                .rev()
                .find(|l| l.namespace() == ASK && matches!(l.layer(), Layer::Top | Layer::Overlay) && map.layer_geometry(l).is_some_and(|g| g.size.w > 1))
                .cloned()
        })
    }

    /// Called on every layer commit. When the question appears, everything
    /// in progress is let go: held keys and buttons, grabs, another
    /// program's pointer picture.
    pub fn question_committed(&mut self, surface: &WlSurface) {
        let asked = self.space.outputs().any(|o| {
            layer_map_for_output(o).layer_for_surface(surface, WindowSurfaceType::TOPLEVEL).is_some_and(|l| l.namespace() == ASK)
        });
        if !asked || self.lock.is_locked() {
            return;
        }
        let up = self.question().is_some();
        if up && !std::mem::replace(&mut self.asking, true) {
            self.reset_input();
            self.cursor_status = smithay::input::pointer::CursorImageStatus::default_named();
            let at = self.seat.get_pointer().map(|p| p.current_location()).unwrap_or_default();
            let time = self.start_time.elapsed().as_millis() as u32;
            self.pointer_to(at, time);
        } else if !up {
            self.asking = false;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_installed_compositor_takes_only_the_installed_shell() {
        let build = || Some(PathBuf::from("/home/u/build/hearth-shell"));
        let installed = [PathBuf::from(SHELL)];
        assert_eq!(programs(SHELL, Some(Path::new("/usr/bin/hearth-comp")), true, build()), installed);
        assert_eq!(programs(SHELL, Some(Path::new("/home/u/target/hearth-comp")), false, build()), installed);
        assert_eq!(programs(SHELL, None, true, build()), installed);
        assert_eq!(programs(SHELL, Some(Path::new("/home/u/target/hearth-comp")), true, build()).len(), 2);
    }
}
