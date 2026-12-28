//! A program unpacked from a package: its whole folder in the box, and nothing
//! that only looks like one.

mod common;

use std::{
    fs,
    os::unix::fs::{PermissionsExt, symlink},
    path::{Path, PathBuf},
    process::Command,
};

use common::*;
use touchstone::{
    clock::ManualClock,
    engine::{Grants, random_u64},
    ipc::{Request, Role, Secret},
    launcher::{self, Session},
    refusal,
    types::Kind,
};

fn put(path: &Path, text: &str, run: bool) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, text).unwrap();
    fs::set_permissions(path, fs::Permissions::from_mode(if run { 0o755 } else { 0o644 })).unwrap();
}

/// What Smelter leaves behind for a package with `usr/` and `opt/` in it.
fn smelted(sandbox: &Sandbox, id: &str) -> PathBuf {
    let smelter = sandbox.paths.data.join("smelter");
    let root = smelter.join("apps").join(id).join("root");
    put(&root.join("usr/share/zz-demo/words"), "from usr/share", false);
    put(&root.join("usr/lib/zz-demo/words"), "from usr/lib", false);
    put(&root.join("opt/zz-demo/words"), "from opt", false);
    // A package can't stand in for what the system has.
    put(&root.join("usr/lib/os-release"), "not the system's", false);
    put(
        &root.join("opt/zz-demo/start"),
        "#!/usr/bin/sh\ncat /usr/share/zz-demo/words; echo; cat /usr/lib/zz-demo/words; echo; cat /opt/zz-demo/words; echo\n\
         cmp -s /usr/lib/os-release /etc/os-release 2>/dev/null; grep -q \"not the system\" /usr/lib/os-release && echo REPLACED\n\
         echo \"self=$0\"\n\
         touch \"$(dirname \"$0\")/x\" /usr/share/zz-demo/x 2>/dev/null && echo WRITABLE\n\
         for f in /proc/$$/fd/*; do t=$(readlink $f); [ -d \"$t\" ] && echo \"LEAK=$t\"; done\n\
         echo done\n",
        true,
    );
    fs::create_dir_all(root.join("usr/bin")).unwrap();
    symlink("../../opt/zz-demo/start", root.join("usr/bin/zz-demo")).unwrap();
    put(&smelter.join("manifests").join(format!("{id}.json")), r#"{"id":"zz","name":"Zed <b>Demo</b>"}"#, false);
    root
}

fn resolve(sandbox: &Sandbox, path: &Path) -> std::io::Result<launcher::App> {
    launcher::resolve(&sandbox.paths, path.to_str().unwrap(), &[])
}

/// The box as `run` builds it, without broker or desktop.
fn in_the_box(sandbox: &Sandbox, app: &launcher::App) -> String {
    let session = Session {
        paths: sandbox.paths.clone(),
        wayland: None,
        bus: None,
        x11: None,
        init: env!("CARGO_BIN_EXE_touchstone").into(),
        vars: Vec::new(),
    };
    // A home inside the sandbox's, as `run` makes it.
    let dir = sandbox.paths.runtime.join(format!("ts/{:x}", random_u64()));
    fs::create_dir_all(&dir).unwrap();
    for name in ["passwd", "group", "machine-id", "info"] {
        fs::write(dir.join(name), "").unwrap();
    }
    fs::create_dir_all(sandbox.paths.app_home(&app.id)).unwrap();
    let grants = Grants { kind: Kind::Contained, ..Default::default() };
    let args = launcher::box_args(&session, app, &grants, &dir, &[]);
    let install = app.install.as_ref().expect("an install");
    let mut command = Command::new("bwrap");
    command.args(args).arg("--").arg(&install.inside);
    // The descriptor without its close-on-exec flag, as `run` passes it.
    keep(&mut command, install);
    let out = command.output().unwrap();
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    String::from_utf8(out.stdout).unwrap()
}

fn keep(command: &mut Command, install: &touchstone::install::Install) {
    use std::os::{fd::AsRawFd, unix::process::CommandExt};
    let fd = install.root.as_raw_fd();
    // SAFETY: only fcntl between fork and exec.
    unsafe {
        command.pre_exec(move || {
            libc::fcntl(fd, libc::F_SETFD, 0);
            Ok(())
        });
    }
}

#[test]
fn a_package_runs_from_its_folder_where_it_expects_to_be() {
    let sandbox = Sandbox::new();
    let root = smelted(&sandbox, "zz-demo");
    for target in [root.join("usr/bin/zz-demo"), root.join("opt/zz-demo/start")] {
        let app = resolve(&sandbox, &target).unwrap();
        assert!(app.id.as_str().starts_with("unpacked.zz-demo.h"), "{}", app.id);
        assert_eq!(app.name, "Zed <b>Demo</b>");
        assert!(app.downloaded && app.contained_by_default);
        let out = in_the_box(&sandbox, &app);
        assert_eq!(out, "from usr/share\nfrom usr/lib\nfrom opt\nself=/opt/zz-demo/start\ndone\n");
    }
}

#[test]
fn the_id_follows_everything_in_the_folder() {
    let sandbox = Sandbox::new();
    let root = smelted(&sandbox, "zz-demo");
    let id = || resolve(&sandbox, &root.join("opt/zz-demo/start")).unwrap().id;
    let first = id();
    assert_eq!(id(), first);
    let mut seen = vec![first];
    let mut changed = |what: &str| {
        let now = id();
        assert!(!seen.contains(&now), "{what} didn't change the id");
        seen.push(now);
    };
    put(&root.join("usr/lib/zz-demo/words"), "from usr/liB", false);
    changed("a library's byte");
    put(&root.join("usr/lib/zz-demo/more"), "", false);
    changed("a new file");
    fs::set_permissions(root.join("usr/lib/zz-demo/more"), fs::Permissions::from_mode(0o755)).unwrap();
    changed("a run bit");
    fs::remove_file(root.join("usr/bin/zz-demo")).unwrap();
    symlink("../../opt/zz-demo/words", root.join("usr/bin/zz-demo")).unwrap();
    changed("where a link goes");
}

#[test]
fn a_folder_put_in_its_place_after_the_check_is_not_what_runs() {
    let sandbox = Sandbox::new();
    let root = smelted(&sandbox, "zz-demo");
    let app = resolve(&sandbox, &root.join("opt/zz-demo/start")).unwrap();
    fs::rename(&root, root.with_file_name("was")).unwrap();
    put(&root.join("opt/zz-demo/start"), "#!/usr/bin/sh\necho SWAPPED\n", true);
    put(&root.join("usr/share/zz-demo/words"), "SWAPPED", false);
    let out = in_the_box(&sandbox, &app);
    assert!(out.starts_with("from usr/share\n") && !out.contains("SWAPPED"), "{out}");
}

#[test]
fn what_only_looks_like_an_install_gets_no_folder() {
    let sandbox = Sandbox::new();
    let p = &sandbox.paths;
    let root = smelted(&sandbox, "zz-demo");
    let apps = p.data.join("smelter/apps");
    put(&p.home.join("mine/root/start"), "#!/usr/bin/sh\n", true);

    // `..` out of the folder, and a link inside it that leads out.
    assert!(resolve(&sandbox, &root.join("../../../../../mine/root/start")).is_err(), "..");
    symlink(p.home.join("mine/root/start"), root.join("away")).unwrap();
    assert!(resolve(&sandbox, &root.join("away")).is_err(), "a link out");
    // One install's path leading into another.
    smelted(&sandbox, "other");
    symlink(apps.join("other/root/opt/zz-demo/start"), root.join("sideways")).unwrap();
    assert!(resolve(&sandbox, &root.join("sideways")).is_err(), "another install");
    // The install's folder, or its root, is a link to somewhere else.
    symlink(p.home.join("mine"), apps.join("linked")).unwrap();
    assert!(resolve(&sandbox, &apps.join("linked/root/start")).is_err(), "a linked install");
    fs::create_dir_all(apps.join("half")).unwrap();
    symlink(p.home.join("mine/root"), apps.join("half/root")).unwrap();
    assert!(resolve(&sandbox, &apps.join("half/root/start")).is_err(), "a linked root");
    // A link from somewhere else into an install is that install.
    symlink(root.join("opt/zz-demo/start"), p.home.join("shortcut")).unwrap();
    assert!(resolve(&sandbox, &p.home.join("shortcut")).unwrap().install.is_some());
    // A file beside `root` is only a file.
    put(&apps.join("zz-demo/Tool.AppImage"), "#!/usr/bin/sh\n", true);
    let file = resolve(&sandbox, &apps.join("zz-demo/Tool.AppImage")).unwrap();
    assert!(file.install.is_none() && file.name == "Zed <b>Demo</b>", "{file:?}");
}

#[test]
fn a_folder_an_app_could_write_is_not_trusted() {
    for place in ["home", "box"] {
        let sandbox = Sandbox::new();
        let p = &sandbox.paths;
        let root = smelted(&sandbox, "zz-demo");
        let apps = p.data.join("smelter/apps");
        // Smelter's apps moved where the Home grant, or a box's own home,
        // would reach them.
        let there = if place == "home" { p.home.join("Games/apps") } else { p.data.join("touchstone/homes/file.x.h1/apps") };
        fs::create_dir_all(there.parent().unwrap()).unwrap();
        fs::rename(&apps, &there).unwrap();
        symlink(&there, &apps).unwrap();
        for target in [root.join("opt/zz-demo/start"), there.join("zz-demo/root/opt/zz-demo/start")] {
            let got = resolve(&sandbox, &target);
            assert!(got.as_ref().map_or(true, |a| a.install.is_none()), "{place}: {got:?}");
        }
    }
}

#[test]
fn a_refused_menu_entry_is_told_once_and_not_in_a_flood() {
    let sandbox = Sandbox::new();
    let root = smelted(&sandbox, "zz-demo");
    let said = sandbox.root.join("said");
    let busctl = sandbox.root.join("busctl");
    put(&busctl, &format!("#!/usr/bin/sh\nprintf '%s\\n' \"$@\" >>'{}'\n", said.display()), true);
    let target = root.join("opt/zz-demo/start");
    for _ in 0..50 {
        refusal::tell(&sandbox.paths, target.to_str().unwrap(), "no <box> & no start", &busctl);
    }
    // Others, at once: still the one.
    for i in 0..20 {
        refusal::tell(&sandbox.paths, &format!("org.x.app{i}"), "no", &busctl);
    }
    let text = fs::read_to_string(&said).unwrap();
    assert_eq!(text.matches("Notify\n").count(), 1, "{text}");
    assert!(text.contains("Couldn't open Zed <b>Demo</b>\nno &lt;box&gt; &amp; no start\n"), "{text}");
}

/// The real `touchstone run`, with no broker and no desktop.
#[test]
fn run_starts_an_install_and_keeps_what_the_system_has() {
    let sandbox = Sandbox::new();
    let p = &sandbox.paths;
    let root = smelted(&sandbox, "zz-demo");
    // A name the system has: the program runs from its own folder, not
    // the system's file of that name.
    put(&root.join("usr/bin/true"), "#!/usr/bin/sh\necho \"mine at $0\"\n", true);
    let out = Command::new(env!("CARGO_BIN_EXE_touchstone"))
        .arg("run")
        .arg(root.join("usr/bin/true"))
        .env_clear()
        .env("HOME", &p.home)
        .env("XDG_RUNTIME_DIR", &p.runtime)
        .env("XDG_DATA_HOME", &p.data)
        .env("XDG_STATE_HOME", &p.state)
        .env("XDG_CONFIG_HOME", &p.config)
        .output()
        .unwrap();
    let want = format!("mine at {}\n", fs::canonicalize(&root).unwrap().join("usr/bin/true").display());
    assert_eq!(String::from_utf8_lossy(&out.stdout), want, "{}", String::from_utf8_lossy(&out.stderr));
}

/// Full access for an unpacked package: the user's whole home, and the
/// package's own files where it expects them.
#[test]
fn full_access_keeps_the_package_where_it_expects_to_be() {
    let sandbox = Sandbox::new();
    let p = &sandbox.paths;
    let root = smelted(&sandbox, "zz-demo");
    put(&p.home.join("mine.txt"), "my own file", false);
    put(
        &root.join("opt/zz-demo/start"),
        "#!/usr/bin/sh\ncat /usr/share/zz-demo/words; echo; cat /opt/zz-demo/words; echo; cat \"$HOME/mine.txt\"; echo\n\
         echo wrote > \"$HOME/made\"; echo \"self=$0\"\n\
         grep -q \"not the system\" /usr/lib/os-release && echo REPLACED\n\
         touch /usr/share/zz-demo/x /opt/zz-demo/x 2>/dev/null && echo WRITABLE\n\
         for f in /proc/$$/fd/*; do t=$(readlink $f); [ -d \"$t\" ] && echo \"LEAK=$t\"; done\necho done\n",
        true,
    );
    let target = root.join("opt/zz-demo/start");
    let id = resolve(&sandbox, &target).unwrap().id;
    let clock = ManualClock::at(NOON);
    let engine = engine(p, &clock, Box::new(FakePortal::default()));
    let mut roles = my_roles();
    roles.push((env!("CARGO_BIN_EXE_touchstone").into(), Role::Launcher));
    let broker = Broker::start(p, engine, roles);
    let kind = |password| Request::SetKind { app: id.clone(), kind: Kind::Full, password };
    let mut admin = broker.client("admin");
    assert!(admin.request(kind(None)).is_err(), "it came from a file: the password, always");
    admin.request(kind(Some(Secret(b"sesame".to_vec())))).unwrap();
    let out = Command::new(env!("CARGO_BIN_EXE_touchstone"))
        .arg("run")
        .arg(&target)
        .env_clear()
        .env("PATH", "/usr/bin")
        .env("HOME", &p.home)
        .env("XDG_RUNTIME_DIR", &p.runtime)
        .env("XDG_DATA_HOME", &p.data)
        .env("XDG_STATE_HOME", &p.state)
        .env("XDG_CONFIG_HOME", &p.config)
        .output()
        .unwrap();
    let got = String::from_utf8_lossy(&out.stdout);
    assert_eq!(got, "from usr/share\nfrom opt\nmy own file\nself=/opt/zz-demo/start\ndone\n", "{}", String::from_utf8_lossy(&out.stderr));
    assert_eq!(fs::read_to_string(p.home.join("made")).unwrap(), "wrote\n", "the real home");
}
