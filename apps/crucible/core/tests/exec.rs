//! The executor against a pretend computer: every program is recorded instead
//! of run, and the "disk" is a folder in the temporary directory.

mod common;

use std::cell::Cell;
use std::collections::{HashMap, VecDeque};
use std::fs;
use std::path::{Path, PathBuf};
use std::rc::Rc;

use common::*;
use crucible_core::GB;
use crucible_core::choice::{Home, Mode};
use crucible_core::exec::{Event, LEAVE_HOME, Log, Places, WRITE_KEYBOARD, look_only, has_boot_entry, install};
use crucible_core::facts::Shrink;
use crucible_core::plan::{Machine, Plan, Step, build};
use crucible_core::runner::{Cmd, Input, Out, Runner};
use crucible_core::secrets::Secret;
use crucible_core::system::{Identity, System, medium_sources, on_live_medium, secure_boot_is_on, taken_names};

const PASSWORD: &str = "Still-water 9:é";
const ASCII_PASSWORD: &str = "Still-water 9:x";

/// Programs that only read, whatever their arguments.
const READS: &[&str] = &["lsblk", "udevadm", "blkid", "df", "efibootmgr", "ntfsinfo", "ntfscat", "ntfsls", "sync"];

fn writes(c: &Cmd) -> bool {
    let has = |a: &str| c.args.iter().any(|x| x == a);
    match c.program.as_str() {
        p if READS.contains(&p) => false,
        "mount" => !c.args.windows(2).any(|w| w[0] == "-o" && w[1].split(',').any(|o| o == "ro")),
        "umount" => false,
        "ntfsresize" => !has("--no-action") && !has("--info"),
        "sfdisk" => !has("--dump"),
        "cryptsetup" => !has("--test-passphrase") && !has("close"),
        _ => true,
    }
}

struct Fake {
    target: PathBuf,
    /// The kernels of the copied system.
    kernels: &'static [&'static str],
    ran: Vec<Cmd>,
    /// Whether the pretend locked volume is open.
    open: bool,
    mounted: Vec<String>,
    /// The program (and a word of its arguments) that fails.
    fail: Option<(String, String)>,
    /// `fail` only counts once a command starting so has run.
    fail_after: Option<&'static str>,
    /// Once a command starting so has run, `Computer::shifted` has moved.
    move_after: Option<&'static str>,
    moved: Rc<Cell<bool>>,
    /// What grub-mkconfig leaves out, to see that the check notices.
    broken: Option<&'static str>,
    /// What efibootmgr lists.
    entry: String,
    /// What `forge-nvidia detect` says.
    card: &'static str,
    /// The command holding this word is stopped by `timeout`, leaving
    /// pacman's lock behind.
    hangs: Option<&'static str>,
    /// How many downloads lose a file before one goes through.
    stalls: u32,
    /// The disk is almost full; pacman stops in the middle of installing.
    full: bool,
    stops_inside: bool,
    /// Packages the copied system has already.
    installed: &'static [&'static str],
    /// Fills the /home that is looked at first, and the EFI partition.
    look: Option<fn(&Path)>,
    esp: Option<fn(&Path)>,
    /// What the kept /home is formatted with.
    home_kind: &'static str,
    /// Fills a kept /home once it is mounted.
    old_home: Option<fn(&Path)>,
    /// Once a command starting so has run, the disk's name belongs to another.
    swap_after: Option<&'static str>,
    swapped: Rc<Cell<bool>>,
    /// Whether the new partition table is on the pretend disk.
    repartitioned: Rc<Cell<bool>>,
}

const ESP_ID: &str = "5f0e7c1a-1111-4222-8333-944455566677";

fn entry(partition: &str) -> String {
    format!("BootCurrent: 0001\nBoot0001* forge-os\tHD(1,GPT,{partition},0x800,0x200000)/File(\\EFI\\forge-os\\grubx64.efi)\n")
}

impl Fake {
    fn put(&self, path: &str, text: &str) {
        let p = self.target.join(path);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, text).unwrap();
    }

    fn append(&self, path: &str, line: &str) {
        let old = fs::read_to_string(self.target.join(path)).unwrap_or_default();
        self.put(path, &format!("{old}{line}\n"));
    }

    fn uuid(device: &str) -> String {
        let n = device.bytes().map(u32::from).sum::<u32>() + device.len() as u32 * 1000;
        format!("{n:08x}-cafe")
    }

    /// What a chrooted program would have done to the new system.
    fn inside(&self, args: &[String]) {
        let args: Vec<&str> = args.iter().map(String::as_str).collect();
        match args[..] {
            ["useradd", .., name] => {
                self.append("etc/passwd", &format!("{name}:x:1000:1000::/home/{name}:/bin/zsh"));
                self.append("etc/shadow", &format!("{name}:!:1::::::"));
                fs::create_dir_all(self.target.join("home").join(name)).unwrap();
                self.put("etc/group", &format!("wheel:x:998:{name}\n"));
            }
            ["chpasswd"] => {
                let shadow = fs::read_to_string(self.target.join("etc/shadow")).unwrap();
                self.put("etc/shadow", &shadow.replace("asha:!", "asha:$6$x"));
            }
            ["/usr/local/bin/forge-postinstall.sh"] => {
                for k in self.kernels {
                    self.put(&format!("boot/vmlinuz-{k}"), k);
                    self.put(&format!("boot/initramfs-{k}.img"), "img");
                }
                let shadow = fs::read_to_string(self.target.join("etc/shadow")).unwrap();
                self.put("etc/shadow", &shadow.replace("root::", "root:!*:"));
            }
            ["grub-install", ..] => {
                for dir in ["boot", "efi"] {
                    self.put(&format!("{dir}/EFI/forge-os/grubx64.efi"), "grub");
                }
            }
            ["grub-mkconfig", ..] => {
                let fstab = fs::read_to_string(self.target.join("etc/fstab")).unwrap();
                let root = fstab.lines().find(|l| l.split_whitespace().nth(1) == Some("/")).unwrap().split_whitespace().next().unwrap().trim_start_matches("UUID=");
                let crypt = fs::read_to_string(self.target.join("etc/crypttab")).unwrap();
                let luks = crypt.lines().find(|l| l.starts_with("cryptroot")).map(|l| l.split_whitespace().nth(1).unwrap().trim_start_matches("UUID="));
                let menu: String = self.kernels.iter().map(|k| format!("linux /vmlinuz-{k} root=UUID={root}\ninitrd /initramfs-{k}.img\n")).collect();
                let mut cfg = format!("{menu}chainloader /EFI/Microsoft/Boot/bootmgfw.efi\n");
                if let Some(u) = luks {
                    cfg.push_str(&format!("cryptdevice=UUID={u}:cryptroot\n"));
                }
                if let Some(b) = self.broken {
                    cfg = cfg.replace(b, "");
                }
                self.put("boot/grub/grub.cfg", &cfg);
            }
            _ => {}
        }
    }
}

