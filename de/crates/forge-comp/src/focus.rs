//! What holds the keyboard: a Wayland surface (windows, shell layers, the
//! lock screen) or an X11 window. X11 windows need their own target so the
//! X server is told which window is focused (XSetInputFocus / WM_TAKE_FOCUS):
//! a plain wl_keyboard enter on XWayland's surface isn't enough, and Wine /
//! Proton games then get no keys at all.

use std::borrow::Cow;

use smithay::{
    backend::input::KeyState,
    input::{
        Seat,
        keyboard::{KeyboardTarget, KeysymHandle, ModifiersState},
    },
    reexports::wayland_server::protocol::wl_surface::WlSurface,
    utils::{IsAlive, Serial},
    wayland::seat::WaylandFocus,
    xwayland::X11Surface,
};

use crate::state::Forge;

#[derive(Debug, Clone, PartialEq)]
pub enum KbFocus {
    Surface(WlSurface),
    X11(X11Surface),
}

impl KbFocus {
    /// The Wayland surface behind it (an X11 window's once XWayland has
    /// associated one).
    pub fn wl(&self) -> Option<WlSurface> {
        match self {
            KbFocus::Surface(s) => Some(s.clone()),
            KbFocus::X11(x) => x.wl_surface(),
        }
    }
}

impl From<WlSurface> for KbFocus {
    fn from(s: WlSurface) -> Self {
        KbFocus::Surface(s)
    }
}

impl WaylandFocus for KbFocus {
    fn wl_surface(&self) -> Option<Cow<'_, WlSurface>> {
        match self {
            KbFocus::Surface(s) => Some(Cow::Borrowed(s)),
            KbFocus::X11(x) => x.wl_surface().map(Cow::Owned),
        }
    }
}

impl IsAlive for KbFocus {
    fn alive(&self) -> bool {
        match self {
            KbFocus::Surface(s) => s.alive(),
            KbFocus::X11(x) => x.alive(),
        }
    }
}

impl KeyboardTarget<Forge> for KbFocus {
    fn enter(&self, seat: &Seat<Forge>, data: &mut Forge, keys: Vec<KeysymHandle<'_>>, serial: Serial) {
        match self {
            KbFocus::Surface(s) => KeyboardTarget::enter(s, seat, data, keys, serial),
            KbFocus::X11(x) => KeyboardTarget::enter(x, seat, data, keys, serial),
        }
    }

    fn leave(&self, seat: &Seat<Forge>, data: &mut Forge, serial: Serial) {
        match self {
            KbFocus::Surface(s) => KeyboardTarget::leave(s, seat, data, serial),
            KbFocus::X11(x) => KeyboardTarget::leave(x, seat, data, serial),
        }
    }

    fn key(&self, seat: &Seat<Forge>, data: &mut Forge, key: KeysymHandle<'_>, state: KeyState, serial: Serial, time: u32) {
        match self {
            KbFocus::Surface(s) => KeyboardTarget::key(s, seat, data, key, state, serial, time),
            KbFocus::X11(x) => KeyboardTarget::key(x, seat, data, key, state, serial, time),
        }
    }

    fn modifiers(&self, seat: &Seat<Forge>, data: &mut Forge, modifiers: ModifiersState, serial: Serial) {
        match self {
            KbFocus::Surface(s) => KeyboardTarget::modifiers(s, seat, data, modifiers, serial),
            KbFocus::X11(x) => KeyboardTarget::modifiers(x, seat, data, modifiers, serial),
        }
    }
}
