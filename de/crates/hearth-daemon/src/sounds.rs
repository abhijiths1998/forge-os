//! The system's sounds: which one something that happened makes, whether it is
//! heard right now, and who plays it (libpulse, in audio.rs; tests stand in).
//!
//! Nothing here waits or polls: a sound is a file read and a stream that
//! closes itself. The files are `<id>.oga` or `<id>.wav` in one folder; an id
//! without one is silent.

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, OnceLock},
    time::{Duration, Instant},
};

use forge_ipc::{Config, Notification, config::SoundSettings};
use tokio::sync::oneshot;

use crate::{focus::Origin, picture, sndfile, state::Hub};

/// Every sound there is, by the names forge.toml and the files use.
pub const IDS: [&str; 16] = [
    "start", "shut-down", "lock", "unlock", "notification", "urgent", "alarm", "finished", "device-in", "device-out", "charger", "battery-low", "screenshot", "volume",
    "refused", "empty-bin",
];

/// Heard through Do Not Disturb, Focus and a shared screen.
const EXEMPT: [&str; 2] = ["alarm", "battery-low"];
/// What a shared screen's viewers would hear a message by.
const MESSAGES: [&str; 5] = ["notification", "urgent", "finished", "alarm", "battery-low"];
/// After waking up, things that come back are not news.
const AFTER_SLEEP: Duration = Duration::from_secs(5);

/// A sound ready to play: 16-bit little-endian samples.
#[derive(Debug, PartialEq)]
pub struct Pcm {
    pub rate: u32,
    pub channels: u8,
    pub data: Vec<u8>,
}

impl Pcm {
    pub fn length(&self) -> Duration {
        Duration::from_secs_f64(self.data.len() as f64 / (f64::from(self.rate) * f64::from(self.channels) * 2.0))
    }

    /// Quieter, the way ears count: half on the slider is a quarter of the
    /// signal. Done to the samples, so that the server's own remembered volume
    /// for event sounds stays the user's.
    fn scaled(mut self, percent: u32) -> Pcm {
        let gain = (percent.min(100) as f32 / 100.0).powi(2);
        for s in self.data.chunks_exact_mut(2) {
            let v = (f32::from(i16::from_le_bytes([s[0], s[1]])) * gain) as i16;
            s.copy_from_slice(&v.to_le_bytes());
        }
        self
    }
}

/// The longest and largest file a program may have played for its
/// notification.
const HINT_BYTES: usize = 2 << 20;
const HINT_LENGTH: Duration = Duration::from_secs(10);

/// Plain 16-bit PCM WAV, one or two channels; anything else is nothing.
pub fn wav(bytes: &[u8]) -> Option<Pcm> {
    if bytes.get(..4)? != b"RIFF" || bytes.get(8..12)? != b"WAVE" {
        return None;
    }
    let (mut at, mut form) = (12, None);
    loop {
        let id = bytes.get(at..at + 4)?;
        let size = u32::from_le_bytes(bytes.get(at + 4..at + 8)?.try_into().ok()?) as usize;
        let body = bytes.get(at + 8..(at + 8).checked_add(size)?)?;
        match id {
            b"fmt " => {
                let word = |i: usize| body.get(i..i + 2).map(|b| u16::from_le_bytes([b[0], b[1]]));
                let channels = word(2)?;
                let rate = u32::from_le_bytes(body.get(4..8)?.try_into().ok()?);
                if word(0)? != 1 || word(14)? != 16 || !(1..=2).contains(&channels) || !(8000..=96000).contains(&rate) {
                    return None;
                }
                form = Some((rate, channels as u8));
            }
            b"data" => {
                let (rate, channels) = form?;
                let whole = body.len() - body.len() % (2 * usize::from(channels));
                return (whole > 0).then(|| Pcm { rate, channels, data: body[..whole].to_vec() });
            }
            _ => {}
        }
        at += 8 + size + size % 2;
    }
}

/// A notification's `sound-file`, if it is a small local WAV.
pub fn hint_file(value: &str) -> Option<Pcm> {
    let bytes = picture::read(&picture::local(value)?)?;
    if bytes.len() > HINT_BYTES {
        return None;
    }
    wav(&bytes).filter(|p| p.length() <= HINT_LENGTH)
}

