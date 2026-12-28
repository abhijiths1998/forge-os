//! Screen and window sharing: at every start the user picks what to share
//! in the broker's question, then xdg-desktop-portal-wlr does the streaming,
//! so the calls are passed on to it. It learns what was picked from the
//! "chooser" it is configured to run (`hearth-portal choose`, see
//! session/portals/xdg-desktop-portal-wlr.conf). The session object the
//! portal closes is ours; closing it, the user taking the permission back, or
//! the shared window closing, closes theirs.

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
    zvariant::{ObjectPath, OwnedObjectPath, OwnedValue, Value},
};

use crate::{CANCELLED, FAILED, Results, broker_socket};

const WLR: &str = "org.freedesktop.impl.portal.desktop.wlr";
const PATH: &str = "/org/freedesktop/portal/desktop";
const SCREENCAST: &str = "org.freedesktop.impl.portal.ScreenCast";
const SESSION: &str = "org.freedesktop.impl.portal.Session";

/// Sessions that are streaming, and their line to the broker.
type Live = Arc<Mutex<HashMap<OwnedObjectPath, (String, UnixStream)>>>;
/// What was picked for the start that is in progress.
type Chosen = Arc<Mutex<Option<String>>>;

/// The portal's source types.
const MONITOR: u32 = 1;
const WINDOW: u32 = 2;

#[derive(Default)]
pub struct ScreenCast {
    live: Live,
    /// What each session selected, kept back from the streamer until the
    /// user has picked: it runs its chooser while being told.
    selected: Mutex<HashMap<OwnedObjectPath, Selected>>,
    /// One chooser at a time, so it answers for the right start. Never held
    /// while a person is asked.
    starting: tokio::sync::Mutex<()>,
    chosen: Chosen,
}

impl ScreenCast {
    pub fn chooser(&self) -> Chooser {
        Chooser(self.chosen.clone())
    }
}

struct Selected {
    handle: OwnedObjectPath,
    options: HashMap<String, OwnedValue>,
}

/// What the chooser run by the streamer asks us.
pub struct Chooser(Chosen);

#[interface(name = "org.forgeos.Chooser")]
impl Chooser {
    /// "screen:<name>", "window:<identifier>", or empty.
    fn chosen(&self) -> String {
        self.0.lock().unwrap().clone().unwrap_or_default()
    }
}

/// The line the streamer reads for what was picked.
fn label(source: &str) -> Option<String> {
    match source.split_once(':')? {
        ("screen", name) => Some(format!("Monitor: {name}")),
        ("window", identifier) => Some(format!("Window: {identifier}")),
        _ => None,
    }
}

/// `hearth-portal choose`: says on stdout what was picked. Without a broker
/// there was no question, and the pointer chooses a screen.
pub async fn choose() -> Result<(), Box<dyn std::error::Error>> {
    if broker_socket().is_none_or(|s| UnixStream::connect(s).is_err()) {
        let error = std::os::unix::process::CommandExt::exec(std::process::Command::new("slurp").args(["-f", "Monitor: %o", "-or"]));
        return Err(error.into());
    }
    let connection = Connection::session().await?;
    let reply = connection.call_method(Some("org.freedesktop.impl.portal.desktop.forge"), PATH, Some("org.forgeos.Chooser"), "Chosen", &()).await?;
    let source: String = reply.body().deserialize()?;
    println!("{}", label(&source).ok_or("nothing was picked")?);
    Ok(())
}

/// Asks the user what to share. `Ok(None)`: nothing may be.
fn pick(app: &str, types: u32) -> Result<Option<String>, ()> {
    let mut client = broker_socket().and_then(|s| ipc::Client::connect(&s, "hearth-portal").ok()).ok_or(())?;
    match client.request(ipc::Request::Share { subject: subject(app), types }) {
        Ok(ipc::Reply::Picked(source)) => Ok(source),
        _ => Ok(None),
    }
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
fn watch(app: String, source: Option<String>) -> Option<(UnixStream, tokio::sync::oneshot::Receiver<()>)> {
    let mut client = ipc::Client::connect(&broker_socket()?, "hearth-portal").ok()?;
    client.subscribe().ok()?;
    report(&mut client, &app, true);
    let line = client.stream().try_clone().ok()?;
    let (revoked, heard) = tokio::sync::oneshot::channel();
    let name = if app.is_empty() { "local.program.hearth-portal".to_string() } else { app.clone() };
    std::thread::spawn(move || {
        while let Ok(event) = client.next_event() {
            let over = match event {
                ipc::Event::Revoked { app: gone, permission: Permission::Screen, .. } => AppId::new(&name).is_some_and(|n| n == gone),
                ipc::Event::SourceGone { source: gone } => source.as_ref() == Some(&gone),
                _ => false,
            };
            if over {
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
        _app_id: &str,
        options: HashMap<String, Value<'_>>,
    ) -> (u32, Results) {
        let Ok(options) = options
            .into_iter()
            // The streamer must not bring back an earlier choice by itself.
            .filter(|(k, _)| k != "restore_data" && k != "persist_mode")
            .map(|(k, v)| v.try_to_owned().map(|v| (k, v)))
            .collect::<Result<_, _>>()
        else {
            return (FAILED, Results::new());
        };
        self.selected.lock().unwrap().insert(session_handle, Selected { handle: handle.into(), options });
        (0, Results::new())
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
        let Some(selected) = self.selected.lock().unwrap().remove(&session_handle) else {
            return (FAILED, Results::new());
        };
        let types = selected.options.get("types").and_then(|v| v.downcast_ref::<u32>().ok()).unwrap_or(MONITOR) & (MONITOR | WINDOW);
        let app = app_id.to_string();
        let source = match tokio::task::spawn_blocking(move || pick(&app, types)).await {
            Ok(Ok(Some(source))) => Some(source),
            // No broker: the host shares as it would without us.
            Ok(Err(())) if app_id.is_empty() => None,
            _ => return (CANCELLED, Results::new()),
        };
        let told = {
            let _one = self.starting.lock().await;
            *self.chosen.lock().unwrap() = source.clone();
            let told = forward(connection, "SelectSources", &(&selected.handle, &session_handle, app_id, &selected.options)).await;
            *self.chosen.lock().unwrap() = None;
            told
        };
        if told.0 != 0 {
            return told;
        }
        let args = (handle, &session_handle, app_id, parent_window, options);
        let reply = forward(connection, "Start", &args).await;
        if reply.0 != 0 {
            return reply;
        }
        let app = app_id.to_string();
        if let Ok(Some((line, revoked))) = tokio::task::spawn_blocking(move || watch(app, source)).await {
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
        MONITOR | WINDOW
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
