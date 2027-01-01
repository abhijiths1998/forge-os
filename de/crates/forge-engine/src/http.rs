//! A small HTTP/1.1 client over a loopback or Unix socket (the approach of
//! forge-bridge's ask/ollama.rs). Nothing here can reach another computer.

use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{Ipv4Addr, Ipv6Addr, Shutdown, SocketAddr, TcpStream},
    os::unix::net::UnixStream,
    path::PathBuf,
    sync::Mutex,
    time::Duration,
};

use serde_json::Value;

/// Where a server is: a loopback address, or the engine's socket.
#[derive(Clone, Debug, PartialEq)]
pub enum Address {
    Tcp(SocketAddr),
    Unix(PathBuf),
}

impl From<SocketAddr> for Address {
    fn from(a: SocketAddr) -> Self {
        Address::Tcp(a)
    }
}

/// The loopback address a host setting names, or None if it points anywhere
/// else.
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
        (name, after.strip_prefix(':').or(after.is_empty().then_some(""))?)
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

enum Stream {
    Tcp(TcpStream),
    Unix(UnixStream),
}

impl Stream {
    fn open(address: &Address) -> std::io::Result<Self> {
        Ok(match address {
            Address::Tcp(a) => Stream::Tcp(TcpStream::connect_timeout(a, Duration::from_secs(2))?),
            Address::Unix(p) => Stream::Unix(UnixStream::connect(p)?),
        })
    }

    fn timeouts(&self, read: Duration) -> std::io::Result<()> {
        let write = Some(Duration::from_secs(10));
        match self {
            Stream::Tcp(s) => s.set_read_timeout(Some(read)).and_then(|()| s.set_write_timeout(write)),
            Stream::Unix(s) => s.set_read_timeout(Some(read)).and_then(|()| s.set_write_timeout(write)),
        }
    }

    fn try_clone(&self) -> std::io::Result<Self> {
        Ok(match self {
            Stream::Tcp(s) => Stream::Tcp(s.try_clone()?),
            Stream::Unix(s) => Stream::Unix(s.try_clone()?),
        })
    }

    fn shutdown(&self) {
        let _ = match self {
            Stream::Tcp(s) => s.shutdown(Shutdown::Both),
            Stream::Unix(s) => s.shutdown(Shutdown::Both),
        };
    }
}

impl Read for Stream {
    fn read(&mut self, out: &mut [u8]) -> std::io::Result<usize> {
        match self {
            Stream::Tcp(s) => s.read(out),
            Stream::Unix(s) => s.read(out),
        }
    }
}

impl Write for Stream {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        match self {
            Stream::Tcp(s) => s.write(data),
            Stream::Unix(s) => s.write(data),
        }
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// The request that can be stopped.
#[derive(Default)]
pub struct Cancel {
    state: Mutex<(bool, Option<Stream>)>,
}

impl Cancel {
    fn lock(&self) -> std::sync::MutexGuard<'_, (bool, Option<Stream>)> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn cancel(&self) {
        let mut s = self.lock();
        s.0 = true;
        if let Some(c) = s.1.take() {
            c.shutdown();
        }
    }

    /// Ends the request now running without calling it the user's stop: the
    /// next one may be made.
    pub fn cut(&self) {
        if let Some(c) = self.lock().1.take() {
            c.shutdown();
        }
    }

    pub fn reset(&self) {
        *self.lock() = (false, None);
    }

    pub fn cancelled(&self) -> bool {
        self.lock().0
    }

    fn hold(&self, stream: &Stream) -> Result<(), String> {
        let mut s = self.lock();
        if s.0 {
            return Err("stopped".into());
        }
        s.1 = stream.try_clone().ok();
        Ok(())
    }
}

/// The body of an answer, chunked or not.
struct Body<R: BufRead> {
    inner: R,
    chunked: bool,
    left: usize,
    done: bool,
}

impl<R: BufRead> Read for Body<R> {
    fn read(&mut self, out: &mut [u8]) -> std::io::Result<usize> {
        if !self.chunked {
            return self.inner.read(out);
        }
        while self.left == 0 {
            if self.done {
                return Ok(0);
            }
            let mut line = String::new();
            if (&mut self.inner).take(256).read_line(&mut line)? == 0 {
                return Ok(0);
            }
            let size = line.trim().split(';').next().unwrap_or("");
            if size.is_empty() {
                continue;
            }
            self.left = usize::from_str_radix(size, 16).map_err(|_| std::io::Error::other("bad chunk"))?;
            self.done = self.left == 0;
        }
        let n = self.left.min(out.len());
        let got = self.inner.read(&mut out[..n])?;
        self.left -= got;
        Ok(got)
    }
}

fn io(e: std::io::Error) -> String {
    if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) { "it took too long".into() } else { e.to_string() }
}

/// One request. `key` goes as a bearer token. Each line of the answer goes to
/// `line`, whatever the status, which is returned.
#[allow(clippy::too_many_arguments)]
pub fn lines(
    address: &Address,
    method: &str,
    path: &str,
    key: Option<&str>,
    body: &str,
    timeout: Duration,
    cancel: Option<&Cancel>,
    mut line: impl FnMut(u16, &str) -> Result<(), String>,
) -> Result<u16, String> {
    let mut s = Stream::open(address).map_err(io)?;
    s.timeouts(timeout).map_err(io)?;
    if let Some(c) = cancel {
        c.hold(&s)?;
    }
    let host = match address {
        Address::Tcp(a) => a.to_string(),
        Address::Unix(_) => "127.0.0.1".into(),
    };
    let auth = key.map(|k| format!("Authorization: Bearer {k}\r\n")).unwrap_or_default();
    s.write_all(
        format!("{method} {path} HTTP/1.1\r\nHost: {host}\r\n{auth}Content-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len())
            .as_bytes(),
    )
    .map_err(io)?;
    let mut reader = BufReader::new(s);
    let (mut status, mut chunked) = (0u16, false);
    for n in 0..100 {
        let mut head = String::new();
        if (&mut reader).take(8192).read_line(&mut head).map_err(io)? == 0 {
            return Err("it closed the connection".into());
        }
        if n == 0 {
            status = head.starts_with("HTTP/").then(|| head.split_whitespace().nth(1).and_then(|c| c.parse().ok())).flatten().ok_or("not an HTTP answer")?;
        }
        chunked |= head.to_lowercase().starts_with("transfer-encoding: chunked");
        if head == "\r\n" {
            break;
        }
    }
    // No answer of a model's is anywhere near this.
    let body = BufReader::new(Body { inner: reader, chunked, left: 0, done: false }.take(16 << 20));
    for l in body.lines() {
        let l = l.map_err(io)?;
        if l.trim().is_empty() {
            continue;
        }
        line(status, &l)?;
    }
    Ok(status)
}

/// Sends a request and gives each line of the answer, as JSON, to `line`.
pub fn request(
    address: impl Into<Address>,
    method: &str,
    path: &str,
    body: &str,
    timeout: Duration,
    cancel: Option<&Cancel>,
    mut line: impl FnMut(Value),
) -> Result<(), String> {
    let status = lines(&address.into(), method, path, None, body, timeout, cancel, |status, l| {
        let v: Value = serde_json::from_str(l).map_err(|_| "it answered with something else".to_string())?;
        if let Some(e) = v["error"].as_str() {
            return Err(e.into());
        }
        if status == 200 {
            line(v);
        }
        Ok(())
    })?;
    if status == 200 { Ok(()) } else { Err(format!("it answered {status}")) }
}
