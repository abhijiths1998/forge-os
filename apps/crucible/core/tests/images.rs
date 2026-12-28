//! The real partitioning and locking tools, on plain files under
//! de/target/crucible: no device is opened and no root is needed.

mod common;

use std::fs;
use std::path::PathBuf;

use crucible_core::disk::{GUID_ESP, GUID_LINUX};
use crucible_core::exec::sfdisk_lines;
use crucible_core::plan::NewPart;
use crucible_core::runner::{Cmd, Runner, SystemRunner};
use crucible_core::secrets::{Secret, recovery_key};
use crucible_core::{GIB, MIB};

fn image(name: &str, size: u64) -> PathBuf {
    let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../de/target/crucible/test-images");
    fs::create_dir_all(&dir).unwrap();
    let path = dir.join(name);
    let _ = fs::remove_file(&path);
    fs::File::create(&path).unwrap().set_len(size).unwrap();
    path
}

fn run(cmd: Cmd) -> String {
    let out = SystemRunner.run(&cmd).unwrap();
    assert!(out.ok(), "{}: {}", cmd.line(), out.stderr);
    out.text()
}

fn new_part(dev: &str, number: u32, start: u64, size: u64, kind: &str, name: &str) -> NewPart {
    NewPart { device: format!("{dev}{number}"), number, start, size, kind: kind.into(), name: name.into() }
}

#[test]
fn sfdisk_takes_the_scripts_and_shrinking_keeps_the_partitions_identity() {
    let path = image("table.img", 8 * GIB);
    let dev = path.to_str().unwrap().to_string();
    let parts = [new_part(&dev, 1, MIB, GIB, GUID_ESP, "EFI"), new_part(&dev, 2, MIB + GIB, 6 * GIB, GUID_LINUX, "forge")];
    let script = "label: gpt\n".to_string() + &sfdisk_lines(&parts, 512);
    run(Cmd::new("sfdisk", ["--quiet", "--wipe", "always", "--wipe-partitions", "always", &dev]).text(script));
    let table = |dev: &str| -> serde_json::Value { serde_json::from_str::<serde_json::Value>(&run(Cmd::new("sfdisk", ["--json", dev]))).unwrap()["partitiontable"].clone() };
    let before = table(&dev);
    assert_eq!(before["partitions"][0]["start"], MIB / 512);
    assert_eq!(before["partitions"][1]["size"], 6 * GIB / 512);

    // As "beside" does: shrink number 2, then add after it.
    run(Cmd::new("sfdisk", ["--quiet", "--no-tell-kernel", "-N", "2", &dev]).text(format!("size={}\n", 3 * GIB / 512)));
    let added = [new_part(&dev, 3, MIB + 4 * GIB, GIB, GUID_LINUX, "boot"), new_part(&dev, 4, MIB + 5 * GIB, GIB, GUID_LINUX, "new")];
    run(Cmd::new("sfdisk", ["--quiet", "--append", "--no-tell-kernel", "--wipe-partitions", "always", &dev]).text(sfdisk_lines(&added, 512)));
    let after = table(&dev);
    let (a, b) = (&before["partitions"], &after["partitions"]);
    assert_eq!(a[0], b[0], "the first partition is untouched");
    for key in ["start", "type", "uuid", "name"] {
        assert_eq!(a[1][key], b[1][key], "{key}");
    }
    assert_eq!(b[1]["size"], 3 * GIB / 512);
    assert_eq!(b[2]["start"], (MIB + 4 * GIB) / 512);
    assert_eq!(b.as_array().unwrap().len(), 4);
    fs::remove_file(path).unwrap();
}

#[test]
fn luks2_opens_with_the_password_and_with_the_recovery_key() {
    let path = image("locked.img", 64 * MIB);
    let dev = path.to_str().unwrap();
    let password = Secret::new("Still-water 9:x");
    let key = recovery_key().unwrap();
    run(Cmd::new("cryptsetup", ["luksFormat", "--type", "luks2", "--pbkdf", "argon2id", "--batch-mode", "--key-file=-", dev]).secret(password.clone()));
    let mut add = Cmd::new("cryptsetup", ["luksAddKey", "--pbkdf", "argon2id", "--batch-mode", "--key-file=-", dev, "/dev/fd/3"]).secret(password.clone());
    add.fd3 = Some(key.clone());
    run(add);
    let test = |s: &Secret| SystemRunner.run(&Cmd::new("cryptsetup", ["open", "--test-passphrase", "--key-file=-", dev]).secret(s.clone())).unwrap().ok();
    assert!(test(&password) && test(&key));
    assert!(!test(&Secret::new("wrong password")));
    let dump = run(Cmd::new("cryptsetup", ["luksDump", dev]));
    assert!(dump.contains("Version:       \t2") || dump.lines().any(|l| l.starts_with("Version:") && l.trim_end().ends_with('2')));
    assert_eq!(dump.matches("argon2id").count(), 2, "{dump}");
    fs::remove_file(path).unwrap();
}

#[test]
fn a_hibernated_or_shrinkable_ntfs_is_told_apart() {
    let path = image("windows.img", 2 * GIB);
    let dev = path.to_str().unwrap().to_string();
    run(Cmd::new("mkfs.ntfs", ["--fast", "--force", &dev]));
    let info = run(Cmd::new("ntfsresize", ["--info", "--no-progress-bar", &dev]));
    let min = crucible_core::facts::parse_minimum(&info).expect(&info);
    assert!(min > 0 && min < 2 * GIB);
    crucible_core::facts::test_shrink(&mut SystemRunner, &dev, GIB).unwrap();
    assert!(crucible_core::facts::test_shrink(&mut SystemRunner, &dev, min / 4).is_err());

    // What a hibernated Windows leaves behind, copied in without mounting.
    let hiber = image("hiberfil.sys", 8192);
    fs::write(&hiber, [b"hibr".as_slice(), &[0; 8188]].concat()).unwrap();
    run(Cmd::new("ntfscp", ["--force", &dev, hiber.to_str().unwrap(), "hiberfil.sys"]));
    let head = SystemRunner.run_head(&Cmd::new("ntfscat", [dev.as_str(), "hiberfil.sys"]), 4).unwrap();
    assert!(head.stdout.eq_ignore_ascii_case(b"hibr"), "{:?}", head.stdout);
    fs::remove_file(path).unwrap();
    fs::remove_file(hiber).unwrap();
}
