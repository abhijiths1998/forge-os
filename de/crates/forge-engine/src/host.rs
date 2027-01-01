//! The one process that holds the model, so only one is ever in memory,
//! whoever asks: the panel, the assistant, `striker engine`, later Ask and
//! Etch. It is started when first needed and leaves when the model stops.
//!
//! One Unix socket, one request a connection, JSON lines:
//! `{"cmd":"status"}`, `{"cmd":"stop"}`, `{"cmd":"use","model":"medium"}`,
//! `{"cmd":"measured","tokens_per_second":12.5}`.
//! "use" reports the loading, answers with where the engine is and its key,
//! and counts as work until the connection closes.

use std::{
    io::{BufRead, BufReader, Write},
    os::unix::{
        fs::DirBuilderExt,
        net::{UnixListener, UnixStream},
        process::CommandExt,
    },
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{Arc, Mutex, atomic::{AtomicUsize, Ordering}, mpsc},
    time::{Duration, Instant},
};

use serde_json::{Value, json};

use crate::{
    chat::Backend,
    http::{Address, Cancel},
    llama::Kind,
    settings::{Settings, Size},
    strong::{Setup, State, Strong, display_name},
};

/// The argument that makes a program call [`serve`].
pub const HOST: &str = "__engine-host";

pub fn run_dir() -> PathBuf {
    std::env::var_os("XDG_RUNTIME_DIR").map_or_else(std::env::temp_dir, PathBuf::from).join("striker")
}

fn state_dir() -> PathBuf {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".local/share")).join("striker/engine")
}

struct Host {
    strong: Arc<Strong>,
    settings: fn() -> Settings,
    model: Mutex<Option<Size>>,
    since: Mutex<Instant>,
    /// Why it last stopped by itself, or didn't start.
    why: Mutex<String>,
    clients: AtomicUsize,
    /// One start at a time.
    starter: Mutex<mpsc::Sender<Start>>,
}

struct Start {
    size: Size,
    cancel: Arc<Cancel>,
    reply: mpsc::Sender<Result<(), String>>,
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// The models that are set up, chosen or not.
fn installed(settings: &Settings) -> Vec<&'static str> {
    [Size::Medium, Size::Large, Size::Model].into_iter().filter(|s| settings.path(*s).is_some()).map(Size::name).collect()
}

fn send(to: &mut UnixStream, value: Value) -> bool {
    to.write_all(format!("{value}\n").as_bytes()).is_ok()
}

impl Host {
    fn status(&self) -> Value {
        let state = self.strong.state();
        let (name, said) = match &state {
            State::Off => ("off", String::new()),
            State::Loading(s) => ("loading", s.clone()),
            State::Ready => ("ready", String::new()),
        };
        let off = state == State::Off;
        let setup = &self.strong.setup;
        let mut v = json!({
            "state": name,
            "model": lock(&self.model).filter(|_| !off).map(Size::name),
            "said": said,
            "why": if off { lock(&self.why).clone() } else { String::new() },
            "loading_seconds": if name == "loading" { lock(&self.since).elapsed().as_secs() } else { 0 },
            "idle_left_seconds": self.strong.idle_left().map(|d| d.as_secs()),
            "engine_memory_bytes": self.strong.memory(),
            "memory_free_bytes": (setup.memory_free)(),
            "graphics_free_bytes": (setup.card_free)(),
            "installed": installed(&(self.settings)()),
        });
        self.add_model(&mut v, off);
        v
    }

    /// The llama.cpp model: the one running, else the one set up.
    fn add_model(&self, v: &mut Value, off: bool) {
        let failure = self.strong.failure().filter(|_| off);
        let mut model = described(&(self.settings)());
        if let Some(r) = self.strong.report() {
            model = json!({"model_id": r.id, "model_name": r.name, "context": r.context, "place": r.runs_on,
                "card_bytes": r.card_bytes, "ram_bytes": r.ram_bytes, "fell_back": r.fell_back, "little_memory": r.little_memory});
        }
        model["tokens_per_second"] = json!(self.strong.speed().map(|s| (s * 10.0).round() / 10.0));
        if let Some((kind, said)) = failure {
            model["kind"] = json!(kind.name());
            model["why"] = json!(said);
        }
        for (key, value) in model.as_object().into_iter().flatten() {
            v[key] = value.clone();
        }
    }

