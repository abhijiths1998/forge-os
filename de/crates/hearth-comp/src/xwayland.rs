//! X11 apps, through XWayland: started with the compositor, its window
//! manager side here. X11 windows go into the same space as Wayland ones
//! and get the same treatment (placement, Forge title bar unless they draw
//! their own, minimise, maximise, fullscreen); their menus and tooltips
//! (override-redirect windows) sit where the app puts them.

use std::{
    os::{
        fd::OwnedFd,
        linux::net::SocketAddrExt,
        unix::{
            fs::MetadataExt,
            net::{SocketAddr, UnixStream},
        },
    },
    path::Path,
    process::Stdio,
};

use smithay::{
    desktop::Window,
    utils::{Logical, Rectangle},
    wayland::{
        selection::{
            SelectionTarget,
            data_device::{clear_data_device_selection, current_data_device_selection_userdata, request_data_device_client_selection, set_data_device_selection},
            primary_selection::{clear_primary_selection, current_primary_selection_userdata, request_primary_client_selection, set_primary_selection},
        },
        xwayland_shell::{XWaylandShellHandler, XWaylandShellState},
    },
    xwayland::{
        X11Surface, X11Wm, XWayland, XWaylandEvent, XwmHandler,
        xwm::{Reorder, ResizeEdge as X11ResizeEdge, XwmId},
    },
};

use crate::{
    grabs::{self, ResizeEdge},
    handlers::BOX_WINDOWS,
    state::{Forge, win_data},
};

/// What an X display number's lock file says.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Lock {
    None,
    /// Its server runs, or nothing can be told from the file.
    Held,
    /// Its process is gone.
    Stale,
}

/// What is at a display's socket path.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Socket {
    Missing,
    Answers,
    /// Nobody listens; `ours`: the file is this user's to remove.
    Dead { ours: bool },
}

/// A display is taken only when nothing of a live server is there: smithay
/// removes the socket file of the number it is given.
fn display_free(lock: Lock, socket: Socket, abstract_answers: bool) -> bool {
    lock != Lock::Held && !abstract_answers && matches!(socket, Socket::Missing | Socket::Dead { ours: true })
}

fn lock_of(display: u32) -> Lock {
    match std::fs::read_to_string(format!("/tmp/.X{display}-lock")) {
        Ok(text) => match text.trim().parse::<i32>() {
            // SAFETY: signal 0 only asks whether the process is there.
            Ok(pid) if pid > 0 && unsafe { libc::kill(pid, 0) } != 0 && std::io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH) => Lock::Stale,
            _ => Lock::Held,
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Lock::None,
        Err(_) => Lock::Held,
    }
}

fn socket_of(path: &Path) -> Socket {
    let Ok(meta) = std::fs::symlink_metadata(path) else { return Socket::Missing };
    match UnixStream::connect(path) {
        // Only a refusal says for certain that nobody is there.
        Err(e) if e.kind() == std::io::ErrorKind::ConnectionRefused => {
            // SAFETY: getuid can't fail.
            Socket::Dead { ours: meta.uid() == unsafe { libc::getuid() } }
        }
        _ => Socket::Answers,
    }
}

fn free_display(display: u32) -> bool {
    let path = format!("/tmp/.X11-unix/X{display}");
    let abstract_answers = SocketAddr::from_abstract_name(path.as_bytes()).is_ok_and(|a| UnixStream::connect_addr(&a).is_ok());
    display_free(lock_of(display), socket_of(Path::new(&path)), abstract_answers)
}

impl Forge {
    pub fn start_xwayland(&mut self) {
        let mut error = std::io::Error::other("no free X display");
        let spawned = (0..=32).filter(|d| free_display(*d)).find_map(|display| {
            XWayland::spawn(&self.display_handle, Some(display), std::iter::empty::<(String, String)>(), true, Stdio::null(), Stdio::null(), |_| ())
                .map_err(|e| error = e)
                .ok()
        });
        let Some((xwayland, client)) = spawned else {
            tracing::warn!("no XWayland (X11 apps won't run): {error}");
            return;
        };
        let inserted = self.loop_handle.insert_source(xwayland, move |event, _, state| match event {
            XWaylandEvent::Ready { x11_socket, display_number } => {
                match X11Wm::start_wm(state.loop_handle.clone(), x11_socket, client.clone()) {
                    Ok(wm) => {
                        state.xwm = Some(wm);
                        state.xdisplay = Some(display_number);
                        tracing::info!("XWayland on :{display_number}");
                    }
                    Err(e) => tracing::warn!("X11 window manager didn't start: {e}"),
                }
            }
            XWaylandEvent::Error => tracing::warn!("XWayland failed to start"),
        });
        if let Err(e) = inserted {
            tracing::warn!("XWayland not watched: {e}");
        }
    }

