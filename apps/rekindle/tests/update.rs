//! Updating, going back, and everything that may try to stop either.
//!
//!   unshare -rm cargo test --features release,test-hooks --test update

mod common;
use common::*;
use std::path::PathBuf;
use std::process::Command;
use std::sync::atomic::Ordering;

/// Forge 2.0 as installed: two applications, the shell, a kernel, a library.
struct Start {
    pc: Computer,
    pk: PathBuf,
}

fn start(name: &str) -> Start {
    let pc = Computer::new(name);
    let pk = pc.dir.join("pkgs");
    let base = vec![
        app(&pk, "etch", "1.0-1", &[]),
        app(&pk, "cinder", "1.0-1", &[]),
        app(&pk, "hearth", "1.0-1", &[]),
    ];
    let system = vec![kernel(&pk, "6.1-1", false), package(&pk, "libfoo", "1-1", &[("usr/lib/libfoo.so.1", b"1")], &[])];
    pc.arch(&system);
    pc.install(&[base.clone(), system].concat());
    pc.publish("2.0", &base, &[], None);
    Start { pc, pk }
}

impl Start {
    /// 2.1: a new shell (needs a restart) and a new Etch.
    fn release_21(&self) -> PathBuf {
        let new = [app(&self.pk, "hearth", "1.0-2", &[]), app(&self.pk, "etch", "1.0-2", &[])];
        self.pc.publish("2.1", &new, &["cinder"], Some("2.0"))
    }

    fn ready(&self) {
        let (ok, s) = self.pc.client(&["check"]);
        assert!(ok, "{s}");
        assert_eq!(s["state"], "available", "{s}");
        let (ok, s) = self.pc.client(&["download"]);
        assert!(ok, "{s}");
        assert_eq!(s["state"], "ready", "{s}");
    }

    fn prepared(&self) {
        self.ready();
        let (ok, s) = self.pc.client(&["apply", "--no-restart"]);
        assert!(ok, "{s}");
        assert_eq!(s["state"], "needs-restart", "{s}");
    }
}

fn old_system(pc: &Computer) {
    let got = pc.installed();
    assert!(got.contains("hearth 1.0-1") && got.contains("etch 1.0-1") && got.contains("linux 6.1-1"), "{got}");
    assert_eq!(pc.boot_file("vmlinuz-linux"), "kernel 6.1-1");
    assert_eq!(pc.boot_file("initramfs-linux.img"), "kernel 6.1-1");
}

#[test]
fn update_becomes_good_and_can_be_undone() {
    let s = start("good");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    let (_, st) = s.pc.client(&["check"]);
    assert_eq!(st["available"]["restart"], true, "{st}");
    assert_eq!(st["available"]["kernel"], "6.2-1");
    assert_eq!(st["available"]["system_packages"], 1);
    assert_eq!(st["available"]["notes"][0]["title"], "Better");
    s.prepared();
    assert!(s.pc.root().join("system-update").is_symlink());
    old_system(&s.pc);
    let had = s.pc.root_state()["packages"].clone();

    let out = s.pc.helper(&["boot-apply"], b"");
    assert!(out.status.success(), "{}", text(&out));
    assert!(!s.pc.root().join("system-update").is_symlink());
    let got = s.pc.installed();
    assert!(got.contains("hearth 1.0-2") && got.contains("linux 6.2-1") && got.contains("cinder 1.0-1"), "{got}\n{}", text(&out));
    assert_eq!(s.pc.root_state()["phase"], "installed");
    // Until it has started well, GRUB tries it once and then takes the old one.
    assert!(s.pc.grubenv().contains("rekindle=new"));
    let entry = s.pc.boot_file("grub/custom.cfg");
    assert!(entry.contains("subvol=@rekindle-before") && entry.contains("/rekindle-old/vmlinuz"), "{entry}");
    assert_eq!(s.pc.boot_file("rekindle-old/vmlinuz"), "kernel 6.1-1");

    write(s.pc.dir.join("session"), "");
    let out = s.pc.helper(&["watch"], b"");
    assert!(out.status.success(), "{}", text(&out));
    assert_eq!(s.pc.root_state()["phase"], "good");
    assert!(!s.pc.grubenv().contains("rekindle="), "{}", s.pc.grubenv());
    assert!(!s.pc.dir.join("boot/rekindle-old").exists());
    let (_, st) = s.pc.client(&["welcome"]);
    assert_eq!(st["state"], "updated", "{st}");
    assert_eq!(st["installed"], "2.1");
    assert_eq!(st["back_version"], "2.0");
    assert!(read(s.pc.dir.join("notified")).contains("You are on Forge 2.1"));

    // Go back: the old root and the old /boot.
    write(s.pc.root().join("etc/NetworkManager/system-connections/cafe"), "new network");
    let (ok, st) = s.pc.client(&["back"]);
    assert!(ok, "{st}");
    old_system(&s.pc);
    assert_eq!(read(s.pc.root().join("etc/NetworkManager/system-connections/cafe")), "new network");
    let (_, st) = s.pc.client(&["status"]);
    assert_eq!(st["installed"], "2.0", "{st}");
    assert_eq!(st["can_go_back"], false);
    assert!(!s.pc.grubenv().contains("rekindle="));
    // What 2.1 brought is new again, not something the user took out.
    assert_eq!(s.pc.root_state()["packages"], had);
}

#[test]
fn a_system_that_nobody_gets_into_goes_back() {
    let s = start("starts");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    for n in 1..3 {
        s.pc.helper(&["watch"], b"");
        assert_eq!(s.pc.root_state()["phase"], "installed", "start {n}");
    }
    s.pc.helper(&["watch"], b"");
    old_system(&s.pc);
    let (_, st) = s.pc.client(&["status"]);
    assert_eq!(st["state"], "went-back", "{st}");
    // Not offered by itself again, and no restart loop.
    let (_, st) = s.pc.client(&["check"]);
    assert_eq!(st["state"], "went-back", "{st}");
    // A later refusal does not replace the reason it went back.
    let why = s.pc.root_state()["message"].clone();
    let out = s.pc.helper(&["install", "stable"], b"nonsense");
    assert!(!out.status.success(), "{}", text(&out));
    assert_eq!(s.pc.root_state()["message"], why);
}

#[test]
fn a_kernel_that_does_not_start_goes_back_from_the_old_entry() {
    let s = start("oldentry");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    // GRUB took the old entry: the root is the snapshot.
    write(s.pc.dir.join("rootsub"), "@rekindle-before\n");
    let real = s.pc.dir.join("pool/@");
    let out = s.pc.helper(&["watch"], b"");
    assert!(out.status.success(), "{}", text(&out));
    write(s.pc.dir.join("rootsub"), "@\n");
    assert!(real.exists());
    old_system(&s.pc);
    assert_eq!(s.pc.root_state()["phase"], "went-back");
}

#[test]
fn a_broken_image_or_a_lost_driver_goes_back_at_once() {
    let s = start("image");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", true)]);
    s.prepared();
    let out = s.pc.helper(&["boot-apply"], b"");
    assert!(out.status.success(), "{}", text(&out));
    old_system(&s.pc);
    let st = s.pc.root_state();
    assert_eq!(st["phase"], "went-back", "{st}");
    assert!(st["message"].as_str().unwrap().contains("initramfs-linux.img"), "{st}");

    let s = start("driver");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    // Built for the old kernel, and after the update for no kernel.
    write(s.pc.dir.join("dkms"), "nvidia/550, 6.1, x86_64: installed\n");
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    old_system(&s.pc);
    let st = s.pc.root_state();
    assert!(st["message"].as_str().unwrap().contains("nvidia"), "{st}");
    // The same packages are not tried again.
    let (_, st) = s.pc.client(&["check"]);
    assert!(st["state"] == "waiting" || st["state"] == "went-back", "{st}");
    assert!(st["available"].is_null(), "{st}");
}

#[test]
fn a_driver_that_does_not_build_is_found_before_the_restart() {
    let s = start("trial");
    nvidia_card(&s.pc);
    s.release_21();
    let headers = package(&s.pk, "linux-headers", "6.1-1", &[("usr/lib/modules/6.1/build/Makefile", b"old")], &[]);
    s.pc.install(&[headers]);
    s.pc.arch(&[
        kernel(&s.pk, "6.2-1", false),
        package(&s.pk, "linux-headers", "6.2-1", &[("usr/lib/modules/6.2/build/Makefile", b"new")], &[]),
    ]);
    write(s.pc.dir.join("dkms"), "nvidia/550, 6.1, x86_64: installed\n");
    write(s.pc.root().join("usr/src/nvidia-550/dkms.conf"), "x");
    write(s.pc.dir.join("dkms-fail"), "");
    s.ready();
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok);
    assert!(st["error"].as_str().unwrap().contains("nvidia 550 does not build"), "{st}");
    assert!(!s.pc.root().join("system-update").is_symlink());
    old_system(&s.pc);
}

/// An NVIDIA card running on NVIDIA's driver.
fn nvidia_card(pc: &Computer) {
    let card = pc.root().join("sys/bus/pci/devices/0000:01:00.0");
    write(card.join("vendor"), "0x10de\n");
    write(card.join("class"), "0x030000\n");
    std::os::unix::fs::symlink("../../../bus/pci/drivers/nvidia", card.join("driver")).unwrap();
}

#[test]
fn a_card_on_nvidia_keeps_its_driver_or_keeps_its_kernel() {
    let s = start("card");
    nvidia_card(&s.pc);
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.ready();
    // Nothing would give the new kernel a driver: nothing is installed.
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("none for the new kernel 6.2"), "{st}");
    assert!(!s.pc.root().join("system-update").is_symlink());
    old_system(&s.pc);

    // A ready-made module for that very kernel is as good as a built one.
    let s = start("card-ready");
    nvidia_card(&s.pc);
    s.release_21();
    let module = [("usr/lib/modules/6.2/extramodules/nvidia.ko.zst", &b"m"[..])];
    s.pc.install(&[package(&s.pk, "nvidia-open", "1-1", &[("usr/share/old-module", b"m")], &[])]);
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false), package(&s.pk, "nvidia-open", "1-2", &module, &[])]);
    s.prepared();
}

/// Version A from the feed, then version B with one changed application: only
/// that one file comes over the network. What the client said on the way is
/// kept for Temper's page test (page/test/two_versions.json).
#[test]
fn from_one_version_to_the_next_only_the_changed_app_is_downloaded() {
    let s = start("two");
    let packages = |asked: &[String]| -> Vec<String> { asked.iter().filter(|p| p.contains(".pkg.")).cloned().collect() };
    let a = [app(&s.pk, "etch", "1.0-2", &[]), app(&s.pk, "cinder", "1.0-2", &[]), app(&s.pk, "hearth", "1.0-2", &[])];
    s.pc.publish("2.1", &a, &[], Some("2.0"));
    s.prepared();
    let out = s.pc.helper(&["boot-apply"], b"");
    assert!(out.status.success(), "{}", text(&out));
    write(s.pc.dir.join("session"), "");
    s.pc.helper(&["watch"], b"");
    assert_eq!(s.pc.client(&["welcome"]).1["installed"], "2.1");
    assert!(s.pc.installed().contains("etch 1.0-2"));

    s.pc.publish("2.2", &[app(&s.pk, "etch", "1.0-3", &[])], &["cinder", "hearth"], Some("2.1"));
    s.pc.feed.log.lock().unwrap().clear();
    let found = s.pc.client(&["check"]).1;
    assert_eq!(found["available"]["forge_packages"], serde_json::json!(["etch"]), "{found}");
    assert_eq!(found["available"]["restart"], false, "{found}");
    let ready = s.pc.client(&["download"]).1;
    let done = s.pc.client(&["apply"]).1;
    let asked = s.pc.feed.log.lock().unwrap().clone();
    assert_eq!(packages(&asked), ["v2.2/etch-1.0-3-any.pkg.tar.zst"], "{asked:?}");
    assert_eq!(done["installed"], "2.2", "{done}");
    let got = s.pc.installed();
    assert!(got.contains("etch 1.0-3") && got.contains("cinder 1.0-2") && got.contains("hearth 1.0-2"), "{got}");
    let kept = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("page/test/two_versions.json");
    if std::env::var_os("REKINDLE_KEEP").is_some() {
        write(kept, serde_json::to_vec_pretty(&serde_json::json!({"check": found, "download": ready, "apply": done})).unwrap());
    }
}

#[test]
fn an_application_alone_is_applied_at_once() {
    let s = start("apps");
    // A program that is open while it is replaced.
    let open = std::fs::File::open(s.pc.root().join("usr/bin/forge-etch")).unwrap();
    s.pc.publish("2.1", &[app(&s.pk, "etch", "1.0-2", &[])], &["cinder", "hearth"], Some("2.0"));
    let (_, st) = s.pc.client(&["check"]);
    assert_eq!(st["available"]["restart"], false, "{st}");
    assert_eq!(st["available"]["forge_packages"], serde_json::json!(["etch"]));
    s.pc.feed.log.lock().unwrap().clear();
    let (ok, st) = s.pc.client(&["download"]);
    assert!(ok, "{st}");
    let asked = s.pc.feed.log.lock().unwrap().clone();
    let packages: Vec<&String> = asked.iter().filter(|p| p.contains(".pkg.")).collect();
    assert_eq!(packages, ["v2.1/etch-1.0-2-any.pkg.tar.zst"], "{asked:?}");

    let (ok, st) = s.pc.client(&["apply"]);
    assert!(ok, "{st}");
    assert_eq!(st["state"], "updated", "{st}");
    assert_eq!(st["installed"], "2.1");
    assert!(s.pc.installed().contains("etch 1.0-2"));
    assert!(!s.pc.root().join("system-update").is_symlink());
    assert!(!read(s.pc.dir.join("systemctl")).contains("reboot"));
    // The open one still reads what it opened.
    let mut old = Vec::new();
    std::io::Read::read_to_end(&mut &open, &mut old).unwrap();
    assert_eq!(old, body("etch", "1.0-1"));
    assert!(s.pc.dir.join("pool/@rekindle-before").exists());
}

#[test]
fn an_application_that_needs_newer_system_parts_is_not_applied_alone() {
    let s = start("needs");
    let newer = app(&s.pk, "etch", "1.0-2", &["depend = libfoo>=2"]);
    s.pc.publish("2.1", &[newer], &["cinder", "hearth"], Some("2.0"));
    // Arch doesn't have it yet: wait, do nothing.
    let (_, st) = s.pc.client(&["check"]);
    assert_eq!(st["state"], "waiting", "{st}");
    assert!(st["message"].as_str().unwrap().contains("Forge"), "{st}");
    s.pc.arch(&[package(&s.pk, "libfoo", "2-1", &[("usr/lib/libfoo.so.2", b"2")], &[])]);
    let (_, st) = s.pc.client(&["check"]);
    assert_eq!(st["available"]["restart"], true, "{st}");
}

#[test]
fn system_packages_need_no_forge_release_and_held_ones_stay() {
    let s = start("system");
    s.pc.install(&[package(&s.pk, "heldpkg", "1-1", &[("usr/share/held", b"1")], &[])]);
    s.pc.arch(&[
        package(&s.pk, "heldpkg", "2-1", &[("usr/share/held", b"2")], &[]),
        package(&s.pk, "libfoo", "1-2", &[("usr/lib/libfoo.so.1", b"12")], &[]),
    ]);
    let (_, st) = s.pc.client(&["check"]);
    assert_eq!(st["state"], "available", "{st}");
    assert_eq!(st["available"]["forge"], false);
    assert_eq!(st["held"], serde_json::json!(["heldpkg"]));
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    let got = s.pc.installed();
    assert!(got.contains("libfoo 1-2") && got.contains("heldpkg 1-1"), "{got}");

    // A version that is known to be bad is waited out.
    s.pc.arch(&[package(&s.pk, "libfoo", "1-3", &[("usr/lib/libfoo.so.1", b"13")], &[])]);
    s.pc.point("2.0", s.pc.next_serial(), 30, "libfoo 1-3 It breaks sound.\n", "");
    write(s.pc.dir.join("session"), "");
    s.pc.helper(&["watch"], b"");
    let (_, st) = s.pc.client(&["check"]);
    assert_eq!(st["state"], "waiting", "{st}");
    assert!(st["message"].as_str().unwrap().contains("It breaks sound"));
}

#[test]
fn nothing_that_is_not_genuine_is_taken() {
    let s = start("forged");
    let dir = s.release_21();
    let channel = s.pc.dir.join("feed/feed/channel-stable.json");
    let good = (read(&channel), read(channel.with_extension("json.minisig")));
    let refused = |why: &str| {
        let (ok, st) = s.pc.client(&["check"]);
        assert!(!ok && st["state"] == "refused", "{why}: {st}");
        assert!(!s.pc.root().join("system-update").is_symlink());
    };
    let failed = |why: &str| {
        let (ok, st) = s.pc.client(&["check"]);
        assert!(!ok && st["state"] == "failed", "{why}: {st}");
    };
    let restore = || {
        write(&channel, &good.0);
        write(channel.with_extension("json.minisig"), &good.1);
    };

    // Changed after signing.
    write(&channel, good.0.replace("\"serial\": ", "\"serial\": 9"));
    refused("changed list");
    restore();
    // Another key's signature.
    let other = Computer::new("forged-other");
    other.sign(&channel);
    refused("other key");
    restore();
    // The description changed, or signed by someone else.
    let release = dir.join("release.json");
    let original = read(&release);
    write(&release, original.replace("1.0-2", "1.0-9"));
    refused("changed description");
    write(&release, &original);
    // Properly signed, but not the one the list names.
    write(&release, original.replace("Things are better", "Things are worse"));
    s.pc.sign(&release);
    refused("swapped description");
    write(&release, &original);
    s.pc.sign(&release);
    // Signed by the right key and hostile: a path, a command, an absurd size.
    for (from, to) in [
        ("\"name\": \"forge-os.db\"", "\"name\": \"../../etc/passwd\""),
        ("\"tag\": \"v2.1\"", "\"tag\": \"..\""),
        ("\"size\": ", "\"size\": 99999999999999"),
    ] {
        write(&release, original.replacen(from, to, 1));
        s.pc.sign(&release);
        s.pc.point_at_anything("2.1");
        refused(to);
    }
    // For an updater that knows more than this one.
    write(&release, original.replacen("\"format\": 1", "\"format\": 2", 1));
    s.pc.sign(&release);
    s.pc.point_at_anything("2.1");
    failed("newer format");
    // A field it does not know, signed by the right key: passed over, never
    // acted on, or a computer could not update past the first new field.
    let ran = s.pc.dir.join("ran");
    write(&release, original.replacen("\"format\": 1", &format!("\"format\": 1, \"run\": \"touch {}\"", ran.display()), 1));
    s.pc.sign(&release);
    s.pc.point_at_anything("2.1");
    let (ok, st) = s.pc.client(&["check"]);
    assert!(ok && st["state"] == "available" && !st.to_string().contains("touch"), "{st}");
    assert!(!ran.exists());
    write(&release, &original);
    s.pc.sign(&release);
    // Expired.
    s.pc.point("2.1", s.pc.next_serial(), 0, "", "");
    std::thread::sleep(std::time::Duration::from_millis(1100));
    failed("expired");
    // Replay: an older list after a newer one was seen.
    s.pc.point("2.1", 900, 30, "", "");
    assert!(s.pc.client(&["check"]).0);
    s.pc.point("2.0", 899, 30, "", "");
    refused("replay");
    // Downgrade, with a new serial.
    write(s.pc.root().join("usr/share/rekindle/version"), "2.1\n");
    s.pc.point("2.0", 901, 30, "", "");
    failed("downgrade");
    write(s.pc.root().join("usr/share/rekindle/version"), "2.0\n");
    old_system(&s.pc);
}

