//! Where things are and how programs are run. Everything is under `root`,
//! which is "/" in a package; only the tests' build can move it.

use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

#[derive(Clone, Debug)]
pub struct Sys {
    pub root: PathBuf,
}

impl Sys {
    pub fn new() -> Sys {
        #[cfg(feature = "test-hooks")]
        if let Some(r) = std::env::var_os("REKINDLE_ROOT") {
            return Sys { root: r.into() };
        }
        Sys { root: "/".into() }
    }

    pub fn path(&self, p: &str) -> PathBuf {
        self.root.join(p.trim_start_matches('/'))
    }

    pub fn is_real(&self) -> bool {
        self.root == Path::new("/")
    }

    /// A program by its name, with a clean environment. In a test root, a
    /// stand-in under `<root>/usr/bin` wins over the real program, and those
    /// that act on the computer are never the real ones: a test whose stand-ins
    /// were gone once restarted a developer's computer.
    pub fn command(&self, name: &str) -> Command {
        let ours = self.path("usr/bin").join(name);
        const ACTS: [&str; 21] = [
            "systemctl", "loginctl", "busctl", "pacman", "mount", "umount", "btrfs", "snapper", "grub-editenv", "grub-mkconfig",
            "mkinitcpio", "dkms", "plymouth", "pkexec", "notify-send", "systemd-inhibit", "systemd-run",
            "hearthctl", "forgectl", "temper", "forge-login",
        ];
        let bin = if !self.is_real() && (ours.exists() || ACTS.contains(&name)) { ours } else { Path::new("/usr/bin").join(name) };
        let mut c = Command::new(bin);
        c.env_clear()
            .env("PATH", "/usr/bin")
            .env("LC_ALL", "C.UTF-8")
            .env("HOME", "/root")
            .stdin(Stdio::null());
        if !self.is_real() {
            c.env("REKINDLE_ROOT", &self.root);
        }
        c
    }

    /// Runs and gives back standard output; the error is what it said.
    pub fn run(&self, name: &str, args: &[&str]) -> Result<String, String> {
        output(self.command(name).args(args))
    }

    /// Forge's version: what the updater installed last, else what the
    /// `rekindle` package says (packages keep their own versions, so only the
    /// updater knows which release they add up to).
    pub fn installed_version(&self) -> String {
        let updated = crate::root::State::load(self).installed;
        let packaged = std::fs::read_to_string(self.path("usr/share/rekindle/version"))
            .map(|s| s.trim().to_string())
            .unwrap_or_else(|_| "0".into());
        // `pacman -Syu` by hand brings a newer `rekindle` than the last update.
        if updated.is_empty() || crate::feed::compare(&packaged, &updated).is_gt() { packaged } else { updated }
    }

    /// The public halves of the keys a release may be signed with.
    pub fn keys(&self) -> Vec<String> {
        let Ok(dir) = std::fs::read_dir(self.path("usr/share/rekindle/keys")) else { return vec![] };
        dir.flatten()
            .filter(|e| e.path().extension().is_some_and(|x| x == "pub"))
            .filter_map(|e| std::fs::read_to_string(e.path()).ok())
            .collect()
    }
}

impl Default for Sys {
    fn default() -> Self {
        Self::new()
    }
}

pub fn output(c: &mut Command) -> Result<String, String> {
    let Output { status, stdout, stderr } =
        c.output().map_err(|e| format!("{}: {e}", c.get_program().to_string_lossy()))?;
    let out = String::from_utf8_lossy(&stdout).into_owned();
    if status.success() {
        return Ok(out);
    }
    let said = String::from_utf8_lossy(&stderr);
    Err(format!("{said}{out}"))
}

/// Writes beside and renames, so a reader and a power cut see old or new.
pub fn write_atomic(path: &Path, data: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mut name = path.file_name().unwrap_or_default().to_os_string();
    name.push(format!(".{}.new", std::process::id()));
    let tmp = path.with_file_name(name);
    let mut f = std::fs::File::create(&tmp)?;
    f.write_all(data)?;
    f.sync_all()?;
    std::fs::rename(&tmp, path)
}

/// Free bytes where `path` is (or its nearest existing parent).
pub fn free_space(path: &Path) -> u64 {
    use std::os::unix::ffi::OsStrExt;
    let at = path.ancestors().find(|p| p.exists()).unwrap_or(Path::new("/"));
    let Ok(c) = std::ffi::CString::new(at.as_os_str().as_bytes()) else { return 0 };
    let mut s: libc::statvfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statvfs(c.as_ptr(), &mut s) } != 0 {
        return 0;
    }
    s.f_bavail as u64 * s.f_frsize as u64
}

/// An exclusive lock held for as long as the value lives; None if taken.
pub fn lock(path: &Path) -> Option<std::fs::File> {
    use std::os::fd::AsRawFd;
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).ok()?;
    }
    // Only the owner may open it: whoever can open a file can lock it.
    use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
    let f = std::fs::OpenOptions::new().create(true).append(true).mode(0o600).open(path).ok()?;
    f.set_permissions(std::fs::Permissions::from_mode(0o600)).ok()?;
    (unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0).then_some(f)
}

/// False on battery below 30 %. A computer without a battery is plugged in.
pub fn power_ok(sys: &Sys) -> bool {
    plugged_in(sys) || battery(sys).is_none_or(|p| p >= 30)
}

pub fn plugged_in(sys: &Sys) -> bool {
    let Ok(dir) = std::fs::read_dir(sys.path("sys/class/power_supply")) else { return true };
    let read = |p: &Path| std::fs::read_to_string(p).unwrap_or_default().trim().to_string();
    let mut mains = false;
    for e in dir.flatten() {
        let p = e.path();
        if read(&p.join("type")) == "Mains" || read(&p.join("type")).starts_with("USB") {
            mains = true;
            if read(&p.join("online")) == "1" {
                return true;
            }
        }
    }
    // No charger listed at all: trust only a computer without a battery.
    !mains && battery(sys).is_none()
}

fn battery(sys: &Sys) -> Option<u32> {
    let dir = std::fs::read_dir(sys.path("sys/class/power_supply")).ok()?;
    let read = |p: PathBuf| std::fs::read_to_string(p).unwrap_or_default().trim().to_string();
    dir.flatten()
        .map(|e| e.path())
        // A mouse's battery has scope "Device".
        .filter(|p| read(p.join("type")) == "Battery" && read(p.join("scope")) != "Device")
        .filter_map(|p| read(p.join("capacity")).parse().ok())
        .max()
}
