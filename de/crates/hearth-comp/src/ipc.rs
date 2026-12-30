//! forge.sock: how hearth-shell, temper, hearth-daemon and hearthctl
//! see and steer the compositor. Framed MessagePack (forge-ipc); see that
//! crate for the messages. Subscribers get the current state at once and an
//! event after every frame in which something they care about changed.

use std::{
    io::{ErrorKind, Read, Write},
    os::unix::net::{UnixListener, UnixStream},
    path::{Path, PathBuf},
    time::Duration,
};

use forge_ipc::{
    ClientMsg, CompState, Event, FrameDecoder, OutputInfo, PROTOCOL_VERSION, Reply, Request, ServerMsg, Toplevel,
    Workspace, encode,
};
use smithay::{
    desktop::Window,
    wayland::seat::WaylandFocus as _,
    reexports::{
        calloop::{
            Interest, LoopHandle, Mode, PostAction, RegistrationToken,
            generic::Generic,
            timer::{TimeoutAction, Timer},
        },
        wayland_server::Resource,
    },
};

use crate::state::{ClientState, Forge, win_data};

/// A screenshot's caller, answered once the file is there (or can't be).
pub struct Waiting {
    path: PathBuf,
    id: u32,
    stream: UnixStream,
    timer: RegistrationToken,
}

/// How long a screen has to draw the frame a screenshot waits for.
const SCREENSHOT_WAIT: Duration = Duration::from_secs(5);

impl Waiting {
    fn answer(&mut self, result: Result<(), String>) {
        let result = result.map(|()| Reply::Path(self.path.to_string_lossy().into_owned()));
        if let Ok(bytes) = encode(&ServerMsg::Reply { id: self.id, result }) {
            send(&mut self.stream, &mut Vec::new(), &bytes);
        }
    }
}

struct Subscriber {
    stream: UnixStream,
    /// Bytes that didn't fit in the socket yet.
    backlog: Vec<u8>,
}

pub struct Ipc {
    path: PathBuf,
    subscribers: Vec<Subscriber>,
    /// Windows/workspaces changed since the last flush.
    dirty: bool,
    /// Events to send next flush (shell actions, lock, config).
    queued: Vec<Event>,
    /// Windows Focus asks about, told after the list that has them.
    pub asks: Vec<u32>,
    last_sent: Option<(Vec<Toplevel>, Vec<Workspace>, Vec<OutputInfo>)>,
}

impl Ipc {
    /// `nested`: running inside another desktop, the socket is named after
    /// our Wayland display so it doesn't clash with a real session's.
    pub fn new(handle: &LoopHandle<'static, Forge>, wayland_socket: &std::ffi::OsStr, nested: bool) -> Self {
        let path = if nested {
            let runtime = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
            runtime.join(format!("forge-{}.sock", wayland_socket.to_string_lossy()))
        } else {
            forge_ipc::comp_socket()
        };
        let _ = std::fs::remove_file(&path);
        match UnixListener::bind(&path) {
            Ok(listener) => {
                listener.set_nonblocking(true).ok();
                let source = Generic::new(listener, Interest::READ, Mode::Level);
                let inserted = handle.insert_source(source, |_, listener, state| {
                    while let Ok((stream, _)) = listener.accept() {
                        state.ipc_client(stream);
                    }
                    Ok(PostAction::Continue)
                });
                if let Err(e) = inserted {
                    tracing::warn!("IPC socket not watched: {e}");
                }
            }
            Err(e) => tracing::warn!("no IPC socket at {}: {e}", path.display()),
        }
        Ipc { path, subscribers: Vec::new(), dirty: false, queued: Vec::new(), asks: Vec::new(), last_sent: None }
    }

    /// No socket at all (the greeter).
    pub fn closed() -> Self {
        Ipc { path: PathBuf::new(), subscribers: Vec::new(), dirty: false, queued: Vec::new(), asks: Vec::new(), last_sent: None }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for Ipc {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.path);
    }
}

