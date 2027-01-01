//! "Built in": the SearXNG that comes with Forge OS (packages/forge-search),
//! started at the first search and stopped when idle, for a game, when web
//! search is turned off and when Striker ends (docs/SEARXNG.md).
//!
//! It reads pages from strangers, so it runs in a bubblewrap box: the network,
//! and no home folder, none of the user's environment. It listens on a socket
//! file in a folder only its user can enter, never on a port.

use std::{
    ffi::OsString,
    io::{BufRead, BufReader, Read},
    os::unix::fs::{DirBuilderExt, PermissionsExt},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    time::{Duration, Instant},
};

use forge_engine::system;

use super::{Request, STOPPED, Stop, curl, page};

const PROGRAM: &str = "/usr/lib/forge-search/forge-search";
/// Limits in the box: memory a process may take, and processes and threads.
const DATA: u64 = 1 << 30;
const PROCESSES: u32 = 256;

/// Where things are, and how long they may take.
#[derive(Clone, Debug)]
pub struct Setup {
    pub program: PathBuf,
    /// The socket's folder is made in it; None without a runtime folder.
    pub run: Option<PathBuf>,
    pub game: fn() -> bool,
    pub idle: Duration,
    pub ready: Duration,
}

impl Setup {
    pub fn real() -> Self {
        Setup {
            program: std::env::var_os("FORGE_SEARCH").map(PathBuf::from).unwrap_or_else(|| PROGRAM.into()),
            run: std::env::var_os("XDG_RUNTIME_DIR").filter(|v| !v.is_empty()).map(|d| PathBuf::from(d).join("striker")),
            game: system::gamemode,
            idle: Duration::from_secs(5 * 60),
            ready: Duration::from_secs(15),
        }
    }
}

struct Running {
    child: Child,
    folder: PathBuf,
    ready: Arc<AtomicBool>,
    /// The last thing it said while starting. Nothing is kept once it is
    /// ready: from then on its words hold the words of searches.
    said: Arc<Mutex<String>>,
}

impl Drop for Running {
    fn drop(&mut self) {
        // Killing bwrap ends everything in the box with it.
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

#[derive(Default)]
struct Inner {
    running: Option<Running>,
    used: Option<Instant>,
    busy: bool,
    /// Counts the stops, and why the last one was.
    stops: u64,
    why: &'static str,
    closed: bool,
}

type Spawn = (Command, mpsc::Sender<std::io::Result<Child>>);

pub struct Builtin {
    pub setup: Setup,
    inner: Mutex<Inner>,
    /// A box dies with the thread that started it, so one thread that lives as
    /// long as this does all the starting.
    spawner: Mutex<mpsc::Sender<Spawn>>,
}

fn lock_on<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// bwrap's arguments: what the program may see and do.
fn box_args(program: &Path, sockets: &Path) -> Vec<OsString> {
    let mut a: Vec<OsString> = Vec::new();
    let mut add = |items: &[&dyn AsRef<std::ffi::OsStr>]| a.extend(items.iter().map(|i| i.as_ref().to_os_string()));
    add(&[&"--unshare-all", &"--share-net", &"--die-with-parent", &"--new-session", &"--cap-drop", &"ALL"]);
    add(&[&"--ro-bind", &"/usr", &"/usr"]);
    for (to, link) in [("usr/bin", "/bin"), ("usr/bin", "/sbin"), ("usr/lib", "/lib"), ("usr/lib", "/lib64")] {
        add(&[&"--symlink", &to, &link]);
    }
    // Libraries, certificates, and how names are looked up.
    for f in ["/etc/ld.so.cache", "/etc/ld.so.conf", "/etc/ld.so.conf.d", "/etc/ssl", "/etc/ca-certificates", "/etc/resolv.conf", "/etc/hosts", "/etc/host.conf", "/etc/nsswitch.conf", "/etc/gai.conf"] {
        add(&[&"--ro-bind-try", &f, &f]);
    }
    add(&[&"--proc", &"/proc", &"--dev", &"/dev", &"--tmpfs", &"/tmp"]);
    // The package lies in /usr; anything else is shown its own folder.
    if let Some(own) = program.parent().filter(|_| !program.starts_with("/usr")) {
        add(&[&"--ro-bind", &own, &own]);
    }
    add(&[&"--bind", &sockets, &sockets, &"--chdir", &"/tmp", &"--"]);
    add(&[&"/usr/bin/prlimit", &format!("--data={DATA}"), &format!("--nproc={PROCESSES}"), &"--nofile=1024", &"--", &program]);
    a
}

fn random<const N: usize>() -> Result<[u8; N], String> {
    let mut out = [0; N];
    std::fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut out)).map_err(|e| e.to_string())?;
    Ok(out)
}

