//! colibri, the engine of the Medium and Large models, started only when a
//! request needs it. One model at a time.
//!
//! It parses a downloaded file, so it runs in a bubblewrap box: the model
//! read-only, one state folder, the graphics devices; no home, no session bus
//! and no network. The one way in is a Unix socket: a relay inside the box
//! (this program, run as [`relay`]) passes it on to colibri's loopback port.
//! The key is in the environment only, never on a command line.

use std::{
    collections::VecDeque,
    ffi::OsString,
    io::{BufRead, BufReader, Read},
    net::TcpStream,
    os::unix::{
        fs::DirBuilderExt,
        net::{UnixListener, UnixStream},
    },
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use serde_json::Value;

use crate::{
    chat::Backend,
    http::{self, Address, Cancel},
    system::{self, MB},
};

pub const RELAY: &str = "__engine-relay";
const MODEL_ID: &str = "forge";
const GB: u64 = 1024 * MB;

/// Where things are.
#[derive(Clone, Debug)]
pub struct Setup {
    /// The `colibri` command; None when it isn't installed.
    pub colibri: Option<PathBuf>,
    /// colibri's own folder, seen read-only.
    pub colibri_home: Option<PathBuf>,
    /// Where its engine packages are: the same, or forge-assistant's own.
    pub setup_home: Option<PathBuf>,
    /// The one folder the box may write: imported models.
    pub state: PathBuf,
    /// Where the socket goes.
    pub run: PathBuf,
    /// The program that carries [`relay`].
    pub relay: PathBuf,
    pub game: fn() -> bool,
    pub memory_free: fn() -> u64,
    pub card_free: fn() -> Option<u64>,
}

impl Setup {
    pub fn real(state: PathBuf, run: PathBuf) -> Self {
        let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
        let data = std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".local/share"));
        let mut colibri_home = std::env::var_os("COLI_SETUP_HOME").map(PathBuf::from).into_iter().chain([data.join("colibri"), "/usr/lib/colibri".into()]).find(|p| p.join("terminal/bin/colibri").is_file());
        let mut colibri = colibri_home.as_ref().map(|h| h.join("terminal/bin/colibri"));
        let has = |p: &PathBuf| std::fs::read_dir(p.join("components/engine")).into_iter().flatten().flatten().any(|e| e.path().join("engine-component.json").is_file());
        let mut setup_home = std::env::var_os("COLI_SETUP_HOME").map(PathBuf::from).into_iter().chain([data.join("forge-assistant/colibri")]).chain(colibri_home.clone()).find(has);
        if let Some(p) = std::env::var_os("FORGE_COLIBRI") {
            (colibri, colibri_home, setup_home) = (Some(p.into()), None, None);
        }
        Setup { colibri, colibri_home, setup_home, state, run, relay: std::env::current_exe().unwrap_or_default(), game: system::gamemode, memory_free: system::memory_free, card_free: system::card_free }
    }

    fn has_engine(&self) -> bool {
        // A stand-in program carries its own.
        self.colibri_home.is_none() || self.setup_home.is_some()
    }
}

/// A model as it lies on disk.
#[derive(Debug, Clone, PartialEq)]
pub struct Model {
    /// A colibri model folder, or None while it is still only GGUF.
    pub folder: Option<PathBuf>,
    /// The first GGUF to import.
    pub gguf: Option<PathBuf>,
    /// Weight files seen by the box, one by one.
    pub files: Vec<PathBuf>,
    pub bytes: u64,
}

fn is_gguf(p: &Path) -> bool {
    p.is_file() && p.extension().is_some_and(|e| e.eq_ignore_ascii_case("gguf"))
}

fn ggufs(dir: &Path) -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = std::fs::read_dir(dir).into_iter().flatten().flatten().filter_map(|e| e.path().canonicalize().ok()).filter(|p| is_gguf(p)).collect();
    out.sort();
    out
}

/// "x-00002-of-00003.gguf" is a part of "x".
fn stem(p: &Path) -> (String, Option<u32>) {
    let name = p.file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let parts: Vec<&str> = name.rsplitn(4, '-').collect();
    match parts.as_slice() {
        [total, "of", n, head] if total.len() == 5 && n.len() == 5 => (head.to_string(), n.parse().ok()),
        _ => (name, None),
    }
}

