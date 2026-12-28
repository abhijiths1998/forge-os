//! Files, without ever following a symlink.
use std::ffi::{CString, OsStr, OsString};
use std::fs::{self, File};
use std::io;
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Component, Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub fn now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

pub fn uid() -> u32 {
    // SAFETY: getuid cannot fail.
    unsafe { libc::getuid() }
}

fn cstr(p: &Path) -> io::Result<CString> {
    CString::new(p.as_os_str().as_bytes()).map_err(|_| io::Error::from(io::ErrorKind::InvalidInput))
}

/// A path as a string that keeps every byte: the path itself when it is UTF-8,
/// else a NUL (which no path holds) and the bytes in hex.
pub fn key(p: &Path) -> String {
    match p.to_str() {
        Some(s) => s.to_owned(),
        None => {
            let mut s = String::from("\0");
            for b in p.as_os_str().as_bytes() {
                s.push_str(&format!("{b:02x}"));
            }
            s
        }
    }
}

pub fn unkey(s: &str) -> PathBuf {
    match s.strip_prefix('\0') {
        None => PathBuf::from(s),
        Some(hex) => {
            let bytes = (0..hex.len() / 2)
                .filter_map(|i| u8::from_str_radix(hex.get(i * 2..i * 2 + 2)?, 16).ok())
                .collect();
            PathBuf::from(OsString::from_vec(bytes))
        }
    }
}

/// A relative path that stays where it is put: no `..`, no root.
pub fn is_plain_relative(p: &Path) -> bool {
    !p.as_os_str().is_empty() && p.components().all(|c| matches!(c, Component::Normal(_)))
}

pub fn is_within(p: &Path, dir: &Path) -> bool {
    p.starts_with(dir)
}

/// The real path of what exists of `p`, with the rest appended.
pub fn resolve(p: &Path) -> PathBuf {
    let mut rest: Vec<&OsStr> = Vec::new();
    let mut at = p;
    loop {
        if let Ok(mut c) = fs::canonicalize(at) {
            for n in rest.iter().rev() {
                c.push(n);
            }
            return c;
        }
        match (at.parent(), at.file_name()) {
            (Some(parent), Some(name)) => {
                rest.push(name);
                at = parent;
            }
            _ => return p.to_path_buf(),
        }
    }
}

/// (device, inode) of a directory and every directory above it.
pub fn chain(p: &Path) -> Vec<(u64, u64)> {
    resolve(p).ancestors().filter_map(|a| fs::metadata(a).ok().map(|m| (m.dev(), m.ino()))).collect()
}

/// Whether `inner` is `outer` or below it, however it is reached (symlinks and
/// bind mounts included).
pub fn really_within(inner: &Path, outer: &Path) -> bool {
    if resolve(inner).starts_with(resolve(outer)) {
        return true;
    }
    match fs::metadata(outer) {
        Ok(m) => chain(inner).contains(&(m.dev(), m.ino())),
        Err(_) => false,
    }
}

/// Bytes free to this user where `p` is (or would be).
pub fn free_space(p: &Path) -> Option<u64> {
    let mut at = p;
    while !at.exists() {
        at = at.parent()?;
    }
    let c = cstr(at).ok()?;
    let mut s: libc::statvfs = unsafe { std::mem::zeroed() };
    // SAFETY: c is a NUL-terminated path and s is a statvfs to fill.
    if unsafe { libc::statvfs(c.as_ptr(), &mut s) } != 0 {
        return None;
    }
    Some(s.f_bavail as u64 * s.f_frsize as u64)
}

#[derive(Clone, Debug, Default)]
pub struct Mount {
    pub point: PathBuf,
    pub fstype: String,
    pub options: String,
}

/// The mount `p` is on, from mountinfo.
pub fn mount_of(proc_root: &Path, p: &Path) -> Mount {
    let text = fs::read_to_string(proc_root.join("self/mountinfo")).unwrap_or_default();
    let p = resolve(p);
    let mut best = Mount::default();
    for line in text.lines() {
        let Some((left, right)) = line.split_once(" - ") else { continue };
        let l: Vec<&str> = left.split(' ').collect();
        if l.len() < 6 {
            continue;
        }
        let point = PathBuf::from(l[4].replace("\\040", " ").replace("\\011", "\t").replace("\\134", "\\"));
        if p.starts_with(&point) && point.as_os_str().len() >= best.point.as_os_str().len() {
            best = Mount { point, fstype: right.split(' ').next().unwrap_or("").into(), options: l[5].into() };
        }
    }
    best
}

