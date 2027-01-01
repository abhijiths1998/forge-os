//! Carrying a plan out (safety rules 1, 2, 6, 7, 8).
//!
//! `install` reads and checks first, writes only after that, and on any failure
//! unmounts and closes what it opened and says what state the disk is in. The
//! last thing it does is open the result again and look at it.
//!
//! The steps Calamares ran are here, each marked with the module it stands for.

use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::choice::Mode;
use crate::groups::{self, Group};
use crate::plan::{self, Fs, MAPPER, NewPart, Plan, Step, What};
use crate::runner::{Cmd, Out, Runner};
use crate::secrets::{Secret, password_problem, recovery_key};
use crate::system::{Identity, System};
use crate::{BOOT_ID, MIB, OS_NAME};

/// What the screens are told, one JSON object a line.
#[derive(Serialize, Clone, Debug, PartialEq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    /// `group` is the screen's list: 0 preparing, 1 copying, 2 account,
    /// 3 start-up, 4 checking.
    Step { group: u8, label: String },
    Progress { percent: u8 },
    /// Sent as soon as the key opens the disk, so that it is shown however
    /// setup ends from then on.
    Key { recovery_key: String },
    /// `note`: what went wrong after the new system had passed its check.
    Done { recovery_key: Option<String>, note: Option<String> },
    Failed { message: String, disk_state: String, log: String },
}

/// The log: commands and what they said. Never what was on their input.
pub struct Log {
    pub path: PathBuf,
    file: Option<fs::File>,
}

impl Log {
    pub fn open(path: &Path) -> Log {
        let _ = path.parent().map(fs::create_dir_all);
        Log { path: path.to_path_buf(), file: create_new(path, 0o600).ok() }
    }

    pub fn line(&mut self, line: &str) {
        if let Some(f) = self.file.as_mut() {
            let _ = writeln!(f, "{line}");
        }
    }
}

pub struct Places {
    /// Where the new system is mounted while it is made.
    pub target: PathBuf,
    /// The live medium's read-only system, which is copied.
    pub source: PathBuf,
    /// The running live system's own /etc (for the Wi-Fi it joined).
    pub live_etc: PathBuf,
}

/// Where each part of the list starts and ends, as the design has them.
const GROUPS: [(u8, u8); 5] = [(0, 8), (8, 72), (72, 80), (80, 93), (93, 100)];

/// A new file in place of whatever is at `path`, with `mode` from the start.
fn create_new(path: &Path, mode: u32) -> std::io::Result<fs::File> {
    match fs::remove_file(path) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
        _ => {}
    }
    fs::OpenOptions::new().write(true).create_new(true).mode(mode).open(path)
}

/// Keeps rsync out of a /home that is somebody's: the live user's own folder
/// is in the system that is copied.
pub const LEAVE_HOME: &str = "--exclude=/home/*";

/// How to mount `fstype` so that nothing at all is written: plain "ro" still
/// plays a journal back into the disk.
pub fn look_only(fstype: &str) -> &'static str {
    match fstype {
        "ext2" | "ext3" | "ext4" => "ro,noload",
        "xfs" => "ro,norecovery",
        "btrfs" => "ro,rescue=nologreplay",
        _ => "ro",
    }
}

const LIVE_ONLY_PACKAGES: &[&str] = &["memtest86+", "memtest86+-efi", "edk2-shell", "crucible"];
/// How long the downloads of all program groups together may take.
const GROUP_DOWNLOADS: Duration = Duration::from_secs(90 * 60);
/// How often a download that lost a file is taken up again.
const DOWNLOAD_TRIES: u32 = 8;
/// What must stay free after the program groups.
const ROOM_LEFT: u64 = 2 << 30;
const GROUPS_OF_A_USER: &[&str] = &["users", "lp", "video", "network", "storage", "wheel", "audio"];

/// Run as the new user with the home folder as $1: writes stdin to forge.toml
/// unless something (a file, a link) is already there.
pub const WRITE_KEYBOARD: &str = r#"umask 022
dir="$1/.config/forge"
mkdir -p "$dir" || exit 1
if [ -e "$dir/forge.toml" ] || [ -L "$dir/forge.toml" ]; then exit 0; fi
cat > "$dir/forge.toml""#;

/// sfdisk's script lines for `partitions`, in sectors of `sector` bytes.
pub fn sfdisk_lines(partitions: &[NewPart], sector: u64) -> String {
    partitions
        .iter()
        .map(|p| format!("{} : start={}, size={}, type={}, name=\"{}\"\n", p.device, p.start / sector, p.size / sector, p.kind.to_uppercase(), p.name))
        .collect()
}

struct Run<'a> {
    plan: &'a Plan,
    run: &'a mut dyn Runner,
    system: &'a mut dyn System,
    places: &'a Places,
    log: &'a mut Log,
    emit: &'a mut dyn FnMut(Event),
    /// Mounted by us, in order.
    mounts: Vec<PathBuf>,
    luks_open: bool,
    /// What has been done to the disk, for the message if it stops.
    wiped: bool,
    /// ntfsresize was started; `ntfs_shrunk` only once it says it finished.
    ntfs_started: bool,
    ntfs_shrunk: bool,
    partition_shrunk: bool,
    partitions_added: bool,
    /// Partitions whose formatting was started.
    formatted: Vec<String>,
    /// A shared EFI partition, and a kept /home, were mounted for writing.
    shared_esp_opened: bool,
    home_opened: bool,
    /// grub-install was started: on the disk's start, or on the EFI partition.
    loader_started: bool,
    percent: u8,
    /// Which devices the disk and its partitions were when last checked.
    checked: HashMap<String, Identity>,
    /// The chosen program groups, as the copied system lists them.
    groups: Vec<Group>,
    /// pacman stopped while it was replacing the new system's packages.
    half_updated: bool,
}

/// Programs of the live system that the steps start.
const LIVE_PROGRAMS: &[&str] = &[
    "blkid", "btrfs", "chroot", "cryptsetup", "df", "lsblk", "mkfs.btrfs", "mkfs.ext4", "mkfs.fat", "mount", "ntfsresize", "partx", "rsync",
    "sfdisk", "systemd-machine-id-setup", "udevadm", "umount", "wipefs",
];

/// Programs of the new system that are run inside it.
const TARGET_PROGRAMS: &[&str] = &[
    "chmod", "chown", "chpasswd", "groupadd", "grub-install", "grub-mkconfig", "locale-gen", "mkinitcpio", "pacman", "sh", "useradd", "userdel", "zsh",
];

fn has_file(dir: &Path, name: &str) -> bool {
    fs::read_dir(dir).into_iter().flatten().flatten().any(|e| {
        let path = e.path();
        if path.is_dir() { has_file(&path, name) } else { e.file_name() == name }
    })
}

fn io(what: &str, e: std::io::Error) -> String {
    format!("{what}: {e}")
}

/// Who has `device` mounted, in any mount namespace.
fn holders(device: &str) -> Vec<String> {
    let mut found = Vec::new();
    for process in fs::read_dir("/proc").into_iter().flatten().flatten() {
        let dir = process.path();
        let Ok(mounts) = fs::read_to_string(dir.join("mountinfo")) else { continue };
        for line in mounts.lines().filter(|l| l.split(" - ").nth(1).is_some_and(|l| l.split_whitespace().nth(1) == Some(device))) {
            let name = fs::read_to_string(dir.join("comm")).unwrap_or_default();
            let at = line.split_whitespace().nth(4).unwrap_or("?");
            found.push(format!("  held: {} ({}) has it at {at}", name.trim(), process.file_name().to_string_lossy()));
        }
    }
    found.truncate(20);
    found
}

/// Whether a pacman is running inside the system at `root`.
fn pacman_in(root: &Path) -> bool {
    let root = fs::canonicalize(root).unwrap_or_else(|_| root.to_path_buf());
    fs::read_dir("/proc").into_iter().flatten().flatten().any(|p| {
        fs::read_to_string(p.path().join("comm")).is_ok_and(|c| c.trim() == "pacman") && fs::read_link(p.path().join("root")).is_ok_and(|r| r == root)
    })
}

/// Whether `efibootmgr --verbose` lists an active entry for `loader` on the
/// partition `partuuid` (a GUID, or "0123abcd-02" on an MBR disk). An entry
/// left by an earlier install names a partition that is gone.
pub fn has_boot_entry(listing: &str, partuuid: &str, loader: &str) -> bool {
    let partuuid = partuuid.to_ascii_lowercase();
    let on_partition = match partuuid.split_once('-') {
        Some((signature, number)) if signature.len() == 8 && number.len() == 2 => match u32::from_str_radix(number, 16) {
            Ok(n) => format!("hd({n},mbr,0x{signature},"),
            Err(_) => return false,
        },
        _ if partuuid.len() == 36 => format!(",gpt,{partuuid},"),
        _ => return false,
    };
    let loader = loader.to_ascii_lowercase();
    listing.lines().any(|line| {
        let line = line.to_ascii_lowercase();
        // "boot0001* name<tab>HD(...)/File(\EFI\...)"; the star marks it active.
        line.starts_with("boot") && line.get(8..9) == Some("*") && line.contains(&on_partition) && line.contains(&loader)
    })
}

