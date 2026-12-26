//! Ollama on this computer, and only there: a small HTTP/1.1 client over a
//! loopback socket, with the streamed answer read line by line.

use std::{
    io::{Read, Write},
    net::{Ipv4Addr, Ipv6Addr, Shutdown, SocketAddr, TcpStream},
    sync::Mutex,
    time::Duration,
};

use serde_json::Value;

/// The loopback address a host setting names ("127.0.0.1:11434",
/// "http://localhost"), or None if it points anywhere else.
pub fn local_address(host: &str) -> Option<SocketAddr> {
    let h = host.trim();
    let h = match h.split_once("://") {
        Some((scheme, rest)) if scheme.eq_ignore_ascii_case("http") => rest,
        Some(_) => return None,
        None => h,
    };
    let h = h.trim_end_matches('/');
    if h.contains(['/', '@', '?', '#', ' ']) {
        return None;
    }
    let (name, port) = if let Some(rest) = h.strip_prefix('[') {
        let (name, after) = rest.split_once(']')?;
        (name, after.strip_prefix(':').or(after.is_empty().then_some("")) ?)
    } else if h.matches(':').count() > 1 {
        (h, "")
    } else {
        h.split_once(':').unwrap_or((h, ""))
    };
    let port = if port.is_empty() { 11434 } else { port.parse().ok()? };
    // "localhost" is not looked up, so nothing can point it elsewhere.
    let ip = if name.is_empty() || name.eq_ignore_ascii_case("localhost") {
        Ipv4Addr::LOCALHOST.into()
    } else if let Ok(v4) = name.parse::<Ipv4Addr>() {
        // 0.0.0.0 is how a server is told to listen: reach it on loopback.
        match v4 {
            v if v.is_unspecified() => Ipv4Addr::LOCALHOST.into(),
            v if v.is_loopback() => v.into(),
            _ => return None,
        }
    } else {
        name.parse::<Ipv6Addr>().ok().filter(Ipv6Addr::is_loopback)?.into()
    };
    Some(SocketAddr::new(ip, port))
}

/// Takes the bytes of a response as they come and gives back the body's lines.
#[derive(Default)]
pub struct Stream {
    pub status: Option<u16>,
    buffer: Vec<u8>,
    chunked: bool,
    /// Bytes left of the chunk being read.
    left: usize,
    line: Vec<u8>,
    pub ended: bool,
}

impl Stream {
    pub fn push(&mut self, bytes: &[u8]) -> Result<Vec<String>, String> {
        self.buffer.extend_from_slice(bytes);
        let mut lines = Vec::new();
        if self.status.is_none() {
            let Some(end) = find(&self.buffer, b"\r\n\r\n") else {
                return if self.buffer.len() > 65536 { Err("not an HTTP answer".into()) } else { Ok(lines) };
            };
            let head = String::from_utf8_lossy(&self.buffer[..end]).to_lowercase();
            self.status = head.split_whitespace().nth(1).and_then(|s| s.parse().ok());
            if !head.starts_with("http/") || self.status.is_none() {
                return Err("not an HTTP answer".into());
            }
            self.chunked = head.contains("transfer-encoding: chunked");
            self.buffer.drain(..end + 4);
        }
        while !self.ended && !self.buffer.is_empty() {
            if !self.chunked {
                let all = std::mem::take(&mut self.buffer);
                self.body(&all, &mut lines)?;
            } else if self.left > 0 {
                let n = self.left.min(self.buffer.len());
                let part: Vec<u8> = self.buffer.drain(..n).collect();
                self.left -= n;
                self.body(&part, &mut lines)?;
            } else {
                // The line end after a chunk, then the next one's size.
                let skip = self.buffer.iter().take_while(|b| **b == b'\r' || **b == b'\n').count();
                self.buffer.drain(..skip);
                let Some(end) = find(&self.buffer, b"\r\n") else { break };
                let size = String::from_utf8_lossy(&self.buffer[..end]).into_owned();
                self.left = usize::from_str_radix(size.split(';').next().unwrap_or("").trim(), 16).map_err(|_| "bad chunk")?;
                self.buffer.drain(..end + 2);
                self.ended = self.left == 0;
            }
        }
        Ok(lines)
    }

    fn body(&mut self, bytes: &[u8], lines: &mut Vec<String>) -> Result<(), String> {
        for &b in bytes {
            if b == b'\n' {
                if !self.line.is_empty() {
                    lines.push(String::from_utf8_lossy(&std::mem::take(&mut self.line)).into_owned());
                }
            } else if self.line.len() < 1 << 20 {
                self.line.push(b);
            } else {
                return Err("an answer line too long".into());
            }
        }
        Ok(())
    }

    /// What is left when the connection closes (a body with no last newline).
    pub fn rest(&mut self) -> Option<String> {
        (!self.line.is_empty()).then(|| String::from_utf8_lossy(&std::mem::take(&mut self.line)).into_owned())
    }
}

fn find(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).position(|w| w == needle)
}

/// The one request that can be stopped: the newest question or download.
pub struct Cancel {
    state: Mutex<(u64, Option<TcpStream>)>,
}

