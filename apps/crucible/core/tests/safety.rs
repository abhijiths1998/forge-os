//! The safety rules of docs/design/setup-permissions/SPEC.md, on invented disks.

mod common;

use common::*;
use crucible_core::choice::{Home, Keyboard, Mode};
use crucible_core::disk::{Disk, Excluded, GUID_LINUX, Medium, exclusion, parse_lsblk};
use crucible_core::facts::Shrink;
use crucible_core::plan::{Firmware, Machine, Step, What, build, check, invariants};
use crucible_core::secrets::{password_problem, recovery_key};
use crucible_core::summary::summary;
use crucible_core::{GB, GIB, MIB, MIN_BESIDE, clean};

const WIN: &str = "/dev/nvme0n1";
const EMPTY: &str = "/dev/nvme1n1";

fn beside() -> Mode {
    Mode::Beside { forge_bytes: 300 * GB }
}

#[test]
fn rule3_the_boot_stick_is_never_offered() {
    let m = machine();
    let s = m.disks.iter().find(|d| d.path == "/dev/sda").unwrap();
    assert_eq!(exclusion(s, &m.disks, &m.medium), Some(Excluded::BootMedium));
    let err = build(&choice(&m, "/dev/sda", Mode::Erase, false), &m).unwrap_err();
    assert!(err.contains("started from"), "{err}");

    // Known by what is mounted, when the command line says nothing.
    let medium = Medium { sources: vec!["/dev/sda1".into()], ..Medium::default() };
    let mut plain = stick();
    plain.parts[0].fstype = "vfat".into();
    plain.parts[0].label = "STICK".into();
    assert_eq!(exclusion(&plain, &[plain.clone()], &medium), Some(Excluded::BootMedium));
    // Copied to RAM, nothing mounted: the image on it still gives it away.
    assert_eq!(exclusion(&stick(), &[stick()], &Medium::default()), Some(Excluded::BootMedium));
}

#[test]
fn rule3_no_usb_disk_when_the_stick_is_unknown() {
    let mut other = blank("/dev/sdc", "Portable SSD", 1000 * GB);
    other.tran = "usb".into();
    let disks = [other.clone(), windows_disk()];
    assert_eq!(exclusion(&other, &disks, &Medium::default()), Some(Excluded::MaybeBootMedium));
    assert_eq!(exclusion(&disks[1], &disks, &Medium::default()), None);
    // Once the stick is known, another USB disk may be chosen.
    let disks = [other.clone(), stick()];
    assert_eq!(exclusion(&other, &disks, &live_medium()), None);
}

#[test]
fn rule3_mounted_read_only_and_busy_disks_are_refused() {
    let base = machine();
    let cases: [(&str, fn(&mut Disk), Excluded); 6] = [
        ("mounted", |d| d.parts[2].mountpoints = vec!["/mnt".into()], Excluded::Mounted),
        ("swap", |d| d.parts[3].mountpoints = vec!["[SWAP]".into()], Excluded::Mounted),
        ("open volume", |d| d.parts[2].held = true, Excluded::InUse),
        ("whole disk held", |d| d.held = true, Excluded::InUse),
        ("read only", |d| d.ro = true, Excluded::ReadOnly),
        ("too small", |d| d.size = 16 * GB, Excluded::TooSmall),
    ];
    for (name, change, why) in cases {
        let mut m = base.clone();
        change(&mut m.disks[0]);
        assert_eq!(exclusion(&m.disks[0], &m.disks, &m.medium), Some(why), "{name}");
        assert!(build(&choice(&m, WIN, Mode::Erase, false), &m).is_err(), "{name}");
    }
}

#[test]
fn rule3_a_member_of_a_mounted_multi_disk_file_system_is_mounted() {
    let mut a = linux_disk();
    let mut b = blank("/dev/sdc", "Second", 500 * GB);
    b.fstype = "btrfs".into();
    b.uuid = "pool".into();
    a.parts[1].uuid = "pool".into();
    a.parts[1].mountpoints = vec!["/srv".into()];
    let disks = [a, b.clone()];
    assert_eq!(exclusion(&b, &disks, &live_medium()), Some(Excluded::Mounted));
}

