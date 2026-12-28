//! Sound for a box: playback always, recording only with the microphone.
//!
//! The box never gets the PulseAudio or PipeWire socket. It gets this one,
//! which speaks the PulseAudio protocol to the app and forwards only what is
//! on the list below. Nothing is left to the sound server's own judgement:
//! it would let any client record what the speakers play, see and kill other
//! apps' streams and load modules.
//!
//! - playing: the app's own streams, their volume, the list of speakers;
//! - recording: refused unless the broker says the app may use the
//!   microphone, and then only from a source that is not a monitor of a
//!   speaker (checked with the server at that moment) and never another
//!   app's stream;
//! - shared memory and passed descriptors are turned off, so every byte goes
//!   through here;
//! - properties that steer the sound graph (`node.*`, `target.*`, …) are
//!   removed, and the app's id is ours, not what it claims.

use std::{
    collections::{HashMap, HashSet},
    io::{self, Read, Write},
    net::Shutdown,
    os::unix::net::{UnixListener, UnixStream},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
        mpsc,
    },
    time::Duration,
};

/// Asks whether the app may record now, and hears when it starts and stops.
pub trait Microphone: Send + Sync {
    fn allowed(&self) -> bool;
    fn in_use(&self, on: bool);
}

/// No microphone, ever.
pub struct NoMicrophone;

impl Microphone for NoMicrophone {
    fn allowed(&self) -> bool {
        false
    }
    fn in_use(&self, _: bool) {}
}

const MAX_FRAME: usize = 4 << 20;
const MAX_CLIENTS: usize = 32;
/// Commands of one connection still waiting for the server's answer.
const MAX_PENDING: usize = 4096;
const COMMAND: u32 = u32::MAX;
const INVALID: u32 = u32::MAX;
/// Tags from here up are our own questions to the server.
const OURS: u32 = 0xFFFF_0000;

mod cmd {
    pub const ERROR: u32 = 0;
    pub const REPLY: u32 = 2;
    pub const CREATE_PLAYBACK: u32 = 3;
    pub const DELETE_PLAYBACK: u32 = 4;
    pub const CREATE_RECORD: u32 = 5;
    pub const DELETE_RECORD: u32 = 6;
    pub const AUTH: u32 = 8;
    pub const SET_CLIENT_NAME: u32 = 9;
    pub const GET_SOURCE_INFO: u32 = 23;
    pub const GET_SINK_INPUT_INFO: u32 = 29;
    pub const SET_SINK_INPUT_VOLUME: u32 = 37;
    pub const PLAYBACK_STREAM_KILLED: u32 = 64;
    pub const SUBSCRIBE_EVENT: u32 = 66;
    pub const SET_SINK_INPUT_MUTE: u32 = 69;
    pub const UPDATE_RECORD_PROPLIST: u32 = 80;
    pub const UPDATE_PLAYBACK_PROPLIST: u32 = 81;
    pub const UPDATE_CLIENT_PROPLIST: u32 = 82;

    /// Harmless to anyone but the app itself: auth, name, look up and list
    /// speakers, its playback streams, events.
    pub const PLAY: &[u32] = &[
        AUTH, SET_CLIENT_NAME, CREATE_PLAYBACK, DELETE_PLAYBACK, 10, 12, 14, 20, 21, 22, GET_SINK_INPUT_INFO, 35,
        SET_SINK_INPUT_VOLUME, 41, 42, 43, 46, 60, SET_SINK_INPUT_MUTE, 72, 74, UPDATE_PLAYBACK_PROPLIST,
        UPDATE_CLIENT_PROPLIST, 84, 85,
    ];
    /// Only once recording was allowed on this connection.
    pub const RECORD: &[u32] = &[DELETE_RECORD, 47, 57, 58, 59, 73, 75, UPDATE_RECORD_PROPLIST, 83];
    /// Looking at sources, which shows names only; with the microphone.
    pub const SOURCES: &[u32] = &[11, GET_SOURCE_INFO, 24];
}

// --- Tagstruct -----------------------------------------------------------------------

