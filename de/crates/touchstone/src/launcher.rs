//! `touchstone run`: asks the broker what an app may have, then builds its box
//! with bubblewrap: own namespaces and home, a tagged Wayland socket, a
//! filtered bus, a system-call filter. Whatever can't be set up is left out,
//! never widened.

use std::{
    ffi::{OsStr, OsString},
    fs,
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd},
        unix::{
            ffi::OsStrExt,
            fs::{DirBuilderExt, MetadataExt, PermissionsExt},
            process::CommandExt,
        },
    },
    path::{Component, Path, PathBuf},
    process::{Child, Command},
    sync::{Arc, Mutex},
};

use sha2::{Digest, Sha256};

use crate::{
    Paths,
    audio::{self, Microphone},
    engine::{Grants, Launch, random_u64},
    identity::ini_value,
    install::{self, Install},
    ipc::{Client, Event, Reply, Request, Subject},
    seccomp,
    types::{AppId, Folder, Kind, Permission, element},
    wayland,
};

#[derive(Debug, Clone)]
pub struct App {
    pub id: AppId,
    pub name: String,
    pub argv: Vec<OsString>,
    /// A program given as a file: bound into the box, read-only.
    pub file: Option<PathBuf>,
    /// A program unpacked from a package: its folder, and `argv` starts it
    /// there.
    pub install: Option<Install>,
    pub downloaded: bool,
    pub contained_by_default: bool,
    /// Flatpak boxes its own apps; they are only started.
    pub flatpak: bool,
}

/// What the launcher takes from the session it runs in.
#[derive(Clone, Debug)]
pub struct Session {
    pub paths: Paths,
    /// The compositor's socket.
    pub wayland: Option<PathBuf>,
    /// The session bus address.
    pub bus: Option<String>,
    /// DISPLAY's number and the Xauthority file.
    pub x11: Option<(u32, Option<PathBuf>)>,
    /// This program, to run inside the box as `box-init`.
    pub init: PathBuf,
    /// Harmless variables passed on (language, desktop, cursor).
    pub vars: Vec<(OsString, OsString)>,
}

impl Session {
    pub fn from_env() -> Option<Session> {
        let paths = Paths::from_env()?;
        let wayland = std::env::var_os("WAYLAND_DISPLAY").map(|d| paths.runtime.join(d));
        let x11 = std::env::var("DISPLAY").ok().and_then(|d| {
            let number = d.strip_prefix(':')?.split('.').next()?.parse().ok()?;
            Some((number, std::env::var_os("XAUTHORITY").map(PathBuf::from)))
        });
        let keep = |k: &str| {
            matches!(
                k,
                "LANG" | "LANGUAGE" | "TERM" | "TZ" | "XDG_CURRENT_DESKTOP" | "XDG_SESSION_TYPE" | "XCURSOR_THEME" | "XCURSOR_SIZE"
                    // Which graphics driver: the NVIDIA one isn't found without.
                    | "GBM_BACKEND" | "__GLX_VENDOR_LIBRARY_NAME" | "LIBVA_DRIVER_NAME"
            )
                || k.starts_with("LC_")
        };
        Some(Session {
            wayland,
            bus: std::env::var("DBUS_SESSION_BUS_ADDRESS").ok(),
            x11,
            init: std::env::current_exe().ok()?,
            vars: std::env::vars_os().filter(|(k, _)| k.to_str().is_some_and(keep)).collect(),
            paths,
        })
    }
}

fn err(text: impl Into<String>) -> io::Error {
    io::Error::other(text.into())
}

// --- What to run ---------------------------------------------------------------------

/// A desktop id, or (with a `/` in it) a program file.
pub fn resolve(paths: &Paths, target: &str, args: &[OsString]) -> io::Result<App> {
    let mut app = if target.contains('/') { from_file(paths, Path::new(target))? } else { from_desktop(paths, target)? };
    app.argv.extend(args.iter().cloned());
    Ok(app)
}

fn from_file(paths: &Paths, path: &Path) -> io::Result<App> {
    let name_of = |p: &Path| p.file_name().map(|n| n.to_string_lossy().into_owned());
    if let Some((id, found, _)) = install::find(paths, path)? {
        let path = fs::canonicalize(path)?;
        return Ok(App {
            id,
            name: install::display_name(paths, &path).or_else(|| name_of(&path)).ok_or_else(|| err("no file name"))?,
            argv: vec![path.into()],
            file: None,
            install: Some(found),
            downloaded: true,
            contained_by_default: true,
            flatpak: false,
        });
    }
    let path = fs::canonicalize(path)?;
    let meta = fs::metadata(&path)?;
    if !meta.is_file() || meta.permissions().mode() & 0o111 == 0 {
        return Err(err("not a program that can be run"));
    }
    let name = path.file_name().ok_or_else(|| err("no file name"))?.to_string_lossy().into_owned();
    // The id follows the contents and the place: a different program put
    // there doesn't inherit what this one was allowed.
    let mut hash = Sha256::new();
    hash.update(path.as_os_str().as_bytes());
    hash.update([0]);
    io::copy(&mut fs::File::open(&path)?, &mut hash)?;
    let digest: String = hash.finalize().iter().take(8).map(|b| format!("{b:02x}")).collect();
    let id = AppId::new(&format!("file.{}.h{digest}", element(&name))).ok_or_else(|| err("no id for this file"))?;
    Ok(App {
        id,
        argv: vec![Path::new("/app").join(&name).into()],
        name: install::display_name(paths, &path).unwrap_or(name),
        file: Some(path),
        install: None,
        downloaded: true,
        contained_by_default: true,
        flatpak: false,
    })
}

