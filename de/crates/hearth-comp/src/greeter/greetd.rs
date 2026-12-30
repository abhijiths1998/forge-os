//! greetd's IPC (greetd-ipc(7): a native-endian u32 length, then JSON) and
//! the steps of one login.
//!
//! Passwords are written from, and only ever copied into, memory that is
//! wiped when it is let go. Nothing here logs a request.

use std::{
    io::{Read, Write},
    os::unix::net::UnixStream,
    path::PathBuf,
    sync::mpsc,
    time::Duration,
};

use zeroize::Zeroizing;

use crate::lock::{Outcome, faillock_wait};

/// No reply greetd sends is near this.
const MAX_REPLY: usize = 64 * 1024;
/// PAM may think for a while (a fingerprint, a slow network account).
const REPLY_WAIT: Duration = Duration::from_secs(180);

pub enum Request {
    CreateSession { username: String },
    Answer { response: Option<Zeroizing<String>> },
    StartSession { cmd: Vec<String>, env: Vec<String> },
    Cancel,
}

/// `text` as a JSON string, appended without a copy of it being left anywhere.
fn quote(out: &mut Vec<u8>, text: &str) {
    out.push(b'"');
    for &b in text.as_bytes() {
        match b {
            b'"' => out.extend_from_slice(b"\\\""),
            b'\\' => out.extend_from_slice(b"\\\\"),
            0..=0x1f => {
                const HEX: &[u8; 16] = b"0123456789abcdef";
                out.extend_from_slice(b"\\u00");
                out.push(HEX[(b >> 4) as usize]);
                out.push(HEX[(b & 15) as usize]);
            }
            _ => out.push(b),
        }
    }
    out.push(b'"');
}

fn list(out: &mut Vec<u8>, items: &[String]) {
    out.push(b'[');
    for (i, item) in items.iter().enumerate() {
        if i > 0 {
            out.push(b',');
        }
        quote(out, item);
    }
    out.push(b']');
}