/// Which of the sounds a notification makes.
pub fn for_notification(n: &Notification, o: &Origin, rings: bool) -> &'static str {
    // A box's word for what it is counts only where Focus already believes it.
    let own = o.boxed.is_none();
    let alarm = own && (n.app_name == "Focus timer" || o.category.starts_with("alarm") || o.category.starts_with("x-forge.alarm") || o.sound == "alarm-clock-elapsed");
    if alarm || rings {
        return "alarm";
    }
    match o.sound.as_str() {
        "battery-low" | "battery-caution" if o.desktop => "battery-low",
        "complete" => "finished",
        "dialog-error" => "refused",
        _ if n.urgency >= 2 => "urgent",
        _ => "notification",
    }
}

pub trait Player: Send + Sync {
    /// Starts at once; the receiver hears when the stream is closed again (it
    /// errors if nothing could be played).
    fn play(&self, id: &'static str, pcm: Pcm) -> oneshot::Receiver<()>;
}

struct Out {
    player: Box<dyn Player>,
    folder: PathBuf,
    settings: Box<dyn Fn() -> SoundSettings + Send + Sync>,
    sharing: Box<dyn Fn() -> bool + Send + Sync>,
}

#[derive(Default)]
struct Memory {
    /// Before when each sound is not played again.
    busy: HashMap<&'static str, Instant>,
    asleep: bool,
    woke: Option<Instant>,
}

#[derive(Default)]
pub struct Sounds {
    out: OnceLock<Out>,
    memory: Mutex<Memory>,
}

/// How soon the same sound may come again. The volume step also waits for
/// itself to end: a held key never stacks them.
fn gap(id: &str) -> Duration {
    Duration::from_millis(match id {
        "volume" => 400,
        _ if MESSAGES.contains(&id) => 800,
        _ => 150,
    })
}

impl Sounds {
    pub fn connect(
        &self,
        player: Box<dyn Player>,
        folder: PathBuf,
        settings: impl Fn() -> SoundSettings + Send + Sync + 'static,
        sharing: impl Fn() -> bool + Send + Sync + 'static,
    ) {
        let _ = self.out.set(Out { player, folder, settings: Box::new(settings), sharing: Box::new(sharing) });
    }

    /// logind's PrepareForSleep.
    pub fn sleeping(&self, going: bool) {
        let mut m = self.memory.lock().unwrap();
        m.asleep = going;
        m.woke = (!going).then(Instant::now);
    }

    fn settled(&self, id: &str, m: &Memory, now: Instant) -> bool {
        if m.asleep {
            return false;
        }
        !matches!(id, "device-in" | "device-out" | "charger") || m.woke.is_none_or(|t| now.duration_since(t) >= AFTER_SLEEP)
    }
}

/// The sounds as installed: beside the program, else the system's.
pub fn folder() -> PathBuf {
    if let Some(d) = std::env::var_os("FORGE_SOUNDS") {
        return d.into();
    }
    let beside = std::env::current_exe().ok().and_then(|e| Some(e.parent()?.parent()?.join("share/forge/sounds")));
    beside.filter(|d| d.is_dir()).unwrap_or_else(|| "/usr/share/forge/sounds".into())
}

pub fn settings() -> SoundSettings {
    Config::load().0.sounds
}

/// Whether hearth-portal is streaming the screen to somebody: its producer
/// runs exactly while it does.
pub fn screen_shared() -> bool {
    let Ok(all) = std::fs::read_dir("/proc") else { return false };
    all.flatten()
        .filter(|e| e.file_name().as_encoded_bytes().first().is_some_and(u8::is_ascii_digit))
        .any(|e| std::fs::read(e.path().join("cmdline")).is_ok_and(|c| c == b"hearth-portal\0cast\0"))
}

/// Once per session, which the compositor's socket stands for: true the first
/// time it is asked about this one.
pub fn first_of_session(socket: &Path, marker: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    let Ok(m) = std::fs::metadata(socket) else { return false };
    let session = format!("{} {} {}", m.ino(), m.mtime(), m.mtime_nsec());
    if std::fs::read_to_string(marker).is_ok_and(|s| s == session) {
        return false;
    }
    if let Some(dir) = marker.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    std::fs::write(marker, session).is_ok()
}

impl Hub {
    /// Something happened: its sound, if it is to be heard now.
    pub fn sound(&self, id: &str) -> Option<oneshot::Receiver<()>> {
        self.ring(id, None)
    }