    fn x11_window(&self, surface: &X11Surface) -> Option<Window> {
        self.all_windows()
            .find(|w| w.x11_surface() == Some(surface))
            .cloned()
    }
}

impl XWaylandShellHandler for Forge {
    fn xwayland_shell_state(&mut self) -> &mut XWaylandShellState {
        &mut self.xwayland_shell_state
    }

    /// An X11 window's Wayland surface arrives after the window is shown:
    /// the moment it can take the keyboard, if it's the one on top.
    fn surface_associated(&mut self, _xwm: XwmId, wl_surface: smithay::reexports::wayland_server::protocol::wl_surface::WlSurface, surface: X11Surface) {
        // Its first picture may have come before it was known to be this
        // window's.
        self.note_picture(&wl_surface);
        if surface.is_override_redirect() {
            return;
        }
        if let Some(window) = self.x11_window(&surface) {
            // A window that was not given the keyboard stays without it.
            let held_back = (self.boxed_x11(&surface).is_some() || win_data(&window, |d| d.attention))
                && self.focused_window().as_ref() != Some(&window);
            if !held_back && self.top_window().as_ref() == Some(&window) {
                // It may already hold the keyboard from when it was mapped,
                // with no surface to enter then: hand it over afresh so
                // XWayland gets the wl_keyboard enter.
                let keyboard = self.seat.get_keyboard().unwrap();
                if keyboard.current_focus() == crate::win::focus(&window) {
                    keyboard.set_focus(self, None, smithay::utils::SERIAL_COUNTER.next_serial());
                }
                self.focus_window(&window);
            }
        }
    }
}
smithay::delegate_xwayland_shell!(Forge);

impl XwmHandler for Forge {
    fn xwm_state(&mut self, _xwm: XwmId) -> &mut X11Wm {
        self.xwm.as_mut().unwrap()
    }

    fn new_window(&mut self, _xwm: XwmId, _window: X11Surface) {}
    fn new_override_redirect_window(&mut self, _xwm: XwmId, _window: X11Surface) {}

    fn map_window_request(&mut self, _xwm: XwmId, surface: X11Surface) {
        let program = self.boxed_x11(&surface);
        // As many windows as a box may have; more are not shown.
        if program.as_ref().is_some_and(|p| self.of_the_box(self.all_windows(), p) >= BOX_WINDOWS) {
            return;
        }
        let may = match &program {
            Some(p) => self.may_take(p),
            None => self.x11_may(&surface),
        };
        let _ = surface.set_mapped(true);
        let window = Window::new_x11_window(surface.clone());
        // Forge's title bar unless the app draws its own (Steam, most games).
        win_data(&window, |d| {
            d.ssd = !surface.is_decorated();
            d.placed = true;
        });
        self.map(&window, surface.geometry().loc, may);
        if !may {
            self.keep_behind(&window);
            self.wants_attention(&window);
        }
        self.place_new_window(&window);
        if may {
            self.focus_window(&window);
        }
        self.ipc_changed();
    }

    fn mapped_override_redirect_window(&mut self, _xwm: XwmId, surface: X11Surface) {
        let loc = surface.geometry().loc;
        let program = self.boxed_x11(&surface);
        if program.as_ref().is_some_and(|p| self.of_the_box(self.space.elements(), p) >= 2 * BOX_WINDOWS) {
            return;
        }
        let may = match &program {
            Some(p) => self.may_lay_over(p),
            None => self.x11_may(&surface),
        };
        let window = Window::new_x11_window(surface);
        self.space.map_element(window.clone(), loc, false);
        if !may {
            self.lower(&window);
        }
    }

