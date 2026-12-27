//! Backlight brightness: read from sysfs, set through logind (no root).

use std::{
    fs::File,
    io::{Read, Seek, SeekFrom},
    path::PathBuf,
    sync::Arc,
};

use forge_ipc::{Brightness, OsdKind};
use tokio::io::{Interest, unix::AsyncFd};

use crate::{
    power::SESSION_PATH,
    state::Ctx,
    util::read_trim,
};

/// The built-in panel's backlight; firmware (acpi_video) interfaces last.
pub fn find_device() -> Option<PathBuf> {
    let mut devs: Vec<PathBuf> = std::fs::read_dir("/sys/class/backlight").ok()?.filter_map(|e| e.ok().map(|e| e.path())).collect();
    devs.sort();
    devs.sort_by_key(|d| read_trim(d.join("type")).as_deref() == Some("firmware"));
    devs.into_iter().next()
}

pub fn read() -> Brightness {
    let Some(dev) = find_device() else { return Brightness::default() };
    let level = read_trim(dev.join("actual_brightness")).or_else(|| read_trim(dev.join("brightness"))).and_then(|s| s.parse::<u64>().ok());
    let top = read_trim(dev.join("max_brightness")).and_then(|s| s.parse::<u64>().ok());
    match (level, top) {
        (Some(l), Some(t)) if t > 0 => Brightness {
            available: true,
            percent: ((l * 100 + t / 2) / t).min(100) as u32,
            device: dev.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
        },
        _ => Brightness::default(),
    }
}

/// Re-read the level; an OSD when it moved (not at start-up).
pub fn refresh(ctx: &Ctx, first: bool) {
    let now = read();
    let before = ctx.hub.read(|s| s.brightness.percent);
    let pct = now.percent;
    if ctx.hub.set(|s| &mut s.brightness, now) && !first && before != pct {
        ctx.hub.osd(OsdKind::Brightness, pct, false, "");
    }
}

/// sysfs notifies `actual_brightness` pollers when the kernel changes it.
/// Not every driver does; the stats tick re-reads while a client is listening.
pub async fn run(ctx: Arc<Ctx>) {
    refresh(&ctx, true);
    let Some(dev) = find_device() else { return };
    let Ok(file) = File::open(dev.join("actual_brightness")) else { return };
    // SAFETY: the File owns its descriptor for the AsyncFd's whole life.
    let Ok(fd) = (unsafe { AsyncFd::register_with_interest(file, Interest::PRIORITY) }) else { return };
    loop {
        let Ok(mut guard) = fd.ready(Interest::PRIORITY).await else { return };
        // Reading from the polled descriptor re-arms it.
        let mut f = fd.get_ref();
        let mut s = String::new();
        let _ = f.seek(SeekFrom::Start(0));
        let _ = f.read_to_string(&mut s);
        guard.clear_ready();
        refresh(&ctx, false);
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
}

impl Ctx {
    pub async fn set_brightness(&self, percent: u32) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let dev = find_device().ok_or("no display with adjustable brightness")?;
        let top = read_trim(dev.join("max_brightness")).and_then(|s| s.parse::<u64>().ok()).ok_or("no max_brightness")?;
        let percent = percent.clamp(1, 100) as u64;
        let raw = ((top * percent + 50) / 100).max(1) as u32;
        let name = dev.file_name().unwrap().to_string_lossy().into_owned();
        c.call_method(Some("org.freedesktop.login1"), SESSION_PATH, Some("org.freedesktop.login1.Session"), "SetBrightness", &("backlight", name.as_str(), raw))
            .await
            .map_err(|e| e.to_string())?;
        // Not every driver announces its own change: read it back soon.
        tokio::time::sleep(std::time::Duration::from_millis(80)).await;
        refresh(self, false);
        Ok(())
    }

    pub async fn change_brightness(&self, delta: i32) -> Result<(), String> {
        let now = self.hub.read(|s| s.brightness.percent) as i32;
        self.set_brightness(now.saturating_add(delta).clamp(1, 100) as u32).await
    }
}