fn from_desktop(paths: &Paths, id: &str) -> io::Result<App> {
    let stem = id.strip_suffix(".desktop").unwrap_or(id);
    let name = format!("{stem}.desktop");
    let (dir, text) = paths
        .data_dirs
        .iter()
        .find_map(|d| fs::read_to_string(d.join("applications").join(&name)).ok().map(|t| (d, t)))
        .ok_or_else(|| err(format!("no app called {stem}")))?;
    let get = |key| ini_value(&text, "Desktop Entry", key);
    let exec = get("Exec").ok_or_else(|| err("the desktop entry starts nothing"))?;
    let argv = exec_argv(exec);
    if argv.is_empty() {
        return Err(err("the desktop entry starts nothing"));
    }
    let flatpak = get("X-Flatpak").is_some();
    let id = match get("X-Flatpak").and_then(AppId::new) {
        Some(id) => id,
        None => AppId::from_desktop(stem).ok_or_else(|| err("not an app id"))?,
    };
    // Website apps and what Smelter installed are contained unless the user
    // chose otherwise.
    let website = get("X-Diecast").is_some() || argv[0] == "diecast";
    let outside = get("X-Smelter").is_some() || website;
    // Installed by a package manager, or a website the user added: everything
    // else counts as downloaded (no network until given). "A package
    // manager" is checked on the file, not on where the environment says to
    // look: root's, under the name asked for.
    let packaged = *dir != paths.data && installed_by_root(&dir.join("applications").join(&name));
    let downloaded = get("X-Smelter").is_some() || (!packaged && !website);
    Ok(App {
        id,
        name: get("Name").unwrap_or(stem).to_string(),
        argv,
        file: None,
        install: None,
        downloaded,
        contained_by_default: outside,
        flatpak,
    })
}

fn installed_by_root(entry: &Path) -> bool {
    fs::canonicalize(entry).ok().filter(|real| real.file_name() == entry.file_name()).and_then(|real| fs::metadata(real).ok()).is_some_and(|m| m.uid() == 0)
}

/// A desktop entry's Exec line without its field codes.
pub fn exec_argv(exec: &str) -> Vec<OsString> {
    let (mut out, mut word, mut quoted, mut started) = (Vec::new(), String::new(), false, false);
    let mut chars = exec.chars();
    while let Some(c) = chars.next() {
        match c {
            '"' => (quoted, started) = (!quoted, true),
            '\\' if quoted => word.extend(chars.next()),
            '%' => {
                if chars.next() == Some('%') {
                    word.push('%');
                    started = true;
                }
            }
            c if c.is_whitespace() && !quoted => {
                if started {
                    out.push(OsString::from(std::mem::take(&mut word)));
                    started = false;
                }
            }
            c => {
                word.push(c);
                started = true;
            }
        }
    }
    if started {
        out.push(word.into());
    }
    out
}

// --- Folders -------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq)]
pub struct Bind {
    pub source: PathBuf,
    pub dest: PathBuf,
    pub read_only: bool,
}

/// Whether a granted path may really be handed over. A link from an innocent
/// name to the keyring must not work.
pub(crate) fn may_hand_out(paths: &Paths, real: &Path) -> bool {
    let Ok(home) = fs::canonicalize(&paths.home) else { return false };
    let private = [&paths.data, &paths.state, &paths.config, &paths.runtime];
    if home.starts_with(real) || private.iter().any(|p| fs::canonicalize(p).is_ok_and(|p| p.starts_with(real) || real.starts_with(&p))) {
        return false;
    }
    match real.strip_prefix(&home) {
        Ok(rest) => rest.components().all(|c| matches!(c, Component::Normal(n) if !n.as_bytes().starts_with(b"."))),
        Err(_) => ["/mnt", "/media", "/run/media"].iter().any(|p| real.starts_with(p)),
    }
}

/// Where a named folder is, as the user's XDG settings have it.
fn folder_path(paths: &Paths, folder: Folder) -> Option<PathBuf> {
    let name = folder.dir_name()?;
    let key = format!("XDG_{}_DIR=", if folder == Folder::Downloads { "DOWNLOAD".into() } else { name.to_uppercase() });
    let configured = fs::read_to_string(paths.config.join("user-dirs.dirs")).ok().and_then(|text| {
        let value = text.lines().find_map(|l| l.trim().strip_prefix(&key))?.trim_matches('"').to_string();
        match value.strip_prefix("$HOME/") {
            Some(rest) => Some(paths.home.join(rest)),
            None => value.starts_with('/').then(|| PathBuf::from(value)),
        }
    });
    Some(configured.unwrap_or_else(|| paths.home.join(name)))
}

