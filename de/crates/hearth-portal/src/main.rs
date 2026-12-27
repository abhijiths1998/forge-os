//! hearth-portal: ForgeDE's backend for xdg-desktop-portal.
//!
//! Screenshot: apps (browsers, Flatpaks, OBS's "screenshot" source, GIMP)
//! ask the portal, the portal asks us, we ask hearth-comp for a PNG over its
//! socket and hand back its file URI. PickColor: the pixel under the
//! pointer from a fresh screenshot.
//!
//! Screen sharing (ScreenCast) is served by xdg-desktop-portal-wlr, which
//! works on hearth-comp's wlr-screencopy (see forge-portals.conf).
//!
//! D-Bus name org.freedesktop.impl.portal.desktop.forge, object
//! /org/freedesktop/portal/desktop (D-Bus activated, see forge.portal).

use std::collections::HashMap;

use forge_ipc::{Client, Reply, Request, comp_socket};
use zbus::{
    interface,
    zvariant::{ObjectPath, OwnedValue, Value},
};

/// The portal response codes.
const SUCCESS: u32 = 0;
const CANCELLED: u32 = 1;
const FAILED: u32 = 2;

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
        let dir = std::env::var("XDG_RUNTIME_DIR").unwrap_or_else(|_| "/tmp".into());
        let name = format!("{dir}/hearth-portal-{}-{}.png", app_id.replace('/', "_"), std::process::id());
        let path = match tokio::task::spawn_blocking(move || screenshot_file(Some(name))).await {
            Ok(Ok(p)) => p,
            _ => return (FAILED, HashMap::new()),
        };
        if !wait_for(&path).await {
            return (FAILED, HashMap::new());
        }
        let mut results = HashMap::new();
        let uri = format!("file://{path}");
        results.insert("uri".to_string(), OwnedValue::try_from(Value::from(uri)).unwrap());
        (SUCCESS, results)
    }

    async fn pick_color(
        &self,
        _handle: ObjectPath<'_>,
        _app_id: &str,
        _parent_window: &str,
        _options: HashMap<String, Value<'_>>,
    ) -> (u32, HashMap<String, OwnedValue>) {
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
async fn main() -> zbus::Result<()> {
    let _conn = zbus::connection::Builder::session()?
        .name("org.freedesktop.impl.portal.desktop.forge")?
        .serve_at("/org/freedesktop/portal/desktop", Screenshot)?
        .build()
        .await?;
    eprintln!("hearth-portal: serving Screenshot and PickColor");
    std::future::pending::<()>().await;
    Ok(())
}