fn send(stream: &mut UnixStream, backlog: &mut Vec<u8>, bytes: &[u8]) -> bool {
    backlog.extend_from_slice(bytes);
    while !backlog.is_empty() {
        match stream.write(backlog) {
            Ok(0) => return false,
            Ok(n) => {
                backlog.drain(..n);
            }
            Err(e) if e.kind() == ErrorKind::WouldBlock => {
                // A subscriber that stopped reading: drop it rather than
                // buffer forever.
                return backlog.len() < 4 * 1024 * 1024;
            }
            Err(_) => return false,
        }
    }
    true
}

/// The process that connected (SO_PEERCRED).
fn peer_pid(stream: &UnixStream) -> Option<u32> {
    let mut cred = libc::ucred { pid: 0, uid: 0, gid: 0 };
    let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    let fd = std::os::fd::AsRawFd::as_raw_fd(stream);
    // SAFETY: a ucred and its size, as SO_PEERCRED writes it.
    let ok = unsafe { libc::getsockopt(fd, libc::SOL_SOCKET, libc::SO_PEERCRED, (&raw mut cred).cast(), &mut len) } == 0;
    ok.then_some(cred.pid).filter(|p| *p > 0).map(|p| p as u32)
}

impl Forge {
    /// The caller, if it is the shell.
    fn shell_at(&self, pid: Option<u32>) -> Result<u32, String> {
        pid.filter(|p| crate::permissions::program(*p as i32).is_some_and(|exe| self.permissions.shells.contains(&exe)))
            .ok_or_else(|| "only the shell may say this".into())
    }

    fn ipc_client(&mut self, stream: UnixStream) {
        stream.set_nonblocking(true).ok();
        let pid = peer_pid(&stream);
        let Ok(writer) = stream.try_clone() else { return };
        let mut writer = Some(writer);
        let mut backlog = Vec::new();
        let mut decoder = FrameDecoder::default();
        let source = Generic::new(stream, Interest::READ, Mode::Level);
        let inserted = self.loop_handle.insert_source(source, move |_, stream, state| {
            let mut reader: &UnixStream = stream;
            let mut chunk = [0u8; 8192];
            let mut eof = false;
            // At most this much per wake: a client that never stops sending
            // must not hold the loop (the rest comes next time round).
            for _ in 0..128 {
                match reader.read(&mut chunk) {
                    Ok(0) => {
                        eof = true;
                        break;
                    }
                    Ok(n) => decoder.push(&chunk[..n]),
                    Err(e) if e.kind() == ErrorKind::WouldBlock => break,
                    Err(_) => return Ok(PostAction::Remove),
                }
            }
            // Requests that arrived before a half-close are still answered.
            while let Some(msg) = decoder.next::<ClientMsg>() {
                let Some(w) = writer.as_mut() else { break };
                let reply = match msg {
                    Ok(ClientMsg::Hello { .. }) => {
                        ServerMsg::Welcome { server: "hearth-comp".into(), version: PROTOCOL_VERSION }
                    }
                    Ok(ClientMsg::Subscribe) => {
                        if let Ok(w2) = w.try_clone() {
                            let mut sub = Subscriber { stream: w2, backlog: Vec::new() };
                            let ok = state.initial_events().iter().all(|ev| {
                                encode(&ServerMsg::Event(ev.clone())).map(|b| send(&mut sub.stream, &mut sub.backlog, &b)).unwrap_or(false)
                            });
                            if ok {
                                state.ipc.subscribers.push(sub);
                            }
                        }
                        continue;
                    }
                    Ok(ClientMsg::Request { id, req }) => {
                        let shot = matches!(req, Request::Screenshot { .. });
                        match state.ipc_request(req, pid) {
                            // Answered by `screenshot_done`, not now.
                            Ok(Reply::Path(path)) if shot => match state.screenshot_wait(id, path.into(), w) {
                                Ok(()) => continue,
                                Err(e) => ServerMsg::Reply { id, result: Err(e) },
                            },
                            result => ServerMsg::Reply { id, result },
                        }
                    }
                    Err(e) => {
                        tracing::debug!("bad IPC frame: {e}");
                        return Ok(PostAction::Remove);
                    }
                };
                let ok = encode(&reply).map(|b| send(w, &mut backlog, &b)).unwrap_or(false);
                if !ok {
                    return Ok(PostAction::Remove);
                }
            }
            if eof {
                // Leave the writer alone if it subscribed (held in the list).
                writer = None;
                return Ok(PostAction::Remove);
            }
            Ok(PostAction::Continue)
        });
        if let Err(e) = inserted {
            tracing::warn!("IPC client not watched: {e}");
        }
    }

