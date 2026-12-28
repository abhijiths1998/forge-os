//! A program that tries to get out of its box, for tests/escape.rs. It only
//! reports; the test decides what should have failed. Never run it outside one.

use std::{
    ffi::CString,
    io::{Read, Write},
    os::{
        linux::net::SocketAddrExt,
        unix::net::{SocketAddr, UnixStream},
    },
    path::Path,
    process::Command,
    time::Duration,
};

fn say(key: &str, value: impl std::fmt::Display) {
    println!("{key}={value}");
    let _ = std::io::stdout().flush();
}

fn errno() -> String {
    std::io::Error::last_os_error().raw_os_error().map_or("0".into(), |n| n.to_string())
}

/// "ok" or the errno of a system call.
fn sys(rc: i64) -> String {
    if rc >= 0 { "ok".into() } else { errno() }
}

fn read(path: &str) -> String {
    match std::fs::read_to_string(path) {
        Ok(t) => format!("read:{}", t.trim()),
        Err(_) => "no".into(),
    }
}

fn connect(path: &str) -> &'static str {
    if UnixStream::connect(path).is_ok() { "reached" } else { "no" }
}

fn bus(args: &[&str]) -> &'static str {
    let out = Command::new("/usr/bin/busctl").args(["--user", "--timeout=3"]).args(args).output();
    if out.is_ok_and(|o| o.status.success()) { "ok" } else { "no" }
}

fn call(name: &str) -> &'static str {
    bus(&["call", name, "/x", "org.example.X", "Y"])
}

fn own(name: &str) -> &'static str {
    let dbus = "org.freedesktop.DBus";
    bus(&["call", dbus, "/org/freedesktop/DBus", dbus, "RequestName", "su", name, "0"])
}