/// What a folder grant binds. "Home folder" is every entry that isn't hidden:
/// dot files (keys, keyrings, shell start-up files, autostart) are never
/// handed out, and `~/bin` only to read.
pub fn folder_binds(paths: &Paths, folder: Folder) -> Vec<Bind> {
    let bind = |dest: PathBuf, read_only: bool| {
        let source = fs::canonicalize(&dest).ok()?;
        may_hand_out(paths, &source).then_some(Bind { source, dest, read_only })
    };
    match folder_path(paths, folder) {
        Some(dir) => bind(dir, false).filter(|b| b.source.is_dir() && b.dest.starts_with(&paths.home)).into_iter().collect(),
        None => {
            let mut all: Vec<Bind> = fs::read_dir(&paths.home)
                .into_iter()
                .flatten()
                .flatten()
                .filter(|e| !e.file_name().as_bytes().starts_with(b"."))
                .filter_map(|e| bind(e.path(), e.file_name() == "bin"))
                .collect();
            all.sort_by(|a, b| a.dest.cmp(&b.dest));
            all
        }
    }
}

/// The app owns its home, so it may have left a link where something is about
/// to be mounted. Remove any on the way.
fn clear_links(app_home: &Path, relative: &Path) -> io::Result<()> {
    let mut at = app_home.to_path_buf();
    for part in relative.components() {
        at.push(part);
        if fs::symlink_metadata(&at).is_ok_and(|m| m.file_type().is_symlink()) {
            fs::remove_file(&at)?;
        }
    }
    Ok(())
}

// --- The box -------------------------------------------------------------------------

/// Everything bubblewrap is told apart from file descriptors and the command.
pub fn box_args(session: &Session, app: &App, grants: &Grants, dir: &Path, folders: &[Bind]) -> Vec<OsString> {
    let paths = &session.paths;
    let home = paths.home.as_path();
    let run = PathBuf::from(format!("/run/user/{}", unsafe { libc::getuid() }));
    let mut a: Vec<OsString> = Vec::new();
    macro_rules! arg {
        ($($x:expr),+) => {{ $( a.push(AsRef::<OsStr>::as_ref(&$x).to_os_string()); )+ }};
    }
    arg!("--unshare-user", "--unshare-pid", "--unshare-ipc", "--unshare-uts", "--unshare-cgroup-try");
    if !grants.network {
        arg!("--unshare-net");
    }
    if !grants.userns {
        arg!("--disable-userns");
    }
    arg!("--die-with-parent", "--new-session", "--hostname", "box", "--cap-drop", "ALL", "--clearenv");

    for top in ["usr", "opt"] {
        match brought(app.install.as_ref(), top) {
            Some(args) => a.extend(args),
            None => arg!("--ro-bind-try", format!("/{top}"), format!("/{top}")),
        }
    }
    for (link, to) in [("/bin", "usr/bin"), ("/sbin", "usr/bin"), ("/lib", "usr/lib"), ("/lib64", "usr/lib")] {
        arg!("--symlink", to, link);
    }
    let mut etc = vec![
        "ld.so.cache", "ld.so.conf", "ld.so.conf.d", "fonts", "localtime", "ssl", "ca-certificates", "pki", "alternatives",
        "xdg", "gtk-3.0", "gtk-4.0", "vulkan", "glvnd", "mime.types", "nsswitch.conf", "alsa", "asound.conf", "pulse/client.conf",
    ];
    if grants.network {
        etc.extend(["resolv.conf", "hosts", "host.conf", "gai.conf"]);
    }
    for name in etc {
        let p = format!("/etc/{name}");
        arg!("--ro-bind-try", p, p);
    }
    for name in ["passwd", "group", "machine-id"] {
        arg!("--ro-bind", dir.join(name), format!("/etc/{name}"));
    }
    arg!("--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--tmpfs", "/var/tmp");
    arg!("--perms", "0700", "--tmpfs", run);

    arg!("--bind", paths.app_home(&app.id), home);
    for b in folders {
        arg!(if b.read_only { "--ro-bind" } else { "--bind" }, b.source, b.dest);
    }
    if let (Some(file), Some(inside)) = (&app.file, app.argv.first()) {
        arg!("--ro-bind", file, inside);
    }
    // After the overlays: bubblewrap closes the descriptor here.
    if let Some(i) = &app.install {
        arg!("--ro-bind-fd", i.root.as_raw_fd().to_string(), i.dir);
    }
    arg!("--ro-bind", session.init, "/run/touchstone/init");
    arg!("--ro-bind", dir.join("info"), "/.flatpak-info");

    for (k, v) in &session.vars {
        arg!("--setenv", k, v);
    }
    let user = crate::password::user_name().unwrap_or_else(|| "user".into());
    arg!("--setenv", "HOME", home, "--setenv", "USER", user, "--setenv", "PATH", "/usr/bin");
    arg!("--setenv", "XDG_RUNTIME_DIR", run);
    if dir.join("w").exists() {
        arg!("--bind", dir.join("w"), run.join("wayland-0"), "--setenv", "WAYLAND_DISPLAY", "wayland-0");
    }
    if dir.join("b/bus").exists() {
        arg!("--bind", dir.join("b/bus"), run.join("bus"));
        arg!("--setenv", "DBUS_SESSION_BUS_ADDRESS", format!("unix:path={}", run.join("bus").display()));
    }
    // Files the user picked arrive through the document portal, which shows
    // each app only its own.
    let docs = paths.runtime.join("doc/by-app").join(app.id.as_str());
    if grants.portals && docs.is_dir() {
        arg!("--bind", docs, run.join("doc"));
    }
    // Our filter, never the sound server itself.
    if dir.join("a").exists() {
        let inside = run.join("pulse/native");
        arg!("--bind", dir.join("a"), inside);
        arg!("--setenv", "PULSE_SERVER", format!("unix:{}", inside.display()));
    }
    if grants.gpu {
        let devices = fs::read_dir("/dev/dri").into_iter().flatten().chain(fs::read_dir("/dev").into_iter().flatten()).flatten();
        for d in devices {
            let n = d.file_name();
            // Render and compute nodes only, never the display's.
            let n = n.as_bytes();
            let nvidia = n.strip_prefix(b"nvidia").is_some_and(|r| !r.is_empty() && r.iter().all(u8::is_ascii_digit));
            if n.starts_with(b"renderD") || nvidia || matches!(n, b"nvidiactl" | b"nvidia-uvm") {
                arg!("--dev-bind-try", d.path(), d.path());
            }
        }
        for part in gpu_sysfs(Path::new("/sys")) {
            match part {
                Sys::File(p) => arg!("--ro-bind-try", &p, &p),
                Sys::Link(target, at) => arg!("--symlink", target, at),
            }
        }
    }
    if grants.x11 && let Some((n, authority)) = &session.x11 {
        let socket = format!("/tmp/.X11-unix/X{n}");
        arg!("--ro-bind-try", socket, socket, "--setenv", "DISPLAY", format!(":{n}"));
        if let Some(file) = authority {
            arg!("--ro-bind-try", file, run.join("Xauthority"), "--setenv", "XAUTHORITY", run.join("Xauthority"));
        }
    }
    if app.file.is_some() {
        arg!("--setenv", "APPIMAGE_EXTRACT_AND_RUN", "1");
    }
    arg!("--chdir", home);
    a
}

