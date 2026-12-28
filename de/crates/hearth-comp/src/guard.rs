//! Who may come to the front. A program in a box may not put itself before
//! what the user is typing into: the next key, perhaps a password, would go to
//! it, and give it the clipboard. It gets the front when it is already there,
//! when the user has just started it, or with a token made from the user's own
//! key or click in one of its windows. Otherwise its window waits behind, noted
//! as wanting attention. Programs outside a box are trusted as before.

use std::{
    collections::VecDeque,
    time::{Duration, Instant},
};

use smithay::{
    desktop::Window,
    reexports::wayland_server::{Client, Resource, backend::ClientId, protocol::wl_surface::WlSurface},
    utils::Serial,
    xwayland::{X11Surface, XWaylandClientData},
};

use crate::{
    focus::KbFocus,
    state::{ClientState, Forge, win_data},
    win, xbox,
};

/// How long after its box was made a program counts as just started.
const STARTING: Duration = Duration::from_secs(60);
/// How long a key or click can stand behind a box's activation token.
pub const RECENT: Duration = Duration::from_secs(10);
/// Serials kept: a few keys and clicks, presses and releases.
const KEPT: usize = 16;

/// A box, all its connections together, or else one connection.
#[derive(PartialEq)]
pub enum Owner {
    Box(Instant),
    Client(ClientId),
}

/// What tells one boxed program from another.
#[derive(Clone, PartialEq)]
enum Conn {
    Wayland(ClientId),
    /// An X11 window whose box could not be told.
    X11(u32),
}

/// A program in a box: what the rules here are about.
#[derive(Clone)]
pub struct Program {
    conn: Conn,
    /// When its box was made. None: not known, so never just started.
    pub since: Option<Instant>,
    /// The app id of its box, "" if it names none.
    pub app: String,
}

impl Program {
    /// The same connection or window, or another of the same box.
    fn same(&self, other: &Program) -> bool {
        self.conn == other.conn || (self.since.is_some() && self.since == other.since)
    }
}

/// Left on an X11 window once it has been looked up.
struct Looked(Option<Program>);

#[derive(Default)]
pub struct Guard {
    /// The user's last key or click in any window.
    typed_at: Option<Instant>,
    /// The serials of those that went to a box's window.
    serials: VecDeque<(Serial, ClientId, Instant)>,
}

fn boxed_since(client: &Client) -> Option<Option<Instant>> {
    client.get_data::<ClientState>().filter(|c| c.sandboxed).map(|c| c.since)
}

impl Forge {
    fn client_of(&self, surface: &WlSurface) -> Option<Client> {
        self.display_handle.get_client(surface.id()).ok()
    }

    /// The user did something that has no serial for a client to use:
    /// scrolled, touched, drew.
    pub fn note_input(&mut self) {
        self.guard.typed_at = Some(Instant::now());
    }

    /// What the limits on what a client may pile up are counted by.
    pub fn owner(&self, client: &ClientId) -> Owner {
        let data = self.display_handle.backend_handle().get_client_data(client.clone()).ok();
        let since = data.and_then(|d| d.downcast_ref::<ClientState>().filter(|c| c.sandboxed).and_then(|c| c.since));
        since.map_or_else(|| Owner::Client(client.clone()), Owner::Box)
    }

    /// None once its program is gone.
    pub fn owner_of(&self, surface: &WlSurface) -> Option<Owner> {
        self.client_of(surface).map(|c| self.owner(&c.id()))
    }

    /// The user's own key or click, with `serial`, went to whoever has the
    /// keyboard: the shell or a window. A release is not something new the
    /// user did.
    pub fn note_window_input(&mut self, serial: Serial, pressed: bool) {
        // One time for both: what stands on this press is not older than it.
        let now = Instant::now();
        if pressed {
            self.guard.typed_at = Some(now);
        }
        let Some(surface) = self.seat.get_keyboard().and_then(|k| k.current_focus()).and_then(|f| f.wl()) else { return };
        if self.window_for(&surface).is_none() {
            return;
        }
        if let Some(client) = self.client_of(&surface).filter(|c| boxed_since(c).is_some()) {
            self.guard.serials.truncate(KEPT - 1);
            self.guard.serials.push_front((serial, client.id(), now));
        }
    }