    fn unmapped_window(&mut self, _xwm: XwmId, surface: X11Surface) {
        let window = self.space.elements().find(|w| w.x11_surface() == Some(&surface)).cloned();
        if let Some(window) = window {
            if !surface.is_override_redirect() {
                crate::render::start_ghost(self, &window, crate::render::Leave::Close);
            }
            self.space.unmap_elem(&window);
        }
        if !surface.is_override_redirect() {
            // Also when it was minimised or elsewhere: mapping again makes a
            // new window.
            self.minimized.retain(|w| w.x11_surface() != Some(&surface));
            self.offscreen.retain(|w| w.x11_surface() != Some(&surface));
            let _ = surface.set_mapped(false);
            if let Some(top) = self.top_window() {
                self.focus_window(&top);
            }
        }
        self.ipc_changed();
    }

    fn destroyed_window(&mut self, _xwm: XwmId, surface: X11Surface) {
        if let Some(window) = self.minimized.iter().find(|w| w.x11_surface() == Some(&surface)).cloned() {
            self.show_orphan(&window);
        }
        self.minimized.retain(|w| w.x11_surface() != Some(&surface));
        self.offscreen.retain(|w| w.x11_surface() != Some(&surface));
        self.relayout();
        self.ghosts.retain(|g| g.window().and_then(|w| w.x11_surface()) != Some(&surface));
        self.ipc_changed();
    }

    fn configure_request(&mut self, _xwm: XwmId, surface: X11Surface, x: Option<i32>, y: Option<i32>, w: Option<u32>, h: Option<u32>, _reorder: Option<Reorder>) {
        // Sizes are the app's to ask for; positions only before it's shown
        // (Forge places windows).
        let mut geo = surface.geometry();
        if let Some(w) = w {
            geo.size.w = w as i32;
        }
        if let Some(h) = h {
            geo.size.h = h as i32;
        }
        if self.x11_window(&surface).is_none() {
            if let Some(x) = x {
                geo.loc.x = x;
            }
            if let Some(y) = y {
                geo.loc.y = y;
            }
        }
        let _ = surface.configure(geo);
    }

    fn configure_notify(&mut self, _xwm: XwmId, surface: X11Surface, geometry: Rectangle<i32, Logical>, _above: Option<u32>) {
        // Menus and tooltips move themselves.
        if surface.is_override_redirect() {
            let window = self.space.elements().find(|w| w.x11_surface() == Some(&surface)).cloned();
            if let Some(window) = window {
                self.space.map_element(window.clone(), geometry.loc, false);
                let may = match self.boxed_x11(&surface) {
                    Some(p) => self.may_lay_over(&p),
                    None => self.x11_may(&surface),
                };
                if !may {
                    self.lower(&window);
                }
            }
        }
    }

    fn maximize_request(&mut self, _xwm: XwmId, surface: X11Surface) {
        if let Some(window) = self.x11_window(&surface).filter(|w| self.x11_may_come_forward(w)) {
            if win_data(&window, |d| d.restore.is_none()) {
                self.toggle_maximize(&window);
            }
        }
    }

    fn unmaximize_request(&mut self, _xwm: XwmId, surface: X11Surface) {
        if let Some(window) = self.x11_window(&surface).filter(|w| self.x11_may_come_forward(w)) {
            if win_data(&window, |d| d.restore.is_some()) {
                self.toggle_maximize(&window);
            }
        }
    }

    fn fullscreen_request(&mut self, _xwm: XwmId, surface: X11Surface) {
        if let Some(window) = self.x11_window(&surface).filter(|w| self.x11_may_come_forward(w)) {
            self.set_fullscreen(&window, true);
        }
    }

    fn unfullscreen_request(&mut self, _xwm: XwmId, surface: X11Surface) {
        if let Some(window) = self.x11_window(&surface).filter(|w| self.x11_may_come_forward(w)) {
            self.set_fullscreen(&window, false);
        }
    }

    fn minimize_request(&mut self, _xwm: XwmId, surface: X11Surface) {
        // A box's own window may always go; another's is like the rest, for
        // the box's window may be what comes forward in its place.
        if let Some(window) = self.x11_window(&surface).filter(|w| self.window_boxed(w) || self.x11_may_come_forward(w)) {
            self.minimize(&window);
        }
    }

