//! The broker's protocol, in the manner of forge-ipc: 4-byte little-endian
//! length, then MessagePack. A client says Hello, may Subscribe, and sends
//! Requests; each gets exactly one Reply (a Check's may come much later).
//! What a connection may ask depends on which program it is (see
//! [`Role`]); events are pushed, nothing polls.
//!
//! The program is checked when its Hello is read, and Welcome then carries a
//! token every request must repeat, written by that same process (the kernel
//! says who wrote each piece). So a program can't connect, turn itself into a
//! trusted one with `exec`, and keep talking through a child.

use std::{os::unix::net::UnixStream, path::Path};

use forge_ipc::{read_frame, write_frame};
use serde::{Deserialize, Serialize};

use crate::{
    engine::{Grants, Launch, Question, Source, Use},
    log::Entry,
    store::Record,
    types::{AppId, Effect, Folder, Kind, Permission, Setting, Term},
};

pub const PROTOCOL_VERSION: u32 = 1;
/// No message here is large; anything bigger is a hostile or broken peer.
pub const MAX_FRAME: usize = 1 << 20;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Role {
    /// `touchstone run`: registers instances.
    Launcher,
    /// hearth-comp and hearth-portal: ask about clients, report use.
    Gate,
    /// hearth-shell: draws questions and the dot.
    Prompter,
    /// Temper (and Smelter's first-open sheet): changes settings.
    Admin,
}

/// Who a gate is asking about.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Subject {
    /// The instance id from the client's Wayland security context.
    Instance(String),
    /// A client's process (its socket credentials).
    Pid(i32),
    /// The app id xdg-desktop-portal passed to the backend ("" is the host).
    Portal(String),
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum Request {
    Register(Launch),
    /// The box's processes (bwrap's child and the bus proxy's).
    Ready { instance: String, pids: Vec<i32> },
    Check { subject: Subject, permission: Permission, app_words: Option<String> },
    InUse { subject: Subject, permission: Permission, on: bool },
    Locked(bool),
    Answer { question: u64, nonce: u64, allow: Option<Term> },
    Apps,
    Set { app: AppId, permission: Permission, setting: Setting },
    Stop { app: AppId, permission: Permission, close_app: bool },
    TakeEverything { app: AppId },
    SetKind { app: AppId, kind: Kind, password: Option<Secret> },
    SetFlags { app: AppId, x11: bool, userns: bool, gpu: bool },
    /// SetFlags with the user's password, for turning on x11 or userns for
    /// an app that isn't from a package.
    SetRisks { app: AppId, x11: bool, userns: bool, gpu: bool, password: Option<Secret> },
    Activity,
    ResetStore,
    /// A gate: ask the user what to share. `types` is the portal's mask
    /// (1 screens, 2 windows).
    Share { subject: Subject, types: u32 },
    /// The compositor's answer to [`Event::ListSources`].
    Sources { request: u64, sources: Vec<Source> },
    /// The prompter: allow a question that has `pick`, with this source.
    Choose { question: u64, nonce: u64, source: String },
    /// The compositor: that window or screen is gone.
    SourceGone { source: String },
    /// Admin: the app is being removed; drop its record. Refused while it
    /// runs in a box. Answered with [`Reply::Forgotten`].
    Forget { app: AppId },
}

/// A password on its way to the check; never printed, wiped when dropped.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub struct Secret(pub Vec<u8>);

impl std::fmt::Debug for Secret {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Secret(..)")
    }
}

