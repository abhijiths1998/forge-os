//! The broker: one thread, one `poll`. It sleeps until a program speaks or a
//! question times out; with no question up there is no timer at all.

use std::{
    collections::{BTreeSet, HashMap, HashSet},
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, RawFd},
        unix::{
            fs::PermissionsExt,
            net::{UnixListener, UnixStream},
        },
    },
    path::{Path, PathBuf},
    process::{Child, ChildStdout, Command, Stdio},
    time::{Duration, Instant},
};

use forge_ipc::{decode, encode};

use crate::{
    engine::{Engine, Out, Source, Verdict, Who, random_u64},
    identity,
    media::{Graph, User},
    ipc::{AppState, ClientMsg, Event, MAX_FRAME, PROTOCOL_VERSION, Reply, Request, Role, ServerMsg, Subject},
    types::{AppId, Effect, Permission, Term},
};

/// Which programs may take which role, by executable path. A program with the
/// user's full account could imitate these with effort (see the plan); a box
/// can't, because it can't reach the socket at all.
pub struct Roles(pub Vec<(PathBuf, Role)>);

impl Roles {
    /// The installed desktop; `launcher` is the broker's own binary.
    pub fn installed(launcher: &Path) -> Roles {
        let mut all = vec![(launcher.to_path_buf(), Role::Launcher)];
        for (path, role) in [
            ("/usr/bin/hearth-comp", Role::Gate),
            ("/usr/bin/hearth-portal", Role::Gate),
            ("/usr/lib/hearth/shell/hearth-shell", Role::Prompter),
            ("/usr/lib/hearth/settings/temper", Role::Admin),
            ("/usr/lib/smelter/smelter", Role::Admin),
        ] {
            all.push((PathBuf::from(path), role));
        }
        Roles(all)
    }

    fn of(&self, exe: &Path) -> HashSet<Role> {
        self.0.iter().filter(|(p, _)| p == exe).map(|(_, r)| *r).collect()
    }
}

struct Conn {
    stream: UnixStream,
    pid: i32,
    roles: HashSet<Role>,
    inbox: Vec<u8>,
    outbox: Vec<u8>,
    /// Set once Hello was read and the program identified.
    token: Option<u64>,
    subscribed: bool,
    /// The instance a launcher connection registered.
    instance: Option<String>,
    dead: bool,
}

pub struct Server {
    listener: UnixListener,
    roles: Roles,
    engine: Engine,
    conns: HashMap<u64, Conn>,
    next_conn: u64,
    /// PID namespace to instance.
    boxes: HashMap<u64, String>,
    /// Question id to the Checks waiting for it.
    waiting: HashMap<u64, Vec<(u64, u32)>>,
    /// Replies held until a gate says the taken-back stream is over.
    stopping: Vec<Stopping>,
    /// Streams reported running: by which connection, about whom. So that
    /// "off" still finds the app when the program has exited, and a gate that
    /// disappears takes its reports with it.
    held: Vec<Held>,
    /// Shares waiting for the compositor to say what there is.
    listing: Vec<Listing>,
    next_listing: u64,
    /// Questions with a picker, by question id.
    picks: HashMap<u64, Picking>,
    /// Where the compositor may put previews.
    previews: PathBuf,
    /// Where the boxes' home folders are, to say what a removal leaves.
    homes: Option<PathBuf>,
    media: Option<Media>,
}

/// The watcher of the PipeWire graph.
struct Media {
    command: PathBuf,
    /// `None` while there is no server to watch.
    running: Option<(Child, ChildStdout, Graph)>,
    /// When to try again, and how long the wait after that is.
    again: Instant,
    wait: Duration,
    seen: BTreeSet<(User, Permission)>,
}