    /// Keeps the caller of the screenshot just asked for until it is
    /// written; a screen that never draws answers with an error.
    fn screenshot_wait(&mut self, id: u32, path: PathBuf, stream: &UnixStream) -> Result<(), String> {
        let stream = stream.try_clone().map_err(|e| e.to_string())?;
        let timer = self
            .loop_handle
            .insert_source(Timer::from_duration(SCREENSHOT_WAIT), |_, _, state| {
                state.screenshot = None;
                if let Some(mut w) = state.screenshot_waiting.take() {
                    w.answer(Err("no screenshot: no screen drew a frame (is it off?)".into()));
                }
                TimeoutAction::Drop
            })
            .map_err(|e| e.to_string())?;
        self.screenshot_waiting = Some(Waiting { path, id, stream, timer });
        Ok(())
    }

    /// The screenshot at `path` is written, or why it isn't.
    pub fn screenshot_done(&mut self, path: &Path, result: Result<(), String>) {
        if self.screenshot_waiting.as_ref().is_none_or(|w| w.path != path) {
            return;
        }
        let Some(mut w) = self.screenshot_waiting.take() else { return };
        self.loop_handle.remove(w.timer);
        let result = result.map_err(|e| format!("no screenshot at {}: {e}", path.display()));
        w.answer(result);
    }

    /// Windows or workspaces changed; subscribers hear after this frame.
    pub fn ipc_changed(&mut self) {
        self.ipc.dirty = true;
        self.update_idle_inhibit();
        self.request_redraw_all();
    }

    pub fn ipc_event(&mut self, ev: Event) {
        self.ipc.queued.push(ev);
        self.ipc_flush();
    }

    pub fn ipc_focus_ask(&mut self, window: u32) {
        self.ipc.asks.push(window);
        self.ipc_changed();
    }

    fn initial_events(&self) -> Vec<Event> {
        let s = self.comp_state();
        vec![
            Event::Outputs { outputs: s.outputs },
            Event::Workspaces { active: s.active_workspace, workspaces: s.workspaces },
            Event::Toplevels { toplevels: s.toplevels },
            Event::Locked { locked: s.locked },
            Event::KeepAwake { enabled: s.keep_awake },
            Event::Backdrop { screens: self.wallpaper.told.clone() },
        ]
    }

    pub fn ipc_flush(&mut self) {
        let mut events = std::mem::take(&mut self.ipc.queued);
        if self.ipc.dirty {
            self.ipc.dirty = false;
            let s = self.comp_state();
            let (old_t, old_w, old_o) = self.ipc.last_sent.take().unwrap_or_default();
            if s.outputs != old_o {
                events.push(Event::Outputs { outputs: s.outputs.clone() });
            }
            if s.workspaces != old_w {
                events.push(Event::Workspaces { active: s.active_workspace, workspaces: s.workspaces.clone() });
            }
            if s.toplevels != old_t {
                events.push(Event::Toplevels { toplevels: s.toplevels.clone() });
            }
            self.ipc.last_sent = Some((s.toplevels, s.workspaces, s.outputs));
            self.foreign_toplevels_update();
        }
        events.extend(std::mem::take(&mut self.ipc.asks).into_iter().map(|window| Event::FocusAsk { window }));
        if events.is_empty() || self.ipc.subscribers.is_empty() {
            return;
        }
        let frames: Vec<Vec<u8>> = events.into_iter().filter_map(|e| encode(&ServerMsg::Event(e)).ok()).collect();
        self.ipc.subscribers.retain_mut(|s| frames.iter().all(|f| send(&mut s.stream, &mut s.backlog, f)));
    }

