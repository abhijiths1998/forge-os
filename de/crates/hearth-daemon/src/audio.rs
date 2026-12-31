//! Audio through libpulse (PipeWire's pulse server): an event-driven view of
//! the default sink/source and the device lists, and the setters.
//!
//! libpulse runs its own mainloop thread; its callbacks push [`Snapshot`]s
//! into a tokio channel. Setters are called from tokio tasks under the
//! mainloop lock.

use std::{
    cell::RefCell,
    collections::HashMap,
    rc::Rc,
    sync::{Arc, Mutex},
    time::Duration,
};

use forge_ipc::{AudioDevice, OsdKind};
use libpulse_binding::{
    callbacks::ListResult,
    context::{Context, FlagSet as CtxFlags, State, subscribe::InterestMaskSet},
    def::BufferAttr,
    mainloop::threaded::Mainloop as ThreadedMainloop,
    proplist::{Proplist, properties},
    sample::{Format, Spec},
    stream::{FlagSet as StreamFlags, SeekMode, State as StreamState, Stream},
    volume::{ChannelVolumes, Volume},
};
use tokio::sync::{mpsc, oneshot};

use crate::{
    sounds::{Pcm, Player},
    state::Hub,
};

const NORMAL: u32 = Volume::NORMAL.0;
/// Highest volume we set, in percent (forged allowed 150 too).
pub const MAX_PERCENT: u32 = 150;

#[derive(Clone, Default, Debug)]
pub struct Snapshot {
    pub connected: bool,
    pub default_sink: String,
    pub default_source: String,
    pub sink_volume: ChannelVolumes,
    pub sink_muted: bool,
    pub source_volume: ChannelVolumes,
    pub source_muted: bool,
    pub sinks: Vec<AudioDevice>,
    pub sources: Vec<AudioDevice>,
}

struct Pa {
    /// Sounds playing now, each gone as soon as it has been heard.
    playing: HashMap<u64, Rc<RefCell<Stream>>>,
    next: u64,
    ml: Rc<RefCell<ThreadedMainloop>>,
    ctx: Rc<RefCell<Context>>,
}

// SAFETY: the Rc's are only touched with the mainloop lock held (by the
// mainloop thread itself in callbacks, by us in `with`), so access to them
// is serialised even though they are not atomic.
unsafe impl Send for Pa {}

#[derive(Clone)]
pub struct Audio {
    pa: Option<Arc<Mutex<Pa>>>,
    latest: Arc<Mutex<Snapshot>>,
}

fn percent_of(v: &ChannelVolumes) -> u32 {
    ((v.avg().0 as u64 * 100 + NORMAL as u64 / 2) / NORMAL as u64) as u32
}

fn kind_of(bus: &str, port: &str, source: bool) -> &'static str {
    if bus == "bluetooth" {
        "bluetooth"
    } else if bus == "usb" {
        "usb"
    } else if port.contains("hdmi") {
        "hdmi"
    } else if port.contains("headphone") || port.contains("headset") {
        "headphones"
    } else if source {
        "mic"
    } else {
        "speaker"
    }
}

impl Audio {
    /// A handle that does nothing (no PulseAudio/PipeWire at all).
    pub fn none() -> Audio {
        Audio { pa: None, latest: Arc::default() }
    }

