//! The computer crucible is running on: its disks, how it was started, and the
//! few direct looks at devices that no tool is needed for. Reading only.

use std::fs::OpenOptions;
use std::io::Read;
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;

use crate::disk::{LSBLK_COLUMNS, Medium, parse_lsblk};
use crate::facts;
use crate::plan::{Firmware, Machine};
use crate::runner::{Cmd, Runner};

/// Where the live medium's own system is mounted, read only.
pub const LIVE_ROOT: &str = "/run/archiso/airootfs";

pub trait System {
    /// The disks and how the computer was started; NTFS facts too when `inspect`.
    fn machine(&mut self, run: &mut dyn Runner, inspect: bool) -> Result<Machine, String>;

    /// Whether nothing else has `device` open for itself (mounted, part of an
    /// array, a locked volume...).
    fn unused(&mut self, device: &str) -> bool;

    /// The first `n` bytes of a device.
    fn head(&mut self, device: &str, n: usize) -> Result<Vec<u8>, String>;

    /// Keeps `disk` open until this goes, so that its name can't be given to
    /// another disk that appears meanwhile.
    fn hold(&mut self, disk: &str) -> Result<(), String>;

    /// Which device `device` is at this moment.
    fn identity(&mut self, device: &str) -> Result<Identity, String>;

    /// The name to write through: one that stops existing when the disk goes,
    /// where there is one. `number` is the partition's, if it is one.
    fn write_path(&mut self, device: &str, _identity: &Identity, _number: Option<u32>) -> String {
        device.into()
    }

    /// Whether a program the setup needs is on this live system.
    fn has_program(&mut self, name: &str) -> bool;
}

/// What tells a device from another that later gets the same name.
#[derive(Clone, Debug, PartialEq, Default)]
pub struct Identity {
    /// The kernel counts every disk that appears; a partition has its disk's.
    pub diskseq: u64,
    /// major:minor of this device and of its disk (the same for a disk).
    pub devno: String,
    pub disk_devno: String,
    /// Bytes from the start of the disk (0 for the disk itself).
    pub start: u64,
    pub size: u64,
    pub serial: String,
}

/// The SecureBoot EFI variable: four bytes of attributes, then 1 if it is on.
pub fn secure_boot_is_on(variable: Option<&[u8]>) -> bool {
    variable.is_some_and(|v| v.get(4) == Some(&1))
}

fn secure_boot() -> bool {
    let variable = std::fs::read("/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c").ok();
    secure_boot_is_on(variable.as_deref())
}

/// Every user and group name the system under `root` has, or will make from
/// sysusers.d when it starts. None of them can be the new person's.
pub fn taken_names(root: &Path) -> Vec<String> {
    let mut names = Vec::new();
    for file in ["etc/passwd", "etc/group"] {
        let text = std::fs::read_to_string(root.join(file)).unwrap_or_default();
        names.extend(text.lines().filter_map(|l| l.split(':').next()).map(str::to_string));
    }
    for entry in std::fs::read_dir(root.join("usr/lib/sysusers.d")).into_iter().flatten().flatten() {
        let text = std::fs::read_to_string(entry.path()).unwrap_or_default();
        for line in text.lines() {
            let mut words = line.split_whitespace();
            if matches!(words.next(), Some("u" | "u!" | "g")) {
                names.extend(words.next().map(str::to_string));
            }
        }
    }
    // The live session's own user is removed before the new one is made.
    names.retain(|n| !n.is_empty() && n != "liveuser");
    names.sort();
    names.dedup();
    names
}

#[derive(Default)]
pub struct LiveSystem {
    held: Option<std::fs::File>,
}

fn firmware() -> Firmware {
    match std::fs::read_to_string("/sys/firmware/efi/fw_platform_size") {
        Ok(s) if s.trim() == "32" => Firmware::Uefi32,
        Ok(_) => Firmware::Uefi64,
        Err(_) if Path::new("/sys/firmware/efi").exists() => Firmware::Uefi64,
        Err(_) => Firmware::Bios,
    }
}

/// Sources of the mounts under /run/archiso, from /proc/self/mountinfo.
pub fn medium_sources(mountinfo: &str) -> Vec<String> {
    mountinfo
        .lines()
        .filter_map(|l| {
            let at = l.split(' ').nth(4)?;
            let source = l.split(" - ").nth(1)?.split(' ').nth(1)?;
            (at.starts_with("/run/archiso") && source.starts_with("/dev/")).then(|| source.to_string())
        })
        .collect()
}

pub fn medium() -> Medium {
    let mut m = Medium::from_cmdline(&std::fs::read_to_string("/proc/cmdline").unwrap_or_default());
    m.sources = medium_sources(&std::fs::read_to_string("/proc/self/mountinfo").unwrap_or_default());
    m
}