    /// When the user gave a box's client the input with this serial, if it
    /// did so lately and that client still has the keyboard.
    pub fn box_input(&self, client: &ClientId, serial: Serial) -> Option<Instant> {
        let focus = self.seat.get_keyboard()?.current_focus()?.wl()?;
        if self.client_of(&focus)?.id() != *client {
            return None;
        }
        self.guard.serials.iter().find(|(s, c, at)| *s == serial && c == client && at.elapsed() < RECENT).map(|e| e.2)
    }

    /// Looked up once per window, by the process XWayland says connected.
    pub fn boxed_x11(&self, x: &X11Surface) -> Option<Program> {
        x.user_data().insert_if_missing_threadsafe(|| Looked(self.look_up(x)));
        x.user_data().get::<Looked>().and_then(|l| l.0.clone())
    }

    fn look_up(&self, x: &X11Surface) -> Option<Program> {
        let pid = x.get_client_pid().unwrap_or(0);
        let conn = Conn::X11(x.window_id());
        match xbox::find(pid) {
            xbox::Found::Host => None,
            xbox::Found::Box { app, instance, age } => {
                // As its Wayland windows have it, else from when it began.
                let since = *self.boxes.borrow_mut().entry((app.clone(), instance)).or_insert_with(|| xbox::began(age));
                Some(Program { conn, since: Some(since), app })
            }
            xbox::Found::Unknown => {
                tracing::warn!("X11 window {:#x} (process {pid}): held for a box's", x.window_id());
                Some(Program { conn, since: None, app: String::new() })
            }
        }
    }

    /// The boxed program behind a surface, if it is one.
    fn boxed_program(&self, surface: &WlSurface) -> Option<Program> {
        let client = self.client_of(surface)?;
        if client.get_data::<XWaylandClientData>().is_some() {
            return self.window_for(surface)?.x11_surface().and_then(|x| self.boxed_x11(x));
        }
        let data = client.get_data::<ClientState>().filter(|c| c.sandboxed)?;
        let app = data.app.as_ref().map(|(id, _)| id.clone()).unwrap_or_default();
        Some(Program { conn: Conn::Wayland(client.id()), since: data.since, app })
    }

    fn focus_program(&self, focus: &KbFocus) -> Option<Program> {
        match focus {
            KbFocus::X11(x) => self.boxed_x11(x),
            KbFocus::Surface(s) => self.boxed_program(s),
        }
    }

    /// Whether this surface's program is in a box.
    pub fn is_boxed(&self, surface: &WlSurface) -> bool {
        self.boxed_program(surface).is_some()
    }

    pub fn window_boxed(&self, window: &Window) -> bool {
        match window.x11_surface() {
            Some(x) => self.boxed_x11(x).is_some(),
            None => win::surface(window).is_some_and(|s| self.is_boxed(&s)),
        }
    }

    /// Whether, since `at`, the user has gone on to do something and another
    /// program than this surface's has the keyboard.
    pub fn used_elsewhere_since(&self, surface: &WlSurface, at: Instant) -> bool {
        let Some(program) = self.boxed_program(surface) else { return false };
        if self.guard.typed_at.is_none_or(|typed| typed <= at) {
            return false;
        }
        let focus = self.seat.get_keyboard().and_then(|k| k.current_focus());
        focus.is_some_and(|f| !self.focus_program(&f).is_some_and(|f| f.same(&program)))
    }