    /// As [`Hub::sound`], with a program's own file in place of ours.
    pub fn ring(&self, id: &str, file: Option<Pcm>) -> Option<oneshot::Receiver<()>> {
        let out = self.sounds.out.get()?;
        let id = *IDS.iter().find(|k| **k == id)?;
        let cfg = (out.settings)();
        if !cfg.enabled || cfg.volume == 0 || cfg.off.iter().any(|o| o == id) {
            return None;
        }
        let (quiet, muted) = self.read(|s| (s.dnd || s.focus.as_ref().is_some_and(|f| !f.on_break), s.audio.muted));
        if muted || quiet && !EXEMPT.contains(&id) {
            return None;
        }
        let now = Instant::now();
        {
            let m = self.sounds.memory.lock().unwrap();
            if !self.sounds.settled(id, &m, now) || m.busy.get(id).is_some_and(|t| now < *t) {
                return None;
            }
        }
        // Looked for only when there is something to keep quiet.
        if MESSAGES.contains(&id) && !EXEMPT.contains(&id) && (out.sharing)() {
            return None;
        }
        let pcm = file.or_else(|| load(&out.folder, id))?;
        let wait = if id == "volume" { gap(id).max(pcm.length()) } else { gap(id) };
        self.sounds.memory.lock().unwrap().busy.insert(id, now + wait);
        Some(out.player.play(id, pcm.scaled(cfg.volume)))
    }

    /// The play button in Settings: asked for, so only the volume applies.
    pub fn preview(&self, id: &str) -> Result<(), String> {
        let out = self.sounds.out.get().ok_or("no sound")?;
        let id = *IDS.iter().find(|k| **k == id).ok_or("no such sound")?;
        // No file for it: silence, as everywhere.
        if let Some(pcm) = load(&out.folder, id) {
            drop(out.player.play(id, pcm.scaled((out.settings)().volume)));
        }
        Ok(())
    }
}

fn load(folder: &Path, id: &str) -> Option<Pcm> {
    ["oga", "wav"].iter().find_map(|kind| sndfile::read(&folder.join(format!("{id}.{kind}"))))
}

/// A stand-in that notes what would have been heard.
#[cfg(test)]
pub mod fake {
    use super::*;

    #[derive(Clone, Default)]
    pub struct Heard(pub Arc<Mutex<Vec<&'static str>>>);

    impl Heard {
        pub fn take(&self) -> Vec<&'static str> {
            std::mem::take(&mut self.0.lock().unwrap())
        }
    }

    impl Player for Heard {
        fn play(&self, id: &'static str, _: Pcm) -> oneshot::Receiver<()> {
            self.0.lock().unwrap().push(id);
            oneshot::channel().1
        }
    }

    /// A plain WAV of a tenth of a second.
    pub fn tick() -> Vec<u8> {
        let samples = 800u32;
        let mut b = b"RIFF".to_vec();
        b.extend((36 + samples * 2).to_le_bytes());
        b.extend(b"WAVEfmt ");
        for word in [16u32, 1 | 1 << 16, 8000, 16000, 2 | 16 << 16] {
            b.extend(word.to_le_bytes());
        }
        b.extend(b"data");
        b.extend((samples * 2).to_le_bytes());
        b.extend((0..samples).flat_map(|i| (if i % 16 < 8 { 6000i16 } else { -6000 }).to_le_bytes()));
        b
    }

    /// A folder with a sound for every id, written once.
    pub fn folder_of_ticks() -> PathBuf {
        static MADE: OnceLock<PathBuf> = OnceLock::new();
        MADE.get_or_init(|| {
            let dir = std::env::temp_dir().join(format!("hearth-ticks-{}", std::process::id()));
            std::fs::create_dir_all(&dir).unwrap();
            for id in IDS {
                std::fs::write(dir.join(format!("{id}.wav")), tick()).unwrap();
            }
            dir
        })
        .clone()
    }

    /// Sounds go to the returned list, under `settings`; nobody is sharing
    /// unless `sharing` says.
    pub fn listen(hub: &Hub, settings: SoundSettings, sharing: bool) -> Heard {
        let heard = Heard::default();
        hub.sounds.connect(Box::new(heard.clone()), folder_of_ticks(), move || settings.clone(), move || sharing);
        heard
    }
}

#[cfg(test)]
#[path = "sounds_tests.rs"]
mod tests;