#[test]
fn rule2_a_disk_that_changed_after_the_plan_is_refused() {
    let m = machine();
    let plan = build(&choice(&m, WIN, Mode::Erase, false), &m).unwrap();
    check(&plan, &m).unwrap();

    let changes: [(&str, fn(&mut Disk)); 6] = [
        ("another model", |d| d.model = "Other".into()),
        ("another serial", |d| d.serial = "Other".into()),
        ("another size", |d| d.size += GB),
        ("a partition appeared", |d| d.parts.push(part("/dev/nvme0n1p5", 5, 999 * GB, GB / 2, "x", "ext4"))),
        ("a partition was reformatted", |d| d.parts[2].uuid = "new".into()),
        ("a new table", |d| d.table_id = "3333".into()),
    ];
    for (name, change) in changes {
        let mut now = m.clone();
        change(&mut now.disks[0]);
        let err = check(&plan, &now).unwrap_err();
        assert!(err.contains("changed"), "{name}: {err}");
    }
    // The disks traded device names.
    let mut now = m.clone();
    now.disks[0].path = EMPTY.into();
    now.disks[1].path = WIN.into();
    assert!(check(&plan, &now).is_err());
    let mut gone = m.clone();
    gone.disks.remove(0);
    assert!(check(&plan, &gone).unwrap_err().contains("no longer there"));
}

#[test]
fn rule2_a_tampered_plan_is_refused() {
    let m = machine();
    let good = build(&choice(&m, WIN, beside(), false), &m).unwrap();
    let mut evil = good.clone();
    evil.steps.insert(0, Step::WipeDisk { disk: EMPTY.into(), partitions: vec![] });
    assert!(check(&evil, &m).is_err());
    assert!(invariants(&evil, &m.disks[0]).is_err());

    let mut evil = good.clone();
    evil.steps.insert(0, Step::Format { device: "/dev/nvme0n1p1".into(), fs: crucible_core::plan::Fs::Vfat, label: "EFI".into() });
    assert!(invariants(&evil, &m.disks[0]).unwrap_err().contains("kept"));

    let mut evil = good.clone();
    evil.steps.retain(|s| !matches!(s, Step::ShrinkNtfs { .. }));
    assert!(invariants(&evil, &m.disks[0]).unwrap_err().contains("before its files"));

    let mut evil = good;
    evil.layout.root = "/dev/nvme0n1p3".into();
    assert!(check(&evil, &m).is_err());
}

#[test]
fn rule4_the_words_come_from_the_plan() {
    let m = machine();
    for (mode, encrypt) in [(Mode::Erase, false), (beside(), true)] {
        let plan = build(&choice(&m, WIN, mode.clone(), encrypt), &m).unwrap();
        let s = summary(&plan);
        for e in plan.effects.iter().filter(|e| e.what == What::Erase) {
            let small = e.holds == "A partition of unknown kind";
            assert!(small || s.loss_more.contains(e.device.trim_start_matches("/dev/")), "{} missing from {}", e.device, s.loss_more);
        }
        // Each thing the steps destroy is said to be lost, and only then.
        let wipes = plan.steps.iter().any(|s| matches!(s, Step::WipeDisk { .. }));
        assert_eq!(wipes, s.destructive, "{mode:?}");
        assert_eq!(s.destructive, s.button == "Erase and install");
    }
    let s = summary(&build(&choice(&m, WIN, Mode::Erase, false), &m).unwrap());
    assert_eq!(s.loss, "Everything on Samsung SSD 990 will be erased");
    assert!(s.loss_more.contains("Windows (nvme0n1p3, 900 GB)"), "{}", s.loss_more);
    assert!(s.confirm.starts_with("Erase this disk"));

    let s = summary(&build(&choice(&m, WIN, beside(), false), &m).unwrap());
    assert_eq!(s.loss, "Windows and your files stay");
    assert!(s.loss_more.contains("shrinks from 900 GB to 600 GB"), "{}", s.loss_more);
    assert!(s.after.iter().any(|b| b.tone == "forge") && s.after.iter().any(|b| b.tone == "windows"));
    assert!(!s.before.iter().any(|b| b.tone == "forge"));

    let s = summary(&build(&choice(&m, EMPTY, Mode::Erase, false), &m).unwrap());
    assert_eq!(s.loss, "Nothing that can be read is on Crucial P3");
    assert!(!s.destructive);
    assert_eq!(s.before[0].label, "Free, 500 GB");
}