/// Opens a file below `root` for reading, refusing a symlink anywhere on the
/// way, and without moving its access time where the system lets us.
pub fn open_beneath(root: &Path, rel: &Path) -> io::Result<File> {
    if !is_plain_relative(rel) {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "not a path inside the folder"));
    }
    let dir = fs::OpenOptions::new().read(true).custom_flags(libc::O_PATH | libc::O_DIRECTORY).open(root)?;
    let c = cstr(rel)?;
    for noatime in [libc::O_NOATIME, 0] {
        let mut how: libc::open_how = unsafe { std::mem::zeroed() };
        how.flags = (libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC | noatime) as u64;
        how.resolve = libc::RESOLVE_BENEATH | libc::RESOLVE_NO_SYMLINKS;
        // SAFETY: the arguments are what openat2 takes; a new descriptor is ours.
        let fd = unsafe {
            libc::syscall(libc::SYS_openat2, dir.as_raw_fd(), c.as_ptr(), &how, std::mem::size_of::<libc::open_how>())
        };
        if fd >= 0 {
            // SAFETY: fd was just opened and is owned by nothing else.
            return Ok(unsafe { File::from_raw_fd(fd as i32) });
        }
        let e = io::Error::last_os_error();
        if e.raw_os_error() != Some(libc::EPERM) {
            return Err(e);
        }
    }
    Err(io::Error::last_os_error())
}

/// Makes every directory of `rel` below `root`, refusing to go through a
/// symlink or a file (returns the offending path).
pub fn make_dirs_beneath(root: &Path, rel: &Path) -> Result<PathBuf, (PathBuf, io::Error)> {
    let mut at = root.to_path_buf();
    for c in rel.components() {
        let Component::Normal(n) = c else {
            return Err((at, io::Error::new(io::ErrorKind::InvalidInput, "not a plain path")));
        };
        at.push(n);
        match fs::symlink_metadata(&at) {
            Ok(m) if m.is_dir() => {}
            Ok(_) => return Err((at, io::Error::from(io::ErrorKind::AlreadyExists))),
            Err(e) if e.kind() == io::ErrorKind::NotFound => match fs::create_dir(&at) {
                Ok(()) => {}
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists && fs::symlink_metadata(&at).is_ok_and(|m| m.is_dir()) => {}
                Err(e) => return Err((at, e)),
            },
            Err(e) => return Err((at, e)),
        }
    }
    Ok(at)
}

/// Writes a file in one step: a temporary file beside it, synced, renamed over.
pub fn write_atomic(path: &Path, data: &[u8]) -> io::Result<()> {
    let mut name = path.file_name().unwrap_or_default().to_os_string();
    name.push(".tmp");
    let tmp = path.with_file_name(name);
    let _ = fs::remove_file(&tmp);
    let mut f = fs::OpenOptions::new().write(true).create_new(true).open(&tmp)?;
    io::Write::write_all(&mut f, data)?;
    f.sync_all()?;
    fs::rename(&tmp, path)
}

/// Everything below `dir` (not `dir` itself): symlinks are reported, never
/// followed. `visit` returns false to stay out of a directory.
pub fn walk(dir: &Path, visit: &mut dyn FnMut(&Path, &fs::Metadata) -> bool) -> Vec<String> {
    let mut errors = Vec::new();
    let mut stack = vec![dir.to_path_buf()];
    while let Some(d) = stack.pop() {
        let entries = match fs::read_dir(&d) {
            Ok(e) => e,
            Err(e) => {
                errors.push(format!("{}: {e}", d.display()));
                continue;
            }
        };
        for entry in entries {
            let p = match entry {
                Ok(e) => e.path(),
                Err(e) => {
                    errors.push(format!("{}: {e}", d.display()));
                    continue;
                }
            };
            let m = match fs::symlink_metadata(&p) {
                Ok(m) => m,
                Err(e) => {
                    errors.push(format!("{}: {e}", p.display()));
                    continue;
                }
            };
            if visit(&p, &m) && m.is_dir() {
                stack.push(p);
            }
        }
    }
    errors
}

/// Total length of the files below `dir`.
pub fn tree_size(dir: &Path) -> u64 {
    let mut n = 0;
    walk(dir, &mut |_, m| {
        if m.is_file() {
            n += m.len().min(m.blocks() * 512 + 4096);
        }
        true
    });
    n
}

pub fn lossy(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

/// Runs `f` on a thread of its own and gives up on it after `limit`: asking a
/// dead network share anything can take for ever.
pub fn within_time<T: Send + 'static>(limit: std::time::Duration, f: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let _ = tx.send(f());
    });
    rx.recv_timeout(limit).ok()
}

/// The places removable and network drives are mounted under.
pub fn removable(p: &Path) -> bool {
    ["/run/media", "/media", "/mnt"].iter().any(|r| p.starts_with(r))
}