    /// Connect to the pulse server (waiting for it if it isn't up yet).
    pub fn start() -> Result<(Audio, mpsc::UnboundedReceiver<Snapshot>), String> {
        let (tx, rx) = mpsc::unbounded_channel();
        let mut ml = ThreadedMainloop::new().ok_or("no pulse mainloop")?;
        let ctx = Context::new(&ml, "hearth-daemon").ok_or("no pulse context")?;
        let ctx = Rc::new(RefCell::new(ctx));
        ml.start().map_err(|e| format!("pulse mainloop: {e}"))?;
        let ml = Rc::new(RefCell::new(ml));
        ml.borrow_mut().lock();
        {
            let ctx2 = ctx.clone();
            let tx2 = tx.clone();
            ctx.borrow_mut().set_state_callback(Some(Box::new(move || {
                // connect() calls us synchronously while it is borrowed: that is only CONNECTING.
                let Ok(c) = ctx2.try_borrow() else { return };
                let state = c.get_state();
                drop(c);
                match state {
                    State::Ready => {
                        let mut c = ctx2.borrow_mut();
                        let (cb_ctx, cb_tx) = (ctx2.clone(), tx2.clone());
                        c.set_subscribe_callback(Some(Box::new(move |_, _, _| refresh(&cb_ctx, &cb_tx))));
                        c.subscribe(InterestMaskSet::SINK | InterestMaskSet::SOURCE | InterestMaskSet::SERVER, |_| {});
                        drop(c);
                        refresh(&ctx2, &tx2);
                    }
                    State::Failed | State::Terminated => {
                        tracing::warn!("pulse connection lost");
                        let _ = tx2.send(Snapshot::default());
                    }
                    _ => {}
                }
            })));
            let connected = ctx.borrow_mut().connect(None, CtxFlags::NOFAIL, None);
            if let Err(e) = connected {
                // Freeing a loop that is running and locked never returns.
                ml.borrow_mut().unlock();
                ml.borrow_mut().stop();
                return Err(format!("pulse connect: {e}"));
            }
        }
        ml.borrow_mut().unlock();
        let pa = Pa { playing: HashMap::new(), next: 0, ml, ctx };
        Ok((Audio { pa: Some(Arc::new(Mutex::new(pa))), latest: Arc::default() }, rx))
    }

    pub fn latest(&self) -> Snapshot {
        self.latest.lock().unwrap().clone()
    }

    fn with<R>(&self, f: impl FnOnce(&mut Context) -> R) -> Result<R, String> {
        let pa = self.pa.as_ref().ok_or("no audio server")?;
        let pa = pa.lock().unwrap();
        pa.ml.borrow_mut().lock();
        let r = f(&mut pa.ctx.borrow_mut());
        pa.ml.borrow_mut().unlock();
        Ok(r)
    }

    pub fn set_volume(&self, percent: u32) -> Result<(), String> {
        let snap = self.latest();
        if snap.default_sink.is_empty() {
            return Err("no output device".into());
        }
        let v = Volume((percent.min(MAX_PERCENT) as u64 * NORMAL as u64 / 100) as u32);
        let cv = scaled(snap.sink_volume, v);
        self.with(|c| {
            c.introspect().set_sink_volume_by_name(&snap.default_sink, &cv, None);
        })
    }

    pub fn set_muted(&self, muted: bool) -> Result<(), String> {
        let name = self.latest().default_sink;
        if name.is_empty() {
            return Err("no output device".into());
        }
        self.with(|c| {
            c.introspect().set_sink_mute_by_name(&name, muted, None);
        })
    }

    pub fn set_mic_muted(&self, muted: bool) -> Result<(), String> {
        let name = self.latest().default_source;
        if name.is_empty() {
            return Err("no input device".into());
        }
        self.with(|c| {
            c.introspect().set_source_mute_by_name(&name, muted, None);
        })
    }

    pub fn set_default_sink(&self, name: &str) -> Result<(), String> {
        if !self.latest().sinks.iter().any(|s| s.name == name) {
            return Err("no such output; see audio.sinks".into());
        }
        self.with(|c| {
            c.set_default_sink(name, |_| {});
        })
    }

    pub fn volume_percent(&self) -> u32 {
        percent_of(&self.latest().sink_volume)
    }
}

impl Audio {
    /// A stream for this one sound: it says when the server has played it all.
    fn open(&self, id: &str, pcm: Pcm) -> Option<(u64, oneshot::Receiver<()>)> {
        let mut pa = self.pa.as_ref()?.lock().unwrap();
        let pa = &mut *pa;
        pa.ml.borrow_mut().lock();
        let made = stream(&mut pa.ctx.borrow_mut(), id, pcm);
        let made = made.map(|(s, done)| {
            pa.next += 1;
            pa.playing.insert(pa.next, s);
            (pa.next, done)
        });
        pa.ml.borrow_mut().unlock();
        made
    }

    fn close(&self, sound: u64) {
        let Some(pa) = &self.pa else { return };
        let mut pa = pa.lock().unwrap();
        pa.ml.borrow_mut().lock();
        if let Some(s) = pa.playing.remove(&sound) {
            // The callback holds the stream: without this it is never freed.
            s.borrow_mut().set_state_callback(None);
            let _ = s.borrow_mut().disconnect();
        }
        pa.ml.borrow_mut().unlock();
    }
}

