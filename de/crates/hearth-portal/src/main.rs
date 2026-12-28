//! hearth-portal: Hearth's backend for xdg-desktop-portal.
//!
//! Every question about an app goes to the permission broker (touchstone).
//! An app with a name is refused when the broker isn't there.
//!
//! - Access: the portal's "allow this?" for the camera and location. Other
//!   dialogs, and the host's, go to the GTK backend as before.
//! - Screenshot and PickColor: the broker first, then hearth-comp takes a PNG.
//! - ScreenCast (`screencast.rs`): the user picks a screen or window in the
//!   broker's question, then xdg-desktop-portal-wlr streams it.
//!
//! D-Bus name org.freedesktop.impl.portal.desktop.forge, object
//! /org/freedesktop/portal/desktop (D-Bus activated, see forge.portal).

mod screencast;

use std::collections::HashMap;

use forge_ipc::{Client, Reply, Request, comp_socket};
use touchstone::{ipc, types::Permission};
use zbus::{
    interface,
    zvariant::{ObjectPath, OwnedValue, Value},
};

/// The portal response codes.
const SUCCESS: u32 = 0;
const CANCELLED: u32 = 1;
const FAILED: u32 = 2;

type Results = HashMap<String, OwnedValue>;

fn broker_socket() -> Option<std::path::PathBuf> {
    touchstone::Paths::from_env().map(|p| p.socket())
}

/// What the broker says, which may take as long as the question is up. No
/// broker: the host may, an app with a name may not.
async fn may(app_id: &str, permission: Permission) -> bool {
    let subject = ipc::Subject::Portal(app_id.to_string());
    let check = ipc::Request::Check { subject, permission, app_words: None };
    let answer = tokio::task::spawn_blocking(move || {
        let socket = broker_socket()?;
        ipc::Client::connect(&socket, "hearth-portal").and_then(|mut c| c.request(check)).ok()
    })
    .await;
    match answer {
        Ok(Some(reply)) => reply == ipc::Reply::Decision(true),
        _ => app_id.is_empty(),
    }
}

/// The portal's own note of this app and the camera becomes "ask": the broker
/// is the record, so "only this once" stays once.
async fn keep_asking(connection: zbus::Connection, app: String) {
    // The portal writes its note after our reply.
    for wait in [300, 1500] {
        tokio::time::sleep(std::time::Duration::from_millis(wait)).await;
        let _ = connection
            .call_method(
                Some("org.freedesktop.impl.portal.PermissionStore"),
                "/org/freedesktop/impl/portal/PermissionStore",
                Some("org.freedesktop.impl.portal.PermissionStore"),
                "SetPermission",
                &("devices", true, "camera", app.as_str(), &["ask"][..]),
            )
            .await;
    }
}

struct Access;

#[interface(name = "org.freedesktop.impl.portal.Access")]
impl Access {
    #[allow(clippy::too_many_arguments)]
    async fn access_dialog(
        &self,
        handle: ObjectPath<'_>,
        app_id: &str,
        parent_window: &str,
        title: &str,
        subtitle: &str,
        body: &str,
        options: HashMap<String, Value<'_>>,
        #[zbus(connection)] connection: &zbus::Connection,
    ) -> (u32, Results) {
        // The icon says what is asked, in every language.
        let icon = options.get("icon").and_then(|v| v.downcast_ref::<&str>().ok()).unwrap_or_default();
        let permission = match icon {
            "camera-web-symbolic" => Some(Permission::Camera),
            "find-location-symbolic" => Some(Permission::Location),
            // The screenshot itself asks, every time.
            "applets-screenshooter-symbolic" if !app_id.is_empty() => return (SUCCESS, Results::new()),
            _ => None,
        };
        match permission {
            Some(permission) if !app_id.is_empty() => {
                let allowed = may(app_id, permission).await;
                if permission == Permission::Camera {
                    tokio::spawn(keep_asking(connection.clone(), app_id.to_string()));
                }
                (if allowed { SUCCESS } else { CANCELLED }, Results::new())
            }
            _ => {
                let args = (handle, app_id, parent_window, title, subtitle, body, options);
                let reply = connection
                    .call_method(
                        Some("org.freedesktop.impl.portal.desktop.gtk"),
                        "/org/freedesktop/portal/desktop",
                        Some("org.freedesktop.impl.portal.Access"),
                        "AccessDialog",
                        &args,
                    )
                    .await;
                reply.and_then(|r| r.body().deserialize::<(u32, Results)>()).unwrap_or((FAILED, Results::new()))
            }
        }
    }
}

fn screenshot_file(path: Option<String>) -> Result<String, String> {
    let mut c = Client::connect(&comp_socket(), "hearth-portal").map_err(|e| e.to_string())?;
    match c.request(Request::Screenshot { path, region: None, window: None }).map_err(|e| e.to_string())? {
        Reply::Path(p) => Ok(p),
        other => Err(format!("unexpected reply {other:?}")),
    }
}

