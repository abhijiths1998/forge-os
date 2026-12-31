//! Turning a choice into ordered steps with exact devices, and checking a plan
//! (safety rules 1, 2, 3 and 5). Building a plan writes nothing.

use serde::{Deserialize, Serialize};

use crate::choice::{Choice, Home, Mode};
use crate::disk::{Disk, DiskId, GUID_BASIC_DATA, GUID_BIOS_BOOT, GUID_ESP, GUID_LINUX, GUID_LUKS, GUID_XBOOTLDR, Medium, Part, exclusion, is_set_member, safe_device, set_kind, set_losses};
use crate::facts::{Ntfs, Shrink, fs_size};
use crate::{BOOT_SIZE, ESP_SIZE, MIB, MIN_BESIDE, MIN_DISK, size_text};

pub const PLAN_VERSION: u32 = 1;
/// The open LUKS volume's name, in /dev/mapper.
pub const MAPPER: &str = "cryptroot";

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Firmware {
    Uefi64,
    Uefi32,
    Bios,
}

impl Firmware {
    pub fn is_uefi(self) -> bool {
        self != Firmware::Bios
    }
}

/// Everything found on the computer, which a plan is made from.
#[derive(Clone, Debug)]
pub struct Machine {
    pub firmware: Firmware,
    pub medium: Medium,
    pub disks: Vec<Disk>,
    /// What the NTFS partitions allow; empty until inspected.
    pub ntfs: Vec<Ntfs>,
    pub secure_boot: bool,
    /// User and group names the system being copied already has.
    pub taken: Vec<String>,
}