/// A folder that is not so wide that seeing it means seeing the user's files.
fn narrow(dir: &Path) -> bool {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let home = home.canonicalize().unwrap_or(home);
    dir.parent().is_some() && !home.starts_with(dir) && dir.components().count() > 2
}

/// What `path` (a colibri model folder, a folder of GGUF, or one GGUF) holds.
pub fn model(path: &Path) -> Result<Model, String> {
    let gone = || format!("The model isn't at {}. If it is on a removable drive, is the drive plugged in?", path.display());
    let real = path.canonicalize().map_err(|_| gone())?;
    let dir = if real.is_dir() { real.clone() } else { real.parent().ok_or_else(gone)?.to_path_buf() };
    if !narrow(&dir) {
        return Err("Choose the model's own folder, not one that holds your other files.".into());
    }
    let size = |files: &[PathBuf]| files.iter().filter_map(|f| f.metadata().ok()).map(|m| m.len()).sum::<u64>();
    if real.is_dir() && real.join("config.json").is_file() {
        // An imported model points at its GGUF; only GGUF files are followed.
        let mut files = Vec::new();
        if let Ok(text) = std::fs::read_to_string(real.join("gguf.json")) {
            let link: Value = serde_json::from_str(&text).map_err(|_| "The model folder's gguf.json is damaged.".to_string())?;
            for key in ["gguf", "mtp", "dspark"] {
                let Some(target) = link[key].as_str() else { continue };
                let target = real.join(target).canonicalize().map_err(|_| format!("A file of the model is missing: {target}. Is its drive plugged in?"))?;
                if !is_gguf(&target) {
                    return Err("The model folder's gguf.json names something that isn't a GGUF file.".into());
                }
                let (name, part) = stem(&target);
                match (part, target.parent()) {
                    (Some(_), Some(parent)) => files.extend(ggufs(parent).into_iter().filter(|f| stem(f).0 == name)),
                    _ => files.push(target),
                }
            }
        }
        let own: Vec<PathBuf> = std::fs::read_dir(&real).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.is_file()).collect();
        let bytes = size(&files) + size(&own);
        return Ok(Model { folder: Some(real), gguf: None, files, bytes });
    }
    let all = ggufs(&dir);
    let main: Vec<&PathBuf> = if real.is_file() {
        all.iter().filter(|f| **f == real).collect()
    } else {
        all.iter()
            .filter(|f| {
                let n = f.file_name().map(|n| n.to_string_lossy().to_lowercase()).unwrap_or_default();
                !["mmproj", "mtp-", "dspark-"].iter().any(|p| n.starts_with(p)) && stem(f).1.is_none_or(|part| part == 1)
            })
            .collect()
    };
    match main.as_slice() {
        [one] => Ok(Model { folder: None, gguf: Some((*one).clone()), bytes: size(&all), files: all.clone() }),
        [] => Err(format!("I don't see a model at {}: no config.json and no GGUF file.", path.display())),
        _ => Err("There is more than one model in that folder. Choose the .gguf file itself.".into()),
    }
}

/// Whether it can start now; the message says what is wrong.
pub fn preflight(setup: &Setup, path: Option<&Path>) -> Result<Model, String> {
    if setup.colibri.is_none() {
        return Err("colibri isn't installed.".into());
    }
    if !setup.has_engine() {
        return Err("colibri has no engine package yet. Run \"colibri launch\" once in a terminal to fetch it.".into());
    }
    let model = model(path.ok_or("No model folder is chosen yet. Choose one in the assistant's settings.")?)?;
    if (setup.game)() {
        return Err("A game is running, so the strong model is left alone.".into());
    }
    let gb = |b: u64| format!("{:.1} GB", b as f64 / GB as f64);
    let (need, free) = ((model.bytes + GB).min(8 * GB), (setup.memory_free)());
    if free < need {
        return Err(format!("Not enough free memory: it needs about {} and {} is free.", gb(need), gb(free)));
    }
    if let Some(free) = (setup.card_free)() {
        let need = (model.bytes + 512 * MB).min(3 * GB);
        if free < need {
            return Err(format!("Not enough free graphics memory: it needs about {} and {} is free.", gb(need), gb(free)));
        }
    }
    Ok(model)
}