/// The compositor saves on its next frame; wait for the file to appear.
async fn wait_for(path: &str) -> bool {
    for _ in 0..50 {
        if std::fs::metadata(path).map(|m| m.len() > 0).unwrap_or(false) {
            tokio::time::sleep(std::time::Duration::from_millis(30)).await;
            return true;
        }
        tokio::time::sleep(std::time::Duration::from_millis(40)).await;
    }
    false
}

struct Screenshot;

#[interface(name = "org.freedesktop.impl.portal.Screenshot")]
impl Screenshot {
    async fn screenshot(
        &self,
        _handle: ObjectPath<'_>,
        app_id: &str,
        _parent_window: &str,
        _options: HashMap<String, Value<'_>>,
    ) -> (u32, HashMap<String, OwnedValue>) {
        if !may(app_id, Permission::Screen).await {
            return (CANCELLED, HashMap::new());
        }
        let dir = std::env::var("XDG_RUNTIME_DIR").unwrap_or_else(|_| "/tmp".into());
        let name = format!("{dir}/hearth-portal-{}-{}.png", app_id.replace('/', "_"), std::process::id());
        let path = match tokio::task::spawn_blocking(move || screenshot_file(Some(name))).await {
            Ok(Ok(p)) => p,
            _ => return (FAILED, HashMap::new()),
        };
        if !wait_for(&path).await {
            return (FAILED, HashMap::new());
        }
        // The user's screen: nobody else's to read.
        let _ = std::fs::set_permissions(&path, std::os::unix::fs::PermissionsExt::from_mode(0o600));
        let mut results = HashMap::new();
        let uri = format!("file://{path}");
        results.insert("uri".to_string(), OwnedValue::try_from(Value::from(uri)).unwrap());
        (SUCCESS, results)
    }

    async fn pick_color(
        &self,
        _handle: ObjectPath<'_>,
        app_id: &str,
        _parent_window: &str,
        _options: HashMap<String, Value<'_>>,
    ) -> (u32, HashMap<String, OwnedValue>) {
        if !may(app_id, Permission::Screen).await {
            return (CANCELLED, HashMap::new());
        }
        // The pixel under the pointer: the compositor's state has no pointer
        // position, so take the screen's centre pixel of a fresh capture as
        // a fallback when no picker UI is available.
        let dir = std::env::var("XDG_RUNTIME_DIR").unwrap_or_else(|_| "/tmp".into());
        let name = format!("{dir}/hearth-portal-color.png");
        let path = match tokio::task::spawn_blocking(move || screenshot_file(Some(name))).await {
            Ok(Ok(p)) => p,
            _ => return (FAILED, HashMap::new()),
        };
        if !wait_for(&path).await {
            return (FAILED, HashMap::new());
        }
        let Some((r, g, b)) = centre_pixel(&path) else { return (CANCELLED, HashMap::new()) };
        let _ = std::fs::remove_file(&path);
        let mut results = HashMap::new();
        let colour = (r as f64 / 255.0, g as f64 / 255.0, b as f64 / 255.0);
        results.insert("color".to_string(), OwnedValue::try_from(Value::from(colour)).unwrap());
        (SUCCESS, results)
    }

    #[zbus(property, name = "version")]
    fn version(&self) -> u32 {
        2
    }
}

fn centre_pixel(path: &str) -> Option<(u8, u8, u8)> {
    let decoder = png::Decoder::new(std::io::BufReader::new(std::fs::File::open(path).ok()?));
    let mut reader = decoder.read_info().ok()?;
    let mut buf = vec![0; reader.output_buffer_size()];
    let info = reader.next_frame(&mut buf).ok()?;
    let ch = info.color_type.samples();
    let (x, y) = (info.width as usize / 2, info.height as usize / 2);
    let i = (y * info.width as usize + x) * ch;
    Some((buf[i], *buf.get(i + 1)?, *buf.get(i + 2)?))
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::args().nth(1).as_deref() == Some("choose") {
        return screencast::choose().await;
    }
    let cast = screencast::ScreenCast::default();
    let _conn = zbus::connection::Builder::session()?
        .name("org.freedesktop.impl.portal.desktop.forge")?
        .serve_at("/org/freedesktop/portal/desktop", Screenshot)?
        .serve_at("/org/freedesktop/portal/desktop", Access)?
        .serve_at("/org/freedesktop/portal/desktop", cast.chooser())?
        .serve_at("/org/freedesktop/portal/desktop", cast)?
        .build()
        .await?;
    eprintln!("hearth-portal: serving Access, Screenshot and ScreenCast");
    std::future::pending::<()>().await;
    Ok(())
}
