//! The way back. Before the first change: a copy of /boot (the kernels live on
//! another partition, which a snapshot of the root does not hold) and a
//! writable snapshot of the root, `@rekindle-before`. Going back exchanges that
//! snapshot with the root subvolume in one atomic step and puts /boot back.
//! Until it is certain that the new system starts, GRUB's default is the old
//! one, so that a power cut at any moment leaves a computer that starts.

use super::{Phase, State, home, sync_disks};
use crate::feed;
use crate::sys::{Sys, free_space, write_atomic};
use std::fs;
use std::io::Read;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

pub const BEFORE: &str = "@rekindle-before";
const NEW: &str = "@rekindle-new";
const BROKEN: &str = "@rekindle-broken-";
const OLD_DIR: &str = "boot/rekindle-old";
const MARK: (&str, &str) = ("# >>> rekindle", "# <<< rekindle");
/// Where forge-start puts the start menu's theme, under /boot.
const THEME_DIR: &str = "grub/themes/forge";

/// The device and subvolume the running root is mounted from.
fn root_mount(sys: &Sys) -> Result<(String, String), String> {
    let field = |f: &str| sys.run("findmnt", &["-nvo", f, "/"]).map(|s| s.trim().to_string());
    if field("FSTYPE")? != "btrfs" {
        return Err("The system disk is not btrfs, so there is no way back from this update.".into());
    }
    let sub = field("FSROOT")?.trim_start_matches('/').to_string();
    if sub.is_empty() || sub.contains('/') {
        return Err("The system is not in a subvolume of its own, so there is no way back from this update.".into());
    }
    Ok((field("SOURCE")?, sub))
}

/// Whether the system disk is encrypted, so that GRUB cannot read it.
pub fn locked(sys: &Sys) -> bool {
    let Ok((device, _)) = root_mount(sys) else { return false };
    sys.run("lsblk", &["-ndo", "TYPE", "--", &device]).is_ok_and(|t| t.trim() == "crypt")
}

/// Whether an update could be undone here, all of it: going back replaces the
/// whole root, so the user's files must not be in it, and something has to
/// choose the old system when the new one does not start.
pub fn possible(sys: &Sys) -> Result<(), String> {
    root_mount(sys)?;
    let mounted = |field: &str, at: &str| sys.run("findmnt", &["-nvo", field, at]).is_ok_and(|s| !s.trim().is_empty());
    if !mounted("FSROOT", "/home") {
        return Err("Your files are not on a part of the disk of their own (/home), so there is no way back from this update.".into());
    }
    if !sys.path("boot/grub/grub.cfg").exists() || !mounted("UUID", "/boot") {
        return Err("This computer does not start through GRUB from a /boot of its own, so there is no way back from this update.".into());
    }
    Ok(())
}

pub fn running_from_before(sys: &Sys) -> bool {
    root_mount(sys).is_ok_and(|(_, sub)| sub == BEFORE)
}

/// The whole btrfs, mounted for as long as the value lives.
pub struct Top<'a> {
    sys: &'a Sys,
    pub at: PathBuf,
}

