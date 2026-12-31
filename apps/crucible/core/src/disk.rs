//! The disks, as lsblk and sysfs describe them, and which of them may be
//! touched at all (safety rules 2 and 3). Nothing here writes anything.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::{MIN_DISK, clean, size_text};

pub const LSBLK_COLUMNS: &str = "NAME,PATH,TYPE,SIZE,MODEL,SERIAL,RO,RM,TRAN,PTTYPE,PTUUID,PARTTYPE,PARTUUID,PARTLABEL,PARTN,FSTYPE,LABEL,UUID,MOUNTPOINTS,START,LOG-SEC";

pub const GUID_ESP: &str = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b";
pub const GUID_BASIC_DATA: &str = "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7";
pub const GUID_LINUX: &str = "0fc63daf-8483-4772-8e79-3d69d8477de4";
pub const GUID_LUKS: &str = "ca7d7ccb-63ed-4c53-861c-1742536059cc";
pub const GUID_BIOS_BOOT: &str = "21686148-6449-6e6f-744e-656564454649";
pub const GUID_XBOOTLDR: &str = "bc13c2ff-59e6-4262-a352-b275fd6f7172";

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Part {
    pub path: String,
    pub number: u32,
    /// Bytes from the start of the disk.
    pub start: u64,
    pub size: u64,
    /// GPT type GUID, or "0x.." on an MBR disk. Lower case.
    pub kind: String,
    pub partuuid: String,
    pub partlabel: String,
    pub fstype: String,
    pub label: String,
    pub uuid: String,
    pub mountpoints: Vec<String>,
    /// Something is open on top of it (LUKS, LVM, RAID, Ventoy).
    pub held: bool,
}

impl Part {
    pub fn is_esp(&self) -> bool {
        self.kind == GUID_ESP || self.kind == "0xef"
    }

    /// An MBR extended partition: a container, never a target.
    pub fn is_container(&self) -> bool {
        matches!(self.kind.as_str(), "0x5" | "0xf" | "0x85")
    }

    pub fn end(&self) -> u64 {
        self.start + self.size
    }
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
pub struct Disk {
    pub path: String,
    pub model: String,
    pub serial: String,
    pub size: u64,
    /// Logical sector size.
    pub sector: u64,
    pub ro: bool,
    pub removable: bool,
    pub tran: String,
    /// "gpt", "dos" or "".
    pub table: String,
    pub table_id: String,
    /// A file system written over the whole disk, without a table.
    pub fstype: String,
    pub label: String,
    pub uuid: String,
    pub mountpoints: Vec<String>,
    pub held: bool,
    pub parts: Vec<Part>,
}

/// What names a disk (safety rule 2). `path` is only where it was last seen.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct DiskId {
    pub path: String,
    pub model: String,
    pub serial: String,
    pub size: u64,
    pub table_hash: String,
}

impl Disk {
    /// A digest of everything about the partition table and what is on it.
    pub fn table_hash(&self) -> String {
        let mut h = Sha256::new();
        let mut put = |s: &str| {
            h.update((s.len() as u64).to_le_bytes());
            h.update(s.as_bytes());
        };
        for s in [&self.table, &self.table_id, &self.fstype, &self.uuid, &self.label] {
            put(s);
        }
        let mut parts: Vec<&Part> = self.parts.iter().collect();
        parts.sort_by_key(|p| p.start);
        for p in parts {
            for s in [&p.number.to_string(), &p.start.to_string(), &p.size.to_string(), &p.kind, &p.partuuid, &p.partlabel, &p.fstype, &p.uuid, &p.label] {
                put(s);
            }
        }
        h.finalize().iter().map(|b| format!("{b:02x}")).collect()
    }

    pub fn id(&self) -> DiskId {
        DiskId {
            path: self.path.clone(),
            model: self.model.clone(),
            serial: self.serial.clone(),
            size: self.size,
            table_hash: self.table_hash(),
        }
    }

    /// The model as shown to people.
    pub fn name(&self) -> String {
        let m = clean(&self.model, 40);
        if !m.is_empty() {
            m
        } else if self.tran == "mmc" || self.path.contains("mmcblk") {
            "Built-in storage".into()
        } else if self.path.starts_with("/dev/vd") {
            "Virtual disk".into()
        } else {
            "Unnamed disk".into()
        }
    }