#[test]
fn rule4_a_file_system_without_a_table_counts_as_files() {
    let mut m = machine();
    m.disks[1].fstype = "ext4".into();
    let s = summary(&build(&choice(&m, EMPTY, Mode::Erase, false), &m).unwrap());
    assert!(s.destructive);
    assert!(s.loss_more.contains("ext4"), "{}", s.loss_more);
}

#[test]
fn rule5_beside_windows_shares_the_efi_partition_and_shrinks_files_first() {
    let m = machine();
    let plan = build(&choice(&m, WIN, beside(), false), &m).unwrap();
    let at = |f: fn(&Step) -> bool| plan.steps.iter().position(f).unwrap();
    assert!(at(|s| matches!(s, Step::TestShrinkNtfs { .. })) < at(|s| matches!(s, Step::ShrinkNtfs { .. })));
    assert!(at(|s| matches!(s, Step::ShrinkNtfs { .. })) < at(|s| matches!(s, Step::ShrinkPartition { .. })));
    assert!(!plan.steps.iter().any(|s| matches!(s, Step::WipeDisk { .. } | Step::WriteTable { .. })));
    assert!(!plan.steps.iter().any(|s| matches!(s, Step::Format { device, .. } if device == "/dev/nvme0n1p1")));
    assert_eq!(plan.layout.esp.as_deref(), Some("/dev/nvme0n1p1"));
    assert_eq!(plan.layout.esp_at, "/efi");
    assert_eq!(plan.layout.root, "/dev/nvme0n1p6");

    let win = &m.disks[0].parts[2];
    let Some(Step::ShrinkPartition { size, start, .. }) = plan.steps.iter().find(|s| matches!(s, Step::ShrinkPartition { .. })) else { panic!() };
    assert_eq!(*start, win.start);
    let Some(Step::ShrinkNtfs { bytes, .. }) = plan.steps.iter().find(|s| matches!(s, Step::ShrinkNtfs { .. })) else { panic!() };
    assert!(bytes <= size, "the file system fits its partition");
    let Some(Step::AddPartitions { partitions, .. }) = plan.steps.iter().find(|s| matches!(s, Step::AddPartitions { .. })) else { panic!() };
    // The new partitions fill exactly what Windows gave up.
    assert_eq!(partitions[0].start, (start + size));
    assert!(partitions[1].start + partitions[1].size <= win.end());
    assert_eq!(partitions[0].start + partitions[0].size, partitions[1].start);
    assert_eq!(partitions[0].size, GIB);
}

#[test]
fn rule5_bitlocker_hibernation_and_failed_tests_are_refused_with_advice() {
    let cases = [
        (Shrink::Bitlocker, "BitLocker"),
        (Shrink::Hibernated, "Shift"),
        (Shrink::Dirty, "fast startup"),
        (Shrink::NoRoom, "Delete or move"),
        (Shrink::Failed { why: "bad cluster".into() }, "chkdsk"),
    ];
    for (shrink, advice) in cases {
        let mut m = machine();
        m.ntfs = facts(shrink.clone());
        let err = build(&choice(&m, WIN, beside(), false), &m).unwrap_err();
        assert!(err.contains(advice), "{shrink:?}: {err}");
    }
    // BitLocker anywhere on the disk, whatever the inspection said.
    let mut m = machine();
    m.disks[0].parts[3].fstype = "BitLocker".into();
    assert!(build(&choice(&m, WIN, beside(), false), &m).unwrap_err().contains("BitLocker"));
    // Never inspected: not offered.
    let mut m = machine();
    m.ntfs.clear();
    assert!(build(&choice(&m, WIN, beside(), false), &m).is_err());
}

#[test]
fn rule5_the_split_is_bounded() {
    let m = machine();
    let split = |bytes| build(&choice(&m, WIN, Mode::Beside { forge_bytes: bytes }, false), &m);
    assert!(split(MIN_BESIDE - GB).unwrap_err().contains("at least"));
    assert!(split(800 * GB).unwrap_err().contains("Choose less"));
    assert!(split(u64::MAX).is_err());
    split(MIN_BESIDE).unwrap();
    let mut bios = m.clone();
    bios.firmware = Firmware::Bios;
    assert!(build(&choice(&bios, WIN, beside(), false), &bios).unwrap_err().contains("UEFI"));
}