impl<'a> Top<'a> {
    pub fn mount(sys: &'a Sys) -> Result<Top<'a>, String> {
        let (device, _) = root_mount(sys)?;
        let at = sys.path("run/rekindle/top");
        fs::create_dir_all(&at).map_err(|e| e.to_string())?;
        sys.run("mount", &["-o", "subvolid=5", "--", &device, &at.to_string_lossy()])?;
        Ok(Top { sys, at })
    }

    pub fn delete(&self, name: &str) -> Result<(), String> {
        let p = self.at.join(name);
        if !p.exists() {
            return Ok(());
        }
        // Subvolumes that systemd made inside would block the delete.
        self.sys.run("btrfs", &["subvolume", "delete", "--recursive", &p.to_string_lossy()]).map(|_| ())
    }

    fn snapshot(&self, from: &str, to: &str) -> Result<(), String> {
        self.delete(to)?;
        let (from, to) = (self.at.join(from), self.at.join(to));
        self.sys.run("btrfs", &["subvolume", "snapshot", &from.to_string_lossy(), &to.to_string_lossy()]).map(|_| ())
    }

    /// Removes roots that were gone back from: they hold whatever was saved
    /// into the system since the update, so only after `KEEP_DAYS`, or at once
    /// when the disk needs the room. Never the running one.
    pub fn sweep(&self, need_room: bool) -> bool {
        let running = root_mount(self.sys).map(|(_, s)| s).unwrap_or_default();
        let mut removed = false;
        for e in fs::read_dir(&self.at).into_iter().flatten().flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            let kept_for = |t: u64| feed::now() <= t + super::KEEP_DAYS * 86400;
            let old = name.strip_prefix(BROKEN).and_then(|t| t.parse().ok()).is_some_and(|t| need_room || !kept_for(t));
            if name != running && (old || name == NEW) {
                removed |= self.delete(&name).is_ok() && old;
            }
        }
        removed
    }
}

impl Drop for Top<'_> {
    fn drop(&mut self) {
        let _ = self.sys.run("umount", &["-l", &self.at.to_string_lossy()]);
    }
}

/// Everything needed to go back, taken before the first change.
pub fn make_before(sys: &Sys, state: &State) -> Result<(), String> {
    let (_, sub) = root_mount(sys)?;
    let home = home(sys);
    let version = if state.from.is_empty() { "?".into() } else { state.from.clone() };
    write_atomic(&home.join("rootsub"), sub.as_bytes()).map_err(|e| e.to_string())?;
    let release = sys.run("uname", &["-r"])?.trim().to_string();
    let pkgbase = fs::read_to_string(sys.path("usr/lib/modules").join(&release).join("pkgbase"))
        .map_err(|_| "The running kernel is not one installed by pacman; restart first.".to_string())?;
    let cmdline = fs::read_to_string(sys.path("proc/cmdline")).map_err(|e| e.to_string())?;
    write_atomic(&home.join("oldkernel"), format!("{}\n{}", pkgbase.trim(), cmdline.trim()).as_bytes())
        .map_err(|e| e.to_string())?;

    let copy = home.join("boot-before");
    let _ = fs::remove_dir_all(&copy);
    let need = tree_size(&sys.path("boot"));
    if free_space(&home) < need + (500 << 20) {
        return Err("There is not enough room on the disk to keep a copy of /boot.".into());
    }
    let part = home.join("boot-before.new");
    let _ = fs::remove_dir_all(&part);
    copy_tree(&sys.path("boot"), &part).map_err(|e| format!("/boot could not be copied: {e}"))?;
    sync_disks();
    fs::rename(&part, &copy).map_err(|e| e.to_string())?;

    let top = Top::mount(sys)?;
    top.snapshot(&sub, BEFORE)?;
    // For the person, in their list of snapshots; going back doesn't need it.
    let _ = sys.run(
        "snapper",
        &["-c", "root", "create", "--cleanup-algorithm", "number", "--description", &format!("Before the update from Forge {version}")],
    );
    sync_disks();
    Ok(())
}

/// Until when the root in `name` is kept; its name says when it was put aside.
pub fn kept_until(name: &str) -> u64 {
    name.strip_prefix(BROKEN).and_then(|t| t.parse::<u64>().ok()).map_or(0, |t| t + super::KEEP_DAYS * 86400)
}

/// Removes every root that was gone back from. True if there was one.
pub fn make_room(sys: &Sys) -> bool {
    let Ok(top) = Top::mount(sys) else { return false };
    let removed = top.sweep(true);
    if removed {
        // btrfs frees the space after the delete returns.
        let _ = sys.run("btrfs", &["subvolume", "sync", &top.at.to_string_lossy()]);
    }
    removed
}