fn stream(ctx: &mut Context, id: &str, pcm: Pcm) -> Option<(Rc<RefCell<Stream>>, oneshot::Receiver<()>)> {
    if ctx.get_state() != State::Ready {
        return None;
    }
    let spec = Spec { format: Format::S16le, rate: pcm.rate, channels: pcm.channels };
    let mut props = Proplist::new()?;
    props.set_str(properties::MEDIA_ROLE, "event").ok()?;
    props.set_str(properties::EVENT_ID, id).ok()?;
    let stream = Rc::new(RefCell::new(Stream::new_with_proplist(ctx, "Forge sound", &spec, None, &mut props)?));
    let (done, heard) = oneshot::channel();
    let mut done = Some(done);
    let (own, data) = (stream.clone(), pcm.data);
    stream.borrow_mut().set_state_callback(Some(Box::new(move || {
        // connect_playback() calls us while it is borrowed: only CREATING.
        let Ok(mut s) = own.try_borrow_mut() else { return };
        match s.get_state() {
            StreamState::Ready => {
                let Some(done) = done.take() else { return };
                if s.write(&data, None, 0, SeekMode::Relative).is_ok() {
                    let mut done = Some(done);
                    s.drain(Some(Box::new(move |_| {
                        if let Some(d) = done.take() {
                            let _ = d.send(());
                        }
                    })));
                }
            }
            StreamState::Failed | StreamState::Terminated => done = None,
            _ => {}
        }
    })));
    // A short buffer: it starts with the first few milliseconds, not after
    // two seconds of them.
    let tlength = spec.usec_to_bytes(libpulse_binding::time::MicroSeconds(40_000)) as u32;
    let attr = BufferAttr { maxlength: u32::MAX, tlength, prebuf: u32::MAX, minreq: u32::MAX, fragsize: u32::MAX };
    stream.borrow_mut().connect_playback(None, Some(&attr), StreamFlags::ADJUST_LATENCY, None, None).ok()?;
    Some((stream, heard))
}

impl Player for Audio {
    fn play(&self, id: &'static str, pcm: Pcm) -> oneshot::Receiver<()> {
        let (closed, when) = oneshot::channel();
        // A server that never answers is not waited for.
        let limit = pcm.length() + Duration::from_secs(2);
        if let Some((sound, heard)) = self.open(id, pcm) {
            let audio = self.clone();
            tokio::spawn(async move {
                let played = tokio::time::timeout(limit, heard).await;
                audio.close(sound);
                if matches!(played, Ok(Ok(()))) {
                    let _ = closed.send(());
                }
            });
        }
        when
    }
}

fn scaled(mut cv: ChannelVolumes, v: Volume) -> ChannelVolumes {
    if cv.len() == 0 {
        cv.set_len(2);
    }
    if cv.max().0 == 0 {
        let n = cv.len();
        cv.set(n, v);
    } else {
        cv.scale(v);
    }
    cv
}

