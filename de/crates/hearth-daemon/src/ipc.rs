//! The unix-socket server: Hello/Subscribe/Request over forge-ipc frames.

use std::{path::Path, sync::Arc};

use forge_ipc::{ClientMsg, Event, FrameDecoder, OsdKind, PROTOCOL_VERSION, Reply, Request, ServerMsg, encode};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{UnixListener, UnixStream},
    sync::{broadcast, mpsc},
};

use crate::{audio::MAX_PERCENT, state::Ctx};

/// Bind the socket, replacing a stale one; fails if a daemon is alive there.
pub fn bind(path: &Path) -> std::io::Result<UnixListener> {
    if path.exists() {
        if std::os::unix::net::UnixStream::connect(path).is_ok() {
            return Err(std::io::Error::new(std::io::ErrorKind::AddrInUse, format!("another hearth-daemon is listening on {}", path.display())));
        }
        let _ = std::fs::remove_file(path);
    }
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let l = UnixListener::bind(path)?;
    use std::os::unix::fs::PermissionsExt;
    let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
    Ok(l)
}

pub async fn serve(ctx: Arc<Ctx>, listener: UnixListener) {
    loop {
        match listener.accept().await {
            Ok((stream, _)) => {
                tokio::spawn(client(ctx.clone(), stream));
            }
            Err(e) => {
                tracing::warn!("accept: {e}");
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            }
        }
    }
}

struct SubGuard(Arc<Ctx>);
impl Drop for SubGuard {
    fn drop(&mut self) {
        self.0.hub.subscribers.send_modify(|n| *n = n.saturating_sub(1));
    }
}

async fn send(stream: &mut UnixStream, msg: &ServerMsg) -> bool {
    match encode(msg) {
        Ok(b) => stream.write_all(&b).await.is_ok(),
        Err(e) => {
            tracing::warn!("encode: {e}");
            true
        }
    }
}

async fn client(ctx: Arc<Ctx>, mut stream: UnixStream) {
    let (reply_tx, mut reply_rx) = mpsc::unbounded_channel::<ServerMsg>();
    let mut events: Option<broadcast::Receiver<Event>> = None;
    let mut _guard = None;
    let mut dec = FrameDecoder::default();
    let mut buf = Vec::with_capacity(4096);
    loop {
        tokio::select! {
            n = stream.read_buf(&mut buf) => {
                match n {
                    Ok(0) | Err(_) => return,
                    Ok(_) => {}
                }
                dec.push(&buf);
                buf.clear();
                while let Some(m) = dec.next::<ClientMsg>() {
                    let Ok(m) = m else { return };
                    match m {
                        ClientMsg::Hello { .. } => {
                            if !send(&mut stream, &ServerMsg::Welcome { server: "hearth-daemon".into(), version: PROTOCOL_VERSION }).await { return }
                        }
                        ClientMsg::Subscribe => {
                            if events.is_none() {
                                events = Some(ctx.hub.events.subscribe());
                                ctx.hub.subscribers.send_modify(|n| *n += 1);
                                _guard = Some(SubGuard(ctx.clone()));
                            }
                            ctx.hub.forget();
                            let state = ctx.hub.snapshot();
                            if !send(&mut stream, &ServerMsg::Event(Event::Daemon { state })).await { return }
                        }
                        ClientMsg::Request { id, req } => {
                            let (ctx, tx) = (ctx.clone(), reply_tx.clone());
                            tokio::spawn(async move {
                                let result = ctx.handle(req).await;
                                let _ = tx.send(ServerMsg::Reply { id, result });
                            });
                        }
                    }
                }
            }
            Some(r) = reply_rx.recv() => {
                if !send(&mut stream, &r).await { return }
            }
            ev = async { match events.as_mut() { Some(e) => e.recv().await, None => std::future::pending().await } } => {
                let msg = match ev {
                    Ok(e) => ServerMsg::Event(e),
                    Err(broadcast::error::RecvError::Lagged(_)) => ServerMsg::Event(Event::Daemon { state: ctx.hub.snapshot() }),
                    Err(_) => return,
                };
                if !send(&mut stream, &msg).await { return }
            }
        }
    }
}

impl Ctx {
    /// A volume change that won't alter the state still shows its OSD.
    fn osd_volume_if_same(&self, before: u32, after: u32) {
        if before == after {
            let s = self.audio.latest();
            let label = s.sinks.iter().find(|d| d.default).map(|d| d.label.clone()).unwrap_or_default();
            self.hub.osd(OsdKind::Volume, after, s.sink_muted, label);
        }
    }