pub fn forget(sys: &Sys) {
    let _ = fs::remove_dir_all(home(sys).join("boot-before"));
    if let Ok(top) = Top::mount(sys) {
        let _ = top.delete(BEFORE);
    }
}

/// Puts the root and /boot back as they were before the update. The caller
/// restarts. Safe to run again after a power cut. `kernel_too`: the new system
/// was tried and not wanted, so a chosen change of kernel is off as well.
pub fn restore(sys: &Sys, why: &str, kernel_too: bool) -> Result<(), String> {
    let home = home(sys);
    let sub = fs::read_to_string(home.join("rootsub")).map_err(|_| "there is nothing to go back to".to_string())?;
    let sub = sub.trim();
    if !home.join("boot-before").is_dir() {
        return Err("the copy of /boot is gone".into());
    }
    let top = Top::mount(sys)?;
    if !top.at.join(BEFORE).is_dir() {
        return Err("the snapshot from before the update is gone".into());
    }
    // From here to the end, a start without us comes up in the old system.
    let armed = arm(sys, "tried");

    let current = top.at.join(sub);
    // A second run after a power cut: the old system is already in place, and
    // the root that was kept is the one the first run put aside.
    if !(current.is_dir() && State::load(&Sys { root: current.clone() }).phase == Phase::WentBack) {
        // The copy takes the name the broken root is kept under, so that the
        // exchange leaves it there in the same step.
        let aside = current.exists();
        let now = feed::now();
        let name = if aside { format!("{BROKEN}{now}") } else { NEW.into() };
        top.snapshot(BEFORE, &name)?;
        let new = top.at.join(&name);
        let mut state = State::load(sys);
        state.phase = Phase::WentBack;
        state.message = why.into();
        state.when = now;
        state.tonight = false;
        state.undo = false;
        if aside {
            state.kept = name;
            state.kept_device = root_mount(sys)?.0;
        }
        let target = Sys { root: new.clone() };
        // The state in the snapshot is from before: its version is the true one,
        // and so is the list of what that version had. With the new version's,
        // updating again would take its new packages for ones the user removed.
        let before = State::load(&target);
        state.installed = before.installed;
        state.packages = before.packages;
        state.save(&target)?;
        // Else the next update would choose that kernel all over again.
        if kernel_too {
            super::cleanup::stay(sys, &target);
            super::login::stay(sys, &target);
        }
        let _ = fs::remove_file(new.join("system-update"));
        // Networks and paired devices joined since are not the update's doing.
        for keep in ["etc/NetworkManager/system-connections", "var/lib/bluetooth"] {
            let from = sys.path(keep);
            if from.is_dir() {
                let _ = copy_tree_keeping_modes(sys, &from, &new.join(keep));
            }
        }
        sync_disks();
        if aside {
            exchange(&new, &current).map_err(|e| format!("the old system could not be put in place: {e}"))?;
        } else {
            fs::rename(&new, &current).map_err(|e| e.to_string())?;
        }
        sync_disks();
    }
    restore_boot(sys).map_err(|e| {
        format!("/boot could not be put back ({e}). Restart and choose \"Forge as it was before the last update\".")
    })?;
    if armed {
        disarm(sys);
    }
    sync_disks();
    Ok(())
}

/// The user's "Go back", for as long as it is offered.
pub fn back(sys: &Sys) -> Result<(), String> {
    let _lock = super::lock(sys)?;
    let state = State::load(sys);
    if !state.undo || !matches!(state.phase, Phase::Good | Phase::Installed) {
        return Err("There is no version to go back to.".into());
    }
    if feed::now() > state.when + super::KEEP_DAYS * 86400 {
        return Err("The version from before is no longer kept.".into());
    }
    super::login::off(sys);
    restore(sys, "You went back.", true)
}