    pub fn part(&self, path: &str) -> Option<&Part> {
        self.parts.iter().find(|p| p.path == path)
    }

    /// The device node of partition `n`: sda2, but nvme0n1p2 and mmcblk0p2.
    pub fn part_path(&self, n: u32) -> String {
        if self.path.ends_with(|c: char| c.is_ascii_digit()) { format!("{}p{n}", self.path) } else { format!("{}{n}", self.path) }
    }
}

/// A device node name we are willing to hand to a tool.
pub fn safe_device(path: &str) -> bool {
    path.strip_prefix("/dev/").is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_alphanumeric()))
}

/// How the live system was started, to find the stick it came from.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Medium {
    /// Devices mounted under /run/archiso.
    pub sources: Vec<String>,
    /// archisosearchuuid=
    pub uuid: String,
    /// archisolabel=
    pub label: String,
    /// archisodevice= / img_dev=, when it is a plain path.
    pub device: String,
}

impl Medium {
    pub fn from_cmdline(cmdline: &str) -> Medium {
        let mut m = Medium::default();
        for word in cmdline.split_whitespace() {
            let Some((k, v)) = word.split_once('=') else { continue };
            match k {
                "archisosearchuuid" => m.uuid = v.into(),
                "archisolabel" => m.label = v.into(),
                "archisodevice" | "img_dev" => {
                    if let Some(u) = v.strip_prefix("UUID=") {
                        m.uuid = u.into();
                    } else if let Some(l) = v.strip_prefix("LABEL=") {
                        m.label = l.into();
                    } else if let Some(l) = v.strip_prefix("/dev/disk/by-label/") {
                        m.label = l.into();
                    } else if let Some(u) = v.strip_prefix("/dev/disk/by-uuid/") {
                        m.uuid = u.into();
                    } else {
                        m.device = v.into();
                    }
                }
                _ => {}
            }
        }
        m
    }

    fn matches(&self, path: &str, fstype: &str, label: &str, uuid: &str, mounts: &[String]) -> bool {
        self.sources.iter().any(|s| s == path)
            || (!self.device.is_empty() && self.device == path)
            || (!self.uuid.is_empty() && self.uuid == uuid)
            || (!self.label.is_empty() && self.label == label)
            // An installer image: ours whatever the command line says.
            || (fstype == "iso9660" && (label.starts_with("FORGE_") || label.starts_with("ARCH_")))
            || label == "Ventoy"
            || label == "VTOYEFI"
            || mounts.iter().any(|m| m.starts_with("/run/archiso"))
    }

    /// Whether this disk carries the live system.
    pub fn is_on(&self, d: &Disk) -> bool {
        self.matches(&d.path, &d.fstype, &d.label, &d.uuid, &d.mountpoints)
            || d.parts.iter().any(|p| self.matches(&p.path, &p.fstype, &p.label, &p.uuid, &p.mountpoints))
    }
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Excluded {
    BootMedium,
    /// The stick could not be told apart, so no removable or USB disk is offered.
    MaybeBootMedium,
    ReadOnly,
    Mounted,
    InUse,
    Empty,
    TooSmall,
}

impl Excluded {
    pub fn words(self) -> &'static str {
        match self {
            Excluded::BootMedium => "It is the stick this system started from.",
            Excluded::MaybeBootMedium => "It could be the stick this system started from.",
            Excluded::ReadOnly => "It can only be read.",
            Excluded::Mounted => "Something on it is open (mounted). Eject it first.",
            Excluded::InUse => "It is in use. Close what is using it first.",
            Excluded::Empty => "There is no disk in it.",
            Excluded::TooSmall => "It is too small: 25 GB are needed.",
        }
    }
}