impl Drop for Media {
    fn drop(&mut self) {
        if let Some((mut child, ..)) = self.running.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

/// The connection number under which the graph's streams are filed.
const GRAPH: u64 = 0;

struct Listing {
    request: u64,
    conn: u64,
    id: u32,
    who: Who,
    types: u32,
    by: Instant,
}

struct Picking {
    offered: Vec<String>,
    previews: Vec<String>,
    chosen: Option<String>,
}

/// How long the compositor has to say what there is. It answers at its next
/// draw, after drawing a preview of every window: well under a second, but
/// seconds on a machine that is very busy. Nobody is waiting on less (the
/// app's D-Bus call has 25 s), and past this it is not coming.
const SOURCES_MS: u64 = 10_000;

struct Held {
    conn: u64,
    subject: Subject,
    permission: Permission,
    app: AppId,
}

/// How long a gate has to end a stream before we stop saying "now".
pub const CONFIRM_MS: u64 = 1500;

struct Stopping {
    conn: u64,
    id: u32,
    app: AppId,
    /// What it is once the stream is over.
    then: Effect,
    by: Instant,
}

impl Server {
    /// Binds the socket (0600). Fails if a broker is already there.
    pub fn bind(socket: &Path, roles: Roles, engine: Engine) -> io::Result<Server> {
        if UnixStream::connect(socket).is_ok() {
            return Err(io::Error::new(io::ErrorKind::AddrInUse, "a broker is already running"));
        }
        // Made ready under another name, then moved into place: programs wait
        // for this socket and connect the moment it is there, and one that got
        // in before the listener asked for credentials would have bytes of no
        // known writer, and be dropped.
        let making = socket.with_extension("new");
        let _ = std::fs::remove_file(&making);
        let listener = UnixListener::bind(&making)?;
        std::fs::set_permissions(&making, std::fs::Permissions::from_mode(0o600))?;
        listener.set_nonblocking(true)?;
        // Every byte comes with its writer.
        pass_credentials(&listener)?;
        std::fs::rename(&making, socket)?;
        Ok(Server { listener, roles, engine, conns: HashMap::new(), next_conn: 1, boxes: HashMap::new(), waiting: HashMap::new(), stopping: Vec::new(), held: Vec::new(), listing: Vec::new(), next_listing: 1, picks: HashMap::new(), previews: socket.with_file_name("previews"), homes: None, media: None })
    }

    pub fn set_homes(&mut self, homes: PathBuf) {
        self.homes = Some(homes);
    }

    /// Watches the PipeWire graph with `pw-dump` for who records.
    pub fn watch_media(&mut self, command: PathBuf) {
        self.media = Some(Media { command, running: None, again: Instant::now(), wait: Duration::from_secs(1), seen: BTreeSet::new() });
        self.start_media();
    }

    fn start_media(&mut self) {
        let Some(media) = self.media.as_mut().filter(|m| m.running.is_none() && Instant::now() >= m.again) else { return };
        let child = Command::new(&media.command).args(["--monitor", "--no-colors"]).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn();
        media.running = child.ok().and_then(|mut child| {
            let out = child.stdout.take()?;
            // SAFETY: a descriptor we own.
            let flags = unsafe { libc::fcntl(out.as_raw_fd(), libc::F_GETFL) };
            unsafe { libc::fcntl(out.as_raw_fd(), libc::F_SETFL, flags | libc::O_NONBLOCK) };
            Some((child, out, Graph::default()))
        });
        if media.running.is_none() {
            media.again = Instant::now() + media.wait;
        }
    }

    fn read_media(&mut self) {
        let Some(media) = self.media.as_mut() else { return };
        let Some((child, out, graph)) = media.running.as_mut() else { return };
        let mut now = None;
        let mut buf = [0u8; 1 << 16];
        let ended = loop {
            match out.read(&mut buf) {
                Ok(0) => break true,
                Ok(n) => {
                    media.wait = Duration::from_secs(1);
                    now = graph.feed(&buf[..n]).or(now);
                }
                Err(e) => break e.kind() != io::ErrorKind::WouldBlock,
            }
        };
        if ended {
            let _ = child.kill();
            let _ = child.wait();
            media.running = None;
            media.again = Instant::now() + media.wait;
            // Seldom while there is nothing there.
            media.wait = (media.wait * 2).min(Duration::from_secs(60));
            now = Some(BTreeSet::new());
        }
        let Some(now) = now else { return };
        let before = std::mem::replace(&mut media.seen, now.clone());
        for (user, permission) in before.difference(&now) {
            self.graph_use(user, *permission, false);
        }
        for (user, permission) in now.difference(&before) {
            self.graph_use(user, *permission, true);
        }
    }

    fn graph_use(&mut self, user: &User, permission: Permission, on: bool) {
        let subject = match user {
            User::App(id) => Subject::Portal(id.clone()),
            User::Pid(pid) => {
                // The launcher's sound proxy records for a box and says so
                // itself, under the box's name.
                let exe = std::fs::read_link(format!("/proc/{pid}/exe")).unwrap_or_default();
                if on && self.roles.of(&exe).contains(&Role::Launcher) {
                    return;
                }
                Subject::Pid(*pid)
            }
        };
        self.in_use(GRAPH, subject, permission, on);
    }

    /// Serves until `stop` has something to read or is closed (`None`: forever).
    pub fn run(&mut self, stop: Option<RawFd>) -> io::Result<()> {
        loop {
            let ids: Vec<u64> = self.conns.keys().copied().collect();
            let mut fds = vec![pollfd(self.listener.as_raw_fd(), libc::POLLIN), pollfd(stop.unwrap_or(-1), libc::POLLIN)];
            for id in &ids {
                let c = &self.conns[id];
                let want = if c.outbox.is_empty() { libc::POLLIN } else { libc::POLLIN | libc::POLLOUT };
                fds.push(pollfd(c.stream.as_raw_fd(), want));
            }
            let confirm = self.stopping.iter().map(|s| s.by.saturating_duration_since(Instant::now()).as_millis() as u64 + 1).min();
            let media = self.media.as_ref();
            let watched = media.and_then(|m| m.running.as_ref()).map_or(-1, |(_, out, _)| out.as_raw_fd());
            let retry = media.filter(|m| m.running.is_none()).map(|m| m.again.saturating_duration_since(Instant::now()).as_millis() as u64 + 1);
            fds.push(pollfd(watched, libc::POLLIN));
            let listing = self.listing.iter().map(|l| l.by.saturating_duration_since(Instant::now()).as_millis() as u64 + 1).min();
            let next = self.engine.next_deadline().into_iter().chain(confirm).chain(listing).chain(retry).min();
            let wait = next.map_or(-1, |ms| ms.min(i32::MAX as u64) as i32);
            // SAFETY: a valid array of pollfd of this length.
            if unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as _, wait) } < 0 {
                let e = io::Error::last_os_error();
                if e.kind() == io::ErrorKind::Interrupted {
                    continue;
                }
                return Err(e);
            }
            if fds[1].revents != 0 {
                return Ok(());
            }
            self.engine.tick();
            self.start_media();
            if fds.last().is_some_and(|f| f.revents != 0) {
                self.read_media();
            }
            if fds[0].revents != 0 {
                self.accept();
            }
            for (id, fd) in ids.iter().zip(&fds[2..]) {
                if fd.revents & (libc::POLLIN | libc::POLLHUP | libc::POLLERR) != 0 {
                    self.read(*id);
                }
            }
            self.settle();
        }
    }

