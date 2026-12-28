//! A box asking for a file: the installed xdg-desktop-portal on a private
//! bus, with Hearth's portals.conf, sends the question to the GTK backend and
//! registers what was picked with the document portal under the box's id.
//!
//! The GTK backend and the document portal are stand-ins (the real one mounts
//! a FUSE file system, which the test sandbox can't). The box is the part that
//! matters: xdg-dbus-proxy beside the box's `.flatpak-info`, as
//! `touchstone run` starts it.

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use zbus::{
    Connection, interface,
    zvariant::{ObjectPath, OwnedFd, OwnedValue, Value},
};

const APP: &str = "org.example.editor";
type Results = HashMap<String, OwnedValue>;
type Heard = Arc<Mutex<Vec<String>>>;

struct Kill(Child);

impl Drop for Kill {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

struct Gtk(Heard, PathBuf);

#[interface(name = "org.freedesktop.impl.portal.FileChooser")]
impl Gtk {
    async fn open_file(&self, _handle: ObjectPath<'_>, app: &str, _parent: &str, _title: &str, _options: HashMap<String, Value<'_>>) -> (u32, Results) {
        self.0.lock().unwrap().push(format!("chooser for {app}"));
        let uris = Value::from(vec![format!("file://{}", self.1.display())]);
        (0, HashMap::from([("uris".to_string(), uris.try_to_owned().unwrap())]))
    }
}

struct Documents(Heard, PathBuf);

#[interface(name = "org.freedesktop.portal.Documents")]
impl Documents {
    fn get_mount_point(&self) -> Vec<u8> {
        let mut v = self.1.as_os_str().as_encoded_bytes().to_vec();
        v.push(0);
        v
    }

    fn add_full(&self, fds: Vec<OwnedFd>, _flags: u32, app: &str, permissions: Vec<String>) -> (Vec<String>, Results) {
        for fd in fds {
            let fd = std::os::fd::AsRawFd::as_raw_fd(&fd);
            let file = std::fs::read_link(format!("/proc/self/fd/{fd}")).unwrap_or_default();
            self.0.lock().unwrap().push(format!("document {} for {app}: {}", file.display(), permissions.join(",")));
        }
        (vec!["abc123".to_string()], HashMap::new())
    }