/// One value of a PulseAudio tagstruct, as the bytes it took.
#[derive(Debug, Clone, PartialEq)]
struct Value<'a>(&'a [u8]);

impl Value<'_> {
    fn u32(&self) -> Option<u32> {
        match self.0 {
            [b'L', a, b, c, d] => Some(u32::from_be_bytes([*a, *b, *c, *d])),
            _ => None,
        }
    }

    fn string(&self) -> Option<Option<&[u8]>> {
        match self.0 {
            [b'N'] => Some(None),
            [b't', s @ .., 0] => Some(Some(s)),
            _ => None,
        }
    }
}

/// The length of the value at the start of `b`.
fn value_len(b: &[u8]) -> Option<usize> {
    let be = |at: usize| b.get(at..at + 4).map(|x| u32::from_be_bytes([x[0], x[1], x[2], x[3]]) as usize);
    let len = match *b.first()? {
        b'N' | b'1' | b'0' => 1,
        b'B' => 2,
        b'L' | b'V' => 5,
        b'R' | b'r' | b'U' | b'T' => 9,
        b'a' => 7,
        b't' => 2 + b.get(1..)?.iter().position(|c| *c == 0)?,
        b'x' => 5 + be(1)?,
        b'm' => 2 + usize::from(*b.get(1)?),
        b'v' => 2 + 4 * usize::from(*b.get(1)?),
        b'P' => proplist(b)?.1,
        // Format info: encoding (a byte) and a proplist.
        b'f' => {
            if b.get(1) != Some(&b'B') {
                return None;
            }
            3 + proplist(b.get(3..)?)?.1
        }
        _ => return None,
    };
    (len <= b.len()).then_some(len)
}

/// A proplist's entries (key, the whole entry's bytes) and its length.
///
/// An entry is a string, a number and some bytes, and nothing else is measured:
/// a proplist in an entry's place is refused unread, so that no depth of them
/// can run the stack out.
#[allow(clippy::type_complexity)]
fn proplist(b: &[u8]) -> Option<(Vec<(&[u8], &[u8])>, usize)> {
    if b.first() != Some(&b'P') {
        return None;
    }
    let (mut at, mut entries) = (1, Vec::new());
    loop {
        match *b.get(at)? {
            b'N' => return Some((entries, at + 1)),
            b't' => {
                let key = value_len(b.get(at..)?)?;
                if b.get(at + key) != Some(&b'L') {
                    return None;
                }
                let size = value_len(b.get(at + key..)?)?;
                if b.get(at + key + size) != Some(&b'x') {
                    return None;
                }
                let data = value_len(b.get(at + key + size..)?)?;
                entries.push((&b[at + 1..at + key - 1], &b[at..at + key + size + data]));
                at += key + size + data;
            }
            _ => return None,
        }
    }
}

fn values(mut b: &[u8]) -> Option<Vec<Value<'_>>> {
    let mut out = Vec::new();
    while !b.is_empty() {
        let n = value_len(b)?;
        out.push(Value(&b[..n]));
        b = &b[n..];
    }
    Some(out)
}

fn put_u32(out: &mut Vec<u8>, v: u32) {
    out.push(b'L');
    out.extend(v.to_be_bytes());
}

fn put_string(out: &mut Vec<u8>, s: Option<&[u8]>) {
    match s {
        Some(s) => {
            out.push(b't');
            out.extend_from_slice(s);
            out.push(0);
        }
        None => out.push(b'N'),
    }
}

/// The properties an app may set; the id is replaced by ours.
fn clean_proplist(raw: &[u8], app: &str) -> Option<Vec<u8>> {
    let (entries, _) = proplist(raw)?;
    let mut out = vec![b'P'];
    for (key, entry) in entries {
        let fine = [&b"application."[..], b"media.", b"window.", b"event."].iter().any(|p| key.starts_with(p));
        if fine && !matches!(key, b"application.id" | b"media.class" | b"application.process.id") {
            out.extend_from_slice(entry);
        }
    }
    let value = [app.as_bytes(), &[0]].concat();
    put_string(&mut out, Some(b"application.id"));
    put_u32(&mut out, value.len() as u32);
    out.push(b'x');
    out.extend((value.len() as u32).to_be_bytes());
    out.extend(value);
    out.push(b'N');
    Some(out)
}

