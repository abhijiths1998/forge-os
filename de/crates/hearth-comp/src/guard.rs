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
};

use crate::{
    state::{ClientState, Forge, win_data},
    win,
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

    /// Whether this surface's program is in a box.
    pub fn is_boxed(&self, surface: &WlSurface) -> bool {
        self.client_of(surface).is_some_and(|c| boxed_since(&c).is_some())
    }

    /// Whether `focus` is this program's: the same connection, or another of
    /// the same box.
    fn same_program(&self, focus: &WlSurface, client: &Client) -> bool {
        let since = boxed_since(client).flatten();
        self.client_of(focus).is_some_and(|holder| holder.id() == client.id() || (since.is_some() && boxed_since(&holder).flatten() == since))
    }

    /// Whether, since `at`, the user has gone on to do something and another
    /// program than this surface's has the keyboard.
    pub fn used_elsewhere_since(&self, surface: &WlSurface, at: Instant) -> bool {
        let Some(client) = self.client_of(surface) else { return false };
        if self.guard.typed_at.is_none_or(|typed| typed <= at) {
            return false;
        }
        let focus = self.seat.get_keyboard().and_then(|k| k.current_focus());
        focus.is_some_and(|f| !f.wl().is_some_and(|f| self.same_program(&f, &client)))
    }

    /// Whether a window of this surface's program may take the keyboard now.
    pub fn may_take_focus(&self, surface: &WlSurface) -> bool {
        let Some(client) = self.client_of(surface) else { return true };
        let Some(since) = boxed_since(&client) else { return true };
        if let Some(focus) = self.seat.get_keyboard().and_then(|k| k.current_focus()) {
            let Some(focus) = focus.wl() else { return false };
            if self.same_program(&focus, &client) {
                return true;
            }
            // The shell has the keyboard (the launcher, a question).
            if self.window_for(&focus).is_none() {
                return false;
            }
        }
        since.is_some_and(|since| since.elapsed() < STARTING && self.guard.typed_at.is_none_or(|typed| typed < since))
    }

    /// Whether a window may do what brings it to the front (fill the screen,
    /// maximise): a box's only while it is there.
    pub fn may_come_forward(&mut self, window: &Window, surface: &WlSurface) -> bool {
        let may = !self.is_boxed(surface) || self.focused_window().as_ref() == Some(window);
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

    /// Puts a window that may not come forward under all the others.
    pub fn keep_behind(&mut self, window: &Window) {
        let others: Vec<Window> = self.space.elements().filter(|w| *w != window).cloned().collect();
        for other in others {
            self.space.raise_element(&other, false);
        }
        window.set_activated(false);
        win::send(window);
    }
}
