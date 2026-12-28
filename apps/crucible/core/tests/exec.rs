//! The executor against a pretend computer: every program is recorded instead
//! of run, and the "disk" is a folder in the temporary directory.

mod common;

use std::collections::VecDeque;
use std::fs;
use std::path::{Path, PathBuf};

use common::*;
use crucible_core::GB;
use crucible_core::choice::Mode;
use crucible_core::exec::{Event, Log, Places, install};
use crucible_core::facts::Shrink;
use crucible_core::plan::{Machine, Plan, build};
use crucible_core::runner::{Cmd, Input, Out, Runner};
use crucible_core::secrets::Secret;
use crucible_core::system::{System, medium_sources, on_live_medium};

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
        "cryptsetup" => !has("--test-passphrase") && !has("close"),
        _ => true,
    }
}

struct Fake {
    target: PathBuf,
    ran: Vec<Cmd>,
    /// Whether the pretend locked volume is open.
    open: bool,
    mounted: Vec<String>,
    /// The program (and a word of its arguments) that fails.
    fail: Option<(String, String)>,
    /// What grub-mkconfig leaves out, to see that the check notices.
    broken: Option<&'static str>,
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
                for k in ["linux", "linux-zen"] {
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
                let mut cfg = format!("linux /vmlinuz-linux root=UUID={root}\ninitrd /initramfs-linux.img\nlinux /vmlinuz-linux-zen\ninitrd /initramfs-linux-zen.img\nchainloader /EFI/Microsoft/Boot/bootmgfw.efi\n");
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
            && cmd.line().starts_with(program.as_str())
            && cmd.line().contains(word.as_str())
        {
            return Ok(Out { code: 1, stderr: "pretend failure".into(), ..Out::default() });
        }
        match cmd.line().as_str() {
            l if l.starts_with("cryptsetup open --key-file") => self.open = true,
            "cryptsetup close cryptroot" => self.open = false,
            _ => {}
        }
        let mut out = Out::default();
        let last = cmd.args.last().cloned().unwrap_or_default();
        match cmd.program.as_str() {
            "mount" => self.mounted.push(last.clone()),
            "umount" => self.mounted.retain(|m| *m != last),
            _ => {}
        }
        match cmd.program.as_str() {
            "blkid" if cmd.args.contains(&"TYPE".to_string()) => {
                let t = if last.ends_with("p1") || last == "/dev/sdb1" { "vfat" } else if last.contains("mapper") || last.ends_with("p2") { "btrfs" } else { "ext4" };
                out.stdout = t.into();
            }
            "blkid" => out.stdout = Fake::uuid(&last).into_bytes(),
            "df" => out.stdout = b"Avail\n500000000\n".to_vec(),
            "efibootmgr" => out.stdout = b"Boot0001* forge-os\n".to_vec(),
            // Nobody is called liveuser twice.
            "chroot" if cmd.args.get(1).is_some_and(|a| a == "id") => {}
            "chroot" => self.inside(&cmd.args[1..]),
            "rsync" => {
                for k in ["linux", "linux-zen"] {
                    self.put(&format!("usr/lib/modules/{k}/pkgbase"), k);
                    self.put(&format!("usr/lib/modules/{k}/vmlinuz"), k);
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
}

impl System for Computer {
    fn machine(&mut self, _: &mut dyn Runner, _: bool) -> Result<Machine, String> {
        Ok(if self.looks.len() > 1 { self.looks.pop_front().unwrap() } else { self.looks[0].clone() })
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
}

impl<'a> Setup<'a> {
    fn new(name: &'a str) -> Self {
        Setup { name, fail: None, broken: None, busy: None, later: None, password: ASCII_PASSWORD }
    }

    fn run(self, m: &Machine, plan: &Plan) -> Outcome {
        let dir = Path::new(env!("CARGO_TARGET_TMPDIR")).join(self.name);
        let _ = fs::remove_dir_all(&dir);
        let places = Places { target: dir.join("target"), source: dir.join("source"), live_etc: dir.join("live-etc") };
        for (path, text) in [("usr/local/bin/forge-postinstall.sh", ""), ("usr/share/zoneinfo/Asia/Kolkata", "tz")] {
            let p = places.source.join(path);
            fs::create_dir_all(p.parent().unwrap()).unwrap();
            fs::write(p, text).unwrap();
        }
        let wifi = places.live_etc.join("NetworkManager/system-connections");
        fs::create_dir_all(&wifi).unwrap();
        fs::write(wifi.join("Home.nmconnection"), "psk=wifi-secret").unwrap();
        let mut fake = Fake { target: places.target.clone(), ran: Vec::new(), open: false, mounted: Vec::new(), fail: self.fail.map(|(a, b)| (a.into(), b.into())), broken: self.broken };
        let mut computer = Computer { looks: VecDeque::from([m.clone()]), busy: self.busy.map(Into::into) };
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
    assert_eq!(o.events.last(), Some(&Event::Done { recovery_key: None }));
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
    assert!(fs::read_to_string(o.target.join("home/asha/.config/forge/forge.toml")).unwrap().contains("keyboard_layout = \"us\""));
}

#[test]
fn rule6_no_secret_in_arguments_log_plan_or_events() {
    let m = machine();
    let plan = plan_for(&m, EMPTY, Mode::Erase, true);
    let o = Setup::new("secrets").run(&m, &plan);
    assert!(o.ok, "{:?}\n{}", o.events.last(), o.log);
    let Some(Event::Done { recovery_key: Some(key) }) = o.events.last() else { panic!() };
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
        ("wipefs", ""), ("sfdisk", ""), ("mkfs.fat", ""), ("cryptsetup", "luksFormat"), ("cryptsetup", "luksAddKey"), ("cryptsetup", "open"),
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
        ("ntfsresize", "--size 5", "file system was made smaller"),
        ("sfdisk", "-N", "file system was made smaller"),
        ("sfdisk", "--append", "Windows was made smaller"),
        ("rsync", "", "unfinished"),
    ]
    .iter()
    .enumerate()
    {
        // "--size 5": the real resize, not the test with --no-action.
        let word = if *word == "--size 5" { "ntfsresize --size" } else { word };
        let program = if word.starts_with("ntfsresize") { "ntfsresize --size" } else { program };
        let word = if word.starts_with("ntfsresize") { "" } else { word };
        let o = Setup { fail: Some((program, word)), ..Setup::new(&format!("bfail{i}")) }.run(&m, &beside);
        let (_, state) = o.failure();
        assert!(state.contains(say), "{program} {word}: {state}");
        o.closed();
    }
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
