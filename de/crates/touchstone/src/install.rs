//! A program Smelter unpacked from a .deb or .rpm: not one file but a folder,
//! `<data>/smelter/apps/<id>/root`, with the package's `usr/` and `opt/`.
//!
//! The folder is opened once, following no link, and that very folder is what
//! is hashed and what is mounted: one put in its place afterwards is not.

use std::{
    ffi::OsStr,
    fs,
    io::{self, Read},
    os::{
        fd::{AsRawFd, FromRawFd, OwnedFd},
        unix::{ffi::OsStrExt, fs::PermissionsExt},
    },
    path::{Component, Path, PathBuf},
    sync::Arc,
};

use sha2::{Digest, Sha256};

use crate::{
    Paths, clean, launcher,
    types::{AppId, element},
};

/// Files a tree may have. A real package has far fewer.
const ENTRIES: usize = 200_000;

#[derive(Debug, Clone)]
pub struct Install {
    /// The install's `root`, held open.
    pub root: Arc<OwnedFd>,
    /// Where that is, and so where it is in the box.
    pub dir: PathBuf,
    /// The program as the box starts it.
    pub inside: PathBuf,
}

impl Install {
    /// The held folder, as bubblewrap and we can read it.
    pub fn held(&self) -> PathBuf {
        PathBuf::from(format!("/proc/self/fd/{}", self.root.as_raw_fd()))
    }
}

/// Smelter's folder for `name`, if no box could ever be given it to write.
fn smelters(paths: &Paths, name: &str) -> io::Result<PathBuf> {
    let real = fs::canonicalize(paths.data.join("smelter").join(name))?;
    let data = fs::canonicalize(&paths.data)?;
    let boxes = |p: &Path| real.starts_with(p) || p.starts_with(&real);
    let ours = [data.join("touchstone"), paths.runtime.clone()];
    if ours.iter().any(|p| boxes(p)) || launcher::may_hand_out(paths, &real) {
        return Err(io::Error::other("Smelter's folder is where an app could write it"));
    }
    Ok(real)
}

/// `(install id, what follows it)` for a path under Smelter's apps folder, as
/// written or as it really is.
fn under_apps(paths: &Paths, path: &Path) -> Option<(String, PathBuf)> {
    let mut bases = vec![paths.data.join("smelter/apps")];
    bases.extend(fs::canonicalize(&bases[0]));
    let rest = bases.iter().find_map(|b| path.strip_prefix(b).ok())?;
    let mut parts = rest.components();
    let Component::Normal(id) = parts.next()? else { return None };
    Some((id.to_str()?.to_string(), parts.as_path().to_path_buf()))
}

/// The name Smelter gave the install the program at `path` belongs to. The
/// file is Smelter's own, outside every box.
pub fn display_name(paths: &Paths, path: &Path) -> Option<String> {
    let (id, _) = under_apps(paths, path)?;
    let file = smelters(paths, "manifests").ok()?.join(format!("{id}.json"));
    let mut text = Vec::new();
    open_at(None, &file, libc::O_RDONLY | libc::O_NONBLOCK).ok()?.take(1 << 20).read_to_end(&mut text).ok()?;
    let value: serde_json::Value = serde_json::from_slice(&text).ok()?;
    let name = clean::clean(value["name"].as_str()?, clean::NAME);
    (!name.is_empty()).then_some(name)
}

