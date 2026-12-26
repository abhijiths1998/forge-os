//! Made-up homes and a stand-in for Ollama on localhost.

use std::{
    io::{BufRead, BufReader, Read, Write},
    net::TcpListener,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::Duration,
};

/// A folder of made-up files, removed when done.
pub struct Home(PathBuf);

impl Home {
    pub fn new(name: &str) -> Self {
        let p = std::env::temp_dir().join(format!("forge-ask-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(&p).unwrap();
        Home(p.canonicalize().unwrap())
    }

    pub fn path(&self) -> &Path {
        &self.0
    }

    pub fn write(&self, file: &str, text: &str) {
        let p = self.0.join(file);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(p, text).unwrap();
    }
}

impl Drop for Home {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// What the fake server answers to a path: status, lines, pause between them.
pub type Answer = (u16, Vec<String>, Duration);

pub struct Fake {
    pub host: String,
    /// "METHOD path body" of each request.
    pub seen: Arc<Mutex<Vec<String>>>,
    /// How many answers were cut off by the other side.
    pub cut: Arc<Mutex<u32>>,
}

pub fn fake(answer: impl Fn(&str) -> Answer + Send + Sync + 'static) -> Fake {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let host = listener.local_addr().unwrap().to_string();
    let seen = Arc::new(Mutex::new(Vec::new()));
    let cut = Arc::new(Mutex::new(0));
    let (s, c, answer) = (seen.clone(), cut.clone(), Arc::new(answer));
    std::thread::spawn(move || {
        for conn in listener.incoming().flatten() {
            let (s, c, answer) = (s.clone(), c.clone(), answer.clone());
            std::thread::spawn(move || {
                let mut reader = BufReader::new(conn);
                let mut first = String::new();
                reader.read_line(&mut first).unwrap();
                let mut length = 0;
                loop {
                    let mut h = String::new();
                    reader.read_line(&mut h).unwrap();
                    if h.trim().is_empty() {
                        break;
                    }
                    if let Some(v) = h.to_lowercase().strip_prefix("content-length:") {
                        length = v.trim().parse().unwrap();
                    }
                }
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                let mut parts = first.split_whitespace();
                let (method, path) = (parts.next().unwrap(), parts.next().unwrap());
                s.lock().unwrap().push(format!("{method} {path} {}", String::from_utf8_lossy(&body)));
                let (status, lines, pause) = answer(path);
                let mut out = reader.into_inner();
                let head = format!("HTTP/1.1 {status} X\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
                if out.write_all(head.as_bytes()).is_err() {
                    return;
                }
                for l in lines {
                    std::thread::sleep(pause);
                    // Each line in two chunks, as a real one may arrive.
                    let l = format!("{l}\n");
                    let mut half = l.len() / 2;
                    while !l.is_char_boundary(half) {
                        half += 1;
                    }
                    for part in [&l[..half], &l[half..]] {
                        if write!(out, "{:x}\r\n{part}\r\n", part.len()).and_then(|_| out.flush()).is_err() {
                            *c.lock().unwrap() += 1;
                            return;
                        }
                    }
                }
                let _ = out.write_all(b"0\r\n\r\n");
            });
        }
    });
    Fake { host, seen, cut }
}
