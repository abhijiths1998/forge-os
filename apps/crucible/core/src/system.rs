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
}

pub struct LiveSystem;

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
        Ok(Machine { firmware: firmware(), medium, disks, ntfs })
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
}