#[test]
fn rule6_a_locked_disk_keeps_boot_outside() {
    for firmware in [Firmware::Uefi64, Firmware::Uefi32, Firmware::Bios] {
        let mut m = machine();
        m.firmware = firmware;
        let plan = build(&choice(&m, EMPTY, Mode::Erase, true), &m).unwrap();
        let locked: Vec<&str> = plan.steps.iter().filter_map(|s| match s { Step::LuksFormat { device } => Some(device.as_str()), _ => None }).collect();
        assert_eq!(locked, [plan.layout.root.as_str()]);
        let boot = plan.layout.boot.clone().or(plan.layout.esp.clone()).unwrap();
        assert_ne!(boot, plan.layout.root);
        invariants(&plan, &m.disks[1]).unwrap();
    }
}

#[test]
fn rule6_passwords_are_not_in_the_choice_or_plan() {
    let m = machine();
    let plan = build(&choice(&m, EMPTY, Mode::Erase, true), &m).unwrap();
    let text = serde_json::to_string(&plan).unwrap();
    assert!(!text.contains("password") && !text.contains("stillwater"));
    // A choice with a password smuggled in is not even read.
    let mut v = serde_json::to_value(&plan.choice).unwrap();
    v["password"] = "stillwater9".into();
    assert!(serde_json::from_value::<crucible_core::choice::Choice>(v).is_err());

    assert_eq!(format!("{:?}", recovery_key().unwrap()), "***");
    let key = recovery_key().unwrap();
    assert_eq!(key.expose().len(), 39);
    assert!(key.expose().split('-').all(|g| g.len() == 4 && g.chars().all(|c| "23456789ABCDEFGHJKLMNPQRSTUVWXYZ".contains(c))));
    assert_ne!(key.expose(), recovery_key().unwrap().expose());
    let us = Keyboard { layout: "us".into(), variant: String::new() };
    assert!(password_problem("short", false, &us).is_some());
    // Signs the unlock screen could type differently on that keyboard.
    let de = Keyboard { layout: "de".into(), variant: String::new() };
    assert!(password_problem("Yz-zy:#?~9", true, &de).unwrap().contains('~'));
    assert!(password_problem("Yz-zy:#?~9", false, &de).is_none());
    assert!(password_problem("Yz-zy:#?~9", true, &us).is_none());
    assert!(password_problem("Yz-zy:#/?9", true, &de).is_none());
    assert!(password_problem("pässwörter", false, &us).is_none());
    assert!(password_problem("pässwörter", true, &us).is_some());
    assert!(password_problem("still\nwater9", false, &us).is_some());
}

#[test]
fn rule9_each_kind_of_disk_and_firmware_gets_a_bootable_layout() {
    for (path, p2) in [("/dev/nvme1n1", "/dev/nvme1n1p2"), ("/dev/mmcblk0", "/dev/mmcblk0p2"), ("/dev/sdc", "/dev/sdc2"), ("/dev/vda", "/dev/vda2")] {
        let mut m = machine();
        m.disks[1].path = path.into();
        let plan = build(&choice(&m, path, Mode::Erase, false), &m).unwrap();
        assert_eq!(plan.layout.root, p2);
        assert_eq!(plan.layout.esp_at, "/boot");
        assert_eq!(plan.layout.bios_disk, None);
        m.firmware = Firmware::Bios;
        let plan = build(&choice(&m, path, Mode::Erase, false), &m).unwrap();
        assert_eq!((plan.layout.bios_disk.as_deref(), plan.layout.esp.as_deref()), (Some(path), None));
    }
}