// --- Frames --------------------------------------------------------------------------

struct Frame {
    channel: u32,
    offset: u64,
    flags: u32,
    body: Vec<u8>,
}

fn read_frame(from: &mut impl Read) -> io::Result<Frame> {
    let mut head = [0u8; 20];
    from.read_exact(&mut head)?;
    let word = |i: usize| u32::from_be_bytes([head[i], head[i + 1], head[i + 2], head[i + 3]]);
    let len = word(0) as usize;
    // High flags mean shared memory, which was never agreed.
    if len > MAX_FRAME || word(16) & 0xFF00_0000 != 0 {
        return Err(io::Error::other("not an acceptable frame"));
    }
    let mut body = vec![0; len];
    from.read_exact(&mut body)?;
    Ok(Frame { channel: word(4), offset: u64::from(word(8)) << 32 | u64::from(word(12)), flags: word(16), body })
}

fn frame_bytes(channel: u32, offset: u64, flags: u32, body: &[u8]) -> Vec<u8> {
    let head = [body.len() as u32, channel, (offset >> 32) as u32, offset as u32, flags];
    head.iter().flat_map(|w| w.to_be_bytes()).chain(body.iter().copied()).collect()
}

fn command(command: u32, tag: u32, args: &[u8]) -> Vec<u8> {
    let mut body = Vec::new();
    put_u32(&mut body, command);
    put_u32(&mut body, tag);
    body.extend_from_slice(args);
    frame_bytes(COMMAND, 0, 0, &body)
}

fn refusal(tag: u32) -> Vec<u8> {
    let mut code = Vec::new();
    put_u32(&mut code, 1); // PA_ERR_ACCESS
    command(cmd::ERROR, tag, &code)
}

// --- One client ------------------------------------------------------------------------

#[derive(Default)]
struct State {
    /// This client's playback channels, each with its sink-input index.
    playback: HashMap<u32, u32>,
    /// Tags forwarded and not yet answered, with their command: a reply is
    /// only ever read as the answer to that command.
    pending: HashMap<u32, u32>,
    record_channels: HashSet<u32>,
    may_record: bool,
    /// Counted among the connections that are recording.
    reporting: bool,
}

impl State {
    fn own(&self, sink_input: u32) -> bool {
        self.playback.values().any(|i| *i == sink_input)
    }
}

struct Link {
    client: UnixStream,
    server: UnixStream,
    to_client: Mutex<UnixStream>,
    state: Mutex<State>,
}

impl Link {
    fn hang_up(&self) {
        let _ = self.client.shutdown(Shutdown::Both);
        let _ = self.server.shutdown(Shutdown::Both);
    }

    fn answer(&self, bytes: &[u8]) -> io::Result<()> {
        self.to_client.lock().unwrap().write_all(bytes)
    }
}

pub struct Proxy {
    server: PathBuf,
    app: String,
    mic: Arc<dyn Microphone>,
    links: Mutex<Vec<Arc<Link>>>,
    /// Connections recording now: "in use" until the last one stops.
    recording: Mutex<usize>,
    /// How often the microphone has been taken back.
    revoked: AtomicU64,
}

impl Proxy {
    /// Serves `listener` on its own threads; they sleep while nothing plays.
    pub fn start(listener: UnixListener, server: PathBuf, app: String, mic: Arc<dyn Microphone>) -> Arc<Proxy> {
        let proxy = Arc::new(Proxy { server, app, mic, links: Mutex::new(Vec::new()), recording: Mutex::new(0), revoked: AtomicU64::new(0) });
        let accepting = proxy.clone();
        std::thread::spawn(move || {
            for client in listener.incoming() {
                let Ok(client) = client else { break };
                if let Err(e) = accepting.serve(client) {
                    eprintln!("touchstone: sound: {e}");
                }
            }
        });
        proxy
    }