#[test]
fn a_swapped_or_unlisted_file_never_reaches_pacman() {
    let s = start("swapped");
    let dir = s.release_21();
    // The server gives other bytes of the same size.
    let file = dir.join("etch-1.0-2-any.pkg.tar.zst");
    let good = bytes(&file);
    let mut evil = good.clone();
    let n = evil.len();
    evil[n / 2] ^= 1;
    s.pc.client(&["check"]);
    write(&file, &evil);
    let (ok, st) = s.pc.client(&["download"]);
    assert!(!ok && st["state"] == "refused", "{st}");
    write(&file, &good);
    s.ready();

    // What root gets is checked by root, whatever the user's side did.
    let cache = s.pc.dir.join("home/cache/rekindle");
    let meta = ["channel.json", "channel.json.minisig", "release.json", "release.json.minisig"];
    let bundle = |extra: &[(&str, &[u8])]| {
        let mut out = Vec::new();
        rekindle::bundle::start(&mut out).unwrap();
        for m in meta {
            let data = bytes(cache.join("feed").join(m));
            rekindle::bundle::entry(&mut out, m, data.len() as u64, &mut &data[..]).unwrap();
        }
        for (name, data) in extra {
            rekindle::bundle::entry(&mut out, name, data.len() as u64, &mut &data[..]).unwrap();
        }
        rekindle::bundle::end(&mut out).unwrap();
        out
    };
    let db = bytes(cache.join("files/forge-os.db"));
    for (why, extra) in [
        ("swapped", vec![("forge-os.db", &db[..]), ("etch-1.0-2-any.pkg.tar.zst", &evil[..])]),
        ("unlisted", vec![("forge-os.db", &db[..]), ("evil-1-1-any.pkg.tar.zst", &good[..])]),
        ("path", vec![("forge-os.db", &db[..]), ("../../x", &good[..])]),
        ("seed path", vec![("forge-os.db", &db[..]), ("seed/../../x.pkg.tar.zst", &good[..])]),
        ("seed over ours", vec![("forge-os.db", &db[..]), ("seed/etch-1.0-2-any.pkg.tar.zst", &evil[..])]),
        ("twice", vec![("forge-os.db", &db[..]), ("forge-os.db", &db[..])]),
    ] {
        let out = s.pc.helper(&["install", "stable"], &bundle(&extra));
        assert_eq!(out.status.code(), Some(3), "{why}: {}", text(&out));
        assert!(!s.pc.root().join("var/lib/rekindle/stage").exists(), "{why}");
    }
    // Cut off half way: not forged, but nothing happens.
    let whole = bundle(&[("forge-os.db", &db[..])]);
    let out = s.pc.helper(&["install", "stable"], &whole[..whole.len() / 2]);
    assert_eq!(out.status.code(), Some(1), "{}", text(&out));
    // Without the helper's own list of channels, nothing.
    assert!(!s.pc.helper(&["install", "nightly"], &whole).status.success());
    assert!(!s.pc.helper(&["install", "stable", "--root=/x"], &whole).status.success());
    old_system(&s.pc);
}

#[test]
fn downloads_resume_and_the_network_may_go() {
    let s = start("resume");
    s.release_21();
    s.pc.client(&["check"]);
    s.pc.feed.cut.store(5000, std::sync::atomic::Ordering::SeqCst);
    s.pc.feed.log.lock().unwrap().clear();
    let (ok, st) = s.pc.client(&["download"]);
    assert!(!ok && st["state"] == "offline", "{st}");
    let (ok, st) = s.pc.client(&["download"]);
    assert!(ok && st["state"] == "ready", "{st}");
    let asked = s.pc.feed.log.lock().unwrap().join("\n");
    assert!(asked.contains(" from 5000"), "{asked}");
    // No server at all.
    write(s.pc.root().join("usr/share/rekindle/feed"), "http://127.0.0.1:9/releases/download");
    let (ok, st) = s.pc.client(&["check"]);
    assert!(!ok, "{st}");
    assert_eq!(st["state"], "ready", "what is downloaded stays ready: {st}");
}

#[test]
fn things_in_the_way_stop_it_before_the_restart() {
    let s = start("inway");
    let new = [app(&s.pk, "hearth", "1.0-2", &[]), app(&s.pk, "newapp", "1.0-1", &[])];
    s.pc.publish("2.1", &new, &["etch", "cinder"], Some("2.0"));
    s.ready();
    let apply = |why: &str| {
        let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
        assert!(!ok, "{why}: {st}");
        assert!(!s.pc.root().join("system-update").is_symlink());
        st["error"].as_str().unwrap().to_string()
    };
    write(s.pc.root().join("var/lib/pacman/db.lck"), "");
    assert!(apply("lock").contains("Another program"));
    std::fs::remove_file(s.pc.root().join("var/lib/pacman/db.lck")).unwrap();

    write(s.pc.dir.join("dismiss"), "");
    assert!(apply("password").contains("password"));
    std::fs::remove_file(s.pc.dir.join("dismiss")).unwrap();

    write(s.pc.dir.join("fstype"), "ext4\n");
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["needs_no_undo_consent"] == true, "{st}");
    write(s.pc.dir.join("fstype"), "btrfs\n");

    let battery = s.pc.root().join("sys/class/power_supply/BAT0");
    write(battery.join("type"), "Battery\n");
    write(battery.join("capacity"), "12\n");
    assert!(apply("battery").contains("battery"));
    write(battery.join("capacity"), "80\n");
    s.ready_again();
}

#[test]
fn a_file_owned_by_nobody_is_found() {
    let s = start("unowned");
    s.pc.publish("2.1", &[package(&s.pk, "hearth", "1.0-2", &[("usr/bin/forge-hearth", b"2"), ("etc/mine", b"new")], &[])], &["etch", "cinder"], Some("2.0"));
    write(s.pc.root().join("etc/mine"), "the user's");
    s.ready();
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("/etc/mine"), "{st}");
    assert_eq!(read(s.pc.root().join("etc/mine")), "the user's");
}

/// Kills the root part at every program it runs while installing, before and
/// after, then starts the computer the way GRUB would.
#[test]
fn a_power_cut_at_any_step_leaves_a_system_that_starts() {
    let mut cuts = 0;
    for when in ["before", "after"] {
        for n in 1.. {
            let s = start(&format!("cut-{when}-{n}"));
            s.release_21();
            s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
            s.prepared();
            write(s.pc.dir.join("die-at"), n.to_string());
            write(s.pc.dir.join("die-when"), when);
            write(s.pc.dir.join("count"), "0");
            s.pc.helper(&["boot-apply"], b"");
            let died = read(s.pc.dir.join("died"));
            std::fs::remove_file(s.pc.dir.join("die-at")).unwrap();
            if died.is_empty() {
                break;
            }
            cuts += 1;
            power_on(&s.pc, &format!("{when} {n}: {died}"));
            let _ = std::fs::remove_dir_all(&s.pc.dir);
        }
    }
    assert!(cuts > 20, "only {cuts} cuts");
}

/// GRUB's choice, then the services, until nothing restarts any more.
fn power_on(pc: &Computer, cut: &str) {
    let env = pc.grubenv();
    if env.contains("rekindle=tried") {
        write(pc.dir.join("rootsub"), "@rekindle-before\n");
        pc.helper(&["watch"], b"");
        write(pc.dir.join("rootsub"), "@\n");
    } else {
        // The new one, which must be able to start.
        if env.contains("rekindle=new") {
            write(pc.dir.join("boot/grub/grubenv"), "rekindle=tried\n");
        }
        pc.helper(&["boot-apply"], b"");
        write(pc.dir.join("session"), "");
        pc.helper(&["watch"], b"");
    }
    let got = pc.installed();
    let old = got.contains("linux 6.1-1") && got.contains("hearth 1.0-1") && got.contains("etch 1.0-1");
    let new = got.contains("linux 6.2-1") && got.contains("hearth 1.0-2") && got.contains("etch 1.0-2");
    assert!(old || new, "{cut}: half an update: {got}");
    let want = if old { "kernel 6.1-1" } else { "kernel 6.2-1" };
    assert_eq!(pc.boot_file("vmlinuz-linux"), want, "{cut}");
    assert_eq!(pc.boot_file("initramfs-linux.img"), want, "{cut}");
    assert!(!pc.root().join("system-update").is_symlink(), "{cut}: it would loop");
}

/// A power cut while going back.
#[test]
fn a_power_cut_while_going_back_is_finished_later() {
    let mut cuts = 0;
    for when in ["before", "after"] {
        for n in 1.. {
            let s = start(&format!("back-{when}-{n}"));
            s.release_21();
            s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
            s.prepared();
            s.pc.helper(&["boot-apply"], b"");
            write(s.pc.dir.join("die-at"), n.to_string());
            write(s.pc.dir.join("die-when"), when);
            write(s.pc.dir.join("count"), "0");
            s.pc.helper(&["back"], b"");
            let died = read(s.pc.dir.join("died"));
            std::fs::remove_file(s.pc.dir.join("die-at")).unwrap();
            if died.is_empty() {
                break;
            }
            cuts += 1;
            let env = s.pc.grubenv();
            if env.contains("rekindle=tried") {
                write(s.pc.dir.join("rootsub"), "@rekindle-before\n");
                s.pc.helper(&["watch"], b"");
                write(s.pc.dir.join("rootsub"), "@\n");
                old_system(&s.pc);
            } else {
                // Not yet begun, or finished: one of the two, whole.
                let got = s.pc.installed();
                let kernel = s.pc.boot_file("vmlinuz-linux");
                let version = if got.contains("linux 6.1-1") { "kernel 6.1-1" } else { "kernel 6.2-1" };
                assert_eq!(kernel, version, "{when} {n}: {died} {env}");
            }
            let _ = std::fs::remove_dir_all(&s.pc.dir);
        }
    }
    assert!(cuts > 8, "only {cuts} cuts");
}

#[test]
fn tonight_installs_at_shutdown_only_when_plugged_in() {
    let s = start("tonight");
    s.release_21();
    s.ready();
    let (ok, st) = s.pc.client(&["apply", "--tonight"]);
    assert!(ok && st["tonight"] == true, "{st}");
    assert!(!s.pc.root().join("system-update").is_symlink());
    let supply = s.pc.root().join("sys/class/power_supply");
    write(supply.join("AC/type"), "Mains\n");
    write(supply.join("AC/online"), "0\n");
    write(s.pc.dir.join("jobs"), "1 poweroff.target start waiting\n");
    s.pc.helper(&["at-shutdown"], b"");
    assert!(!s.pc.root().join("system-update").is_symlink(), "on battery");
    write(supply.join("AC/online"), "1\n");
    write(s.pc.dir.join("jobs"), "1 reboot.target start waiting\n");
    s.pc.helper(&["at-shutdown"], b"");
    assert!(!s.pc.root().join("system-update").is_symlink(), "a restart is not a shutdown");
    write(s.pc.dir.join("jobs"), "1 poweroff.target start waiting\n");
    s.pc.helper(&["at-shutdown"], b"");
    assert!(s.pc.root().join("system-update").is_symlink());
    s.pc.helper(&["boot-apply"], b"");
    assert!(read(s.pc.dir.join("systemctl")).lines().any(|l| l == "--no-block poweroff"));
    assert_eq!(s.pc.root_state()["phase"], "installed");
}

#[test]
fn one_quiet_notification_and_at_once_for_an_urgent_one() {
    let s = start("notes");
    s.release_21();
    s.pc.client(&["check", "--scheduled"]);
    s.pc.client(&["check", "--scheduled"]);
    let notes = read(s.pc.dir.join("notified"));
    assert_eq!(notes.lines().count(), 1, "{notes}");
    assert!(notes.contains("Forge 2.1 is ready"), "{notes}");
    s.pc.point("2.1", s.pc.next_serial(), 30, "", "A hole in the browser is closed.");
    s.pc.client(&["check", "--scheduled"]);
    let notes = read(s.pc.dir.join("notified"));
    assert!(notes.lines().count() == 2 && notes.contains("important fix"), "{notes}");
}

#[test]
fn a_full_disk_or_boot_partition() {
    let s = start("full");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.ready();
    // A /boot of its own with next to nothing free.
    let boot = s.pc.dir.join("boot");
    let kept = s.pc.dir.join("boot-kept");
    assert!(std::process::Command::new("cp").arg("-a").arg(&boot).arg(&kept).status().unwrap().success());
    assert!(std::process::Command::new("mount").args(["-t", "tmpfs", "-o", "size=2m", "tmpfs"]).arg(&boot).status().unwrap().success());
    assert!(std::process::Command::new("cp").arg("-a").arg(kept.join(".")).arg(&boot).status().unwrap().success());
    write(boot.join("filler"), vec![0u8; 1_900_000]);
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("/boot"), "{st}");
    assert!(std::process::Command::new("umount").arg(&boot).status().unwrap().success());
    old_system(&s.pc);

    // Root's folder on a small disk: the copy stops, nothing else happens.
    let state = s.pc.root().join("var/lib/rekindle");
    std::fs::create_dir_all(&state).unwrap();
    assert!(std::process::Command::new("mount").args(["-t", "tmpfs", "-o", "size=1m", "tmpfs"]).arg(&state).status().unwrap().success());
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("room"), "{st}");
    assert!(std::process::Command::new("umount").arg(&state).status().unwrap().success());
    s.prepared_again();
}

impl Start {
    fn ready_again(&self) {
        let (ok, st) = self.pc.client(&["apply", "--no-restart"]);
        assert!(ok && st["state"] == "needs-restart", "{st}");
        let (ok, st) = self.pc.client(&["cancel"]);
        assert!(ok && st["state"] == "ready", "{st}");
        assert!(!self.pc.root().join("system-update").is_symlink());
    }

    fn prepared_again(&self) {
        let (ok, st) = self.pc.client(&["apply", "--no-restart"]);
        assert!(ok && st["state"] == "needs-restart", "{st}");
    }
}

/// Going back replaces the whole root, so with the user's files in it there is
/// no way back to offer.
#[test]
fn a_home_inside_the_system_disk_means_no_way_back() {
    let s = start("nohome");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    write(s.pc.dir.join("nohome"), "");
    s.ready();
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("/home"), "{st}");
    old_system(&s.pc);
    let (ok, st) = s.pc.client(&["apply", "--no-restart", "--without-undo"]);
    assert!(ok, "{st}");
    s.pc.helper(&["boot-apply"], b"");
    assert_eq!(s.pc.root_state()["undo"], false);
    assert!(!s.pc.client(&["back"]).0);
}

/// Every copy of `name` anywhere on the system disk.
fn copies(pc: &Computer, name: &str) -> Vec<PathBuf> {
    let out = Command::new("find").arg(pc.dir.join("pool")).args(["-name", name]).output().unwrap();
    String::from_utf8_lossy(&out.stdout).lines().map(PathBuf::from).collect()
}

fn gone_back(name: &str) -> Start {
    let s = start(name);
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    write(s.pc.dir.join("session"), "");
    s.pc.helper(&["watch"], b"");
    write(s.pc.root().join("var/lib/libvirt/images/vm.qcow2"), "disk");
    let (ok, st) = s.pc.client(&["back"]);
    assert!(ok, "{st}");
    // The next start.
    s.pc.helper(&["watch"], b"");
    s
}

#[test]
fn what_was_saved_since_the_update_is_kept_for_a_while() {
    let s = gone_back("kept");
    let kept = copies(&s.pc, "vm.qcow2");
    assert_eq!(kept.len(), 1, "{kept:?}");
    let st = s.pc.client(&["status"]).1;
    let name = st["kept"]["name"].as_str().unwrap_or_else(|| panic!("{st}")).to_string();
    assert!(kept[0].starts_with(s.pc.dir.join("pool").join(&name)), "{kept:?}");
    assert_eq!(st["kept"]["device"], "/dev/vda2");
    // Fourteen days later.
    let pool = s.pc.dir.join("pool");
    std::fs::rename(pool.join(&name), pool.join("@rekindle-broken-1000")).unwrap();
    s.pc.helper(&["watch"], b"");
    assert!(copies(&s.pc, "vm.qcow2").is_empty());
}

#[test]
fn the_kept_system_gives_way_when_an_update_needs_the_room() {
    let s = gone_back("kept-room");
    assert_eq!(copies(&s.pc, "vm.qcow2").len(), 1);
    // More than any disk holds.
    let huge = package(&s.pk, "libfoo", "2-1", &[("usr/lib/libfoo.so.1", b"2")], &["size = 1000000000000000"]);
    s.pc.arch(&[huge]);
    s.pc.client(&["check"]);
    s.pc.client(&["download"]);
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("GB free"), "{st}");
    assert!(copies(&s.pc, "vm.qcow2").is_empty(), "{st}");
}

