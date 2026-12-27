//! Length-prefixed MessagePack frames, for blocking and non-blocking use.

use std::{
    io::{Read, Write},
    os::unix::net::UnixStream,
    path::Path,
};

use serde::{Serialize, de::DeserializeOwned};

use crate::{ClientMsg, PROTOCOL_VERSION, Reply, Request, ServerMsg};

/// Frames bigger than this are refused (a broken or hostile peer).
pub const MAX_FRAME: usize = 16 * 1024 * 1024;

#[derive(Debug, thiserror::Error)]
pub enum IpcError {
    #[error("io: {0}")]
    Io(#[from] std::io::Error),
    #[error("encode: {0}")]
    Encode(#[from] rmp_serde::encode::Error),
    #[error("decode: {0}")]
    Decode(#[from] rmp_serde::decode::Error),
    #[error("frame too large ({0} bytes)")]
    TooLarge(usize),
    #[error("server error: {0}")]
    Server(String),
    #[error("protocol: {0}")]
    Protocol(String),
}

/// One message as a frame (length + MessagePack).
pub fn encode<T: Serialize>(msg: &T) -> Result<Vec<u8>, IpcError> {
    let body = rmp_serde::to_vec_named(msg)?;
    let mut out = Vec::with_capacity(body.len() + 4);
    out.extend_from_slice(&(body.len() as u32).to_le_bytes());
    out.extend_from_slice(&body);
    Ok(out)
}

/// A frame's body back into a message.
pub fn decode<T: DeserializeOwned>(body: &[u8]) -> Result<T, IpcError> {
    Ok(rmp_serde::from_slice(body)?)
}

pub fn write_frame<W: Write, T: Serialize>(w: &mut W, msg: &T) -> Result<(), IpcError> {
    w.write_all(&encode(msg)?)?;
    w.flush()?;
    Ok(())
}

pub fn read_frame<R: Read, T: DeserializeOwned>(r: &mut R) -> Result<T, IpcError> {
    let mut len = [0u8; 4];
    r.read_exact(&mut len)?;
    let len = u32::from_le_bytes(len) as usize;
    if len > MAX_FRAME {
        return Err(IpcError::TooLarge(len));
    }
    let mut body = vec![0u8; len];
    r.read_exact(&mut body)?;
    decode(&body)
}

/// Collects bytes from a non-blocking socket and hands back whole frames.
#[derive(Default)]
pub struct FrameDecoder {
    buf: Vec<u8>,
}

impl FrameDecoder {
    pub fn push(&mut self, bytes: &[u8]) {
        self.buf.extend_from_slice(bytes);
    }

    /// The next whole message, if one has arrived.
    pub fn next<T: DeserializeOwned>(&mut self) -> Option<Result<T, IpcError>> {
        if self.buf.len() < 4 {
            return None;
        }
        let len = u32::from_le_bytes(self.buf[..4].try_into().unwrap()) as usize;
        if len > MAX_FRAME {
            self.buf.clear();
            return Some(Err(IpcError::TooLarge(len)));
        }
        if self.buf.len() < 4 + len {
            return None;
        }
        let out = decode(&self.buf[4..4 + len]);
        self.buf.drain(..4 + len);
        Some(out)
    }
}

/// A simple blocking client: for hearthctl, tests and the bridge's threads.
pub struct Client {
    stream: UnixStream,
    next_id: u32,
    /// Events that arrived while waiting for a reply.
    pub backlog: Vec<crate::Event>,
}

impl Client {
    pub fn connect(path: &Path, name: &str) -> Result<Self, IpcError> {
        let mut stream = UnixStream::connect(path)?;
        write_frame(&mut stream, &ClientMsg::Hello { name: name.into(), version: PROTOCOL_VERSION })?;
        match read_frame::<_, ServerMsg>(&mut stream)? {
            ServerMsg::Welcome { version, .. } if version == PROTOCOL_VERSION => {}
            ServerMsg::Welcome { version, .. } => {
                return Err(IpcError::Protocol(format!("server speaks v{version}, we speak v{PROTOCOL_VERSION}")));
            }
            other => return Err(IpcError::Protocol(format!("expected Welcome, got {other:?}"))),
        }
        Ok(Client { stream, next_id: 1, backlog: Vec::new() })
    }

    /// Ask for events from now on.
    pub fn subscribe(&mut self) -> Result<(), IpcError> {
        write_frame(&mut self.stream, &ClientMsg::Subscribe)
    }

    /// Send a request and wait for its reply.
    pub fn request(&mut self, req: Request) -> Result<Reply, IpcError> {
        let id = self.next_id;
        self.next_id = self.next_id.wrapping_add(1);
        write_frame(&mut self.stream, &ClientMsg::Request { id, req })?;
        loop {
            match read_frame::<_, ServerMsg>(&mut self.stream)? {
                ServerMsg::Reply { id: got, result } if got == id => {
                    return result.map_err(IpcError::Server);
                }
                ServerMsg::Event(ev) => self.backlog.push(ev),
                _ => {}
            }
        }
    }

    /// Wait for the next event (backlog first).
    pub fn next_event(&mut self) -> Result<crate::Event, IpcError> {
        if !self.backlog.is_empty() {
            return Ok(self.backlog.remove(0));
        }
        loop {
            if let ServerMsg::Event(ev) = read_frame::<_, ServerMsg>(&mut self.stream)? {
                return Ok(ev);
            }
        }
    }

    pub fn stream(&self) -> &UnixStream {
        &self.stream
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::*;

    #[test]
    fn roundtrip_through_decoder() {
        let msgs = vec![
            ServerMsg::Event(Event::Workspaces { active: 2, workspaces: vec![Workspace { id: 2, name: "2".into(), active: true, windows: 3, tiling: false, output: None }] }),
            ServerMsg::Reply { id: 7, result: Ok(Reply::Ok) },
            ServerMsg::Reply { id: 8, result: Err("nope".into()) },
        ];
        let mut bytes = Vec::new();
        for m in &msgs {
            bytes.extend(encode(m).unwrap());
        }
        let mut dec = FrameDecoder::default();
        let mut out = Vec::new();
        // Feed one byte at a time: frames must survive arbitrary splits.
        for b in bytes {
            dec.push(&[b]);
            while let Some(m) = dec.next::<ServerMsg>() {
                out.push(m.unwrap());
            }
        }
        assert_eq!(out, msgs);
    }

    #[test]
    fn request_roundtrip() {
        let r = ClientMsg::Request { id: 1, req: Request::Snap { window: None, edge: SnapEdge::Left } };
        let f = encode(&r).unwrap();
        let back: ClientMsg = decode(&f[4..]).unwrap();
        assert_eq!(back, r);
    }
}