impl Request {
    /// The message as it goes on the wire, length first. The buffer is made
    /// big enough at once: growing it would leave the password behind.
    pub fn encode(&self) -> Zeroizing<Vec<u8>> {
        let text = |s: &str| s.len() * 6 + 4;
        let room = 96
            + match self {
                Request::CreateSession { username } => text(username),
                Request::Answer { response } => response.as_ref().map_or(0, |r| text(r)),
                Request::StartSession { cmd, env } => cmd.iter().chain(env).map(|s| text(s)).sum(),
                Request::Cancel => 0,
            };
        let mut out = Zeroizing::new(Vec::with_capacity(room));
        out.extend_from_slice(&[0; 4]);
        match self {
            Request::CreateSession { username } => {
                out.extend_from_slice(br#"{"type":"create_session","username":"#);
                quote(&mut out, username);
            }
            Request::Answer { response } => {
                out.extend_from_slice(br#"{"type":"post_auth_message_response""#);
                if let Some(response) = response {
                    out.extend_from_slice(br#","response":"#);
                    quote(&mut out, response);
                }
            }
            Request::StartSession { cmd, env } => {
                out.extend_from_slice(br#"{"type":"start_session","cmd":"#);
                list(&mut out, cmd);
                out.extend_from_slice(br#","env":"#);
                list(&mut out, env);
            }
            Request::Cancel => out.extend_from_slice(br#"{"type":"cancel_session""#),
        }
        out.push(b'}');
        let len = (out.len() - 4) as u32;
        out[..4].copy_from_slice(&len.to_ne_bytes());
        out
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Ask {
    Visible,
    Secret,
    Info,
    Error,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Reply {
    Success,
    /// `auth`: the password (or the like) was refused.
    Error { auth: bool, description: String },
    Message { kind: Ask, text: String },
    /// The socket failed, or said something that is not greetd's protocol.
    Gone,
}

impl Reply {
    fn parse(body: &[u8]) -> Reply {
        let Ok(json) = serde_json::from_slice::<serde_json::Value>(body) else { return Reply::Gone };
        let text = |key: &str| json[key].as_str().unwrap_or_default().to_string();
        match json["type"].as_str() {
            Some("success") => Reply::Success,
            Some("error") => Reply::Error { auth: json["error_type"] == "auth_error", description: text("description") },
            Some("auth_message") => {
                let kind = match json["auth_message_type"].as_str() {
                    Some("visible") => Ask::Visible,
                    Some("secret") => Ask::Secret,
                    Some("info") => Ask::Info,
                    Some("error") => Ask::Error,
                    _ => return Reply::Gone,
                };
                Reply::Message { kind, text: text("auth_message") }
            }
            _ => Reply::Gone,
        }
    }
}

fn exchange(stream: &mut UnixStream, request: &Request) -> std::io::Result<Reply> {
    stream.write_all(&request.encode())?;
    let mut len = [0; 4];
    stream.read_exact(&mut len)?;
    let len = u32::from_ne_bytes(len) as usize;
    if len > MAX_REPLY {
        return Ok(Reply::Gone);
    }
    let mut body = vec![0; len];
    stream.read_exact(&mut body)?;
    Ok(Reply::parse(&body))
}

fn connect(socket: &std::path::Path) -> std::io::Result<UnixStream> {
    let stream = UnixStream::connect(socket)?;
    stream.set_read_timeout(Some(REPLY_WAIT))?;
    stream.set_write_timeout(Some(Duration::from_secs(10)))?;
    Ok(stream)
}

/// The talk with greetd, on a thread: one request, one reply, in order.
pub struct Link {
    requests: mpsc::Sender<Request>,
}

impl Link {
    /// Fails if greetd is not there now. A connection lost later is made
    /// again for the next request.
    pub fn start(socket: PathBuf, replies: impl Fn(Reply) + Send + 'static) -> std::io::Result<Link> {
        let mut stream = Some(connect(&socket)?);
        let (requests, rx) = mpsc::channel::<Request>();
        std::thread::Builder::new().name("greetd".into()).spawn(move || {
            for request in rx {
                if stream.is_none() {
                    stream = connect(&socket).ok();
                }
                let reply = stream.as_mut().and_then(|s| exchange(s, &request).ok()).unwrap_or(Reply::Gone);
                if reply == Reply::Gone {
                    stream = None;
                }
                drop(request);
                replies(reply);
            }
        })?;
        Ok(Link { requests })
    }

    pub fn send(&self, request: Request) -> bool {
        self.requests.send(request).is_ok()
    }
}

// --- The steps of a login -----------------------------------------------------------

#[derive(Clone, Debug, Default, PartialEq, Eq)]
enum Phase {
    #[default]
    Idle,
    /// A request is out.
    Waiting,
    /// PAM asked something the user has yet to answer.
    Asking,
    Starting,
    Cancelling,
    Done,
}

/// What the screen should do next.
pub enum Step {
    Send(Request),
    /// Ask the user for this.
    Ask { prompt: String, secret: bool },
    /// PAM's own words, for the line under the field.
    Say(String),
    Refused(Outcome),
    /// Something other than a wrong password; say this.
    Failed(&'static str),
    /// The session starts once this program has gone.
    Done,
}

#[derive(Default)]
pub struct Flow {
    phase: Phase,
    /// Typed with the user's name, for the first secret PAM asks for.
    held: Option<Zeroizing<String>>,
    said: Vec<String>,
    start: (Vec<String>, Vec<String>),
}

pub const GONE: &str = "The login service is not answering";
pub const FAILED: &str = "Couldn't log in";
/// greetd cannot ask for a new password; a text login does (the VT keys work
/// on the login screen).
pub const EXPIRED: &str = "Password expired. Change it at Ctrl+Alt+F3";

impl Flow {
    /// The user can type, choose and press Enter.
    pub fn ready(&self) -> bool {
        matches!(self.phase, Phase::Idle | Phase::Asking)
    }

    pub fn asking(&self) -> bool {
        self.phase == Phase::Asking
    }

    /// Enter. `cmd` and `env` are the chosen session.
    pub fn submit(&mut self, username: &str, typed: Zeroizing<String>, cmd: Vec<String>, env: Vec<String>) -> Vec<Step> {
        self.start = (cmd, env);
        match self.phase {
            Phase::Idle => {
                self.said.clear();
                self.held = (!typed.is_empty()).then_some(typed);
                self.phase = Phase::Waiting;
                vec![Step::Send(Request::CreateSession { username: username.into() })]
            }
            Phase::Asking => {
                self.phase = Phase::Waiting;
                vec![Step::Send(Request::Answer { response: Some(typed) })]
            }
            _ => Vec::new(),
        }
    }

    /// Escape while PAM asks: the login is given up.
    pub fn cancel(&mut self) -> Vec<Step> {
        if self.phase != Phase::Asking {
            return Vec::new();
        }
        self.phase = Phase::Cancelling;
        vec![Step::Send(Request::Cancel)]
    }

    pub fn reply(&mut self, reply: Reply) -> Vec<Step> {
        if self.phase == Phase::Done {
            return Vec::new();
        }
        if reply == Reply::Gone {
            self.phase = Phase::Idle;
            self.held = None;
            return vec![Step::Failed(GONE)];
        }
        if self.phase == Phase::Cancelling {
            self.phase = Phase::Idle;
            return Vec::new();
        }
        match reply {
            Reply::Success => match self.phase {
                Phase::Waiting => {
                    self.phase = Phase::Starting;
                    self.held = None;
                    let (cmd, env) = self.start.clone();
                    vec![Step::Send(Request::StartSession { cmd, env })]
                }
                Phase::Starting => {
                    self.phase = Phase::Done;
                    vec![Step::Done]
                }
                _ => Vec::new(),
            },
            Reply::Message { kind, text } if self.phase == Phase::Waiting => match kind {
                Ask::Secret => match self.held.take() {
                    Some(password) => vec![Step::Send(Request::Answer { response: Some(password) })],
                    None => {
                        self.phase = Phase::Asking;
                        vec![Step::Ask { prompt: text, secret: true }]
                    }
                },
                Ask::Visible => {
                    self.phase = Phase::Asking;
                    vec![Step::Ask { prompt: text, secret: false }]
                }
                Ask::Info | Ask::Error => {
                    // PAM can't be made to fill memory with its remarks.
                    if self.said.len() < 16 {
                        self.said.push(text.clone());
                    }
                    vec![Step::Say(text), Step::Send(Request::Answer { response: None })]
                }
            },
            Reply::Error { auth, description } if matches!(self.phase, Phase::Waiting | Phase::Starting) => {
                self.phase = Phase::Cancelling;
                self.held = None;
                // PAM got as far as the account: the password was right.
                let step = if description.contains("NEW_AUTHTOK_REQD") {
                    Step::Failed(EXPIRED)
                } else if auth {
                    Step::Refused(faillock_wait(&self.said).map_or(Outcome::Wrong, Outcome::Wait))
                } else {
                    tracing::warn!("greetd: {description}");
                    Step::Failed(FAILED)
                };
                vec![step, Step::Send(Request::Cancel)]
            }
            _ => Vec::new(),
        }
    }
}

#[cfg(test)]
mod tests;