/// The lock is root's alone, and a step that finds it taken waits: busy is not
/// the same as a system that does not work.
#[test]
fn a_held_lock_does_not_bring_the_old_system_back() {
    use std::os::fd::AsRawFd;
    use std::os::unix::fs::PermissionsExt;
    let s = start("locked");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    write(s.pc.dir.join("session"), "");
    let path = s.pc.root().join("var/lib/rekindle/lock");
    assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
    let f = std::fs::File::open(&path).unwrap();
    assert_eq!(unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX) }, 0);
    let held = std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(500));
        drop(f);
    });
    let out = s.pc.helper(&["watch"], b"");
    held.join().unwrap();
    assert_eq!(s.pc.root_state()["phase"], "good", "{}", text(&out));
}

#[test]
fn without_grub_there_is_no_way_back_and_it_is_said_first() {
    let s = start("nogrub");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.ready();
    std::fs::remove_file(s.pc.dir.join("boot/grub/grub.cfg")).unwrap();
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("GRUB"), "{st}");
    old_system(&s.pc);
}

#[test]
fn a_start_up_entry_that_cannot_be_written_stops_the_install() {
    let s = start("grubfail");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.prepared();
    write(s.pc.dir.join("grub-fail"), "");
    s.pc.helper(&["boot-apply"], b"");
    old_system(&s.pc);
    let st = s.pc.root_state();
    assert_eq!(st["phase"], "failed", "{st}");
    assert!(st["message"].as_str().unwrap().contains("Nothing was installed"), "{st}");
}

/// Arch moved on between the look and the install, so what root installed is
/// not what was offered: going back is still what there is to say.
#[test]
fn going_back_is_said_even_when_arch_moved_on_in_between() {
    let s = start("moved-on");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.ready();
    s.pc.arch(&[kernel(&s.pk, "6.2-2", false)]);
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(ok, "{st}");
    s.pc.helper(&["boot-apply"], b"");
    for _ in 0..3 {
        s.pc.helper(&["watch"], b"");
    }
    old_system(&s.pc);
    let st = s.pc.client(&["status"]).1;
    assert_eq!(st["state"], "went-back", "{st}");
}

/// Forge 2.0 on a system with a library `epoxy` that Etch loads.
fn with_a_library(name: &str, soname: &str) -> Start {
    let s = start(name);
    let lib = package(&s.pk, "libepoxy", "1-1", &[("usr/lib/libepoxy.so.0", b"0")], &[]);
    let etch = package(&s.pk, "etch", "1.0-2", &[("usr/bin/forge-etch", &loads(&s.pk, soname))], &[]);
    s.pc.arch(std::slice::from_ref(&lib));
    s.pc.install(std::slice::from_ref(&lib));
    s.pc.install(std::slice::from_ref(&etch));
    s.pc.publish("2.0.1", std::slice::from_ref(&etch), &["cinder", "hearth"], Some("2.0"));
    s
}

/// Arch renames the library and has a new kernel; Forge 2.1 has a new shell.
fn arch_moves_the_library(s: &Start, hearth_extra: &[&str]) {
    let lib = package(&s.pk, "libepoxy", "2-1", &[("usr/lib/libepoxy.so.1", b"1")], &[]);
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false), lib]);
    let hearth = app(&s.pk, "hearth", "1.0-2", hearth_extra);
    s.pc.publish("2.1", &[hearth], &["cinder", "etch"], Some("2.0.1"));
}

#[test]
fn a_system_update_that_would_take_a_library_away_waits_and_forge_goes_on() {
    let s = with_a_library("soname", "libepoxy.so.0");
    arch_moves_the_library(&s, &[]);
    s.prepared();
    let out = s.pc.helper(&["boot-apply"], b"");
    let got = s.pc.installed();
    assert!(got.contains("hearth 1.0-2") && got.contains("libepoxy 1-1") && got.contains("linux 6.1-1"), "{got}{}", text(&out));
    let why = "Etch still needs libepoxy.so.0; the system part waits for a new Etch.";
    s.pc.helper(&["watch"], b"");
    let st = s.pc.client(&["check"]).1;
    assert!(st["state"] == "waiting" && st["message"] == why, "{st}");

    // A new Etch for the new library: now all of it goes.
    let etch = package(&s.pk, "etch", "1.0-3", &[("usr/bin/forge-etch", &loads(&s.pk, "libepoxy.so.1"))], &[]);
    s.pc.publish("2.2", &[etch], &["cinder", "hearth"], Some("2.1"));
    write(s.pc.dir.join("session"), "");
    s.pc.helper(&["watch"], b"");
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    let got = s.pc.installed();
    assert!(got.contains("etch 1.0-3") && got.contains("libepoxy 2-1") && got.contains("linux 6.2-1"), "{got}");
}

#[test]
fn a_forge_part_that_cannot_stand_alone_waits_with_the_system() {
    let s = with_a_library("soname-both", "libepoxy.so.0");
    arch_moves_the_library(&s, &["depend = libepoxy>=2"]);
    s.ready();
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("Etch still needs libepoxy.so.0"), "{st}");
    let got = s.pc.installed();
    assert!(got.contains("hearth 1.0-1") && got.contains("libepoxy 1-1"), "{got}");
}

#[test]
fn a_library_that_was_missing_already_holds_nothing_back() {
    let s = with_a_library("soname-gone", "libneverwas.so.9");
    arch_moves_the_library(&s, &[]);
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    let got = s.pc.installed();
    assert!(got.contains("libepoxy 2-1") && got.contains("linux 6.2-1"), "{got}");
}

/// Before the first release there is nothing on the server.
#[test]
fn an_empty_server_is_said_in_plain_words() {
    let s = start("empty");
    std::fs::remove_file(s.pc.dir.join("feed/feed/channel-stable.json")).unwrap();
    let (ok, st) = s.pc.client(&["check"]);
    assert!(!ok && st["state"] == "failed", "{st}");
    assert!(st["message"].as_str().unwrap().starts_with("No version of Forge has been published"), "{st}");
}

const KERNELS: [&str; 3] = ["linux", "linux-lts", "linux-zen"];

/// A laptop with three kernels, started on LTS, its card on NVIDIA's driver,
/// which builds for LTS alone; the gamepad driver builds for all. 2.1 comes with
/// a new version of all three.
fn three_kernels(name: &str) -> Start {
    let s = start(name);
    nvidia_card(&s.pc);
    let set = |version: &str| -> Vec<PathBuf> {
        KERNELS
            .iter()
            .flat_map(|k| {
                let release = format!("{version}-{k}");
                let build = format!("usr/lib/modules/{release}/build/Makefile");
                [
                    kernel_called(&s.pk, k, &release, &format!("{version}-1"), false),
                    package(&s.pk, &format!("{k}-headers"), &format!("{version}-1"), &[(&build, b"m")], &[]),
                ]
            })
            .collect()
    };
    // In place of the single kernel every test starts with.
    s.pc.remove("linux");
    s.pc.install(&set("6.1"));
    // What the hook of a real install left on /boot.
    for k in KERNELS {
        write(s.pc.dir.join(format!("boot/vmlinuz-{k}")), "kernel 6.1-1");
        write(s.pc.dir.join(format!("boot/initramfs-{k}.img")), "kernel 6.1-1");
    }
    write(s.pc.dir.join("uname"), "6.1-linux-lts\n");
    write(s.pc.root().join("usr/src/nvidia-550/dkms.conf"), "x");
    write(s.pc.root().join("usr/src/hid-xpadneo-v1/dkms.conf"), "x");
    write(s.pc.dir.join("dkms"), dkms("6.1", &KERNELS, &["linux-lts"]));
    write(s.pc.dir.join("dkms-after"), dkms("6.2", &KERNELS, &["linux-lts"]));
    write(s.pc.dir.join("hook-says"), [hook("nvidia/550", "6.2-linux"), hook("nvidia/550", "6.2-linux-zen")].concat());
    // NVIDIA does not compile for these two.
    write(s.pc.dir.join("dkms-fail"), "nvidia/550*6.2-linux\nnvidia/550*6.2-linux-zen\n");
    s.release_21();
    s.pc.arch(&set("6.2"));
    s
}

/// `dkms status`: the gamepad driver on `hid`, NVIDIA's on `nvidia`.
fn dkms(version: &str, hid: &[&str], nvidia: &[&str]) -> String {
    let line = |m: &str, k: &&str| format!("{m}, {version}-{k}, x86_64: installed\n");
    hid.iter().map(|k| line("hid-xpadneo/v1", k)).chain(nvidia.iter().map(|k| line("nvidia/550", k))).collect()
}

/// What Arch's dkms hook prints for a build that fails.
fn hook(module: &str, kernel: &str) -> String {
    format!(
        "==> dkms install --no-depmod {module} -k {kernel}\n\nError! Bad return status for module build on kernel: {kernel} (x86_64)\n\
         Consult /var/lib/dkms/{module}/build/make.log for more information.\n\
         ==> WARNING: `dkms install --no-depmod {module} -k {kernel}' exited 10\n"
    )
}

fn updated(s: &Start) {
    let got = s.pc.installed();
    assert!(KERNELS.iter().all(|k| got.contains(&format!("{k} 6.2-1"))), "{got}");
    assert_eq!(s.pc.root_state()["phase"], "installed", "{}", s.pc.root_state());
}

fn not_updated(s: &Start) {
    let got = s.pc.installed();
    assert!(KERNELS.iter().all(|k| got.contains(&format!("{k} 6.1-1"))), "{got}");
    assert!(KERNELS.iter().all(|k| s.pc.boot_file(&format!("vmlinuz-{k}")) == "kernel 6.1-1"));
}

#[test]
fn a_kernel_that_never_had_nvidia_holds_nothing_back() {
    let s = three_kernels("three");
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    updated(&s);

    // Said by the mkinitcpio hook, for a kernel without the driver.
    let s = three_kernels("three-image");
    let image = "==> Starting build: '6.2-linux'\n==> ERROR: module not found: 'nvidia_drm'\n";
    write(s.pc.dir.join("hook-says"), format!("{}{image}", hook("nvidia/550", "6.2-linux")));
    s.prepared();
    s.pc.helper(&["boot-apply"], b"");
    updated(&s);
}

#[test]
fn the_kernel_that_starts_is_not_updated_without_nvidia() {
    let s = three_kernels("three-lts");
    write(s.pc.dir.join("dkms-fail"), "nvidia/550*6.2-linux-lts\n");
    s.ready();
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("nvidia 550 does not build for the new kernel 6.2-linux-lts"), "{st}");
    not_updated(&s);
}

#[test]
fn a_driver_any_kernel_had_must_build_for_its_successor() {
    let s = three_kernels("three-pad");
    write(s.pc.dir.join("dkms-fail"), "hid-xpadneo/v1*6.2-linux-zen\n");
    s.ready();
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("hid-xpadneo v1 does not build"), "{st}");
    not_updated(&s);
}

#[test]
fn a_new_kernel_needs_nvidia_too() {
    let s = three_kernels("three-new");
    let release = "6.2-linux-hardened";
    let mut arch: Vec<PathBuf> = std::fs::read_dir(s.pc.dir.join("arch")).unwrap().flatten().map(|e| e.path())
        .filter(|p| p.to_string_lossy().ends_with("-6.2-1-any.pkg.tar.zst"))
        .collect();
    let hardened = kernel_called(&s.pk, "linux-hardened", release, "6.2-1", false);
    let zen = package(&s.pk, "linux-zen", "6.2-1", &[
        ("usr/lib/modules/6.2-linux-zen/pkgbase", b"linux-zen\n"),
        ("usr/lib/modules/6.2-linux-zen/vmlinuz", b"kernel 6.2-1"),
        ("usr/lib/modules/6.2-linux-zen/initramfs", b"kernel 6.2-1"),
    ], &["depend = linux-hardened"]);
    arch.retain(|p| !p.ends_with("linux-zen-6.2-1-any.pkg.tar.zst"));
    let copies = s.pc.dir.join("arch-new");
    std::fs::create_dir_all(&copies).unwrap();
    let arch: Vec<PathBuf> = arch.iter().map(|p| {
        let to = copies.join(p.file_name().unwrap());
        std::fs::copy(p, &to).unwrap();
        to
    }).chain([hardened, zen]).collect();
    std::fs::remove_dir_all(s.pc.dir.join("arch")).unwrap();
    s.pc.arch(&arch);
    s.ready();
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(!ok && st["error"].as_str().unwrap().contains("linux-hardened"), "{st}");
}

#[test]
fn losing_a_driver_in_the_real_install_goes_back() {
    let go = |name: &str, hid: &[&str], nvidia: &[&str], says: String, why: &str| {
        let s = three_kernels(name);
        write(s.pc.dir.join("dkms-after"), dkms("6.2", hid, nvidia));
        write(s.pc.dir.join("hook-says"), says);
        s.prepared();
        s.pc.helper(&["boot-apply"], b"");
        not_updated(&s);
        let st = s.pc.root_state();
        assert!(st["phase"] == "went-back" && st["message"].as_str().unwrap().contains(why), "{st}");
    };
    go("lost-lts", &KERNELS, &[], hook("nvidia/550", "6.2-linux-lts"), "could not be built");
    go("lost-pad", &["linux", "linux-lts"], &["linux-lts"], hook("hid-xpadneo/v1", "6.2-linux-zen"), "could not be built");
    // Nobody can tell what these are about.
    go("lost-unsaid", &KERNELS, &["linux-lts"], "==> ERROR: module not found: 'nvidia'\n".into(), "could not be built");
    go("lost-other", &KERNELS, &["linux-lts"], "==> Starting build: '6.2-linux'\n==> ERROR: file not found: 'x'\n".into(), "could not be built");
}

#[test]
fn several_files_are_downloaded_at_once_and_each_is_still_checked() {
    let s = start("at-once");
    let names = ["a1", "a2", "a3", "a4", "a5", "a6", "a7"];
    let old: Vec<_> = names.iter().map(|n| app(&s.pk, n, "1.0-1", &[])).collect();
    s.pc.install(&old);
    let new: Vec<_> = names.iter().map(|n| app(&s.pk, n, "1.0-2", &[])).collect();
    let dir = s.pc.publish("2.1", &new, &["cinder", "etch", "hearth"], Some("2.0"));
    assert!(s.pc.client(&["check"]).0);
    s.pc.feed.slow.store(300, Ordering::SeqCst);
    // One of them is not what the release lists.
    let file = dir.join("a4-1.0-2-any.pkg.tar.zst");
    let good = bytes(&file);
    let mut evil = good.clone();
    let n = evil.len();
    evil[n / 2] ^= 1;
    write(&file, &evil);
    let (ok, st) = s.pc.client(&["download"]);
    assert!(!ok && st["state"] == "refused", "{st}");
    write(&file, &good);
    assert!(s.pc.client(&["check"]).0);
    let (ok, st) = s.pc.client(&["download"]);
    assert!(ok, "{st}");
    assert_eq!(s.pc.feed.most.load(Ordering::SeqCst), 5);
    for n in names {
        let got = s.pc.dir.join(format!("home/cache/rekindle/files/{n}-1.0-2-any.pkg.tar.zst"));
        assert_eq!(bytes(&got), bytes(dir.join(format!("{n}-1.0-2-any.pkg.tar.zst"))), "{n}");
    }
}

#[test]
fn an_upgrade_by_pacman_is_neither_offered_again_nor_undone() {
    let s = start("byhand");
    s.release_21();
    s.pc.install(&[app(&s.pk, "hearth", "1.0-2", &[]), app(&s.pk, "etch", "1.0-2", &[])]);
    // The new `rekindle` package says so.
    write(s.pc.root().join("usr/share/rekindle/version"), "2.1\n");
    let (ok, st) = s.pc.client(&["check"]);
    assert!(ok && st["state"] == "up-to-date" && st["installed"] == "2.1", "{st}");

    // Upgraded by hand between preparing and restarting: the plan is old.
    let s = start("between");
    s.release_21();
    s.prepared();
    s.pc.install(&[app(&s.pk, "hearth", "1.0-3", &[])]);
    s.pc.helper(&["boot-apply"], b"");
    let got = s.pc.installed();
    assert!(got.contains("hearth 1.0-3") && got.contains("etch 1.0-1"), "{got}");
    let st = s.pc.root_state();
    assert!(st["message"].as_str().unwrap().contains("changed by pacman"), "{st}");
    let (_, st) = s.pc.client(&["check"]);
    assert_eq!(st["available"]["forge_packages"], serde_json::json!(["etch"]), "{st}");
    let (ok, st) = s.pc.client(&["download"]);
    assert!(ok, "{st}");
    // Root's own pacman runs say that they are Rekindle's, for the note.
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(ok, "{st}");
    let calls = read(s.pc.dir.join("inside"));
    assert!(!calls.is_empty() && calls.lines().all(|l| l.starts_with("1 ")), "{calls}");
}

#[test]
fn a_signature_left_by_pacman_does_not_stop_the_install() {
    let s = start("leftsig");
    s.release_21();
    s.prepared();
    // `pacman -Sy` by hand leaves the signature of the database it fetched.
    write(s.pc.root().join("var/lib/pacman/sync/forge-os.db.sig"), "of another database");
    s.pc.helper(&["boot-apply"], b"");
    let st = s.pc.root_state();
    assert_eq!(st["phase"], "installed", "{st}");
    assert!(!s.pc.root().join("var/lib/pacman/sync/forge-os.db.sig").exists());
}

// "Update": one click, one password, and the rest by itself.