    fn accept(&mut self) {
        while let Ok((stream, _)) = self.listener.accept() {
            let Some((pid, uid)) = peer(&stream) else { continue };
            // Only this user, and never something inside one of our boxes.
            if uid != unsafe { libc::getuid() } || self.who(pid).1 != Who::Host || stream.set_nonblocking(true).is_err() {
                continue;
            }
            if self.conns.len() >= 128 {
                continue;
            }
            let conn = Conn {
                stream,
                pid,
                roles: HashSet::new(),
                inbox: Vec::new(),
                outbox: Vec::new(),
                token: None,
                subscribed: false,
                instance: None,
                dead: false,
            };
            self.conns.insert(self.next_conn, conn);
            self.next_conn += 1;
        }
    }

    fn who(&self, pid: i32) -> (Option<String>, Who) {
        identity::resolve(pid, &self.boxes, |i| self.engine.app_of_instance(i).cloned())
    }

    fn subject(&self, subject: &Subject) -> Who {
        match subject {
            Subject::Instance(i) => {
                self.engine.app_of_instance(i).cloned().map_or(Who::Unknown, |app| Who::App { app, flatpak: false })
            }
            Subject::Pid(pid) => self.who(*pid).1,
            Subject::Portal(id) if id.is_empty() => Who::Host,
            // The portal frontend worked it out from .flatpak-info.
            Subject::Portal(id) => AppId::new(id).map_or(Who::Unknown, |app| {
                let ours = self.engine.instances_of(&app).next().is_some();
                Who::App { app, flatpak: !ours }
            }),
        }
    }

