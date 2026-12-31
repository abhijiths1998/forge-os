//! Invented computers. Nothing here looks at, or writes to, a real disk.

#![allow(dead_code)]

use crucible_core::choice::{Account, Choice, Keyboard, Mode};
use crucible_core::disk::{Disk, GUID_ESP, GUID_LINUX, Medium, Part};
use crucible_core::facts::{Ntfs, Shrink};
use crucible_core::plan::{Firmware, Machine};
use crucible_core::{GB, MIB};

pub const WINDOWS_GUID: &str = "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7";

pub fn part(path: &str, number: u32, start: u64, size: u64, kind: &str, fstype: &str) -> Part {
    Part {
        path: path.into(),
        number,
        start,
        size,
        kind: kind.into(),
        partuuid: format!("{number:08x}-aaaa"),
        fstype: fstype.into(),
        uuid: format!("{number:08x}-bbbb"),
        ..Part::default()
    }
}

pub fn blank(path: &str, model: &str, size: u64) -> Disk {
    Disk { path: path.into(), model: model.into(), serial: format!("SER-{model}"), size, sector: 512, tran: "nvme".into(), ..Disk::default() }
}

/// A 1 TB disk as Windows leaves it: EFI, the reserved sliver, C:, recovery.
pub fn windows_disk() -> Disk {
    let mut d = blank("/dev/nvme0n1", "Samsung SSD 990", 1000 * GB);
    d.table = "gpt".into();
    d.table_id = "11111111-2222".into();
    let esp = 100 * MIB;
    let c_start = MIB + esp + 16 * MIB;
    d.parts = vec![
        part("/dev/nvme0n1p1", 1, MIB, esp, GUID_ESP, "vfat"),
        part("/dev/nvme0n1p2", 2, MIB + esp, 16 * MIB, "e3c9e316-0b5c-4db8-817d-f92df00215ae", ""),
        part("/dev/nvme0n1p3", 3, c_start, 900 * GB / MIB * MIB, WINDOWS_GUID, "ntfs"),
        part("/dev/nvme0n1p4", 4, c_start + 900 * GB / MIB * MIB, 800 * MIB, "de94bba4-06d1-4d40-a16a-bfd50179d6ac", "ntfs"),
    ];
    d
}

pub fn stick() -> Disk {
    let mut d = blank("/dev/sda", "USB Stick", 32 * GB);
    d.tran = "usb".into();
    d.removable = true;
    d.table = "dos".into();
    let mut p = part("/dev/sda1", 1, MIB, 6 * GB, "0x0", "iso9660");
    p.label = "FORGE_202611".into();
    p.uuid = "2026-11-14-10-42-00-00".into();
    d.parts = vec![p];
    d
}

pub fn live_medium() -> Medium {
    Medium::from_cmdline("archisobasedir=forge archisosearchuuid=2026-11-14-10-42-00-00")
}

pub fn facts(shrink: Shrink) -> Vec<Ntfs> {
    vec![
        Ntfs { part: "/dev/nvme0n1p3".into(), windows: true, shrink },
        Ntfs { part: "/dev/nvme0n1p4".into(), windows: false, shrink: Shrink::Failed { why: "no Windows on it".into() } },
    ]
}

pub fn machine() -> Machine {
    let empty = blank("/dev/nvme1n1", "Crucial P3", 500 * GB);
    Machine {
        firmware: Firmware::Uefi64,
        medium: live_medium(),
        disks: vec![windows_disk(), empty, stick()],
        ntfs: facts(Shrink::Possible { keep: 200 * GB }),
        secure_boot: false,
        taken: ["root", "power", "input", "kvm", "tss", "alpm", "uucp"].map(String::from).to_vec(),
    }
}

pub fn choice(machine: &Machine, path: &str, mode: Mode, encrypt: bool) -> Choice {
    let disk = machine.disks.iter().find(|d| d.path == path).expect("disk");
    Choice {
        disk: disk.id(),
        mode,
        encrypt,
        account: Account { full_name: "Asha Rao".into(), username: "asha".into() },
        hostname: "forge-laptop".into(),
        locale: "en_IN.UTF-8".into(),
        timezone: "Asia/Kolkata".into(),
        keyboard: Keyboard { layout: "us".into(), variant: String::new() },
        tier: String::new(),
        groups: Vec::new(),
    }
}

/// A Linux disk with partitions for "Set it up myself".
pub fn linux_disk() -> Disk {
    let mut d = blank("/dev/sdb", "Old SSD", 500 * GB);
    d.tran = "sata".into();
    d.table = "gpt".into();
    d.parts = vec![
        part("/dev/sdb1", 1, MIB, GB, GUID_ESP, "vfat"),
        part("/dev/sdb2", 2, 2 * GB, 100 * GB, GUID_LINUX, "ext4"),
        part("/dev/sdb3", 3, 103 * GB, 200 * GB, GUID_LINUX, "ext4"),
        part("/dev/sdb4", 4, 304 * GB, 2 * GB, GUID_LINUX, ""),
    ];
    d
}