    fn unminimize_request(&mut self, _xwm: XwmId, surface: X11Surface) {
        if let Some(window) = self.x11_window(&surface).filter(|w| self.x11_may_come_forward(w)) {
            self.activate(&window);
        }
    }

    fn resize_request(&mut self, _xwm: XwmId, surface: X11Surface, _button: u32, edges: X11ResizeEdge) {
        if let Some(window) = self.x11_window(&surface).filter(|w| self.x11_may_come_forward(w)) {
            let edges = ResizeEdge::from_bits_truncate(edges as u32);
            grabs::start_resize(self, &window, edges, smithay::utils::SERIAL_COUNTER.next_serial());
        }
    }

    fn move_request(&mut self, _xwm: XwmId, surface: X11Surface, _button: u32) {
        if let Some(window) = self.x11_window(&surface).filter(|w| self.x11_may_come_forward(w)) {
            grabs::start_move(self, &window, smithay::utils::SERIAL_COUNTER.next_serial());
        }
    }

    // The clipboard between X11 and Wayland apps. It can't be opened to one X
    // program and not another: who asks is not passed on, and would be only a
    // window id the asker chose. So it is open while an X11 window has the
    // keyboard, a box's only once the user has typed into it or clicked it.
    fn allow_selection_access(&mut self, xwm: XwmId, _selection: SelectionTarget) -> bool {
        self.focused_window()
            .and_then(|w| w.x11_surface().cloned())
            .filter(|x| x.xwm_id() == Some(xwm))
            .is_some_and(|x| self.x_clipboard == Some(x.window_id()) || self.boxed_x11(&x).is_none())
    }

    fn send_selection(&mut self, _xwm: XwmId, selection: SelectionTarget, mime_type: String, fd: OwnedFd) {
        let result = match selection {
            SelectionTarget::Clipboard => request_data_device_client_selection(&self.seat, mime_type, fd).map_err(|e| e.to_string()),
            SelectionTarget::Primary => request_primary_client_selection(&self.seat, mime_type, fd).map_err(|e| e.to_string()),
        };
        if let Err(e) = result {
            tracing::warn!("clipboard to X11: {e}");
        }
    }

    fn new_selection(&mut self, _xwm: XwmId, selection: SelectionTarget, mime_types: Vec<String>) {
        match selection {
            SelectionTarget::Clipboard => set_data_device_selection(&self.display_handle, &self.seat, mime_types, ()),
            SelectionTarget::Primary => set_primary_selection(&self.display_handle, &self.seat, mime_types, ()),
        }
    }

    fn cleared_selection(&mut self, _xwm: XwmId, selection: SelectionTarget) {
        match selection {
            SelectionTarget::Clipboard => {
                if current_data_device_selection_userdata(&self.seat).is_some() {
                    clear_data_device_selection(&self.display_handle, &self.seat)
                }
            }
            SelectionTarget::Primary => {
                if current_primary_selection_userdata(&self.seat).is_some() {
                    clear_primary_selection(&self.display_handle, &self.seat)
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_live_servers_display_is_never_taken() {
        let ours = Socket::Dead { ours: true };
        assert!(display_free(Lock::None, Socket::Missing, false));
        assert!(display_free(Lock::Stale, ours, false), "left by a crash");
        assert!(!display_free(Lock::Held, Socket::Missing, false));
        assert!(!display_free(Lock::None, Socket::Answers, false), "a server with no lock file");
        assert!(!display_free(Lock::Stale, Socket::Answers, false), "a server in another pid namespace");
        assert!(!display_free(Lock::None, Socket::Dead { ours: false }, false), "not ours to remove");
        assert!(!display_free(Lock::None, Socket::Missing, true), "abstract socket only");
    }

    #[test]
    fn a_socket_is_told_apart_from_its_leftover() {
        let path = std::env::temp_dir().join(format!("forge-x-test-{}", std::process::id()));
        let _ = std::fs::remove_file(&path);
        assert_eq!(socket_of(&path), Socket::Missing);
        let listener = std::os::unix::net::UnixListener::bind(&path).unwrap();
        assert_eq!(socket_of(&path), Socket::Answers);
        drop(listener);
        assert_eq!(socket_of(&path), Socket::Dead { ours: true });
        std::fs::remove_file(&path).unwrap();
    }
}