    fn read(&mut self, id: u64) {
        let Some(conn) = self.conns.get_mut(&id) else { return };
        let mut buf = [0u8; 4096];
        loop {
            match receive(&conn.stream, &mut buf) {
                Ok((0, _)) => {
                    conn.dead = true;
                    break;
                }
                // Written by someone other than who connected: a shared socket.
                Ok((_, from)) if from != Some(conn.pid) => {
                    conn.dead = true;
                    conn.inbox.clear();
                    break;
                }
                Ok((n, _)) => conn.inbox.extend_from_slice(&buf[..n]),
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
                Err(_) => {
                    conn.dead = true;
                    break;
                }
            }
            if conn.inbox.len() > MAX_FRAME + 4 {
                break;
            }
        }
        loop {
            let Some(conn) = self.conns.get_mut(&id) else { return };
            if conn.inbox.len() < 4 {
                return;
            }
            let len = u32::from_le_bytes([conn.inbox[0], conn.inbox[1], conn.inbox[2], conn.inbox[3]]) as usize;
            if len > MAX_FRAME {
                conn.dead = true;
                return;
            }
            if conn.inbox.len() < 4 + len {
                return;
            }
            let msg = decode::<ClientMsg>(&conn.inbox[4..4 + len]);
            conn.inbox.drain(..4 + len);
            match msg {
                Ok(ClientMsg::Hello { version, .. }) if conn.token.is_none() && version == PROTOCOL_VERSION => {
                    let exe = std::fs::read_link(format!("/proc/{}/exe", conn.pid));
                    conn.roles = exe.map(|e| self.roles.of(&e)).unwrap_or_default();
                    let token = random_u64();
                    conn.token = Some(token);
                    send(conn, &ServerMsg::Welcome { version: PROTOCOL_VERSION, token });
                }
                Ok(ClientMsg::Subscribe) if conn.token.is_some() => self.subscribe(id),
                Ok(ClientMsg::Request { id: req_id, token, req }) if conn.token == Some(token) => {
                    if let Some(result) = self.handle(id, req_id, req) {
                        self.reply(id, req_id, result);
                    }
                    self.settle();
                }
                _ => {
                    conn.dead = true;
                    return;
                }
            }
        }
    }

    fn subscribe(&mut self, id: u64) {
        let prompter = |c: &Conn| c.subscribed && c.roles.contains(&Role::Prompter);
        let other = self.conns.iter().any(|(i, c)| *i != id && prompter(c));
        let Some(conn) = self.conns.get_mut(&id) else { return };
        conn.subscribed = true;
        if conn.roles.contains(&Role::Prompter) {
            // A shell that restarted can be back before its old socket closes
            // (a program it was starting still holds a copy). It is a new one
            // all the same: nothing from before may answer.
            if other {
                self.engine.set_prompter(false);
            }
            for q in self.engine.shown() {
                send(conn, &ServerMsg::Event(Event::Ask(q)));
            }
            send(conn, &ServerMsg::Event(Event::InUse(self.engine.in_use())));
            self.engine.set_prompter(true);
        }
    }

    fn reply(&mut self, conn: u64, id: u32, result: Result<Reply, String>) {
        if let Some(c) = self.conns.get_mut(&conn) {
            send(c, &ServerMsg::Reply { id, result });
        }
    }