/// Why `disk` must not be offered, if it mustn't.
pub fn exclusion(disk: &Disk, all: &[Disk], medium: &Medium) -> Option<Excluded> {
    if disk.size == 0 {
        return Some(Excluded::Empty);
    }
    if medium.is_on(disk) {
        return Some(Excluded::BootMedium);
    }
    if !all.iter().any(|d| medium.is_on(d)) && (disk.removable || disk.tran == "usb") {
        return Some(Excluded::MaybeBootMedium);
    }
    if disk.ro {
        return Some(Excluded::ReadOnly);
    }
    // A file system spread over several disks shows its mount point on one of
    // them only, so the others are found by its UUID.
    let mounted: HashSet<&str> = all
        .iter()
        .flat_map(|d| {
            std::iter::once((&d.uuid, !d.mountpoints.is_empty())).chain(d.parts.iter().map(|p| (&p.uuid, !p.mountpoints.is_empty())))
        })
        .filter(|(u, m)| *m && !u.is_empty())
        .map(|(u, _)| u.as_str())
        .collect();
    if !disk.mountpoints.is_empty()
        || mounted.contains(disk.uuid.as_str())
        || disk.parts.iter().any(|p| !p.mountpoints.is_empty() || mounted.contains(p.uuid.as_str()))
    {
        return Some(Excluded::Mounted);
    }
    if disk.held || disk.parts.iter().any(|p| p.held) {
        return Some(Excluded::InUse);
    }
    (disk.size < MIN_DISK).then_some(Excluded::TooSmall)
}

/// The sort of set a file system makes its device a member of, if it does.
/// A set can stretch over several disks.
pub fn set_kind(fstype: &str) -> Option<&'static str> {
    match fstype {
        "LVM2_member" => Some("an LVM volume group"),
        "zfs_member" => Some("a ZFS pool"),
        "bcache" => Some("a bcache pair"),
        "btrfs" => Some("a btrfs file system"),
        t if t.ends_with("_raid_member") => Some("a RAID set"),
        _ => None,
    }
}

/// lsblk gives every member of such a set the same UUID. The others (LVM,
/// bcache) get one each, so which belong together can't be read from it.
fn members_share_uuid(fstype: &str) -> bool {
    fstype == "btrfs" || fstype == "zfs_member" || fstype.ends_with("_raid_member")
}

struct Member<'a> {
    disk: &'a Disk,
    device: &'a str,
    fstype: &'a str,
    uuid: &'a str,
}

fn members(all: &[Disk]) -> Vec<Member<'_>> {
    all.iter()
        .flat_map(|d| {
            std::iter::once(Member { disk: d, device: &d.path, fstype: &d.fstype, uuid: &d.uuid })
                .chain(d.parts.iter().map(move |p| Member { disk: d, device: &p.path, fstype: &p.fstype, uuid: &p.uuid }))
        })
        .filter(|m| set_kind(m.fstype).is_some())
        .collect()
}

/// One btrfs on one device is an ordinary file system, not a set.
pub fn is_set_member(fstype: &str, uuid: &str, all: &[Disk]) -> bool {
    set_kind(fstype).is_some() && (fstype != "btrfs" || members(all).iter().filter(|m| m.fstype == fstype && m.uuid == uuid).count() > 1)
}

/// What erasing `erased` (device paths on `disk`) would do to sets those
/// devices belong to: sentences for the last check, or why it must not be done.
pub fn set_losses(disk: &Disk, erased: &[&str], all: &[Disk]) -> Result<Vec<String>, String> {
    let short = |d: &str| clean(d.trim_start_matches("/dev/"), 20);
    let members = members(all);
    let mut seen: HashSet<(&str, &str)> = HashSet::new();
    let mut losses = Vec::new();
    for m in members.iter().filter(|m| m.disk.path == disk.path && erased.contains(&m.device)) {
        if !is_set_member(m.fstype, m.uuid, all) {
            continue;
        }
        let what = set_kind(m.fstype).unwrap_or_default();
        let grouped = members_share_uuid(m.fstype) && !m.uuid.is_empty();
        if !grouped {
            if let Some(o) = members.iter().find(|o| o.fstype == m.fstype && o.disk.path != disk.path) {
                return Err(format!(
                    "{} is part of {what}, and so is something on {} ({}). Setup can't tell whether they belong together, so it won't erase it: that could destroy what is on both. Choose something else, or take it out of the set yourself first.",
                    short(m.device),
                    o.disk.name(),
                    size_text(o.disk.size)
                ));
            }
        } else if !seen.insert((m.fstype, m.uuid)) {
            continue;
        }
        let mut others: Vec<String> = Vec::new();
        if grouped {
            for o in members.iter().filter(|o| o.fstype == m.fstype && o.uuid == m.uuid && !erased.contains(&o.device)) {
                let name = if o.disk.path == disk.path { format!("{} on this disk", short(o.device)) } else { format!("{} ({})", o.disk.name(), size_text(o.disk.size)) };
                if !others.contains(&name) {
                    others.push(name);
                }
            }
        }
        let dev = short(m.device);
        losses.push(if !others.is_empty() {
            format!("{dev} is part of {what} that also uses {}. Erasing it can destroy what is kept across them.", others.join(" and "))
        } else if m.fstype == "btrfs" {
            continue;
        } else {
            format!("{dev} is part of {what}. It may also use disks that aren't connected now; what is kept across them would be lost.")
        });
    }
    Ok(losses)
}