/// Query the server's defaults and device lists, then send a snapshot.
fn refresh(ctx: &Rc<RefCell<Context>>, tx: &mpsc::UnboundedSender<Snapshot>) {
    let acc = Rc::new(RefCell::new(Snapshot { connected: true, ..Default::default() }));
    let (ctx1, tx1, acc1) = (ctx.clone(), tx.clone(), acc.clone());
    ctx.borrow().introspect().get_server_info(move |info| {
        {
            let mut a = acc1.borrow_mut();
            a.default_sink = info.default_sink_name.as_deref().unwrap_or_default().to_string();
            a.default_source = info.default_source_name.as_deref().unwrap_or_default().to_string();
        }
        let (ctx2, tx2, acc2) = (ctx1.clone(), tx1.clone(), acc1.clone());
        ctx1.borrow().introspect().get_sink_info_list(move |res| match res {
            ListResult::Item(s) => {
                let mut a = acc2.borrow_mut();
                let name = s.name.as_deref().unwrap_or_default().to_string();
                let port = s.active_port.as_ref();
                let port_name = port.and_then(|p| p.name.as_deref()).unwrap_or_default().to_string();
                let bus = s.proplist.get_str("device.bus").unwrap_or_default();
                let desc = s.proplist.get_str("device.description");
                let label = if bus == "bluetooth" || bus == "usb" || port.is_none() {
                    desc.or_else(|| s.description.as_deref().map(str::to_string))
                } else {
                    port.and_then(|p| p.description.as_deref().map(str::to_string))
                }
                .unwrap_or_else(|| name.clone());
                let default = name == a.default_sink;
                if default {
                    a.sink_volume = s.volume;
                    a.sink_muted = s.mute;
                }
                a.sinks.push(AudioDevice { kind: kind_of(&bus, &port_name, false).into(), name, label, default });
            }
            ListResult::End | ListResult::Error => {
                let (ctx3, tx3, acc3) = (ctx2.clone(), tx2.clone(), acc2.clone());
                ctx2.borrow().introspect().get_source_info_list(move |res| match res {
                    ListResult::Item(s) => {
                        if s.monitor_of_sink.is_some() {
                            return;
                        }
                        let mut a = acc3.borrow_mut();
                        let name = s.name.as_deref().unwrap_or_default().to_string();
                        let port = s.active_port.as_ref();
                        let port_name = port.and_then(|p| p.name.as_deref()).unwrap_or_default().to_string();
                        let bus = s.proplist.get_str("device.bus").unwrap_or_default();
                        let label = s
                            .proplist
                            .get_str("device.description")
                            .or_else(|| s.description.as_deref().map(str::to_string))
                            .unwrap_or_else(|| name.clone());
                        let default = name == a.default_source;
                        if default {
                            a.source_volume = s.volume;
                            a.source_muted = s.mute;
                        }
                        a.sources.push(AudioDevice { kind: kind_of(&bus, &port_name, true).into(), name, label, default });
                    }
                    ListResult::End | ListResult::Error => {
                        let _ = tx3.send(acc3.borrow().clone());
                        let _ = &ctx3;
                    }
                });
            }
        });
    });
}

/// Apply a snapshot to the hub; volume/mute changes of the default devices
/// raise an OSD (not the first snapshot, not a switch of default device).
pub fn apply(hub: &Hub, audio: &Audio, snap: Snapshot, first: &mut bool) {
    let prev = std::mem::replace(&mut *audio.latest.lock().unwrap(), snap.clone());
    let vol = percent_of(&snap.sink_volume);
    let mic = percent_of(&snap.source_volume);
    hub.set(
        |s| &mut s.audio,
        forge_ipc::Audio {
            available: snap.connected,
            volume: vol,
            muted: snap.sink_muted,
            mic_volume: mic,
            mic_muted: snap.source_muted,
            sinks: snap.sinks.clone(),
            sources: snap.sources.clone(),
        },
    );
    if !*first && snap.connected && prev.connected {
        if prev.default_sink == snap.default_sink && (percent_of(&prev.sink_volume) != vol || prev.sink_muted != snap.sink_muted) {
            let label = snap.sinks.iter().find(|d| d.default).map(|d| d.label.clone()).unwrap_or_default();
            hub.osd(OsdKind::Volume, vol, snap.sink_muted, label);
        }
        if prev.default_source == snap.default_source && (percent_of(&prev.source_volume) != mic || prev.source_muted != snap.source_muted) {
            let label = snap.sources.iter().find(|d| d.default).map(|d| d.label.clone()).unwrap_or_default();
            hub.osd(OsdKind::Mic, mic, snap.source_muted, label);
        }
    }
    *first = false;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kinds() {
        assert_eq!(kind_of("", "hdmi-output-0", false), "hdmi");
        assert_eq!(kind_of("bluetooth", "", false), "bluetooth");
        assert_eq!(kind_of("", "analog-output-headphones", false), "headphones");
        assert_eq!(kind_of("", "analog-input-mic", true), "mic");
    }

    #[test]
    fn scale_from_zero() {
        let mut cv = ChannelVolumes::default();
        cv.set_len(2);
        let out = scaled(cv, Volume(NORMAL / 2));
        assert_eq!(percent_of(&out), 50);
    }
}