/// Keeps the last line while `ready` is unset, and reads the rest away.
fn follow(stream: impl Read + Send + 'static, ready: Arc<AtomicBool>, said: Arc<Mutex<String>>) {
    std::thread::spawn(move || {
        let mut reader = BufReader::new(stream);
        let mut bytes = Vec::new();
        while (&mut reader).take(4096).read_until(b'\n', &mut bytes).is_ok_and(|n| n > 0) {
            if !ready.load(Ordering::SeqCst) {
                let line: String = page::tidy(&String::from_utf8_lossy(&bytes)).chars().take(200).collect();
                if !line.is_empty() {
                    *lock_on(&said) = line;
                }
            }
            bytes.clear();
        }
    });
}

/// Folders left by a Striker that was killed.
fn sweep(run: &Path) {
    for e in std::fs::read_dir(run).into_iter().flatten().flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        let Some(pid) = name.strip_prefix("search-").and_then(|r| r.split('-').next()).and_then(|p| p.parse::<u32>().ok()) else { continue };
        if !Path::new(&format!("/proc/{pid}")).exists() {
            let _ = std::fs::remove_dir_all(e.path());
        }
    }
}

/// One request over the socket file.
pub(super) fn request(socket: &Path, path: &str) -> Request {
    Request { url: format!("http://localhost{path}"), proto: "=http", socket: socket.to_str().map(String::from), resolve: None, headers: Vec::new() }
}

/// Held while a search is at work, so it isn't stopped as idle.
struct Busy<'a>(&'a Builtin);

impl Drop for Busy<'_> {
    fn drop(&mut self) {
        let mut i = self.0.lock();
        i.busy = false;
        i.used = Some(Instant::now());
    }
}

impl Builtin {
    pub fn new(setup: Setup) -> Self {
        let (spawner, work) = mpsc::channel::<Spawn>();
        std::thread::spawn(move || {
            for (mut command, reply) in work {
                let _ = reply.send(command.spawn());
            }
        });
        Builtin { setup, inner: Mutex::default(), spawner: Mutex::new(spawner) }
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        lock_on(&self.inner)
    }

    pub fn running(&self) -> bool {
        self.lock().running.is_some()
    }

    fn end(i: &mut Inner, why: &'static str) {
        i.stops += 1;
        i.why = why;
        i.running = None;
    }

    /// Striker is ending: it is stopped, and not started again.
    pub fn close(&self) {
        let mut i = self.lock();
        i.closed = true;
        Self::end(&mut i, "Striker is closing");
    }

    /// Stops it when web search (or this source) is off, for a game, or after
    /// its idle time; and notices one that died. Called every few seconds.
    pub fn tick(&self, wanted: bool) {
        if !self.running() {
            return;
        }
        let game = wanted && (self.setup.game)();
        let mut i = self.lock();
        let busy = i.busy;
        let idle = !busy && i.used.is_some_and(|u| u.elapsed() >= self.setup.idle);
        let dead = i.running.as_mut().is_some_and(|r| !busy && r.child.try_wait().ok().flatten().is_some());
        let why = if !wanted {
            "web search was turned off"
        } else if game {
            "a game started"
        } else if idle {
            "it was idle"
        } else if dead {
            "it stopped by itself"
        } else {
            return;
        };
        Self::end(&mut i, why);
    }

    /// Why it was stopped, if that happened since `mark`.
    fn stopped_since(&self, mark: u64) -> Option<String> {
        let i = self.lock();
        (i.stops != mark).then(|| format!("The built-in search was stopped: {}.", i.why))
    }