/// bwrap's arguments: what `program` may see and do.
pub fn box_args(setup: &Setup, model: &Model, sockets: &Path, program: &[OsString]) -> Vec<OsString> {
    let mut a: Vec<OsString> = Vec::new();
    let mut add = |items: &[&dyn AsRef<std::ffi::OsStr>]| a.extend(items.iter().map(|i| i.as_ref().to_os_string()));
    add(&[&"--unshare-all", &"--die-with-parent", &"--new-session", &"--cap-drop", &"ALL"]);
    add(&[&"--ro-bind", &"/usr", &"/usr"]);
    for (to, link) in [("usr/bin", "/bin"), ("usr/bin", "/sbin"), ("usr/lib", "/lib"), ("usr/lib", "/lib64")] {
        add(&[&"--symlink", &to, &link]);
    }
    for f in ["/etc/ld.so.cache", "/etc/ld.so.conf", "/etc/ld.so.conf.d", "/etc/nvidia"] {
        add(&[&"--ro-bind-try", &f, &f]);
    }
    add(&[&"--proc", &"/proc", &"--dev", &"/dev", &"--tmpfs", &"/tmp"]);
    // What finding the card and the cores needs. Not /sys/fs: colibri refuses
    // the host's cgroups as seen from a namespace of its own.
    for d in ["/sys/block", "/sys/bus", "/sys/class", "/sys/dev", "/sys/devices", "/sys/module"] {
        add(&[&"--ro-bind-try", &d, &d]);
    }
    let devices = std::fs::read_dir("/dev").into_iter().flatten().flatten().map(|e| e.path());
    for d in devices.filter(|p| p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("nvidia") || n == "dri" || n == "kfd")) {
        add(&[&"--dev-bind-try", &d, &d]);
    }
    if let Some(home) = &setup.colibri_home {
        let terminal = home.join("terminal");
        add(&[&"--ro-bind", &terminal, &terminal]);
        for part in ["components", "setup.json"] {
            let p = setup.setup_home.as_ref().unwrap_or(home).join(part);
            add(&[&"--ro-bind-try", &p, &p]);
        }
    } else if let Some(c) = &setup.colibri {
        add(&[&"--ro-bind", c, c]);
    }
    add(&[&"--ro-bind", &setup.relay, &setup.relay]);
    add(&[&"--bind", &setup.state, &setup.state]);
    // Read-only after the state folder, so a model kept inside it stays so.
    if let Some(f) = model.folder.as_ref().filter(|f| !f.starts_with(&setup.state)) {
        add(&[&"--ro-bind", f, f]);
    }
    for f in &model.files {
        add(&[&"--ro-bind", f, f]);
    }
    add(&[&"--bind", &sockets, &sockets, &"--chdir", &setup.state, &"--"]);
    a.extend_from_slice(program);
    a
}

fn boxed(setup: &Setup, args: Vec<OsString>) -> Command {
    let mut c = Command::new("bwrap");
    c.args(args).env_clear().env("PATH", "/usr/bin").env("HOME", &setup.state).env("LANG", "C.UTF-8");
    // What the CUDA runtime and colibri may be told from outside.
    for (k, v) in std::env::vars_os() {
        if k.to_str().is_some_and(|k| k.starts_with("CUDA_")) {
            c.env(k, v);
        }
    }
    if let Some(home) = setup.setup_home.as_ref().or(setup.colibri_home.as_ref()) {
        c.env("COLI_SETUP_HOME", home);
    }
    c.env("HF_HUB_OFFLINE", "1").stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    c
}

fn random<const N: usize>() -> Result<[u8; N], String> {
    let mut out = [0; N];
    std::fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut out)).map_err(|e| e.to_string())?;
    Ok(out)
}

type Log = Arc<Mutex<VecDeque<String>>>;

