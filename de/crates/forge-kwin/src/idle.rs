//! Idle: KWin's ext-idle-notify tells us when nobody has typed or moved for a
//! while (and when they're back), so nothing here wakes up in between. KWin
//! holds the notifications off while something inhibits idle (video players,
//! games); fullscreen windows and Keep awake are held off by app.rs, which
//! simply asks for no timers. What happens at each deadline is app.rs's too.

use std::{os::unix::ffi::OsStrExt, path::PathBuf};

use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::UnixStream,
    sync::watch,
};

use crate::{
    app::Shared,
    testinput::{string, words},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Stage {
    Lock,
    ScreenOff,
    Suspend,
}

/// Seconds for lock, screen off and suspend; 0 is never.
pub type Timers = (u32, u32, u32);

const REGISTRY: u32 = 2;
const SYNC: u32 = 3;
const SEAT: u32 = 4;
const NOTIFIER: u32 = 5;

/// One connection to KWin: it lasts until KWin goes away.
struct Wire {
    stream: UnixStream,
    buffer: Vec<u8>,
    next_id: u32,
    /// Live notifications.
    armed: Vec<(u32, Stage)>,
}

impl Wire {
    async fn send(&mut self, object: u32, opcode: u16, args: &[u8]) -> std::io::Result<()> {
        let mut msg = words(&[object, ((args.len() as u32 + 8) << 16) | opcode as u32]);
        msg.extend_from_slice(args);
        self.stream.write_all(&msg).await
    }

    /// The next message; cancel safe (what's read stays in the buffer).
    async fn next(&mut self) -> std::io::Result<(u32, u16, Vec<u8>)> {
        loop {
            if self.buffer.len() >= 8 {
                let word = |i: usize| u32::from_le_bytes(self.buffer[i..i + 4].try_into().unwrap_or_default());
                let (object, head) = (word(0), word(4));
                let size = (head >> 16) as usize;
                if size < 8 {
                    return Err(std::io::Error::other("bad Wayland message"));
                }
                if self.buffer.len() >= size {
                    let body = self.buffer[8..size].to_vec();
                    self.buffer.drain(..size);
                    return Ok((object, head as u16, body));
                }
            }
            if self.stream.read_buf(&mut self.buffer).await? == 0 {
                return Err(std::io::ErrorKind::UnexpectedEof.into());
            }
        }
    }

    async fn connect() -> std::io::Result<Wire> {
        let name = std::env::var_os("WAYLAND_DISPLAY").unwrap_or_else(|| "wayland-0".into());
        let runtime = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").unwrap_or_default());
        let stream = UnixStream::connect(runtime.join(name)).await?;
        let mut me = Wire { stream, buffer: Vec::with_capacity(4096), next_id: NOTIFIER + 1, armed: Vec::new() };
        me.send(1, 1, &words(&[REGISTRY])).await?;
        me.send(1, 0, &words(&[SYNC])).await?;
        let (mut seat, mut notifier) = (None, None);
        loop {
            let (object, opcode, body) = me.next().await?;
            if object == SYNC {
                break;
            }
            // wl_registry.global(name, interface, version)
            if object == REGISTRY && opcode == 0 && body.len() > 8 {
                let word = |i: usize| u32::from_le_bytes(body[i..i + 4].try_into().unwrap_or_default());
                let interface = body.get(8..8 + (word(4) as usize).saturating_sub(1)).unwrap_or_default();
                let found = match std::ffi::OsStr::from_bytes(interface).to_str() {
                    Some("wl_seat") => &mut seat,
                    Some("ext_idle_notifier_v1") => &mut notifier,
                    _ => continue,
                };
                found.get_or_insert(word(0));
            }
        }
        for (global, interface, id) in [(seat, "wl_seat", SEAT), (notifier, "ext_idle_notifier_v1", NOTIFIER)] {
            let global = global.ok_or_else(|| std::io::Error::other(format!("KWin has no {interface}")))?;
            let mut bind = words(&[global]);
            string(&mut bind, interface);
            bind.extend(words(&[1, id]));
            me.send(REGISTRY, 0, &bind).await?;
        }
        Ok(me)
    }

    /// Replaces the notifications; their countdowns start now.
    async fn arm(&mut self, (lock, off, suspend): Timers) -> std::io::Result<()> {
        for (id, _) in std::mem::take(&mut self.armed) {
            self.send(id, 0, &[]).await?;
        }
        for (secs, stage) in [(lock, Stage::Lock), (off, Stage::ScreenOff), (suspend, Stage::Suspend)] {
            if secs == 0 {
                continue;
            }
            let id = self.next_id;
            self.next_id += 1;
            self.send(NOTIFIER, 1, &words(&[id, secs.saturating_mul(1000), SEAT])).await?;
            self.armed.push((id, stage));
        }
        Ok(())
    }
}

async fn session(app: &Shared, timers: &mut watch::Receiver<Timers>) -> std::io::Result<()> {
    let mut wire = Wire::connect().await?;
    let t = *timers.borrow_and_update();
    wire.arm(t).await?;
    tracing::info!("idle timers {t:?}");
    loop {
        tokio::select! {
            changed = timers.changed() => {
                if changed.is_err() {
                    return Ok(());
                }
                let t = *timers.borrow_and_update();
                wire.arm(t).await?;
                tracing::info!("idle timers {t:?}");
            }
            message = wire.next() => {
                let (object, opcode, _) = message?;
                if object == 1 && opcode == 0 {
                    return Err(std::io::Error::other("Wayland protocol error"));
                }
                if let Some(&(_, stage)) = wire.armed.iter().find(|(id, _)| *id == object) {
                    // idled, resumed. Handled on the side: locking and
                    // suspending take a while, and input must still be seen.
                    let app = app.clone();
                    if opcode == 0 {
                        tokio::spawn(async move { app.idled(stage).await });
                    } else {
                        tokio::spawn(async move { app.resumed().await });
                    }
                }
            }
        }
    }
}

/// Runs for the bridge's life, over KWin restarts.
pub async fn run(app: Shared, mut timers: watch::Receiver<Timers>) {
    loop {
        if let Err(e) = session(&app, &mut timers).await {
            tracing::debug!("idle: {e}");
        } else {
            return;
        }
        // Only after KWin went away.
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
    }
}