impl Runner for Fake {
    fn run(&mut self, cmd: &Cmd) -> Result<Out, String> {
        self.ran.push(cmd.clone());
        if let Some((program, word)) = &self.fail
            && self.fail_after.is_none_or(|a| self.ran.iter().any(|c| c.line().starts_with(a)))
            && cmd.line().starts_with(program.as_str())
            && cmd.line().contains(word.as_str())
        {
            return Ok(Out { code: 1, stderr: "pretend failure".into(), ..Out::default() });
        }
        if self.move_after.is_some_and(|s| cmd.line().starts_with(s)) {
            self.moved.set(true);
        }
        if self.swap_after.is_some_and(|s| cmd.line().starts_with(s)) {
            self.swapped.set(true);
        }
        if cmd.line().starts_with("sfdisk --quiet") {
            self.repartitioned.set(true);
        }
        match cmd.line().as_str() {
            l if l.starts_with("cryptsetup open --key-file") => self.open = true,
            "cryptsetup close cryptroot" => self.open = false,
            _ => {}
        }
        if self.stalls > 0 && cmd.args.iter().any(|a| a == "-Suw") {
            self.stalls -= 1;
            return Ok(Out { code: 1, stderr: "error: failed retrieving file 'steam.pkg.tar.zst' from a.mirror : Operation too slow\n".into(), ..Out::default() });
        }
        if self.hangs.is_some_and(|word| cmd.args.iter().any(|a| a == word)) && cmd.args.iter().any(|a| a == "-Suw") {
            self.put("var/lib/pacman/db.lck", "");
            return Ok(Out { code: 124, ..Out::default() });
        }
        let mut out = Out::default();
        let last = cmd.args.last().cloned().unwrap_or_default();
        match cmd.program.as_str() {
            "mount" => {
                self.mounted.push(last.clone());
                if let Some(fill) = self.look.filter(|_| last.ends_with("target.home")) {
                    fill(Path::new(&last));
                }
                if let Some(fill) = self.esp.take_if(|_| last.ends_with("target/efi")) {
                    fill(Path::new(&last));
                }
                if let Some(fill) = self.old_home.filter(|_| last.ends_with("target/home")) {
                    fill(Path::new(&last));
                    self.old_home = None;
                }
            }
            "umount" => self.mounted.retain(|m| *m != last),
            _ => {}
        }
        match cmd.program.as_str() {
            "blkid" if cmd.args.contains(&"TYPE".to_string()) => {
                let t = if last.ends_with("p1") || last == "/dev/sdb1" { "vfat" } else if last.contains("mapper") || last.ends_with("p2") { "btrfs" } else { self.home_kind };
                out.stdout = t.into();
            }
            "blkid" if cmd.args.contains(&"PART_ENTRY_UUID".to_string()) => out.stdout = ESP_ID.into(),
            "blkid" => out.stdout = Fake::uuid(&last).into_bytes(),
            "sfdisk" if cmd.args.first().is_some_and(|a| a == "--dump") => out.stdout = format!("label: gpt\nlabel-id: 1234\n{last}1 : start=2048, size=204800\n").into_bytes(),
            "df" if last.ends_with("target") && !self.full => out.stdout = b"Avail\n50000000000\n".to_vec(),
            "chroot" if cmd.args.iter().any(|a| a == "--print") => out.stdout = b"300000000\n200000000\n".to_vec(),
            "chroot" if self.stops_inside && cmd.args.iter().any(|a| a == "-Su") => {
                return Ok(Out { code: 1, stdout: b"upgrading glibc...\n".to_vec(), stderr: "error: could not extract /usr/lib/libc.so.6 (No space left on device)\n".into() });
            }
            "df" => out.stdout = b"Avail\n500000000\n".to_vec(),
            "efibootmgr" => out.stdout = self.entry.clone().into_bytes(),
            // Nobody is called liveuser twice.
            "chroot" if cmd.args.get(1).is_some_and(|a| a == "id") => {}
            "chroot" if cmd.line().contains("forge-nvidia detect") => out.stdout = self.card.into(),
            "chroot" if cmd.line().contains(" pacman -T -- ") => {
                let missing: Vec<&str> = cmd.args.iter().skip_while(|a| *a != "--").skip(1).map(String::as_str).filter(|p| !self.installed.contains(p)).collect();
                out.code = if missing.is_empty() { 0 } else { 127 };
                out.stdout = missing.join("\n").into_bytes();
            }
            "chroot" => self.inside(&cmd.args[1..]),
            "rsync" => {
                for k in self.kernels {
                    self.put(&format!("usr/lib/modules/{k}/pkgbase"), k);
                    self.put(&format!("usr/lib/modules/{k}/vmlinuz"), k);
                }
                // The live user's folder is part of the system that is copied.
                if !cmd.args.iter().any(|a| a == LEAVE_HOME) {
                    self.put("home/liveuser/.zshrc", "from the stick");
                }
                self.put("etc/shadow", "root::1::::::\n");
                self.put("etc/passwd", "root:x:0:0::/root:/bin/zsh\n");
                out.stdout = b"  100  50%  1MB/s\r  200 100%  1MB/s\r".to_vec();
            }
            _ => {}
        }
        Ok(out)
    }
}

struct Computer {
    /// What each look at the computer finds; the last one stays.
    looks: VecDeque<Machine>,
    busy: Option<String>,
    /// ((start, size) before, after repartitioning) by device name.
    sizes: [HashMap<String, (u64, u64)>; 2],
    /// A partition somebody else moves, and whether they have yet.
    shifted: Option<&'static str>,
    moved: Rc<Cell<bool>>,
    swapped: Rc<Cell<bool>>,
    repartitioned: Rc<Cell<bool>>,
    held: Option<String>,
    missing_program: Option<&'static str>,
    /// Secure Boot turns out to be on at this look and after.
    secure_from: Option<usize>,
    looked: usize,
}

impl System for Computer {
    fn machine(&mut self, _: &mut dyn Runner, _: bool) -> Result<Machine, String> {
        let mut m = if self.looks.len() > 1 { self.looks.pop_front().unwrap() } else { self.looks[0].clone() };
        self.looked += 1;
        m.secure_boot |= self.secure_from.is_some_and(|n| self.looked >= n);
        Ok(m)
    }

    fn hold(&mut self, disk: &str) -> Result<(), String> {
        self.held = Some(disk.into());
        Ok(())
    }

    fn identity(&mut self, device: &str) -> Result<Identity, String> {
        let disk = self.held.clone().expect("the disk is held before it is noted");
        let (mut start, size) = self.sizes[usize::from(self.repartitioned.get())].get(device).copied().ok_or("gone")?;
        if self.moved.get() && self.shifted == Some(device) {
            start += 1 << 20;
        }
        let diskseq = if self.swapped.get() { 99 } else { 7 };
        Ok(Identity { diskseq, devno: device.into(), disk_devno: disk, start, size, serial: "S".into() })
    }

    fn has_program(&mut self, name: &str) -> bool {
        self.missing_program != Some(name)
    }

    fn unused(&mut self, device: &str) -> bool {
        self.busy.as_deref() != Some(device)
    }

    fn head(&mut self, _: &str, n: usize) -> Result<Vec<u8>, String> {
        let mut b = b"xxGRUB".to_vec();
        b.resize(n, 0);
        Ok(b)
    }
}

struct Outcome {
    left_open: bool,
    left_mounted: Vec<String>,
    ok: bool,
    events: Vec<Event>,
    ran: Vec<Cmd>,
    log: String,
    target: PathBuf,
}

struct Setup<'a> {
    name: &'a str,
    fail: Option<(&'a str, &'a str)>,
    broken: Option<&'static str>,
    busy: Option<&'a str>,
    later: Option<Machine>,
    password: &'a str,
    entry: String,
    old_home: Option<fn(&Path)>,
    swap_after: Option<&'static str>,
    missing_program: Option<&'static str>,
    /// A file of the system to copy that isn't there.
    missing_file: Option<&'static str>,
    secure_from: Option<usize>,
    fail_after: Option<&'static str>,
    /// (after which command, which partition is moved).
    moved_by_another: Option<(&'static str, &'static str)>,
    kernels: &'static [&'static str],
    card: &'static str,
    hangs: Option<&'static str>,
    stalls: u32,
    /// The disk is almost full; pacman stops in the middle of installing.
    full: bool,
    stops_inside: bool,
    installed: &'static [&'static str],
    /// The copied system's list of program groups.
    list: Option<&'static str>,
    look: Option<fn(&Path)>,
    esp: Option<fn(&Path)>,
    home_kind: &'static str,
}

const LIST: &str = r#"{"groups": [
  {"id": "gaming", "name": "Gaming", "description": "Games.", "packages": {"arch": ["linux-headers", "lutris"], "multilib": ["steam"]}},
  {"id": "office", "name": "Office", "description": "Documents.", "packages": {"arch": ["libreoffice-fresh"], "forge": ["foundry"]}}
]}"#;

const NO_CARD: &str = r#"{"found":false,"name":null,"supported":false}"#;
const RTX_2050: &str = r#"{"found":true,"name":"NVIDIA GeForce RTX 2050","supported":true}"#;

/// What the system to be copied must hold.
const SOURCE: &[&str] = &[
    "usr/local/bin/forge-postinstall.sh", "usr/share/zoneinfo/Asia/Kolkata", "usr/share/i18n/locales/en_IN", "usr/share/i18n/locales/en_US",
    "usr/share/kbd/keymaps/i386/qwerty/us.map.gz", "usr/share/X11/xkb/symbols/us", "usr/bin/chmod", "usr/bin/chown", "usr/bin/chpasswd",
    "usr/bin/groupadd", "usr/bin/grub-install", "usr/bin/grub-mkconfig", "usr/bin/locale-gen", "usr/bin/mkinitcpio", "usr/bin/pacman", "usr/bin/sh",
    "usr/bin/useradd", "usr/bin/userdel", "usr/bin/zsh", "usr/lib/grub/x86_64-efi/modinfo.sh", "usr/lib/modules/6/vmlinuz",
];

impl<'a> Setup<'a> {
    fn new(name: &'a str) -> Self {
        Setup { name, fail: None, broken: None, busy: None, later: None, password: ASCII_PASSWORD, entry: entry(ESP_ID), old_home: None, swap_after: None, missing_program: None, missing_file: None, secure_from: None, fail_after: None, moved_by_another: None, kernels: &["linux", "linux-zen"], card: NO_CARD, look: None, esp: None, home_kind: "ext4", hangs: None, stalls: 0, full: false, stops_inside: false, installed: &[], list: Some(LIST) }
    }