fn text(v: &Value, key: &str) -> String {
    match &v[key] {
        Value::String(s) => s.trim().to_string(),
        Value::Number(n) => n.to_string(),
        _ => String::new(),
    }
}

fn number(v: &Value, key: &str) -> u64 {
    match &v[key] {
        Value::Number(n) => n.as_u64().unwrap_or(0),
        Value::String(s) => s.parse().unwrap_or(0),
        _ => 0,
    }
}

fn flag(v: &Value, key: &str) -> bool {
    match &v[key] {
        Value::Bool(b) => *b,
        Value::String(s) => s == "1",
        _ => false,
    }
}

fn mounts(v: &Value) -> Vec<String> {
    v["mountpoints"].as_array().map(|a| a.iter().filter_map(|m| m.as_str()).map(str::to_string).collect()).unwrap_or_default()
}

fn children(v: &Value) -> &[Value] {
    v["children"].as_array().map(Vec::as_slice).unwrap_or(&[])
}

/// The real disks in `lsblk -J -b -o LSBLK_COLUMNS`. Loop, RAM, optical and
/// eMMC boot areas are not disks to install on and don't appear.
pub fn parse_lsblk(json: &str) -> Result<Vec<Disk>, String> {
    let root: Value = serde_json::from_str(json).map_err(|e| format!("lsblk: {e}"))?;
    let devices = root["blockdevices"].as_array().ok_or("lsblk: no block devices")?;
    let mut disks = Vec::new();
    for d in devices {
        let path = text(d, "path");
        let name = path.trim_start_matches("/dev/");
        if text(d, "type") != "disk"
            || !safe_device(&path)
            || ["zram", "ram", "loop", "fd", "sr", "nbd", "zd"].iter().any(|p| name.starts_with(p))
            || (name.starts_with("mmcblk") && (name.contains("boot") || name.contains("rpmb")))
        {
            continue;
        }
        let mut disk = Disk {
            path,
            model: text(d, "model"),
            serial: text(d, "serial"),
            size: number(d, "size"),
            sector: number(d, "log-sec").max(512),
            ro: flag(d, "ro"),
            removable: flag(d, "rm"),
            tran: text(d, "tran"),
            table: text(d, "pttype"),
            table_id: text(d, "ptuuid"),
            fstype: text(d, "fstype"),
            label: text(d, "label"),
            uuid: text(d, "uuid"),
            mountpoints: mounts(d),
            held: false,
            parts: Vec::new(),
        };
        for c in children(d) {
            if text(c, "type") != "part" {
                disk.held = true;
                continue;
            }
            let path = text(c, "path");
            if !safe_device(&path) {
                return Err("lsblk: a partition with an unusable name".into());
            }
            let mut number_ = number(c, "partn") as u32;
            if number_ == 0 {
                let digits: String = path.chars().rev().take_while(char::is_ascii_digit).collect();
                number_ = digits.chars().rev().collect::<String>().parse().unwrap_or(0);
            }
            disk.parts.push(Part {
                path,
                number: number_,
                // lsblk counts START in 512-byte units whatever the disk's are.
                start: number(c, "start") * 512,
                size: number(c, "size"),
                kind: text(c, "parttype").to_lowercase(),
                partuuid: text(c, "partuuid"),
                partlabel: text(c, "partlabel"),
                fstype: text(c, "fstype"),
                label: text(c, "label"),
                uuid: text(c, "uuid"),
                mountpoints: mounts(c),
                held: !children(c).is_empty(),
            });
        }
        disk.parts.sort_by_key(|p| p.start);
        disks.push(disk);
    }
    Ok(disks)
}