impl Drop for Secret {
    fn drop(&mut self) {
        for b in self.0.iter_mut() {
            // SAFETY: a valid byte of our own vector.
            unsafe { std::ptr::write_volatile(b, 0) };
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AppState {
    pub app: AppId,
    pub record: Record,
    pub running: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum Reply {
    Ok,
    Registered { instance: String, grants: Grants },
    Decision(bool),
    Apps { apps: Vec<AppState>, store_broken: Option<String> },
    Changed(Effect),
    Activity(Vec<Entry>),
    /// What was picked for [`Request::Share`]; `None`: nothing is shared.
    Picked(Option<String>),
    /// The record is gone. The app's own data is not: `data_kept` is its
    /// box's home folder, if there is one, to be offered for deletion.
    Forgotten { data_kept: Option<String> },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum Event {
    /// To the prompter.
    Ask(Question),
    /// To the prompter: take that question down.
    Withdrawn(u64),
    /// To the prompter and admin: everything in use now.
    InUse(Vec<Use>),
    /// To gates: stop this app's streams of this.
    Revoked { app: AppId, permission: Permission, instances: Vec<String> },
    /// To a launcher: take this folder out of the box now.
    Detach(Folder),
    /// To a launcher: close the app.
    Close,
    /// To admin: settings changed.
    Changed,
    /// To gates: the user is about to be asked; the compositor says what
    /// there is, with [`Request::Sources`].
    ListSources { request: u64, types: u32 },
    /// To gates: the user picked what to share, for the portal with this
    /// process id; sent before the portal hears it.
    Shared { pid: i32 },
    /// To gates: stop sharing that. To the prompter: a picker it has up
    /// offered it, and it can't be chosen any more.
    SourceGone { source: String },
    /// To the prompter: an app asked to share, and there was no list to pick
    /// from in time; nothing was shared.
    ShareFailed,
}

#[derive(Debug, PartialEq, Serialize, Deserialize)]
pub enum ClientMsg {
    Hello { name: String, version: u32 },
    Subscribe,
    Request { id: u32, token: u64, req: Request },
}

#[derive(Debug, PartialEq, Serialize, Deserialize)]
pub enum ServerMsg {
    Welcome { version: u32, token: u64 },
    Reply { id: u32, result: Result<Reply, String> },
    Event(Event),
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Ipc(#[from] forge_ipc::IpcError),
    #[error("{0}")]
    Refused(String),
    #[error("the broker speaks another version")]
    Version,
}

/// A simple blocking client.
pub struct Client {
    stream: UnixStream,
    next: u32,
    token: u64,
    pub backlog: Vec<Event>,
}

impl Client {
    pub fn connect(path: &Path, name: &str) -> Result<Client, Error> {
        let mut stream = UnixStream::connect(path).map_err(forge_ipc::IpcError::from)?;
        write_frame(&mut stream, &ClientMsg::Hello { name: name.into(), version: PROTOCOL_VERSION })?;
        match read_frame::<_, ServerMsg>(&mut stream)? {
            ServerMsg::Welcome { version: PROTOCOL_VERSION, token } => Ok(Client { stream, next: 1, token, backlog: Vec::new() }),
            _ => Err(Error::Version),
        }
    }

    pub fn subscribe(&mut self) -> Result<(), Error> {
        Ok(write_frame(&mut self.stream, &ClientMsg::Subscribe)?)
    }

    /// Sends without waiting; the reply's id comes back.
    pub fn send(&mut self, req: Request) -> Result<u32, Error> {
        let id = self.next;
        self.next = self.next.wrapping_add(1);
        write_frame(&mut self.stream, &ClientMsg::Request { id, token: self.token, req })?;
        Ok(id)
    }

    pub fn wait(&mut self, id: u32) -> Result<Reply, Error> {
        loop {
            match read_frame::<_, ServerMsg>(&mut self.stream)? {
                ServerMsg::Reply { id: got, result } if got == id => return result.map_err(Error::Refused),
                ServerMsg::Event(e) => self.backlog.push(e),
                _ => {}
            }
        }
    }

    pub fn request(&mut self, req: Request) -> Result<Reply, Error> {
        let id = self.send(req)?;
        self.wait(id)
    }

    pub fn next_event(&mut self) -> Result<Event, Error> {
        if !self.backlog.is_empty() {
            return Ok(self.backlog.remove(0));
        }
        loop {
            if let ServerMsg::Event(e) = read_frame::<_, ServerMsg>(&mut self.stream)? {
                return Ok(e);
            }
        }
    }

    pub fn stream(&self) -> &UnixStream {
        &self.stream
    }
}