    fn run(self, m: &Machine, plan: &Plan) -> Outcome {
        let dir = Path::new(env!("CARGO_TARGET_TMPDIR")).join(self.name);
        let _ = fs::remove_dir_all(&dir);
        let places = Places { target: dir.join("target"), source: dir.join("source"), live_etc: dir.join("live-etc") };
        for path in SOURCE.iter().filter(|p| Some(**p) != self.missing_file) {
            let p = places.source.join(path);
            fs::create_dir_all(p.parent().unwrap()).unwrap();
            fs::write(p, "x").unwrap();
        }
        if let Some(list) = self.list {
            let p = places.source.join("usr/share/forge/groups.json");
            fs::create_dir_all(p.parent().unwrap()).unwrap();
            fs::write(p, list).unwrap();
        }
        // The loader for a BIOS computer.
        fs::create_dir_all(places.source.join("usr/lib/grub/i386-pc")).unwrap();
        fs::create_dir_all(places.source.join("etc")).unwrap();
        fs::write(places.source.join("etc/group"), "power:x:98:\n").unwrap();
        let wifi = places.live_etc.join("NetworkManager/system-connections");
        fs::create_dir_all(&wifi).unwrap();
        fs::write(wifi.join("Home.nmconnection"), "psk=wifi-secret").unwrap();
        let mut fake = Fake { target: places.target.clone(), kernels: self.kernels, card: self.card, look: self.look, esp: self.esp, home_kind: self.home_kind, hangs: self.hangs, stalls: self.stalls, full: self.full, stops_inside: self.stops_inside, installed: self.installed, ran: Vec::new(), open: false, mounted: Vec::new(), fail: self.fail.map(|(a, b)| (a.into(), b.into())), broken: self.broken, entry: self.entry, old_home: self.old_home, swap_after: self.swap_after, swapped: Rc::default(), repartitioned: Rc::default(), fail_after: self.fail_after, move_after: self.moved_by_another.map(|m| m.0), moved: Rc::default() };
        let before: HashMap<String, (u64, u64)> = m.disks.iter().flat_map(|d| std::iter::once((d.path.clone(), (0, d.size))).chain(d.parts.iter().map(|p| (p.path.clone(), (p.start, p.size))))).collect();
        let mut after = before.clone();
        for step in &plan.steps {
            match step {
                Step::WriteTable { partitions, .. } | Step::AddPartitions { partitions, .. } => after.extend(partitions.iter().map(|p| (p.device.clone(), (p.start, p.size)))),
                Step::ShrinkPartition { device, start, size, .. } => drop(after.insert(device.clone(), (*start, *size))),
                _ => {}
            }
        }
        let mut computer = Computer {
            looks: VecDeque::from([m.clone()]),
            busy: self.busy.map(Into::into),
            sizes: [before, after],
            shifted: self.moved_by_another.map(|m| m.1),
            moved: fake.moved.clone(),
            swapped: fake.swapped.clone(),
            repartitioned: fake.repartitioned.clone(),
            held: None,
            missing_program: self.missing_program,
            secure_from: self.secure_from,
            looked: 0,
        };
        if let Some(later) = self.later {
            computer.looks.push_back(later);
        }
        let mut log = Log::open(&dir.join("crucible.log"));
        let mut events = Vec::new();
        let ok = install(plan, &Secret::new(self.password), &mut fake, &mut computer, &places, &mut log, &mut |e| events.push(e));
        Outcome { left_open: fake.open, left_mounted: fake.mounted, ok, events, ran: fake.ran, log: fs::read_to_string(dir.join("crucible.log")).unwrap_or_default(), target: places.target }
    }
}

impl Outcome {
    fn lines(&self) -> Vec<String> {
        self.ran.iter().map(Cmd::line).collect()
    }

    fn failure(&self) -> (&str, &str) {
        match self.events.last() {
            Some(Event::Failed { message, disk_state, .. }) => (message, disk_state),
            other => panic!("not a failure: {other:?}\n{}", self.log),
        }
    }

    /// Everything mounted was unmounted and every opened volume closed.
    fn closed(&self) {
        assert!(self.left_mounted.is_empty(), "left mounted: {:?}", self.left_mounted);
        assert!(!self.left_open, "volume left open");
    }
}

fn plan_for(m: &Machine, disk: &str, mode: Mode, encrypt: bool) -> Plan {
    build(&choice(m, disk, mode, encrypt), m).unwrap()
}

const WIN: &str = "/dev/nvme0n1";
const EMPTY: &str = "/dev/nvme1n1";

#[test]
fn a_whole_disk_install_runs_to_the_end_and_checks_itself() {
    let m = machine();
    let o = Setup::new("erase").run(&m, &plan_for(&m, EMPTY, Mode::Erase, false));
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    assert_eq!(o.events.last(), Some(&Event::Done { recovery_key: None, note: None }));
    let percents: Vec<u8> = o.events.iter().filter_map(|e| match e { Event::Progress { percent } => Some(*percent), _ => None }).collect();
    assert!(percents.windows(2).all(|w| w[0] < w[1]), "{percents:?}");
    assert_eq!(percents.last(), Some(&100));
    o.closed();
    let lines = o.lines().join("\n");
    for want in ["rsync -aHAX ", "forge-postinstall.sh", "userdel --force --remove liveuser", "grub-mkconfig -o /boot/grub/grub.cfg", "--efi-directory=/boot"] {
        assert!(lines.contains(want), "{want}");
    }
    assert!(!lines.contains("rsync -aHAXS") && !lines.contains("--sparse"), "holes in the kernel stop GRUB");
    let fstab = fs::read_to_string(o.target.join("etc/fstab")).unwrap();
    for (at, sub) in [(" / ", "subvol=/@,"), (" /home ", "subvol=/@home,"), (" /var/cache ", "subvol=/@cache,"), (" /var/log ", "subvol=/@log,"), (" /.snapshots ", "subvol=/@snapshots,")] {
        assert!(fstab.lines().any(|l| l.contains(at) && l.contains(sub)), "{at}\n{fstab}");
    }
    assert!(o.target.join("boot/EFI/BOOT/BOOTX64.EFI").is_file());
    assert!(o.target.join("etc/NetworkManager/system-connections/Home.nmconnection").is_file());
    assert!(o.ran.iter().any(|c| c.args.contains(&WRITE_KEYBOARD.to_string()) && matches!(&c.stdin, Some(Input::Text(t)) if t.contains("keyboard_layout = \"us\""))));
}

#[test]
fn rule6_no_secret_in_arguments_log_plan_or_events() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, true);
    let o = Setup::new("secrets").run(&m, &plan);
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    let Some(Event::Done { recovery_key: Some(key), note: None }) = o.events.last() else { panic!() };
    o.closed();
    for text in [o.lines().join("\n"), o.log.clone(), serde_json::to_string(&plan).unwrap(), format!("{:?}", o.ran)] {
        assert!(!text.contains(ASCII_PASSWORD), "password shown");
        assert!(!text.contains(key.as_str()), "key shown");
        assert!(!text.contains("wifi-secret"));
    }
    let lines = o.lines();
    assert!(lines.iter().any(|l| l.starts_with("cryptsetup luksFormat --type luks2 --pbkdf argon2id")));
    let add = o.ran.iter().find(|c| c.args.first().is_some_and(|a| a == "luksAddKey")).unwrap();
    assert_eq!(add.fd3.as_ref().unwrap().expose(), key);
    assert!(matches!(&add.stdin, Some(Input::Secret(s)) if s.expose() == ASCII_PASSWORD));
    // Both the password and the recovery key are tried before saying done.
    assert_eq!(lines.iter().filter(|l| l.contains("--test-passphrase")).count(), 2);
}

#[test]
fn rule1_nothing_is_written_when_a_check_fails() {
    let m = machine();
    let plan = plan_for(&m, WIN, Mode::Beside { forge_bytes: 300 * GB }, false);
    let mut hibernated = m.clone();
    hibernated.ntfs = facts(Shrink::Hibernated);
    let mut swapped = m.clone();
    swapped.disks[0].serial = "another".into();
    let cases = [
        ("changed before", Setup { later: None, ..Setup::new("c1") }, swapped.clone()),
        ("changed between the two looks", Setup { later: Some(swapped), ..Setup::new("c2") }, m.clone()),
        ("hibernated since", Setup { later: Some(hibernated), ..Setup::new("c3") }, m.clone()),
        ("in use", Setup { busy: Some("/dev/nvme0n1p3"), ..Setup::new("c4") }, m.clone()),
        ("test shrink fails", Setup { fail: Some(("ntfsresize", "--no-action")), ..Setup::new("c5") }, m.clone()),
        ("EFI partition unreadable", Setup { fail: Some(("df", "avail")), ..Setup::new("c6") }, m.clone()),
        ("bad password", Setup { password: "short", ..Setup::new("c7") }, m.clone()),
    ];
    for (name, setup, machine) in cases {
        let o = setup.run(&machine, &plan);
        assert!(!o.ok, "{name}");
        assert_eq!(o.failure().1, "Nothing on any disk was changed.", "{name}");
        let wrote: Vec<String> = o.ran.iter().filter(|c| writes(c)).map(Cmd::line).collect();
        assert!(wrote.is_empty(), "{name}: {wrote:?}");
        o.closed();
    }
    // A password the unlock screen can't type is refused for a locked disk.
    let locked = plan_for(&m, EMPTY, Mode::Erase, true);
    let o = Setup { password: PASSWORD, ..Setup::new("c8") }.run(&m, &locked);
    assert!(!o.ok && !o.ran.iter().any(writes));
}