    #[zbus(property, name = "version")]
    fn version(&self) -> u32 {
        4
    }
}

fn wait_for(what: &str, mut ready: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ready() {
        assert!(start.elapsed() < Duration::from_secs(15), "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn put(path: &Path, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_boxed_apps_file_goes_through_the_document_portal() {
    let dir = std::env::temp_dir().join(format!("hp-files-{}", std::process::id()));
    // One left by a run that failed, with its sockets.
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(dir.join("run")).unwrap();
    std::fs::create_dir_all(dir.join("proxy")).unwrap();
    let chosen = dir.join("chosen.txt");
    put(&chosen, "the file the user picked");
    let address = format!("unix:path={}", dir.join("bus").display());
    put(
        &dir.join("bus.conf"),
        &format!("<busconfig><type>session</type><listen>{address}</listen><policy context=\"default\"><allow send_destination=\"*\" eavesdrop=\"true\"/><allow eavesdrop=\"true\"/><allow own=\"*\"/></policy></busconfig>"),
    );
    let _bus = Kill(Command::new("dbus-daemon").arg(format!("--config-file={}", dir.join("bus.conf").display())).arg("--nofork").stderr(Stdio::null()).spawn().unwrap());
    wait_for("the bus", || dir.join("bus").exists());

    let heard = Heard::default();
    let connect = || zbus::connection::Builder::address(address.as_str()).unwrap();
    let fakes: Connection = connect()
        .serve_at("/org/freedesktop/portal/desktop", Gtk(heard.clone(), chosen.clone()))
        .unwrap()
        .serve_at("/org/freedesktop/portal/documents", Documents(heard.clone(), dir.join("run/doc")))
        .unwrap()
        .build()
        .await
        .unwrap();
    for name in ["org.freedesktop.impl.portal.desktop.gtk", "org.freedesktop.portal.Documents"] {
        fakes.request_name(name).await.unwrap();
    }

    // The repository's portals.conf and the installed gtk.portal.
    let ours = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../session/portals/forge-portals.conf");
    put(&dir.join("config/xdg-desktop-portal/forge-portals.conf"), &std::fs::read_to_string(ours).unwrap());
    put(&dir.join("portals/gtk.portal"), &std::fs::read_to_string("/usr/share/xdg-desktop-portal/portals/gtk.portal").unwrap());
    let log = std::fs::File::create(dir.join("frontend.log")).unwrap();
    let _frontend = Kill(
        Command::new("/usr/lib/xdg-desktop-portal")
            .arg("--verbose")
            .env_clear()
            .env("PATH", "/usr/bin")
            .env("HOME", &dir)
            .env("XDG_RUNTIME_DIR", dir.join("run"))
            .env("XDG_CONFIG_DIRS", dir.join("config"))
            .env("XDG_DESKTOP_PORTAL_DIR", dir.join("portals"))
            .env("XDG_CURRENT_DESKTOP", "Forge")
            .env("DBUS_SESSION_BUS_ADDRESS", &address)
            .stdout(log.try_clone().unwrap())
            .stderr(log)
            .spawn()
            .unwrap(),
    );

    // The box's bus, as the launcher makes it.
    put(
        &dir.join("info"),
        &format!("[Application]\nname={APP}\nruntime=runtime/org.forgeos.Host/x86_64/1\n\n[Instance]\ninstance-id=0123456789abcdef\n\n[Context]\nshared=ipc;\n"),
    );
    let mut proxy = Kill(
        Command::new("bwrap")
            // A root of its own, so that `.flatpak-info` can be at its top.
            .args(["--unshare-user", "--unshare-pid", "--die-with-parent", "--info-fd", "1", "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib", "--symlink", "usr/lib64", "/lib64", "--proc", "/proc", "--dev", "/dev", "--bind"])
            .arg(&dir)
            .arg(&dir)
            .arg("--ro-bind")
            .arg(dir.join("info"))
            .arg("/.flatpak-info")
            .args(["--", "/usr/bin/xdg-dbus-proxy"])
            .arg(&address)
            .arg(dir.join("proxy/bus"))
            .args(["--filter", "--talk=org.freedesktop.portal.Desktop"])
            .stdout(Stdio::piped())
            .spawn()
            .unwrap(),
    );
    // What bwrap says of the box, where the portal looks for it (the
    // launcher puts it there).
    let mut info = Vec::new();
    let mut out = proxy.0.stdout.take().unwrap();
    while !info.ends_with(b"}\n") {
        let mut byte = [0u8];
        std::io::Read::read_exact(&mut out, &mut byte).expect("bwrap's info");
        info.push(byte[0]);
    }
    put(&dir.join("run/.flatpak/0123456789abcdef/bwrapinfo.json"), std::str::from_utf8(&info).unwrap());
    wait_for("the proxy", || dir.join("proxy/bus").exists());
    let boxed = zbus::connection::Builder::address(format!("unix:path={}", dir.join("proxy/bus").display()).as_str()).unwrap().build().await.unwrap();

    let start = Instant::now();
    loop {
        let reply = boxed
            .call_method(
                Some("org.freedesktop.portal.Desktop"),
                "/org/freedesktop/portal/desktop",
                Some("org.freedesktop.portal.FileChooser"),
                "OpenFile",
                &("", "Open", HashMap::<&str, Value>::new()),
            )
            .await;
        match reply {
            Ok(_) => break,
            Err(e) => assert!(start.elapsed() < Duration::from_secs(15), "the portal never answered: {e}"),
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    let heard_all = || heard.lock().unwrap().clone();
    let want = format!("document {} for {APP}: ", std::fs::canonicalize(&chosen).unwrap().display());
    let start = Instant::now();
    while !heard_all().iter().any(|h| h.starts_with(&want)) {
        assert!(
            start.elapsed() < Duration::from_secs(10),
            "{:?}\n{}",
            heard_all(),
            std::fs::read_to_string(dir.join("frontend.log")).unwrap_or_default()
        );
        tokio::time::sleep(Duration::from_millis(30)).await;
    }
    assert_eq!(heard_all()[0], format!("chooser for {APP}"));
    let _ = std::fs::remove_dir_all(&dir);
}
