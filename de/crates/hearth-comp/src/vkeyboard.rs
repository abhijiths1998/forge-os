//! Typing by another program (zwp_virtual_keyboard_v1: voice typing, wtype),
//! and who may use the privileged globals (wp-security-context). Programs that
//! came in through a security context don't see this one, layer shell,
//! screencopy, data control, the window list, or the security context manager.
//!
//! A virtual keyboard can write into whatever window has the keyboard, so:
//! - sandboxed programs (Flatpak and others) don't see it; XWayland sees none of
//!   the privileged globals either. A sandbox that connects to the plain socket
//!   can't be told apart from any other program;
//! - while the session is locked its keys and modifiers go nowhere;
//! - its keys go straight to the focused window: they never run a shortcut
//!   and never touch the real keyboard's state. Smithay gives clients the
//!   virtual keymap while it types and the real one again before the next
//!   real key.
//! - keys it left held are let go when it goes away.

use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
};

use smithay::{
    delegate_security_context,
    input::keyboard::KeyboardTarget,
    reexports::{
        wayland_protocols_misc::zwp_virtual_keyboard_v1::server::{
            zwp_virtual_keyboard_manager_v1::ZwpVirtualKeyboardManagerV1,
            zwp_virtual_keyboard_v1::{self, ZwpVirtualKeyboardV1},
        },
        wayland_server::{
            Client, DataInit, Dispatch, DisplayHandle, Resource,
            backend::{ClientId, ObjectId},
            delegate_dispatch, delegate_global_dispatch,
            protocol::wl_keyboard,
        },
    },
    utils::SERIAL_COUNTER,
    wayland::{
        security_context::{SecurityContext, SecurityContextHandler, SecurityContextListenerSource, SecurityContextState},
        virtual_keyboard::{VirtualKeyboardManagerGlobalData, VirtualKeyboardManagerState, VirtualKeyboardUserData},
    },
};

use crate::state::{ClientState, Forge};

/// Whether a client may see the privileged globals: one of the session's own,
/// not a sandboxed one.
pub fn trusted(client: &Client) -> bool {
    client.get_data::<ClientState>().is_some_and(|c| !c.sandboxed)
}

pub fn init(dh: &DisplayHandle) {
    VirtualKeyboardManagerState::new::<Forge, _>(dh, trusted);
    // A sandbox mustn't make contexts of its own (the protocol's rule).
    SecurityContextState::new::<Forge, _>(dh, trusted);
}

/// The keys each virtual keyboard holds down (evdev codes).
pub struct Held<Id = ObjectId>(HashMap<Id, HashSet<u32>>);

impl<Id> Default for Held<Id> {
    fn default() -> Self {
        Held(HashMap::new())
    }
}

impl<Id: std::hash::Hash + Eq> Held<Id> {
    /// A key from a virtual keyboard: false if it must go nowhere.
    pub fn key(&mut self, id: Id, key: u32, pressed: bool, locked: bool) -> bool {
        if locked {
            // Locking took the keyboard from every window: nothing is held.
            self.0.clear();
            return false;
        }
        if pressed {
            self.0.entry(id).or_default().insert(key);
        } else if let Some(keys) = self.0.get_mut(&id) {
            keys.remove(&key);
        }
        true
    }

    /// The keys a keyboard that went away still held.
    pub fn gone(&mut self, id: &Id) -> Vec<u32> {
        self.0.remove(id).map(|k| k.into_iter().collect()).unwrap_or_default()
    }
}

impl SecurityContextHandler for Forge {
    fn context_created(&mut self, source: SecurityContextListenerSource, context: SecurityContext) {
        tracing::info!("sandbox socket for {:?} ({:?})", context.app_id, context.sandbox_engine);
        let app = matches!(context.sandbox_engine.as_deref(), Some("org.forgeos.touchstone" | "org.flatpak"))
            .then(|| context.app_id.clone().map(|a| (a, context.instance_id.clone())))
            .flatten();
        let since = Some(std::time::Instant::now());
        if let (Some((app, Some(instance))), Some(since)) = (&app, since) {
            self.boxes.get_mut().insert((app.clone(), instance.clone()), since);
        }
        let added = self.loop_handle.insert_source(source, move |stream, _, state| {
            let data = ClientState { sandboxed: true, since, app: app.clone(), ..Default::default() };
            if let Err(e) = state.display_handle.insert_client(stream, Arc::new(data)) {
                tracing::warn!("sandboxed client refused: {e}");
            }
        });
        if let Err(e) = added {
            tracing::warn!("sandbox socket: {e}");
        }
    }
}
delegate_security_context!(Forge);