#[test]
fn rule2_the_disk_is_looked_at_again_just_before_the_first_write() {
    let m = machine();
    let o = Setup::new("order").run(&m, &plan_for(&m, EMPTY, Mode::Erase, false));
    let first = o.ran.iter().position(writes).unwrap();
    assert_eq!(o.ran[first].program, "wipefs");
    assert!(o.ran[first].args.iter().all(|a| !a.contains("nvme0n1")), "only the chosen disk");
    assert!(o.ran.iter().filter(|c| c.line().contains("nvme0n1")).count() == 0);
}

#[test]
fn rule5_beside_windows_shrinks_the_files_then_the_partition() {
    let m = machine();
    let o = Setup::new("beside").run(&m, &plan_for(&m, WIN, Mode::Beside { forge_bytes: 300 * GB }, true));
    // The pretend ESP holds no Windows loader, so no Windows entry is asked for.
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    let lines = o.lines();
    let at = |needle: &str| lines.iter().position(|l| l.contains(needle)).unwrap_or_else(|| panic!("{needle}"));
    assert!(at("ntfsresize --no-action") < at("ntfsresize --size"));
    assert!(at("ntfsresize --size") < at("-N 3"));
    assert!(at("-N 3") < at("--append"));
    assert!(!lines.iter().any(|l| l.starts_with("wipefs") || l.starts_with("mkfs.fat")), "the EFI partition is never formatted");
    assert!(lines.iter().any(|l| l.contains("--efi-directory=/efi")));
    o.closed();
}

#[test]
fn rule7_every_failure_closes_what_was_opened_and_says_what_the_disk_is_like() {
    let m = machine();
    let erase = plan_for(&m, EMPTY, Mode::Erase, true);
    let beside = plan_for(&m, WIN, Mode::Beside { forge_bytes: 300 * GB }, true);
    let failing = [
        ("wipefs", ""), ("sfdisk", "--wipe"), ("mkfs.fat", ""), ("cryptsetup", "luksFormat"), ("cryptsetup", "luksAddKey"), ("cryptsetup", "open"),
        ("mkfs.btrfs", ""), ("btrfs", "create"), ("mount", "subvol=/@home"), ("mount", "proc"), ("rsync", ""), ("chroot", "locale-gen"),
        ("chroot", "useradd"), ("chroot", "chpasswd"), ("chroot", "forge-postinstall"), ("chroot", "grub-install"), ("chroot", "grub-mkconfig"),
        ("cryptsetup", "--test-passphrase"), ("mount", "-o ro,subvol"),
    ];
    for (i, (program, word)) in failing.iter().enumerate() {
        let o = Setup { fail: Some((program, word)), ..Setup::new(&format!("fail{i}")) }.run(&m, &erase);
        assert!(!o.ok, "{program} {word}");
        let (message, state) = o.failure();
        assert!(message.contains("failed"), "{program} {word}: {message}");
        assert!(state.contains("Crucial P3") && state.contains("Other disks"), "{state}");
        assert!(o.events.iter().all(|e| !matches!(e, Event::Done { .. })));
        o.closed();
    }
    for (i, (program, word, say)) in [
        ("ntfsresize --size", "", "can't be judged from here"),
        ("sfdisk", "-N", "file system was made smaller"),
        ("sfdisk", "--append", "Windows was made smaller"),
        ("rsync", "", "unfinished"),
    ]
    .iter()
    .enumerate()
    {
        let o = Setup { fail: Some((program, word)), ..Setup::new(&format!("bfail{i}")) }.run(&m, &beside);
        let (_, state) = o.failure();
        assert!(state.contains(say), "{program} {word}: {state}");
        o.closed();
    }
}

#[test]
fn a_resize_that_stops_part_way_claims_nothing_about_windows_files() {
    let m = machine();
    let plan = plan_for(&m, WIN, Mode::Beside { forge_bytes: 300 * GB }, false);
    let o = Setup { fail: Some(("ntfsresize --size", "")), ..Setup::new("halfresize") }.run(&m, &plan);
    let (message, state) = o.failure();
    assert!(message.contains("ntfsresize failed"), "{message}");
    for say in ["while it was making Windows smaller", "can't be judged from here", "No partition was changed", "Start Windows", "backup"] {
        assert!(state.contains(say), "{say}: {state}");
    }
    for claim in ["as they were", "as it was", "Nothing on any disk"] {
        assert!(!state.contains(claim), "{state}");
    }
}

#[test]
fn the_old_partition_table_is_in_the_log_before_anything_is_written() {
    let m = machine();
    let plan = plan_for(&m, WIN, Mode::Erase, false);
    let o = Setup { fail: Some(("wipefs", "")), ..Setup::new("table") }.run(&m, &plan);
    let lines = o.lines();
    let dump = lines.iter().position(|l| l == "sfdisk --dump /dev/nvme0n1").expect("dumped");
    assert!(dump < o.ran.iter().position(writes).unwrap());
    // The log named by the failed screen holds it.
    let Some(Event::Failed { log, .. }) = o.events.last() else { panic!() };
    let text = fs::read_to_string(log).unwrap();
    assert!(text.contains("label-id: 1234\n/dev/nvme0n11 : start=2048, size=204800"), "{text}");
    // A blank disk has no table, and that is not a fault.
    let blank = plan_for(&m, EMPTY, Mode::Erase, false);
    let o = Setup { fail: Some(("sfdisk", "--dump")), ..Setup::new("blankdisk") }.run(&m, &blank);
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    assert!(o.log.contains("has no partition table to save"));
    // A table that can't be read stops it before the first write.
    let o = Setup { fail: Some(("sfdisk", "--dump")), ..Setup::new("notable") }.run(&m, &plan);
    assert_eq!(o.failure().1, "Nothing on any disk was changed.");
    assert!(!o.ran.iter().any(writes));
}

#[test]
fn a_start_up_entry_left_by_an_earlier_install_does_not_pass() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, false);
    for (i, listing) in [
        entry("99999999-1111-4222-8333-944455566677"),
        entry(ESP_ID).replace("\\EFI\\forge-os\\grubx64.efi", "\\EFI\\BOOT\\BOOTX64.EFI"),
        entry(ESP_ID).replace("Boot0001*", "Boot0001 "),
        "Boot0001* forge-os\n".to_string(),
    ]
    .into_iter()
    .enumerate()
    {
        let o = Setup { entry: listing.clone(), ..Setup::new(&format!("stale{i}")) }.run(&m, &plan);
        assert!(!o.ok, "{listing}");
        assert!(o.failure().0.contains("no start-up entry"), "{}", o.failure().0);
        o.closed();
    }
    // The same entry in the other spellings efibootmgr uses.
    let loader = "\\EFI\\forge-os\\grubx64.efi";
    let upper = ESP_ID.to_uppercase();
    assert!(has_boot_entry(&format!("Boot000A* forge-os\tHD(1,GPT,{upper},0x800,0x200000)/\\EFI\\FORGE-OS\\GRUBX64.EFI\n"), ESP_ID, loader));
    assert!(has_boot_entry("Boot0002* forge-os\tHD(2,MBR,0x0a1b2c3d,0x800,0x200000)/File(\\EFI\\forge-os\\grubx64.efi)\n", "0a1b2c3d-02", loader));
    assert!(!has_boot_entry("Boot0002* forge-os\tHD(1,MBR,0x0a1b2c3d,0x800,0x200000)/File(\\EFI\\forge-os\\grubx64.efi)\n", "0a1b2c3d-02", loader));
    assert!(!has_boot_entry(&entry(ESP_ID), "", loader));
}

const KEEP_HOME: fn() -> Mode = || Mode::Own {
    root: "/dev/sdb2".into(),
    esp: Some("/dev/sdb1".into()),
    boot: None,
    home: Some(Home { part: "/dev/sdb3".into(), format: false }),
};

fn linux_machine() -> Machine {
    let mut m = machine();
    m.disks.push(linux_disk());
    m
}