/// A line of the engine's, without colours or control characters.
fn plain(line: &str, key: &str) -> String {
    let mut out = String::new();
    let mut escape = false;
    for c in line.chars() {
        match c {
            '\u{1b}' => escape = true,
            c if escape => escape = !c.is_ascii_alphabetic(),
            c if !c.is_control() => out.push(c),
            _ => {}
        }
    }
    let out = if key.is_empty() { out } else { out.replace(key, "…") };
    out.trim().chars().take(200).collect()
}

fn follow(stream: impl Read + Send + 'static, log: Log, key: String) {
    std::thread::spawn(move || {
        let mut reader = BufReader::new(stream);
        let mut bytes = Vec::new();
        // In pieces: a progress bar may never end its line.
        while (&mut reader).take(4096).read_until(b'\n', &mut bytes).is_ok_and(|n| n > 0) {
            let line = plain(String::from_utf8_lossy(&bytes).rsplit('\r').find(|p| !p.trim().is_empty()).unwrap_or(""), &key);
            bytes.clear();
            if !line.is_empty() {
                let mut log = log.lock().unwrap_or_else(|e| e.into_inner());
                if log.len() >= 40 {
                    log.pop_front();
                }
                log.push_back(line);
            }
        }
    });
}

fn last(log: &Log) -> String {
    log.lock().unwrap_or_else(|e| e.into_inner()).back().cloned().unwrap_or_default()
}

struct Running {
    child: Child,
    socket: PathBuf,
    key: String,
    log: Log,
    ready: bool,
    model: PathBuf,
    idle: Duration,
}

impl Running {
    fn backend(&self) -> Backend {
        Backend::Colibri { address: Address::Unix(self.socket.clone()), key: self.key.clone(), model: MODEL_ID.into(), think: false }
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = std::fs::remove_file(&self.socket);
        if let Some(dir) = self.socket.parent() {
            let _ = std::fs::remove_dir(dir);
        }
    }
}

#[derive(Debug, PartialEq, Clone)]
pub enum State {
    Off,
    /// The last thing the engine said.
    Loading(String),
    Ready,
}

#[derive(Default)]
struct Inner {
    running: Option<Running>,
    busy: u32,
    used: Option<Instant>,
}

/// The one engine of this program.
pub struct Strong {
    pub setup: Setup,
    inner: Mutex<Inner>,
}

/// Held while a request is at work, so it isn't stopped as idle.
pub struct Busy<'a>(&'a Strong);

impl Drop for Busy<'_> {
    fn drop(&mut self) {
        let mut i = self.0.lock();
        i.busy = i.busy.saturating_sub(1);
        i.used = Some(Instant::now());
    }
}

impl Strong {
    pub fn new(setup: Setup) -> Self {
        Strong { setup, inner: Mutex::default() }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn busy(&self) -> Busy<'_> {
        self.lock().busy += 1;
        Busy(self)
    }

    pub fn state(&self) -> State {
        match &self.lock().running {
            None => State::Off,
            Some(r) if r.ready => State::Ready,
            Some(r) => State::Loading(last(&r.log)),
        }
    }

    /// Pieces of work holding it.
    pub fn users(&self) -> u32 {
        self.lock().busy
    }

    /// Time until it is stopped as idle; None while off, loading or at work.
    pub fn idle_left(&self) -> Option<Duration> {
        let i = self.lock();
        let r = i.running.as_ref().filter(|r| r.ready && i.busy == 0)?;
        Some(r.idle.saturating_sub(i.used?.elapsed()))
    }

