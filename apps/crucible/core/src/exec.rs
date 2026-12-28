//! Carrying a plan out (safety rules 1, 2, 6, 7, 8).
//!
//! `install` reads and checks first, writes only after that, and on any failure
//! unmounts and closes what it opened and says what state the disk is in. The
//! last thing it does is open the result again and look at it.
//!
//! The steps Calamares ran are here, each marked with the module it stands for.

use std::fs;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::choice::Mode;
use crate::plan::{self, Fs, MAPPER, NewPart, Plan, Step};
use crate::runner::{Cmd, Out, Runner};
use crate::secrets::{Secret, password_problem, recovery_key};
use crate::system::System;
use crate::{BOOT_ID, MIB, OS_NAME};

/// What the screens are told, one JSON object a line.
#[derive(Serialize, Clone, Debug, PartialEq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    /// `group` is the screen's list: 0 preparing, 1 copying, 2 account,
    /// 3 start-up, 4 checking.
    Step { group: u8, label: String },
    Progress { percent: u8 },
    Done { recovery_key: Option<String> },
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
        Log { path: path.to_path_buf(), file: fs::File::create(path).ok() }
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

const LIVE_ONLY_PACKAGES: &[&str] = &["calamares", "memtest86+", "memtest86+-efi", "edk2-shell", "crucible"];
const GROUPS_OF_A_USER: &[&str] = &["users", "lp", "video", "network", "storage", "wheel", "audio"];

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
    ntfs_shrunk: bool,
    partition_shrunk: bool,
    partitions_added: bool,
    percent: u8,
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
        self.log.line(&format!("$ {}", cmd.line()));
        let name = cmd.program.clone();
        let mut lines = Vec::new();
        let (a, b) = GROUPS[group];
        let (emit, percent) = (&mut *self.emit, &mut self.percent);
        let out = self.run.run_lines(&cmd, &mut |line| match has_percent(line) {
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
            let why = out.stderr.lines().chain(lines.iter().map(String::as_str)).rfind(|l| !l.trim().is_empty()).unwrap_or("no message");
            return Err(format!("{name} failed: {}", crate::clean(why, 200)));
        }
        Ok(())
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
        // The live system links some of these elsewhere.
        if p.is_symlink() {
            fs::remove_file(&p).map_err(|e| io(path, e))?;
        }
        fs::write(&p, text).map_err(|e| io(path, e))?;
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
            _ if !(self.wiped || self.ntfs_shrunk || self.partitions_added) => "Nothing on any disk was changed.".into(),
            Mode::Erase => format!("{name} was already being written, so what was on it is gone. {OS_NAME} on it is not complete. Other disks were not touched."),
            Mode::Beside { .. } => {
                let shrunk = if self.partition_shrunk {
                    "Windows was made smaller and is otherwise as it was."
                } else {
                    "Windows' file system was made smaller; its partition and files are as they were."
                };
                let new = if self.partitions_added { format!(" The new partitions hold an unfinished {OS_NAME}.") } else { String::new() };
                format!("{shrunk} It will check its disk the next time it starts; let it.{new}")
            }
            Mode::Own { .. } => format!("The partitions you chose to erase are erased, and {OS_NAME} on them is not complete. The others were not touched."),
        }
    }

    // --- the steps ---

    /// Everything that can be found out without writing.
    fn preflight(&mut self, password: &Secret) -> Result<(), String> {
        self.step(0, "Checking the disk again");
        // The plan is checked before any device it names is even read.
        let machine = self.system.machine(self.run, true)?;
        plan::check(self.plan, &machine)?;
        if let Some(p) = password_problem(password.expose(), self.plan.choice.encrypt) {
            return Err(p.into());
        }
        if !self.places.source.join("usr/local/bin/forge-postinstall.sh").is_file() {
            return Err("The live system to copy isn't there.".into());
        }
        if !self.places.source.join("usr/share/zoneinfo").join(&self.plan.choice.timezone).is_file() {
            return Err("That time zone isn't known.".into());
        }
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
        // Last: nothing may have changed since the plan was made (rule 2).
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
        self.cmd(Cmd::new("udevadm", ["settle", "--timeout=30"])).map(drop)
    }

    fn disk_step(&mut self, step: &Step, sector: u64, password: &Secret, key: Option<&Secret>) -> Result<(), String> {
        match step {
            Step::WipeDisk { disk, partitions } => {
                self.step(0, "Preparing the disk");
                self.wiped = true;
                for dev in partitions.iter().chain([disk]) {
                    self.cmd(Cmd::new("wipefs", ["--all", "--quiet", dev]))?;
                }
                self.settle()?;
            }
            Step::WriteTable { disk, partitions } => {
                let script = "label: gpt\n".to_string() + &sfdisk_lines(partitions, sector);
                self.cmd(Cmd::new("sfdisk", ["--quiet", "--wipe", "always", "--wipe-partitions", "always", disk]).text(script))?;
                self.settle()?;
            }
            Step::ShrinkNtfs { device, bytes } => {
                self.step(0, "Making Windows smaller");
                self.ntfs_shrunk = true;
                self.long(Cmd::new("ntfsresize", ["--size", &bytes.to_string(), device]).text("y\n"), 0, 0, 80)?;
            }
            Step::ShrinkPartition { disk, number, size, .. } => {
                let n = number.to_string();
                self.cmd(Cmd::new("sfdisk", ["--quiet", "--no-tell-kernel", "-N", &n, disk]).text(format!("size={}\n", size / sector)))?;
                self.partition_shrunk = true;
                self.cmd(Cmd::new("partx", ["--update", "--nr", &n, disk]))?;
                self.settle()?;
            }
            Step::AddPartitions { disk, partitions } => {
                let script = sfdisk_lines(partitions, sector);
                self.partitions_added = true;
                self.cmd(Cmd::new("sfdisk", ["--quiet", "--append", "--no-tell-kernel", "--wipe-partitions", "always", disk]).text(script))?;
                for p in partitions {
                    self.cmd(Cmd::new("partx", ["--add", "--nr", &p.number.to_string(), disk]))?;
                }
                self.settle()?;
            }
            Step::Format { device, fs, label } => {
                self.wiped = true;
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
                self.wiped = true;
                self.cmd(
                    Cmd::new("cryptsetup", ["luksFormat", "--type", "luks2", "--pbkdf", "argon2id", "--batch-mode", "--key-file=-", device]).secret(password.clone()),
                )?;
                let mut add = Cmd::new("cryptsetup", ["luksAddKey", "--pbkdf", "argon2id", "--batch-mode", "--key-file=-", device, "/dev/fd/3"]).secret(password.clone());
                add.fd3 = key.cloned();
                self.cmd(add)?;
            }
            Step::LuksOpen { device } => {
                self.cmd(Cmd::new("cryptsetup", ["open", "--key-file=-", device, MAPPER]).secret(password.clone()))?;
                self.luks_open = true;
                self.settle()?;
            }
            Step::Subvolumes { device } => {
                let top = self.places.target.with_extension("top");
                self.mount(&[], device, &top)?;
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

    fn mount_target(&mut self, read_only: bool) -> Result<(), String> {
        for (at, device, options) in self.mounts_of() {
            let options = if read_only { format!("ro,{options}") } else { options };
            let at = self.at(at);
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
        self.long(Cmd::new("rsync", ["-aHAX", "--numeric-ids", "--no-inc-recursive", "--info=progress2", &from, &to]), 1, 0, 100)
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
        if self.try_cmd(self.chroot(&["id", "liveuser"]))?.ok() {
            self.cmd(self.chroot(&["userdel", "--force", "--remove", "liveuser"]))?;
        }
        for group in GROUPS_OF_A_USER {
            self.cmd(self.chroot(&["groupadd", "--force", "--system", group]))?;
        }
        let groups = GROUPS_OF_A_USER.join(",");
        let home = format!("/home/{user}");
        let kept = self.at(&home).is_dir();
        self.cmd(self.chroot(&["useradd", "--create-home", "--user-group", "--shell", "/bin/zsh", "--comment", &c.account.full_name, "--groups", &groups, user]))?;
        self.cmd(self.chroot(&["chpasswd"]).secret(Secret::new(format!("{user}:{}\n", password.expose()))))?;

        // Hearth takes its keyboard from forge.toml, not from the system.
        let toml = format!("{home}/.config/forge/forge.toml");
        if !self.at(&toml).exists() {
            let text = format!("[input]\nkeyboard_layout = \"{}\"\nkeyboard_variant = \"{}\"\n", c.keyboard.layout, c.keyboard.variant);
            self.write(&toml, &text, 0o644)?;
        }
        let own = format!("{user}:{user}");
        // A kept /home may hold files from another user number.
        let what = if kept { home.clone() } else { format!("{home}/.config") };
        self.cmd(self.chroot(&["chown", "--recursive", &own, &what]))?;
        self.cmd(self.chroot(&["chmod", "700", &home]))?;
        self.progress(2, 80);

        // Calamares "packages": what only the live medium needs.
        for package in LIVE_ONLY_PACKAGES {
            if self.try_cmd(self.chroot(&["pacman", "-Qq", package]))?.ok() {
                self.cmd(self.chroot(&["pacman", "-Rs", "--noconfirm", package]))?;
            }
        }
        Ok(())
    }

    fn windows_entry(&mut self) -> Result<(), String> {
        let Some(esp) = self.plan.layout.esp.clone() else { return Ok(()) };
        let loader = format!("{}/EFI/Microsoft/Boot/bootmgfw.efi", self.plan.layout.esp_at);
        if self.plan.layout.esp_at != "/efi" || !self.at(&loader).is_file() || self.at("/usr/bin/os-prober").exists() {
            return Ok(());
        }
        let uuid = self.uuid(&esp)?;
        let text = format!(
            "#!/bin/sh\nexec tail -n +3 $0\nmenuentry 'Windows' --class windows {{\n    insmod part_gpt\n    insmod fat\n    search --no-floppy --fs-uuid --set=root {uuid}\n    chainloader /EFI/Microsoft/Boot/bootmgfw.efi\n}}\n"
        );
        self.write("/etc/grub.d/35_windows", &text, 0o755)
    }

    /// Calamares "shellprocess" (forge-postinstall.sh, run as it is) and
    /// "bootloader".
    fn bootloader(&mut self) -> Result<(), String> {
        self.step(3, "Making it start on its own");
        self.long(self.chroot(&["/usr/local/bin/forge-postinstall.sh"]), 3, 0, 70)?;
        self.progress(3, 70);
        self.windows_entry()?;
        if let Some(disk) = self.plan.layout.bios_disk.clone() {
            self.cmd(self.chroot(&["grub-install", "--target=i386-pc", "--recheck", &disk]))?;
        } else {
            let (target, fallback) = match self.plan.firmware {
                plan::Firmware::Uefi32 => ("i386-efi", "BOOTIA32.EFI"),
                _ => ("x86_64-efi", "BOOTX64.EFI"),
            };
            let esp_at = self.plan.layout.esp_at.clone();
            let dir = format!("--efi-directory={esp_at}");
            let id = format!("--bootloader-id={BOOT_ID}");
            self.cmd(self.chroot(&["grub-install", &format!("--target={target}"), &dir, &id, "--recheck"]))?;
            // The path firmware tries when it forgets its entries. On a shared
            // partition it may be Windows' own, which stays.
            let removable = self.at(&format!("{esp_at}/EFI/BOOT/{fallback}"));
            if matches!(self.plan.choice.mode, Mode::Erase) || !removable.exists() {
                let built = self.at(&format!("{esp_at}/EFI/{BOOT_ID}/grub{}.efi", if target == "i386-efi" { "ia32" } else { "x64" }));
                removable.parent().map(fs::create_dir_all).transpose().map_err(|e| io("EFI/BOOT", e))?;
                fs::copy(&built, &removable).map_err(|e| io("copying the fallback loader", e))?;
            }
        }
        self.cmd(self.chroot(&["grub-mkconfig", "-o", "/boot/grub/grub.cfg"]))?;
        Ok(())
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
            let entries = self.cmd(Cmd::new("efibootmgr", [] as [&str; 0]))?.text();
            if !entries.contains(BOOT_ID) {
                return fail("the computer has no start-up entry for Forge OS".into());
            }
        }
        if self.at("/etc/grub.d/35_windows").exists() && !grub.contains("bootmgfw.efi") {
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

    fn all(&mut self, password: &Secret, key: Option<&Secret>) -> Result<(), String> {
        self.preflight(password)?;
        let sector = self.system.machine(self.run, false)?.disks.iter().find(|d| d.path == self.plan.choice.disk.path).map_or(512, |d| d.sector);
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
        self.bootloader()?;
        let log = fs::read_to_string(&self.log.path).unwrap_or_default();
        self.write("/var/log/crucible-install.log", &log, 0o600)?;
        self.release()?;
        self.verify(password, key)?;
        self.release()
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
        ntfs_shrunk: false,
        partition_shrunk: false,
        partitions_added: false,
        percent: 0,
    };
    match r.all(password, key.as_ref()) {
        Ok(()) => {
            r.log.line("== done");
            (r.emit)(Event::Progress { percent: 100 });
            (r.emit)(Event::Done { recovery_key: key.map(|k| k.expose().to_string()) });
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