    /// `None`: the reply comes later.
    fn handle(&mut self, conn: u64, req_id: u32, req: Request) -> Option<Result<Reply, String>> {
        use Request::*;
        let c = self.conns.get(&conn)?;
        let (pid, has) = (c.pid, c.roles.clone());
        let allowed: &[Role] = match &req {
            Register(_) | Ready { .. } => &[Role::Launcher],
            Check { .. } | InUse { .. } | Share { .. } | Sources { .. } | SourceGone { .. } => &[Role::Gate],
            Locked(_) => &[Role::Gate, Role::Prompter],
            Answer { .. } | Choose { .. } => &[Role::Prompter],
            Stop { .. } | Apps => &[Role::Admin, Role::Prompter],
            Set { .. } | TakeEverything { .. } | SetKind { .. } | SetFlags { .. } | SetRisks { .. } | Activity | ResetStore | Forget { .. } => &[Role::Admin],
        };
        // A launcher may also ask and report for the box it started: that is
        // how sound gets the microphone question.
        let own = match &req {
            Check { subject: Subject::Instance(i), .. } | InUse { subject: Subject::Instance(i), .. } => {
                has.contains(&Role::Launcher) && self.conns.values().any(|c| c.pid == pid && c.instance.as_ref() == Some(i))
            }
            _ => false,
        };
        if !own && !allowed.iter().any(|r| has.contains(r)) {
            return Some(Err("this program may not ask that".into()));
        }
        let text = |e: crate::engine::Refused| e.to_string();
        Some(match req {
            Register(launch) => {
                if self.conns[&conn].instance.is_some() {
                    return Some(Err("already registered".into()));
                }
                let instance = format!("{:016x}", random_u64());
                let grants = self.engine.launch(&instance, &launch);
                self.conns.get_mut(&conn)?.instance = Some(instance.clone());
                Ok(Reply::Registered { instance, grants })
            }
            Ready { instance, pids } => {
                if self.conns[&conn].instance.as_deref() != Some(instance.as_str()) {
                    return Some(Err("not your instance".into()));
                }
                let ours = identity::pid_namespace(std::process::id() as i32);
                let mut found = Vec::new();
                for p in pids {
                    // Only the launcher's own children, in namespaces of their own.
                    match identity::pid_namespace(p) {
                        Some(ns) if identity::descends_from(p, pid) && Some(ns) != ours && !self.boxes.contains_key(&ns) => {
                            found.push(ns)
                        }
                        _ => return Some(Err("not a box of yours".into())),
                    }
                }
                self.boxes.extend(found.into_iter().map(|ns| (ns, instance.clone())));
                Ok(Reply::Ok)
            }
            Check { subject, permission, app_words } => {
                let who = self.subject(&subject);
                match self.engine.check(&who, permission, app_words.as_deref()) {
                    Verdict::Allow => Ok(Reply::Decision(true)),
                    Verdict::Deny => Ok(Reply::Decision(false)),
                    Verdict::Wait(q) => {
                        let list = self.waiting.entry(q).or_default();
                        if list.iter().filter(|(c, _)| *c == conn).count() >= 16 {
                            return Some(Ok(Reply::Decision(false)));
                        }
                        list.push((conn, req_id));
                        return None;
                    }
                }
            }
            InUse { subject, permission, on } => {
                self.in_use(conn, subject, permission, on);
                Ok(Reply::Ok)
            }
            Locked(locked) => {
                self.engine.set_locked(locked);
                Ok(Reply::Ok)
            }
            Answer { question, nonce, allow } => self.engine.answer(question, nonce, allow).map(|()| Reply::Ok).map_err(text),
            Apps => {
                let apps = self
                    .engine
                    .store()
                    .apps()
                    .iter()
                    .map(|(app, record)| AppState {
                        app: app.clone(),
                        record: record.clone(),
                        running: self.engine.instances_of(app).next().is_some(),
                    })
                    .collect();
                Ok(Reply::Apps { apps, store_broken: self.engine.store().broken().map(str::to_string) })
            }
            Set { app, permission, setting } => {
                let result = self.engine.set(&app, permission, setting);
                return self.changed(conn, req_id, app, result);
            }
            Stop { app, permission, close_app } => {
                let result = self.engine.stop(&app, permission);
                if close_app {
                    self.tell_launchers(&app, Event::Close);
                }
                return self.changed(conn, req_id, app, result);
            }
            TakeEverything { app } => {
                let result = self.engine.take_everything(&app);
                return self.changed(conn, req_id, app, result);
            }
            SetKind { app, kind, password } => {
                self.engine.set_kind(&app, kind, password.as_ref().map(|s| s.0.as_slice())).map(Reply::Changed).map_err(text)
            }
            SetFlags { app, x11, userns, gpu } => self.engine.set_flags(&app, x11, userns, gpu).map(Reply::Changed).map_err(text),
            SetRisks { app, x11, userns, gpu, password } => {
                self.engine.set_risks(&app, x11, userns, gpu, password.as_ref().map(|s| s.0.as_slice())).map(Reply::Changed).map_err(text)
            }
            Activity => Ok(Reply::Activity(self.engine.activity())),
            ResetStore => self.engine.reset_store().map(|()| Reply::Ok).map_err(text),
            Share { subject, types } => {
                let who = self.subject(&subject);
                if self.engine.sharer(&who).is_none() || self.listing.iter().filter(|l| l.conn == conn).count() >= 4 {
                    // The journal's to keep: with no shell, or for an app that
                    // may not, nothing else says why.
                    eprintln!("touchstone: a share was refused without asking");
                    return Some(Ok(Reply::Picked(None)));
                }
                let request = self.next_listing;
                self.next_listing += 1;
                let by = Instant::now() + Duration::from_millis(SOURCES_MS);
                self.listing.push(Listing { request, conn, id: req_id, who, types, by });
                self.broadcast(&[Role::Gate], Event::ListSources { request, types });
                return None;
            }
            Sources { request, sources } => {
                self.sources(request, sources);
                Ok(Reply::Ok)
            }
            Choose { question, nonce, source } => {
                if !self.picks.get(&question).is_some_and(|p| p.offered.contains(&source)) {
                    return Some(Err("that isn't there to share".into()));
                }
                let result = self.engine.answer(question, nonce, Some(Term::Once));
                if let (Ok(()), Some(p)) = (&result, self.picks.get_mut(&question)) {
                    p.chosen = Some(source);
                }
                result.map(|()| Reply::Ok).map_err(text)
            }
            Forget { app } => self.engine.forget(&app).map_err(text).map(|()| {
                let home = self.homes.as_ref().map(|h| h.join(app.as_str()));
                let data_kept = home.filter(|h| h.is_dir()).map(|h| h.to_string_lossy().into_owned());
                Reply::Forgotten { data_kept }
            }),
            SourceGone { source } => {
                for p in self.picks.values_mut() {
                    p.offered.retain(|s| *s != source);
                }
                let asked: &[Role] = if self.engine.source_gone(&source) { &[Role::Gate, Role::Prompter] } else { &[Role::Gate] };
                self.broadcast(asked, Event::SourceGone { source });
                Ok(Reply::Ok)
            }
        })
    }

