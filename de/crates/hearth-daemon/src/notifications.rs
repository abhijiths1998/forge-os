//! org.freedesktop.Notifications (spec 1.2) and the notification history.

use std::{collections::HashMap, path::PathBuf, sync::Arc, sync::atomic::Ordering};

use forge_ipc::{Event, Notification, NotificationAction};
use zbus::{interface, zvariant::{OwnedValue, Structure}};

use crate::{
    state::{Ctx, Hub},
    util::{now_ms, runtime_forge_dir},
};

pub const PATH: &str = "/org/freedesktop/Notifications";
pub const NAME: &str = "org.freedesktop.Notifications";
const HISTORY_CAP: usize = 100;

// NotificationClosed reasons.
pub const DISMISSED: u32 = 2;
pub const CLOSED: u32 = 3;

pub struct Notifications {
    pub ctx: Arc<Ctx>,
}

fn image_path(id: u32) -> PathBuf {
    runtime_forge_dir().join(format!("notif-{id}.png"))
}

/// Raw `(iiibiiay)` image data to a PNG file.
pub fn write_png(path: &std::path::Path, width: i32, height: i32, rowstride: i32, bits: i32, channels: i32, data: &[u8]) -> Result<(), String> {
    if bits != 8 || width <= 0 || height <= 0 || !(3..=4).contains(&channels) {
        return Err("unsupported image format".into());
    }
    let (w, h, c) = (width as usize, height as usize, channels as usize);
    let stride = rowstride.max(0) as usize;
    if stride < w * c || data.len() < stride * (h - 1) + w * c || w * h > 4096 * 4096 {
        return Err("bad image data".into());
    }
    let mut pixels = Vec::with_capacity(w * h * c);
    for row in 0..h {
        pixels.extend_from_slice(&data[row * stride..row * stride + w * c]);
    }
    std::fs::create_dir_all(path.parent().unwrap()).map_err(|e| e.to_string())?;
    let file = std::fs::File::create(path).map_err(|e| e.to_string())?;
    let mut enc = png::Encoder::new(std::io::BufWriter::new(file), width as u32, height as u32);
    enc.set_color(if c == 4 { png::ColorType::Rgba } else { png::ColorType::Rgb });
    enc.set_depth(png::BitDepth::Eight);
    enc.write_header().and_then(|mut w| w.write_image_data(&pixels)).map_err(|e| e.to_string())
}

fn hint_image(id: u32, hints: &HashMap<String, OwnedValue>) -> Option<String> {
    for key in ["image-path", "image_path"] {
        if let Some(Ok(p)) = hints.get(key).map(|v| v.downcast_ref::<&str>())
            && !p.is_empty()
        {
            return Some(p.strip_prefix("file://").unwrap_or(p).to_string());
        }
    }
    for key in ["image-data", "image_data", "icon_data"] {
        let Some(v) = hints.get(key) else { continue };
        let Ok(s) = v.downcast_ref::<&Structure>() else { continue };
        let f = s.fields();
        if f.len() != 7 {
            continue;
        }
        let ints: Vec<i32> = [0, 1, 2, 4, 5].iter().filter_map(|&i| f[i].downcast_ref::<i32>().ok()).collect();
        let Ok(data) = Vec::<u8>::try_from(f[6].try_clone().ok()?) else { continue };
        if ints.len() != 5 {
            continue;
        }
        let path = image_path(id);
        match write_png(&path, ints[0], ints[1], ints[2], ints[3], ints[4], &data) {
            Ok(()) => return Some(path.to_string_lossy().into_owned()),
            Err(e) => tracing::debug!("notification image: {e}"),
        }
    }
    None
}

/// A notification from the desktop itself (low battery and the like).
pub fn post(hub: &Hub, summary: &str, body: &str, urgency: u32) -> u32 {
    let id = hub.next_notification_id.fetch_add(1, Ordering::Relaxed);
    let n = Notification {
        id,
        app_name: "Forge".into(),
        app_icon: String::new(),
        summary: summary.into(),
        body: body.into(),
        actions: vec![],
        urgency,
        time_ms: now_ms(),
        timeout_ms: -1,
        image: None,
    };
    let (n, popup) = store(hub, n, false);
    if popup {
        hub.emit(Event::Notification { notification: n });
    }
    id
}

/// Add or replace a notification in the history; returns it and whether it
/// should pop up.
pub fn store(hub: &Hub, mut n: Notification, transient: bool) -> (Notification, bool) {
    let popup = !hub.read(|s| s.dnd) || n.urgency >= 2;
    let stored = n.clone();
    hub.modify(|s| {
        s.notifications.retain(|x| x.id != n.id);
        if !transient {
            s.notifications.insert(0, stored);
            s.notifications.truncate(HISTORY_CAP);
        }
    });
    n.time_ms = n.time_ms.max(0);
    (n, popup)
}

impl Ctx {
    pub async fn emit_closed(&self, id: u32, reason: u32) {
        self.hub.emit(Event::NotificationClosed { id });
        let _ = self.session.emit_signal(None::<&str>, PATH, NAME, "NotificationClosed", &(id, reason)).await;
    }