/// Nothing this process does may write below a kept home, so a link there can
/// lead it nowhere.
#[test]
fn a_kept_home_is_written_only_as_its_user_inside_the_new_system() {
    use std::os::unix::fs::{PermissionsExt, symlink};
    let m = linux_machine();
    let o = Setup {
        old_home: Some(|home| {
            // ~/.config as a link out of the new system, as many people have.
            let outside = home.join("../../outside");
            fs::create_dir_all(&outside).unwrap();
            fs::create_dir_all(home.join("asha")).unwrap();
            symlink(fs::canonicalize(&outside).unwrap(), home.join("asha/.config")).unwrap();
        }),
        ..Setup::new("keptconfig")
    }
    .run(&m, &plan_for(&m, "/dev/sdb", KEEP_HOME(), false));
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    assert!(!o.target.join("../outside/forge").exists(), "root wrote through a link");
    let write = o.ran.iter().find(|c| c.args.first().is_some_and(|a| a == "--userspec=asha:asha")).expect("written as the user");
    assert_eq!(write.args[2..], ["sh", "-c", WRITE_KEYBOARD, "sh", "/home/asha"]);
    assert!(matches!(&write.stdin, Some(Input::Text(t)) if t.contains("keyboard_layout = \"us\"")));
    let lines = o.lines();
    assert!(lines.iter().any(|l| l.ends_with("chown --recursive asha:asha /home/asha")));
    assert!(lines.iter().any(|l| l.ends_with("userdel --force liveuser")), "nothing is removed from a kept /home");

    // /home/asha itself a link: moved aside, what it points at not touched.
    let o = Setup {
        old_home: Some(|home| {
            let elsewhere = home.join("../../elsewhere");
            fs::create_dir_all(&elsewhere).unwrap();
            fs::set_permissions(&elsewhere, fs::Permissions::from_mode(0o755)).unwrap();
            symlink(fs::canonicalize(&elsewhere).unwrap(), home.join("asha")).unwrap();
        }),
        ..Setup::new("kepthomelink")
    }
    .run(&m, &plan_for(&m, "/dev/sdb", KEEP_HOME(), false));
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    assert!(o.target.join("home/asha").symlink_metadata().unwrap().is_dir());
    assert!(o.target.join("home/asha.from-before-1").is_symlink());
    let elsewhere = o.target.join("../elsewhere");
    assert_eq!(fs::metadata(&elsewhere).unwrap().permissions().mode() & 0o777, 0o755);
    assert_eq!(fs::read_dir(&elsewhere).unwrap().count(), 0);
    assert!(o.log.contains("was not a folder"));
}

/// The very script that runs in the new system, on real folders.
#[test]
fn the_keyboard_script_leaves_what_is_already_there() {
    use std::os::unix::fs::symlink;
    let home = Path::new(env!("CARGO_TARGET_TMPDIR")).join("kbscript");
    let _ = fs::remove_dir_all(&home);
    let dir = home.join(".config/forge");
    let write = |text: &str| {
        use std::io::Write;
        let mut child = std::process::Command::new("sh").args(["-c", WRITE_KEYBOARD, "sh"]).arg(&home).stdin(std::process::Stdio::piped()).spawn().unwrap();
        let _ = child.stdin.take().unwrap().write_all(text.as_bytes());
        assert!(child.wait().unwrap().success());
    };
    fs::create_dir_all(&home).unwrap();
    write("new");
    assert_eq!(fs::read_to_string(dir.join("forge.toml")).unwrap(), "new");
    write("again");
    assert_eq!(fs::read_to_string(dir.join("forge.toml")).unwrap(), "new");
    // A link, even one that points nowhere yet, is not written through.
    fs::remove_file(dir.join("forge.toml")).unwrap();
    symlink(home.join("target"), dir.join("forge.toml")).unwrap();
    write("through");
    assert!(!home.join("target").exists());
}

// Setup assumes neither one kernel nor two: it goes by what the system holds.
#[test]
fn one_kernel_or_two() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, true);
    for kernels in [&["linux"][..], &["linux", "linux-zen"]] {
        let name = format!("kernels{}", kernels.len());
        let o = Setup { kernels, ..Setup::new(&name) }.run(&m, &plan);
        assert!(o.ok, "{kernels:?}: {:?}", o.events.last());
    }
    let o = Setup { kernels: &["linux"], broken: Some("initramfs-linux.img"), ..Setup::new("kernels-missing") }.run(&m, &plan);
    assert!(!o.ok);
}

#[test]
fn rule7_the_last_step_does_not_take_success_on_trust() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, true);
    for (i, missing) in ["initramfs-linux-zen.img", "cryptdevice=", "vmlinuz-linux"].into_iter().enumerate() {
        let o = Setup { broken: Some(missing), ..Setup::new(&format!("verify{i}")) }.run(&m, &plan);
        assert!(!o.ok, "{missing}");
        assert!(o.failure().0.starts_with("The check failed"), "{}", o.failure().0);
        o.closed();
    }
}

#[test]
fn only_the_live_medium_may_run_setup() {
    let mounts = "25 1 7:0 / /run/archiso/airootfs ro,relatime shared:1 - squashfs /dev/loop0 ro\n26 1 8:1 / /run/archiso/bootmnt ro - iso9660 /dev/sda1 ro\n";
    assert!(on_live_medium("quiet archisobasedir=forge", mounts));
    assert!(!on_live_medium("quiet archisobasedir=arch", mounts));
    assert!(!on_live_medium("quiet", mounts));
    assert!(!on_live_medium("archisobasedir=forge", "25 1 8:2 / / rw - btrfs /dev/sda2 rw"));
    assert!(!on_live_medium("archisobasedir=forge", "25 1 8:2 / /run/archiso/airootfs rw - ext4 /dev/sda2 rw"));
    assert_eq!(medium_sources(mounts), ["/dev/loop0", "/dev/sda1"]);
    // On this computer, neither program writes anything or goes further.
    let refused = std::process::Command::new(env!("CARGO_BIN_EXE_crucible-run")).arg("install").stdin(std::process::Stdio::null()).output().unwrap();
    assert_eq!(refused.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&refused.stdout).contains("Setup"));
}

#[test]
fn a_disk_swapped_between_two_steps_is_not_written_to() {
    let m = machine();
    // Gone and another in its place while Windows' files were being moved.
    let beside = plan_for(&m, WIN, Mode::Beside { forge_bytes: 300 * GB }, false);
    let o = Setup { swap_after: Some("ntfsresize --size"), ..Setup::new("swap1") }.run(&m, &beside);
    let (message, state) = o.failure();
    assert!(message.contains("not the disk that was checked"), "{message}");
    assert!(state.contains("file system was made smaller"), "{state}");
    let wrote: Vec<String> = o.ran.iter().filter(|c| writes(c)).map(Cmd::line).collect();
    assert_eq!(wrote.len(), 1, "{wrote:?}");
    o.closed();
    // After the new table: nothing is formatted.
    for (i, (after, never)) in [("sfdisk --quiet --wipe", "mkfs"), ("mkfs.fat", "mkfs.btrfs"), ("btrfs subvolume", "mount -o subvol")].into_iter().enumerate() {
        let o = Setup { swap_after: Some(after), ..Setup::new(&format!("swap2{i}")) }.run(&m, &plan_for(&m, EMPTY, Mode::Erase, false));
        assert!(o.failure().0.contains("not the disk that was checked"), "{after}: {}", o.failure().0);
        assert!(!o.lines().iter().any(|l| l.starts_with(never)), "{after}: {never} ran");
        o.closed();
    }
    // Before the very first write.
    let o = Setup { swap_after: Some("sfdisk --dump"), ..Setup::new("swap3") }.run(&m, &plan_for(&m, EMPTY, Mode::Erase, false));
    assert_eq!(o.failure().1, "Nothing on any disk was changed.");
    assert!(!o.ran.iter().any(writes));
}

#[test]
fn what_could_only_fail_after_the_first_write_is_checked_before_it() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, false);
    for (i, file) in SOURCE.iter().enumerate() {
        let o = Setup { missing_file: Some(file), ..Setup::new(&format!("src{i}")) }.run(&m, &plan);
        assert!(!o.ok, "{file}");
        assert_eq!(o.failure().1, "Nothing on any disk was changed.", "{file}");
        assert!(!o.ran.iter().any(writes), "{file}");
    }
    for (i, program) in ["mkfs.btrfs", "rsync", "efibootmgr"].into_iter().enumerate() {
        let o = Setup { missing_program: Some(program), ..Setup::new(&format!("prog{i}")) }.run(&m, &plan);
        assert!(!o.ok && !o.ran.iter().any(writes), "{program}");
    }
    let o = Setup { fail: Some(("efibootmgr", "")), ..Setup::new("nvram") }.run(&m, &plan);
    assert!(!o.ok && !o.ran.iter().any(writes));
    // A kept /home that doesn't open.
    let linux = linux_machine();
    let o = Setup { fail: Some(("mount", "-o ro,noload /dev/sdb3")), ..Setup::new("badhome") }.run(&linux, &plan_for(&linux, "/dev/sdb", KEEP_HOME(), false));
    assert!(o.failure().0.contains("/home"), "{}", o.failure().0);
    assert!(!o.ran.iter().any(writes));
}