    /// A new box, not yet ready.
    fn launch(&self) -> Result<(Running, PathBuf), String> {
        if !self.setup.program.is_file() {
            return Err("The built-in search isn't installed (the package forge-search).".into());
        }
        if (self.setup.game)() {
            return Err("A game is running, so the built-in search wasn't started.".into());
        }
        let cannot = |e: std::io::Error| format!("The built-in search couldn't be started: {e}.");
        let run = self.setup.run.as_ref().ok_or("The built-in search needs a runtime folder (XDG_RUNTIME_DIR), and there is none.")?;
        std::fs::DirBuilder::new().recursive(true).mode(0o700).create(run).map_err(cannot)?;
        std::fs::set_permissions(run, std::fs::Permissions::from_mode(0o700)).map_err(cannot)?;
        sweep(run);
        let folder = run.join(format!("search-{}-{:08x}", std::process::id(), u32::from_ne_bytes(random()?)));
        std::fs::DirBuilder::new().mode(0o700).create(&folder).map_err(cannot)?;
        let socket = folder.join("s");
        let secret: String = random::<32>()?.iter().map(|b| format!("{b:02x}")).collect();
        let address = format!("unix://{}", socket.display());
        let mut command = Command::new("bwrap");
        command.args(box_args(&self.setup.program, &folder));
        command.env_clear().env("PATH", "/usr/bin").env("HOME", "/tmp").env("LANG", "C.UTF-8");
        command.env("SEARXNG_BIND_ADDRESS", address).env("SEARXNG_SECRET", secret);
        command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
        let (reply, spawned) = mpsc::channel();
        let gone = "The built-in search couldn't be started.";
        lock_on(&self.spawner).send((command, reply)).map_err(|_| gone)?;
        let mut child = spawned.recv().map_err(|_| gone)?.map_err(|e| {
            let _ = std::fs::remove_dir(&folder);
            if e.kind() == std::io::ErrorKind::NotFound { "bubblewrap isn't installed, so the built-in search can't be started.".into() } else { cannot(e) }
        })?;
        let (ready, said) = (Arc::new(AtomicBool::new(false)), Arc::new(Mutex::new(String::new())));
        child.stdout.take().into_iter().for_each(|s| follow(s, ready.clone(), said.clone()));
        child.stderr.take().into_iter().for_each(|s| follow(s, ready.clone(), said.clone()));
        Ok((Running { child, folder, ready, said }, socket))
    }

    /// The socket of one that is ready, starting it if need be.
    fn ensure(&self, stop: Stop) -> Result<(PathBuf, u64), String> {
        {
            let mut i = self.lock();
            if let Some(r) = &mut i.running {
                if r.ready.load(Ordering::SeqCst) && r.child.try_wait().ok().flatten().is_none() {
                    let socket = r.folder.join("s");
                    return Ok((socket, i.stops));
                }
                i.running = None;
            }
        }
        if stop() {
            return Err(STOPPED.into());
        }
        let (running, socket) = self.launch()?;
        let mark = {
            let mut i = self.lock();
            if i.closed {
                return Err(STOPPED.into());
            }
            i.used = Some(Instant::now());
            i.running = Some(running);
            i.stops
        };
        let end = Instant::now() + self.setup.ready;
        loop {
            if let Some(why) = self.stopped_since(mark) {
                return Err(why);
            }
            if stop() {
                Self::end(&mut self.lock(), "stopped");
                return Err(STOPPED.into());
            }
            {
                let mut i = self.lock();
                let Some(r) = &mut i.running else { continue };
                if r.child.try_wait().ok().flatten().is_some() {
                    // Let the last of its words arrive.
                    std::thread::sleep(Duration::from_millis(100));
                    let said = lock_on(&r.said).clone();
                    i.running = None;
                    return Err(format!("The built-in search stopped while starting. {said}").trim_end().into());
                }
            }
            if Instant::now() >= end {
                Self::end(&mut self.lock(), "it didn't start");
                return Err(format!("The built-in search wasn't ready after {} seconds.", self.setup.ready.as_secs()));
            }
            let late = || stop() || Instant::now() >= end;
            if curl(&request(&socket, "/healthz"), &late).is_ok_and(|r| r.status == 200) {
                if let Some(r) = &self.lock().running {
                    r.ready.store(true, Ordering::SeqCst);
                }
                return Ok((socket, mark));
            }
            std::thread::sleep(Duration::from_millis(100));
        }
    }

    /// Runs `ask` against one that is ready.
    pub fn with<T>(&self, stop: Stop, ask: impl FnOnce(&Path) -> Result<T, String>) -> Result<T, String> {
        self.lock().busy = true;
        let _busy = Busy(self);
        let (socket, mark) = self.ensure(stop)?;
        ask(&socket).map_err(|e| {
            if stop() {
                return STOPPED.into();
            }
            self.stopped_since(mark).unwrap_or(e)
        })
    }
}