/// One thing of `/sys` a box with graphics gets.
enum Sys {
    File(PathBuf),
    /// Its target and where it is.
    Link(PathBuf, PathBuf),
}

/// What a graphics driver reads there: for each render node, the node and the
/// identifying files of its own card; the processors, the memory layout and
/// whether NVIDIA's modules are there.
/// All of `/sys/devices` would also tell the box network addresses, serial
/// numbers and, through the card's outputs, which monitors are attached.
fn gpu_sysfs(sys: &Path) -> Vec<Sys> {
    const CARD: [&str; 14] = [
        "uevent", "vendor", "device", "subsystem_vendor", "subsystem_device", "revision", "class", "config", "boot_vga",
        "numa_node", "local_cpulist", "local_cpus", "max_link_speed", "max_link_width",
    ];
    let mut out: Vec<Sys> = ["devices/system/cpu", "devices/system/node", "devices/system/memory/block_size_bytes"]
        .iter()
        .map(|p| Sys::File(sys.join(p)))
        .collect();
    // NVIDIA's libraries give up unless they see that the module is loaded.
    for module in ["nvidia", "nvidia_drm", "nvidia_modeset", "nvidia_uvm"] {
        out.push(Sys::File(sys.join("module").join(module).join("initstate")));
    }
    let link = |out: &mut Vec<Sys>, at: PathBuf| {
        if let Ok(target) = fs::read_link(&at) {
            out.push(Sys::Link(target, at));
        }
    };
    for entry in fs::read_dir(sys.join("class/drm")).into_iter().flatten().flatten() {
        if !entry.file_name().as_bytes().starts_with(b"renderD") {
            continue;
        }
        let (Ok(node), Ok(root)) = (fs::canonicalize(entry.path()), fs::canonicalize(sys)) else { continue };
        let (Ok(number), Ok(below)) = (fs::read_to_string(node.join("dev")), node.strip_prefix(&root)) else { continue };
        out.push(Sys::Link(Path::new("../..").join(below), sys.join("dev/char").join(number.trim())));
        out.extend(["dev", "uevent"].map(|f| Sys::File(node.join(f))));
        link(&mut out, node.join("device"));
        link(&mut out, node.join("subsystem"));
        let Ok(mut card) = fs::canonicalize(node.join("device")) else { continue };
        // A virtual machine's card is a virtio device on a PCI one.
        let virtio = fs::read_link(card.join("subsystem")).is_ok_and(|t| t.ends_with("virtio"));
        for _ in 0..=usize::from(virtio) {
            out.extend(CARD.map(|f| Sys::File(card.join(f))));
            link(&mut out, card.join("subsystem"));
            link(&mut out, card.join("driver"));
            card.pop();
        }
    }
    out
}

/// An unpacked package's `usr` or `opt`, laid under the system's: what it
/// brought is where it expects, and nothing of the system's is replaced.
fn brought(install: Option<&Install>, top: &str) -> Option<Vec<OsString>> {
    let dir = install?.held().join(top);
    if !fs::symlink_metadata(&dir).is_ok_and(|m| m.is_dir()) {
        return None;
    }
    let (dir, system) = (dir.into_os_string(), OsString::from(format!("/{top}")));
    Some(if Path::new(&system).is_dir() {
        vec!["--overlay-src".into(), dir, "--overlay-src".into(), system.clone(), "--ro-overlay".into(), system]
    } else {
        vec!["--ro-bind".into(), dir, system]
    })
}

/// Full access for an unpacked package: the whole computer as the user has it
/// (home, devices, network, session), with only the package's own files laid
/// where it expects them. Not a box. bubblewrap can do that without rights of
/// its own, and so nothing inside can gain any: sudo and pkexec fail there.
fn unboxed_args(install: &Install) -> Vec<OsString> {
    let mut a: Vec<OsString> = ["--dev-bind", "/", "/"].map(OsString::from).to_vec();
    for top in ["usr", "opt"] {
        a.extend(brought(Some(install), top).unwrap_or_default());
    }
    // What runs is what was hashed.
    a.extend(["--ro-bind-fd".into(), install.root.as_raw_fd().to_string().into(), install.dir.clone().into()]);
    a
}

