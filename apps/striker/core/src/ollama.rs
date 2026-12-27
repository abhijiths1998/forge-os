//! Ollama on this computer, and only there: a small HTTP/1.1 client over a
//! loopback socket (the approach of forge-bridge's ask/ollama.rs).

use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{Ipv4Addr, Ipv6Addr, Shutdown, SocketAddr, TcpStream},
    sync::Mutex,
    time::Duration,
};

use serde_json::Value;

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

/// The request that can be stopped.
#[derive(Default)]
pub struct Cancel {
    state: Mutex<(bool, Option<TcpStream>)>,
}

impl Cancel {
    fn lock(&self) -> std::sync::MutexGuard<'_, (bool, Option<TcpStream>)> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn cancel(&self) {
        let mut s = self.lock();
        s.0 = true;
        if let Some(c) = s.1.take() {
            let _ = c.shutdown(Shutdown::Both);
        }
    }

    pub fn reset(&self) {
        *self.lock() = (false, None);
    }

    pub fn cancelled(&self) -> bool {
        self.lock().0
    }

    fn hold(&self, stream: &TcpStream) -> Result<(), String> {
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
            if self.inner.read_line(&mut line)? == 0 {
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

/// Sends a request and gives each line of the answer, as JSON, to `line`.
pub fn request(
    address: SocketAddr,
    method: &str,
    path: &str,
    body: &str,
    timeout: Duration,
    cancel: Option<&Cancel>,
    mut line: impl FnMut(Value),
) -> Result<(), String> {
    let io = |e: std::io::Error| {
        if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) { "it took too long".into() } else { e.to_string() }
    };
    let mut s = TcpStream::connect_timeout(&address, Duration::from_secs(2)).map_err(io)?;
    s.set_read_timeout(Some(timeout)).map_err(io)?;
    s.set_write_timeout(Some(Duration::from_secs(5))).map_err(io)?;
    if let Some(c) = cancel {
        c.hold(&s)?;
    }
    write!(
        s,
        "{method} {path} HTTP/1.1\r\nHost: {address}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )
    .map_err(io)?;
    let mut reader = BufReader::new(s);
    let (mut status, mut chunked) = (0u16, false);
    for n in 0..100 {
        let mut head = String::new();
        if reader.read_line(&mut head).map_err(io)? == 0 {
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
    // No answer of this model's is anywhere near this.
    let body = BufReader::new(Body { inner: reader, chunked, left: 0, done: false }.take(16 << 20));
    for l in body.lines() {
        let l = l.map_err(io)?;
        if l.trim().is_empty() {
            continue;
        }
        let v: Value = serde_json::from_str(&l).map_err(|_| "it answered with something else".to_string())?;
        if let Some(e) = v["error"].as_str() {
            return Err(e.into());
        }
        if status == 200 {
            line(v);
        }
    }
    if status == 200 { Ok(()) } else { Err(format!("it answered {status}")) }
}
