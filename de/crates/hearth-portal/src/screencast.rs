//! Screen sharing: the broker is asked at every start, then
//! xdg-desktop-portal-wlr does the streaming, so the calls are passed on to
//! it. The session object the portal closes is ours; closing it, or the user
//! taking the permission back, closes theirs.
//!
//! Whole screens only: the compositor can't capture a single window yet.

use std::{
    collections::HashMap,
    net::Shutdown,
    os::unix::net::UnixStream,
    sync::{Arc, Mutex},
};

use touchstone::{ipc, types::{AppId, Permission}};
use zbus::{
    Connection, interface,
    object_server::SignalEmitter,
    zvariant::{ObjectPath, OwnedObjectPath, Value},
};

use crate::{CANCELLED, FAILED, Results, broker_socket, may};

const WLR: &str = "org.freedesktop.impl.portal.desktop.wlr";
const PATH: &str = "/org/freedesktop/portal/desktop";
const SCREENCAST: &str = "org.freedesktop.impl.portal.ScreenCast";
const SESSION: &str = "org.freedesktop.impl.portal.Session";

/// Sessions that are streaming, and their line to the broker.
type Live = Arc<Mutex<HashMap<OwnedObjectPath, (String, UnixStream)>>>;

#[derive(Default)]
pub struct ScreenCast {
    live: Live,
}

struct Session {
    live: Live,
    path: OwnedObjectPath,
}

/// Who the broker should hear about: the app, or (the host asking) this
/// program, which it shows as "Screen sharing".
fn subject(app: &str) -> ipc::Subject {
    if app.is_empty() { ipc::Subject::Pid(std::process::id() as i32) } else { ipc::Subject::Portal(app.to_string()) }
}

fn report(client: &mut ipc::Client, app: &str, on: bool) {
    let _ = client.request(ipc::Request::InUse { subject: subject(app), permission: Permission::Screen, on });
}

/// Ends a session: theirs is closed, the broker told, ours removed.
async fn close(connection: &Connection, live: &Live, path: &OwnedObjectPath) {
    let entry = live.lock().unwrap().remove(path);
    let _ = connection.call_method(Some(WLR), path, Some(SESSION), "Close", &()).await;
    if let Some((app, line)) = entry {
        let _ = line.shutdown(Shutdown::Both);
        let _ = tokio::task::spawn_blocking(move || {
            if let Some(mut c) = broker_socket().and_then(|s| ipc::Client::connect(&s, "hearth-portal").ok()) {
                report(&mut c, &app, false);
            }
        })
        .await;
    }
}

/// Says the screen is in use and hears if that is taken back.
fn watch(app: String) -> Option<(UnixStream, tokio::sync::oneshot::Receiver<()>)> {
    let mut client = ipc::Client::connect(&broker_socket()?, "hearth-portal").ok()?;
    client.subscribe().ok()?;
    report(&mut client, &app, true);
    let line = client.stream().try_clone().ok()?;
    let (revoked, heard) = tokio::sync::oneshot::channel();
    let name = if app.is_empty() { "local.program.hearth-portal".to_string() } else { app.clone() };
    std::thread::spawn(move || {
        while let Ok(event) = client.next_event() {
            let ipc::Event::Revoked { app: gone, permission: Permission::Screen, .. } = event else { continue };
            if AppId::new(&name).is_some_and(|n| n == gone) {
                let _ = revoked.send(());
                return;
            }
        }
    });
    Some((line, heard))
}

#[interface(name = "org.freedesktop.impl.portal.ScreenCast")]
impl ScreenCast {
    async fn create_session(
        &self,
        handle: ObjectPath<'_>,
        session_handle: OwnedObjectPath,
        app_id: &str,
        options: HashMap<String, Value<'_>>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(object_server)] server: &zbus::ObjectServer,
    ) -> (u32, Results) {
        let args = (handle, &session_handle, app_id, options);
        let reply = forward(connection, "CreateSession", &args).await;
        if reply.0 == 0 {
            let ours = Session { live: self.live.clone(), path: session_handle.clone() };
            if server.at(&session_handle, ours).await.is_err() {
                return (FAILED, Results::new());
            }
        }
        reply
    }

    async fn select_sources(
        &self,
        handle: ObjectPath<'_>,
        session_handle: OwnedObjectPath,
        app_id: &str,
        options: HashMap<String, Value<'_>>,
        #[zbus(connection)] connection: &Connection,
    ) -> (u32, Results) {
        forward(connection, "SelectSources", &(handle, &session_handle, app_id, options)).await
    }

    async fn start(
        &self,
        handle: ObjectPath<'_>,
        session_handle: OwnedObjectPath,
        app_id: &str,
        parent_window: &str,
        options: HashMap<String, Value<'_>>,
        #[zbus(connection)] connection: &Connection,
    ) -> (u32, Results) {
        if !may(app_id, Permission::Screen).await {
            return (CANCELLED, Results::new());
        }
        let args = (handle, &session_handle, app_id, parent_window, options);
        let reply = forward(connection, "Start", &args).await;
        if reply.0 != 0 {
            return reply;
        }
        let app = app_id.to_string();
        if let Ok(Some((line, revoked))) = tokio::task::spawn_blocking(move || watch(app)).await {
            self.live.lock().unwrap().insert(session_handle.clone(), (app_id.to_string(), line));
            let (connection, live, path) = (connection.clone(), self.live.clone(), session_handle);
            tokio::spawn(async move {
                if revoked.await.is_ok() {
                    close(&connection, &live, &path).await;
                    if let Ok(ours) = connection.object_server().interface::<_, Session>(&path).await {
                        let _ = Session::closed(ours.signal_emitter()).await;
                    }
                    let _ = connection.object_server().remove::<Session, _>(&path).await;
                }
            });
        } else if !app_id.is_empty() {
            // No broker to show it or take it back: not for an app.
            let _ = connection.call_method(Some(WLR), &session_handle, Some(SESSION), "Close", &()).await;
            return (FAILED, Results::new());
        }
        reply
    }

    #[zbus(property, name = "AvailableSourceTypes")]
    fn available_source_types(&self) -> u32 {
        1 // monitors
    }

    #[zbus(property, name = "AvailableCursorModes")]
    fn available_cursor_modes(&self) -> u32 {
        3 // hidden, embedded
    }

    #[zbus(property, name = "version")]
    fn version(&self) -> u32 {
        4
    }
}

#[interface(name = "org.freedesktop.impl.portal.Session")]
impl Session {
    async fn close(&self, #[zbus(connection)] connection: &Connection) {
        close(connection, &self.live, &self.path).await;
        let (connection, path) = (connection.clone(), self.path.clone());
        // Not from inside its own call.
        tokio::spawn(async move {
            let _ = connection.object_server().remove::<Session, _>(&path).await;
        });
    }

    #[zbus(signal)]
    async fn closed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    #[zbus(property, name = "version")]
    fn version(&self) -> u32 {
        1
    }
}

async fn forward<A: serde::Serialize + zbus::zvariant::DynamicType>(connection: &Connection, method: &str, args: &A) -> (u32, Results) {
    let reply = connection.call_method(Some(WLR), PATH, Some(SCREENCAST), method, args).await;
    reply.and_then(|r| r.body().deserialize::<(u32, Results)>()).unwrap_or((FAILED, Results::new()))
}
