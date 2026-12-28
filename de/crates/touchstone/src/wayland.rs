//! The box's own Wayland socket, made through wp-security-context: the
//! compositor then knows every client on it as this app, sandboxed, and the
//! client can't say otherwise.

use std::{
    io,
    os::{
        fd::{AsFd, OwnedFd},
        unix::net::{UnixListener, UnixStream},
    },
    path::Path,
};

use wayland_client::{
    Connection, Dispatch, QueueHandle,
    globals::{GlobalListContents, registry_queue_init},
    protocol::wl_registry,
};
use wayland_protocols::wp::security_context::v1::client::{
    wp_security_context_manager_v1::WpSecurityContextManagerV1, wp_security_context_v1::WpSecurityContextV1,
};

pub const ENGINE: &str = "org.forgeos.touchstone";

struct State;

impl Dispatch<wl_registry::WlRegistry, GlobalListContents> for State {
    fn event(_: &mut Self, _: &wl_registry::WlRegistry, _: wl_registry::Event, _: &GlobalListContents, _: &Connection, _: &QueueHandle<Self>) {}
}
wayland_client::delegate_noop!(State: WpSecurityContextManagerV1);
wayland_client::delegate_noop!(State: WpSecurityContextV1);

/// Makes `socket` and hands it to the compositor. It stops taking clients
/// when the returned end is dropped (the launcher going away).
pub fn security_context(compositor: &Path, socket: &Path, app: &str, instance: &str) -> io::Result<OwnedFd> {
    let other = |e: &dyn std::fmt::Display| io::Error::other(format!("wayland: {e}"));
    let conn = Connection::from_socket(UnixStream::connect(compositor)?).map_err(|e| other(&e))?;
    let (globals, mut queue) = registry_queue_init::<State>(&conn).map_err(|e| other(&e))?;
    let qh = queue.handle();
    let manager: WpSecurityContextManagerV1 =
        globals.bind(&qh, 1..=1, ()).map_err(|_| other(&"the compositor has no security-context protocol"))?;
    let listener = UnixListener::bind(socket)?;
    let (ours, theirs) = pipe()?;
    let context = manager.create_listener(listener.as_fd(), theirs.as_fd(), &qh, ());
    context.set_sandbox_engine(ENGINE.into());
    context.set_app_id(app.into());
    context.set_instance_id(instance.into());
    context.commit();
    context.destroy();
    manager.destroy();
    queue.roundtrip(&mut State).map_err(|e| other(&e))?;
    Ok(ours)
}

/// (the end we keep, the end the compositor watches).
fn pipe() -> io::Result<(OwnedFd, OwnedFd)> {
    let (read, write) = io::pipe()?;
    Ok((OwnedFd::from(write), OwnedFd::from(read)))
}