    /// Remove from history (and the image file); false if it wasn't there.
    fn forget(&self, id: u32) -> bool {
        let _ = std::fs::remove_file(image_path(id));
        self.hub.modify(|s| {
            let n = s.notifications.len();
            s.notifications.retain(|x| x.id != id);
            s.notifications.len() != n
        })
    }

    pub async fn close_notification(&self, id: u32, reason: u32) {
        self.forget(id);
        self.emit_closed(id, reason).await;
    }

    pub async fn notification_action(&self, id: u32, key: &str) -> Result<(), String> {
        let exists = self.hub.read(|s| s.notifications.iter().any(|n| n.id == id));
        if !exists {
            return Err("no such notification".into());
        }
        self.session.emit_signal(None::<&str>, PATH, NAME, "ActionInvoked", &(id, key)).await.map_err(|e| e.to_string())?;
        self.close_notification(id, DISMISSED).await;
        Ok(())
    }

    pub async fn clear_notifications(&self) {
        let ids: Vec<u32> = self.hub.read(|s| s.notifications.iter().map(|n| n.id).collect());
        for id in ids {
            self.close_notification(id, DISMISSED).await;
        }
    }
}

#[interface(name = "org.freedesktop.Notifications")]
impl Notifications {
    #[allow(clippy::too_many_arguments)]
    async fn notify(
        &self,
        app_name: String,
        replaces_id: u32,
        app_icon: String,
        summary: String,
        body: String,
        actions: Vec<String>,
        hints: HashMap<String, OwnedValue>,
        expire_timeout: i32,
    ) -> u32 {
        let hub = &self.ctx.hub;
        let exists = replaces_id != 0 && hub.read(|s| s.notifications.iter().any(|n| n.id == replaces_id));
        let id = if exists { replaces_id } else { hub.next_notification_id.fetch_add(1, Ordering::Relaxed) };
        let urgency = hints.get("urgency").and_then(|v| v.downcast_ref::<u8>().ok()).map_or(1, |u| u.min(2) as u32);
        let transient = hints.get("transient").and_then(|v| v.downcast_ref::<bool>().ok()).unwrap_or(false);
        let image = hint_image(id, &hints).or_else(|| app_icon.starts_with('/').then(|| app_icon.clone()));
        let actions = actions.as_chunks::<2>().0.iter().map(|p| NotificationAction { key: p[0].clone(), label: p[1].clone() }).collect();
        let n = Notification {
            id,
            app_name,
            app_icon,
            summary,
            body,
            actions,
            urgency,
            time_ms: now_ms(),
            timeout_ms: expire_timeout,
            image,
        };
        let (n, popup) = store(hub, n, transient);
        if popup {
            hub.emit(Event::Notification { notification: n });
        }
        id
    }

    async fn close_notification(&self, id: u32) {
        self.ctx.close_notification(id, CLOSED).await;
    }

    fn get_capabilities(&self) -> Vec<&'static str> {
        vec!["body", "body-markup", "actions", "icon-static", "persistence"]
    }

    fn get_server_information(&self) -> (&'static str, &'static str, &'static str, &'static str) {
        ("Forge", "Forge OS", env!("CARGO_PKG_VERSION"), "1.2")
    }
}

/// Remove stale image files from an earlier run.
pub fn clean_images() {
    if let Ok(d) = std::fs::read_dir(runtime_forge_dir()) {
        for e in d.flatten() {
            let n = e.file_name().to_string_lossy().into_owned();
            if n.starts_with("notif-") && n.ends_with(".png") {
                let _ = std::fs::remove_file(e.path());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn n(id: u32, urgency: u32) -> Notification {
        Notification { id, app_name: "t".into(), app_icon: "".into(), summary: "s".into(), body: "".into(), actions: vec![], urgency, time_ms: 1, timeout_ms: -1, image: None }
    }

    #[test]
    fn history_cap_replace_and_dnd() {
        let hub = Hub::new();
        for i in 1..=120 {
            store(&hub, n(i, 1), false);
        }
        assert_eq!(hub.read(|s| s.notifications.len()), HISTORY_CAP);
        assert_eq!(hub.read(|s| s.notifications[0].id), 120);
        store(&hub, n(50, 1), false);
        assert_eq!(hub.read(|s| s.notifications[0].id), 50);
        assert_eq!(hub.read(|s| s.notifications.iter().filter(|x| x.id == 50).count()), 1);
        hub.set(|s| &mut s.dnd, true);
        assert!(!store(&hub, n(200, 1), false).1);
        assert!(store(&hub, n(201, 2), false).1);
    }

    #[test]
    fn png_written() {
        let p = std::env::temp_dir().join(format!("hearth-daemon-test-{}.png", std::process::id()));
        write_png(&p, 2, 2, 8, 16, 4, &[0u8; 16]).unwrap_err();
        let data = vec![200u8; 8 * 2];
        write_png(&p, 2, 2, 8, 8, 4, &data).unwrap();
        assert!(std::fs::read(&p).unwrap().starts_with(&[0x89, b'P', b'N', b'G']));
        let _ = std::fs::remove_file(p);
    }
}