    /// Resident memory of the box and all in it.
    pub fn memory(&self) -> u64 {
        let Some(top) = self.lock().running.as_ref().map(|r| r.child.id()) else { return 0 };
        let processes: Vec<(u32, u32, u64)> = std::fs::read_dir("/proc")
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| {
                let pid: u32 = e.file_name().to_str()?.parse().ok()?;
                let status = std::fs::read_to_string(e.path().join("status")).ok()?;
                let field = |name: &str| status.lines().find_map(|l| l.strip_prefix(name)?.split_whitespace().next()?.parse::<u64>().ok());
                Some((pid, field("PPid:")? as u32, field("VmRSS:").unwrap_or(0) * 1024))
            })
            .collect();
        let mut inside = vec![top];
        let mut at = 0;
        while at < inside.len() {
            let parent = inside[at];
            inside.extend(processes.iter().filter(|p| p.1 == parent).map(|p| p.0));
            at += 1;
        }
        processes.iter().filter(|p| inside.contains(&p.0)).map(|p| p.2).sum()
    }

    pub fn stop(&self) {
        self.lock().running = None;
    }

    /// Stops it after its idle time, or for a game, and says why. Also
    /// notices an engine that died by itself.
    pub fn tick(&self) -> Option<String> {
        let game = self.lock().running.is_some() && (self.setup.game)();
        let mut i = self.lock();
        let dead = i.running.as_mut().and_then(|r| r.child.try_wait().ok().flatten().map(|_| last(&r.log)));
        let why = if let Some(said) = dead {
            format!("The model stopped by itself. {said}")
        } else if game {
            "The model was stopped: a game started.".into()
        } else if i.running.as_ref().is_some_and(|r| r.ready) && i.busy == 0 && i.used.is_some_and(|u| i.running.as_ref().is_some_and(|r| u.elapsed() >= r.idle)) {
            "The model was stopped after sitting idle.".into()
        } else {
            return None;
        };
        i.running = None;
        Some(why)
    }

    /// Imports a GGUF where it lies, in the box.
    fn import(&self, model: &Model, gguf: &Path, cancel: &Cancel) -> Result<PathBuf, String> {
        let name = stem(gguf).0;
        let out = self.setup.state.join("models").join(format!("{name}-{}", model.bytes));
        let linked = std::fs::read_to_string(out.join("gguf.json")).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok());
        if out.join("config.json").is_file() && linked.is_some_and(|v| v["gguf"].as_str() == gguf.to_str()) {
            return Ok(out);
        }
        std::fs::create_dir_all(&out).map_err(|e| e.to_string())?;
        let colibri = self.setup.colibri.clone().ok_or("colibri isn't installed.")?;
        let program: Vec<OsString> = [colibri.as_os_str(), "import".as_ref(), gguf.as_os_str(), "--mode".as_ref(), "link".as_ref(), "--out".as_ref(), out.as_os_str()].map(Into::into).to_vec();
        let mut command = boxed(&self.setup, box_args(&self.setup, model, &self.setup.state, &program));
        let mut child = command.spawn().map_err(|e| format!("I couldn't start the box (bubblewrap): {e}"))?;
        let log: Log = Log::default();
        child.stdout.take().into_iter().for_each(|s| follow(s, log.clone(), String::new()));
        child.stderr.take().into_iter().for_each(|s| follow(s, log.clone(), String::new()));
        loop {
            if cancel.cancelled() {
                let _ = child.kill();
                let _ = child.wait();
                return Err("stopped".into());
            }
            match child.try_wait().map_err(|e| e.to_string())? {
                Some(s) if s.success() => return Ok(out),
                Some(_) => {
                    std::thread::sleep(Duration::from_millis(100));
                    let _ = std::fs::remove_file(out.join("gguf.json"));
                    return Err(format!("colibri couldn't read the model. {}", last(&log)));
                }
                None => std::thread::sleep(Duration::from_millis(50)),
            }
        }
    }

    /// Starts it, unless it is up already with this model. Call from a thread
    /// that lives as long as the program: the box dies with the one that
    /// started it.
    pub fn start(&self, path: Option<&Path>, idle: Duration, cancel: &Cancel) -> Result<(), String> {
        {
            let mut i = self.lock();
            if let Some(r) = &mut i.running {
                if Some(r.model.as_path()) == path && r.child.try_wait().ok().flatten().is_none() {
                    return Ok(());
                }
                i.running = None;
            }
        }
        let path = path.map(Path::to_path_buf);
        for dir in [&self.setup.state, &self.setup.run] {
            std::fs::DirBuilder::new().recursive(true).mode(0o700).create(dir).map_err(|e| e.to_string())?;
        }
        let mut model = preflight(&self.setup, path.as_deref())?;
        if let Some(gguf) = model.gguf.clone() {
            model.folder = Some(self.import(&model, &gguf, cancel)?);
        }
        let folder = model.folder.clone().ok_or("No model.")?;
        let tag: [u8; 4] = random()?;
        let sockets = self.setup.run.join(format!("engine-{}", u32::from_ne_bytes(tag)));
        std::fs::DirBuilder::new().mode(0o700).create(&sockets).map_err(|e| e.to_string())?;
        let socket = sockets.join("s");
        let key: String = random::<32>()?.iter().map(|b| format!("{b:02x}")).collect();
        let port = (20000 + u16::from_ne_bytes(random()?) % 40000).to_string();
        let colibri = self.setup.colibri.clone().ok_or("colibri isn't installed.")?;
        // Leave the desktop some memory.
        let ram = ((self.setup.memory_free)() / GB).saturating_sub(3).max(2).to_string();
        let mut program: Vec<OsString> = [self.setup.relay.as_os_str(), RELAY.as_ref(), socket.as_os_str(), port.as_ref(), "--".as_ref(), colibri.as_os_str()].map(Into::into).to_vec();
        program.extend(["serve", "--model"].map(Into::into));
        program.push(folder.into());
        program.extend(["--host", "127.0.0.1", "--port", &port, "--model-id", MODEL_ID, "--ctx", "16384", "--ram", &ram, "--auto-tier", "--gpu", "auto"].map(Into::into));
        let mut command = boxed(&self.setup, box_args(&self.setup, &model, &sockets, &program));
        let mut child = command.env("COLI_API_KEY", &key).spawn().map_err(|e| format!("I couldn't start the box (bubblewrap): {e}"))?;
        let log: Log = Log::default();
        child.stdout.take().into_iter().for_each(|s| follow(s, log.clone(), key.clone()));
        child.stderr.take().into_iter().for_each(|s| follow(s, log.clone(), key.clone()));
        let mut i = self.lock();
        i.used = Some(Instant::now());
        i.running = Some(Running { child, socket, key, log, ready: false, model: path.unwrap_or_default(), idle });
        Ok(())
    }

    /// Waits until it answers. `progress` hears the seconds and the engine's
    /// last line about once a second. Stopping the wait stops the engine.
    pub fn wait_ready(&self, cancel: &Cancel, mut progress: impl FnMut(u64, &str)) -> Result<Backend, String> {
        let begun = Instant::now();
        let mut told = u64::MAX;
        loop {
            let (socket, key, said) = {
                let mut i = self.lock();
                let Some(r) = &mut i.running else { return Err("stopped".into()) };
                if let Ok(Some(status)) = r.child.try_wait() {
                    // Let the last of its words arrive.
                    std::thread::sleep(Duration::from_millis(100));
                    let said = last(&r.log);
                    i.running = None;
                    return Err(format!("The model couldn't start ({status}). {said}"));
                }
                if r.ready {
                    return Ok(r.backend());
                }
                (r.socket.clone(), r.key.clone(), last(&r.log))
            };
            if cancel.cancelled() {
                self.stop();
                return Err("stopped".into());
            }
            let seconds = begun.elapsed().as_secs();
            if seconds != told {
                told = seconds;
                progress(seconds, &said);
            }
            // Nothing answers until the weights are in.
            let health = http::lines(&Address::Unix(socket), "GET", "/health", Some(&key), "", Duration::from_secs(1), None, |_, _| Ok(()));
            if health == Ok(200) {
                let mut i = self.lock();
                if let Some(r) = &mut i.running {
                    r.ready = true;
                    i.used = Some(Instant::now());
                }
                continue;
            }
            std::thread::sleep(Duration::from_millis(200));
        }
    }
}