#[test]
fn small_and_odd_disks() {
    let json = r#"{"blockdevices":[
      {"path":"/dev/sda","type":"disk","size":500000000000,"model":"  Weird \"disk\"; rm -rf /\u202e\n x ","serial":null,"log-sec":512,"ro":false,"rm":false,
       "children":[{"path":"/dev/sda1","type":"part","size":1000,"start":2048,"parttype":"C12A7328-F81F-11D2-BA4B-00A0C93EC93B","mountpoints":[null]}]},
      {"path":"/dev/loop0","type":"disk","size":1}, {"path":"/dev/zram0","type":"disk","size":1}, {"path":"/dev/sr0","type":"rom","size":1},
      {"path":"/dev/mmcblk0boot0","type":"disk","size":4194304}, {"path":"/dev/../etc","type":"disk","size":1},
      {"path":"/dev/sdb","type":"disk","size":0,"model":"Card reader","rm":true}
    ]}"#;
    let disks = parse_lsblk(json).unwrap();
    assert_eq!(disks.iter().map(|d| d.path.as_str()).collect::<Vec<_>>(), ["/dev/sda", "/dev/sdb"]);
    assert_eq!(disks[0].parts[0].start, 2048 * 512);
    assert!(disks[0].parts[0].is_esp());
    assert_eq!(disks[0].name(), "Weird \"disk\"; rm -rf / x");
    assert_eq!(exclusion(&disks[1], &disks, &live_medium()), Some(Excluded::Empty));
    assert_eq!(clean("a\u{200f}b\tc", 40), "ab c");
}

#[test]
fn what_is_typed_is_checked() {
    let m = machine();
    type Change = fn(&mut crucible_core::choice::Choice);
    let cases: [Change; 9] = [
        |c| c.account.username = "root".into(),
        |c| c.account.username = "-rf".into(),
        |c| c.account.username = "Asha".into(),
        |c| c.account.full_name = "a:b".into(),
        |c| c.hostname = "a b".into(),
        |c| c.locale = "xx; reboot".into(),
        |c| c.timezone = "../../etc/shadow".into(),
        |c| c.keyboard.layout = "xx".into(),
        |c| c.account.full_name = "  ".into(),
    ];
    for change in cases {
        let mut c = choice(&m, EMPTY, Mode::Erase, false);
        change(&mut c);
        assert!(build(&c, &m).is_err(), "{c:?}");
    }
}

fn own(root: &str, esp: Option<&str>, boot: Option<&str>, home: Option<(&str, bool)>) -> Mode {
    Mode::Own { root: root.into(), esp: esp.map(Into::into), boot: boot.map(Into::into), home: home.map(|(p, format)| Home { part: p.into(), format }) }
}

#[test]
fn own_partitions_only_what_was_chosen_changes() {
    let mut m = machine();
    m.disks.push(linux_disk());
    let mode = own("/dev/sdb2", Some("/dev/sdb1"), None, Some(("/dev/sdb3", false)));
    let plan = build(&choice(&m, "/dev/sdb", mode, false), &m).unwrap();
    let formatted: Vec<&str> = plan.steps.iter().filter_map(|s| match s { Step::Format { device, .. } => Some(device.as_str()), _ => None }).collect();
    assert_eq!(formatted, ["/dev/sdb2"]);
    assert_eq!(plan.layout.home.as_deref(), Some("/dev/sdb3"));
    let s = summary(&plan);
    assert!(s.loss_more.contains("sdb2") && !s.loss_more.contains("sdb3"), "{}", s.loss_more);
    invariants(&plan, m.disks.last().unwrap()).unwrap();

    let refused = [
        (own("/dev/sdb2", None, None, None), false, "EFI"),
        (own("/dev/sdb1", Some("/dev/sdb1"), None, None), false, "one thing"),
        (own("/dev/sdb4", Some("/dev/sdb1"), None, None), false, "25 GB"),
        (own("/dev/nvme0n1p3", Some("/dev/sdb1"), None, None), false, "isn't a partition"),
        (own("/dev/sdb2", Some("/dev/sdb3"), None, None), false, "EFI System"),
        (own("/dev/sdb2", Some("/dev/sdb1"), None, None), true, "/boot"),
        (own("/dev/sdb2", Some("/dev/sdb1"), Some("/dev/sdb4"), Some(("/dev/sdb3", false))), true, "would not be locked"),
        (own("/dev/sdb2", Some("/dev/sdb1"), None, Some(("/dev/sdb4", false))), false, "can be kept"),
    ];
    for (mode, encrypt, say) in refused {
        let err = build(&choice(&m, "/dev/sdb", mode.clone(), encrypt), &m).unwrap_err();
        assert!(err.contains(say), "{mode:?}: {err}");
    }
    let locked = build(&choice(&m, "/dev/sdb", own("/dev/sdb2", Some("/dev/sdb1"), Some("/dev/sdb4"), None), true), &m).unwrap();
    invariants(&locked, m.disks.last().unwrap()).unwrap();

    m.firmware = Firmware::Bios;
    let err = build(&choice(&m, "/dev/sdb", own("/dev/sdb2", None, None, None), false), &m).unwrap_err();
    assert!(err.contains("BIOS boot"), "{err}");
}

