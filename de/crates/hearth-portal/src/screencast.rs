//! Screen and window sharing: at every start the user picks what to share in
//! the broker's question, then a process of our own (`producer.rs`), one for
//! each session, streams it through PipeWire. xdg-desktop-portal hands the
//! app a PipeWire connection that sees that one node. The session ends when
//! the app closes it, the user takes the permission back, or what is shared
//! goes away. No choice is remembered.

use std::{
    collections::HashMap,
    net::Shutdown,
    os::unix::net::UnixStream,
    process::Stdio,
    sync::{Arc, Mutex},
    time::Duration,
};

use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    process::{Child, ChildStdout, Command},
};
use touchstone::{ipc, types::{AppId, Permission}};
use zbus::{
    Connection, interface,
    object_server::SignalEmitter,
    zvariant::{ObjectPath, OwnedObjectPath, Value},
};

use crate::{CANCELLED, FAILED, Results, broker_socket};

/// The portal's source types.
const MONITOR: u32 = 1;
const WINDOW: u32 = 2;
/// Its cursor modes: none, or drawn into the picture.
const HIDDEN: u32 = 1;
const EMBEDDED: u32 = 2;

/// A share that is running: its line to the broker, and the process that
/// streams it (killed when dropped).
struct Cast {
    line: UnixStream,
    producer: Child,
}

/// The open sessions; a cast once one is running.
type Sessions = Arc<Mutex<HashMap<OwnedObjectPath, Option<Cast>>>>;

#[derive(Default)]
pub struct ScreenCast {
    sessions: Sessions,
    /// What each session selected: the source types and the cursor mode.
    selected: Mutex<HashMap<OwnedObjectPath, (u32, u32)>>,
}

/// Asks the user what to share. `None`: nothing may be, and without a broker
/// nothing is.
fn pick(app: &str, types: u32) -> Option<String> {
    let mut client = ipc::Client::connect(&broker_socket()?, "hearth-portal").ok()?;
    match client.request(ipc::Request::Share { subject: subject(app), types }) {
        Ok(ipc::Reply::Picked(source)) => source,
        _ => None,
    }
}

struct Session {
    sessions: Sessions,
    path: OwnedObjectPath,
}

/// Who the broker should hear about: the app, or (the host asking) this
/// program, which it shows as "Screen sharing".
fn subject(app: &str) -> ipc::Subject {
    if app.is_empty() { ipc::Subject::Pid(std::process::id() as i32) } else { ipc::Subject::Portal(app.to_string()) }
}

fn report(client: &mut ipc::Client, app: &str) {
    let _ = client.request(ipc::Request::InUse { subject: subject(app), permission: Permission::Screen, on: true });
}

/// Ends a session: its producer is stopped, and the broker takes the end of
/// our line to it for the end of this share.
async fn close(sessions: &Sessions, path: &OwnedObjectPath) {
    let cast = sessions.lock().unwrap().remove(path).flatten();
    let Some(Cast { line, mut producer }) = cast else { return };
    let _ = producer.kill().await;
    let _ = line.shutdown(Shutdown::Both);
}