    /// The microphone was taken back: every recording ends now.
    pub fn stop_recording(&self) {
        // Counted first: a request still being decided sees it under its
        // connection's lock, or is already marked and is cut off below.
        self.revoked.fetch_add(1, Ordering::SeqCst);
        for link in self.links.lock().unwrap().iter() {
            let state = link.state.lock().unwrap();
            if state.may_record {
                link.hang_up();
            }
        }
    }

    /// This connection started or stopped recording.
    fn recorded(&self, state: &mut State, on: bool) {
        if std::mem::replace(&mut state.reporting, on) == on {
            return;
        }
        let mut count = self.recording.lock().unwrap();
        let before = *count;
        *count = if on { before + 1 } else { before.saturating_sub(1) };
        if before == 0 || *count == 0 {
            self.mic.in_use(on);
        }
    }

    fn serve(self: &Arc<Self>, client: UnixStream) -> io::Result<()> {
        let mut links = self.links.lock().unwrap();
        if links.len() >= MAX_CLIENTS {
            return Ok(());
        }
        let server = UnixStream::connect(&self.server)?;
        let link = Arc::new(Link {
            to_client: Mutex::new(client.try_clone()?),
            client,
            server,
            state: Mutex::default(),
        });
        links.push(link.clone());
        drop(links);
        let (answers, asked) = mpsc::channel();
        let back = link.clone();
        std::thread::spawn(move || {
            let _ = from_server(&back, answers);
            back.hang_up();
        });
        let proxy = self.clone();
        std::thread::spawn(move || {
            let _ = proxy.client_side(&link, asked);
            link.hang_up();
            proxy.links.lock().unwrap().retain(|l| !Arc::ptr_eq(l, &link));
            proxy.recorded(&mut link.state.lock().unwrap(), false);
        });
        Ok(())
    }

    fn client_side(&self, link: &Link, asked: mpsc::Receiver<Vec<u8>>) -> io::Result<()> {
        let mut from = link.client.try_clone()?;
        let mut to = link.server.try_clone()?;
        let mut own_tag = OURS;
        loop {
            let frame = read_frame(&mut from)?;
            if frame.channel != COMMAND {
                // Sound to be played, for a stream of its own.
                if link.state.lock().unwrap().playback.contains_key(&frame.channel) {
                    to.write_all(&frame_bytes(frame.channel, frame.offset, frame.flags, &frame.body))?;
                }
                continue;
            }
            let bad = || io::Error::other("not a command");
            let args = values(&frame.body).ok_or_else(bad)?;
            let [command_value, tag_value, rest @ ..] = &args[..] else { return Err(bad()) };
            let (Some(what), Some(tag)) = (command_value.u32(), tag_value.u32()) else { return Err(bad()) };
            if tag >= OURS {
                return Err(bad());
            }
            {
                let state = link.state.lock().unwrap();
                // Two commands under one tag: their answers couldn't be told apart.
                if state.pending.contains_key(&tag) || state.pending.len() >= MAX_PENDING {
                    return Err(bad());
                }
            }
            let forward = match what {
                cmd::CREATE_RECORD => {
                    own_tag = own_tag.wrapping_add(1).max(OURS);
                    self.record(link, &mut to, rest, own_tag, &asked)?
                }
                _ => self.permitted(link, what, rest),
            };
            let Some(args) = forward else {
                link.answer(&refusal(tag))?;
                continue;
            };
            link.state.lock().unwrap().pending.insert(tag, what);
            to.write_all(&command(what, tag, &args))?;
        }
    }