fn has_percent(line: &str) -> Option<u8> {
    // rsync's "  1,234  42%  …" and ntfsresize's "  12.34 percent completed".
    let word = if line.contains("percent completed") {
        line.split_whitespace().next()?
    } else {
        line.split_whitespace().find(|w| w.ends_with('%'))?.trim_end_matches('%')
    };
    word.parse::<f64>().ok().map(|p| p.clamp(0.0, 100.0) as u8)
}

impl Run<'_> {
    fn progress(&mut self, group: usize, part: u8) {
        let (a, b) = GROUPS[group];
        let p = a + (u32::from(b - a) * u32::from(part.min(100)) / 100) as u8;
        if p > self.percent {
            self.percent = p;
            (self.emit)(Event::Progress { percent: p });
        }
    }

    fn step(&mut self, group: usize, label: &str) {
        self.log.line(&format!("== {label}"));
        (self.emit)(Event::Step { group: group as u8, label: label.into() });
        self.progress(group, 0);
    }

    fn try_cmd(&mut self, cmd: Cmd) -> Result<Out, String> {
        self.log.line(&format!("$ {}", cmd.line()));
        let out = self.run.run(&cmd)?;
        if !out.ok() {
            self.log.line(&format!("  exit {}: {}", out.code, out.stderr.trim()));
        }
        Ok(out)
    }

    fn cmd(&mut self, cmd: Cmd) -> Result<Out, String> {
        let name = cmd.program.clone();
        let out = self.try_cmd(cmd)?;
        if out.ok() {
            Ok(out)
        } else {
            let why = out.stderr.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("no message").to_string();
            Err(format!("{name} failed: {}", crate::clean(&why, 200)))
        }
    }

    /// A long command: its lines go to the log, percentages to the screen.
    fn long(&mut self, cmd: Cmd, group: usize, from: u8, to: u8) -> Result<(), String> {
        let name = cmd.program.clone();
        let out = self.long_out(cmd, group, from, to)?;
        if !out.ok() {
            let why = out.stderr.lines().chain(out.text().lines()).rfind(|l| !l.trim().is_empty()).unwrap_or("no message").to_string();
            return Err(format!("{name} failed: {}", crate::clean(&why, 200)));
        }
        Ok(())
    }

    /// `long`, for a caller that wants the exit code.
    fn long_out(&mut self, cmd: Cmd, group: usize, from: u8, to: u8) -> Result<Out, String> {
        self.log.line(&format!("$ {}", cmd.line()));
        let mut lines = Vec::new();
        let (a, b) = GROUPS[group];
        let (emit, percent) = (&mut *self.emit, &mut self.percent);
        let mut out = self.run.run_lines(&cmd, &mut |line| match has_percent(line) {
            Some(p) => {
                let inside = u32::from(from) + u32::from(to - from) * u32::from(p) / 100;
                let all = a + (u32::from(b - a) * inside / 100) as u8;
                if all > *percent {
                    *percent = all;
                    emit(Event::Progress { percent: all });
                }
            }
            None => lines.push(line.to_string()),
        })?;
        lines.iter().for_each(|l| self.log.line(l));
        if !out.ok() {
            self.log.line(&format!("  exit {}: {}", out.code, out.stderr.trim()));
        }
        out.stdout = lines.join("\n").into_bytes();
        Ok(out)
    }

    fn chroot(&self, args: &[&str]) -> Cmd {
        let root = self.places.target.to_string_lossy().into_owned();
        Cmd::new("chroot", std::iter::once(root.as_str()).chain(args.iter().copied()))
    }

    fn at(&self, path: &str) -> PathBuf {
        self.places.target.join(path.trim_start_matches('/'))
    }

    fn write(&self, path: &str, text: &str, mode: u32) -> Result<(), String> {
        let p = self.at(path);
        p.parent().map(fs::create_dir_all).transpose().map_err(|e| io(path, e))?;
        // Made anew: the live system links some of these elsewhere, and none
        // may be open to others even for a moment.
        create_new(&p, mode).and_then(|mut f| f.write_all(text.as_bytes())).map_err(|e| io(path, e))?;
        // The umask may have taken some of it away.
        fs::set_permissions(&p, fs::Permissions::from_mode(mode)).map_err(|e| io(path, e))
    }

    fn mount(&mut self, args: &[&str], device: &str, at: &Path) -> Result<(), String> {
        fs::create_dir_all(at).map_err(|e| io("mount point", e))?;
        let at_s = at.to_string_lossy().into_owned();
        self.cmd(Cmd::new("mount", args.iter().copied().chain([device, at_s.as_str()])))?;
        self.mounts.push(at.to_path_buf());
        Ok(())
    }

    /// Unmounts and closes everything this run opened, newest first.
    fn release(&mut self) -> Result<(), String> {
        let mut left = Vec::new();
        let _ = self.try_cmd(Cmd::new("sync", [] as [&str; 0]));
        while let Some(at) = self.mounts.pop() {
            let at = at.to_string_lossy().into_owned();
            let done = (0..5).any(|i| {
                if i > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(400));
                }
                self.try_cmd(Cmd::new("umount", ["--recursive", &at])).is_ok_and(|o| o.ok())
            });
            if !done {
                // Detach it so that the disk isn't written to from here.
                let _ = self.try_cmd(Cmd::new("umount", ["--recursive", "--lazy", &at]));
                left.push(at);
            }
        }
        if self.luks_open {
            if self.close_locked() {
                self.luks_open = false;
            } else {
                left.push("the locked volume".into());
            }
        }
        if left.is_empty() { Ok(()) } else { Err(format!("Could not close {}.", left.join(", "))) }
    }

    /// The unlocked volume can stay busy for a moment after its last unmount
    /// (udev looking at it, a service that has its own copy of the mounts).
    /// It is given time, and if it stays busy the log says who has it.
    fn close_locked(&mut self) -> bool {
        for attempt in 0..30 {
            if attempt > 0 {
                std::thread::sleep(std::time::Duration::from_secs(1));
            }
            let _ = self.try_cmd(Cmd::new("udevadm", ["settle"]));
            if self.try_cmd(Cmd::new("cryptsetup", ["close", MAPPER])).is_ok_and(|o| o.ok()) {
                return true;
            }
        }
        for line in holders(&format!("/dev/mapper/{MAPPER}")) {
            self.log.line(&line);
        }
        false
    }

    fn disk_state(&self) -> String {
        let name = &self.plan.disk_name;
        match &self.plan.choice.mode {
            _ if self.ntfs_started && !self.ntfs_shrunk => "Setup stopped while it was making Windows smaller. Whether Windows' files came through can't be judged from here. No partition was changed. Start Windows next and let it check its disk if it asks or starts to; keep your backup at hand until you have seen that your files open.".into(),
            _ if !(self.wiped || self.ntfs_shrunk || self.partitions_added) => "Nothing on any disk was changed.".into(),
            Mode::Erase => format!("{name} was already being written, so what was on it is gone. {OS_NAME} on it is not complete. Other disks were not touched."),
            Mode::Beside { .. } => {
                let shrunk = if self.partition_shrunk {
                    "Windows was made smaller and is otherwise as it was."
                } else {
                    "Windows' file system was made smaller; its partition and files are as they were."
                };
                let new = if self.partitions_added { format!(" The new partitions hold an unfinished {OS_NAME}.") } else { String::new() };
                format!("{shrunk} It will check its disk the next time it starts; let it.{new}{}", self.shared_state())
            }
            Mode::Own { .. } => {
                let chosen = self.plan.steps.iter().filter_map(|s| match s {
                    Step::Format { device, .. } | Step::LuksFormat { device } if !device.starts_with("/dev/mapper/") => Some(device.as_str()),
                    _ => None,
                });
                let waiting: Vec<&str> = chosen.filter(|d| !self.formatted.iter().any(|f| f == d)).collect();
                let mut text = format!("{OS_NAME} is not complete. Erased by now, wholly or part way: {}.", self.formatted.join(", "));
                if !waiting.is_empty() {
                    text.push_str(&format!(" Also chosen to be erased, but not reached yet: {}.", waiting.join(", ")));
                }
                text.push_str(&self.shared_state());
                if let Some(home) = self.plan.layout.home.as_ref().filter(|_| self.home_opened) {
                    text.push_str(&format!(" The /home you kept ({home}) was opened: nothing in it was removed, but your account's folder may have been added to it, and the files in that folder made yours."));
                }
                text.push_str(" No other partition was written.");
                text
            }
        }
    }

    /// What was written that other systems on the disk use too.
    fn shared_state(&self) -> String {
        let mut text = String::new();
        if let Some(esp) = self.plan.layout.esp.as_ref().filter(|_| self.shared_esp_opened) {
            text.push_str(&format!(" The EFI partition {esp} is shared with what was there before and was opened for writing: {OS_NAME}'s start-up files may be on it."));
        }
        if self.loader_started {
            if self.plan.firmware.is_uefi() {
                text.push_str(" The computer's start-up list may now name Forge OS first.");
            } else {
                text.push_str(" The boot loader was being written to the start of the disk (and its BIOS boot partition, if it has one), so what used to start from this disk may not start by itself.");
            }
        }
        text
    }

    // --- the steps ---

    /// Everything that can be found out without writing.
    fn preflight(&mut self, password: &Secret) -> Result<(), String> {
        self.step(0, "Checking the disk again");
        // The plan is checked before any device it names is even read.
        let machine = self.system.machine(self.run, true)?;
        plan::check(self.plan, &machine)?;
        if let Some(p) = password_problem(password.expose(), self.plan.choice.encrypt, &self.plan.choice.keyboard) {
            return Err(p.into());
        }
        self.ready()?;
        let mapper = format!("/dev/mapper/{MAPPER}");
        if self.plan.choice.encrypt && Path::new(&mapper).exists() {
            return Err(format!("A locked volume named {MAPPER} is already open. Restart the computer and try again."));
        }
        for step in &self.plan.steps {
            if let Step::TestShrinkNtfs { device, bytes } = step {
                self.log.line(&format!("test shrink of {device} to {bytes}"));
                crate::facts::test_shrink(self.run, device, *bytes).map_err(|e| format!("Windows can't be made that much smaller: {e}"))?;
            }
        }
        self.shared_esp()?;
        self.kept_home()?;
        // Last: nothing may have changed since the plan was made (rule 2).
        // The disk is held open and noted before this look, so that what is
        // written later is what was looked at.
        let chosen = self.plan.choice.disk.path.clone();
        self.system.hold(&chosen)?;
        let parts = machine.disks.iter().find(|d| d.path == chosen).map(|d| d.parts.iter().map(|p| p.path.clone()).collect::<Vec<_>>()).unwrap_or_default();
        for dev in std::iter::once(chosen).chain(parts) {
            let identity = self.system.identity(&dev)?;
            self.checked.insert(dev, identity);
        }
        let machine = self.system.machine(self.run, true)?;
        plan::check(self.plan, &machine)?;
        let disk = plan::resolve(&self.plan.choice.disk, &machine.disks)?;
        for dev in std::iter::once(&disk.path).chain(disk.parts.iter().map(|p| &p.path)) {
            if !self.system.unused(dev) {
                return Err(format!("{dev} is in use. Close what is using it and try again."));
            }
        }
        Ok(())
    }

    /// Puts the disk's partition table in the log as it was, so that it can be
    /// written back by hand (`sfdisk <disk> < those lines`).
    fn save_table(&mut self) -> Result<(), String> {
        let disk = self.plan.choice.disk.path.clone();
        let out = self.try_cmd(Cmd::new("sfdisk", ["--dump", &disk]))?;
        if out.ok() {
            self.log.line(&format!("== The partition table of {disk} before anything was written:"));
            out.text().lines().for_each(|l| self.log.line(l));
            self.log.line("== end of the partition table");
        } else if self.plan.effects.iter().any(|e| e.what != What::New && e.device != disk) {
            // There were partitions, so there is a table to lose.
            return Err("The disk's partition table could not be saved first.".into());
        } else {
            self.log.line(&format!("== {disk} has no partition table to save"));
        }
        Ok(())
    }

    /// Everything that would otherwise only fail after the first write: what
    /// the live system and the one to be copied must have.
    fn ready(&mut self) -> Result<(), String> {
        let c = &self.plan.choice;
        let source = &self.places.source;
        let lacks = |what: String| Err(format!("Setup can't go ahead: {what}. Nothing was written."));
        if !source.join("usr/local/bin/forge-postinstall.sh").is_file() {
            return lacks("the live system to copy isn't there".into());
        }
        if !source.join("usr/share/zoneinfo").join(&c.timezone).is_file() {
            return lacks("that time zone isn't known".into());
        }
        for locale in [c.locale.as_str(), "en_US.UTF-8"] {
            let name = locale.split('.').next().unwrap_or(locale);
            if !source.join("usr/share/i18n/locales").join(name).is_file() {
                return lacks(format!("the language {name} isn't on this stick"));
            }
        }
        let keymap = format!("{}.map.gz", c.console_keymap());
        if !has_file(&source.join("usr/share/kbd/keymaps"), &keymap) {
            return lacks(format!("the keyboard map {keymap} isn't on this stick"));
        }
        let symbols = fs::read_to_string(source.join("usr/share/X11/xkb/symbols").join(&c.keyboard.layout)).unwrap_or_default();
        if symbols.is_empty() || (!c.keyboard.variant.is_empty() && !symbols.contains(&format!("xkb_symbols \"{}\"", c.keyboard.variant))) {
            return lacks("that keyboard isn't on this stick".into());
        }
        if let Some(p) = TARGET_PROGRAMS.iter().find(|p| !source.join("usr/bin").join(p).exists() && source.join("usr/bin").join(p).symlink_metadata().is_err()) {
            return lacks(format!("{p} isn't in the system to copy"));
        }
        let grub = match self.plan.firmware {
            plan::Firmware::Bios => "i386-pc",
            plan::Firmware::Uefi32 => "i386-efi",
            plan::Firmware::Uefi64 => "x86_64-efi",
        };
        if !source.join("usr/lib/grub").join(grub).is_dir() {
            return lacks(format!("the boot loader for this computer ({grub}) isn't on this stick"));
        }
        let kernel = fs::read_dir(source.join("usr/lib/modules")).into_iter().flatten().flatten().any(|d| d.path().join("vmlinuz").is_file());
        if !kernel {
            return lacks("there is no kernel in the system to copy".into());
        }
        if crate::system::taken_names(source).contains(&c.account.username) {
            return lacks("that username is used by the system".into());
        }
        self.groups = match groups::chosen(source, &c.groups) {
            Ok(found) => found,
            Err(why) => return lacks(why),
        };
        let uefi = self.plan.firmware.is_uefi();
        if let Some(p) = LIVE_PROGRAMS.iter().copied().chain(uefi.then_some("efibootmgr")).find(|p| !self.system.has_program(p)) {
            return lacks(format!("{p} isn't on this stick"));
        }
        if uefi && !self.try_cmd(Cmd::new("efibootmgr", [] as [&str; 0]))?.ok() {
            return lacks("the computer's start-up entries can't be read".into());
        }
        Ok(())
    }

    /// A /home to be kept must open, before the rest of the disk is written.
    fn kept_home(&mut self) -> Result<(), String> {
        let Mode::Own { home: Some(home), .. } = &self.plan.choice.mode else { return Ok(()) };
        if home.format {
            return Ok(());
        }
        let device = home.part.clone();
        let look = self.places.target.with_extension("home");
        fs::create_dir_all(&look).map_err(|e| io("mount point", e))?;
        let at = look.to_string_lossy().into_owned();
        let kind = self.cmd(Cmd::new("blkid", ["--probe", "--match-tag", "TYPE", "--output", "value", &device]))?.text().trim().to_string();
        if self.cmd(Cmd::new("mount", ["-o", look_only(&kind), &device, &at])).is_err() {
            return Err("The /home you chose to keep can't be opened without repairing it, which setup won't do. Start the system it belongs to and shut it down properly, or check it, then try again. Nothing was written.".into());
        }
        // Another Linux's btrfs keeps its homes inside a subvolume. Mounted as
        // /home, the files would be at /home/@home and seem gone.
        // (@home here and in many others, home beside root in Fedora, @/home in
        // openSUSE.)
        let has = |name: &str| look.join(name).is_dir();
        let inside = kind == "btrfs" && (has("@home") || has("@") || (has("home") && has("root")));
        let _ = self.try_cmd(Cmd::new("umount", [&at]));
        if inside {
            return Err("The partition you chose for /home holds a whole other system, and can't be used as /home. Choose another one, or none, and copy the files over afterwards. Nothing was written.".into());
        }
        Ok(())
    }

    fn not_checked(&self) -> String {
        format!("{} is not the disk that was checked (it may have come loose, or another program changed it). Nothing more was written to it.", self.plan.disk_name)
    }

    /// Right before writing to `device`: the disk and every partition on it
    /// that was checked must still be where and what they were. Gives the name
    /// to write through.
    fn sure(&mut self, device: &str) -> Result<String, String> {
        let disk = self.plan.choice.disk.path.clone();
        for (dev, was) in &self.checked {
            if self.system.identity(dev).ok().as_ref() != Some(was) {
                return Err(self.not_checked());
            }
        }
        if device.starts_with("/dev/mapper/") {
            return Ok(device.into());
        }
        let Some(now) = self.checked.get(device).cloned() else { return Err(self.not_checked()) };
        let number = if device == disk {
            None
        } else {
            let digits: String = device.chars().rev().take_while(char::is_ascii_digit).collect();
            digits.chars().rev().collect::<String>().parse().ok()
        };
        Ok(self.system.write_path(device, &now, number))
    }

    /// Notes a partition that was just made or made smaller: it must be on the
    /// checked disk, exactly where the plan put it.
    fn note(&mut self, device: &str, start: u64, size: u64) -> Result<(), String> {
        let disk = self.checked.get(&self.plan.choice.disk.path).cloned();
        match (disk, self.system.identity(device)) {
            (Some(d), Ok(p)) if p.diskseq == d.diskseq && p.disk_devno == d.devno && p.start == start && p.size == size => {
                self.checked.insert(device.into(), p);
                Ok(())
            }
            _ => Err(self.not_checked()),
        }
    }

    /// Has the kernel take over partition `number` as the table now has it. The
    /// device manager sees the changed table too and may do it first, dropping
    /// and adding partitions for a moment, so a refusal from partx says
    /// nothing: where the partition is in the end does.
    fn take_over(&mut self, how: &str, number: u32, path: &str, device: &str, start: u64, size: u64) -> Result<(), String> {
        for attempt in 1.. {
            self.settle()?;
            if self.note(device, start, size).is_ok() {
                return Ok(());
            }
            if attempt == 6 {
                break;
            }
            if attempt > 1 {
                std::thread::sleep(Duration::from_millis(250 * attempt));
            }
            let _ = self.try_cmd(Cmd::new("partx", [how, "--nr", &number.to_string(), path]));
        }
        self.note(device, start, size)
    }

    fn take_over_all(&mut self, partitions: &[plan::NewPart], path: &str) -> Result<(), String> {
        for p in partitions {
            self.take_over("--add", p.number, path, &p.device, p.start, p.size)?;
        }
        // Taking over a later one may have moved an earlier one again.
        self.settle()?;
        partitions.iter().try_for_each(|p| self.note(&p.device, p.start, p.size))
    }

    /// A shared EFI partition must have room; looked at read-only.
    fn shared_esp(&mut self) -> Result<(), String> {
        let Some(esp) = self.plan.layout.esp.clone().filter(|_| self.plan.layout.esp_at == "/efi") else { return Ok(()) };
        if self.plan.steps.iter().any(|s| matches!(s, Step::Format { device, .. } if *device == esp)) {
            return Ok(());
        }
        let look = self.places.target.with_extension("esp");
        fs::create_dir_all(&look).map_err(|e| io("mount point", e))?;
        let at = look.to_string_lossy().into_owned();
        self.cmd(Cmd::new("mount", ["-o", "ro", &esp, &at]))?;
        let room = self.try_cmd(Cmd::new("df", ["--block-size=1", "--output=avail", &at]));
        let _ = self.try_cmd(Cmd::new("umount", [&at]));
        let free: u64 = room?.text().lines().last().unwrap_or("").trim().parse().map_err(|_| "Could not see how full the EFI partition is.")?;
        if free < 16 * MIB {
            return Err("The EFI partition is almost full. Free at least 16 MB on it first.".into());
        }
        Ok(())
    }

    fn settle(&mut self) -> Result<(), String> {
        // On a slow or busy computer this takes minutes at times. Running out
        // of time is no reason to stop half way: each step looks for itself
        // whether its device is there and the right one.
        self.try_cmd(Cmd::new("udevadm", ["settle", "--timeout=180"])).map(drop)
    }

    fn disk_step(&mut self, step: &Step, sector: u64, password: &Secret, key: Option<&Secret>) -> Result<(), String> {
        match step {
            Step::WipeDisk { disk, partitions } => {
                self.step(0, "Preparing the disk");
                for dev in partitions.iter().chain([disk]) {
                    let dev = self.sure(dev)?;
                    self.wiped = true;
                    self.cmd(Cmd::new("wipefs", ["--all", "--quiet", &dev]))?;
                }
                // The partitions are forgotten along with the table.
                self.checked.retain(|d, _| d == disk);
                self.settle()?;
            }
            Step::WriteTable { disk, partitions } => {
                let script = "label: gpt\n".to_string() + &sfdisk_lines(partitions, sector);
                let path = self.sure(disk)?;
                self.cmd(Cmd::new("sfdisk", ["--quiet", "--wipe", "always", "--wipe-partitions", "always", &path]).text(script))?;
                // The old partitions are gone, and their names with them.
                self.checked.retain(|d, _| d == disk);
                self.take_over_all(partitions, &path)?;
            }
            Step::ShrinkNtfs { device, bytes } => {
                self.step(0, "Making Windows smaller");
                let device = self.sure(device)?;
                self.ntfs_started = true;
                self.long(Cmd::new("ntfsresize", ["--size", &bytes.to_string(), &device]).text("y\n"), 0, 0, 80)?;
                self.ntfs_shrunk = true;
            }
            Step::ShrinkPartition { disk, number, start, size, device } => {
                let n = number.to_string();
                self.sure(device)?;
                let path = self.sure(disk)?;
                self.cmd(Cmd::new("sfdisk", ["--quiet", "--no-tell-kernel", "-N", &n, &path]).text(format!("size={}\n", size / sector)))?;
                self.partition_shrunk = true;
                // It is smaller now, on purpose.
                self.checked.remove(device);
                self.take_over("--update", *number, &path, device, *start, *size)?;
            }
            Step::AddPartitions { disk, partitions } => {
                let script = sfdisk_lines(partitions, sector);
                let path = self.sure(disk)?;
                self.partitions_added = true;
                self.cmd(Cmd::new("sfdisk", ["--quiet", "--append", "--no-tell-kernel", "--wipe-partitions", "always", &path]).text(script))?;
                self.take_over_all(partitions, &path)?;
            }
            Step::Format { device, fs, label } => {
                let name = device;
                let device = &self.sure(device)?;
                self.wiped = true;
                if !name.starts_with("/dev/mapper/") {
                    self.formatted.push(name.clone());
                }
                let cmd = match fs {
                    Fs::Vfat => Cmd::new("mkfs.fat", ["-F", "32", "-n", label, device]),
                    Fs::Ext4 => Cmd::new("mkfs.ext4", ["-F", "-q", "-L", label, device]),
                    Fs::Btrfs => Cmd::new("mkfs.btrfs", ["-f", "-q", "-L", label, device]),
                };
                self.cmd(cmd)?;
                self.settle()?;
            }
            Step::LuksFormat { device } => {
                self.step(0, "Locking the disk");
                self.formatted.push(device.clone());
                let device = &self.sure(device)?;
                self.wiped = true;
                self.cmd(
                    Cmd::new("cryptsetup", ["luksFormat", "--type", "luks2", "--pbkdf", "argon2id", "--batch-mode", "--key-file=-", device]).secret(password.clone()),
                )?;
                let device = &self.sure(&self.plan.layout.root.clone())?;
                let mut add = Cmd::new("cryptsetup", ["luksAddKey", "--pbkdf", "argon2id", "--batch-mode", "--key-file=-", device, "/dev/fd/3"]).secret(password.clone());
                add.fd3 = key.cloned();
                self.cmd(add)?;
                if let Some(key) = key {
                    (self.emit)(Event::Key { recovery_key: key.expose().to_string() });
                }
            }
            Step::LuksOpen { device } => {
                let device = &self.sure(device)?;
                self.cmd(Cmd::new("cryptsetup", ["open", "--key-file=-", device, MAPPER]).secret(password.clone()))?;
                self.luks_open = true;
                self.settle()?;
            }
            Step::Subvolumes { device } => {
                let top = self.places.target.with_extension("top");
                let device = self.sure(device)?;
                self.mount(&[], &device, &top)?;
                for name in ["@", "@home", "@cache", "@log", "@snapshots"] {
                    let path = top.join(name).to_string_lossy().into_owned();
                    self.cmd(Cmd::new("btrfs", ["subvolume", "create", &path]))?;
                }
                let at = top.to_string_lossy().into_owned();
                self.cmd(Cmd::new("umount", [&at]))?;
                self.mounts.pop();
            }
            _ => {}
        }
        Ok(())
    }

    /// The device holding the root file system.
    fn root_fs(&self) -> String {
        if self.plan.choice.encrypt { format!("/dev/mapper/{MAPPER}") } else { self.plan.layout.root.clone() }
    }

    /// (mount point, device, options) in the order they mount.
    fn mounts_of(&self) -> Vec<(&'static str, String, String)> {
        let l = &self.plan.layout;
        let root = self.root_fs();
        let btrfs = |sub: &str| format!("subvol=/{sub},compress=zstd:1");
        let mut out = vec![("/", root.clone(), btrfs("@"))];
        match &l.home {
            Some(home) => out.push(("/home", home.clone(), "defaults".into())),
            None => out.push(("/home", root.clone(), btrfs("@home"))),
        }
        out.push(("/var/cache", root.clone(), btrfs("@cache")));
        out.push(("/var/log", root.clone(), btrfs("@log")));
        out.push(("/.snapshots", root, btrfs("@snapshots")));
        if let Some(boot) = &l.boot {
            out.push(("/boot", boot.clone(), "defaults".into()));
        }
        if let Some(esp) = &l.esp {
            out.push((if l.esp_at == "/efi" { "/efi" } else { "/boot" }, esp.clone(), "umask=0077".into()));
        }
        out
    }

    /// Whether /home is a partition with somebody's files, to be left there.
    fn keeps_home(&self) -> bool {
        matches!(&self.plan.choice.mode, Mode::Own { home: Some(h), .. } if !h.format)
    }

    fn mount_target(&mut self, read_only: bool) -> Result<(), String> {
        for (at, device, options) in self.mounts_of() {
            if !read_only {
                self.shared_esp_opened |= at == "/efi";
                self.home_opened |= at == "/home" && self.keeps_home();
            }
            let options = if read_only { format!("ro,{options}") } else { options };
            let at = self.at(at);
            let device = self.sure(&device)?;
            self.mount(&["-o", &options], &device, &at)?;
        }
        Ok(())
    }

    /// Calamares "mount": what a chroot needs.
    fn mount_system(&mut self) -> Result<(), String> {
        let api: &[(&[&str], &str, &str)] = &[
            (&["-t", "proc"], "proc", "/proc"),
            (&["-t", "sysfs"], "sys", "/sys"),
            (&["--rbind", "--make-rslave"], "/dev", "/dev"),
            (&["-t", "tmpfs"], "tmpfs", "/run"),
            (&["--bind"], "/run/udev", "/run/udev"),
        ];
        for (args, source, at) in api {
            let at = self.at(at);
            self.mount(args, source, &at)?;
        }
        if self.plan.firmware.is_uefi() {
            let at = self.at("/sys/firmware/efi/efivars");
            self.mount(&["-t", "efivarfs"], "efivarfs", &at)?;
        }
        Ok(())
    }

    /// Calamares "unpackfs". Not `-S`: its holes in the kernel stop GRUB.
    fn copy_system(&mut self) -> Result<(), String> {
        self.step(1, "Copying Forge OS");
        let from = format!("{}/", self.places.source.to_string_lossy());
        let to = format!("{}/", self.places.target.to_string_lossy());
        let mut args = vec!["-aHAX", "--numeric-ids", "--no-inc-recursive", "--info=progress2"];
        args.extend(self.keeps_home().then_some(LEAVE_HOME));
        args.extend([from.as_str(), to.as_str()]);
        self.long(Cmd::new("rsync", args), 1, 0, 100)
    }

    fn uuid(&mut self, device: &str) -> Result<String, String> {
        let out = self.cmd(Cmd::new("blkid", ["--probe", "--match-tag", "UUID", "--output", "value", device]))?;
        let uuid = out.text().trim().to_string();
        if uuid.is_empty() || !uuid.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-') {
            return Err(format!("{device} has no usable UUID."));
        }
        Ok(uuid)
    }

    /// Calamares "fstab".
    fn fstab(&mut self) -> Result<(), String> {
        let mut text = String::from("# Written by the Forge OS setup.\n");
        for (at, device, options) in self.mounts_of() {
            let uuid = self.uuid(&device)?;
            let kind = self.cmd(Cmd::new("blkid", ["--probe", "--match-tag", "TYPE", "--output", "value", &device]))?.text().trim().to_string();
            let pass = if kind == "btrfs" { 0 } else if at == "/" { 1 } else { 2 };
            let options = if options == "defaults" { options } else { format!("defaults,{options}") };
            text.push_str(&format!("UUID={uuid} {at} {kind} {options} 0 {pass}\n"));
        }
        self.write("/etc/fstab", &text, 0o644)?;
        let crypttab = if self.plan.choice.encrypt {
            let root = self.plan.layout.root.clone();
            let uuid = self.uuid(&root)?;
            format!("# The initramfs unlocks this; see cryptdevice= on the kernel line.\n{MAPPER} UUID={uuid} none luks\n")
        } else {
            "# Nothing to unlock.\n".into()
        };
        self.write("/etc/crypttab", &crypttab, 0o600)
    }

    /// Calamares "machineid", "locale", "localecfg", "keyboard", "hwclock",
    /// "networkcfg" and the hostname half of "users".
    fn configure(&mut self) -> Result<(), String> {
        self.step(2, "Setting up your account");
        let c = self.plan.choice.clone();
        let target = self.places.target.to_string_lossy().into_owned();

        let id = self.at("/etc/machine-id");
        let _ = fs::remove_file(&id);
        let _ = fs::remove_file(self.at("/var/lib/dbus/machine-id"));
        self.cmd(Cmd::new("systemd-machine-id-setup", [format!("--root={target}")]))?;

        let gen_path = self.at("/etc/locale.gen");
        let mut wanted = vec![c.locale.clone(), "en_US.UTF-8".to_string()];
        wanted.dedup();
        let mut text: String = fs::read_to_string(&gen_path).unwrap_or_default().lines().map(|l| format!("{l}\n")).collect();
        for locale in &wanted {
            let line = format!("{locale} UTF-8");
            if !text.lines().any(|l| l.trim() == line) {
                text.push_str(&format!("{line}\n"));
            }
        }
        self.write("/etc/locale.gen", &text, 0o644)?;
        self.cmd(self.chroot(&["locale-gen"]))?;
        self.write("/etc/locale.conf", &format!("LANG={}\n", c.locale), 0o644)?;

        let zone = self.at("/etc/localtime");
        let _ = fs::remove_file(&zone);
        std::os::unix::fs::symlink(format!("/usr/share/zoneinfo/{}", c.timezone), &zone).map_err(|e| io("/etc/localtime", e))?;

        let (layout, variant) = (&c.keyboard.layout, &c.keyboard.variant);
        self.write("/etc/vconsole.conf", &format!("KEYMAP={}\nXKBLAYOUT={layout}\nXKBVARIANT={variant}\n", c.console_keymap()), 0o644)?;
        self.write(
            "/etc/X11/xorg.conf.d/00-keyboard.conf",
            &format!(
                "Section \"InputClass\"\n    Identifier \"system-keyboard\"\n    MatchIsKeyboard \"on\"\n    Option \"XkbLayout\" \"{layout}\"\n    Option \"XkbVariant\" \"{variant}\"\nEndSection\n"
            ),
            0o644,
        )?;

        let host = &c.hostname;
        self.write("/etc/hostname", &format!("{host}\n"), 0o644)?;
        self.write("/etc/hosts", &format!("127.0.0.1 localhost\n::1       localhost ip6-localhost ip6-loopback\n127.0.1.1 {host}\n"), 0o644)?;

        // A clock that can't be set must not undo an install.
        let _ = self.try_cmd(self.chroot(&["hwclock", "--systohc", "--utc"]));

        let from = self.places.live_etc.join("NetworkManager/system-connections");
        if let Ok(entries) = fs::read_dir(&from) {
            for entry in entries.flatten() {
                let Ok(text) = fs::read_to_string(entry.path()) else { continue };
                // For the live user alone it would be for nobody there.
                let text: String = text.lines().filter(|l| !l.starts_with("permissions=")).map(|l| format!("{l}\n")).collect();
                let name = entry.file_name().to_string_lossy().into_owned();
                self.write(&format!("/etc/NetworkManager/system-connections/{name}"), &text, 0o600)?;
            }
        }
        self.progress(2, 30);
        Ok(())
    }

    /// Calamares "removeuser", then "users" and "displaymanager". The live
    /// user goes first so that the new one gets the first user number.
    fn account(&mut self, password: &Secret) -> Result<(), String> {
        let c = self.plan.choice.clone();
        let user = c.account.username.as_str();
        // A kept /home is somebody's: nothing on it is removed.
        let kept_partition = self.keeps_home();
        if self.try_cmd(self.chroot(&["id", "liveuser"]))?.ok() {
            let mut userdel = vec!["userdel", "--force"];
            if !kept_partition {
                userdel.push("--remove");
            }
            userdel.push("liveuser");
            self.cmd(self.chroot(&userdel))?;
        }
        for group in GROUPS_OF_A_USER {
            self.cmd(self.chroot(&["groupadd", "--force", "--system", group]))?;
        }
        let groups = GROUPS_OF_A_USER.join(",");
        let home = format!("/home/{user}");
        // What an old /home holds was written by somebody else. A link there
        // would be followed from the live system, or by chmod into the new one,
        // so anything but a real folder is moved aside, untouched.
        let kept = match fs::symlink_metadata(self.at(&home)) {
            Ok(found) if found.is_dir() => true,
            Ok(_) => {
                let aside = (1..).map(|n| self.at(&format!("{home}.from-before-{n}"))).find(|p| p.symlink_metadata().is_err()).expect("a free name");
                self.log.line(&format!("{home} was not a folder; moved to {}", aside.file_name().unwrap_or_default().to_string_lossy()));
                fs::rename(self.at(&home), &aside).map_err(|e| io(&home, e))?;
                false
            }
            Err(_) => false,
        };
        self.cmd(self.chroot(&["useradd", "--create-home", "--user-group", "--shell", "/bin/zsh", "--comment", &c.account.full_name, "--groups", &groups, user]))?;
        self.cmd(self.chroot(&["chpasswd"]).secret(Secret::new(format!("{user}:{}\n", password.expose()))))?;

        let own = format!("{user}:{user}");
        // A kept /home may hold files from another user number. --recursive
        // changes links themselves, never what they point at.
        if kept {
            self.cmd(self.chroot(&["chown", "--recursive", &own, &home]))?;
        }
        self.cmd(self.chroot(&["chmod", "700", &home]))?;

        // Hearth takes its keyboard from forge.toml, not from the system. It is
        // written inside the new system as the new user, so that no link in an
        // old home can lead root anywhere.
        let text = format!("[input]\nkeyboard_layout = \"{}\"\nkeyboard_variant = \"{}\"\n", c.keyboard.layout, c.keyboard.variant);
        let root = self.places.target.to_string_lossy().into_owned();
        let as_user = format!("--userspec={own}");
        let wrote = self.try_cmd(Cmd::new("chroot", [as_user.as_str(), &root, "sh", "-c", WRITE_KEYBOARD, "sh", &home]).text(text))?;
        if !wrote.ok() {
            self.log.line("The keyboard could not be saved for the desktop; it can be set in Settings.");
        }
        self.progress(2, 80);

        // Calamares "packages": what only the live medium needs.
        for package in LIVE_ONLY_PACKAGES {
            if self.try_cmd(self.chroot(&["pacman", "-Qq", package]))?.ok() {
                self.cmd(self.chroot(&["pacman", "-Rs", "--noconfirm", package]))?;
            }
        }
        // Calamares "contextualprocess@tier": write the tier and remove what
        // it leaves out. A computer with more on it still works.
        if !self.plan.choice.tier.is_empty() {
            let tier = self.plan.choice.tier.clone();
            if !self.try_cmd(self.chroot(&["forge-tier", "apply", &tier, "--trim"]))?.ok() {
                self.log.line("The choice for this computer could not be applied; all the software stays.");
            }
        }
        Ok(())
    }

    /// Whether Windows' loader is on the EFI partition that is shared with it.
    fn shares_with_windows(&self) -> bool {
        self.plan.layout.esp_at == "/efi" && self.at("/efi/EFI/Microsoft/Boot/bootmgfw.efi").is_file()
    }

    /// In the menu right after Forge OS: before the firmware's settings (30_), as
    /// only three rows show at once.
    fn windows_entry(&mut self) -> Result<(), String> {
        let Some(esp) = self.plan.layout.esp.clone() else { return Ok(()) };
        let uuid = self.uuid(&esp)?;
        let text = format!(
            "#!/bin/sh\nexec tail -n +3 $0\nmenuentry 'Windows' --class windows {{\n    insmod part_gpt\n    insmod fat\n    search --no-floppy --fs-uuid --set=root {uuid}\n    chainloader /EFI/Microsoft/Boot/bootmgfw.efi\n}}\n"
        );
        self.write("/etc/grub.d/12_windows", &text, 0o755)
    }

    /// Calamares "shellprocess@nvidia": the driver, found, downloaded and set
    /// up by itself. After forge-postinstall.sh (pacman's keys and lists, the
    /// start-up image's settings) and before the start menu is written, which
    /// takes the driver's kernel setting. Setup goes on whatever happens to it:
    /// the open driver starts the computer, and a service tries again there.
    fn graphics_card(&mut self) -> Result<(), String> {
        let found = self.try_cmd(self.chroot(&["forge-nvidia", "detect"]))?;
        let card: serde_json::Value = serde_json::from_str(found.text().trim()).unwrap_or_default();
        if card["supported"] == true {
            self.step(3, "Setting up the NVIDIA graphics card (a download of about 450 MB)");
        } else if card.is_object() {
            return Ok(());
        }
        // If the card could not be looked up, the script tries, or leaves it
        // to the first start.
        // The script limits its downloads. This is only for something that
        // hangs for good: it could stop pacman half way through installing.
        let done = self.long(self.chroot(&["timeout", "--kill-after=30", "10800", "/usr/local/bin/forge-nvidia-setup", "installer"]), 3, 40, 80);
        if let Err(why) = done {
            self.log.line(&format!("The NVIDIA driver is left for the first start with internet: {why}"));
            // The script's own limit may have ended a download.
            self.unlock_pacman();
            // It may have been stopped half way: without its settings and with
            // whole start-up images the open driver is used.
            let _ = fs::remove_file(self.at("/etc/modprobe.d/forge-nvidia.conf"));
            // nvidia-utils keeps the open driver away too; a file of the same
            // name in /etc is read in place of its own.
            if self.at("/usr/lib/modprobe.d/nvidia-utils.conf").exists() {
                let text = "# Forge OS: the NVIDIA driver isn't complete, so the open one may start.\n";
                fs::write(self.at("/etc/modprobe.d/nvidia-utils.conf"), text).map_err(|e| io("nvidia-utils.conf", e))?;
            }
            let _ = self.try_cmd(self.chroot(&["systemctl", "enable", "forge-nvidia-setup.service"]));
            self.cmd(self.chroot(&["mkinitcpio", "-P"]))?;
        }
        Ok(())
    }

    /// The chosen program groups, after the graphics driver (the games' Vulkan
    /// drivers ask for it). One that can't be had is left for Welcome: setup
    /// goes on. Returns the names of those. An error is a system that was left
    /// half updated, which must not be called installed.
    fn program_groups(&mut self) -> Result<Vec<String>, String> {
        let chosen = std::mem::take(&mut self.groups);
        let count = chosen.len();
        let mut missed = Vec::new();
        let mut spent = Duration::ZERO;
        for (i, group) in chosen.into_iter().enumerate() {
            let at = |n: usize| (80 + 15 * n / count) as u8;
            if let Err(why) = self.program_group(&group, &mut spent, at(i), at(i + 1)) {
                if self.half_updated {
                    return Err("Adding the programs stopped while the new system was being updated, so it can't be relied on. Install again, without programs this time; Welcome can add them later.".into());
                }
                self.log.line(&format!("{} is left for Welcome: {why}", group.name));
                missed.push(group.name);
            }
            self.progress(3, at(i + 1));
        }
        Ok(missed)
    }

    /// Downloads first, under a time limit, and only then installs, without
    /// one: a pacman that is stopped half way through installing damages the
    /// system.
    fn program_group(&mut self, group: &Group, spent: &mut Duration, from: u8, to: u8) -> Result<(), String> {
        self.step(3, &format!("Downloading {}", group.name));
        // Only what isn't there: what is (the kernel's headers, which the
        // graphics driver was built with) stays at its version.
        let asked: Vec<&str> = ["pacman", "-T", "--"].into_iter().chain(group.packages.iter().map(String::as_str)).collect();
        let out = self.try_cmd(self.chroot(&asked))?;
        if out.ok() {
            return Ok(());
        }
        let text = out.text();
        let wanted: Vec<&str> = group.packages.iter().map(String::as_str).filter(|p| text.lines().any(|l| l.trim() == *p)).collect();
        if wanted.is_empty() {
            return Err("pacman could not say what is missing".into());
        }

        // The lists are today's, the system is the stick's: Arch supports no
        // mix, so everything older is updated in the same go. Not a kernel the
        // graphics driver was just built for (its headers are there): nothing
        // leans on its version, and the first ordinary update brings it,
        // checked. Any other goes along, so that headers a group asks for fit.
        let headers: Vec<String> = self.kernels()?.into_iter().map(|(k, _)| format!("{k}-headers")).collect();
        let ask: Vec<&str> = ["pacman", "-T", "--"].into_iter().chain(headers.iter().map(String::as_str)).collect();
        let without = self.try_cmd(self.chroot(&ask))?.text();
        let held: Vec<String> = headers.iter().filter(|h| !without.lines().any(|l| l.trim() == *h)).flat_map(|h| [h.clone(), h.trim_end_matches("-headers").to_string()]).collect();
        let kernels = format!("--ignore={}", held.join(","));

        self.room_for(&wanted, &kernels)?;

        let middle = from + (to - from) / 2;
        for attempt in 1.. {
            let left = GROUP_DOWNLOADS.saturating_sub(*spent).as_secs();
            if left == 0 {
                return Err("the time for downloads is used up".into());
            }
            let left = left.to_string();
            let download: Vec<&str> =
                ["timeout", "--kill-after=30", &left, "pacman", "-Suw", "--needed", "--noconfirm", &kernels, "--"].into_iter().chain(wanted.iter().copied()).collect();
            let began = Instant::now();
            let done = self.long_out(self.chroot(&download), 3, from, middle);
            *spent += began.elapsed();
            let done = done?;
            // 124: stopped by `timeout`; 137 or a signal: it had to kill.
            if matches!(done.code, 124 | 137 | -1) {
                self.unlock_pacman();
            }
            if done.ok() {
                break;
            }
            // pacman gives up on everything when one file stalls for ten
            // seconds. What did come is kept, so the next try goes on from there.
            if attempt == DOWNLOAD_TRIES || !done.stderr.contains("failed retrieving file") {
                return Err(format!("the download failed (exit {})", done.code));
            }
            self.log.line("a file did not come; trying again");
        }

        self.step(3, &format!("Installing {}", group.name));
        let install: Vec<&str> = ["pacman", "-Su", "--needed", "--noconfirm", &kernels, "--"].into_iter().chain(wanted.iter().copied()).collect();
        let done = self.long_out(self.chroot(&install), 3, middle, to)?;
        if done.ok() {
            return Ok(());
        }
        // It checks everything first, and only then says what it replaces.
        self.half_updated = done.text().lines().any(|l| ["installing ", "upgrading ", "removing "].iter().any(|w| l.trim_start().starts_with(w)));
        Err(format!("the installation failed (exit {})", done.code))
    }

    /// Whether the disk has room for these programs. pacman can't tell: it does
    /// not know the new system's disk from in there.
    fn room_for(&mut self, wanted: &[&str], kernels: &str) -> Result<(), String> {
        let ask: Vec<&str> = ["pacman", "-Su", "--needed", "--noconfirm", kernels, "--print", "--print-format", "%s", "--"].into_iter().chain(wanted.iter().copied()).collect();
        let listed = self.try_cmd(self.chroot(&ask))?;
        if !listed.ok() {
            // Without package lists: the download says so.
            return Ok(());
        }
        let download: u64 = listed.text().lines().filter_map(|l| l.trim().parse::<u64>().ok()).sum();
        let at = self.places.target.to_string_lossy().into_owned();
        let free = self.try_cmd(Cmd::new("df", ["--block-size=1", "--output=avail", &at]))?;
        let free: u64 = free.text().lines().last().unwrap_or("").trim().parse().map_err(|_| "could not see how much room there is")?;
        // Packed they take about a quarter of what they do unpacked, and the
        // packed files stay; and a system needs air.
        if free < download * 5 + ROOM_LEFT {
            return Err(format!("not enough room: {} MB to download, {} MB free", download >> 20, free >> 20));
        }
        Ok(())
    }

    /// Takes away the lock a pacman we stopped has left, unless one is still at
    /// work in the new system.
    fn unlock_pacman(&mut self) {
        let lock = self.at("/var/lib/pacman/db.lck");
        if lock.exists() && !pacman_in(&self.places.target) {
            self.log.line("removing the lock the stopped download left");
            if let Err(e) = fs::remove_file(&lock) {
                self.log.line(&format!("the lock stayed: {e}"));
            }
        }
    }

    /// Calamares "shellprocess" (forge-postinstall.sh, run as it is) and
    /// "bootloader".
    fn bootloader(&mut self) -> Result<Vec<String>, String> {
        self.step(3, "Making it start on its own");
        self.long(self.chroot(&["/usr/local/bin/forge-postinstall.sh"]), 3, 0, 40)?;
        self.progress(3, 40);
        let card = self.graphics_card();
        self.progress(3, 80);
        let missed = if card.is_ok() { self.program_groups() } else { Ok(Vec::new()) };
        // pacman's key agent would keep the new system's disk busy.
        let _ = self.try_cmd(self.chroot(&["gpgconf", "--homedir", "/etc/pacman.d/gnupg", "--kill", "all"]));
        card?;
        let missed = missed?;
        self.step(3, "Making it start on its own");
        if let Some(disk) = self.plan.layout.bios_disk.clone() {
            self.sure(&disk)?;
            self.loader_started = true;
            self.cmd(self.chroot(&["grub-install", "--target=i386-pc", "--recheck", &disk]))?;
        } else {
            let (target, fallback) = match self.plan.firmware {
                plan::Firmware::Uefi32 => ("i386-efi", "BOOTIA32.EFI"),
                _ => ("x86_64-efi", "BOOTX64.EFI"),
            };
            let esp_at = self.plan.layout.esp_at.clone();
            let dir = format!("--efi-directory={esp_at}");
            let id = format!("--bootloader-id={BOOT_ID}");
            let removable = self.at(&format!("{esp_at}/EFI/BOOT/{fallback}"));
            let built = self.at(&format!("{esp_at}/EFI/{BOOT_ID}/grub{}.efi", if target == "i386-efi" { "ia32" } else { "x64" }));
            // One an earlier install of ours left points at a /boot that is gone.
            let ours = fs::read(&removable).ok().zip(fs::read(&built).ok()).is_some_and(|(a, b)| a == b);
            self.loader_started = true;
            self.cmd(self.chroot(&["grub-install", &format!("--target={target}"), &dir, &id, "--recheck"]))?;
            // The path firmware tries when it forgets its entries. On a shared
            // partition it may be Windows' own, which stays.
            if matches!(self.plan.choice.mode, Mode::Erase) || ours || !removable.exists() {
                removable.parent().map(fs::create_dir_all).transpose().map_err(|e| io("EFI/BOOT", e))?;
                fs::copy(&built, &removable).map_err(|e| io("copying the fallback loader", e))?;
            }
        }
        self.cmd(self.chroot(&["grub-mkconfig", "-o", "/boot/grub/grub.cfg"]))?;
        // os-prober finds Windows, where it is installed and does its work.
        if self.shares_with_windows() && !self.read("/boot/grub/grub.cfg")?.contains("bootmgfw.efi") {
            self.windows_entry()?;
            self.cmd(self.chroot(&["grub-mkconfig", "-o", "/boot/grub/grub.cfg"]))?;
        }
        Ok(missed)
    }

    fn kernels(&self) -> Result<Vec<(String, PathBuf)>, String> {
        let modules = self.at("/usr/lib/modules");
        let mut found: Vec<(String, PathBuf)> = fs::read_dir(&modules)
            .map_err(|e| io("modules", e))?
            .flatten()
            .filter(|d| d.path().join("vmlinuz").is_file())
            .filter_map(|d| fs::read_to_string(d.path().join("pkgbase")).ok().map(|n| (n.trim().to_string(), d.path().join("vmlinuz"))))
            .collect();
        found.sort();
        if found.is_empty() { Err("No kernel is on the new system.".into()) } else { Ok(found) }
    }

    fn read(&self, path: &str) -> Result<String, String> {
        fs::read_to_string(self.at(path)).map_err(|e| io(path, e))
    }

    /// Opens the result afresh and looks at it (rule 7).
    fn verify(&mut self, password: &Secret, key: Option<&Secret>) -> Result<(), String> {
        self.step(4, "Checking that it will start");
        let l = self.plan.layout.clone();
        if self.plan.choice.encrypt {
            for secret in [Some(password), key].into_iter().flatten() {
                self.cmd(Cmd::new("cryptsetup", ["open", "--test-passphrase", "--key-file=-", &l.root]).secret(secret.clone()))?;
            }
            self.cmd(Cmd::new("cryptsetup", ["open", "--key-file=-", &l.root, MAPPER]).secret(password.clone()))?;
            self.luks_open = true;
            self.settle()?;
        }
        self.mount_target(true)?;
        self.progress(4, 30);

        let fail = |what: String| Err(format!("The check failed: {what}."));
        let grub = self.read("/boot/grub/grub.cfg")?;
        for (name, source) in self.kernels()? {
            let copy = self.at(&format!("/boot/vmlinuz-{name}"));
            let same = fs::read(&copy).ok().zip(fs::read(&source).ok()).is_some_and(|(a, b)| a == b && !a.is_empty());
            if !same {
                return fail(format!("the kernel {name} in /boot is missing or damaged"));
            }
            let image = self.at(&format!("/boot/initramfs-{name}.img"));
            if fs::metadata(&image).map_or(0, |m| m.len()) == 0 {
                return fail(format!("there is no initramfs for {name}"));
            }
            if !grub.contains(&format!("vmlinuz-{name}")) || !grub.contains(&format!("initramfs-{name}.img")) {
                return fail(format!("the boot menu has no entry for {name}"));
            }
        }
        let root_uuid = self.uuid(&self.root_fs())?;
        if !grub.contains(&root_uuid) && !grub.contains(&self.root_fs()) {
            return fail("the boot menu doesn't point at the new system".into());
        }

        let fstab = self.read("/etc/fstab")?;
        for (at, device, _) in self.mounts_of() {
            let uuid = self.uuid(&device)?;
            let listed = fstab.lines().any(|line| {
                let mut f = line.split_whitespace();
                f.next() == Some(&format!("UUID={uuid}")) && f.next() == Some(at)
            });
            if !listed {
                return fail(format!("fstab has no right line for {at}"));
            }
        }
        if self.plan.choice.encrypt {
            let uuid = self.uuid(&l.root)?;
            if !self.read("/etc/crypttab")?.contains(&uuid) {
                return fail("crypttab doesn't name the locked disk".into());
            }
            if !grub.contains(&format!("cryptdevice=UUID={uuid}:{MAPPER}")) {
                return fail("the boot menu doesn't unlock the disk".into());
            }
        }

        if let Some(disk) = &l.bios_disk {
            if !self.system.head(disk, 440)?.windows(4).any(|w| w == b"GRUB") {
                return fail("the boot loader isn't on the disk".into());
            }
        } else {
            let loader = if self.plan.firmware == plan::Firmware::Uefi32 { "grubia32.efi" } else { "grubx64.efi" };
            if fs::metadata(self.at(&format!("{}/EFI/{BOOT_ID}/{loader}", l.esp_at))).map_or(0, |m| m.len()) == 0 {
                return fail("the boot loader isn't on the EFI partition".into());
            }
            let esp = l.esp.clone().unwrap_or_default();
            let id = self.cmd(Cmd::new("blkid", ["--probe", "--match-tag", "PART_ENTRY_UUID", "--output", "value", &esp]))?.text().trim().to_string();
            let entries = self.cmd(Cmd::new("efibootmgr", ["--verbose"]))?.text();
            if !has_boot_entry(&entries, &id, &format!("\\EFI\\{BOOT_ID}\\{loader}")) {
                return fail("the computer has no start-up entry for this Forge OS".into());
            }
        }
        if self.plan.firmware.is_uefi() && self.system.machine(self.run, false)?.secure_boot {
            return fail("Secure Boot is on, and these start-up files aren't signed".into());
        }
        if self.shares_with_windows() && !grub.contains("bootmgfw.efi") {
            return fail("the boot menu has no entry for Windows".into());
        }

        let user = &self.plan.choice.account.username;
        let entry = |file: &str, name: &str| -> Result<Vec<String>, String> {
            let text = self.read(file)?;
            let line = text.lines().find(|l| l.split(':').next() == Some(name)).map(|l| l.split(':').map(str::to_string).collect());
            line.ok_or_else(|| format!("The check failed: {name} is not in {file}."))
        };
        if entry("/etc/passwd", user)?.get(5) != Some(&format!("/home/{user}")) || !self.at(&format!("/home/{user}")).is_dir() {
            return fail("the account has no home folder".into());
        }
        if !entry("/etc/shadow", user)?.get(1).is_some_and(|h| h.starts_with('$')) {
            return fail("the account has no password".into());
        }
        if !entry("/etc/group", "wheel")?.get(3).is_some_and(|m| m.split(',').any(|m| m == user)) {
            return fail("the account can't make changes to the system".into());
        }
        if !entry("/etc/shadow", "root")?.get(1).is_some_and(|h| h.starts_with('!') || h.starts_with('*')) {
            return fail("the root account is not locked".into());
        }
        if self.at("/etc/sddm.conf.d/autologin.conf").exists() || self.at("/etc/passwd").exists() && self.read("/etc/passwd")?.lines().any(|l| l.starts_with("liveuser:")) {
            return fail("the live session's sign-in is still there".into());
        }
        self.progress(4, 90);
        Ok(())
    }

    /// The `Ok` value is a note for the screen about something that went wrong
    /// once the new system had already passed its check.
    fn all(&mut self, password: &Secret, key: Option<&Secret>) -> Result<Option<String>, String> {
        self.preflight(password)?;
        let sector = self.system.machine(self.run, false)?.disks.iter().find(|d| d.path == self.plan.choice.disk.path).map_or(512, |d| d.sector);
        self.save_table()?;
        // --- from here on the disk is written ---
        for step in &self.plan.steps {
            self.disk_step(step, sector, password, key)?;
        }
        self.mount_target(false)?;
        self.copy_system()?;
        self.mount_system()?;
        self.configure()?;
        self.fstab()?;
        self.account(password)?;
        let missed = self.bootloader()?;
        let log = fs::read_to_string(&self.log.path).unwrap_or_default();
        // A copy of the log is nice to have, not a reason to stop.
        if let Err(e) = self.write("/var/log/crucible-install.log", &log, 0o600) {
            self.log.line(&format!("the log was not copied: {e}"));
        }
        self.release()?;
        self.verify(password, key)?;
        let open = self.release().err().map(|e| {
            self.log.line(&format!("== after the check: {e}"));
            format!("{OS_NAME} is installed and passed its check, but setup couldn't close the disk cleanly. Restart now, before doing anything else with the disk.")
        });
        let missing = (!missed.is_empty()).then(|| {
            let (names, verb) = match missed.split_last() {
                Some((last, rest)) if !rest.is_empty() => (format!("{} and {last}", rest.join(", ")), "aren't"),
                _ => (missed.join(""), "isn't"),
            };
            format!("{names} {verb} installed: the download or the installation failed, or the disk has no room. Welcome, after you sign in, can get what is missing once you are online.")
        });
        let notes: Vec<String> = open.into_iter().chain(missing).collect();
        Ok((!notes.is_empty()).then(|| notes.join(" ")))
    }
}