#[test]
fn a_name_the_copied_system_uses_is_refused_before_the_disk_is_erased() {
    let m = machine();
    for name in ["power", "input", "kvm", "tss", "alpm", "uucp"] {
        let mut c = choice(&m, EMPTY, Mode::Erase, false);
        c.account.username = name.into();
        assert!(build(&c, &m).unwrap_err().contains("used by the system"), "{name}");
    }
    // Again in preflight, from the system being copied itself (it holds "power").
    let mut open = m.clone();
    open.taken.clear();
    let mut c = choice(&open, EMPTY, Mode::Erase, false);
    c.account.username = "power".into();
    let plan = build(&c, &open).unwrap();
    let o = Setup::new("takenname").run(&open, &plan);
    assert!(o.failure().0.contains("used by the system"), "{}", o.failure().0);
    assert!(!o.ran.iter().any(writes));
    let root = Path::new(env!("CARGO_TARGET_TMPDIR")).join("names");
    fs::create_dir_all(root.join("etc")).unwrap();
    fs::create_dir_all(root.join("usr/lib/sysusers.d")).unwrap();
    fs::write(root.join("etc/passwd"), "root:x:0:0::/:/bin/sh\nliveuser:x:1000:1000::/home/liveuser:/bin/zsh\n").unwrap();
    fs::write(root.join("etc/group"), "tss:x:975:\n").unwrap();
    fs::write(root.join("usr/lib/sysusers.d/basic.conf"), "# c\ng kvm 992 -\nu alpm - \"x\"\nm a b\n").unwrap();
    assert_eq!(taken_names(&root), ["alpm", "kvm", "root", "tss"]);
}

#[test]
fn secure_boot_stops_setup_and_never_ends_in_done() {
    assert!(secure_boot_is_on(Some(&[6, 0, 0, 0, 1])));
    for off in [None, Some(&[6, 0, 0, 0, 0][..]), Some(&[][..])] {
        assert!(!secure_boot_is_on(off));
    }
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, false);
    let mut on = m.clone();
    on.secure_boot = true;
    let refused = build(&plan.choice, &on).unwrap_err();
    assert!(refused.contains("Secure Boot is on") && refused.contains("turn Secure Boot off"), "{refused}");
    // In preflight.
    let o = Setup::new("sbpre").run(&on, &plan);
    assert!(o.failure().0.contains("Secure Boot is on"));
    assert_eq!(o.failure().1, "Nothing on any disk was changed.");
    // Found on at the end: not reported as done.
    let o = Setup { secure_from: Some(4), ..Setup::new("sbend") }.run(&m, &plan);
    assert!(!o.ok && o.events.iter().all(|e| !matches!(e, Event::Done { .. })));
    assert!(o.failure().0.contains("Secure Boot"), "{}", o.failure().0);
}

fn key_of(events: &[Event]) -> Option<&str> {
    events.iter().find_map(|e| match e { Event::Key { recovery_key } => Some(recovery_key.as_str()), _ => None })
}

#[test]
fn the_recovery_key_is_told_as_soon_as_it_works_and_a_late_unmount_is_no_failure() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, true);
    // Whatever fails after the key slot exists, the key has been sent.
    for (i, (program, word)) in [("mkfs.btrfs", ""), ("rsync", ""), ("chroot", "grub-install"), ("cryptsetup", "--test-passphrase")].into_iter().enumerate() {
        let o = Setup { fail: Some((program, word)), ..Setup::new(&format!("key{i}")) }.run(&m, &plan);
        assert!(!o.ok, "{program}");
        let key = key_of(&o.events).unwrap_or_else(|| panic!("{program}: no key"));
        assert_eq!(key.len(), 39, "{key}");
        assert!(!o.log.contains(key));
    }
    let o = Setup { fail: Some(("cryptsetup", "luksAddKey")), ..Setup::new("nokey") }.run(&m, &plan);
    assert!(!o.ok && key_of(&o.events).is_none(), "a key that opens nothing is not shown");
    // The check passed and only the last unmount failed: installed, and said so.
    let o = Setup { fail: Some(("umount", "")), fail_after: Some("efibootmgr --verbose"), ..Setup::new("lateumount") }.run(&m, &plan);
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    let Some(Event::Done { recovery_key: Some(key), note: Some(note) }) = o.events.last() else { panic!("{:?}", o.events.last()) };
    assert_eq!(Some(key.as_str()), key_of(&o.events));
    assert!(note.contains("is installed") && note.contains("Restart"), "{note}");
}

#[test]
fn nothing_of_the_live_user_goes_into_a_kept_home() {
    let m = linux_machine();
    let o = Setup {
        old_home: Some(|home| {
            // Somebody on that /home happens to be called liveuser.
            fs::create_dir_all(home.join("liveuser")).unwrap();
            fs::write(home.join("liveuser/.zshrc"), "mine").unwrap();
        }),
        ..Setup::new("keptlive")
    }
    .run(&m, &plan_for(&m, "/dev/sdb", KEEP_HOME(), false));
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    assert_eq!(fs::read_to_string(o.target.join("home/liveuser/.zshrc")).unwrap(), "mine");
    // The very filter, with the real rsync.
    let dir = Path::new(env!("CARGO_TARGET_TMPDIR")).join("leavehome");
    let _ = fs::remove_dir_all(&dir);
    for p in ["from/home/liveuser/.config", "from/etc", "to/home"] {
        fs::create_dir_all(dir.join(p)).unwrap();
    }
    fs::write(dir.join("from/home/liveuser/.zshrc"), "x").unwrap();
    fs::write(dir.join("from/home/.hidden"), "x").unwrap();
    fs::write(dir.join("from/etc/a"), "x").unwrap();
    let ok = std::process::Command::new("rsync").args(["-aHAX", LEAVE_HOME]).arg(dir.join("from/")).arg(dir.join("to/")).status().unwrap();
    assert!(ok.success() && dir.join("to/etc/a").is_file());
    assert_eq!(fs::read_dir(dir.join("to/home")).unwrap().count(), 0);
}

#[test]
fn a_kept_home_is_looked_at_without_playing_its_journal() {
    assert_eq!([look_only("ext4"), look_only("xfs"), look_only("btrfs")], ["ro,noload", "ro,norecovery", "ro,rescue=nologreplay"]);
    let m = linux_machine();
    let plan = plan_for(&m, "/dev/sdb", KEEP_HOME(), false);
    let o = Setup::new("journal").run(&m, &plan);
    assert!(o.lines().iter().any(|l| l.starts_with("mount -o ro,noload /dev/sdb3 ")), "{:?}", o.lines());
    let o = Setup { fail: Some(("mount", "-o ro,noload")), ..Setup::new("journalfail") }.run(&m, &plan);
    assert!(o.failure().0.contains("without repairing it"), "{}", o.failure().0);
    assert_eq!(o.failure().1, "Nothing on any disk was changed.");
    assert!(!o.ran.iter().any(writes));
    assert_eq!(o.lines().iter().filter(|l| l.starts_with("mount -o ro") && l.contains("sdb3")).count(), 1, "no second try");
}

#[test]
fn own_mode_says_what_had_really_been_written() {
    let m = linux_machine();
    let mode = Mode::Own { root: "/dev/sdb2".into(), esp: Some("/dev/sdb1".into()), boot: None, home: Some(Home { part: "/dev/sdb3".into(), format: true }) };
    let plan = plan_for(&m, "/dev/sdb", mode, false);
    // Stopped at the first of two.
    let o = Setup { fail: Some(("mkfs.ext4", "")), ..Setup::new("own1") }.run(&m, &plan);
    let state = o.failure().1;
    assert!(state.contains("part way: /dev/sdb3.") && state.contains("not reached yet: /dev/sdb2."), "{state}");
    assert!(!state.contains("start-up") && !state.contains("shared"), "{state}");
    // At the boot loader: the shared EFI partition has been open for writing.
    let o = Setup { fail: Some(("chroot", "grub-install")), ..Setup::new("own2") }.run(&m, &plan);
    let state = o.failure().1;
    assert!(state.contains("part way: /dev/sdb3, /dev/sdb2.") && !state.contains("not reached"), "{state}");
    assert!(state.contains("EFI partition /dev/sdb1 is shared") && state.contains("start-up list"), "{state}");
    // On a BIOS computer it is the start of the disk.
    let mut bios = linux_machine();
    bios.firmware = crucible_core::plan::Firmware::Bios;
    bios.disks.last_mut().unwrap().table = "dos".into();
    let mode = Mode::Own { root: "/dev/sdb2".into(), esp: None, boot: None, home: None };
    let plan = plan_for(&bios, "/dev/sdb", mode, false);
    let o = Setup { fail: Some(("chroot", "grub-install")), missing_file: None, ..Setup::new("own3") }.run(&bios, &plan);
    let state = o.failure().1;
    assert!(state.contains("start of the disk"), "{state}");
}