    /// The arguments to forward, or `None` to refuse.
    fn permitted(&self, link: &Link, what: u32, rest: &[Value]) -> Option<Vec<u8>> {
        let mut state = link.state.lock().unwrap();
        let listed = cmd::PLAY.contains(&what)
            || (state.may_record && cmd::RECORD.contains(&what))
            // Looking is asked for only by something that means to record.
            || (state.may_record && cmd::SOURCES.contains(&what));
        if !listed {
            return None;
        }
        let first = rest.first().and_then(Value::u32);
        match what {
            cmd::GET_SINK_INPUT_INFO | cmd::SET_SINK_INPUT_VOLUME | cmd::SET_SINK_INPUT_MUTE
                if !first.is_some_and(|i| state.own(i)) =>
            {
                return None;
            }
            cmd::DELETE_PLAYBACK => {
                state.playback.remove(&first?);
            }
            cmd::DELETE_RECORD if state.record_channels.remove(&first?) && state.record_channels.is_empty() => {
                self.recorded(&mut state, false);
            }
            _ => {}
        }
        let mut out = Vec::new();
        for (i, v) in rest.iter().enumerate() {
            if what == cmd::AUTH && i == 0 {
                // The version, without the shared memory flags.
                let version = v.u32()? & 0xFFFF;
                if version < 13 {
                    return None;
                }
                put_u32(&mut out, version);
            } else if v.0.first() == Some(&b'P') {
                out.extend(clean_proplist(v.0, &self.app)?);
            } else if v.0.first() == Some(&b'f') {
                out.extend_from_slice(&v.0[..3]);
                out.extend(clean_proplist(&v.0[3..], &self.app)?);
            } else {
                out.extend_from_slice(v.0);
            }
        }
        Some(out)
    }

    /// A recording stream: the broker, then which source it really is.
    fn record(
        &self,
        link: &Link,
        to: &mut UnixStream,
        rest: &[Value],
        tag: u32,
        asked: &mpsc::Receiver<Vec<u8>>,
    ) -> io::Result<Option<Vec<u8>>> {
        // sample spec, channel map, source index, source name, maxlength,
        // corked, fragsize, 9 switches, proplist, direct-on-input.
        let (Some(index), Some(name)) = (rest.get(2).and_then(Value::u32), rest.get(3).and_then(Value::string)) else {
            return Ok(None);
        };
        let proplist_at = rest.iter().position(|v| v.0.first() == Some(&b'P'));
        let Some(proplist_at) = proplist_at else { return Ok(None) };
        // Listening in on one other app's stream: never.
        if rest.get(proplist_at + 1).and_then(Value::u32) != Some(INVALID) {
            return Ok(None);
        }
        let taken_back = self.revoked.load(Ordering::SeqCst);
        if !self.mic.allowed() {
            return Ok(None);
        }
        // Ask the server what that source is: a speaker's monitor is not a
        // microphone.
        let mut query = Vec::new();
        put_u32(&mut query, index);
        put_string(&mut query, if index != INVALID { None } else { Some(name.unwrap_or(b"@DEFAULT_SOURCE@")) });
        to.write_all(&command(cmd::GET_SOURCE_INFO, tag, &query))?;
        let Ok(reply) = asked.recv_timeout(Duration::from_secs(5)) else { return Ok(None) };
        let Some(info) = values(&reply) else { return Ok(None) };
        // command, tag, index, name, description, spec, map, module, volume,
        // mute, monitor of sink, …
        let real = (info.first().and_then(Value::u32) == Some(cmd::REPLY) && info.get(10).and_then(Value::u32) == Some(INVALID))
            .then(|| info.get(3).and_then(Value::string).flatten())
            .flatten();
        let Some(source) = real else { return Ok(None) };
        let mut out = Vec::new();
        for (i, v) in rest.iter().enumerate() {
            match i {
                2 => put_u32(&mut out, INVALID),
                3 => put_string(&mut out, Some(source)),
                _ if v.0.first() == Some(&b'P') => match clean_proplist(v.0, &self.app) {
                    Some(p) => out.extend(p),
                    None => return Ok(None),
                },
                // Formats could carry properties of their own.
                _ if v.0.first() == Some(&b'f') => return Ok(None),
                _ => out.extend_from_slice(v.0),
            }
        }
        let mut state = link.state.lock().unwrap();
        // Taken back while the answer was on its way.
        if self.revoked.load(Ordering::SeqCst) != taken_back {
            return Ok(None);
        }
        state.may_record = true;
        self.recorded(&mut state, true);
        Ok(Some(out))
    }
}