/// Waits until the page would show `state`, and gives that status.
fn until(pc: &Computer, state: &str) -> serde_json::Value {
    let mut last = serde_json::Value::Null;
    for _ in 0..600 {
        last = pc.client(&["status"]).1;
        if last["state"] == state {
            return last;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    panic!("never {state}: {last}");
}

fn finished(child: std::process::Child) -> (bool, String) {
    let out = child.wait_with_output().unwrap();
    (out.status.success(), text(&out))
}

fn called(pc: &Computer, what: &str) -> usize {
    read(pc.dir.join("calls")).lines().filter(|l| l.starts_with(what)).count()
}

fn restarts(pc: &Computer) -> usize {
    read(pc.dir.join("systemctl")).lines().filter(|l| *l == "reboot").count()
}

/// The root part has gone, so what was allowed has ended.
fn helper_gone(pc: &Computer) {
    let pid: i32 = read(pc.dir.join("helper.pid")).trim().parse().unwrap();
    for _ in 0..100 {
        let stat = read(format!("/proc/{pid}/stat"));
        if stat.is_empty() || stat.contains(") Z ") {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    panic!("the helper is still there");
}

fn not_prepared(s: &Start) {
    assert!(!s.pc.root().join("system-update").is_symlink());
    assert_ne!(s.pc.root_state()["phase"], "prepared");
    assert_eq!(restarts(&s.pc), 0);
    old_system(&s.pc);
}

#[test]
fn one_click_and_one_password_do_the_whole_update() {
    let s = start("click");
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    let (ok, said) = finished(s.pc.spawn(&["update", "--here"], 1));
    assert!(ok, "{said}");
    assert_eq!(called(&s.pc, "pkexec "), 1);
    assert_eq!(restarts(&s.pc), 1);
    assert!(s.pc.root().join("system-update").is_symlink());
    helper_gone(&s.pc);
    let out = s.pc.helper(&["boot-apply"], b"");
    assert!(out.status.success(), "{}", text(&out));
    let got = s.pc.installed();
    assert!(got.contains("hearth 1.0-2") && got.contains("linux 6.2-1"), "{got}");
}

#[test]
fn a_dismissed_password_downloads_nothing() {
    let s = start("dismissed");
    s.release_21();
    write(s.pc.dir.join("dismiss"), "");
    let (ok, said) = finished(s.pc.spawn(&["update", "--here"], 1));
    assert!(!ok && said.contains("The password was not given."), "{said}");
    let st = s.pc.client(&["status"]).1;
    assert_eq!(st["state"], "available", "{st}");
    assert_eq!(st["note"], "The password was not given.");
    let asked = s.pc.feed.log.lock().unwrap().clone();
    assert!(!asked.iter().any(|p| p.contains(".pkg.")), "{asked:?}");
    assert_eq!(s.pc.root_state(), serde_json::Value::Null);
}

#[test]
fn a_helper_that_dies_in_the_middle_is_said() {
    let s = start("helperdies");
    s.release_21();
    s.pc.feed.slow.store(20_000, Ordering::SeqCst);
    let run = s.pc.spawn(&["update", "--here"], 1);
    for _ in 0..200 {
        if s.pc.client(&["status"]).1["message"].as_str().unwrap().starts_with("Downloading") {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    ok(Command::new("kill").arg(read(s.pc.dir.join("helper.pid")).trim()));
    let (worked, said) = finished(run);
    assert!(!worked && said.contains("stopped unexpectedly"), "{said}");
    assert!(s.pc.client(&["status"]).1["note"].as_str().unwrap().contains("stopped unexpectedly"));
    not_prepared(&s);
}

#[test]
fn a_download_that_fails_after_the_password_ends_the_permission() {
    let s = start("dlfails");
    let dir = s.release_21();
    std::fs::remove_file(dir.join("etch-1.0-2-any.pkg.tar.zst")).unwrap();
    let (ok, said) = finished(s.pc.spawn(&["update", "--here"], 1));
    assert!(!ok && said.contains("is not on the server"), "{said}");
    assert_eq!(called(&s.pc, "pkexec "), 1);
    helper_gone(&s.pc);
    assert_eq!(s.pc.client(&["status"]).1["state"], "failed");
    not_prepared(&s);
}

#[test]
fn the_countdown_can_be_cancelled() {
    let s = start("uncount");
    s.release_21();
    let run = s.pc.spawn(&["update", "--here"], 30);
    let st = until(&s.pc, "countdown");
    assert!(st["seconds"].as_u64().unwrap() > 20, "{st}");
    // Ready, not finished: the installing at the restart is still to come.
    assert!(st["run"] == true && st["percent"] == 50 && st["step"] == 3 && st["steps"] == 6, "{st}");
    let (worked, st) = s.pc.client(&["cancel"]);
    assert!(worked, "{st}");
    let (worked, said) = finished(run);
    assert!(worked, "{said}");
    assert_eq!(called(&s.pc, "pkexec "), 1);
    helper_gone(&s.pc);
    not_prepared(&s);
}

#[test]
fn later_keeps_it_prepared_and_tonight_needs_no_second_password() {
    let s = start("later");
    s.release_21();
    let run = s.pc.spawn(&["update", "--here"], 30);
    until(&s.pc, "countdown");
    s.pc.client(&["later"]);
    let st = until(&s.pc, "needs-restart");
    assert!(st["run"] == true && st["tonight"] == false, "{st}");
    assert!(s.pc.root().join("system-update").is_symlink());
    s.pc.client(&["tonight"]);
    let (worked, said) = finished(run);
    assert!(worked, "{said}");
    let st = s.pc.client(&["status"]).1;
    assert!(st["state"] == "needs-restart" && st["tonight"] == true, "{st}");
    assert!(read(s.pc.dir.join("systemctl")).contains("start rekindle-tonight.service"));
    assert_eq!((called(&s.pc, "pkexec "), restarts(&s.pc)), (1, 0));
}

#[test]
fn no_restart_by_itself_while_something_holds_it() {
    let s = start("held");
    s.release_21();
    write(
        s.pc.dir.join("inhibitors"),
        r#"[{"who":"Brave","what":"shutdown","why":"x","mode":"delay"},{"who":"Smelter","what":"shutdown:sleep","why":"Writing a stick","mode":"block"}]"#,
    );
    let run = s.pc.spawn(&["update", "--here"], 1);
    let st = until(&s.pc, "waiting-restart");
    assert_eq!(st["message"], "Smelter is keeping the computer on (Writing a stick).");
    assert!(read(s.pc.dir.join("notified")).contains("the restart waits"));
    write(s.pc.dir.join("locked"), "");
    std::fs::remove_file(s.pc.dir.join("inhibitors")).unwrap();
    for (file, why) in [("locked", "The screen is locked."), ("away", "Nobody seems to be at the computer.")] {
        write(s.pc.dir.join(file), "");
        for _ in 0..100 {
            if s.pc.client(&["status"]).1["message"] == why {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        assert_eq!(s.pc.client(&["status"]).1["message"], why);
        assert_eq!(restarts(&s.pc), 0);
        std::fs::remove_file(s.pc.dir.join(file)).unwrap();
        if file == "locked" {
            write(s.pc.dir.join("away"), "");
        }
    }
    let (worked, said) = finished(run);
    assert!(worked, "{said}");
    assert_eq!((restarts(&s.pc), called(&s.pc, "pkexec ")), (1, 1));
}

#[test]
fn closing_the_window_does_not_stop_it_and_opening_shows_where_it_is() {
    let s = start("window");
    s.release_21();
    s.pc.feed.slow.store(1500, Ordering::SeqCst);
    // As the page does it: the command returns, the run goes on by itself.
    let (worked, st) = s.pc.client(&["update"]);
    assert!(worked && st["run"] == true, "{st}");
    let (worked, st) = s.pc.client(&["status"]);
    assert!(worked && st["state"] == "updating" && st["percent"].as_u64().is_some(), "{st}");
    s.pc.client(&["update"]);
    for _ in 0..300 {
        if restarts(&s.pc) > 0 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    assert_eq!((restarts(&s.pc), called(&s.pc, "pkexec ")), (1, 1));
}

#[test]
fn logging_out_or_cancel_ends_it_during_the_download() {
    for (name, how) in [("logout", "loggedout"), ("dlcancel", "cancel")] {
        let s = start(name);
        s.release_21();
        s.pc.feed.slow.store(20_000, Ordering::SeqCst);
        let run = s.pc.spawn(&["update", "--here"], 1);
        for _ in 0..200 {
            if s.pc.client(&["status"]).1["message"].as_str().unwrap().starts_with("Downloading") {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        let began = std::time::Instant::now();
        if how == "cancel" {
            s.pc.client(&["cancel"]);
        } else {
            write(s.pc.dir.join(how), "");
        }
        let (worked, said) = finished(run);
        assert_eq!(worked, how == "cancel", "{said}");
        assert!(began.elapsed().as_secs() < 10);
        helper_gone(&s.pc);
        not_prepared(&s);
    }
}

#[test]
fn a_paused_download_goes_on_under_the_same_password() {
    let s = start("pause");
    s.release_21();
    s.pc.feed.slow.store(2000, Ordering::SeqCst);
    let run = s.pc.spawn(&["update", "--here"], 1);
    for _ in 0..200 {
        if s.pc.client(&["status"]).1["message"].as_str().unwrap().starts_with("Downloading") {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    s.pc.client(&["pause"]);
    until(&s.pc, "paused");
    s.pc.client(&["resume"]);
    let (worked, said) = finished(run);
    assert!(worked, "{said}");
    assert_eq!((restarts(&s.pc), called(&s.pc, "pkexec ")), (1, 1));
}

#[test]
fn the_question_about_no_way_back_needs_no_second_password() {
    let s = start("consent");
    s.release_21();
    write(s.pc.dir.join("nohome"), "");
    let run = s.pc.spawn(&["update", "--here"], 1);
    let st = until(&s.pc, "consent");
    assert!(st["message"].as_str().unwrap().contains("no way back"), "{st}");
    s.pc.client(&["without-undo"]);
    let (worked, said) = finished(run);
    assert!(worked, "{said}");
    assert_eq!((restarts(&s.pc), called(&s.pc, "pkexec ")), (1, 1));
}

#[test]
fn an_application_alone_needs_no_restart_and_no_countdown() {
    let s = start("clickapp");
    let new = [app(&s.pk, "etch", "1.0-2", &[])];
    s.pc.publish("2.1", &new, &["cinder", "hearth"], Some("2.0"));
    let (worked, said) = finished(s.pc.spawn(&["update", "--here"], 30));
    assert!(worked, "{said}");
    assert!(s.pc.installed().contains("etch 1.0-2"));
    assert_eq!((restarts(&s.pc), called(&s.pc, "pkexec ")), (0, 1));
    assert_eq!(s.pc.client(&["status"]).1["state"], "updated");
}

// A notification left on the screen answers for the update it spoke of only.

/// What the last countdown notification would answer for.
fn notified_update(pc: &Computer) -> String {
    let all = read(pc.dir.join("notified"));
    let line = all.lines().rfind(|l| l.starts_with("Restarting in")).unwrap();
    line.rsplit(' ').next().unwrap().to_string()
}

fn refused(pc: &Computer, update: &str) {
    let had = restarts(pc);
    for word in ["restart", "later"] {
        let (worked, st) = pc.client(&[word, "--for", update]);
        assert!(!worked && st["error"].as_str().unwrap().contains("no longer waiting"), "{st}");
    }
    assert_eq!(restarts(pc), had);
}

#[test]
fn an_old_notification_after_a_cancel_restarts_nothing() {
    let s = start("oldcancel");
    s.release_21();
    let run = s.pc.spawn(&["update", "--here"], 30);
    until(&s.pc, "countdown");
    let update = notified_update(&s.pc);
    s.pc.client(&["cancel"]);
    assert!(finished(run).0);
    assert!(read(s.pc.dir.join("calls")).contains("CloseNotification u 7"));
    refused(&s.pc, &update);
    assert!(!s.pc.client(&["restart"]).0);
    not_prepared(&s);
}

#[test]
fn an_old_notification_after_the_install_restarts_nothing() {
    let s = start("oldinstalled");
    s.release_21();
    let (ok, said) = finished(s.pc.spawn(&["update", "--here"], 1));
    assert!(ok, "{said}");
    let update = notified_update(&s.pc);
    assert!(read(s.pc.dir.join("calls")).contains("CloseNotification u 7"));
    assert!(s.pc.helper(&["boot-apply"], b"").status.success());
    refused(&s.pc, &update);
    assert!(!s.pc.client(&["restart"]).0);
    assert_eq!(restarts(&s.pc), 1);
}

#[test]
fn an_old_notification_does_not_answer_for_the_next_run() {
    let s = start("oldrun");
    s.release_21();
    let run = s.pc.spawn(&["update", "--here"], 30);
    until(&s.pc, "countdown");
    let old = notified_update(&s.pc);
    s.pc.client(&["cancel"]);
    assert!(finished(run).0);
    let run = s.pc.spawn(&["update", "--here"], 30);
    until(&s.pc, "countdown");
    let new = notified_update(&s.pc);
    assert_ne!(old, new);
    refused(&s.pc, &old);
    assert_eq!(s.pc.client(&["status"]).1["state"], "countdown");
    let closed = called(&s.pc, "busctl --user");
    let (worked, st) = s.pc.client(&["later", "--for", &new]);
    assert!(worked, "{st}");
    until(&s.pc, "needs-restart");
    // Put off, the notification goes too.
    assert_eq!(called(&s.pc, "busctl --user"), closed + 1);
    s.pc.client(&["restart", "--for", &new]);
    assert!(finished(run).0);
    assert_eq!(restarts(&s.pc), 1);
}

/// An X server with its ABI, what is built with it, and the input driver that
/// names the ABI it wants.
fn x_server(pk: &std::path::Path, version: &str, video: u32) -> Vec<PathBuf> {
    let input = video - 1;
    let provides = format!("provides = X-ABI-VIDEODRV_VERSION={video}.0");
    let (from, to) = (format!("conflict = X-ABI-XINPUT_VERSION<{input}"), format!("conflict = X-ABI-XINPUT_VERSION>={}", input + 1));
    let one = |name: &str, extra: &[&str]| {
        let path = format!("usr/share/{name}/version");
        package(pk, name, &format!("{version}-1"), &[(&path, version.as_bytes())], extra)
    };
    vec![
        one("xorg-server", &[&provides, "depend = xorg-server-common", "depend = xf86-input-libinput"]),
        one("xorg-server-common", &[]),
        one("xorg-server-xvfb", &["depend = xorg-server-common"]),
        one("xf86-input-libinput", &[&from, &to]),
    ]
}

fn nvidia_utils(pk: &std::path::Path, version: &str) -> PathBuf {
    package(pk, "nvidia-utils", &format!("{version}-1"), &[("usr/share/nvidia/version", version.as_bytes())], &[])
}

const X: [&str; 4] = ["xf86-input-libinput", "xorg-server", "xorg-server-common", "xorg-server-xvfb"];

/// A computer with driver 610 and X 21; Arch has X 26, driver 615 and a library.
fn x_moves_on(name: &str, card: bool, driver_held: bool, extra: &[PathBuf]) -> Start {
    let s = start(name);
    if card {
        nvidia_card(&s.pc);
    }
    if driver_held {
        let conf = s.pc.root().join("etc/pacman.conf");
        write(&conf, read(&conf).replace("IgnorePkg = heldpkg", "IgnorePkg = heldpkg nvidia-utils"));
    }
    s.pc.install(&[x_server(&s.pk, "21", 25), vec![nvidia_utils(&s.pk, "610")]].concat());
    let mut arch = [x_server(&s.pk, "26", 28), vec![nvidia_utils(&s.pk, "615")]].concat();
    arch.push(package(&s.pk, "libfoo", "1-2", &[("usr/lib/libfoo.so.1", b"12")], &[]));
    arch.extend_from_slice(extra);
    s.pc.arch(&arch);
    s
}

/// Checks, prepares and installs at the start-up.
fn through(s: &Start) -> String {
    s.prepared();
    let out = s.pc.helper(&["boot-apply"], b"");
    assert!(out.status.success(), "{}", text(&out));
    assert_eq!(s.pc.root_state()["phase"], "installed", "{}", text(&out));
    s.pc.installed()
}

fn has(installed: &str, names: &[&str], version: &str) {
    for n in names {
        assert!(installed.lines().any(|l| l == format!("{n} {version}-1")), "{n} {version}\n{installed}");
    }
}

#[test]
fn a_held_nvidia_driver_keeps_the_x_server_back() {
    let s = x_moves_on("x-held", true, true, &[]);
    let conf = read(s.pc.root().join("etc/pacman.conf"));
    let st = s.pc.client(&["check"]).1;
    assert_eq!(st["state"], "available", "{st}");
    let all = [&["nvidia-utils"][..], &X].concat();
    assert_eq!(st["held"], serde_json::json!(all), "{st}");
    assert_eq!(st["kept_back"], serde_json::json!(X), "{st}");
    assert!(st["held_why"].as_str().unwrap().contains("NVIDIA driver held"), "{st}");
    assert_eq!(st["system_waits"], "", "{st}");
    let got = through(&s);
    has(&got, &X, "21");
    has(&got, &["nvidia-utils"], "610");
    assert!(got.contains("libfoo 1-2"), "{got}");
    assert_eq!(s.pc.root_state()["held"], serde_json::json!(all));
    // Kept for that update only; the settings are the person's.
    assert_eq!(read(s.pc.root().join("etc/pacman.conf")), conf);
}

#[test]
fn a_new_nvidia_driver_takes_the_x_server_along() {
    let s = x_moves_on("x-along", true, false, &[]);
    let st = s.pc.client(&["check"]).1;
    assert_eq!(st["held"], serde_json::json!([]), "{st}");
    assert_eq!(st["held_why"], "", "{st}");
    let got = through(&s);
    has(&got, &X, "26");
    has(&got, &["nvidia-utils"], "615");
}

#[test]
fn without_an_nvidia_card_the_x_server_is_not_held() {
    let s = x_moves_on("x-nocard", false, true, &[]);
    let st = s.pc.client(&["check"]).1;
    assert_eq!(st["held"], serde_json::json!(["nvidia-utils"]), "{st}");
    let got = through(&s);
    has(&got, &X, "26");
    has(&got, &["nvidia-utils"], "610");
}

/// Something of Arch's that can't do without the new server, asked for by name
/// (pacman would fetch it over the hold) or by what it breaks.
#[test]
fn an_x_server_that_can_not_stay_makes_the_system_part_wait() {
    let needs_new = |s: &Start| package(&s.pk, "libfoo", "1-3", &[("usr/lib/libfoo.so.1", b"13")], &["depend = xorg-server-common>=26"]);
    let breaks_old = |s: &Start| package(&s.pk, "libfoo", "1-3", &[("usr/lib/libfoo.so.1", b"13")], &["conflict = xorg-server<26"]);
    for (name, newer) in [("x-needs", &needs_new as &dyn Fn(&Start) -> PathBuf), ("x-breaks", &breaks_old)] {
        let s = x_moves_on(name, true, true, &[]);
        let lib = newer(&s);
        s.pc.arch(&[lib]);
        let st = s.pc.client(&["check"]).1;
        assert_eq!(st["state"], "waiting", "{name}: {st}");
        assert!(st["message"].as_str().unwrap().contains("new X server"), "{name}: {st}");

        // Forge's part goes on alone.
        s.pc.publish("2.1", &[app(&s.pk, "etch", "1.0-2", &[])], &["cinder", "hearth"], Some("2.0"));
        let st = s.pc.client(&["check"]).1;
        assert_eq!(st["state"], "available", "{name}: {st}");
        assert_eq!(st["available"]["system_packages"], 0, "{name}: {st}");
        assert!(st["system_waits"].as_str().unwrap().contains("new X server"), "{name}: {st}");
        let (ok, st) = s.pc.client(&["download"]);
        assert!(ok, "{name}: {st}");
        let (ok, st) = s.pc.client(&["apply"]);
        assert!(ok, "{name}: {st}");
        let got = s.pc.installed();
        has(&got, &X, "21");
        assert!(got.contains("libfoo 1-1") && got.contains("etch 1.0-2"), "{name}: {got}");
    }
}

const PATCH: &str = "linux-7.3-dmem.patch";

fn forge_fixes(pk: &std::path::Path, version: &str, mark: &str) -> PathBuf {
    let conf = format!("PATCH[0]=\"{PATCH}\" # {mark}\n");
    let patch = format!("patch of {mark}\n");
    let at = |f: &str| format!("usr/share/forge/nvidia/{f}");
    let (c, p) = (at("nvidia-550.conf"), at(PATCH));
    package(pk, "forge-groups", version, &[(&c, conf.as_bytes()), (&p, patch.as_bytes())], &[])
}

/// A new kernel to be tried with the driver that is installed as source.
fn kernel_to_try(name: &str, coming: bool) -> Start {
    let s = start(name);
    nvidia_card(&s.pc);
    s.release_21();
    let headers = |v: &str| {
        let file = format!("usr/lib/modules/{v}/build/Makefile");
        package(&s.pk, "linux-headers", &format!("{v}-1"), &[(&file, b"make")], &[])
    };
    s.pc.install(&[headers("6.1"), forge_fixes(&s.pk, "1-1", "installed")]);
    let mut arch = vec![kernel(&s.pk, "6.2-1", false), headers("6.2")];
    if coming {
        arch.push(forge_fixes(&s.pk, "1-2", "incoming"));
    }
    s.pc.arch(&arch);
    write(s.pc.dir.join("dkms"), "nvidia/550, 6.1, x86_64: installed\n");
    write(s.pc.root().join("usr/src/nvidia-550/dkms.conf"), "PACKAGE_NAME=nvidia\n");
    s
}

#[test]
fn the_trial_builds_with_the_fixes_that_will_be_there() {
    for (name, coming, mark, other) in [("fix-new", true, "incoming", "installed"), ("fix-old", false, "installed", "incoming")] {
        let s = kernel_to_try(name, coming);
        s.prepared();
        let saw = read(s.pc.dir.join("dkms-saw"));
        assert!(saw.contains("PACKAGE_NAME=nvidia\n"), "{name}: {saw}");
        assert!(saw.contains(&format!("# {mark}")) && saw.contains(&format!("patch of {mark}")), "{name}: {saw}");
        assert!(!saw.contains(other), "{name}: {saw}");
        // Tried aside: nothing of the system's was written.
        assert_eq!(read(s.pc.root().join("usr/src/nvidia-550/dkms.conf")), "PACKAGE_NAME=nvidia\n");
        assert!(!s.pc.root().join("usr/src/nvidia-550/patches").exists());
        assert!(!s.pc.root().join("etc/dkms/nvidia-550.conf").exists());
    }
}

/// `forge-nvidia fixes`, as forge-groups' pacman hook runs it.
#[test]
fn forge_nvidia_puts_the_fixes_in_place_once() {
    let forge = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../packages/forge-groups");
    let pc = Computer::new("fixes");
    let (root, bin) = (pc.dir.join("target"), pc.dir.join("bin"));
    write(bin.join("arch-chroot"), format!(
        "#!/bin/sh\nshift\n# Updates' root part, as far as forge-nvidia asks it.\ncase \"$*\" in *'rekindle-root removes'*) [ -e {0}/leaving ]; exit ;; esac\nexec \"$@\"\n",
        pc.dir.display()
    ));
    write(bin.join("dkms"), format!("#!/bin/sh\necho \"$*\" >>{}/built\n[ ! -e {0}/fail ]\n", pc.dir.display()));
    ok(Command::new("chmod").arg("+x").arg(bin.join("arch-chroot")).arg(bin.join("dkms")));
    // 7.3 has headers and no module, 6.1 has its module, 6.0 has no headers.
    for (kernel, files) in [("7.3", &["build/Makefile"][..]), ("6.1", &["build/Makefile", "updates/nvidia.ko.zst"]), ("6.0", &[])] {
        let dir = root.join("usr/lib/modules").join(kernel);
        write(dir.join("pkgbase"), format!("linux{kernel}\n"));
        files.iter().for_each(|f| write(dir.join(f), "x"));
    }
    let run = || {
        let _ = std::fs::remove_file(pc.dir.join("built"));
        ok(Command::new("/usr/bin/bash")
            .arg(forge.join("forge-nvidia"))
            .args(["fixes", "--root"])
            .arg(&root)
            .env("PATH", format!("{}:/usr/bin", bin.display()))
            .env("FORGE_NVIDIA_FIXES", forge.join("nvidia")))
    };
    let conf = root.join("etc/dkms/nvidia-610.57.04.conf");
    let patch = root.join("usr/src/nvidia-610.57.04/patches").join(PATCH);

    // The driver is not there: nothing at all.
    assert_eq!(run(), "");
    assert!(!conf.exists() && !patch.exists());

    write(root.join("usr/src/nvidia-610.57.04/dkms.conf"), "x");
    let said = run();
    assert_eq!(bytes(&patch), bytes(forge.join("nvidia").join(PATCH)));
    assert!(conf.exists());
    assert_eq!(read(pc.dir.join("built")), "install nvidia/610.57.04 -k 7.3\n");
    // The line by which Updates knows which kernel a failure is about.
    assert!(said.contains("==> dkms install nvidia/610.57.04 -k 7.3\n"), "{said}");

    let changed = |p: &PathBuf| std::fs::metadata(p).unwrap().modified().unwrap();
    let before = (changed(&conf), changed(&patch));
    assert_eq!(run(), "");
    assert_eq!((changed(&conf), changed(&patch)), before);
    assert!(!pc.dir.join("built").exists());

    // Zen, about to be removed, is not worth minutes at the restart screen.
    write(root.join("usr/lib/modules/7.3/pkgbase"), "linux-zen\n");
    write(pc.dir.join("leaving"), "");
    std::fs::remove_file(&conf).unwrap();
    run();
    assert!(!pc.dir.join("built").exists());

    std::fs::remove_file(pc.dir.join("leaving")).unwrap();

    // A build that fails is said, and the command still succeeds.
    std::fs::remove_file(&conf).unwrap();
    write(pc.dir.join("fail"), "");
    assert!(run().contains("exited 1"));
}

// --- the clean-up that was chosen ---------------------------------------------

const WANTS: &str =
    r#"{"newest_kernel": true, "remove": ["linux-zen", "linux-zen-headers", "ollama-cuda", "cuda", "cccl"]}"#;
const LTS_GRUB: &str = "GRUB_DEFAULT=0\nGRUB_TOP_LEVEL=\"/boot/vmlinuz-linux-lts\"\n";
const LTS_MENU: &str = "linux /vmlinuz-linux-lts root=x\nlinux /vmlinuz-linux-zen root=x\nlinux /vmlinuz-linux root=x\nsource $prefix/custom.cfg\n";

impl Computer {
    fn pacman_here(&self, args: &[&str]) {
        let root = self.root();
        ok(Command::new("/usr/bin/pacman")
            .args(["--disable-sandbox", "--noconfirm", "--root"])
            .arg(&root)
            .arg("--dbpath").arg(root.join("var/lib/pacman"))
            .arg("--config").arg(root.join("etc/pacman.conf"))
            .arg("--logfile").arg(root.join("var/log/pacman.log"))
            .args(args));
    }

    fn request(&self) -> PathBuf {
        self.root().join("home/me/.config/rekindle/choices.json")
    }

    fn default_grub(&self) -> String {
        read(self.root().join("etc/default/grub"))
    }

    fn first_kernel(&self) -> String {
        let menu = self.boot_file("grub/grub.cfg");
        menu.lines().find_map(|l| l.strip_prefix("linux /")?.split(' ').next()).unwrap_or("").to_string()
    }

    fn cleanup(&self) -> serde_json::Value {
        serde_json::from_str(&read(self.root().join("var/lib/rekindle/cleanup.json"))).unwrap_or_default()
    }

    /// The state an older Rekindle leaves after installing an update.
    fn updated_by_the_old_engine(&self) {
        write(self.root().join("var/lib/rekindle/state.json"), r#"{"phase":"installed","version":"2.0.2","undo":false}"#);
    }

    fn hook(&self) -> String {
        let out = self.helper(&["kernel-default"], b"");
        assert!(out.status.success(), "{}", text(&out));
        text(&out)
    }

    /// The next start, with somebody logging in.
    fn next_start(&self) -> String {
        write(self.dir.join("session"), "");
        let out = self.helper(&["watch"], b"");
        assert!(out.status.success(), "{}", text(&out));
        text(&out)
    }
}

const GONE: [&str; 5] = ["linux-zen", "linux-zen-headers", "ollama-cuda", "cuda", "cccl"];

fn there(installed: &str, name: &str) -> bool {
    installed.lines().any(|l| l.split(' ').next() == Some(name))
}

/// The laptop as it is: LTS running and default, the newest and Zen beside it,
/// Ollama on CUDA.
fn laptop(name: &str) -> Start {
    let pc = Computer::new(name);
    let pk = pc.dir.join("pkgs");
    let base = vec![app(&pk, "etch", "1.0-1", &[]), app(&pk, "cinder", "1.0-1", &[]), app(&pk, "hearth", "1.0-1", &[])];
    let one = |name: &str, extra: &[&str]| {
        let path = format!("usr/share/{name}/x");
        package(&pk, name, "1-1", &[(&path, name.as_bytes())], extra)
    };
    let kernels = [("linux-lts", "6.1-lts"), ("linux", "6.2"), ("linux-zen", "6.2-zen")]
        .map(|(n, release)| kernel_called(&pk, n, release, "6-1", false));
    let programs = vec![
        one("ollama", &[]),
        one("opencl-nvidia", &[]),
        one("cccl", &[]),
        one("cuda", &["depend = cccl", "depend = opencl-nvidia"]),
        one("ollama-cuda", &["depend = ollama", "depend = cuda"]),
        one("linux-zen-headers", &[]),
    ];
    let mut arch = programs.clone();
    arch.extend(kernels.clone());
    arch.push(one("ollama-vulkan", &["depend = ollama"]));
    pc.arch(&arch);
    pc.install(&[base.clone(), programs, kernels.to_vec()].concat());
    pc.pacman_here(&["-D", "--asdeps", "ollama", "opencl-nvidia", "cuda", "cccl"]);
    pc.pacman_here(&["-Sy"]);
    for base in ["linux-lts", "linux", "linux-zen"] {
        write(pc.dir.join(format!("boot/vmlinuz-{base}")), "k");
        write(pc.dir.join(format!("boot/initramfs-{base}.img")), "i");
    }
    let _ = std::fs::remove_file(pc.dir.join("boot/initramfs-linux-linux.img"));
    write(pc.dir.join("uname"), "6.1-lts\n");
    write(pc.dir.join("boot/grub/grub.cfg"), LTS_MENU);
    write(pc.root().join("etc/default/grub"), LTS_GRUB);
    write(pc.root().join("etc/passwd"), "root:x:0:0::/root:/bin/sh\nme:x:0:0::/home/me:/bin/sh\n");
    write(pc.root().join("etc/group"), "wheel:x:998:me\n");
    write(pc.root().join("var/cache/pacman/pkg/cuda-13-1-x86_64.pkg.tar.zst"), "old");
    write(pc.root().join("var/cache/pacman/pkg/cuda-13-1-x86_64.pkg.tar.zst.sig"), "old");
    pc.publish("2.0", &base, &[], None);
    Start { pc, pk }
}

fn untouched(pc: &Computer) {
    assert_eq!(pc.default_grub(), LTS_GRUB);
    assert_eq!(pc.boot_file("grub/grub.cfg"), LTS_MENU);
    let got = pc.installed();
    assert!(GONE.iter().all(|n| there(&got, n)) && !there(&got, "ollama-vulkan"), "{got}");
}

/// An older Rekindle installed the update: only the new hook and the new watch
/// run.
#[test]
fn the_clean_up_needs_only_the_hook_and_the_next_start() {
    let s = laptop("clean-old");
    write(s.pc.request(), WANTS);
    s.pc.updated_by_the_old_engine();
    write(s.pc.dir.join("boot/grub/custom.cfg"), "# >>> rekindle\nmine\n# <<< rekindle\n");
    write(s.pc.dir.join("boot/grub/grubenv"), "rekindle=new\n");

    s.pc.hook();
    assert_eq!(s.pc.first_kernel(), "vmlinuz-linux");
    assert!(s.pc.boot_file("grub/grub.cfg").contains("/vmlinuz-linux-lts "));
    assert_eq!(s.pc.default_grub(), "GRUB_DEFAULT=0\nGRUB_TOP_LEVEL=\"/boot/vmlinuz-linux\"\n");
    assert_eq!(s.pc.boot_file("grub/custom.cfg"), "# >>> rekindle\nmine\n# <<< rekindle\n");
    assert_eq!(s.pc.grubenv(), "rekindle=new\n");
    assert!(!s.pc.dir.join("boot/grub/grub.cfg.rekindle").exists());
    // Twice changes nothing.
    let menus = called(&s.pc, "grub-mkconfig");
    s.pc.hook();
    assert_eq!(called(&s.pc, "grub-mkconfig"), menus);
    // Nothing is removed before the new system is good.
    assert!(GONE.iter().all(|n| there(&s.pc.installed(), n)));

    s.pc.next_start();
    assert_eq!(s.pc.root_state()["phase"], "good");
    let got = s.pc.installed();
    assert!(GONE.iter().all(|n| !there(&got, n)), "{got}");
    assert!(["ollama", "opencl-nvidia", "ollama-vulkan", "linux", "linux-lts"].iter().all(|n| there(&got, n)), "{got}");
    assert!(!s.pc.boot_file("grub/grub.cfg").contains("zen"));
    assert_eq!(s.pc.first_kernel(), "vmlinuz-linux");
    assert!(!s.pc.root().join("var/cache/pacman/pkg/cuda-13-1-x86_64.pkg.tar.zst").exists());
    assert!(!s.pc.root().join("var/cache/pacman/pkg/cuda-13-1-x86_64.pkg.tar.zst.sig").exists());
    assert!(read(s.pc.dir.join("systemctl")).contains("try-restart ollama"));
    let st = s.pc.client(&["status"]).1;
    assert_eq!(st["cleanup"]["waiting"], "", "{st}");
    assert!(st["cleanup"]["done"].as_str().unwrap().contains("newest kernel"), "{st}");
    assert!(st["cleanup"]["done"].as_str().unwrap().contains("ollama-cuda"), "{st}");

    // Root has its copy: the home is not asked again, and nothing is redone.
    write(s.pc.request(), r#"{"remove": ["cuda"]}"#);
    write(s.pc.root().join("etc/default/grub"), LTS_GRUB);
    let removals = called(&s.pc, "pacman");
    s.pc.next_start();
    assert_eq!(called(&s.pc, "pacman"), removals);
    assert_eq!(s.pc.default_grub(), LTS_GRUB);
}

#[test]
fn without_a_choices_file_nothing_changes() {
    let s = laptop("clean-none");
    s.pc.updated_by_the_old_engine();
    s.pc.hook();
    s.pc.next_start();
    untouched(&s.pc);
    assert_eq!(called(&s.pc, "grub-mkconfig") + called(&s.pc, "mkinitcpio"), 0);
    // Root's copy says "nothing", so that no home is asked later.
    assert_eq!(s.pc.root_choices(), Some(serde_json::json!({"newest_kernel": false, "remove": []})));
    assert_eq!(s.pc.client(&["status"]).1["cleanup"], serde_json::json!({"done": "", "waiting": ""}));
}

#[test]
fn a_request_that_cannot_be_trusted_is_not_taken() {
    use std::os::unix::fs::{PermissionsExt, symlink};
    let write_elsewhere = |pc: &Computer| {
        write(pc.dir.join("elsewhere/rekindle/choices.json"), WANTS);
        pc.dir.join("elsewhere")
    };
    type Case<'a> = (&'a str, &'a str, &'a dyn Fn(&Computer));
    let cases: [Case; 9] = [
        ("linked-file", "a link", &|pc| {
            let from = write_elsewhere(pc).join("rekindle/choices.json");
            std::fs::create_dir_all(pc.request().parent().unwrap()).unwrap();
            symlink(from, pc.request()).unwrap();
        }),
        ("linked-folder", "a link", &|pc| {
            let from = write_elsewhere(pc);
            std::fs::create_dir_all(pc.root().join("home/me")).unwrap();
            symlink(from, pc.root().join("home/me/.config")).unwrap();
        }),
        ("foreign", "own", &|pc| {
            write(pc.request(), WANTS);
            write(pc.root().join("etc/passwd"), "me:x:1000:1000::/home/me:/bin/sh\n");
        }),
        ("writable", "others may write", &|pc| {
            write(pc.request(), WANTS);
            std::fs::set_permissions(pc.request(), std::fs::Permissions::from_mode(0o666)).unwrap();
        }),
        ("outside", "not something a clean-up may remove", &|pc| {
            write(pc.request(), r#"{"newest_kernel": true, "remove": ["cuda", "linux-lts"]}"#)
        }),
        ("unknown", "unknown field", &|pc| write(pc.request(), r#"{"newest_kernel": true, "run": "rm"}"#)),
        ("large", "too large", &|pc| write(pc.request(), format!("{WANTS}{}", " ".repeat(5000)))),
        ("pipe", "not a file", &|pc| {
            std::fs::create_dir_all(pc.request().parent().unwrap()).unwrap();
            ok(Command::new("/usr/bin/mkfifo").arg(pc.request()));
        }),
        ("not-admin", "", &|pc| {
            write(pc.request(), WANTS);
            write(pc.root().join("etc/group"), "wheel:x:998:someone\n");
        }),
    ];
    for (name, why, set_up) in cases {
        let s = laptop(&format!("clean-{name}"));
        set_up(&s.pc);
        s.pc.updated_by_the_old_engine();
        let said = s.pc.hook();
        assert!(said.contains(why), "{name}: {said}");
        s.pc.next_start();
        untouched(&s.pc);
        assert_eq!(s.pc.root_choices(), Some(serde_json::json!({"newest_kernel": false, "remove": []})), "{name}");

    }
}

#[test]
fn without_a_driver_for_the_newest_kernel_lts_stays() {
    let card = |s: &Start, driver: Option<&str>| {
        let at = s.pc.root().join("sys/bus/pci/devices/0000:01:00.0");
        write(at.join("vendor"), "0x10de\n");
        write(at.join("class"), "0x030000\n");
        if let Some(d) = driver {
            std::os::unix::fs::symlink(format!("../../../bus/pci/drivers/{d}"), at.join("driver")).unwrap();
        }
    };
    // Bound to NVIDIA's driver; and on none, in a kernel that has no module.
    for (name, driver) in [("clean-bound", Some("nvidia")), ("clean-unbound", None)] {
        let s = laptop(name);
        card(&s, driver);
        s.pc.install(&[package(&s.pk, "nvidia-utils", "1-1", &[("usr/share/n", b"1")], &[])]);
        write(s.pc.request(), r#"{"newest_kernel": true}"#);
        let said = s.pc.hook();
        assert!(said.contains("no NVIDIA driver for 6.2"), "{name}: {said}");
        untouched(&s.pc);
        let st = s.pc.client(&["status"]).1;
        assert!(st["cleanup"]["waiting"].as_str().unwrap().contains("no NVIDIA driver"), "{st}");
        // Built later: taken up at the next start.
        write(s.pc.root().join("usr/lib/modules/6.2/updates/dkms/nvidia.ko.zst"), "m");
        s.pc.updated_by_the_old_engine();
        s.pc.next_start();
        assert_eq!(s.pc.first_kernel(), "vmlinuz-linux", "{name}");
    }
    // nouveau's card needs nothing of NVIDIA's.
    let s = laptop("clean-nouveau");
    card(&s, Some("nouveau"));
    s.pc.install(&[package(&s.pk, "nvidia-utils", "1-1", &[("usr/share/n", b"1")], &[])]);
    write(s.pc.request(), r#"{"newest_kernel": true}"#);
    s.pc.hook();
    assert_eq!(s.pc.first_kernel(), "vmlinuz-linux");
}

#[test]
fn a_start_menu_that_is_not_right_is_not_taken() {
    let lts_gone = "linux /vmlinuz-linux root=x\nsource $prefix/custom.cfg\n";
    let no_way_back = "linux /vmlinuz-linux root=x\nlinux /vmlinuz-linux-lts root=x\n";
    for (name, file, says, why) in [
        ("first", "mkconfig-says", LTS_MENU, "would start vmlinuz-linux-lts"),
        ("spare", "mkconfig-says", lts_gone, "LTS spare"),
        ("back", "mkconfig-says", no_way_back, "way back"),
        ("empty", "mkconfig-says", "", "empty"),
        ("broken", "mkconfig-fail", "", "could not be made"),
        ("initramfs", "mkinitcpio-fail", "", "start-up image"),
        ("image", "", "", "initramfs-linux.img is missing"),
    ] {
        let s = laptop(&format!("menu-{name}"));
        write(s.pc.request(), r#"{"newest_kernel": true}"#);
        if file.is_empty() {
            write(s.pc.dir.join("boot/initramfs-linux.img"), "");
        } else {
            write(s.pc.dir.join(file), says);
        }
        let said = s.pc.hook();
        assert!(said.contains(why), "{name}: {said}");
        untouched(&s.pc);
        assert!(!s.pc.dir.join("boot/grub/grub.cfg.rekindle").exists(), "{name}");
        // An older Rekindle reads these as its own failure.
        assert!(!said.contains("==> ERROR"), "{said}");
    }
}

#[test]
fn a_clean_up_without_a_network_is_tried_again() {
    let s = laptop("clean-offline");
    write(s.pc.request(), WANTS);
    s.pc.updated_by_the_old_engine();
    let away = s.pc.dir.join("arch-away");
    std::fs::rename(s.pc.dir.join("arch"), &away).unwrap();
    s.pc.hook();
    s.pc.next_start();
    assert_eq!(s.pc.root_state()["phase"], "good");
    let got = s.pc.installed();
    assert!(GONE.iter().all(|n| there(&got, n)), "{got}");
    assert!(s.pc.cleanup()["packages_why"].as_str().unwrap().contains("downloaded"), "{}", s.pc.cleanup());

    std::fs::rename(&away, s.pc.dir.join("arch")).unwrap();
    // Another program is busy with pacman.
    write(s.pc.root().join("var/lib/pacman/db.lck"), "");
    s.pc.next_start();
    assert!(GONE.iter().all(|n| there(&s.pc.installed(), n)));
    std::fs::remove_file(s.pc.root().join("var/lib/pacman/db.lck")).unwrap();
    s.pc.next_start();
    let got = s.pc.installed();
    assert!(GONE.iter().all(|n| !there(&got, n)) && there(&got, "ollama-vulkan"), "{got}");
    assert_eq!(s.pc.cleanup()["packages_why"], "");
    assert_eq!(s.pc.root_state()["phase"], "good");
}

#[test]
fn a_kernel_in_use_and_what_others_need_stay() {
    let s = laptop("clean-zen");
    write(s.pc.request(), WANTS);
    write(s.pc.dir.join("uname"), "6.2-zen\n");
    s.pc.updated_by_the_old_engine();
    s.pc.next_start();
    let got = s.pc.installed();
    assert!(there(&got, "linux-zen") && !there(&got, "cuda"), "{got}");
    assert!(!s.pc.helper(&["removes", "linux-zen"], b"").status.success());
    assert!(s.pc.cleanup()["packages_why"].as_str().unwrap().contains("Zen"), "{}", s.pc.cleanup());

    let s = laptop("clean-needed");
    write(s.pc.request(), WANTS);
    s.pc.install(&[package(&s.pk, "renderer", "1-1", &[("usr/share/r", b"1")], &["depend = cuda"])]);
    s.pc.updated_by_the_old_engine();
    s.pc.next_start();
    let got = s.pc.installed();
    assert!(["cuda", "ollama-cuda", "linux-zen"].iter().all(|n| there(&got, n)), "{got}");
    assert!(s.pc.cleanup()["packages_why"].as_str().unwrap().contains("still need"), "{}", s.pc.cleanup());
    assert!(s.pc.helper(&["removes", "linux-zen"], b"").status.success());
}

/// The new Rekindle installs it, the hook runs inside pacman while the run
/// holds its lock; going back, by choice or by itself, restores the old default.
#[test]
fn going_back_brings_the_old_default_back() {
    for by_choice in [true, false] {
        let s = laptop(if by_choice { "clean-back" } else { "clean-auto" });
        write(s.pc.request(), WANTS);
        write(s.pc.dir.join("hook"), "");
        s.release_21();
        s.prepared();
        let out = s.pc.helper(&["boot-apply"], b"");
        assert!(out.status.success(), "{}", text(&out));
        assert_eq!(s.pc.root_state()["phase"], "installed", "{}", text(&out));
        assert_eq!(s.pc.first_kernel(), "vmlinuz-linux", "{}", read(s.pc.dir.join("hook-said")));
        assert!(s.pc.default_grub().contains("GRUB_TOP_LEVEL=\"/boot/vmlinuz-linux\""));
        assert!(s.pc.grubenv().contains("rekindle=new"));
        assert!(s.pc.boot_file("grub/custom.cfg").contains("--id rekindle-before"));
        if by_choice {
            s.pc.next_start();
            assert!(!there(&s.pc.installed(), "linux-zen"));
            let (ok, st) = s.pc.client(&["back"]);
            assert!(ok, "{st}");
        } else {
            for _ in 0..3 {
                assert!(s.pc.helper(&["watch"], b"").status.success());
            }
        }
        assert_eq!(s.pc.root_state()["phase"], "went-back");
        untouched(&s.pc);
        // And it stays so: the next update does not switch the kernel again,
        // while what was chosen to go still goes.
        assert!(s.pc.cleanup()["kernel_why"].as_str().unwrap().contains("went back"), "{}", s.pc.cleanup());
        assert!(s.pc.helper(&["kernel-default"], b"").status.success());
        untouched(&s.pc);
        let kept: serde_json::Value = serde_json::from_str(&read(s.pc.root().join("var/lib/rekindle/choices.json"))).unwrap();
        assert_eq!(kept["newest_kernel"], false);
        assert_eq!(kept["remove"].as_array().unwrap().len(), 5, "{kept}");
    }
}

#[test]
fn the_kernel_hook_runs_after_drivers_and_images() {
    let data = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("data");
    let hook = read(data.join("95-rekindle-kernel.hook"));
    assert!(hook.contains("rekindle-root kernel-default") && hook.contains("PostTransaction"), "{hook}");
    for earlier in ["69-forge-nvidia.hook", "70-dkms-install.hook", "70-dkms-upgrade.hook", "90-mkinitcpio-install.hook"] {
        assert!(earlier < "95-rekindle-kernel.hook");
    }
}

// --- how far it is ------------------------------------------------------------

/// A computer with an NVIDIA driver built by dkms, and a new kernel coming.
fn with_a_driver(name: &str) -> Start {
    let s = start(name);
    nvidia_card(&s.pc);
    s.release_21();
    let headers = package(&s.pk, "linux-headers", "6.1-1", &[("usr/lib/modules/6.1/build/Makefile", b"old")], &[]);
    s.pc.install(&[headers]);
    s.pc.arch(&[
        kernel(&s.pk, "6.2-1", false),
        package(&s.pk, "linux-headers", "6.2-1", &[("usr/lib/modules/6.2/build/Makefile", b"new")], &[]),
    ]);
    write(s.pc.dir.join("dkms"), "nvidia/550, 6.1, x86_64: installed\n");
    write(s.pc.root().join("usr/src/nvidia-550/dkms.conf"), "x");
    std::fs::create_dir_all(s.pc.root().join("var/lib/dkms/nvidia")).unwrap();
    // What the last successful build of it compiled.
    write(s.pc.root().join("var/lib/rekindle/builds.json"), r#"{"nvidia":120}"#);
    s
}

#[test]
fn a_driver_build_moves_the_number_while_it_runs() {
    let s = with_a_driver("trial-slow");
    write(s.pc.dir.join("dkms-slow"), "");
    let run = s.pc.spawn(&["update", "--here"], 30);
    let mut seen: Vec<(u64, String)> = vec![];
    let mut st = serde_json::Value::Null;
    for _ in 0..600 {
        st = s.pc.client(&["status"]).1;
        if st["state"] == "countdown" {
            break;
        }
        if let (Some(p), Some(m)) = (st["percent"].as_u64(), st["message"].as_str()) {
            seen.push((p, m.to_string()));
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    assert_eq!(st["state"], "countdown", "{seen:?}");
    assert!(seen.windows(2).all(|w| w[0].0 <= w[1].0), "went back: {seen:?}");
    let trying: std::collections::BTreeSet<u64> =
        seen.iter().filter(|(_, m)| m == "Trying the graphics driver with the new kernel").map(|(p, _)| *p).collect();
    assert!(trying.len() >= 3, "no movement during the build: {seen:?}");
    // Ready: the steps of the restart are still to come.
    assert!(st["percent"] == 55 && st["step"] == 4 && st["steps"] == 8 && st["elapsed"].as_u64().is_some(), "{st}");
    // What it took is kept for the next time.
    let builds: serde_json::Value = serde_json::from_str(&read(s.pc.root().join("var/lib/rekindle/builds.json"))).unwrap();
    assert_eq!(builds["nvidia"], 100, "{builds}");
    s.pc.client(&["cancel"]);
    finished(run);
}

#[test]
fn the_restart_screen_goes_on_from_there_through_the_driver_build() {
    let s = with_a_driver("boot-slow");
    s.prepared();
    write(s.pc.dir.join("boot-build"), "");
    write(s.pc.dir.join("dkms-after"), "nvidia/550, 6.1, x86_64: installed\nnvidia/550, 6.2, x86_64: installed\n");
    write(s.pc.dir.join("hook-says"), ":: Running pre-transaction hooks...\n(1/2) Removing linux initcpios...\n(2/2) Remove upgraded DKMS modules\n(1/2) upgrading hearth\n(2/2) upgrading linux\n(1/2) Install DKMS modules\n");
    let out = s.pc.helper(&["boot-apply"], b"");
    assert!(out.status.success(), "{}", text(&out));
    let calls = read(s.pc.dir.join("calls"));
    let numbers: Vec<u32> =
        calls.lines().filter_map(|l| l.strip_prefix("plymouth system-update --progress=")?.parse().ok()).collect();
    assert_eq!(numbers.first(), Some(&55), "{numbers:?}");
    assert_eq!(numbers.last(), Some(&100), "{numbers:?}");
    assert!(numbers.windows(2).all(|w| w[0] <= w[1]) && numbers.iter().filter(|n| **n == 100).count() == 1, "{numbers:?}");
    let building = "Building the graphics driver for the new kernel";
    let during: std::collections::BTreeSet<&str> = calls.lines().filter(|l| l.contains(building)).collect();
    assert!(during.len() >= 3, "the screen stood still during the build: {calls}");
    // What pacman takes away beforehand is not the step it is named like.
    assert!(!calls.lines().any(|l| l.contains("start-up images")) && numbers[1] < 75, "{numbers:?}");
    let builds: serde_json::Value = serde_json::from_str(&read(s.pc.root().join("var/lib/rekindle/builds.json"))).unwrap();
    assert_eq!(builds["nvidia"], 100, "{builds}");
}

#[test]
fn progress_that_cannot_be_kept_or_shown_does_not_stop_the_update() {
    let s = with_a_driver("boot-deaf");
    s.prepared();
    write(s.pc.dir.join("boot-build"), "");
    write(s.pc.dir.join("dkms-after"), "nvidia/550, 6.1, x86_64: installed\nnvidia/550, 6.2, x86_64: installed\n");
    // No plymouth, and nowhere to write what the build took.
    std::fs::remove_file(s.pc.root().join("usr/bin/plymouth")).unwrap();
    let kept = s.pc.root().join("var/lib/rekindle/builds.json");
    std::fs::remove_file(&kept).unwrap();
    std::fs::create_dir_all(kept.join("in-the-way")).unwrap();
    let out = s.pc.helper(&["boot-apply"], b"");
    assert!(out.status.success(), "{}", text(&out));
    assert_eq!(s.pc.root_state()["phase"], "installed", "{}", text(&out));
}

#[test]
fn the_restart_screen_learns_to_show_it_unless_it_was_changed() {
    let s = start("theme");
    let data = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("data");
    let new = read(data.join("forge-os.script"));
    // One source: what the setup installs is what an update puts there.
    let setup = data.join("../../../profile/airootfs/usr/share/plymouth/themes/forge-os/forge-os.script");
    assert_eq!(read(setup), new);
    assert!(new.contains("SetSystemUpdateFunction") && new.contains("SetDisplayMessageFunction"));
    let at = s.pc.root().join("usr/share/plymouth/themes/forge-os/forge-os.script");
    let screen = || assert!(s.pc.helper(&["screen"], b"").status.success());
    screen();
    assert!(!at.exists(), "a computer without the theme got one");
    write(&at, "my own\n");
    screen();
    assert_eq!(read(&at), "my own\n");
    assert_eq!(called(&s.pc, "mkinitcpio -P"), 0);
    write(&at, read(data.join("../tests/common/forge-os.script.2026-10")));
    screen();
    assert_eq!(read(&at), new);
    // The images that hold the screen are made again, only when it changed: a
    // file under usr/lib/initcpio would have pacman do it at every upgrade.
    assert_eq!(called(&s.pc, "mkinitcpio -P"), 1);
    screen();
    assert_eq!(called(&s.pc, "mkinitcpio -P"), 1);
    let build = read(data.join("../PKGBUILD"));
    assert!(!build.contains("usr/lib/initcpio") && build.contains("80-rekindle-screen.hook"));
    assert!(read(data.join("80-rekindle-screen.hook")).contains("rekindle-root screen"));
}

// What is coming, and Arch's weekly rhythm.

fn size(path: &std::path::Path) -> u64 {
    path.metadata().unwrap().len()
}

fn libfoo(pk: &std::path::Path, version: &str) -> PathBuf {
    package(pk, "libfoo", version, &[("usr/lib/libfoo.so.1", version.as_bytes())], &[])
}

fn downloads(pc: &Computer) -> Vec<String> {
    let mut all: Vec<String> = std::fs::read_dir(pc.home().join("cache/rekindle/seed"))
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    all.sort();
    all
}

fn told(pc: &Computer) -> usize {
    std::fs::read_to_string(pc.dir.join("notified")).map_or(0, |n| n.lines().count())
}

#[test]
fn the_offer_says_both_parts_and_leaves_out_what_is_cached() {
    let s = start("sizes");
    let release = s.release_21();
    let (new_kernel, new_lib) = (kernel(&s.pk, "6.2-1", false), libfoo(&s.pk, "2-1"));
    s.pc.arch(&[new_kernel.clone(), new_lib.clone()]);
    let forge: u64 = std::fs::read_dir(&release)
        .unwrap()
        .flatten()
        .filter(|e| {
            let n = e.file_name().to_string_lossy().into_owned();
            n.starts_with("hearth-1.0-2") || n.starts_with("etch-1.0-2")
        })
        .map(|e| e.metadata().unwrap().len())
        .sum();
    let (_, st) = s.pc.client(&["check"]);
    let a = &st["available"];
    let system = size(&new_kernel) + size(&new_lib);
    assert_eq!(a["forge_bytes"].as_u64(), Some(forge), "{a}");
    assert_eq!(a["system_bytes"].as_u64(), Some(system), "{a}");
    assert_eq!(a["download_bytes"].as_u64(), Some(forge + system), "{a}");
    assert_eq!((a["forge_packages"].as_array().unwrap().len(), a["system_packages"].as_u64()), (2, Some(2)));
    let largest = a["largest"].as_array().unwrap();
    assert_eq!(largest.len(), 2, "{a}");
    assert!(largest[0]["bytes"].as_u64() >= largest[1]["bytes"].as_u64(), "{a}");
    assert!(largest.iter().all(|i| i["here"] == false), "{a}");

    // One is in the system's cache already.
    let name = new_kernel.file_name().unwrap();
    std::fs::copy(&new_kernel, s.pc.root().join("var/cache/pacman/pkg").join(name)).unwrap();
    let (_, st) = s.pc.client(&["check"]);
    let a = &st["available"];
    assert_eq!(a["system_bytes"].as_u64(), Some(size(&new_lib)), "{a}");
    let cached = a["largest"].as_array().unwrap().iter().find(|i| i["name"] == "linux").unwrap();
    assert_eq!((&cached["here"], cached["bytes"].as_u64()), (&true.into(), Some(size(&new_kernel))), "{a}");

    s.ready();
    let (_, st) = s.pc.client(&["check"]);
    let a = &st["available"];
    assert_eq!((a["download_bytes"].as_u64(), st["state"].as_str()), (Some(0), Some("ready")), "{st}");
}

#[test]
fn arch_alone_is_downloaded_and_told_once_a_week() {
    let s = start("weekly");
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false), libfoo(&s.pk, "2-1")]);
    let st = s.pc.client_later(0, &["check", "--scheduled"]);
    assert_eq!((st["state"].as_str(), told(&s.pc)), (Some("ready"), 1), "{st}");
    let first = downloads(&s.pc);
    assert_eq!(first.len(), 2, "{first:?}");

    // Arch builds the kernel again: looked at, not fetched again, not told.
    s.pc.arch(&[kernel(&s.pk, "6.2-2", false)]);
    for day in [1, 3, 6] {
        let st = s.pc.client_later(day, &["check", "--scheduled"]);
        assert_eq!((st["state"].as_str(), told(&s.pc)), (Some("available"), 1), "{day}: {st}");
        assert_eq!(downloads(&s.pc), first, "{day}");
    }
    // "Look now" says what there is at any time.
    let st = s.pc.client_later(6, &["check"]);
    assert!(st["available"]["download_bytes"].as_u64() > Some(0), "{st}");

    // Update pressed: only the difference is fetched.
    let unchanged = s.pc.home().join("cache/rekindle/seed").join(first.iter().find(|n| n.starts_with("libfoo")).unwrap());
    let before = std::os::unix::fs::MetadataExt::ino(&unchanged.metadata().unwrap());
    let st = s.pc.client_later(8, &["check", "--scheduled"]);
    assert_eq!((st["state"].as_str(), told(&s.pc)), (Some("ready"), 2), "{st}");
    assert_eq!(std::os::unix::fs::MetadataExt::ino(&unchanged.metadata().unwrap()), before);
    let now = downloads(&s.pc);
    assert!(now.len() == 2 && now.iter().any(|n| n.starts_with("linux-6.2-2-")), "{now:?}");
}

#[test]
fn a_forge_release_and_an_urgent_fix_do_not_wait_for_the_week() {
    let s = start("news");
    s.pc.arch(&[libfoo(&s.pk, "2-1")]);
    s.pc.client_later(0, &["check", "--scheduled"]);
    assert_eq!(told(&s.pc), 1);

    s.release_21();
    let st = s.pc.client_later(1, &["check", "--scheduled"]);
    assert_eq!((st["state"].as_str(), told(&s.pc)), (Some("ready"), 2), "{st}");
    assert!(read(s.pc.dir.join("notified")).contains("Forge 2.1 is ready"));

    // With that waiting, Arch's further changes are back to the week.
    s.pc.arch(&[libfoo(&s.pk, "3-1")]);
    let st = s.pc.client_later(3, &["check", "--scheduled"]);
    assert_eq!((st["state"].as_str(), told(&s.pc)), (Some("available"), 2), "{st}");

    // An urgent fix, heard of between two full looks.
    s.pc.point("2.1", s.pc.next_serial(), 30, "", "A hole in the browser is closed.");
    let st = s.pc.client_later(3, &["check", "--scheduled"]);
    assert_eq!((st["state"].as_str(), told(&s.pc)), (Some("ready"), 3), "{st}");
    assert!(downloads(&s.pc).iter().any(|n| n.starts_with("libfoo-3-1-")), "{:?}", downloads(&s.pc));
}

#[test]
fn nothing_is_downloaded_on_a_metered_line_or_with_downloads_off() {
    for metered in [true, false] {
        let s = start(if metered { "metered" } else { "off" });
        s.pc.arch(&[libfoo(&s.pk, "2-1")]);
        if metered {
            write(s.pc.dir.join("metered"), "u 1\n");
        } else {
            assert!(s.pc.client(&["settings", "download", "off"]).0);
        }
        for day in [0, 8] {
            let st = s.pc.client_later(day, &["check", "--scheduled"]);
            assert_eq!(st["state"], "available", "{st}");
            assert!(downloads(&s.pc).is_empty());
        }
        // Still told, once a week.
        assert_eq!(told(&s.pc), 2);
    }
}

#[test]
fn files_from_before_the_weekly_rhythm_load() {
    let s = start("oldfiles");
    let settings = r#"{"look": "weekly", "download": false, "early": false}"#;
    write(s.pc.home().join("config/rekindle/settings.json"), settings);
    write(
        s.pc.home().join("state/rekindle/state.json"),
        r#"{"checked": 1, "notified": "system", "available": {"version": "2.0", "download_bytes": 7, "system_packages": 1, "set": "x"}}"#,
    );
    let (ok, st) = s.pc.client(&["status"]);
    assert!(ok, "{st}");
    // What was chosen is kept; the security check, new since, starts on.
    let mut kept = serde_json::from_str::<serde_json::Value>(settings).unwrap();
    kept["security"] = true.into();
    assert_eq!(st["settings"], kept);
    assert_eq!((st["available"]["download_bytes"].as_u64(), &st["available"]["forge_bytes"]), (Some(7), &serde_json::Value::Null));
    assert_eq!(st["choices"], serde_json::Value::Null, "{st}");
    s.pc.arch(&[libfoo(&s.pk, "2-1")]);
    let (ok, st) = s.pc.client(&["check", "--scheduled"]);
    assert!(ok && st["state"] == "available", "{st}");
}

// The clean-up chosen on the page.

impl Computer {
    fn pending(&self) -> PathBuf {
        self.home().join("config/rekindle/chosen.json")
    }

    fn root_choices(&self) -> Option<serde_json::Value> {
        std::fs::read(self.root().join("var/lib/rekindle/choices.json")).ok().map(|b| serde_json::from_slice(&b).unwrap())
    }

    fn choose(&self, what: &str, v: &str) -> serde_json::Value {
        let (ok, st) = self.client(&["choose", what, v]);
        assert!(ok, "{st}");
        st["choices"].clone()
    }
}

#[test]
fn a_choice_goes_to_root_with_the_update_and_its_password() {
    let s = laptop("choose");
    write(s.pc.dir.join("hook"), "");
    let (_, st) = s.pc.client(&["status"]);
    assert_eq!(st["choices"]["kernel"]["chosen"], false, "{st}");
    assert_eq!(st["choices"]["remove"]["chosen"], false, "{st}");
    assert_eq!(st["choices"]["remove"]["packages"].as_array().unwrap().len(), 5, "{st}");
    s.pc.choose("kernel", "on");
    let said = s.pc.choose("remove", "on");
    assert_eq!((&said["kernel"]["chosen"], &said["remove"]["chosen"]), (&true.into(), &true.into()), "{said}");
    // Nothing of it reaches root without the password.
    s.pc.hook();
    s.pc.updated_by_the_old_engine();
    s.pc.next_start();
    // The home was not asked, and after a good start it never is again.
    assert_eq!(s.pc.root_choices(), Some(serde_json::json!({"newest_kernel": false, "remove": []})));
    untouched(&s.pc);
    std::fs::remove_file(s.pc.root().join("var/lib/rekindle/state.json")).unwrap();

    s.release_21();
    let (ok, said) = finished(s.pc.spawn(&["update", "--here"], 1));
    assert!(ok, "{said}");
    assert_eq!(s.pc.root_choices().unwrap()["newest_kernel"], true);
    assert_eq!(s.pc.root_choices().unwrap()["remove"].as_array().unwrap().len(), 5);
    assert!(!s.pc.pending().exists());
    assert!(s.pc.helper(&["boot-apply"], b"").status.success());
    assert_eq!(s.pc.first_kernel(), "vmlinuz-linux");
    s.pc.next_start();
    let got = s.pc.installed();
    assert!(GONE.iter().all(|n| !there(&got, n)), "{got}");
    assert_eq!(s.pc.client(&["status"]).1["choices"], serde_json::Value::Null);
}

#[test]
fn a_choice_can_be_taken_back_before_the_update() {
    // Never given to root: gone without a trace.
    let s = laptop("unchoose");
    s.pc.choose("kernel", "on");
    let said = s.pc.choose("kernel", "off");
    assert_eq!(said["kernel"]["chosen"], false);
    assert!(!s.pc.pending().exists());

    // Left in the file root would take by itself: taken out of it at once. It
    // is one file in the person's home; the tests' two users have one each.
    let own = s.pc.home().join("config/rekindle/choices.json");
    write(&own, WANTS);
    assert_eq!(s.pc.client(&["status"]).1["choices"]["kernel"]["chosen"], true);
    s.pc.choose("kernel", "off");
    let kept: serde_json::Value = serde_json::from_str(&read(&own)).unwrap();
    assert_eq!((&kept["newest_kernel"], kept["remove"].as_array().unwrap().len()), (&false.into(), 5), "{kept}");
    assert!(!s.pc.pending().exists());
    write(s.pc.request(), read(&own));
    s.pc.updated_by_the_old_engine();
    s.pc.hook();
    assert_eq!(s.pc.default_grub(), LTS_GRUB);

    // Root has it: the change waits for the password.
    let s = laptop("unchoose-root");
    write(s.pc.dir.join("hook"), "");
    write(s.pc.root().join("var/lib/rekindle/choices.json"), r#"{"newest_kernel": true, "remove": []}"#);
    let said = s.pc.choose("kernel", "off");
    assert_eq!(said["kernel"]["chosen"], false);
    assert_eq!(s.pc.root_choices().unwrap()["newest_kernel"], true);
    s.release_21();
    s.prepared();
    assert_eq!(s.pc.root_choices().unwrap()["newest_kernel"], false);
    assert!(s.pc.helper(&["boot-apply"], b"").status.success());
    assert_eq!(s.pc.default_grub(), LTS_GRUB);
}

#[test]
fn root_takes_no_name_outside_the_set() {
    let s = laptop("choose-other");
    write(s.pc.pending(), r#"{"newest_kernel": true, "remove": ["linux-lts"]}"#);
    s.release_21();
    s.prepared();
    assert_eq!(s.pc.root_choices(), None);
    assert!(s.pc.cleanup()["packages_why"].as_str().unwrap().contains("not something a clean-up may remove"));
    assert!(s.pc.helper(&["boot-apply"], b"").status.success());
    s.pc.next_start();
    assert!(there(&s.pc.installed(), "linux-lts"));
    assert_eq!(s.pc.default_grub(), LTS_GRUB);
}

// What a review found (29 Dec 2026).

const ZEN_FIRST: &str = "linux /vmlinuz-linux-zen root=x\nlinux /vmlinuz-linux-lts root=x\nlinux /vmlinuz-linux root=x\nsource $prefix/custom.cfg\n";
const ZEN_ONLY: &str = r#"{"remove": ["linux-zen", "linux-zen-headers"]}"#;

fn zen_starts(name: &str, grub: &str) -> Start {
    let s = laptop(name);
    write(s.pc.root().join("etc/default/grub"), grub);
    write(s.pc.dir.join("boot/grub/grub.cfg"), ZEN_FIRST);
    write(s.pc.request(), ZEN_ONLY);
    s.pc.updated_by_the_old_engine();
    s
}

#[test]
fn zen_goes_only_once_something_else_starts_by_default() {
    // The person runs LTS and chose nothing about the kernel: LTS, not linux.
    let s = zen_starts("zen-first", "GRUB_DEFAULT=0\n");
    s.pc.next_start();
    assert!(!there(&s.pc.installed(), "linux-zen"), "{}", s.pc.cleanup());
    assert_eq!(s.pc.default_grub(), "GRUB_DEFAULT=0\nGRUB_TOP_LEVEL=\"/boot/vmlinuz-linux-lts\"\n");
    assert_eq!(s.pc.first_kernel(), "vmlinuz-linux-lts");
    let calls = read(s.pc.dir.join("calls"));
    let at = |what: &str| calls.lines().position(|l| l.contains(what)).unwrap_or_else(|| panic!("{what}: {calls}"));
    assert!(at("grub-mkconfig ") < at("-Rs --noconfirm"), "{calls}");

    for (name, grub, trouble) in [
        ("zen-nomenu", "GRUB_DEFAULT=0\n", "mkconfig-fail"),
        ("zen-nogrub", "GRUB_DEFAULT=0\n", "no-grub"),
        ("zen-saved", "GRUB_DEFAULT=saved\n", ""),
    ] {
        let s = zen_starts(name, grub);
        if trouble == "no-grub" {
            std::fs::remove_file(s.pc.dir.join("boot/grub/grub.cfg")).unwrap();
        } else if !trouble.is_empty() {
            write(s.pc.dir.join(trouble), "");
        }
        s.pc.next_start();
        assert!(there(&s.pc.installed(), "linux-zen"), "{name}: {}", s.pc.cleanup());
        assert_eq!(s.pc.default_grub(), grub, "{name}");
        assert!(s.pc.cleanup()["packages_why"].as_str().unwrap().contains("Zen"), "{name}: {}", s.pc.cleanup());
    }
}

#[test]
fn a_new_rekindle_alone_restarts_and_needs_room_on_boot() {
    let s = start("own-update");
    let rekindle = |v: &str| package(&s.pk, "rekindle", v, &[("usr/share/rekindle-test", v.as_bytes())], &[]);
    s.pc.install(&[rekindle("1-1")]);
    s.pc.publish("2.1", &[rekindle("1-2")], &["etch", "cinder", "hearth"], Some("2.0"));
    s.ready();
    assert_eq!(s.pc.client(&["status"]).1["available"]["restart"], true);
    // Its hooks make every start-up image again.
    let boot = s.pc.dir.join("boot");
    let kept = s.pc.dir.join("boot-kept");
    write(boot.join("initramfs-linux.img"), vec![1u8; 12 << 20]);
    assert!(Command::new("cp").arg("-a").arg(&boot).arg(&kept).status().unwrap().success());
    assert!(Command::new("mount").args(["-t", "tmpfs", "-o", "size=40m", "tmpfs"]).arg(&boot).status().unwrap().success());
    assert!(Command::new("cp").arg("-a").arg(kept.join(".")).arg(&boot).status().unwrap().success());
    let (ok, st) = s.pc.client(&["apply", "--no-restart"]);
    assert!(Command::new("umount").arg(&boot).status().unwrap().success());
    assert!(!ok && st["error"].as_str().unwrap().contains("/boot"), "{st}");
}

#[test]
fn pacman_gets_its_copy_of_forges_database_after_an_update() {
    let s = start("syncdb");
    let dir = s.release_21();
    let conf = s.pc.root().join("etc/pacman.conf");
    let with = format!("{}\n[forge-os]\nSigLevel = Optional TrustAll\nServer = file://{}\n", read(&conf), dir.display());
    write(&conf, with);
    let synced = s.pc.root().join("var/lib/pacman/sync/forge-os.db");
    s.prepared();
    assert!(s.pc.helper(&["boot-apply"], b"").status.success());
    // The one it was worked out with has no signature: taken away again.
    assert!(!synced.exists());
    write(s.pc.dir.join("session"), "");
    assert!(s.pc.helper(&["watch"], b"").status.success());
    assert!(synced.exists(), "`pacman -Q` would warn that it does not exist");
    // Missed, without a network say: the next start brings it.
    std::fs::remove_file(&synced).unwrap();
    assert!(s.pc.helper(&["watch"], b"").status.success());
    assert!(synced.exists());
}

#[test]
fn a_rekindle_that_only_got_a_new_number_needs_no_restart() {
    let s = start("own-number");
    let rekindle = |v: &str| package(&s.pk, "rekindle", v, &[("usr/share/rekindle-test", v.as_bytes())], &[]);
    let others = ["etch", "cinder", "hearth"];
    s.pc.install(&[rekindle("1-1")]);
    s.pc.publish_sources("2.0.1", &[rekindle("1-2")], &others, Some("2.0"), "code");
    s.pc.publish_sources("2.0.2", &[rekindle("1-3")], &others, Some("2.0.1"), "code");
    // This computer is on 2.0, from before those sources.
    assert_eq!(s.pc.client(&["check"]).1["available"]["restart"], true);
    write(s.pc.root().join("usr/share/rekindle/version"), "2.0.1\n");
    assert_eq!(s.pc.client(&["check"]).1["available"]["restart"], false);
    s.ready();
    let (ok, st) = s.pc.client(&["apply"]);
    assert!(ok && st["state"] == "updated", "{st}");
    assert!(s.pc.installed().contains("rekindle 1-3"));
    assert!(!s.pc.root().join("system-update").is_symlink());
}

#[test]
fn the_home_is_read_no_more_after_the_first_good_start() {
    for installed in [true, false] {
        let s = laptop(if installed { "window" } else { "window-live" });
        s.pc.updated_by_the_old_engine();
        if !installed {
            write(s.pc.root().join("var/lib/rekindle/state.json"), r#"{"phase":"good","version":"2.0.2","undo":false}"#);
        }
        s.pc.next_start();
        assert_eq!(s.pc.root_choices(), Some(serde_json::json!({"newest_kernel": false, "remove": []})));
        write(s.pc.request(), WANTS);
        s.pc.hook();
        s.pc.next_start();
        untouched(&s.pc);
    }
}

#[test]
fn the_hooks_work_under_pkexec() {
    let s = laptop("hook-env");
    let data = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("data");
    for hook in ["80-rekindle-screen.hook", "95-rekindle-kernel.hook"] {
        let text = read(data.join(hook));
        let exec = text.lines().find_map(|l| l.strip_prefix("Exec = ")).unwrap();
        // pacman started through pkexec, as Anvil does, hands its own on.
        let out = s.pc.hook_exec(exec, &[("PKEXEC_UID", "1000")]);
        assert!(out.status.success(), "{hook}: {}", self::text(&out));
    }
    // Asked for through pkexec itself, it is still refused.
    let exec = "/usr/lib/rekindle/rekindle-root kernel-default";
    let out = s.pc.hook_exec(exec, &[("PKEXEC_UID", "1000")]);
    assert_eq!(out.status.code(), Some(2), "{}", self::text(&out));
}

#[test]
fn a_shutdown_waits_for_the_kernel_switch_and_cuts_only_a_download() {
    let s = laptop("term-kernel");
    write(s.pc.request(), r#"{"newest_kernel": true}"#);
    s.pc.updated_by_the_old_engine();
    write(s.pc.dir.join("term"), "mkinitcpio -p");
    s.pc.next_start();
    assert_eq!(s.pc.first_kernel(), "vmlinuz-linux");

    let s = laptop("term-remove");
    write(s.pc.request(), WANTS);
    s.pc.updated_by_the_old_engine();
    write(s.pc.dir.join("term"), "-Sw ");
    write(s.pc.dir.join("session"), "");
    let out = s.pc.helper(&["watch"], b"");
    assert_eq!(std::os::unix::process::ExitStatusExt::signal(&out.status), Some(15), "{}", text(&out));
    assert!(GONE.iter().all(|n| there(&s.pc.installed(), n)));
    // The download locks a database of its own, never the system's.
    let calls = read(s.pc.dir.join("calls"));
    let download = calls.lines().find(|l| l.contains("-Sw ")).unwrap();
    assert!(!download.contains(&format!("--dbpath {}/var/lib/pacman ", s.pc.root().display())), "{download}");
    write(s.pc.dir.join("term"), "-S --needed");
    s.pc.next_start();
    let got = s.pc.installed();
    assert!(GONE.iter().all(|n| !there(&got, n)) && there(&got, "ollama-vulkan"), "{got}");
}

#[test]
fn a_grub_that_does_not_start_the_first_entry_is_left_alone() {
    let s = laptop("grub-default");
    write(s.pc.root().join("etc/default/grub"), "GRUB_DEFAULT=saved\n");
    write(s.pc.request(), r#"{"newest_kernel": true}"#);
    s.pc.updated_by_the_old_engine();
    let said = s.pc.hook();
    assert!(said.contains("GRUB_DEFAULT"), "{said}");
    assert_eq!(s.pc.default_grub(), "GRUB_DEFAULT=saved\n");
    assert_ne!(s.pc.cleanup()["kernel_done"], true);
}

/// Found by the VM (29 Dec 2026): the power goes while pacman removes, its lock
/// stays, and neither the clean-up nor any update ever gets past it.
#[test]
fn a_lock_left_by_a_cut_clean_up_is_cleared_at_the_next_start() {
    let s = laptop("clean-lock");
    write(s.pc.request(), WANTS);
    s.pc.updated_by_the_old_engine();
    let record = s.pc.root().join("var/lib/rekindle/cleanup.json");
    let lock = s.pc.root().join("var/lib/pacman/db.lck");
    let held = |age: Option<u64>| {
        write(&lock, "");
        if let Some(at) = age {
            let file = std::fs::File::options().write(true).open(&lock).unwrap();
            file.set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(at)).unwrap();
        }
    };
    // Not ours to take: no removal of ours was under way.
    held(Some(1000));
    s.pc.next_start();
    assert!(lock.exists() && there(&s.pc.installed(), "cuda"));
    // Ours was, but this lock was made since the computer started.
    write(&record, r#"{"removing": true}"#);
    held(None);
    s.pc.next_start();
    assert!(lock.exists() && there(&s.pc.installed(), "cuda"));
    // Ours, and from before this start.
    write(&record, r#"{"removing": true}"#);
    held(Some(1000));
    s.pc.next_start();
    let got = s.pc.installed();
    assert!(!lock.exists() && GONE.iter().all(|n| !there(&got, n)), "{got} {}", s.pc.cleanup());
    assert_ne!(s.pc.cleanup()["removing"], true);
}

// ---------- Forge's login screen, switched once an update is good ----------

impl Computer {
    /// Stands for the `forge-login` package: says what `login-status` holds.
    fn login_package(&self, status: &str) {
        let d = self.dir.display();
        let path = self.root().join("usr/bin/forge-login");
        write(&path, format!(
            "#!/bin/sh\nD={d}\necho \"$1\" >>$D/login-calls\ncase $1 in\n\
             status) cat $D/login-status ;;\n\
             enable) [ ! -f $D/login-fail ] || {{ echo 'forge-login: Hearth is too old' >&2; exit 1; }}; echo forge >$D/login-status ;;\n\
             disable) [ ! -f $D/login-fail ] || exit 1; echo sddm >$D/login-status ;;\nesac\n"
        ));
        ok(Command::new("chmod").arg("+x").arg(&path));
        write(self.root().join("usr/share/forge-login/for-everyone"), "");
        self.login_says(status);
    }

    fn login_says(&self, status: &str) {
        write(self.dir.join("login-status"), format!("{status}\n"));
    }

    /// What was asked of it besides `status`.
    fn login_changes(&self) -> Vec<String> {
        read(self.dir.join("login-calls")).lines().filter(|l| *l != "status").map(String::from).collect()
    }
}

/// 2.1 installed, not yet seen to work, and it brought forge-login.
fn login_update(name: &str, status: &str) -> Start {
    let s = start(name);
    s.release_21();
    s.pc.arch(&[kernel(&s.pk, "6.2-1", false)]);
    s.prepared();
    let out = s.pc.helper(&["boot-apply"], b"");
    assert!(out.status.success(), "{}", text(&out));
    s.pc.login_package(status);
    s
}

#[test]
fn the_login_screen_is_switched_once_and_only_after_the_update_is_good() {
    let s = login_update("login", "sddm");
    // Nobody has logged in: not good, so nothing is asked of forge-login.
    s.pc.helper(&["watch"], b"");
    assert_eq!(s.pc.root_state()["phase"], "installed");
    assert_eq!(s.pc.login_changes(), Vec::<String>::new());
    s.pc.next_start();
    assert_eq!(s.pc.root_state()["phase"], "good");
    assert_eq!(s.pc.login_changes(), ["enable"]);
    // A login screen that lets nobody in does not take the update back.
    std::fs::remove_file(s.pc.dir.join("session")).unwrap();
    for _ in 0..4 {
        s.pc.helper(&["watch"], b"");
    }
    assert_eq!(s.pc.root_state()["phase"], "good");
    // Switched off by hand: it stays off.
    s.pc.login_says("sddm");
    s.pc.next_start();
    assert_eq!(s.pc.login_changes(), ["enable"]);
}

#[test]
fn a_login_screen_that_failed_or_is_someone_elses_is_left_alone() {
    for status in ["fallback", "other", "forge"] {
        let s = login_update(&format!("login-{status}"), status);
        s.pc.next_start();
        s.pc.login_says("sddm");
        s.pc.next_start();
        assert_eq!(s.pc.login_changes(), Vec::<String>::new(), "{status}");
    }
}

#[test]
fn a_login_screen_that_comes_later_or_says_no_is_asked_again() {
    let s = login_update("login-later", "sddm");
    std::fs::remove_file(s.pc.root().join("usr/bin/forge-login")).unwrap();
    s.pc.next_start();
    assert_eq!(s.pc.root_state()["phase"], "good");
    s.pc.login_package("sddm");
    write(s.pc.dir.join("login-fail"), "");
    let said = s.pc.next_start();
    assert!(said.contains("Hearth is too old"), "{said}");
    std::fs::remove_file(s.pc.dir.join("login-fail")).unwrap();
    s.pc.next_start();
    s.pc.next_start();
    assert_eq!(s.pc.login_changes(), ["enable", "enable"]);
}

#[test]
fn a_login_screen_not_yet_for_everyone_waits_for_the_package_that_is() {
    let s = login_update("login-trial", "sddm");
    let mark = s.pc.root().join("usr/share/forge-login/for-everyone");
    std::fs::remove_file(&mark).unwrap();
    s.pc.next_start();
    s.pc.next_start();
    assert_eq!(s.pc.root_state()["phase"], "good");
    assert_eq!(s.pc.login_changes(), Vec::<String>::new());
    write(&mark, "");
    s.pc.next_start();
    s.pc.next_start();
    assert_eq!(s.pc.login_changes(), ["enable"]);
}

#[test]
fn a_person_who_keeps_sddm_keeps_it() {
    let s = login_update("login-no", "sddm");
    write(s.pc.root().join("var/lib/rekindle/choices.json"), r#"{"keep_sddm":true}"#);
    s.pc.next_start();
    s.pc.next_start();
    assert_eq!(s.pc.login_changes(), Vec::<String>::new());
}

#[test]
fn going_back_switches_off_the_login_screen_first() {
    for fails in [false, true] {
        let s = login_update(&format!("login-back-{fails}"), "sddm");
        s.pc.next_start();
        if fails {
            write(s.pc.dir.join("login-fail"), "");
        }
        let (ok, st) = s.pc.client(&["back"]);
        assert!(ok, "{st}");
        old_system(&s.pc);
        assert_eq!(s.pc.login_changes(), ["enable", "disable"]);
        // The system gone back to does not switch it on again, whatever it gets.
        let kept = read(s.pc.root().join("var/lib/rekindle/login.json"));
        assert!(kept.contains("went back"), "{kept}");
    }
}

#[test]
fn going_back_without_forge_login_still_works() {
    let s = login_update("login-gone", "sddm");
    s.pc.next_start();
    std::fs::remove_file(s.pc.root().join("usr/bin/forge-login")).unwrap();
    let (ok, st) = s.pc.client(&["back"]);
    assert!(ok, "{st}");
    old_system(&s.pc);
}

// ---------------------------------------------------------------------------
// The security check and the firewall's one notice.

/// An entry of Arch's security list.
fn advisory(package: &str, severity: &str, fixed: Option<&str>, status: &str) -> serde_json::Value {
    serde_json::json!({ "name": "AVG-1", "packages": [package], "status": status, "severity": severity,
        "type": "arbitrary code execution", "affected": "1-1", "fixed": fixed, "ticket": null,
        "issues": ["CVE-2026-1"], "advisories": [] })
}

/// vim and curl 1-1 installed, Arch has 2-1; libfoo and heldpkg beside them.
fn exposed(name: &str) -> Start {
    let s = start(name);
    let at = |v: &str| {
        ["vim", "curl", "heldpkg"].map(|n| package(&s.pk, n, v, &[(&format!("usr/share/{n}"), v.as_bytes())], &[]))
    };
    s.pc.install(&at("1-1"));
    s.pc.arch(&at("2-1"));
    write(s.pc.root().join("usr/share/rekindle/advisories"), format!("{}/advisories.json", s.pc.feed.url));
    s
}

fn advise(s: &Start, list: &[serde_json::Value]) {
    write(s.pc.dir.join("feed/advisories.json"), serde_json::to_vec(list).unwrap());
}

/// The security notices, and nothing else that was shown.
fn warned(s: &Start) -> Vec<String> {
    std::fs::read_to_string(s.pc.dir.join("notified"))
        .unwrap_or_default()
        .lines()
        .filter(|l| l.contains("ecurity"))
        .map(str::to_string)
        .collect()
}

fn listed(status: &serde_json::Value) -> Vec<(String, String)> {
    status["security"]["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| (i["package"].as_str().unwrap().into(), i["severity"].as_str().unwrap().into()))
        .collect()
}

fn asked(s: &Start) -> usize {
    s.pc.feed.log.lock().unwrap().iter().filter(|l| l.starts_with("advisories.json")).count()
}

#[test]
fn a_critical_fix_is_said_at_once_and_once_the_rest_once_a_week() {
    let s = exposed("sec-urgent");
    advise(&s, &[advisory("curl", "High", Some("2-1"), "Fixed")]);
    s.pc.client(&["check", "--scheduled"]);
    assert_eq!(warned(&s).len(), 1, "{:?}", warned(&s));
    assert!(warned(&s)[0].contains("Security fixes are waiting The next update makes curl safer."), "{:?}", warned(&s));
    let (_, st) = s.pc.client(&["status"]);
    assert_eq!(listed(&st), [("curl".into(), "high".into())]);
    assert_eq!(st["security"]["items"][0]["fixed"], "2-1");

    // A day later the list is fetched again, and has something worse.
    advise(&s, &[advisory("curl", "High", Some("2-1"), "Fixed"), advisory("vim", "Critical", Some("2-1"), "Fixed")]);
    s.pc.client_later(1, &["check", "--scheduled"]);
    let w = warned(&s);
    assert!(w.len() == 2 && w[1].contains("urgent security fix") && w[1].contains("a critical problem in vim"), "{w:?}");
    assert_eq!(asked(&s), 2);
    s.pc.client_later(2, &["check", "--scheduled"]);
    assert_eq!(warned(&s).len(), 2, "said once");
    s.pc.client_later(10, &["check", "--scheduled"]);
    assert_eq!(warned(&s).len(), 3, "a week later, the ordinary one");
    let (_, st) = s.pc.client(&["status"]);
    assert_eq!(listed(&st), [("vim".into(), "critical".into()), ("curl".into(), "high".into())]);

    // Updated by hand: what is fixed is not listed any more.
    s.pc.install(&[package(&s.pk, "vim", "2-1", &[("usr/share/vim", b"2-1")], &[])]);
    let (_, st) = s.pc.client(&["status"]);
    assert_eq!(listed(&st), [("curl".into(), "high".into())]);
}

#[test]
fn nothing_is_said_that_an_update_here_would_not_fix() {
    let s = exposed("sec-nothing");
    advise(&s, &[
        advisory("curl", "Critical", None, "Vulnerable"),
        advisory("curl", "Critical", Some("3-1"), "Testing"),
        advisory("curl", "Critical", Some("1-1"), "Fixed"),
        advisory("curl", "Critical", Some("2-1"), "Not affected"),
        advisory("heldpkg", "Critical", Some("2-1"), "Fixed"),
        advisory("notinstalled", "Critical", Some("2-1"), "Fixed"),
    ]);
    s.pc.client(&["check", "--scheduled"]);
    assert_eq!(warned(&s), Vec::<String>::new());
    let (_, st) = s.pc.client(&["status"]);
    assert!(listed(&st).is_empty() && st["security"]["checked"].as_u64().unwrap() > 0, "{st}");
}

#[test]
fn the_check_is_quiet_in_a_game_or_focus_and_on_a_metered_line_and_can_be_switched_off() {
    let s = exposed("sec-quiet");
    advise(&s, &[advisory("vim", "Critical", Some("2-1"), "Fixed")]);
    write(s.pc.dir.join("metered"), "u 1");
    s.pc.client(&["check", "--scheduled"]);
    assert_eq!((asked(&s), warned(&s).len()), (0, 0));
    std::fs::remove_file(s.pc.dir.join("metered")).unwrap();

    let state = s.pc.home().join("state/forge");
    for (file, text) in [("dnd.json", r#"{"enabled":true}"#), ("focus.json", r#"{"session":{"profile":{}}}"#)] {
        write(state.join(file), text);
        s.pc.client_later(1, &["check", "--scheduled"]);
        assert_eq!((asked(&s), warned(&s).len()), (0, 0), "{file}");
        std::fs::remove_file(state.join(file)).unwrap();
    }
    // Afterwards, once.
    write(state.join("dnd.json"), r#"{"enabled":false}"#);
    write(state.join("focus.json"), r#"{"session":null}"#);
    s.pc.client_later(1, &["check", "--scheduled"]);
    s.pc.client_later(1, &["check", "--scheduled"]);
    assert_eq!(warned(&s).len(), 1, "{:?}", warned(&s));

    let (ok, st) = s.pc.client(&["settings", "security", "off"]);
    assert!(ok, "{st}");
    assert_eq!(st["settings"]["security"], false);
    assert!(listed(&st).is_empty());
    let before = asked(&s);
    s.pc.client_later(20, &["check", "--scheduled"]);
    s.pc.client_later(20, &["check"]);
    assert_eq!((asked(&s), warned(&s).len()), (before, 1));
}

#[test]
fn a_list_that_cannot_be_read_or_reached_is_silent() {
    let s = exposed("sec-bad");
    for bad in [&b"<html>sign in to the hotel</html>"[..], b"[{\"packages\":[\"vim\"]}]", b""] {
        write(s.pc.dir.join("feed/advisories.json"), bad);
        let (ok, st) = s.pc.client(&["check"]);
        assert!(ok, "{st}");
        s.pc.client_later(1, &["check", "--scheduled"]);
        assert_eq!(warned(&s).len(), 0);
        assert!(st["error"].is_null(), "{st}");
    }
    // Far more than such a list can be.
    let big = std::fs::File::create(s.pc.dir.join("feed/advisories.json")).unwrap();
    big.set_len(17 << 20).unwrap();
    s.pc.client_later(3, &["check", "--scheduled"]);
    std::fs::remove_file(s.pc.dir.join("feed/advisories.json")).unwrap();
    s.pc.client_later(5, &["check", "--scheduled"]);
    assert_eq!(warned(&s).len(), 0);
    let (_, st) = s.pc.client(&["status"]);
    assert!(listed(&st).is_empty(), "{st}");
}

#[test]
fn the_firewall_switching_itself_on_is_said_once() {
    let s = start("sec-firewall");
    let conf = s.pc.root().join("etc/forge-firewall.conf");
    let told = || std::fs::read_to_string(s.pc.dir.join("notified")).unwrap_or_default().matches("The firewall is now on").count();
    write(&conf, "enabled=no\nfirst=other:ufw\n");
    s.pc.client(&["welcome"]);
    assert_eq!(told(), 0);
    write(&conf, "enabled=yes\nfirst=on\n");
    s.pc.client(&["welcome"]);
    s.pc.client(&["welcome"]);
    assert_eq!(told(), 1);
}