/// Says the screen is in use and hears if that is taken back.
fn watch(app: String, source: String) -> Option<(UnixStream, tokio::sync::oneshot::Receiver<()>)> {
    let mut client = ipc::Client::connect(&broker_socket()?, "hearth-portal").ok()?;
    client.subscribe().ok()?;
    report(&mut client, &app);
    let line = client.stream().try_clone().ok()?;
    let (revoked, heard) = tokio::sync::oneshot::channel();
    let name = if app.is_empty() { "local.program.hearth-portal".to_string() } else { app.clone() };
    std::thread::spawn(move || {
        while let Ok(event) = client.next_event() {
            let over = match event {
                ipc::Event::Revoked { app: gone, permission: Permission::Screen, .. } => AppId::new(&name).is_some_and(|n| n == gone),
                ipc::Event::SourceGone { source: gone } => source == gone,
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

/// Starts the process that streams `source` and waits for its node: the
/// node's id and the picture's size.
async fn produce(source: &str, pointer: bool) -> Option<(Child, BufReader<ChildStdout>, u32, (i32, i32))> {
    // The variable is for the tests' stand-in. The compositor shows its
    // capture globals to the installed program only, whatever this says.
    let program = std::env::var_os("HEARTH_CAST_BIN").unwrap_or_else(|| "/proc/self/exe".into());
    // Named, or it shows as "exe" in a list of processes.
    let mut child = Command::new(program).arg0("hearth-portal").arg("cast").stdin(Stdio::piped()).stdout(Stdio::piped()).kill_on_drop(true).spawn().ok()?;
    let line = format!("{source} {}\n", u8::from(pointer));
    // Left open: its closing is what tells the producer that we are gone.
    child.stdin.as_mut()?.write_all(line.as_bytes()).await.ok()?;
    let mut said = BufReader::new(child.stdout.take()?);
    let mut answer = String::new();
    tokio::time::timeout(Duration::from_secs(10), said.read_line(&mut answer)).await.ok()?.ok()?;
    let mut words = answer.strip_prefix("node ")?.split_whitespace();
    let node = words.next()?.parse().ok()?;
    let size = (words.next()?.parse().ok()?, words.next()?.parse().ok()?);
    Some((child, said, node, size))
}

#[interface(name = "org.freedesktop.impl.portal.ScreenCast")]
impl ScreenCast {
    async fn create_session(
        &self,
        _handle: ObjectPath<'_>,
        session_handle: OwnedObjectPath,
        _app_id: &str,
        _options: HashMap<String, Value<'_>>,
        #[zbus(object_server)] server: &zbus::ObjectServer,
    ) -> (u32, Results) {
        self.sessions.lock().unwrap().insert(session_handle.clone(), None);
        let ours = Session { sessions: self.sessions.clone(), path: session_handle.clone() };
        match server.at(&session_handle, ours).await {
            Ok(true) => (0, Results::new()),
            _ => (FAILED, Results::new()),
        }
    }

    /// `restore_data` and `persist_mode` are not looked at: the user picks at
    /// every start.
    async fn select_sources(
        &self,
        _handle: ObjectPath<'_>,
        session_handle: OwnedObjectPath,
        _app_id: &str,
        options: HashMap<String, Value<'_>>,
    ) -> (u32, Results) {
        if !self.sessions.lock().unwrap().contains_key(&session_handle) {
            return (FAILED, Results::new());
        }
        let number = |key: &str| options.get(key).and_then(|v| v.downcast_ref::<u32>().ok());
        let types = number("types").unwrap_or(MONITOR) & (MONITOR | WINDOW);
        let cursor = number("cursor_mode").unwrap_or(HIDDEN);
        self.selected.lock().unwrap().insert(session_handle, (types, cursor));
        (0, Results::new())
    }

    async fn start(
        &self,
        _handle: ObjectPath<'_>,
        session_handle: OwnedObjectPath,
        app_id: &str,
        _parent_window: &str,
        _options: HashMap<String, Value<'_>>,
        #[zbus(connection)] connection: &Connection,
    ) -> (u32, Results) {
        let Some((types, cursor)) = self.selected.lock().unwrap().remove(&session_handle) else {
            return (FAILED, Results::new());
        };
        let app = app_id.to_string();
        let Ok(Some(source)) = tokio::task::spawn_blocking(move || pick(&app, types)).await else {
            return (CANCELLED, Results::new());
        };
        let Some((mut producer, mut said, node, size)) = produce(&source, cursor == EMBEDDED).await else {
            return (FAILED, Results::new());
        };
        let (app, shown) = (app_id.to_string(), source.clone());
        // No broker to show it or take it back: nothing is shared.
        let Ok(Some((line, revoked))) = tokio::task::spawn_blocking(move || watch(app, shown)).await else {
            return (FAILED, Results::new());
        };
        // The app may have closed the session while the user was asked.
        let unwanted = match self.sessions.lock().unwrap().get_mut(&session_handle) {
            Some(running) => {
                *running = Some(Cast { line, producer });
                None
            }
            None => Some((line, producer.start_kill())),
        };
        if let Some((line, _)) = unwanted {
            let _ = line.shutdown(Shutdown::Both);
            return (CANCELLED, Results::new());
        }
        let (connection, sessions) = (connection.clone(), self.sessions.clone());
        tokio::spawn(async move {
            // Taken back, or the producer ended: it closes its output then,
            // and says nothing on it before.
            let mut rest = Vec::new();
            tokio::select! {
                // Or the broker is gone: nothing would show the share or
                // take it back.
                _ = revoked => {}
                _ = said.read_to_end(&mut rest) => {}
            }
            // Closed by the app already: nothing left to say.
            if !sessions.lock().unwrap().contains_key(&session_handle) {
                return;
            }
            close(&sessions, &session_handle).await;
            if let Ok(ours) = connection.object_server().interface::<_, Session>(&session_handle).await {
                let _ = Session::closed(ours.signal_emitter()).await;
            }
            let _ = connection.object_server().remove::<Session, _>(&session_handle).await;
        });
        let kind = if source.starts_with("window:") { WINDOW } else { MONITOR };
        let properties: HashMap<&str, Value> = HashMap::from([("size", Value::from(size)), ("source_type", Value::from(kind))]);
        match Value::from(vec![(node, properties)]).try_to_owned() {
            Ok(streams) => (0, Results::from([("streams".to_string(), streams)])),
            Err(_) => (FAILED, Results::new()),
        }
    }

    #[zbus(property, name = "AvailableSourceTypes")]
    fn available_source_types(&self) -> u32 {
        MONITOR | WINDOW
    }

    #[zbus(property, name = "AvailableCursorModes")]
    fn available_cursor_modes(&self) -> u32 {
        HIDDEN | EMBEDDED
    }

    #[zbus(property, name = "version")]
    fn version(&self) -> u32 {
        4
    }
}

#[interface(name = "org.freedesktop.impl.portal.Session")]
impl Session {
    async fn close(&self, #[zbus(connection)] connection: &Connection) {
        close(&self.sessions, &self.path).await;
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