    pub async fn change_volume(&self, delta: i32) -> Result<(), String> {
        let now = self.audio.volume_percent() as i32;
        let target = now.saturating_add(delta).clamp(0, MAX_PERCENT as i32) as u32;
        self.audio.set_volume(target)?;
        self.osd_volume_if_same(now as u32, target);
        Ok(())
    }

    pub async fn handle(self: &Arc<Self>, req: Request) -> Result<Reply, String> {
        let req = match crate::wallpaper::handle(&self.hub, req.clone()).await {
            Some(result) => return result,
            None => req,
        };
        match req {
            Request::DaemonState => return Ok(Reply::Daemon(self.hub.snapshot())),
            Request::SetVolume { percent } => {
                let now = self.audio.volume_percent();
                let target = percent.min(MAX_PERCENT);
                self.audio.set_volume(target)?;
                self.osd_volume_if_same(now, target);
            }
            // The keys (the slider sets a level): one tick at the new volume.
            Request::ChangeVolume { delta } => {
                self.change_volume(delta).await?;
                self.hub.sound("volume");
            }
            Request::PlaySound { id, preview: true } => self.hub.preview(&id)?,
            Request::PlaySound { id, preview: false } => {
                self.hub.sound(&id);
            }
            Request::SetMuted { muted } => self.audio.set_muted(muted)?,
            Request::ToggleMute => self.audio.set_muted(!self.audio.latest().sink_muted)?,
            Request::SetMicMuted { muted } => self.audio.set_mic_muted(muted)?,
            Request::ToggleMicMute => self.audio.set_mic_muted(!self.audio.latest().source_muted)?,
            Request::SetDefaultSink { name } => self.audio.set_default_sink(&name)?,
            Request::SetBrightness { percent } => {
                let before = self.hub.read(|s| s.brightness.percent);
                self.set_brightness(percent).await?;
                self.brightness_osd_if_same(before);
            }
            Request::ChangeBrightness { delta } => {
                let before = self.hub.read(|s| s.brightness.percent);
                self.change_brightness(delta).await?;
                self.brightness_osd_if_same(before);
            }
            Request::SetPowerProfile { profile } => self.set_power_profile(&profile).await?,
            Request::SetThermalProfile { profile } => self.set_thermal_profile(&profile).await?,
            Request::SetWifi { enabled } => self.set_wifi(enabled).await?,
            Request::WifiConnect { ssid, password } => self.wifi_connect(&ssid, password.as_deref()).await?,
            Request::WifiScan => self.wifi_scan().await?,
            Request::SetBluetooth { enabled } => self.set_bluetooth(enabled).await?,
            Request::BluetoothConnect { address, connect } => self.bluetooth_connect(&address, connect).await?,
            Request::BluetoothScan { enabled } => self.bluetooth_scan(enabled).await?,
            Request::BluetoothPair { address } => self.bluetooth_pair(&address).await?,
            Request::BluetoothForget { address } => self.bluetooth_forget(&address).await?,
            Request::BluetoothTrust { address, trusted } => self.bluetooth_trust(&address, trusted).await?,
            Request::BluetoothDiscoverable { enabled } => self.bluetooth_discoverable(enabled).await?,
            Request::BluetoothRename { alias } => self.bluetooth_rename(&alias).await?,
            Request::SetDnd { enabled } => self.set_dnd(enabled).await?,
            Request::SetFocus { enabled, profile, minutes, until_ms } => {
                let (config, now) = (forge_ipc::Config::load().0, crate::focus::Now::current());
                if enabled {
                    crate::focus::start(&self.hub, &config, &now, &profile, minutes, until_ms)?;
                } else {
                    crate::focus::stop(&self.hub, &config, &now);
                }
            }
            Request::FocusRecord => return Ok(Reply::FocusRecord(self.hub.focus.totals(&crate::focus::Now::current()))),
            Request::FocusClearRecord => self.hub.focus.clear_record()?,
            Request::SetDark { enabled } => self.set_dark(enabled).await?,
            Request::Media { action } => self.media(action).await?,
            Request::NotificationDismiss { id } => self.close_notification(id, crate::notifications::DISMISSED).await,
            Request::NotificationAction { id, action } => self.notification_action(id, &action).await?,
            Request::NotificationClearAll => self.clear_notifications().await,
            Request::Power { action } => self.power(action).await?,
            _ => return Err("not a daemon request".into()),
        }
        Ok(Reply::Ok)
    }

    fn brightness_osd_if_same(&self, before: u32) {
        let now = self.hub.read(|s| s.brightness.percent);
        if now == before {
            self.hub.osd(OsdKind::Brightness, now, false, "");
        }
    }
}