fn exchange(a: &Path, b: &Path) -> std::io::Result<()> {
    let c = |p: &Path| std::ffi::CString::new(p.as_os_str().as_bytes()).map_err(std::io::Error::other);
    let (a, b) = (c(a)?, c(b)?);
    let r = unsafe {
        libc::renameat2(libc::AT_FDCWD, a.as_ptr(), libc::AT_FDCWD, b.as_ptr(), libc::RENAME_EXCHANGE)
    };
    if r == 0 { Ok(()) } else { Err(std::io::Error::last_os_error()) }
}

/// Keeps a start-up entry for the old system, built from the copy of /boot, and
/// tells GRUB what to do on the next starts: "new" tries the new system once,
/// "tried" takes the old one, "seen" the new one. False where this cannot be
/// done (not GRUB, /boot not a partition of its own, or no room there).
pub fn arm(sys: &Sys, mode: &str) -> bool {
    if sys.path("boot/grub/grub.cfg").exists() {
        arm_inner(sys, mode).is_ok()
    } else {
        false
    }
}

fn arm_inner(sys: &Sys, mode: &str) -> Result<(), String> {
    let e = |e: std::io::Error| e.to_string();
    let uuid_of = |at: &str| -> Result<String, String> {
        let uuid = sys.run("findmnt", &["-nvo", "UUID", at])?.trim().to_string();
        if uuid.is_empty() || !uuid.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
            return Err(format!("{at} is not a partition of its own"));
        }
        Ok(uuid)
    };
    // grubenv, which GRUB writes to, needs a /boot that is not btrfs.
    let boot = uuid_of("/boot")?;
    let env = sys.path("boot/grub/grubenv");
    let env_s = env.to_string_lossy().into_owned();
    if !env.exists() {
        sys.run("grub-editenv", &[&env_s, "create"])?;
    }
    if !sys.path(OLD_DIR).join("ready").exists() {
        let old = fs::read_to_string(home(sys).join("oldkernel")).map_err(e)?;
        let (pkgbase, cmdline) = old.split_once('\n').ok_or("no old kernel")?;
        let saved = home(sys).join("boot-before");
        // Name in the copy of /boot, and in our folder. The kernel first, the
        // start-up image last: microcode is loaded before it.
        let mut files = vec![(format!("vmlinuz-{pkgbase}"), "vmlinuz")];
        files.extend(
            ["intel-ucode.img", "amd-ucode.img"].into_iter().filter(|u| saved.join(u).exists()).map(|u| (u.to_string(), u)),
        );
        files.push((format!("initramfs-{pkgbase}.img"), "initramfs.img"));
        let size: u64 = files.iter().filter_map(|(f, _)| saved.join(f).metadata().ok()).map(|m| m.len()).sum();
        let dir = sys.path(OLD_DIR);
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).map_err(e)?;
        // Room must stay for the new images; see prepare's check.
        let (disk, paths) = if free_space(&sys.path("boot")) >= size.saturating_mul(2) + (32 << 20) {
            for (from, to) in &files {
                fs::copy(saved.join(from), dir.join(to)).map_err(e)?;
            }
            (boot, files.iter().map(|f| format!("/rekindle-old/{}", f.1)).collect::<Vec<_>>())
        } else {
            // No room there: GRUB reads the copy that is inside the snapshot.
            if locked(sys) {
                return Err("no room on /boot".into());
            }
            let at = format!("/{BEFORE}/{}/boot-before", super::HOME);
            (uuid_of("/")?, files.iter().map(|f| format!("{at}/{}", f.0)).collect())
        };
        let entry = format!(
            "{}\nload_env\nif [ \"${{rekindle}}\" = \"new\" ]; then\n  set rekindle=tried\n  save_env rekindle\nelif [ \"${{rekindle}}\" = \"tried\" ]; then\n  set default=rekindle-before\nfi\nmenuentry 'Forge as it was before the last update' --id rekindle-before {{\n  insmod btrfs\n  search --no-floppy --fs-uuid --set=root {disk}\n  linux {} {}\n  initrd {}\n}}\n{}\n",
            MARK.0,
            paths[0],
            old_cmdline(cmdline),
            paths[1..].join(" "),
            MARK.1
        );
        let custom = sys.path("boot/grub/custom.cfg");
        let kept = without_block(&fs::read_to_string(&custom).unwrap_or_default());
        write_atomic(&custom, format!("{kept}{entry}").as_bytes()).map_err(e)?;
        sync_disks();
        write_atomic(&dir.join("ready"), b"").map_err(e)?;
    }
    sys.run("grub-editenv", &[&env_s, "set", &format!("rekindle={mode}")])?;
    sync_disks();
    Ok(())
}