#[test]
fn the_log_is_for_root_only_from_the_start() {
    use std::os::unix::fs::PermissionsExt;
    let path = Path::new(env!("CARGO_TARGET_TMPDIR")).join("logmode.log");
    let _ = fs::remove_file(&path);
    let mode = |p: &Path| fs::metadata(p).unwrap().permissions().mode() & 0o777;
    drop(Log::open(&path));
    assert_eq!(mode(&path), 0o600);
    // One left open to all by an earlier run.
    fs::write(&path, "old").unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
    let mut log = Log::open(&path);
    assert_eq!(mode(&path), 0o600);
    log.line("new");
    assert_eq!(fs::read_to_string(&path).unwrap(), "new\n");
}

#[test]
fn a_partition_moved_by_another_program_stops_the_next_write() {
    let m = machine();
    // Its start changes, not its size: the EFI partition while Windows shrinks.
    let beside = plan_for(&m, WIN, Mode::Beside { forge_bytes: 300 * GB }, false);
    let o = Setup { moved_by_another: Some(("ntfsresize --size", "/dev/nvme0n1p1")), ..Setup::new("moved1") }.run(&m, &beside);
    assert!(o.failure().0.contains("another program changed it"), "{}", o.failure().0);
    assert!(!o.lines().iter().any(|l| l.starts_with("sfdisk --quiet")));
    o.closed();
    // A partition of ours, moved before it is formatted.
    let o = Setup { moved_by_another: Some(("mkfs.fat", "/dev/nvme1n1p2")), ..Setup::new("moved2") }.run(&m, &plan_for(&m, EMPTY, Mode::Erase, false));
    assert!(o.failure().0.contains("another program changed it"), "{}", o.failure().0);
    assert!(!o.lines().iter().any(|l| l.starts_with("mkfs.btrfs")));
}

#[test]
fn a_chosen_tier_is_applied_in_the_new_system_and_none_chosen_runs_nothing() {
    let m = machine();
    let mut plan = plan_for(&m, EMPTY, Mode::Erase, false);
    let applied = |o: &Outcome| o.lines().iter().any(|l| l.contains("forge-tier apply 2l --trim"));
    let o = Setup::new("unchosen").run(&m, &plan);
    assert!(o.ok && !o.lines().join("\n").contains("forge-tier apply"), "{}", o.log);
    plan.choice.tier = "2l".into();
    let o = Setup::new("tier").run(&m, &plan);
    assert!(o.ok && applied(&o), "{}", o.log);
}

#[test]
fn an_nvidia_card_gets_its_driver_before_the_start_menu_is_written() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, false);
    let o = Setup::new("no-card").run(&m, &plan);
    assert!(o.ok && !o.lines().join("\n").contains("forge-nvidia-setup"), "{}", o.log);

    let o = Setup { card: RTX_2050, ..Setup::new("card") }.run(&m, &plan);
    assert!(o.ok, "{}", o.log);
    o.closed();
    let at = |what: &str| o.lines().iter().position(|l| l.contains(what)).unwrap_or_else(|| panic!("no {what}\n{}", o.log));
    let setup = at("forge-nvidia-setup installer");
    assert!(at("forge-postinstall.sh") < setup && setup < at("grub-mkconfig"));
    assert!(at("gpgconf") > setup);
    assert!(o.events.iter().any(|e| matches!(e, Event::Step { label, .. } if label.contains("NVIDIA"))));
}

#[test]
fn a_driver_that_cannot_be_set_up_does_not_stop_setup() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, true);
    let o = Setup { card: RTX_2050, fail: Some(("chroot", "forge-nvidia-setup installer")), ..Setup::new("card-fails") }.run(&m, &plan);
    assert!(o.ok, "{}", o.log);
    o.closed();
    let lines = o.lines().join("\n");
    assert!(lines.contains("systemctl enable forge-nvidia-setup.service") && lines.contains("mkinitcpio -P"), "{lines}");
    // Not known whether there is a card: the script finds out, or tries later.
    let o = Setup { card: "", ..Setup::new("card-unknown") }.run(&m, &plan);
    assert!(o.ok && o.lines().join("\n").contains("forge-nvidia-setup installer"), "{}", o.log);
}

fn plan_with(m: &Machine, mode: Mode, encrypt: bool, ids: &[&str]) -> Plan {
    let mut c = choice(m, EMPTY, mode, encrypt);
    c.groups = ids.iter().map(|s| s.to_string()).collect();
    build(&c, m).unwrap()
}

fn note_of(o: &Outcome) -> Option<&str> {
    match o.events.last() {
        Some(Event::Done { note, .. }) => note.as_deref(),
        other => panic!("not done: {other:?}\n{}", o.log),
    }
}

#[test]
fn chosen_groups_are_downloaded_and_installed_after_the_driver_and_before_the_start_menu() {
    let m = machine();
    let plan = plan_with(&m, Mode::Erase, false, &["office", "gaming"]);
    let o = Setup { card: RTX_2050, installed: &["linux-headers"], ..Setup::new("groups") }.run(&m, &plan);
    assert!(o.ok, "{}", o.log);
    o.closed();
    assert_eq!(note_of(&o), None);
    let lines = o.lines();
    let at = |what: &str| lines.iter().position(|l| l.contains(what)).unwrap_or_else(|| panic!("no {what}\n{}", o.log));
    // In the list's order; what is already there is left at its version.
    let get = at("timeout --kill-after=30 5400 pacman -Suw --needed --noconfirm --ignore=linux-headers,linux -- lutris steam");
    let put = at("pacman -Su --needed --noconfirm --ignore=linux-headers,linux -- lutris steam");
    assert!(lines[put].starts_with("chroot ") && !lines[put].contains("timeout"), "{}", lines[put]);
    assert!(at("forge-nvidia-setup installer") < get && get < put);
    assert!(put < at("pacman -Su --needed --noconfirm --ignore=linux-headers,linux -- libreoffice-fresh foundry"));
    assert!(at("foundry") < at("gpgconf") && at("gpgconf") < at("grub-mkconfig"));
    assert_eq!(lines.iter().filter(|l| l.contains("gpgconf")).count(), 1);
    let labels: Vec<&str> = o.events.iter().filter_map(|e| match e { Event::Step { label, .. } => Some(label.as_str()), _ => None }).collect();
    for want in ["Downloading Gaming", "Installing Gaming", "Downloading Office"] {
        assert!(labels.contains(&want), "{labels:?}");
    }
    let percents: Vec<u8> = o.events.iter().filter_map(|e| match e { Event::Progress { percent } => Some(*percent), _ => None }).collect();
    assert!(percents.windows(2).all(|w| w[0] < w[1]), "{percents:?}");
}

#[test]
fn no_group_chosen_runs_no_pacman_and_needs_no_list() {
    let m = machine();
    let o = Setup { list: None, ..Setup::new("no-groups") }.run(&m, &plan_for(&m, EMPTY, Mode::Erase, false));
    assert!(o.ok, "{}", o.log);
    let groups = |l: &String| l.contains("pacman -T") || l.contains("pacman -S");
    assert!(!o.lines().iter().any(groups), "{}", o.log);
}

#[test]
fn a_group_that_cannot_be_downloaded_is_told_and_the_others_still_come() {
    let m = machine();
    let plan = plan_with(&m, Mode::Erase, true, &["gaming", "office"]);
    let o = Setup { fail: Some(("chroot", "pacman -Suw --needed --noconfirm --ignore= -- linux-headers")), ..Setup::new("group-offline") }.run(&m, &plan);
    assert!(o.ok, "{}", o.log);
    o.closed();
    let lines = o.lines().join("\n");
    assert!(!lines.contains("pacman -Su --needed --noconfirm --ignore= -- linux-headers"), "{lines}");
    assert!(lines.contains("pacman -Su --needed --noconfirm --ignore= -- libreoffice-fresh foundry"), "{lines}");
    let note = note_of(&o).unwrap();
    assert!(note.starts_with("Gaming isn't installed") && note.contains("Welcome") && !note.contains("Office"), "{note}");

    // Without internet: both, and setup still finishes.
    let o = Setup { fail: Some(("chroot", "pacman -Suw")), ..Setup::new("groups-offline") }.run(&m, &plan);
    assert!(o.ok, "{}", o.log);
    assert!(note_of(&o).unwrap().starts_with("Gaming and Office aren't installed"), "{:?}", note_of(&o));

    // One that downloads and then won't install is told too.
    let o = Setup { fail: Some(("chroot", "pacman -Su --needed --noconfirm --ignore= -- libreoffice")), ..Setup::new("group-broken") }.run(&m, &plan);
    assert!(o.ok && note_of(&o).unwrap().starts_with("Office isn't installed"), "{}", o.log);
}