impl Cancel {
    pub const fn new() -> Self {
        Cancel { state: Mutex::new((0, None)) }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, (u64, Option<TcpStream>)> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Stops requests older than `seq`, and ones not yet sent. Ollama stops
    /// working when the connection goes.
    pub fn cancel(&self, seq: u64) {
        let mut s = self.lock();
        if seq >= s.0 {
            s.0 = seq;
            if let Some(c) = s.1.take() {
                let _ = c.shutdown(Shutdown::Both);
            }
        }
    }

    pub fn current(&self, seq: u64) -> bool {
        self.lock().0 <= seq
    }

    fn hold(&self, seq: u64, stream: &TcpStream) -> Result<(), String> {
        let mut s = self.lock();
        if seq < s.0 {
            return Err("stopped".into());
        }
        s.0 = seq;
        s.1 = stream.try_clone().ok();
        Ok(())
    }
}

fn send(address: SocketAddr, method: &str, path: &str, body: &str, timeout: Duration) -> std::io::Result<TcpStream> {
    let mut s = TcpStream::connect_timeout(&address, Duration::from_secs(2))?;
    s.set_read_timeout(Some(timeout))?;
    s.set_write_timeout(Some(Duration::from_secs(5)))?;
    write!(
        s,
        "{method} {path} HTTP/1.1\r\nHost: {address}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )?;
    Ok(s)
}

/// Runs a request and gives each line of the answer to `line`. An error
/// status gives Ollama's own message.
fn lines(mut s: TcpStream, mut line: impl FnMut(Value) -> Result<(), String>) -> Result<(), String> {
    let mut stream = Stream::default();
    let mut buf = [0u8; 8192];
    let mut failed = String::new();
    loop {
        let n = s.read(&mut buf).map_err(|e| if e.kind() == std::io::ErrorKind::WouldBlock { "it took too long".to_string() } else { e.to_string() })?;
        let mut got = stream.push(&buf[..n])?;
        if n == 0 || stream.ended {
            got.extend(stream.rest());
        }
        for l in got {
            let v: Value = serde_json::from_str(&l).map_err(|_| "it answered with something else".to_string())?;
            if let Some(e) = v["error"].as_str() {
                return Err(e.to_string());
            }
            if stream.status == Some(200) {
                line(v)?;
            } else {
                failed = l;
            }
        }
        if n == 0 || stream.ended {
            break;
        }
    }
    match stream.status {
        Some(200) => Ok(()),
        Some(code) => Err(format!("it answered {code} {failed}").trim().to_string()),
        None => Err("it closed the connection".into()),
    }
}

/// A short request whose answer is one JSON value.
pub fn call(address: SocketAddr, method: &str, path: &str, body: &str) -> Result<Value, String> {
    let s = send(address, method, path, body, Duration::from_secs(5)).map_err(|e| e.to_string())?;
    let mut out = Value::Null;
    lines(s, |v| {
        out = v;
        Ok(())
    })?;
    Ok(out)
}

/// A streamed request: each JSON line, until it ends or `cancel` stops it.
pub fn stream(
    address: SocketAddr,
    path: &str,
    body: &str,
    cancel: &Cancel,
    seq: u64,
    line: impl FnMut(Value) -> Result<(), String>,
) -> Result<(), String> {
    // Loading a model on the processor can take minutes.
    let s = send(address, "POST", path, body, Duration::from_secs(300)).map_err(|e| e.to_string())?;
    cancel.hold(seq, &s)?;
    lines(s, line)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_this_computer() {
        for h in ["127.0.0.1:11434", "http://127.0.0.1:11434/", "localhost", "0.0.0.0:11434", "[::1]:80", "::1", "127.3.0.1", "", ":9999"] {
            assert!(local_address(h).is_some_and(|a| a.ip().is_loopback()), "{h}");
        }
        for h in [
            "192.168.1.5:11434", "http://example.com", "https://127.0.0.1", "10.0.0.1", "127.0.0.1.evil.com", "localhost.evil.com",
            "evil.com:11434", "http://127.0.0.1@evil.com", "http://user@10.1.1.1", "[2001:db8::1]:11434", "::", "127.0.0.1:x",
        ] {
            assert!(local_address(h).is_none(), "{h}");
        }
        assert_eq!(local_address("localhost").unwrap().port(), 11434);
        assert_eq!(local_address("localhost:8").unwrap().port(), 8);
    }

    fn chunked(parts: &[&str]) -> Vec<u8> {
        let mut out = b"HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nTransfer-Encoding: chunked\r\n\r\n".to_vec();
        for p in parts {
            out.extend(format!("{:x}\r\n{p}\r\n", p.len()).bytes());
        }
        out.extend(b"0\r\n\r\n");
        out
    }

    #[test]
    fn chunks_split_anywhere() {
        // Lines split over chunks, and the bytes of both over reads.
        let bytes = chunked(&["{\"a\":\"gr", "ün\"}\n{\"b\":2}\n{\"c\"", ":3}\n"]);
        for size in [1, 2, 3, 7, 64, bytes.len()] {
            let mut s = Stream::default();
            let lines: Vec<String> = bytes.chunks(size).flat_map(|c| s.push(c).unwrap()).collect();
            assert_eq!(lines, ["{\"a\":\"grün\"}", "{\"b\":2}", "{\"c\":3}"], "{size}");
            assert!(s.ended);
            assert_eq!(s.status, Some(200));
        }
    }

    #[test]
    fn plain_bodies_and_rubbish() {
        let mut s = Stream::default();
        assert!(s.push(b"HTTP/1.1 404 Not Found\r\n\r\n{\"error\":\"no model\"}").unwrap().is_empty());
        assert_eq!((s.status, s.rest().as_deref()), (Some(404), Some("{\"error\":\"no model\"}")));
        assert!(Stream::default().push(b"SSH-2.0-x\r\n\r\n").is_err());
        assert!(Stream::default().push(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n").is_err());
    }
}