pub fn disarm(sys: &Sys) {
    let env = sys.path("boot/grub/grubenv");
    if env.exists() {
        let _ = sys.run("grub-editenv", &[&env.to_string_lossy(), "unset", "rekindle"]);
    }
    let custom = sys.path("boot/grub/custom.cfg");
    if let Ok(text) = fs::read_to_string(&custom) {
        let kept = without_block(&text);
        if kept.is_empty() {
            let _ = fs::remove_file(&custom);
        } else {
            let _ = write_atomic(&custom, kept.as_bytes());
        }
    }
    let _ = fs::remove_dir_all(sys.path(OLD_DIR));
}

fn without_block(text: &str) -> String {
    let (mut out, mut inside) = (String::new(), false);
    for l in text.lines() {
        if l == MARK.0 {
            inside = true;
        } else if l == MARK.1 {
            inside = false;
        } else if !inside {
            out.push_str(l);
            out.push('\n');
        }
    }
    out
}

/// The running system's kernel line, pointed at the snapshot.
fn old_cmdline(cmdline: &str) -> String {
    let mut words: Vec<String> = Vec::new();
    let mut flags: Vec<String> = Vec::new();
    for w in cmdline.split_whitespace() {
        if w.starts_with("BOOT_IMAGE=") || w.starts_with("initrd=") {
            continue;
        }
        match w.strip_prefix("rootflags=") {
            Some(f) => flags.extend(
                f.split(',').filter(|f| !f.starts_with("subvol=") && !f.starts_with("subvolid=")).map(str::to_string),
            ),
            None => words.push(w.to_string()),
        }
    }
    flags.push(format!("subvol={BEFORE}"));
    words.push(format!("rootflags={}", flags.join(",")));
    // Nothing that GRUB's shell would read as more than a word.
    words.retain(|w| !w.contains(['"', '\'', '\\', '$', ';', '{', '}', '&', '|', '<', '>']));
    words.join(" ")
}

fn tree_size(p: &Path) -> u64 {
    let Ok(m) = p.symlink_metadata() else { return 0 };
    if m.is_dir() {
        fs::read_dir(p).into_iter().flatten().flatten().map(|e| tree_size(&e.path())).sum()
    } else {
        m.len()
    }
}

/// /boot, without our own entry's files.
fn copy_tree(from: &Path, to: &Path) -> std::io::Result<()> {
    fs::create_dir_all(to)?;
    for e in fs::read_dir(from)? {
        let e = e?;
        if e.file_name() == "rekindle-old" || e.file_name() == "lost+found" {
            continue;
        }
        let (src, dst) = (e.path(), to.join(e.file_name()));
        if e.file_type()?.is_dir() {
            copy_tree(&src, &dst)?;
        } else if e.file_type()?.is_file() {
            fs::copy(&src, &dst)?;
        }
    }
    Ok(())
}

fn copy_tree_keeping_modes(sys: &Sys, from: &Path, to: &Path) -> Result<(), String> {
    let _ = fs::remove_dir_all(to);
    if let Some(parent) = to.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    sys.run("cp", &["-a", "--", &from.to_string_lossy(), &to.to_string_lossy()]).map(|_| ())
}

fn same(a: &Path, b: &Path) -> bool {
    let len = |p: &Path| p.metadata().map(|m| m.len()).ok();
    if len(a) != len(b) {
        return false;
    }
    let hash = |p: &Path| fs::File::open(p).ok().and_then(|f| feed::sha256_of(f.take(u64::MAX)).ok());
    hash(a) == hash(b)
}