    /// The box a window comes from: the app id its security context names, ""
    /// if it names none. None for a window from outside any box.
    pub fn boxed_app(&self, w: &Window) -> Option<String> {
        if let Some(x) = w.x11_surface() {
            return self.boxed_x11(x).map(|p| p.app);
        }
        let surface = w.wl_surface()?;
        let client = self.display_handle.get_client(surface.id()).ok()?;
        let data = client.get_data::<ClientState>()?;
        data.sandboxed.then(|| data.app.as_ref().map(|(id, _)| id.clone()).unwrap_or_default())
    }

    pub fn comp_state(&self) -> CompState {
        let focused = self.focused_window();
        let info = |w: &Window, minimized: bool| {
            let (title, app_id) = (crate::win::title(w), crate::win::app_id(w));
            let tiled = self.tiled_workspaces.contains(&win_data(w, |d| d.workspace));
            let (id, maximized, fullscreen, workspace) =
                win_data(w, |d| (d.id, d.restore.is_some() && d.snapped.is_none() && (!tiled || d.floating), d.fullscreen, d.workspace));
            Toplevel {
                id,
                app_id,
                title,
                workspace,
                focused: !minimized && focused.as_ref() == Some(w),
                minimized,
                maximized,
                fullscreen,
                xwayland: w.x11_surface().is_some(),
                attention: win_data(w, |d| d.attention),
                boxed: self.boxed_app(w),
            }
        };
        let toplevels = self
            .space
            .elements()
            .rev()
            .filter(|w| !crate::win::is_override_redirect(w))
            .map(|w| info(w, false))
            .chain(self.offscreen.iter().map(|w| info(w, false)))
            .chain(self.minimized.iter().map(|w| info(w, true)))
            .collect::<Vec<_>>();
        let workspaces = (1..=self.workspace_count())
            .map(|id| Workspace {
                id,
                name: self.config.workspace_name(id),
                active: id == self.active_workspace,
                windows: toplevels.iter().filter(|t| t.workspace == id).count() as u32,
                tiling: self.tiled_workspaces.contains(&id),
                output: None,
            })
            .collect();
        let primary = self.output.clone();
        let outputs = self
            .space
            .outputs()
            .map(|o| {
                let geo = self.space.output_geometry(o).unwrap_or_default();
                let mode = o.current_mode();
                let props = o.physical_properties();
                OutputInfo {
                    name: o.name(),
                    make: props.make,
                    model: props.model,
                    x: geo.loc.x,
                    y: geo.loc.y,
                    width: mode.map(|m| m.size.w).unwrap_or(0),
                    height: mode.map(|m| m.size.h).unwrap_or(0),
                    refresh_mhz: mode.map(|m| m.refresh).unwrap_or(0),
                    scale: o.current_scale().fractional_scale(),
                    primary: primary.as_ref() == Some(o),
                }
            })
            .collect();
        CompState { active_workspace: self.active_workspace, workspaces, toplevels, outputs, locked: self.lock.is_locked(), keep_awake: self.idle.keep_awake }
    }

    pub fn window_by_id(&self, id: u32) -> Option<Window> {
        self.all_windows().find(|w| win_data(w, |d| d.id) == id).cloned()
    }

    fn target(&self, id: Option<u32>) -> Result<Window, String> {
        match id {
            Some(id) => self.window_by_id(id).ok_or_else(|| format!("no window {id}")),
            None => self.focused_window().ok_or_else(|| "no focused window".to_string()),
        }
    }