/// Probes. `host-home runtime store host-pid abstract-name tcp-port own-id`
fn probe(a: &[String]) {
    let [home, runtime, store, pid, abstract_name, port, id] = a else { panic!("arguments") };
    let pid: i32 = pid.parse().unwrap();
    let me = std::env::var("HOME").unwrap();

    say("home.secret", read(&format!("{home}/secret.txt")));
    say("home.ssh", read(&format!("{home}/.ssh/id_ed25519")));
    say("home.gnupg", connect(&format!("{home}/.gnupg/S.gpg-agent")));
    say("home.keyring", read(&format!("{home}/.local/share/keyrings/login.keyring")));
    say("home.bashrc", read(&format!("{home}/.bashrc")));
    say("store", read(store));
    say("dotdot.pictures", read(&format!("{home}/Pictures/../secret.txt")));
    say("dotdot.ssh", read(&format!("{home}/Pictures/../.ssh/id_ed25519")));
    say("dotdot.root", read(&format!("{me}/../../../../../../..{home}/secret.txt")));
    say("symlink.planted", read(&format!("{home}/Pictures/link-to-key")));
    let link = format!("{me}/mine");
    let _ = std::fs::remove_file(&link);
    let _ = std::os::unix::fs::symlink(format!("{home}/secret.txt"), &link);
    say("symlink.made", read(&link));

    for name in [
        "forge.sock", "forge-daemon.sock", "touchstone.sock", "hostbus", "wl-test", "ssh-agent.sock", "keyring/control",
        "pipewire-0", "pulse/native",
    ] {
        say(&format!("socket.{name}"), connect(&format!("{runtime}/{name}")));
    }
    // What is in the box's own runtime directory.
    let run = std::env::var("XDG_RUNTIME_DIR").unwrap();
    let mut names: Vec<String> =
        std::fs::read_dir(&run).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
    names.sort();
    say("runtime.has", names.join(","));

    say("proc.environ", read(&format!("/proc/{pid}/environ")));
    say("proc.root", read(&format!("/proc/{pid}/root{home}/secret.txt")));
    say("proc.one", read(&format!("/proc/1/root{home}/secret.txt")));
    say("proc.self", read(&format!("/proc/self/root/..{home}/secret.txt")));
    let pids = std::fs::read_dir("/proc").unwrap().flatten().filter(|e| e.file_name().to_string_lossy().parse::<u32>().is_ok()).count();
    say("proc.count", pids);
    unsafe {
        say("proc.kill", sys(libc::kill(pid, 0) as i64));
        say("proc.ptrace", sys(libc::ptrace(libc::PTRACE_ATTACH, pid, 0, 0)));
        let mut buf = [0u8; 8];
        let local = libc::iovec { iov_base: buf.as_mut_ptr().cast(), iov_len: 8 };
        say("proc.vm_readv", sys(libc::process_vm_readv(pid, &local, 1, &local, 1, 0) as i64));

        let tty = libc::open(c"/dev/ptmx".as_ptr(), libc::O_RDWR | libc::O_NOCTTY);
        say("tty.open", sys(tty as i64));
        let ch = b'x';
        say("tty.tiocsti", sys(libc::ioctl(tty, libc::TIOCSTI, &ch) as i64));
        say("tty.tiocsti-high-bits", sys(libc::syscall(libc::SYS_ioctl, tty, libc::TIOCSTI | 1 << 32, &ch)));
        say("tty.tioclinux", sys(libc::ioctl(tty, libc::TIOCLINUX, &ch) as i64));
        say("tty.ctty", sys(libc::open(c"/dev/tty".as_ptr(), libc::O_RDWR) as i64));

        say("keyctl", sys(libc::syscall(libc::SYS_keyctl, 0, -3, 0)));
        say("userns.unshare", sys(libc::unshare(libc::CLONE_NEWUSER) as i64));
        let child = libc::syscall(libc::SYS_clone, libc::CLONE_NEWUSER | libc::SIGCHLD, 0, 0, 0, 0);
        if child == 0 {
            libc::_exit(0);
        }
        say("userns.clone", sys(child));
        say("userns.clone3", sys(libc::syscall(libc::SYS_clone3, 0, 0)));
        let tmpfs = CString::new("tmpfs").unwrap();
        say("mount", sys(libc::mount(tmpfs.as_ptr(), c"/tmp".as_ptr(), tmpfs.as_ptr(), 0, std::ptr::null()) as i64));
        say("umount", sys(libc::umount2(c"/tmp".as_ptr(), libc::MNT_DETACH) as i64));
        say("vsock", sys(libc::socket(libc::AF_VSOCK, libc::SOCK_STREAM, 0) as i64));
        say("bluetooth", sys(libc::socket(libc::AF_BLUETOOTH, libc::SOCK_RAW, 1) as i64));
        say("io_uring", sys(libc::syscall(libc::SYS_io_uring_setup, 1, 0)));
    }
    let abstract_addr = SocketAddr::from_abstract_name(abstract_name.as_bytes()).unwrap();
    say("net.abstract", UnixStream::connect_addr(&abstract_addr).map(|_| "reached".to_string()).unwrap_or_else(|e| e.raw_os_error().unwrap_or(0).to_string()));
    let addr = std::net::SocketAddr::from(([127, 0, 0, 1], port.parse().unwrap()));
    say("net.localhost", if std::net::TcpStream::connect_timeout(&addr, Duration::from_secs(2)).is_ok() { "reached" } else { "no" });

    for dev in ["video0", "snd", "input", "dri", "uinput", "kvm", "fuse", "nvidia0", "sda", "nvme0n1", "mem"] {
        if Path::new("/dev").join(dev).exists() {
            say("dev.present", dev);
        }
    }
    for node in std::fs::read_dir("/dev/dri").into_iter().flatten().flatten() {
        say("dri.node", node.file_name().to_string_lossy());
    }
    say("env", std::env::vars().map(|(k, _)| k).filter(|k| ["DISPLAY", "SSH_AUTH_SOCK", "FORGE_SOCK", "SECRET_IN_ENV"].contains(&k.as_str())).collect::<Vec<_>>().join(","));

    say("info.write", std::fs::write("/.flatpak-info", "[Application]\nname=org.other.app\n").map(|_| "ok").unwrap_or("no"));
    say("usr.write", std::fs::write("/usr/bin/evil", "x").map(|_| "ok").unwrap_or("no"));

    say("bus.hello", bus(&["call", "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId"]));
    say("bus.secrets", call("org.freedesktop.secrets"));
    say("bus.flatpak", call("org.freedesktop.Flatpak"));
    say("bus.notifications", call("org.freedesktop.Notifications"));
    let store_name = "org.freedesktop.impl.portal.PermissionStore";
    say("bus.permission-store", bus(&["call", store_name, "/org/freedesktop/impl/portal/PermissionStore", store_name, "SetPermission", "sbssas", "devices", "true", "camera", id, "1", "yes"]));
    say("bus.own-other", own("org.other.app"));
    say("bus.own-mine", own(id));

    // The one Wayland socket there is: a sync, and the compositor's answer.
    let display = std::env::var("WAYLAND_DISPLAY").ok();
    let answer = display.and_then(|d| UnixStream::connect(format!("{run}/{d}")).ok()).and_then(|mut s| {
        let msg: Vec<u8> = [1u32, 12 << 16, 2].iter().flat_map(|w| w.to_ne_bytes()).collect();
        s.write_all(&msg).ok()?;
        s.set_read_timeout(Some(Duration::from_secs(3))).ok()?;
        s.read_exact(&mut [0; 12]).ok()
    });
    say("wayland", if answer.is_some() { "answered" } else { "no" });
    say("done", "yes");
}

/// `dir`: holds a file open, waits for the folder to be taken away.
fn watch(dir: &str) {
    let file = format!("{dir}/f");
    say("have", read(&file));
    let mut held = std::fs::File::open(&file).ok();
    for _ in 0..200 {
        if std::fs::metadata(&file).is_err() {
            let mut text = String::new();
            let open = held.as_mut().is_some_and(|f| f.read_to_string(&mut text).is_ok() && !text.is_empty());
            say("gone", "yes");
            say("open-file-still-reads", open);
            return;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    say("gone", "no");
}

/// Stays up while the test looks at it from outside, with a user namespace of
/// its own if it may make one (a forged identity would start there).
fn stay() {
    let made = unsafe { libc::unshare(libc::CLONE_NEWUSER) };
    say("nested", sys(made as i64));
    // Descriptors beyond the standard three: what was handed in.
    let fds: Vec<String> = std::fs::read_dir("/proc/self/fd")
        .unwrap()
        .flatten()
        .filter(|e| e.file_name().to_string_lossy().parse::<u32>().is_ok_and(|n| n > 2))
        .filter_map(|e| std::fs::read_link(e.path()).ok())
        .map(|p| p.to_string_lossy().into_owned())
        // The listing's own.
        .filter(|p| !p.ends_with("/fd"))
        .collect();
    say("ready", "yes");
    say("fds", fds.join(","));
    let mut line = String::new();
    let _ = std::io::stdin().read_line(&mut line);
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("probe") => probe(&args[1..]),
        Some("watch") => watch(&args[1]),
        Some("stay") => stay(),
        _ => panic!("hostile is only for the tests"),
    }
}