#[test]
fn a_download_that_runs_out_of_time_is_not_installed_and_leaves_no_lock() {
    let m = machine();
    let plan = plan_with(&m, Mode::Erase, false, &["gaming", "office"]);
    let o = Setup { hangs: Some("lutris"), ..Setup::new("group-slow") }.run(&m, &plan);
    assert!(o.ok, "{}", o.log);
    o.closed();
    assert!(!o.target.join("var/lib/pacman/db.lck").exists(), "{}", o.log);
    let lines = o.lines().join("\n");
    assert!(!lines.contains("pacman -Su --needed --noconfirm --ignore= -- linux-headers"), "{lines}");
    assert!(lines.contains("pacman -Su --needed --noconfirm --ignore= -- libreoffice-fresh"), "{lines}");
    assert!(note_of(&o).unwrap().starts_with("Gaming isn't"));
}

#[test]
fn a_group_that_is_not_listed_is_refused_before_anything_is_written() {
    let m = machine();
    let odd = |p: &'static str| -> &'static str { p };
    let cases: [(&str, &[&str], Option<&str>); 6] = [
        ("unknown", &["office", "games"], Some(LIST)),
        ("no-list", &["office"], None),
        ("broken-list", &["office"], Some("{")),
        ("option", &["x"], Some(odd(r#"{"groups":[{"id":"x","name":"X","packages":{"arch":["ok","--config=/tmp/evil"]}}]}"#))),
        ("shell", &["x"], Some(odd(r#"{"groups":[{"id":"x","name":"X","packages":{"arch":["ok; rm -rf /"]}}]}"#))),
        ("empty", &["x"], Some(odd(r#"{"groups":[{"id":"x","name":"X","packages":{}}]}"#))),
    ];
    for (name, ids, list) in cases {
        let o = Setup { list, ..Setup::new(&format!("group-{name}")) }.run(&m, &plan_with(&m, Mode::Erase, false, ids));
        assert!(!o.ok, "{name}");
        let written: Vec<String> = o.ran.iter().filter(|c| writes(c)).map(Cmd::line).collect();
        assert!(written.is_empty(), "{name}: {written:?}");
        assert!(o.failure().1.contains("Nothing"), "{name}: {:?}", o.failure());
    }
    // Twice the same, or an empty id, doesn't even make a plan.
    for ids in [vec!["office", "office"], vec![""]] {
        let mut c = choice(&m, EMPTY, Mode::Erase, false);
        c.groups = ids.iter().map(|s| s.to_string()).collect();
        assert!(build(&c, &m).is_err(), "{ids:?}");
    }
}

#[test]
fn groups_come_to_a_kept_home_and_to_a_locked_disk() {
    let office = |o: &Outcome| o.lines().iter().any(|l| l.contains("pacman -Su --needed --noconfirm --ignore= -- libreoffice-fresh foundry"));
    let m = linux_machine();
    let mut c = choice(&m, "/dev/sdb", KEEP_HOME(), false);
    c.groups = vec!["office".into()];
    let o = Setup::new("groups-kept-home").run(&m, &build(&c, &m).unwrap());
    assert!(o.ok && office(&o), "{}", o.log);
    o.closed();

    let m = machine();
    let o = Setup::new("groups-locked").run(&m, &plan_with(&m, Mode::Erase, true, &["office"]));
    assert!(o.ok && office(&o), "{}", o.log);
    o.closed();
}

#[test]
fn a_btrfs_that_holds_a_whole_other_system_is_not_taken_for_a_home() {
    let m = linux_machine();
    let plan = plan_for(&m, "/dev/sdb", KEEP_HOME(), false);
    fn others(at: &Path) {
        fs::create_dir_all(at.join("@home")).unwrap();
    }
    fn fedora(at: &Path) {
        fs::create_dir_all(at.join("home")).unwrap();
        fs::create_dir_all(at.join("root")).unwrap();
    }
    fn homes(at: &Path) {
        fs::create_dir_all(at.join("home")).unwrap();
        fs::create_dir_all(at.join("asha")).unwrap();
    }
    assert!(!Setup { look: Some(fedora), home_kind: "btrfs", ..Setup::new("fedora-btrfs") }.run(&m, &plan).ok);
    assert!(Setup { look: Some(homes), home_kind: "btrfs", ..Setup::new("homes-btrfs") }.run(&m, &plan).ok);
    let o = Setup { look: Some(others), home_kind: "btrfs", ..Setup::new("others-btrfs") }.run(&m, &plan);
    assert!(!o.ok && o.failure().0.contains("a whole other system") && !o.lines().iter().any(|l| l.starts_with("mkfs")), "{}", o.log);
    o.closed();
}

#[test]
fn windows_gets_an_entry_when_nothing_else_made_one_and_only_our_old_fallback_goes() {
    let m = machine();
    let plan = plan_for(&m, WIN, Mode::Beside { forge_bytes: 300 * GB }, false);
    fn esp(at: &Path, fallback: &str) {
        for (path, text) in [("EFI/Microsoft/Boot/bootmgfw.efi", "windows"), ("EFI/forge-os/grubx64.efi", "old forge"), ("EFI/BOOT/BOOTX64.EFI", fallback)] {
            fs::create_dir_all(at.join(path).parent().unwrap()).unwrap();
            fs::write(at.join(path), text).unwrap();
        }
    }
    let fallback = |o: &Outcome| fs::read_to_string(o.target.join("efi/EFI/BOOT/BOOTX64.EFI")).unwrap();
    let o = Setup { esp: Some(|at| esp(at, "windows' own")), broken: Some("bootmgfw.efi"), ..Setup::new("own-fallback") }.run(&m, &plan);
    assert!(fs::read_to_string(o.target.join("etc/grub.d/12_windows")).unwrap().contains("bootmgfw.efi"), "{}", o.log);
    assert!(!o.ok && o.failure().0.contains("no entry for Windows"));
    assert_eq!(fallback(&o), "windows' own");
    let o = Setup { esp: Some(|at| esp(at, "old forge")), ..Setup::new("old-fallback") }.run(&m, &plan);
    assert!(o.ok, "{}", o.log);
    assert!(!o.target.join("etc/grub.d/12_windows").exists());
    assert_eq!(fallback(&o), "grub");
}

#[test]
fn a_download_that_loses_a_file_is_taken_up_again_but_not_for_ever() {
    let m = machine();
    let plan = plan_with(&m, Mode::Erase, false, &["office"]);
    let tries = |o: &Outcome| o.lines().iter().filter(|l| l.contains("pacman -Suw")).count();
    let o = Setup { stalls: 3, ..Setup::new("group-stalls") }.run(&m, &plan);
    assert!(o.ok && note_of(&o).is_none(), "{}", o.log);
    assert_eq!(tries(&o), 4);
    let o = Setup { stalls: 99, ..Setup::new("group-stalls-on") }.run(&m, &plan);
    assert!(o.ok && note_of(&o).unwrap().starts_with("Office isn't installed"), "{}", o.log);
    assert_eq!(tries(&o), 8);
}

// udev re-reads a changed table by itself and may add the partitions first;
// partx then says "error adding partition 6".
#[test]
fn it_does_not_matter_who_tells_the_kernel_of_a_new_partition() {
    let m = machine();
    let plan = plan_for(&m, WIN, Mode::Beside { forge_bytes: 300 * GB }, false);
    for (name, fail) in [("partx-refuses", ("partx", "")), ("udev-is-slow", ("udevadm", "settle"))] {
        let o = Setup { fail: Some(fail), ..Setup::new(name) }.run(&m, &plan);
        assert!(o.ok, "{name}: {}", o.log);
    }
}

#[test]
fn programs_the_disk_has_no_room_for_are_left_and_a_half_updated_system_is_not_called_installed() {
    let m = machine();
    let plan = plan_with(&m, Mode::Erase, false, &["office"]);
    let o = Setup { full: true, ..Setup::new("group-no-room") }.run(&m, &plan);
    assert!(o.ok && note_of(&o).unwrap().starts_with("Office isn't installed"), "{}", o.log);
    assert!(!o.lines().iter().any(|l| l.contains("pacman -Suw")), "{}", o.log);

    let o = Setup { stops_inside: true, ..Setup::new("group-half") }.run(&m, &plan);
    assert!(!o.ok && o.failure().0.contains("Install again, without programs"), "{}", o.log);
    o.closed();
}