    /// Whether a window of this boxed program may take the keyboard now.
    pub fn may_take(&self, program: &Program) -> bool {
        if let Some(focus) = self.seat.get_keyboard().and_then(|k| k.current_focus()) {
            if self.focus_program(&focus).is_some_and(|f| f.same(program)) {
                return true;
            }
            // The shell has the keyboard (the launcher, a question).
            if let KbFocus::Surface(s) = &focus
                && self.window_for(s).is_none()
            {
                return false;
            }
        }
        program.since.is_some_and(|since| since.elapsed() < STARTING && self.guard.typed_at.is_none_or(|typed| typed < since))
    }

    /// Whether a window of this surface's program may take the keyboard now.
    pub fn may_take_focus(&self, surface: &WlSurface) -> bool {
        self.boxed_program(surface).is_none_or(|p| self.may_take(&p))
    }

    /// Whether an X11 menu or tooltip of this box may be laid over what is
    /// there: with the keyboard its, or the pointer on one of its windows.
    pub fn may_lay_over(&self, program: &Program) -> bool {
        let under = self.seat.get_pointer().and_then(|p| p.current_focus());
        self.may_take(program) || under.and_then(|s| self.boxed_program(&s)).is_some_and(|u| u.same(program))
    }

    /// How many of these X11 windows are this program's box's.
    pub fn of_the_box<'a>(&self, windows: impl Iterator<Item = &'a Window>, program: &Program) -> usize {
        windows.filter_map(|w| w.x11_surface()).filter_map(|x| self.boxed_x11(x)).filter(|p| p.since == program.since).count()
    }

    /// Whether a window may do what brings it to the front (fill the screen,
    /// maximise): a box's only while it is there.
    pub fn may_come_forward(&mut self, window: &Window) -> bool {
        let may = !self.window_boxed(window) || self.focused_window().as_ref() == Some(window);
        if !may {
            self.wants_attention(window);
        }
        may
    }

    pub fn wants_attention(&mut self, window: &Window) {
        if self.focused_window().as_ref() == Some(window) {
            return;
        }
        tracing::info!("a window in a box wants attention");
        win_data(window, |d| d.attention = true);
        self.ipc_changed();
    }

    /// Whether a program outside a box may have this X11 window of its given
    /// the keyboard, or put it over the others. X doesn't say who asks: a
    /// boxed client can map or unminimise anybody's window. So while one is
    /// connected, only the program the user is already in may.
    pub fn x11_may(&self, x: &X11Surface) -> bool {
        let Some(display) = self.xdisplay else { return true };
        let program = x.get_client_pid().ok();
        let in_it = self.focused_window().and_then(|w| w.x11_surface().cloned()).is_some_and(|f| {
            program.is_some() && f.get_client_pid().ok() == program && self.boxed_x11(&f).is_none()
        });
        in_it || !xbox::any_boxed(display)
    }

    /// Whether an X11 request about this window (maximise, move…) is done.
    pub fn x11_may_come_forward(&mut self, window: &Window) -> bool {
        let Some(x) = window.x11_surface().cloned() else { return false };
        if self.boxed_x11(&x).is_some() {
            return self.may_come_forward(window);
        }
        let may = self.x11_may(&x);
        if !may {
            self.wants_attention(window);
        }
        may
    }

    /// Puts a window that may not come forward under all the others.
    pub fn keep_behind(&mut self, window: &Window) {
        self.lower(window);
        window.set_activated(false);
        win::send(window);
    }

    /// Under all the others, in XWayland's order too: it says which X11
    /// window the pointer is on.
    pub fn lower(&mut self, window: &Window) {
        let others: Vec<Window> = self.space.elements().filter(|w| *w != window).cloned().collect();
        for other in others {
            self.space.raise_element(&other, false);
            if window.x11_surface().is_some()
                && let (Some(xwm), Some(x)) = (self.xwm.as_mut(), other.x11_surface())
            {
                let _ = xwm.raise_window(x);
            }
        }
    }
}