pub const SECURE_BOOT: &str = "Secure Boot is on. Forge OS's start-up files aren't signed, so this computer would refuse to start them. Restart, open the computer's own settings (often F2, F10, F12 or Del while it starts), turn Secure Boot off, save, and start from the Forge OS USB stick again. If Windows uses BitLocker, have its recovery key at hand before changing this.";

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Fs {
    Vfat,
    Ext4,
    Btrfs,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct NewPart {
    pub device: String,
    pub number: u32,
    /// Bytes.
    pub start: u64,
    pub size: u64,
    pub kind: String,
    pub name: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Step {
    /// Forget every signature on the disk and its partitions.
    WipeDisk { disk: String, partitions: Vec<String> },
    WriteTable { disk: String, partitions: Vec<NewPart> },
    TestShrinkNtfs { device: String, bytes: u64 },
    ShrinkNtfs { device: String, bytes: u64 },
    ShrinkPartition { disk: String, number: u32, device: String, start: u64, size: u64 },
    AddPartitions { disk: String, partitions: Vec<NewPart> },
    Format { device: String, fs: Fs, label: String },
    LuksFormat { device: String },
    LuksOpen { device: String },
    Subvolumes { device: String },
    MountTarget,
    CopySystem,
    Configure,
    CreateAccount { username: String },
    Bootloader,
    Verify,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum What {
    Keep,
    Erase,
    Shrink,
    /// The EFI partition: files are added, nothing is taken away.
    Reuse,
    New,
}

/// What happens to one stretch of the disk. The screens' words and bars are
/// made from these and nothing else (safety rule 4).
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Effect {
    pub what: What,
    pub device: String,
    /// "Windows", "a Linux partition", "Forge OS"...
    pub holds: String,
    pub start: u64,
    pub size: u64,
    pub new_size: u64,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Layout {
    /// The partition the system goes on; the LUKS volume when encrypted.
    pub root: String,
    pub boot: Option<String>,
    pub esp: Option<String>,
    /// "/boot" when the EFI partition is ours, "/efi" when it is shared.
    pub esp_at: String,
    pub home: Option<String>,
    /// The disk GRUB goes onto on a BIOS computer.
    pub bios_disk: Option<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Plan {
    pub version: u32,
    pub firmware: Firmware,
    pub choice: Choice,
    pub disk_name: String,
    pub disk_size: u64,
    pub steps: Vec<Step>,
    pub effects: Vec<Effect>,
    pub layout: Layout,
    /// What else erasing may take with it: sets that reach past this disk.
    pub spans: Vec<String>,
}

fn align_down(x: u64) -> u64 {
    x / MIB * MIB
}

/// The disk the choice named, if it is still exactly that disk (rule 2).
pub fn resolve<'a>(id: &DiskId, disks: &'a [Disk]) -> Result<&'a Disk, String> {
    match disks.iter().find(|d| d.path == id.path) {
        Some(d) if d.id() == *id => Ok(d),
        Some(_) => Err("The disk has changed since you chose it. Choose it again.".into()),
        None => Err("The disk you chose is no longer there. Choose again.".into()),
    }
}

fn holds(part: &Part, ntfs: &[Ntfs], set: bool) -> String {
    let windows = ntfs.iter().any(|n| n.part == part.path && n.windows);
    let kind = part.fstype.to_lowercase();
    if set && let Some(what) = set_kind(&part.fstype) {
        format!("Part of {what}")
    } else if windows {
        "Windows".into()
    } else if part.is_esp() && kind.is_empty() {
        "An EFI partition that can't be read".into()
    } else if part.is_esp() {
        "Start-up files".into()
    } else {
        match kind.as_str() {
            "ntfs" => "Files (NTFS)".into(),
            "bitlocker" => "A BitLocker volume".into(),
            "crypto_luks" => "An encrypted volume".into(),
            "ext4" | "ext3" | "ext2" | "btrfs" | "xfs" | "f2fs" => format!("Linux files ({kind})"),
            "vfat" | "exfat" => format!("Files ({kind})"),
            "swap" => "Swap space".into(),
            "" => "A partition of unknown kind".into(),
            _ => format!("Data ({})", crate::clean(&kind, 20)),
        }
    }
}

fn kept(p: &Part, ntfs: &[Ntfs], all: &[Disk], what: What) -> Effect {
    let set = is_set_member(&p.fstype, &p.uuid, all);
    Effect { what, device: p.path.clone(), holds: holds(p, ntfs, set), start: p.start, size: p.size, new_size: p.size }
}

fn new_effect(p: &NewPart, holds: &str) -> Effect {
    Effect { what: What::New, device: p.device.clone(), holds: holds.into(), start: p.start, size: p.size, new_size: p.size }
}

struct Draft<'a> {
    disk: &'a Disk,
    all: &'a [Disk],
    firmware: Firmware,
    encrypt: bool,
    steps: Vec<Step>,
    effects: Vec<Effect>,
    layout: Layout,
}

impl Draft<'_> {
    fn new_part(&self, number: u32, start: u64, size: u64, kind: &str, name: &str) -> NewPart {
        NewPart { device: self.disk.part_path(number), number, start, size, kind: kind.into(), name: name.into() }
    }

    fn format(&mut self, device: &str, fs: Fs, label: &str) {
        self.steps.push(Step::Format { device: device.into(), fs, label: label.into() });
    }

    /// The system's own partition: locked if asked, then btrfs and its subvolumes.
    fn root(&mut self, device: &str) {
        let inner = if self.encrypt {
            self.steps.push(Step::LuksFormat { device: device.into() });
            self.steps.push(Step::LuksOpen { device: device.into() });
            format!("/dev/mapper/{MAPPER}")
        } else {
            device.to_string()
        };
        self.format(&inner, Fs::Btrfs, "forge");
        self.steps.push(Step::Subvolumes { device: inner });
        self.layout.root = device.into();
    }

    fn erase(&mut self, ntfs: &[Ntfs]) -> Result<(), String> {
        let disk = self.disk;
        let end = align_down(disk.size - MIB);
        let mut at = MIB;
        let mut parts = Vec::new();
        if self.firmware.is_uefi() {
            parts.push(self.new_part(1, at, ESP_SIZE, GUID_ESP, "EFI"));
            at += ESP_SIZE;
        } else {
            parts.push(self.new_part(1, at, MIB, GUID_BIOS_BOOT, "bios"));
            at += MIB;
            if self.encrypt {
                parts.push(self.new_part(2, at, BOOT_SIZE, GUID_XBOOTLDR, "boot"));
                at += BOOT_SIZE;
            }
        }
        let number = parts.len() as u32 + 1;
        parts.push(self.new_part(number, at, end - at, if self.encrypt { GUID_LUKS } else { GUID_LINUX }, "forge"));

        for p in &disk.parts {
            self.effects.push(kept(p, ntfs, self.all, What::Erase));
        }
        if disk.parts.is_empty() && !disk.fstype.is_empty() {
            let holds = match set_kind(&disk.fstype).filter(|_| is_set_member(&disk.fstype, &disk.uuid, self.all)) {
                Some(what) => format!("Part of {what}"),
                None => format!("Files ({})", crate::clean(&disk.fstype, 20)),
            };
            self.effects.push(Effect { what: What::Erase, device: disk.path.clone(), holds, start: 0, size: disk.size, new_size: 0 });
        }
        self.steps.push(Step::WipeDisk { disk: disk.path.clone(), partitions: disk.parts.iter().map(|p| p.path.clone()).collect() });
        self.steps.push(Step::WriteTable { disk: disk.path.clone(), partitions: parts.clone() });
        for p in &parts {
            match p.name.as_str() {
                "EFI" => {
                    self.format(&p.device, Fs::Vfat, "EFI");
                    self.layout.esp = Some(p.device.clone());
                    self.layout.esp_at = "/boot".into();
                    self.effects.push(new_effect(p, "Start-up files"));
                }
                "boot" => {
                    self.format(&p.device, Fs::Ext4, "boot");
                    self.layout.boot = Some(p.device.clone());
                    self.effects.push(new_effect(p, "Start-up files"));
                }
                "forge" => {
                    self.root(&p.device);
                    self.effects.push(new_effect(p, "Forge OS"));
                }
                _ => {}
            }
        }
        if !self.firmware.is_uefi() {
            self.layout.bios_disk = Some(disk.path.clone());
        }
        Ok(())
    }

    fn beside(&mut self, ntfs: &[Ntfs], forge: u64) -> Result<(), String> {
        let disk = self.disk;
        if !self.firmware.is_uefi() {
            return Err("Beside Windows needs a computer that starts with UEFI. This one was started the old (BIOS) way.".into());
        }
        if disk.table != "gpt" {
            return Err("This disk has an old-style partition table, so Forge OS can't be put beside Windows on it.".into());
        }
        if disk.parts.iter().any(|p| p.fstype.eq_ignore_ascii_case("bitlocker")) {
            return Err(Shrink::Bitlocker.words().unwrap_or_default());
        }
        let esp = disk
            .parts
            .iter()
            .find(|p| p.is_esp() && p.fstype == "vfat")
            .ok_or("Windows' start-up (EFI) partition isn't on this disk, so it can't be shared.")?;
        let (win, facts) = disk
            .parts
            .iter()
            // Not on a dynamic disk, whose own list of volumes would be wrong.
            .filter(|p| p.fstype == "ntfs" && p.kind == GUID_BASIC_DATA)
            .filter_map(|p| ntfs.iter().find(|n| n.part == p.path && n.windows).map(|n| (p, n)))
            .max_by_key(|(p, _)| p.size)
            .ok_or("No Windows was found on this disk.")?;
        let keep = match &facts.shrink {
            Shrink::Possible { keep } => *keep,
            other => return Err(other.words().unwrap_or_default()),
        };
        if forge < MIN_BESIDE {
            return Err(format!("Forge OS needs at least {}.", size_text(MIN_BESIDE)));
        }
        // Never more than there is, then rounded up so that 60 GB stays 60 GB.
        let forge = forge.min(win.size).div_ceil(MIB) * MIB;
        let end = align_down(win.end());
        let new_end = align_down(end.saturating_sub(forge));
        let new_size = new_end.saturating_sub(win.start);
        if new_size < keep {
            return Err("Windows can't give that much space. Choose less for Forge OS.".into());
        }
        let used: Vec<u32> = disk.parts.iter().map(|p| p.number).collect();
        let mut free = (1..=128).filter(|n| !used.contains(n));
        let (Some(a), Some(b)) = (free.next(), free.next()) else {
            return Err("The disk has no room for more partitions.".into());
        };
        let boot = self.new_part(a, new_end, BOOT_SIZE, GUID_XBOOTLDR, "boot");
        let root = self.new_part(b, new_end + BOOT_SIZE, end - new_end - BOOT_SIZE, if self.encrypt { GUID_LUKS } else { GUID_LINUX }, "forge");

        for p in &disk.parts {
            let mut e = kept(p, ntfs, self.all, if p.path == esp.path { What::Reuse } else { What::Keep });
            if p.path == win.path {
                e.what = What::Shrink;
                e.new_size = new_size;
            }
            self.effects.push(e);
        }
        self.effects.push(new_effect(&boot, "Start-up files"));
        self.effects.push(new_effect(&root, "Forge OS"));

        let fs = fs_size(new_size);
        self.steps.extend([
            Step::TestShrinkNtfs { device: win.path.clone(), bytes: fs },
            Step::ShrinkNtfs { device: win.path.clone(), bytes: fs },
            Step::ShrinkPartition { disk: disk.path.clone(), number: win.number, device: win.path.clone(), start: win.start, size: new_size },
            Step::AddPartitions { disk: disk.path.clone(), partitions: vec![boot.clone(), root.clone()] },
        ]);
        self.format(&boot.device, Fs::Ext4, "boot");
        self.root(&root.device);
        self.layout.boot = Some(boot.device);
        self.layout.esp = Some(esp.path.clone());
        self.layout.esp_at = "/efi".into();
        Ok(())
    }

    fn own(&mut self, ntfs: &[Ntfs], root: &str, esp: Option<&str>, boot: Option<&str>, home: Option<&Home>) -> Result<(), String> {
        let disk = self.disk;
        let find = |path: &str| disk.part(path).filter(|p| !p.is_container()).ok_or_else(|| format!("{} isn't a partition of this disk.", crate::clean(path, 40)));
        let chosen: Vec<&str> = [Some(root), esp, boot, home.map(|h| h.part.as_str())].into_iter().flatten().collect();
        if (1..chosen.len()).any(|i| chosen[..i].contains(&chosen[i])) {
            return Err("Each partition can be used for one thing only.".into());
        }
        let root_part = find(root)?;
        if root_part.size < MIN_DISK {
            return Err("The partition for Forge OS needs at least 25 GB.".into());
        }
        if root_part.is_esp() {
            return Err("The EFI partition can't hold Forge OS.".into());
        }
        if self.firmware.is_uefi() {
            let esp = find(esp.ok_or("Choose the EFI partition.")?)?;
            if !esp.is_esp() || !(esp.fstype == "vfat" || esp.fstype.is_empty()) {
                return Err("The EFI partition must be of type “EFI System” and formatted FAT32.".into());
            }
            if esp.size < 64 * MIB {
                return Err("The EFI partition is too small.".into());
            }
        } else {
            if esp.is_some() {
                return Err("This computer starts without UEFI, so there is no EFI partition to use.".into());
            }
            if disk.table == "gpt" && !disk.parts.iter().any(|p| p.kind == GUID_BIOS_BOOT && !chosen.contains(&p.path.as_str())) {
                return Err("Make a 1 MB partition of type “BIOS boot” on this disk first; the computer needs it to start.".into());
            }
            if disk.table == "dos" && disk.parts.iter().any(|p| p.start < MIB / 2) {
                return Err("There is no gap before the first partition for the boot loader.".into());
            }
            if disk.table != "gpt" && disk.table != "dos" {
                return Err("This disk has no partition table. Make one first.".into());
            }
            self.layout.bios_disk = Some(disk.path.clone());
        }
        if let Some(b) = boot {
            let b = find(b)?;
            if b.is_esp() || b.size < 500 * 1_000_000 {
                return Err("The /boot partition needs at least 500 MB and can't be the EFI partition.".into());
            }
        } else if self.encrypt {
            return Err("A locked disk needs a separate /boot partition (at least 500 MB), which stays unlocked.".into());
        }
        if let Some(h) = home {
            if self.encrypt {
                return Err("A separate /home would not be locked with the disk. Turn the lock off, or don't use a separate /home.".into());
            }
            let p = find(&h.part)?;
            if p.is_esp() {
                return Err("The EFI partition can't be /home.".into());
            }
            if !h.format && !matches!(p.fstype.as_str(), "ext4" | "btrfs" | "xfs") {
                return Err("Only an ext4, btrfs or xfs /home can be kept.".into());
            }
        }

        for p in &disk.parts {
            let path = Some(p.path.as_str());
            // An EFI partition without a readable file system is formatted,
            // so it is erased and said to be, like any other.
            let unreadable_esp = path == esp && p.fstype.is_empty();
            let what = if path == Some(root) || path == boot || unreadable_esp || home.is_some_and(|h| h.format && h.part == p.path) {
                What::Erase
            } else if path == esp {
                What::Reuse
            } else {
                What::Keep
            };
            self.effects.push(kept(p, ntfs, self.all, what));
        }
        if let Some(e) = esp {
            if disk.part(e).is_some_and(|p| p.fstype.is_empty()) {
                self.format(e, Fs::Vfat, "EFI");
            }
            self.layout.esp = Some(e.into());
            self.layout.esp_at = "/efi".into();
        }
        if let Some(b) = boot {
            self.format(b, Fs::Ext4, "boot");
            self.layout.boot = Some(b.into());
        }
        if let Some(h) = home {
            if h.format {
                self.format(&h.part, Fs::Ext4, "home");
            }
            self.layout.home = Some(h.part.clone());
        }
        self.root(root);
        Ok(())
    }
}

/// The plan for `choice` on this machine, or in plain words why not.
pub fn build(choice: &Choice, machine: &Machine) -> Result<Plan, String> {
    if let Some(p) = choice.problem() {
        return Err(p.into());
    }
    if machine.firmware.is_uefi() && machine.secure_boot {
        return Err(SECURE_BOOT.into());
    }
    if machine.taken.contains(&choice.account.username) {
        return Err("That username is used by the system. Choose another.".into());
    }
    let disk = resolve(&choice.disk, &machine.disks)?;
    if let Some(why) = exclusion(disk, &machine.disks, &machine.medium) {
        return Err(why.words().into());
    }
    if !safe_device(&disk.path) || disk.parts.iter().any(|p| !safe_device(&p.path)) {
        return Err("The disk has a device name that can't be used.".into());
    }
    let mut d = Draft {
        disk,
        all: &machine.disks,
        firmware: machine.firmware,
        encrypt: choice.encrypt,
        steps: Vec::new(),
        effects: Vec::new(),
        layout: Layout { root: String::new(), boot: None, esp: None, esp_at: String::new(), home: None, bios_disk: None },
    };
    match &choice.mode {
        Mode::Erase => d.erase(&machine.ntfs)?,
        Mode::Beside { forge_bytes } => d.beside(&machine.ntfs, *forge_bytes)?,
        Mode::Own { root, esp, boot, home } => d.own(&machine.ntfs, root, esp.as_deref(), boot.as_deref(), home.as_ref())?,
    }
    let mut erased: Vec<&str> = d.effects.iter().filter(|e| e.what == What::Erase).map(|e| e.device.as_str()).collect();
    if matches!(choice.mode, Mode::Erase) {
        erased.push(&disk.path);
    }
    let spans = set_losses(disk, &erased, &machine.disks)?;
    d.steps.extend([
        Step::MountTarget,
        Step::CopySystem,
        Step::Configure,
        Step::CreateAccount { username: choice.account.username.clone() },
        Step::Bootloader,
        Step::Verify,
    ]);
    d.effects.sort_by_key(|e| e.start);
    Ok(Plan {
        version: PLAN_VERSION,
        firmware: machine.firmware,
        choice: choice.clone(),
        disk_name: disk.name(),
        disk_size: disk.size,
        steps: d.steps,
        effects: d.effects,
        layout: d.layout,
        spans,
    })
}

/// Invariants every plan must hold, however it was made. A second lock on the
/// door: [`check`] already demands the plan this code would build itself.
pub fn invariants(plan: &Plan, disk: &Disk) -> Result<(), String> {
    let fail = |what: &str| Err(format!("The plan was refused: {what}."));
    let existing: Vec<&str> = disk.parts.iter().map(|p| p.path.as_str()).collect();
    let mut made: Vec<String> = Vec::new();
    let mode = &plan.choice.mode;
    let mut ntfs_shrunk = Vec::new();
    let said = |device: &str| plan.effects.iter().any(|e| e.device == device && e.what == What::Erase);
    for step in &plan.steps {
        match step {
            Step::WipeDisk { disk: d, partitions } => {
                if !matches!(mode, Mode::Erase) || d != &disk.path || partitions.iter().any(|p| !existing.contains(&p.as_str())) {
                    return fail("it would wipe a disk it mustn't");
                }
            }
            Step::WriteTable { disk: d, partitions } => {
                if !matches!(mode, Mode::Erase) || d != &disk.path {
                    return fail("it would replace a partition table it mustn't");
                }
                made = partitions.iter().map(|p| p.device.clone()).collect();
            }
            Step::AddPartitions { disk: d, partitions } => {
                let region: Vec<(u64, u64)> = disk
                    .parts
                    .iter()
                    .map(|p| {
                        let size = plan.effects.iter().find(|e| e.device == p.path && e.what == What::Shrink).map_or(p.size, |e| e.new_size);
                        (p.start, p.start + size)
                    })
                    .collect();
                let overlaps = partitions.iter().any(|n| {
                    existing.contains(&n.device.as_str()) || n.start + n.size > disk.size || region.iter().any(|&(s, e)| n.start < e && s < n.start + n.size)
                });
                if d != &disk.path || overlaps {
                    return fail("new partitions would overlap old ones");
                }
                made.extend(partitions.iter().map(|p| p.device.clone()));
            }
            Step::TestShrinkNtfs { device, .. } | Step::ShrinkNtfs { device, .. } => {
                if !matches!(mode, Mode::Beside { .. }) || !existing.contains(&device.as_str()) {
                    return fail("it would shrink the wrong partition");
                }
                if matches!(step, Step::ShrinkNtfs { .. }) {
                    ntfs_shrunk.push(device.clone());
                }
            }
            Step::ShrinkPartition { disk: d, device, start, size, .. } => {
                let ok = disk.part(device).is_some_and(|p| p.start == *start && *size < p.size);
                if d != &disk.path || !ok || !ntfs_shrunk.contains(device) {
                    return fail("a partition would be shrunk before its files were");
                }
            }
            Step::Format { device, .. } | Step::LuksFormat { device } => {
                if device == &format!("/dev/mapper/{MAPPER}") {
                    continue;
                }
                let new = made.contains(device);
                let chosen = match mode {
                    Mode::Own { root, esp, boot, home } => {
                        device == root
                            || Some(device) == boot.as_ref()
                            || home.as_ref().is_some_and(|h| h.format && &h.part == device)
                            || (Some(device) == esp.as_ref() && disk.part(device).is_some_and(|p| p.fstype.is_empty()))
                    }
                    _ => false,
                };
                if !new && !chosen {
                    return fail("it would format a partition that should be kept");
                }
                if disk.part(device).is_some_and(|p| p.is_esp() && !p.fstype.is_empty()) && !matches!(mode, Mode::Erase) {
                    return fail("it would format the EFI partition");
                }
            }
            _ => {}
        }
        // Whatever is on the disk already is formatted only if the person was
        // told it would be erased.
        let written: Vec<&String> = match step {
            Step::Format { device, .. } | Step::LuksFormat { device } => vec![device],
            Step::WipeDisk { partitions, .. } => partitions.iter().collect(),
            _ => Vec::new(),
        };
        if written.iter().any(|d| existing.contains(&d.as_str()) && !said(d)) {
            return fail("it would erase a partition without saying so");
        }
    }
    if plan.choice.encrypt && plan.layout.boot.is_none() && plan.layout.esp_at != "/boot" {
        return fail("the start-up files would be inside the locked part");
    }
    Ok(())
}

/// The last check before the first write: build the plan again from what is on
/// the machine now, and accept only the very same one.
pub fn check(plan: &Plan, machine: &Machine) -> Result<(), String> {
    if plan.version != PLAN_VERSION {
        return Err("The plan is from another version of the setup.".into());
    }
    if plan.firmware != machine.firmware {
        return Err("The plan was made for another way of starting the computer.".into());
    }
    let now = build(&plan.choice, machine)?;
    if now != *plan {
        return Err("Something on the computer has changed since the plan was made. Look at it again.".into());
    }
    invariants(plan, resolve(&plan.choice.disk, &machine.disks)?)
}