/// Whether this is a Forge OS live medium: the only place `crucible-run` acts.
pub fn on_live_medium(cmdline: &str, mountinfo: &str) -> bool {
    let image = mountinfo.lines().any(|l| l.split(' ').nth(4) == Some(LIVE_ROOT) && l.split(" - ").nth(1).is_some_and(|t| t.starts_with("squashfs ") || t.starts_with("erofs ")));
    image && cmdline.split_whitespace().any(|w| w == "archisobasedir=forge")
}

pub fn lsblk(run: &mut dyn Runner) -> Result<Vec<crate::disk::Disk>, String> {
    // Without this, partitions made a moment ago may not be listed yet.
    let _ = run.run(&Cmd::new("udevadm", ["settle", "--timeout=10"]));
    let out = run.run(&Cmd::new("lsblk", ["--json", "--bytes", "--output", LSBLK_COLUMNS]))?;
    if !out.ok() {
        return Err(format!("lsblk failed: {}", out.stderr.trim()));
    }
    parse_lsblk(&out.text())
}

impl System for LiveSystem {
    fn machine(&mut self, run: &mut dyn Runner, inspect: bool) -> Result<Machine, String> {
        let disks = lsblk(run)?;
        let medium = medium();
        let mut ntfs = Vec::new();
        if inspect {
            for d in disks.iter().filter(|d| crate::disk::exclusion(d, &disks, &medium).is_none()) {
                ntfs.extend(facts::inspect(run, d)?);
            }
        }
        let live = Path::new(LIVE_ROOT);
        let taken = taken_names(if live.join("etc/passwd").is_file() { live } else { Path::new("/") });
        Ok(Machine { firmware: firmware(), medium, disks, ntfs, secure_boot: secure_boot(), taken })
    }

    fn unused(&mut self, device: &str) -> bool {
        // O_EXCL on a block device fails when the kernel holds it.
        OpenOptions::new().read(true).custom_flags(libc::O_EXCL).open(device).is_ok()
    }

    fn head(&mut self, device: &str, n: usize) -> Result<Vec<u8>, String> {
        let mut buf = vec![0; n];
        OpenOptions::new().read(true).open(device).and_then(|mut f| f.read_exact(&mut buf)).map_err(|e| format!("{device}: {e}"))?;
        Ok(buf)
    }

    fn hold(&mut self, disk: &str) -> Result<(), String> {
        self.held = Some(std::fs::File::open(disk).map_err(|e| format!("{disk}: {e}"))?);
        Ok(())
    }

    fn identity(&mut self, device: &str) -> Result<Identity, String> {
        let gone = |_| format!("{device} is no longer there.");
        let real = std::fs::canonicalize(device).map_err(gone)?;
        let name = real.file_name().unwrap_or_default();
        let sys = std::fs::canonicalize(Path::new("/sys/class/block").join(name)).map_err(gone)?;
        let disk = if sys.join("partition").exists() { sys.parent().unwrap_or(&sys).to_path_buf() } else { sys.clone() };
        let read = |p: std::path::PathBuf| std::fs::read_to_string(p).map(|s| s.trim().to_string()).map_err(gone);
        let devno = read(sys.join("dev"))?;
        let start = if sys == disk { 0 } else { read(sys.join("start"))?.parse::<u64>().map_err(|_| format!("{device} has no start."))? * 512 };
        let serial = std::fs::read_to_string(format!("/run/udev/data/b{devno}"))
            .unwrap_or_default()
            .lines()
            .find_map(|l| l.strip_prefix("E:ID_SERIAL_SHORT=").map(str::to_string))
            .unwrap_or_default();
        Ok(Identity {
            diskseq: read(disk.join("diskseq"))?.parse().map_err(|_| format!("{device} has no sequence number."))?,
            disk_devno: read(disk.join("dev"))?,
            size: read(sys.join("size"))?.parse::<u64>().map_err(|_| format!("{device} has no size."))? * 512,
            devno,
            start,
            serial,
        })
    }

    fn write_path(&mut self, device: &str, identity: &Identity, number: Option<u32>) -> String {
        let part = number.map(|n| format!("-part{n}")).unwrap_or_default();
        let by = format!("/dev/disk/by-diskseq/{}{part}", identity.diskseq);
        match (std::fs::canonicalize(&by), std::fs::canonicalize(device)) {
            (Ok(a), Ok(b)) if a == b => by,
            _ => device.into(),
        }
    }

    fn has_program(&mut self, name: &str) -> bool {
        ["/usr/bin", "/usr/sbin"].iter().any(|d| Path::new(d).join(name).is_file())
    }
}