    /// The compositor said what there is: now the user can be asked.
    fn sources(&mut self, request: u64, mut sources: Vec<Source>) {
        sources.truncate(64);
        let previews: Vec<String> = sources.iter().filter_map(|s| s.preview.clone()).collect();
        let Some(at) = self.listing.iter().position(|l| l.request == request) else {
            self.forget_previews(&previews);
            return;
        };
        let l = self.listing.remove(at);
        sources.retain(|s| l.types & if s.window { 2 } else { 1 } != 0);
        let offered = sources.iter().map(|s| s.id.clone()).collect();
        match self.engine.share(&l.who, sources) {
            Verdict::Wait(q) => {
                self.waiting.entry(q).or_default().push((l.conn, l.id));
                self.picks.insert(q, Picking { offered, previews, chosen: None });
            }
            _ => {
                self.forget_previews(&previews);
                self.reply(l.conn, l.id, Ok(Reply::Picked(None)));
            }
        }
    }

    fn forget_previews(&self, paths: &[String]) {
        for path in paths.iter().map(Path::new).filter(|p| p.parent() == Some(&self.previews)) {
            let _ = std::fs::remove_file(path);
        }
    }

    fn end_listing(&mut self) {
        let now = Instant::now();
        while let Some(at) = self.listing.iter().position(|l| l.by <= now) {
            let l = self.listing.remove(at);
            eprintln!("touchstone: the compositor did not list what there is to share within {} s", SOURCES_MS / 1000);
            self.broadcast(&[Role::Prompter], Event::ShareFailed);
            self.reply(l.conn, l.id, Ok(Reply::Picked(None)));
        }
    }

    /// "It is taken back" waits for the gate to say the stream is over.
    fn changed(
        &mut self,
        conn: u64,
        id: u32,
        app: AppId,
        result: Result<Effect, crate::engine::Refused>,
    ) -> Option<Result<Reply, String>> {
        match result {
            Ok(then) if then != Effect::NeedsRestart && self.engine.ending(&app) => {
                let by = Instant::now() + Duration::from_millis(CONFIRM_MS);
                self.stopping.push(Stopping { conn, id, app, then, by });
                None
            }
            result => Some(result.map(Reply::Changed).map_err(|e| e.to_string())),
        }
    }

    fn confirm_stops(&mut self) {
        let mut i = 0;
        while i < self.stopping.len() {
            let ending = self.engine.ending(&self.stopping[i].app);
            if ending && Instant::now() < self.stopping[i].by {
                i += 1;
                continue;
            }
            let s = self.stopping.remove(i);
            let effect = if ending { Effect::NeedsRestart } else { s.then };
            self.reply(s.conn, s.id, Ok(Reply::Changed(effect)));
        }
    }