/// Carries out `plan`. Every message for the screens goes to `emit`; the last is
/// `Done` or `Failed`.
pub fn install(
    plan: &Plan,
    password: &Secret,
    run: &mut dyn Runner,
    system: &mut dyn System,
    places: &Places,
    log: &mut Log,
    emit: &mut dyn FnMut(Event),
) -> bool {
    let key = match plan.choice.encrypt.then(recovery_key).transpose() {
        Ok(k) => k,
        Err(message) => {
            emit(Event::Failed { message, disk_state: "Nothing on any disk was changed.".into(), log: String::new() });
            return false;
        }
    };
    log.line(&format!("plan: {}", serde_json::to_string(plan).unwrap_or_default()));
    let mut r = Run {
        plan,
        run,
        system,
        places,
        log,
        emit,
        mounts: Vec::new(),
        luks_open: false,
        wiped: false,
        ntfs_started: false,
        ntfs_shrunk: false,
        partition_shrunk: false,
        partitions_added: false,
        formatted: Vec::new(),
        shared_esp_opened: false,
        home_opened: false,
        loader_started: false,
        percent: 0,
        checked: HashMap::new(),
        groups: Vec::new(),
        half_updated: false,
    };
    match r.all(password, key.as_ref()) {
        Ok(note) => {
            r.log.line("== done");
            (r.emit)(Event::Progress { percent: 100 });
            (r.emit)(Event::Done { recovery_key: key.map(|k| k.expose().to_string()), note });
            true
        }
        Err(message) => {
            r.log.line(&format!("== stopped: {message}"));
            let mut disk_state = r.disk_state();
            if let Err(e) = r.release() {
                disk_state = format!("{disk_state} {e} Restart the computer before doing anything else with the disk.");
            }
            let log = r.log.path.to_string_lossy().into_owned();
            (r.emit)(Event::Failed { message, disk_state, log });
            false
        }
    }
}