delegate_global_dispatch!(Forge: [ZwpVirtualKeyboardManagerV1: VirtualKeyboardManagerGlobalData] => VirtualKeyboardManagerState);
delegate_dispatch!(Forge: [ZwpVirtualKeyboardManagerV1: ()] => VirtualKeyboardManagerState);

/// The keyboard itself: Smithay's handling, behind the lock.
impl Dispatch<ZwpVirtualKeyboardV1, VirtualKeyboardUserData<Forge>> for Forge {
    fn request(
        state: &mut Forge,
        client: &Client,
        resource: &ZwpVirtualKeyboardV1,
        request: zwp_virtual_keyboard_v1::Request,
        data: &VirtualKeyboardUserData<Forge>,
        dh: &DisplayHandle,
        data_init: &mut DataInit<'_, Forge>,
    ) {
        // The permission question takes only real input, like the lock.
        let locked = state.lock.is_locked() || state.question().is_some();
        match &request {
            zwp_virtual_keyboard_v1::Request::Key { key, state: pressed, .. } => {
                if !state.virtual_keys.key(resource.id(), *key, *pressed == 1, locked) {
                    return;
                }
            }
            zwp_virtual_keyboard_v1::Request::Modifiers { .. } if locked => return,
            _ => {}
        }
        <VirtualKeyboardManagerState as Dispatch<ZwpVirtualKeyboardV1, VirtualKeyboardUserData<Forge>, Forge>>::request(
            state, client, resource, request, data, dh, data_init,
        );
    }

    fn destroyed(state: &mut Forge, _client: ClientId, resource: &ZwpVirtualKeyboardV1, _data: &VirtualKeyboardUserData<Forge>) {
        let held = state.virtual_keys.gone(&resource.id());
        if !state.lock.is_locked() {
            state.virtual_keyboard_gone(held);
        }
    }
}

impl Forge {
    /// Lets go of what a virtual keyboard held, and gives the focused window
    /// the real keyboard's modifiers back.
    fn virtual_keyboard_gone(&mut self, held: Vec<u32>) {
        let Some(keyboard) = self.seat.get_keyboard() else { return };
        let Some(focus) = keyboard.current_focus() else { return };
        let Some(client) = focus.wl().and_then(|s| s.client()) else { return };
        let time = self.start_time.elapsed().as_millis() as u32;
        for key in held {
            let serial = u32::from(SERIAL_COUNTER.next_serial());
            for kbd in keyboard.client_keyboards(&client) {
                kbd.key(serial, time, key, wl_keyboard::KeyState::Released);
            }
        }
        let seat = self.seat.clone();
        let mods = keyboard.modifier_state();
        focus.modifiers(&seat, self, mods, SERIAL_COUNTER.next_serial());
    }
}

#[cfg(test)]
mod tests {
    use super::Held;

    #[test]
    fn a_keyboard_that_goes_lets_go_of_its_own_keys() {
        let mut held: Held<u8> = Held::default();
        assert!(held.key(1, 30, true, false));
        assert!(held.key(1, 42, true, false));
        assert!(held.key(2, 29, true, false));
        assert!(held.key(1, 30, false, false));
        assert_eq!(held.gone(&1), [42]);
        assert!(held.gone(&1).is_empty());
        assert_eq!(held.gone(&2), [29]);
    }

    #[test]
    fn nothing_is_typed_while_locked() {
        let mut held: Held<u8> = Held::default();
        assert!(held.key(1, 30, true, false));
        assert!(!held.key(1, 31, true, true));
        assert!(!held.key(1, 30, false, true));
        // The lock took every key: none is let go into whatever comes after.
        assert!(held.gone(&1).is_empty());
    }
}