#[test]
fn the_choice_the_screens_send_is_understood() {
    // The screens' own test holds them to this file (test/setup_test.dart).
    let sent: Vec<crucible_core::choice::Choice> = serde_json::from_str(include_str!("choices.json")).unwrap();
    assert_eq!(sent.len(), 3);
}

/// The empty disk and a second one, each with one partition of `fstype`.
fn with_members(fstype: &str, uuids: [&str; 2]) -> Machine {
    let mut m = machine();
    for (path, uuid) in [("/dev/nvme1n1", uuids[0]), ("/dev/sdc", uuids[1])] {
        let mut d = blank(path, if path == "/dev/sdc" { "WD Red" } else { "Crucial P3" }, 500 * GB);
        d.table = "gpt".into();
        let mut p = part(&d.part_path(1), 1, MIB, 400 * GB, GUID_LINUX, fstype);
        p.uuid = uuid.into();
        d.parts = vec![p];
        match m.disks.iter().position(|x| x.path == path) {
            Some(i) => m.disks[i] = d,
            None => m.disks.push(d),
        }
    }
    m
}

#[test]
fn a_set_that_reaches_another_disk_is_named_before_erasing() {
    for (fstype, what) in [("zfs_member", "a ZFS pool"), ("linux_raid_member", "a RAID set"), ("btrfs", "a btrfs file system"), ("isw_raid_member", "a RAID set")] {
        let m = with_members(fstype, ["same", "same"]);
        let plan = build(&choice(&m, "/dev/nvme1n1", Mode::Erase, false), &m).unwrap();
        let loss = summary(&plan).loss_more;
        assert!(loss.contains(&format!("nvme1n1p1 is part of {what} that also uses WD Red (500 GB)")), "{fstype}: {loss}");
        assert!(loss.contains(&format!("Part of {what}")), "{loss}");
        // The same in "set it up myself", for the partition chosen to erase.
        let mut m = with_members(fstype, ["same", "same"]);
        m.disks.push(linux_disk());
        let mut other = part("/dev/sdb5", 5, 310 * GB, 50 * GB, GUID_LINUX, fstype);
        other.uuid = "same".into();
        m.disks.last_mut().unwrap().parts.push(other);
        let own = Mode::Own { root: "/dev/sdb5".into(), esp: Some("/dev/sdb1".into()), boot: None, home: None };
        let loss = summary(&build(&choice(&m, "/dev/sdb", own, false), &m).unwrap()).loss_more;
        assert!(loss.contains("sdb5 is part of") && loss.contains("WD Red") && loss.contains("Crucial P3"), "{loss}");
    }
}

#[test]
fn a_set_whose_members_cant_be_matched_is_refused_when_another_disk_has_one() {
    for fstype in ["LVM2_member", "bcache"] {
        let m = with_members(fstype, ["one", "two"]);
        let refused = build(&choice(&m, "/dev/nvme1n1", Mode::Erase, false), &m).unwrap_err();
        assert!(refused.contains("WD Red") && refused.contains("can't tell whether they belong together"), "{fstype}: {refused}");
        // Alone on this computer it is erased, with the warning.
        let mut alone = m.clone();
        alone.disks.retain(|d| d.path != "/dev/sdc");
        let loss = summary(&build(&choice(&alone, "/dev/nvme1n1", Mode::Erase, false), &alone).unwrap()).loss_more;
        assert!(loss.contains("may also use disks that aren't connected"), "{loss}");
    }
    // A RAID member with no UUID can't be matched either.
    let m = with_members("linux_raid_member", ["", ""]);
    assert!(build(&choice(&m, "/dev/nvme1n1", Mode::Erase, false), &m).is_err());
}

#[test]
fn an_ordinary_btrfs_partition_is_not_called_a_set() {
    let m = with_members("btrfs", ["one", "two"]);
    let plan = build(&choice(&m, "/dev/nvme1n1", Mode::Erase, false), &m).unwrap();
    assert!(plan.spans.is_empty());
    assert!(summary(&plan).loss_more.contains("Linux files (btrfs)"));
}