/// Inside the box: `SOCKET PORT -- COMMAND…`. Runs the command, and passes
/// each connection to the socket on to 127.0.0.1:PORT until it ends.
pub fn relay(args: &[OsString]) -> i32 {
    let [socket, port, dashes, program, rest @ ..] = args else { return 2 };
    let Some(port) = port.to_str().and_then(|p| p.parse::<u16>().ok()) else { return 2 };
    if dashes != "--" {
        return 2;
    }
    let listener = match UnixListener::bind(socket) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("relay: {e}");
            return 1;
        }
    };
    let mut child = match Command::new(program).args(rest).stdin(Stdio::null()).spawn() {
        Ok(c) => c,
        Err(e) => {
            eprintln!("relay: {e}");
            return 1;
        }
    };
    std::thread::spawn(move || {
        for client in listener.incoming().flatten() {
            let Ok(server) = TcpStream::connect(("127.0.0.1", port)) else { continue };
            join(client, server);
        }
    });
    child.wait().ok().and_then(|s| s.code()).unwrap_or(1)
}

fn join(client: UnixStream, server: TcpStream) {
    let (Ok(mut from_client), Ok(mut to_server)) = (client.try_clone(), server.try_clone()) else { return };
    let (mut from_server, mut to_client) = (server, client);
    // Either side going ends both, so a stopped request stops the engine's work.
    std::thread::spawn(move || {
        let _ = std::io::copy(&mut from_client, &mut to_server);
        let _ = to_server.shutdown(std::net::Shutdown::Both);
    });
    std::thread::spawn(move || {
        let _ = std::io::copy(&mut from_server, &mut to_client);
        let _ = to_client.shutdown(std::net::Shutdown::Both);
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tree(name: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!("forge-engine-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(&p).unwrap();
        p.canonicalize().unwrap()
    }

    #[test]
    fn models_are_found_and_only_weights_are_followed() {
        let d = tree("models");
        for f in ["g/m-00001-of-00002.gguf", "g/m-00002-of-00002.gguf", "g/mtp-m.gguf", "g/notes.txt", "two/a.gguf", "two/b.gguf"] {
            std::fs::create_dir_all(d.join(f).parent().unwrap()).unwrap();
            std::fs::write(d.join(f), "x").unwrap();
        }
        let m = model(&d.join("g")).unwrap();
        assert_eq!((m.gguf, m.files.len()), (Some(d.join("g/m-00001-of-00002.gguf")), 3));
        assert!(model(&d.join("two")).unwrap_err().contains("more than one"));
        assert!(model(&d.join("gone")).unwrap_err().contains("plugged in"));
        assert!(model(Path::new("/")).is_err());
        std::fs::create_dir_all(d.join("c")).unwrap();
        std::fs::write(d.join("c/config.json"), "{}").unwrap();
        std::fs::write(d.join("c/gguf.json"), serde_json::json!({"gguf": d.join("g/m-00001-of-00002.gguf"), "mtp": d.join("g/mtp-m.gguf")}).to_string()).unwrap();
        assert_eq!(model(&d.join("c")).unwrap().files.len(), 3);
        // A downloaded folder can't ask to see anything else.
        std::fs::write(d.join("c/gguf.json"), serde_json::json!({"gguf": d.join("g/notes.txt")}).to_string()).unwrap();
        assert!(model(&d.join("c")).is_err());
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn preflight_says_what_is_wrong() {
        let d = tree("preflight");
        std::fs::write(d.join("m.gguf"), "x").unwrap();
        let mut s = Setup { colibri: None, colibri_home: None, setup_home: None, state: d.join("s"), run: d.join("r"), relay: "/x".into(), game: || false, memory_free: || 16 * GB, card_free: || Some(5 * GB) };
        assert!(preflight(&s, Some(&d)).unwrap_err().contains("isn't installed"));
        s.colibri = Some("/x".into());
        assert!(preflight(&s, None).unwrap_err().contains("No model folder"));
        assert!(preflight(&s, Some(&d)).is_ok());
        s.memory_free = || 100;
        assert!(preflight(&s, Some(&d)).unwrap_err().contains("free memory"));
        s.memory_free = || 16 * GB;
        s.card_free = || Some(100);
        assert!(preflight(&s, Some(&d)).unwrap_err().contains("graphics memory"));
        s.game = || true;
        assert!(preflight(&s, Some(&d)).unwrap_err().contains("game"));
        s.colibri_home = Some(d.join("home"));
        assert!(preflight(&s, Some(&d)).unwrap_err().contains("engine package"));
        std::fs::remove_dir_all(d).unwrap();
    }
}