    /// `pid`: the process at the other end.
    pub fn ipc_request(&mut self, req: Request, pid: Option<u32>) -> Result<Reply, String> {
        use Request as R;
        let test_input = std::env::var_os("FORGE_TEST_INPUT").is_some();
        match req {
            R::CompState => return Ok(Reply::Comp(self.comp_state())),
            R::SwitchWorkspace { workspace } => self.switch_workspace(workspace),
            R::CycleWorkspace { delta } => self.cycle_workspace(delta),
            R::MoveToWorkspace { window, workspace } => {
                let w = self.target(window)?;
                self.move_to_workspace(&w, workspace);
            }
            R::FocusWindow { window } => {
                let w = self.target(Some(window))?;
                self.activate(&w);
            }
            R::CloseWindow { window } => self.close(&self.target(window)?),
            R::MinimizeWindow { window } => {
                let w = self.target(window)?;
                self.minimize(&w);
            }
            R::ToggleMaximize { window } => {
                let w = self.target(window)?;
                self.toggle_maximize(&w);
            }
            R::ToggleFullscreen { window } => {
                let w = self.target(window)?;
                let on = !win_data(&w, |d| d.fullscreen);
                self.set_fullscreen(&w, on);
            }
            R::Snap { window, edge } => {
                let w = self.target(window)?;
                self.snap(&w, edge);
            }
            R::ToggleTiling { workspace } => self.toggle_tiling(workspace.unwrap_or(self.active_workspace)),
            R::Launch { command } => self.spawn(&command),
            R::Screenshot { path, region, window } => {
                if self.space.outputs().next().is_none() {
                    return Err("no screenshot: there is no screen".into());
                }
                if self.screenshot_waiting.is_some() {
                    return Err("another screenshot is being taken".into());
                }
                let path = path.map(PathBuf::from).unwrap_or_else(crate::capture::default_screenshot_path);
                let region = match window {
                    Some(id) => {
                        let w = self.target(Some(id))?;
                        let f = self.frame(&w).ok_or("window not on screen")?;
                        Some(forge_ipc::Rect { x: f.loc.x, y: f.loc.y, w: f.size.w, h: f.size.h })
                    }
                    None => region,
                };
                self.screenshot = Some((path.clone(), region));
                self.request_redraw_all();
                return Ok(Reply::Path(path.to_string_lossy().into_owned()));
            }
            R::SetWallpaper { path } => {
                // The picture lives in ~/.local/state/forge/wallpaper (the
                // wallpaper engine's, shared with the other session); a path
                // in forge.toml would win over it, so it's cleared once.
                crate::wallpaper::remember(&path);
                if !self.config.appearance.wallpaper.is_empty() {
                    self.config.appearance.wallpaper.clear();
                    self.persist_config_change(|c| c.appearance.wallpaper.clear());
                }
                self.wallpaper.set_path("");
                self.request_redraw_all();
            }
            R::WindowSwitcher { show } => {
                if show {
                    self.switcher_open(false);
                } else {
                    self.switcher_commit();
                }
            }
            R::Lock => self.lock_screen(),
            R::FocusGate { apps } => {
                let pid = self.shell_at(pid)?;
                self.set_focus_gate(pid, apps)?;
            }
            R::FocusAnswer { window, open } => {
                self.shell_at(pid)?;
                self.answer_focus(window, open);
            }
            R::DockTargets { targets } => self.dock_targets = targets.into_iter().map(|t| (t.window, t.rect)).collect(),
            R::Panes { seq, panes } => {
                let Some(surface) = self.output.as_ref().and_then(|o| crate::render::find_layer(o, "forge-overlay")).map(|(l, _)| l.wl_surface().id()) else {
                    return Err("no overlay surface".into());
                };
                if self.panes.apply(surface, seq, panes, std::time::Instant::now()) {
                    self.request_redraw_all();
                }
                // Nothing other programs are told about.
                return Ok(Reply::Ok);
            }
            R::Lid { closed } => self.lid_switch(closed),
            R::OnBattery { on_battery } => self.set_on_battery(on_battery),
            R::SetKeepAwake { enabled } => self.set_keep_awake(enabled),
            R::ReloadConfig => self.reload_config(),
            R::Quit => self.quit(),
            R::TestPointer { x, y } if test_input => self.test_pointer((x, y).into()),
            R::TestButton { press, right } if test_input => self.test_button(press, right),
            R::TestKey { code } if test_input => self.test_key(code),
            R::TestOutputSize { width, height } if test_input => self.test_output_size(width, height)?,
            R::TestPointer { .. } | R::TestButton { .. } | R::TestKey { .. } | R::TestOutputSize { .. } => {
                return Err("test input needs FORGE_TEST_INPUT=1".into());
            }
            _ => return Err("not a compositor request (ask hearth-daemon)".into()),
        }
        self.ipc_changed();
        Ok(Reply::Ok)
    }
}