    fn in_use(&mut self, conn: u64, subject: Subject, permission: Permission, on: bool) {
        // Each connection's report is its own: an app may have two shares, and
        // the end of one is not the end of the other.
        let at = self.held.iter().position(|h| h.conn == conn && h.subject == subject && h.permission == permission);
        if !on {
            match at.map(|i| self.held.remove(i)) {
                Some(h) => self.let_go(&h.app, permission),
                None => {
                    if let Who::App { app, .. } = self.subject(&subject) {
                        self.let_go(&app, permission);
                    }
                }
            }
            return;
        }
        let app = match self.subject(&subject) {
            Who::App { app, .. } => Some(app),
            Who::Host => match subject {
                Subject::Pid(p) => std::fs::read_link(format!("/proc/{p}/exe"))
                    .ok()
                    .and_then(|e| self.engine.program(&e.file_name()?.to_string_lossy())),
                _ => None,
            },
            Who::Unknown => None,
        };
        let Some(app) = app else { return };
        self.engine.used(&app, permission, true);
        if at.is_none() {
            self.held.push(Held { conn, subject, permission, app });
        }
    }

    /// The stream is over, unless someone else still reports the app's.
    fn let_go(&mut self, app: &AppId, permission: Permission) {
        if !self.held.iter().any(|h| h.app == *app && h.permission == permission) {
            self.engine.used(app, permission, false);
        }
    }

    fn tell_launchers(&mut self, app: &AppId, event: Event) {
        let instances: Vec<String> = self.engine.instances_of(app).map(str::to_string).collect();
        for c in self.conns.values_mut() {
            if c.instance.as_ref().is_some_and(|i| instances.contains(i)) {
                send(c, &ServerMsg::Event(event.clone()));
            }
        }
    }

    fn broadcast(&mut self, roles: &[Role], event: Event) {
        for c in self.conns.values_mut() {
            if c.subscribed && roles.iter().any(|r| c.roles.contains(r)) {
                send(c, &ServerMsg::Event(event.clone()));
            }
        }
    }

    /// Delivers what the engine queued, writes what waits, drops the dead.
    fn settle(&mut self) {
        loop {
            self.confirm_stops();
            self.end_listing();
            let events = self.engine.take_events();
            for out in &events {
                match out {
                    Out::Ask(q) => self.broadcast(&[Role::Prompter], Event::Ask(q.clone())),
                    Out::Withdrawn(q) => self.broadcast(&[Role::Prompter], Event::Withdrawn(*q)),
                    Out::Answered { question, allow } => {
                        let pick = self.picks.remove(question);
                        if let Some(p) = &pick {
                            self.forget_previews(&p.previews);
                        }
                        let reply = match pick {
                            Some(p) => Reply::Picked(p.chosen.filter(|_| *allow)),
                            None => Reply::Decision(*allow),
                        };
                        for (conn, id) in self.waiting.remove(question).unwrap_or_default() {
                            // The compositor captures for this share only.
                            if matches!(reply, Reply::Picked(Some(_)))
                                && let Some(pid) = self.conns.get(&conn).map(|c| c.pid)
                            {
                                self.broadcast(&[Role::Gate], Event::Shared { pid });
                            }
                            self.reply(conn, id, Ok(reply.clone()));
                        }
                    }
                    Out::Revoked { app, permission } => self.revoked(app, *permission),
                    Out::InUse => {
                        let uses = self.engine.in_use();
                        self.broadcast(&[Role::Prompter, Role::Admin], Event::InUse(uses));
                    }
                    Out::Changed => self.broadcast(&[Role::Admin], Event::Changed),
                }
            }
            for c in self.conns.values_mut() {
                flush(c);
            }
            let dead: Vec<u64> = self.conns.iter().filter(|(_, c)| c.dead).map(|(id, _)| *id).collect();
            for id in &dead {
                let Some(c) = self.conns.remove(id) else { continue };
                for list in self.waiting.values_mut() {
                    list.retain(|(conn, _)| conn != id);
                }
                self.stopping.retain(|s| s.conn != *id);
                self.listing.retain(|l| l.conn != *id);
                let mut i = 0;
                while i < self.held.len() {
                    if self.held[i].conn == *id {
                        let h = self.held.remove(i);
                        self.let_go(&h.app, h.permission);
                    } else {
                        i += 1;
                    }
                }
                if let Some(instance) = c.instance.clone() {
                    self.boxes.retain(|_, i| *i != instance);
                    self.engine.closed(&instance);
                }
                let prompter = |c: &Conn| c.subscribed && c.roles.contains(&Role::Prompter);
                if prompter(&c) && !self.conns.values().any(prompter) {
                    self.engine.set_prompter(false);
                }
            }
            if events.is_empty() && dead.is_empty() {
                return;
            }
        }
    }