/// Whatever is formatted or wiped that was there before has an "erase" effect,
/// in every mode, on every invented computer.
#[test]
fn nothing_that_was_there_is_formatted_without_being_named() {
    let mut blank_esp = machine();
    let mut linux = linux_disk();
    linux.parts[0].fstype.clear();
    blank_esp.disks.push(linux);
    let mut full = machine();
    full.disks.push(linux_disk());
    let sets = with_members("zfs_member", ["same", "same"]);
    let mut built = 0;
    for m in [machine(), blank_esp, full, sets] {
        for disk in &m.disks {
            let mut modes = vec![Mode::Erase, beside()];
            let paths: Vec<Option<String>> = std::iter::once(None).chain(disk.parts.iter().map(|p| Some(p.path.clone()))).collect();
            for root in disk.parts.iter().map(|p| p.path.clone()) {
                for esp in &paths {
                    for boot in &paths {
                        for home in &paths {
                            for format in [false, true] {
                                let home = home.clone().map(|part| Home { part, format });
                                modes.push(Mode::Own { root: root.clone(), esp: esp.clone(), boot: boot.clone(), home });
                            }
                        }
                    }
                }
            }
            for mode in modes {
                for encrypt in [false, true] {
                    let Ok(plan) = build(&choice(&m, &disk.path, mode.clone(), encrypt), &m) else { continue };
                    built += 1;
                    for step in &plan.steps {
                        let written = match step {
                            Step::Format { device, .. } | Step::LuksFormat { device } => vec![device.clone()],
                            Step::WipeDisk { partitions, .. } => partitions.clone(),
                            _ => Vec::new(),
                        };
                        for device in written.iter().filter(|d| disk.part(d).is_some()) {
                            // A new partition of the same name, beside Windows, is not an old one.
                            assert!(plan.effects.iter().any(|e| e.device == *device && e.what == What::Erase), "{mode:?}: {device}");
                        }
                    }
                    invariants(&plan, disk).unwrap();
                }
            }
        }
    }
    assert!(built > 50, "{built}");
}

#[test]
fn an_unreadable_efi_partition_is_named_as_erased() {
    let mut m = machine();
    let mut linux = linux_disk();
    linux.parts[0].fstype.clear();
    m.disks.push(linux);
    let own = Mode::Own { root: "/dev/sdb2".into(), esp: Some("/dev/sdb1".into()), boot: None, home: None };
    let mut plan = build(&choice(&m, "/dev/sdb", own, false), &m).unwrap();
    let s = summary(&plan);
    assert!(s.destructive && s.loss_more.contains("An EFI partition that can't be read (sdb1"), "{}", s.loss_more);
    assert_eq!(s.button, "Erase and install");
    // And a plan that formats it while calling it reused is refused.
    plan.effects.iter_mut().find(|e| e.device == "/dev/sdb1").unwrap().what = What::Reuse;
    assert!(invariants(&plan, m.disks.last().unwrap()).is_err());
}

#[test]
fn an_old_plan_without_groups_is_still_read() {
    let sent = include_str!("choices.json");
    let mut first: serde_json::Value = serde_json::from_str::<Vec<serde_json::Value>>(sent).unwrap().remove(0);
    first.as_object_mut().unwrap().remove("groups");
    let c: crucible_core::choice::Choice = serde_json::from_value(first).unwrap();
    assert!(c.groups.is_empty() && !serde_json::to_string(&c).unwrap().contains("groups"));
}

#[test]
fn the_shipped_group_list_is_one_setup_takes() {
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join("shipped-groups");
    let shipped = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../packages/forge-groups/groups.json");
    std::fs::create_dir_all(dir.join("usr/share/forge")).unwrap();
    std::fs::copy(shipped, dir.join(crucible_core::groups::FILE)).unwrap();
    let ids: Vec<String> = ["gaming", "developer", "office", "ai", "brave", "asian-fonts"].map(String::from).to_vec();
    let found = crucible_core::groups::chosen(&dir, &ids).unwrap();
    assert_eq!(found.len(), 6);
    let fact = crucible_core::summary::programs(&found);
    assert!(fact.value.starts_with("Gaming, Developer, Office"), "{}", fact.value);
    assert_eq!(crucible_core::summary::programs(&[]).value, "None to download");
}