fn restore_boot(sys: &Sys) -> std::io::Result<()> {
    let saved = home(sys).join("boot-before");
    let boot = sys.path("boot");
    // Images that the update added take room that the old ones need.
    for e in fs::read_dir(&boot)? {
        let e = e?;
        let n = e.file_name();
        let s = n.to_string_lossy();
        if (s.starts_with("vmlinuz") || s.starts_with("initramfs")) && !saved.join(&n).exists() {
            fs::remove_file(e.path())?;
        }
    }
    // The start menu's theme that the update brought: the old menu names none,
    // and /boot is left as it was.
    if !saved.join(THEME_DIR).exists() {
        match fs::remove_dir_all(boot.join(THEME_DIR)) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
    }
    put_back(&saved, &boot)
}

fn put_back(from: &Path, to: &Path) -> std::io::Result<()> {
    fs::create_dir_all(to)?;
    for e in fs::read_dir(from)? {
        let e = e?;
        let (src, dst) = (e.path(), to.join(e.file_name()));
        let name = e.file_name();
        if e.file_type()?.is_dir() {
            put_back(&src, &dst)?;
            continue;
        }
        // These two are what keeps the old entry the default meanwhile.
        if name == "grubenv" || name == "custom.cfg" || same(&src, &dst) {
            continue;
        }
        let tmp = to.join(format!("{}.rk", name.to_string_lossy()));
        match fs::copy(&src, &tmp) {
            Ok(_) => {
                fs::File::open(&tmp)?.sync_all()?;
                fs::rename(&tmp, &dst)?;
            }
            // No room for both: the old entry has its own copy of the kernel.
            Err(err) if err.raw_os_error() == Some(libc::ENOSPC) => {
                let _ = fs::remove_file(&tmp);
                fs::remove_file(&dst)?;
                fs::copy(&src, &dst)?;
                fs::File::open(&dst)?.sync_all()?;
            }
            Err(err) => return Err(err),
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn old_entry_points_at_the_snapshot() {
        let got = old_cmdline("BOOT_IMAGE=/vmlinuz-linux root=UUID=ab rw rootflags=subvol=@,compress=zstd quiet x=\"$y\"");
        assert_eq!(got, "root=UUID=ab rw quiet rootflags=compress=zstd,subvol=@rekindle-before");
    }

    #[test]
    fn going_back_takes_the_new_theme_off_boot_and_keeps_an_old_one() {
        let root = std::env::temp_dir().join(format!("rk-theme-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let sys = Sys { root: root.clone() };
        let (boot, saved) = (sys.path("boot"), home(&sys).join("boot-before"));
        for dir in [&boot, &saved] {
            fs::create_dir_all(dir.join("grub")).unwrap();
            fs::write(dir.join("grub/grub.cfg"), "old").unwrap();
        }
        fs::create_dir_all(boot.join(THEME_DIR)).unwrap();
        fs::write(boot.join(THEME_DIR).join("theme.txt"), "new").unwrap();
        fs::write(boot.join("grub/grub.cfg"), "new menu").unwrap();
        restore_boot(&sys).unwrap();
        assert!(!boot.join(THEME_DIR).exists());
        assert_eq!(fs::read_to_string(boot.join("grub/grub.cfg")).unwrap(), "old");

        fs::create_dir_all(saved.join(THEME_DIR)).unwrap();
        fs::write(saved.join(THEME_DIR).join("theme.txt"), "was").unwrap();
        restore_boot(&sys).unwrap();
        assert_eq!(fs::read_to_string(boot.join(THEME_DIR).join("theme.txt")).unwrap(), "was");
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn only_our_block_is_removed() {
        let got = without_block("a\n# >>> rekindle\nx\n# <<< rekindle\nb\n");
        assert_eq!(got, "a\nb\n");
    }
}