    fn revoked(&mut self, app: &AppId, permission: Permission) {
        let instances: Vec<String> = self.engine.instances_of(app).map(str::to_string).collect();
        let event = Event::Revoked { app: app.clone(), permission, instances };
        match permission {
            Permission::Files(folder) => self.tell_launchers(app, Event::Detach(folder)),
            // The box's sound goes through its launcher.
            Permission::Microphone => self.tell_launchers(app, event.clone()),
            _ => {}
        }
        self.broadcast(&[Role::Gate], event);
    }
}

fn pollfd(fd: RawFd, events: i16) -> libc::pollfd {
    libc::pollfd { fd, events, revents: 0 }
}

fn send(c: &mut Conn, msg: &ServerMsg) {
    match encode(msg) {
        Ok(bytes) => c.outbox.extend(bytes),
        Err(_) => c.dead = true,
    }
    flush(c);
}

fn flush(c: &mut Conn) {
    while !c.outbox.is_empty() {
        match c.stream.write(&c.outbox) {
            Ok(n) if n > 0 => {
                c.outbox.drain(..n);
            }
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
            _ => {
                c.outbox.clear();
                c.dead = true;
            }
        }
    }
    // A peer that doesn't read is not waited for.
    if c.outbox.len() > 4 * MAX_FRAME {
        c.dead = true;
    }
}

/// The pid and uid on the other end, as the kernel recorded them.
fn peer(stream: &UnixStream) -> Option<(i32, u32)> {
    let mut cred = libc::ucred { pid: 0, uid: 0, gid: 0 };
    let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    // SAFETY: the option writes a ucred of the given length.
    let rc = unsafe {
        libc::getsockopt(stream.as_raw_fd(), libc::SOL_SOCKET, libc::SO_PEERCRED, (&raw mut cred).cast(), &mut len)
    };
    (rc == 0 && cred.pid > 0).then_some((cred.pid, cred.uid))
}

fn pass_credentials(socket: &UnixListener) -> io::Result<()> {
    let on: libc::c_int = 1;
    // SAFETY: an int option on our own socket.
    let rc = unsafe {
        libc::setsockopt(socket.as_raw_fd(), libc::SOL_SOCKET, libc::SO_PASSCRED, (&raw const on).cast(), size_of_val(&on) as _)
    };
    if rc == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
}

/// Some bytes, and the process the kernel says wrote them.
fn receive(stream: &UnixStream, buf: &mut [u8]) -> io::Result<(usize, Option<i32>)> {
    // Room for the credentials, aligned; descriptors sent along don't fit and
    // are dropped by the kernel.
    let mut control = [0u64; 8];
    let mut iov = libc::iovec { iov_base: buf.as_mut_ptr().cast(), iov_len: buf.len() };
    // SAFETY: a zeroed msghdr pointed at live buffers; the control messages
    // are walked with the libc macros.
    unsafe {
        let mut msg: libc::msghdr = std::mem::zeroed();
        msg.msg_iov = &mut iov;
        msg.msg_iovlen = 1;
        msg.msg_control = control.as_mut_ptr().cast();
        msg.msg_controllen = libc::CMSG_SPACE(size_of::<libc::ucred>() as u32) as _;
        let n = libc::recvmsg(stream.as_raw_fd(), &mut msg, libc::MSG_CMSG_CLOEXEC);
        if n < 0 {
            return Err(io::Error::last_os_error());
        }
        let mut from = None;
        let mut c = libc::CMSG_FIRSTHDR(&msg);
        while !c.is_null() {
            if (*c).cmsg_level == libc::SOL_SOCKET && (*c).cmsg_type == libc::SCM_CREDENTIALS {
                from = Some(std::ptr::read_unaligned(libc::CMSG_DATA(c).cast::<libc::ucred>()).pid);
            }
            c = libc::CMSG_NXTHDR(&msg, c);
        }
        Ok((n as usize, from))
    }
}