/// Lets exactly these descriptors through to the program started, beside the
/// three standard ones. Whatever else this process was handed stays behind.
fn pass(command: &mut Command, fds: Vec<i32>) {
    // SAFETY: only system calls between fork and exec.
    unsafe {
        command.pre_exec(move || {
            // Marked, not closed: the pipe that reports a failed exec is one.
            if libc::syscall(libc::SYS_close_range, 3u32, u32::MAX, libc::CLOSE_RANGE_CLOEXEC) < 0 {
                return Err(io::Error::last_os_error());
            }
            for fd in &fds {
                if libc::fcntl(*fd, libc::F_SETFD, 0) < 0 {
                    return Err(io::Error::last_os_error());
                }
            }
            Ok(())
        });
    }
}

/// Replaces this process with a program that gets no box.
fn hand_over(argv: &[OsString]) -> io::Error {
    let mut c = Command::new(&argv[0]);
    c.args(&argv[1..]);
    pass(&mut c, Vec::new());
    c.exec()
}

fn memfd(bytes: &[u8]) -> io::Result<fs::File> {
    // SAFETY: creates a new descriptor that we then own.
    let fd = unsafe { libc::memfd_create(c"seccomp".as_ptr(), libc::MFD_CLOEXEC) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    let mut f = fs::File::from(unsafe { OwnedFd::from_raw_fd(fd) });
    f.write_all(bytes)?;
    io::Seek::rewind(&mut f)?;
    Ok(f)
}

/// The child's host pid from bwrap's `--info-fd`, and the JSON itself.
fn child_pid(mut info: io::PipeReader) -> io::Result<(i32, Vec<u8>)> {
    let mut json = Vec::new();
    info.read_to_end(&mut json)?;
    let value: serde_json::Value = serde_json::from_slice(&json).map_err(|_| err("bubblewrap couldn't start the box"))?;
    let pid = value["child-pid"].as_i64().ok_or_else(|| err("bubblewrap gave no process"))?;
    Ok((pid as i32, json))
}

struct Proxy {
    child: Child,
    inside: i32,
    /// The proxy exits when this is dropped.
    _alive: io::PipeReader,
}

impl Drop for Proxy {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

const DESKTOP: &str = "org.freedesktop.portal.Desktop";
const DOCUMENTS: &str = "org.freedesktop.portal.Documents";

/// What a box may say to the portals, as rules for xdg-dbus-proxy. Never
/// `--talk`: that opens every interface, and some act for the box outside it
/// without asking anyone (OpenURI starts the user's browser with any address).
/// What isn't listed can't be called, by whatever name; the list and the reason
/// for each are in docs/design/setup-permissions/PLAN-touchstone.md.
///
/// The rules are fixed when the box starts.
pub fn portal_rules(grants: &Grants) -> Vec<String> {
    if !grants.portals {
        return Vec::new();
    }
    const AT: &str = "/org/freedesktop/portal/desktop";
    // Each either asks the user or the broker at every use, or does nothing
    // that could reach beyond the box.
    let mut desktop = vec!["FileChooser", "Settings", "Camera", "Screenshot", "ScreenCast", "MemoryMonitor", "PowerProfileMonitor"];
    let mut signals = vec!["Settings.SettingChanged", "MemoryMonitor.LowMemoryWarning"];
    if grants.network {
        desktop.extend(["OpenURI", "NetworkMonitor", "ProxyResolver"]);
        signals.push("NetworkMonitor.changed");
    }
    if grants.notifications {
        desktop.push("Notification");
    }
    let call = |name: &str, what: String| format!("--call={name}={what}");
    let mut rules: Vec<String> = desktop.iter().map(|i| call(DESKTOP, format!("org.freedesktop.portal.{i}.*@{AT}"))).collect();
    // The request and session objects live below.
    for close in ["Request.Close", "Session.Close"] {
        rules.push(call(DESKTOP, format!("org.freedesktop.portal.{close}@{AT}/*")));
    }
    for i in ["Documents", "FileTransfer"] {
        rules.push(call(DOCUMENTS, format!("org.freedesktop.portal.{i}.*@/org/freedesktop/portal/documents")));
    }
    for (name, at) in [(DESKTOP, AT), (DOCUMENTS, "/org/freedesktop/portal/documents")] {
        for method in ["Properties.Get", "Properties.GetAll", "Introspectable.Introspect"] {
            rules.push(call(name, format!("org.freedesktop.DBus.{method}@{at}")));
        }
    }
    // Answers come to the box itself and need no rule; these are sent to all.
    let signals = signals.iter().map(|s| format!("org.freedesktop.portal.{s}"));
    for signal in signals.chain(["org.freedesktop.DBus.Properties.PropertiesChanged".into()]) {
        rules.push(format!("--broadcast={DESKTOP}={signal}@{AT}"));
    }
    rules
}

/// The document portal mounts the files the user picks, and a box only sees a
/// mount that was there when it was built. Right after logging in nothing may
/// have started it yet.
fn start_documents(bus: &str) {
    let answered = Command::new("busctl")
        .arg(format!("--address={bus}"))
        .args(["--timeout=10", "call", DOCUMENTS, "/org/freedesktop/portal/documents", DOCUMENTS, "GetMountPoint"])
        .output();
    if !answered.is_ok_and(|o| o.status.success()) {
        eprintln!("touchstone: the document portal didn't start: files picked in a dialog won't reach the box");
    }
}

/// xdg-dbus-proxy, itself in a small box with the app's `.flatpak-info`: that
/// is how xdg-desktop-portal learns it is a sandboxed app and which one.
/// Without it the portals would take the box for the host and trust it.
fn start_proxy(session: &Session, app: &App, grants: &Grants, dir: &Path, instance: &str) -> io::Result<Proxy> {
    let address = session.bus.as_deref().ok_or_else(|| err("no session bus"))?;
    let bus = address
        .strip_prefix("unix:path=")
        .map(|p| PathBuf::from(p.split([',', ';']).next().unwrap_or(p)))
        .ok_or_else(|| err("the session bus isn't a socket file"))?;
    let out = dir.join("b");
    fs::DirBuilder::new().mode(0o700).create(&out)?;
    let (mut ready_read, ready_write) = io::pipe()?;
    let (info_read, info_write) = io::pipe()?;
    let mut c = Command::new("bwrap");
    c.args(["--unshare-user", "--unshare-pid", "--unshare-ipc", "--die-with-parent", "--new-session", "--clearenv"]);
    c.args(["--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib", "/lib64", "--proc", "/proc", "--dev", "/dev"]);
    c.args(["--ro-bind-try", "/etc/ld.so.cache", "/etc/ld.so.cache"]);
    c.arg("--bind").arg(&out).arg(&out);
    c.arg("--ro-bind").arg(&bus).arg(&bus);
    c.arg("--ro-bind").arg(dir.join("info")).arg("/.flatpak-info");
    c.arg("--info-fd").arg(info_write.as_raw_fd().to_string());
    c.arg("--").arg("/usr/bin/xdg-dbus-proxy").arg(format!("--fd={}", ready_write.as_raw_fd()));
    c.arg(format!("unix:path={}", bus.display())).arg(out.join("bus")).arg("--filter");
    let id = app.id.as_str();
    for name in [id.to_string(), format!("{id}.*"), format!("org.mpris.MediaPlayer2.{id}")] {
        c.arg(format!("--own={name}"));
    }
    c.args(portal_rules(grants));
    // Not --talk, which would open every object of whoever serves the name.
    // No --broadcast either: what a server broadcasts is about everyone's
    // notifications, and ours tells the sender alone.
    if grants.notifications {
        let name = "org.freedesktop.Notifications";
        for method in ["Notify", "CloseNotification", "GetCapabilities", "GetServerInformation"] {
            c.arg(format!("--call={name}={name}.{method}@/org/freedesktop/Notifications"));
        }
    }
    pass(&mut c, vec![info_write.as_raw_fd(), ready_write.as_raw_fd()]);
    let child = c.spawn()?;
    drop((info_write, ready_write));
    let mut proxy = Proxy { child, inside: 0, _alive: ready_read.try_clone()? };
    let (pid, json) = child_pid(info_read)?;
    proxy.inside = pid;
    let mut byte = [0u8; 1];
    ready_read.read_exact(&mut byte).map_err(|_| err("the bus proxy didn't start"))?;
    let flatpak = session.paths.runtime.join(".flatpak").join(instance);
    fs::DirBuilder::new().recursive(true).mode(0o700).create(&flatpak)?;
    fs::write(flatpak.join("bwrapinfo.json"), json)?;
    Ok(proxy)
}

/// The files a box needs that are made for it.
fn write_box_files(session: &Session, app: &App, grants: &Grants, dir: &Path, instance: &str) -> io::Result<()> {
    let (uid, gid) = unsafe { (libc::getuid(), libc::getgid()) };
    let user = crate::password::user_name().unwrap_or_else(|| "user".into());
    let home = session.paths.home.display();
    fs::write(dir.join("passwd"), format!("{user}:x:{uid}:{gid}::{home}:/usr/bin/bash\nnobody:x:65534:65534::/:/usr/bin/nologin\n"))?;
    fs::write(dir.join("group"), format!("{user}:x:{gid}:\nnobody:x:65534:\n"))?;
    // Not the computer's own id.
    let id: String = Sha256::digest(app.id.as_str()).iter().take(16).map(|b| format!("{b:02x}")).collect();
    fs::write(dir.join("machine-id"), format!("{id}\n"))?;
    let shared = if grants.network { "ipc;network;" } else { "ipc;" };
    fs::write(
        dir.join("info"),
        format!(
            "[Application]\nname={}\nruntime=runtime/org.forgeos.Host/x86_64/1\n\n[Instance]\ninstance-id={instance}\n\n[Context]\nshared={shared}\n",
            app.id
        ),
    )
}

/// The microphone, as the broker says: asked at the moment of recording.
struct Ask {
    socket: PathBuf,
    instance: String,
    /// Keeps the "in use" reports in order and on one connection.
    report: Mutex<Option<Client>>,
}

impl Microphone for Ask {
    fn allowed(&self) -> bool {
        let subject = Subject::Instance(self.instance.clone());
        let check = Request::Check { subject, permission: Permission::Microphone, app_words: None };
        Client::connect(&self.socket, "touchstone-sound")
            .and_then(|mut c| c.request(check))
            .is_ok_and(|r| r == Reply::Decision(true))
    }

    fn in_use(&self, on: bool) {
        let mut report = self.report.lock().unwrap();
        if report.is_none() {
            *report = Client::connect(&self.socket, "touchstone-sound").ok();
        }
        let subject = Subject::Instance(self.instance.clone());
        let request = Request::InUse { subject, permission: Permission::Microphone, on };
        if report.as_mut().is_some_and(|c| c.request(request).is_err()) {
            *report = None;
        }
    }
}

/// The box's sound socket, if this session has a sound server. Without a
/// broker it plays and never records.
fn start_sound(session: &Session, app: &App, dir: &Path, instance: &str, broker: bool) -> Option<Arc<audio::Proxy>> {
    let server = session.paths.runtime.join("pulse/native");
    if !server.exists() {
        return None;
    }
    let listener = std::os::unix::net::UnixListener::bind(dir.join("a")).ok()?;
    let mic: Arc<dyn Microphone> = if broker {
        Arc::new(Ask { socket: session.paths.socket(), instance: instance.into(), report: Mutex::new(None) })
    } else {
        Arc::new(audio::NoMicrophone)
    };
    Some(audio::Proxy::start(listener, server, app.id.to_string(), mic))
}

/// Removes the instance's runtime files however the run ends.
struct Cleanup(Vec<PathBuf>);

impl Drop for Cleanup {
    fn drop(&mut self) {
        for dir in &self.0 {
            let _ = fs::remove_dir_all(dir);
        }
    }
}

/// Runs the app and returns its exit code. An app with full access, and a
/// Flatpak, replace this process instead.
pub fn run(session: &Session, app: &App, force_contained: bool) -> io::Result<i32> {
    if app.flatpak {
        return Err(hand_over(&app.argv));
    }
    let paths = &session.paths;
    let launch = Launch {
        app: app.id.clone(),
        name: app.name.clone(),
        downloaded: app.downloaded,
        contained_by_default: app.contained_by_default,
        force_contained,
    };
    let mut broker = Client::connect(&paths.socket(), "touchstone-run").ok();
    let registered = broker.as_mut().and_then(|b| match b.request(Request::Register(launch)) {
        Ok(Reply::Registered { instance, grants }) => Some((instance, grants)),
        _ => None,
    });
    let (instance, grants) = registered.unwrap_or_else(|| {
        eprintln!("touchstone: no broker; the app gets nothing beyond its own box");
        broker = None;
        (format!("{:016x}", random_u64()), Grants::default())
    });
    if grants.kind == Kind::Full {
        let mut argv = app.argv.clone();
        if let (Some(file), Some(first)) = (&app.file, argv.first_mut()) {
            *first = file.into();
        }
        let Some(install) = &app.install else { return Err(hand_over(&argv)) };
        if let Some(first) = argv.first_mut() {
            *first = install.inside.clone().into();
        }
        let mut c = Command::new("bwrap");
        c.args(unboxed_args(install)).arg("--").args(&argv);
        pass(&mut c, vec![install.root.as_raw_fd()]);
        return Err(c.exec());
    }

    let dir = paths.runtime.join("ts").join(&instance);
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true).mode(0o700);
    builder.create(&dir)?;
    let _cleanup = Cleanup(vec![dir.clone(), paths.runtime.join(".flatpak").join(&instance)]);
    let app_home = paths.app_home(&app.id);
    builder.create(&app_home)?;

    let folders: Vec<(Folder, Vec<Bind>)> = grants.folders.iter().map(|f| (*f, folder_binds(paths, *f))).collect();
    let binds: Vec<Bind> = folders.iter().flat_map(|(_, b)| b.clone()).collect();
    for dest in binds.iter().map(|b| &b.dest).chain(app.install.as_ref().map(|i| &i.dir)) {
        if let Ok(relative) = dest.strip_prefix(&paths.home) {
            clear_links(&app_home, relative)?;
        }
    }

    write_box_files(session, app, &grants, &dir, &instance)?;
    if grants.portals && let Some(bus) = &session.bus {
        start_documents(bus);
    }
    let _proxy = match start_proxy(session, app, &grants, &dir, &instance) {
        Ok(p) => Some(p),
        Err(e) => {
            eprintln!("touchstone: no message bus in the box: {e}");
            let _ = fs::remove_dir_all(dir.join("b"));
            None
        }
    };
    // Without the security context the client could not be told apart, so
    // there is then no display at all.
    let _display = session.wayland.as_deref().and_then(|c| {
        wayland::security_context(c, &dir.join("w"), app.id.as_str(), &instance)
            .inspect_err(|e| {
                eprintln!("touchstone: no display in the box: {e}");
                let _ = fs::remove_file(dir.join("w"));
            })
            .ok()
    });

    let sound = start_sound(session, app, &dir, &instance, broker.is_some());

    let filter = memfd(&seccomp::bytes(&seccomp::filter(grants.userns)))?;
    let (info_read, info_write) = io::pipe()?;
    let (block_read, mut block_write) = io::pipe()?;
    let mut c = Command::new("bwrap");
    c.args(box_args(session, app, &grants, &dir, &binds));
    c.arg("--seccomp").arg(filter.as_raw_fd().to_string());
    c.arg("--info-fd").arg(info_write.as_raw_fd().to_string());
    c.arg("--block-fd").arg(block_read.as_raw_fd().to_string());
    let mut argv = app.argv.clone();
    if let (Some(i), Some(first)) = (&app.install, argv.first_mut()) {
        *first = i.inside.clone().into();
    }
    c.args(["--", "/run/touchstone/init", "box-init", "--"]).args(&argv);
    let mut fds = vec![filter.as_raw_fd(), info_write.as_raw_fd(), block_read.as_raw_fd()];
    fds.extend(app.install.as_ref().map(|i| i.root.as_raw_fd()));
    pass(&mut c, fds);
    let mut child = c.spawn()?;
    drop((info_write, block_read, filter));
    let (inside, _) = child_pid(info_read)?;

    // The broker must know the box before anything runs in it.
    if let Some(b) = &mut broker {
        let pids = std::iter::once(inside).chain(_proxy.as_ref().map(|p| p.inside)).collect();
        if let Err(e) = b.request(Request::Ready { instance: instance.clone(), pids }) {
            let _ = child.kill();
            let _ = child.wait();
            return Err(err(format!("the broker didn't accept the box: {e}")));
        }
    }
    block_write.write_all(b"1")?;
    drop(block_write);
    let status = supervise(session, &mut child, inside, broker, folders, sound)?;
    Ok(status)
}

fn detach(session: &Session, inside: i32, binds: &[Bind]) -> bool {
    Command::new(&session.init)
        .arg("detach")
        .arg(inside.to_string())
        .args(binds.iter().map(|b| &b.dest))
        .status()
        .is_ok_and(|s| s.success())
}

/// Waits for the app, and takes things away when the broker says so.
fn supervise(
    session: &Session,
    child: &mut Child,
    inside: i32,
    mut broker: Option<Client>,
    mut folders: Vec<(Folder, Vec<Bind>)>,
    sound: Option<Arc<audio::Proxy>>,
) -> io::Result<i32> {
    // SAFETY: a new descriptor for our own child, owned here.
    let pidfd = unsafe {
        let fd = libc::syscall(libc::SYS_pidfd_open, child.id() as i32, 0);
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        OwnedFd::from_raw_fd(fd as i32)
    };
    loop {
        if let Some(status) = child.try_wait()? {
            use std::os::unix::process::ExitStatusExt;
            return Ok(status.code().unwrap_or_else(|| 128 + status.signal().unwrap_or(0)));
        }
        let mut events = Vec::new();
        if let Some(b) = &mut broker {
            events.append(&mut b.backlog);
        }
        if events.is_empty() {
            let socket = broker.as_ref().map_or(-1, |b| b.stream().as_raw_fd());
            let mut fds = [pidfd.as_raw_fd(), socket].map(|fd| libc::pollfd { fd, events: libc::POLLIN, revents: 0 });
            // SAFETY: two valid pollfd.
            if unsafe { libc::poll(fds.as_mut_ptr(), 2, -1) } < 0 && io::Error::last_os_error().kind() != io::ErrorKind::Interrupted {
                return Err(io::Error::last_os_error());
            }
            if fds[1].revents != 0 && let Some(b) = &mut broker {
                match b.next_event() {
                    Ok(e) => events.push(e),
                    Err(_) => {
                        // Broker gone: nobody can take things back later, so
                        // take back now what can be taken.
                        broker = None;
                        if let Some(s) = &sound {
                            s.stop_recording();
                        }
                        events.extend(folders.iter().map(|(f, _)| Event::Detach(*f)));
                    }
                }
            }
        }
        for event in events {
            match event {
                Event::Detach(folder) => {
                    let Some(i) = folders.iter().position(|(f, _)| *f == folder) else { continue };
                    let (_, binds) = folders.remove(i);
                    // If it can't be taken away, the app is closed instead.
                    if !binds.is_empty() && !detach(session, inside, &binds) {
                        child.kill()?;
                    }
                }
                Event::Close => child.kill()?,
                Event::Revoked { permission: Permission::Microphone, .. } => {
                    if let Some(s) = &sound {
                        s.stop_recording();
                    }
                }
                _ => {}
            }
        }
    }
}

/// Unmounts `targets` inside the box of process `pid`. Runs as its own
/// process: joining a user namespace needs a single thread.
pub fn detach_in_box(pid: i32, targets: &[PathBuf]) -> io::Result<()> {
    const NS_GET_USERNS: libc::c_ulong = 0xb701;
    let mounts = fs::File::open(format!("/proc/{pid}/ns/mnt"))?;
    let check = |rc: i32| if rc < 0 { Err(io::Error::last_os_error()) } else { Ok(rc) };
    // SAFETY: namespace ioctl and setns on descriptors we hold.
    unsafe {
        let owner = OwnedFd::from_raw_fd(check(libc::ioctl(mounts.as_raw_fd(), NS_GET_USERNS as _))?);
        check(libc::setns(owner.as_raw_fd(), libc::CLONE_NEWUSER))?;
        check(libc::setns(mounts.as_raw_fd(), libc::CLONE_NEWNS))?;
        for t in targets {
            let path = std::ffi::CString::new(t.as_os_str().as_bytes())?;
            check(libc::umount2(path.as_ptr(), libc::MNT_DETACH | libc::UMOUNT_NOFOLLOW))?;
        }
    }
    Ok(())
}