    fn use_model(&self, size: Size, mut client: UnixStream) {
        let _busy = self.strong.busy();
        let settings = (self.settings)();
        // Set up is enough: Mettle may test a model before it is chosen.
        if settings.path(size).is_none() {
            send(&mut client, json!({"error": format!("The {} model isn't set up. Mettle sets it up.", size.name())}));
            return;
        }
        // The client going away stops the wait.
        let cancel = Arc::new(Cancel::default());
        if let Ok(mut read) = client.try_clone() {
            let cancel = cancel.clone();
            std::thread::spawn(move || {
                let _ = std::io::copy(&mut read, &mut std::io::sink());
                cancel.cancel();
            });
        }
        let loaded = lock(&self.model).filter(|_| self.strong.state() != State::Off);
        // One that has just finished takes a moment to be let go.
        for _ in 0..50 {
            if loaded.is_none_or(|l| l == size) || self.strong.users() <= 1 {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        // Its settings may have changed while it is at work for someone else.
        let changed = size == Size::Model && self.strong.runs_another(&settings.llama);
        if (loaded.is_some_and(|l| l != size) || changed) && self.strong.users() > 1 {
            send(&mut client, json!({"error": "The other model is answering right now. Try again when it has finished."}));
            return;
        }
        if loaded != Some(size) || changed {
            *lock(&self.since) = Instant::now();
        }
        *lock(&self.model) = Some(size);
        let (reply, done) = mpsc::channel();
        let _ = lock(&self.starter).send(Start { size, cancel: cancel.clone(), reply });
        let started = loop {
            match done.recv_timeout(Duration::from_secs(1)) {
                Ok(r) => break r,
                // Importing a GGUF can take a while.
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    send(&mut client, json!({"state": "loading", "model": size.name(), "loading_seconds": lock(&self.since).elapsed().as_secs(), "said": "reading the model"}));
                }
                Err(_) => break Err("the engine host failed".into()),
            }
        };
        let ready = started.and_then(|()| {
            self.strong.wait_ready(&cancel, |_, said| {
                send(&mut client, json!({"state": "loading", "model": size.name(), "loading_seconds": lock(&self.since).elapsed().as_secs(), "said": said}));
            })
        });
        match ready {
            Ok(Backend::Colibri { address: Address::Unix(socket), key, .. } | Backend::Llama { address: Address::Unix(socket), key, .. }) => {
                lock(&self.why).clear();
                let told = lock(&self.since).elapsed().as_secs_f64();
                send(&mut client, json!({"state": "ready", "model": size.name(), "loading_seconds": if loaded == Some(size) { 0.0 } else { told }, "socket": socket, "key": key}));
                // Held until the client closes.
                while !cancel.cancelled() {
                    std::thread::sleep(Duration::from_millis(20));
                }
            }
            Ok(_) => {}
            Err(e) => {
                let kind = self.strong.failure().filter(|_| size == Size::Model).map(|f| f.0);
                if kind.is_some() {
                    *lock(&self.why) = e.clone();
                }
                send(&mut client, json!({"error": e, "kind": kind.map(Kind::name)}));
            }
        }
    }

    fn client(&self, stream: UnixStream) {
        let Ok(read) = stream.try_clone() else { return };
        let mut line = String::new();
        let _ = read.set_read_timeout(Some(Duration::from_secs(5)));
        if BufReader::new(std::io::Read::take(&read, 4096)).read_line(&mut line).is_err() {
            return;
        }
        let _ = read.set_read_timeout(None);
        let request: Value = serde_json::from_str(&line).unwrap_or_default();
        let mut out = stream;
        match request["cmd"].as_str() {
            Some("status") => {
                send(&mut out, self.status());
            }
            Some("stop") => {
                self.strong.stop();
                send(&mut out, json!({"state": "off"}));
            }
            Some("measured") => {
                if let Some(rate) = request["tokens_per_second"].as_f64().filter(|r| r.is_finite() && *r > 0.0) {
                    self.strong.measured(rate);
                }
            }
            Some("use") => match request["model"].as_str().and_then(Size::parse) {
                Some(size) => self.use_model(size, out),
                None => {
                    send(&mut out, json!({"error": "which model?"}));
                }
            },
            _ => {
                send(&mut out, json!({"error": "unknown request"}));
            }
        }
    }
}

/// Runs until the model is off and nobody has asked for `linger`. Returns at
/// once if another host is there already.
pub fn serve(setup: Setup, settings: fn() -> Settings, linger: Duration) -> std::io::Result<()> {
    let dir = setup.run.clone();
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir)?;
    let only = std::fs::File::options().create(true).truncate(false).write(true).open(dir.join("engine.lock"))?;
    if only.try_lock().is_err() {
        return Ok(());
    }
    let socket = dir.join("engine.ctl");
    let _ = std::fs::remove_file(&socket);
    let listener = UnixListener::bind(&socket)?;
    listener.set_nonblocking(true)?;
    let strong = Arc::new(Strong::new(setup));
    let (starter, starts) = mpsc::channel::<Start>();
    {
        let strong = strong.clone();
        std::thread::spawn(move || {
            for s in starts {
                let set = settings();
                let idle = Duration::from_secs(set.idle(s.size) * 60);
                let _ = s.reply.send(match s.size {
                    Size::Model => strong.start_llama(&set.llama, idle),
                    _ => strong.start(set.path(s.size), idle, &s.cancel),
                });
            }
        });
    }
    let host = Arc::new(Host { strong, settings, model: Mutex::new(None), since: Mutex::new(Instant::now()), why: Mutex::default(), clients: AtomicUsize::new(0), starter: Mutex::new(starter) });
    let (mut asked, mut ticked) = (Instant::now(), Instant::now());
    loop {
        match listener.accept() {
            Ok((stream, _)) => {
                asked = Instant::now();
                let _ = stream.set_nonblocking(false);
                let host = host.clone();
                host.clients.fetch_add(1, Ordering::SeqCst);
                std::thread::spawn(move || {
                    host.client(stream);
                    host.clients.fetch_sub(1, Ordering::SeqCst);
                });
                continue;
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => std::thread::sleep(Duration::from_millis(50)),
            Err(e) => return Err(e),
        }
        if ticked.elapsed() >= Duration::from_secs(3) {
            ticked = Instant::now();
            if let Some(why) = host.strong.tick() {
                *lock(&host.why) = why;
            }
        }
        if host.strong.state() == State::Off && host.clients.load(Ordering::SeqCst) == 0 && asked.elapsed() >= linger {
            let _ = std::fs::remove_file(&socket);
            return Ok(());
        }
    }
}

/// The model, held for one piece of work.
pub struct Lease {
    pub backend: Backend,
    pub loading_seconds: f64,
    _held: UnixStream,
}

fn connect(dir: &Path, request: &Value) -> std::io::Result<UnixStream> {
    let mut s = UnixStream::connect(dir.join("engine.ctl"))?;
    s.write_all(format!("{request}\n").as_bytes())?;
    Ok(s)
}

fn one(dir: &Path, request: Value) -> Option<Value> {
    let s = connect(dir, &request).ok()?;
    s.set_read_timeout(Some(Duration::from_secs(10))).ok()?;
    let mut line = String::new();
    BufReader::new(s).read_line(&mut line).ok()?;
    serde_json::from_str(&line).ok()
}

/// How the engine is. Never starts anything.
pub fn status(settings: &Settings) -> Value {
    one(&run_dir(), json!({"cmd": "status"})).unwrap_or_else(|| {
        let mut v = json!({"state": "off", "model": null, "said": "", "why": "", "loading_seconds": 0, "idle_left_seconds": null, "engine_memory_bytes": 0,
            "memory_free_bytes": crate::system::memory_free(), "graphics_free_bytes": crate::system::card_free(),
            "installed": installed(settings)});
        for (key, value) in described(settings).as_object().into_iter().flatten() {
            v[key] = value.clone();
        }
        v
    })
}

/// The llama.cpp model as the settings describe it.
fn described(settings: &Settings) -> Value {
    let l = &settings.llama;
    let set = l.file.is_some();
    json!({"model_id": set.then_some(&l.id), "model_name": set.then(|| display_name(l)), "context": set.then_some(l.context),
        "place": null, "card_bytes": null, "ram_bytes": null, "fell_back": null, "tokens_per_second": null, "kind": null})
}

/// As [`status`], but only when a host is there; costs nothing otherwise.
pub fn peek() -> Option<Value> {
    one(&run_dir(), json!({"cmd": "status"}))
}

pub fn stop() {
    one(&run_dir(), json!({"cmd": "stop"}));
}

/// Tells the host of `dir` how fast a real answer was written. Only if one is
/// there; no answer is awaited.
pub fn measured(dir: &Path, tokens_per_second: f64) {
    let _ = connect(dir, &json!({"cmd": "measured", "tokens_per_second": tokens_per_second}));
}

/// Loads `size` (starting the host if there is none) and holds it. `program`
/// answers to [`HOST`]. `progress` hears each loading report.
pub fn lease(program: &Path, size: Size, cancel: &Cancel, mut progress: impl FnMut(u64, &str)) -> Result<Lease, String> {
    let dir = run_dir();
    let request = json!({"cmd": "use", "model": size.name()});
    let mut stream = connect(&dir, &request).ok();
    for attempt in 0.. {
        if stream.is_some() {
            break;
        }
        if attempt == 0 {
            // A process group of its own: closing a terminal or a window
            // leaves the model to its idle time.
            let mut child = Command::new(program).arg(HOST).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).process_group(0).spawn().map_err(|e| format!("I couldn't start the engine host: {e}"))?;
            std::thread::spawn(move || child.wait());
        }
        if attempt == 100 {
            return Err("The engine host didn't start.".into());
        }
        std::thread::sleep(Duration::from_millis(50));
        stream = connect(&dir, &request).ok();
    }
    let stream = stream.ok_or("no engine host")?;
    stream.set_read_timeout(Some(Duration::from_millis(200))).map_err(|e| e.to_string())?;
    let mut reader = BufReader::new(stream.try_clone().map_err(|e| e.to_string())?);
    let mut line = String::new();
    loop {
        if cancel.cancelled() {
            // The host notices and stops loading.
            let _ = stream.shutdown(std::net::Shutdown::Both);
            return Err("stopped".into());
        }
        match reader.read_line(&mut line) {
            Ok(0) => return Err("The engine host stopped.".into()),
            Ok(_) if line.ends_with('\n') => {}
            Ok(_) => continue,
            Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => continue,
            Err(e) => return Err(e.to_string()),
        }
        let v: Value = serde_json::from_str(&line).map_err(|_| "bad answer from the engine host".to_string())?;
        line.clear();
        if let Some(e) = v["error"].as_str() {
            return Err(e.into());
        }
        match v["state"].as_str() {
            Some("ready") => {
                let address = Address::Unix(v["socket"].as_str().ok_or("no socket")?.into());
                let (key, model) = (v["key"].as_str().ok_or("no key")?.into(), crate::strong::MODEL_ID.into());
                let backend = match size {
                    Size::Model => Backend::Llama { address, key, model, think: false, report: Some(dir) },
                    _ => Backend::Colibri { address, key, model, think: false },
                };
                return Ok(Lease { backend, loading_seconds: v["loading_seconds"].as_f64().unwrap_or(0.0), _held: stream });
            }
            _ => progress(v["loading_seconds"].as_u64().unwrap_or(0), v["said"].as_str().unwrap_or("")),
        }
    }
}

/// The host of the real computer.
pub fn serve_real() -> std::io::Result<()> {
    serve(Setup::real(state_dir(), run_dir()), Settings::load, Duration::from_secs(60))
}