fn open_at(dir: Option<&fs::File>, path: &Path, flags: i32) -> io::Result<fs::File> {
    let name = std::ffi::CString::new(path.as_os_str().as_bytes())?;
    let at = dir.map_or(libc::AT_FDCWD, |d| d.as_raw_fd());
    // SAFETY: a valid C string; the new descriptor is ours.
    let fd = unsafe { libc::openat(at, name.as_ptr(), flags | libc::O_NOFOLLOW | libc::O_CLOEXEC) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(unsafe { fs::File::from(OwnedFd::from_raw_fd(fd)) })
}

/// Whether `target` is in an unpacked install, and if so which. A path that
/// says it is and can't be trusted is an error, never a lesser box.
pub fn find(paths: &Paths, target: &Path) -> io::Result<Option<(AppId, Install, PathBuf)>> {
    let real = fs::canonicalize(target)?;
    let in_root = |p: &Path| under_apps(paths, p).filter(|(_, rest)| rest.starts_with("root"));
    let (said, found) = (in_root(target), in_root(&real));
    let Some((id, _)) = said.as_ref().or(found.as_ref()) else { return Ok(None) };
    let refused = || io::Error::other("this program is not inside its install's own folder");
    // Both ways of looking at it must agree on the install.
    if said.as_ref().is_some_and(|s| found.as_ref().is_none_or(|f| f.0 != s.0)) {
        return Err(refused());
    }
    let apps = smelters(paths, "apps")?;
    let flags = libc::O_PATH | libc::O_DIRECTORY;
    let root = open_at(None, &apps, flags)
        .and_then(|a| open_at(Some(&a), Path::new(id), flags))
        .and_then(|a| open_at(Some(&a), Path::new("root"), flags))
        .map_err(|_| refused())?;
    let dir = apps.join(id).join("root");
    let program = real.strip_prefix(&dir).map_err(|_| refused())?.to_path_buf();
    let root = Arc::new(OwnedFd::from(root));
    let mut install = Install { root, inside: dir.join(&program), dir };

    let held = install.held();
    let meta = fs::symlink_metadata(held.join(&program))?;
    if !meta.is_file() || meta.permissions().mode() & 0o111 == 0 {
        return Err(io::Error::other("not a program that can be run"));
    }
    // Where the package meant it to be, when that place is free.
    let meant = Path::new("/").join(&program);
    if program.starts_with("opt") || (program.starts_with("usr") && !meant.exists()) {
        install.inside = meant;
    }
    let mut hash = Sha256::new();
    for part in [install.dir.as_path(), &program] {
        hash.update(part.as_os_str().as_bytes());
        hash.update([0]);
    }
    hash_tree(&held, &mut hash)?;
    let digest: String = hash.finalize().iter().take(8).map(|b| format!("{b:02x}")).collect();
    let app = AppId::new(&format!("unpacked.{}.h{digest}", element(id))).ok_or_else(|| io::Error::other("no id for this install"))?;
    Ok(Some((app, install, program)))
}

/// Every name, kind, run bit, link target and byte under `root`.
fn hash_tree(root: &Path, hash: &mut Sha256) -> io::Result<()> {
    let mut todo = vec![PathBuf::new()];
    let mut seen = 0;
    while let Some(dir) = todo.pop() {
        let mut names: Vec<_> = fs::read_dir(root.join(&dir))?.map(|e| e.map(|e| e.file_name())).collect::<io::Result<_>>()?;
        names.sort();
        for name in names {
            seen += 1;
            if seen > ENTRIES {
                return Err(io::Error::other("too many files in this install"));
            }
            let rel = dir.join(&name);
            let path = root.join(&rel);
            let meta = fs::symlink_metadata(&path)?;
            let mut field = |bytes: &[u8]| {
                hash.update((bytes.len() as u64).to_le_bytes());
                hash.update(bytes);
            };
            field(rel.as_os_str().as_bytes());
            if meta.is_dir() {
                field(b"d");
                todo.push(rel);
            } else if meta.is_symlink() {
                field(b"l");
                field(AsRef::<OsStr>::as_ref(&fs::read_link(&path)?).as_bytes());
            } else if meta.is_file() {
                field(if meta.permissions().mode() & 0o111 == 0 { b"f" } else { b"x" });
                hash.update(meta.len().to_le_bytes());
                let file = open_at(None, &path, libc::O_RDONLY | libc::O_NONBLOCK)?;
                if io::copy(&mut file.take(meta.len()), hash)? != meta.len() {
                    return Err(io::Error::other("the install changed while it was read"));
                }
            } else {
                return Err(io::Error::other("this install holds something that is not a file"));
            }
        }
    }
    Ok(())
}