fn from_server(link: &Link, answers: mpsc::Sender<Vec<u8>>) -> io::Result<()> {
    let mut from = link.server.try_clone()?;
    loop {
        let frame = read_frame(&mut from)?;
        let out = frame_bytes(frame.channel, frame.offset, frame.flags, &frame.body);
        if frame.channel != COMMAND {
            // Recorded sound, only for a recording that was allowed.
            if link.state.lock().unwrap().record_channels.contains(&frame.channel) {
                link.answer(&out)?;
            }
            continue;
        }
        let args = values(&frame.body).ok_or_else(|| io::Error::other("the sound server's reply"))?;
        let word = |i: usize| args.get(i).and_then(Value::u32);
        let (Some(what), Some(tag)) = (word(0), word(1)) else { continue };
        if tag >= OURS && tag != INVALID {
            let _ = answers.send(frame.body.clone());
            continue;
        }
        let mut state = link.state.lock().unwrap();
        match what {
            cmd::REPLY | cmd::ERROR => {
                // An answer to nothing that was asked is not passed on.
                let Some(asked) = state.pending.remove(&tag) else { continue };
                match (what, asked) {
                    (cmd::REPLY, cmd::CREATE_PLAYBACK) => {
                        if let (Some(channel), Some(index)) = (word(2), word(3)) {
                            state.playback.insert(channel, index);
                        }
                    }
                    (cmd::REPLY, cmd::CREATE_RECORD) => state.record_channels.extend(word(2)),
                    _ => {}
                }
            }
            // The server may hand its index to someone else.
            cmd::PLAYBACK_STREAM_KILLED => {
                if let Some(channel) = word(2) {
                    state.playback.remove(&channel);
                }
            }
            cmd::SUBSCRIBE_EVENT => {
                let (Some(event), Some(index)) = (word(2), word(3)) else { continue };
                // Speakers, the server and cards; other apps' streams are
                // none of its business.
                let fine = match event & 0x0F {
                    0 | 7 | 9 => true,
                    1 => state.may_record,
                    2 => state.own(index),
                    _ => false,
                };
                if !fine {
                    continue;
                }
            }
            _ => {}
        }
        drop(state);
        link.answer(&out)?;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn steering_properties_are_removed_and_the_id_is_ours() {
        let entry = |k: &str, v: &str| {
            let mut e = Vec::new();
            put_string(&mut e, Some(k.as_bytes()));
            put_u32(&mut e, v.len() as u32 + 1);
            e.push(b'x');
            e.extend((v.len() as u32 + 1).to_be_bytes());
            e.extend(v.as_bytes());
            e.push(0);
            e
        };
        let mut raw = vec![b'P'];
        for (k, v) in [("media.name", "song"), ("node.target", "x"), ("target.object", "y"), ("media.class", "Audio/Sink"), ("application.id", "org.other.app"), ("stream.capture.sink", "true")] {
            raw.extend(entry(k, v));
        }
        raw.push(b'N');
        let out = clean_proplist(&raw, "org.x.mine").unwrap();
        let keys: Vec<&[u8]> = proplist(&out).unwrap().0.iter().map(|e| e.0).collect();
        assert_eq!(keys, [&b"media.name"[..], b"application.id"]);
        assert!(out.windows(10).any(|w| w == b"org.x.mine") && !out.windows(5).any(|w| w == b"other"));
    }

    fn words(words: &[u32]) -> Vec<u8> {
        let mut out = Vec::new();
        words.iter().for_each(|w| put_u32(&mut out, *w));
        out
    }

    /// The command, tag and first argument of the next frame.
    fn next(from: &mut UnixStream) -> io::Result<(u32, u32, Option<u32>)> {
        let frame = read_frame(from)?;
        let args = values(&frame.body).unwrap();
        Ok((args[0].u32().unwrap(), args[1].u32().unwrap(), args.get(2).and_then(Value::u32)))
    }

    /// A filter in front of a scripted server: the client, and the server's end.
    fn rig(name: &str) -> (UnixStream, UnixStream) {
        let dir = std::env::temp_dir().join(format!("ts-audio-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let listener = UnixListener::bind(dir.join("server")).unwrap();
        let ours = UnixListener::bind(dir.join("box")).unwrap();
        Proxy::start(ours, dir.join("server"), "org.x.app".into(), Arc::new(NoMicrophone));
        let client = UnixStream::connect(dir.join("box")).unwrap();
        let server = listener.accept().unwrap().0;
        for s in [&client, &server] {
            s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        }
        std::fs::remove_dir_all(dir).unwrap();
        (client, server)
    }

    #[test]
    fn a_refused_playback_does_not_lend_its_tag_to_another_reply() {
        let (mut client, mut server) = rig("error");
        // The server refuses a stream.
        client.write_all(&command(cmd::CREATE_PLAYBACK, 1, &[])).unwrap();
        assert_eq!(next(&mut server).unwrap().1, 1);
        server.write_all(&command(cmd::ERROR, 1, &words(&[3]))).unwrap();
        assert_eq!(next(&mut client).unwrap().0, cmd::ERROR);
        // The same tag for a question whose answer looks like (channel, index).
        client.write_all(&command(20, 1, &[])).unwrap();
        next(&mut server).unwrap();
        server.write_all(&command(cmd::REPLY, 1, &words(&[0, 777]))).unwrap();
        assert_eq!(next(&mut client).unwrap().0, cmd::REPLY);
        // 777 is someone else's stream, and stays so.
        client.write_all(&command(cmd::SET_SINK_INPUT_VOLUME, 2, &words(&[777]))).unwrap();
        assert_eq!(next(&mut client).unwrap(), (cmd::ERROR, 2, Some(1)));
        // A stream the server did make is the app's own.
        client.write_all(&command(cmd::CREATE_PLAYBACK, 3, &[])).unwrap();
        assert_eq!(next(&mut server).unwrap().1, 3, "the refused command reached the server");
        server.write_all(&command(cmd::REPLY, 3, &words(&[0, 5]))).unwrap();
        next(&mut client).unwrap();
        client.write_all(&command(cmd::SET_SINK_INPUT_VOLUME, 4, &words(&[5]))).unwrap();
        assert_eq!(next(&mut server).unwrap(), (cmd::SET_SINK_INPUT_VOLUME, 4, Some(5)));
    }

    #[test]
    fn a_tag_still_waiting_is_not_taken_twice() {
        let (mut client, mut server) = rig("twice");
        client.write_all(&command(cmd::CREATE_PLAYBACK, 1, &[])).unwrap();
        next(&mut server).unwrap();
        client.write_all(&command(20, 1, &[])).unwrap();
        // Hung up, with nothing more forwarded.
        assert!(next(&mut server).is_err());
        assert!(next(&mut client).is_err());
    }

    #[test]
    fn proplists_in_proplists_are_refused_and_the_client_hung_up_on() {
        // 3 MB of them, in each place an entry has: a stack frame each.
        for open in [&b"Pt\0"[..], b"Pt\0L\0\0\0\0"] {
            let deep = open.repeat(3 * (1 << 20) / open.len());
            assert!(values(&deep).is_none());
            let (mut client, mut server) = rig("deep");
            client.write_all(&command(cmd::UPDATE_CLIENT_PROPLIST, 1, &deep)).unwrap();
            assert!(next(&mut server).is_err(), "nothing forwarded");
            assert!(next(&mut client).is_err(), "hung up");
        }
    }

    #[test]
    fn broken_or_endless_values_are_refused() {
        for bad in [&b"t no end"[..], b"x\xff\xff\xff\xff", b"v\x09\0", b"P t", b"?", b"L\0"] {
            assert!(values(bad).is_none(), "{bad:?}");
        }
        assert_eq!(values(b"L\0\0\0\x07N1").unwrap().len(), 3);
    }
}
