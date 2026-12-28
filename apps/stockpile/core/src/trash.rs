//! The freedesktop trash: things are moved there, never copied and erased.
use std::fs;
use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::env::Env;
use crate::fsx;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Trashed {
    pub original: String,
    /// Where it is now, and its .trashinfo.
    pub file: String,
    pub info: String,
}

/// The nearest existing device of a path (the trash may not exist yet).
fn device(p: &Path) -> Option<u64> {
    p.ancestors().find_map(|a| fs::metadata(a).ok()).map(|m| m.dev())
}

fn trash_dir(env: &Env, path: &Path) -> Result<(PathBuf, Option<PathBuf>), String> {
    let dev = fs::symlink_metadata(path).map_err(|e| e.to_string())?.dev();
    let home = env.data_home.join("Trash");
    if device(&home) == Some(dev) {
        return Ok((home, None));
    }
    // Another drive: its own trash, at its top.
    let mut top = path.parent().ok_or("it has no parent")?.to_path_buf();
    while let Some(up) = top.parent() {
        if device(up) != Some(dev) {
            break;
        }
        top = up.to_path_buf();
    }
    Ok((top.join(format!(".Trash-{}", fsx::uid())), Some(top)))
}

fn encode(p: &Path) -> String {
    p.as_os_str()
        .as_bytes()
        .iter()
        .map(|&b| {
            if b.is_ascii_alphanumeric() || b"/-._~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }
        })
        .collect()
}

pub fn put(env: &Env, path: &Path) -> Result<Trashed, String> {
    let path = fsx::resolve(path.parent().ok_or("it has no parent")?).join(path.file_name().ok_or("it has no name")?);
    let (dir, top) = trash_dir(env, &path)?;
    let fail = |e: std::io::Error| format!("the trash at {} cannot be used ({e}); nothing was removed", dir.display());
    for d in [dir.join("files"), dir.join("info")] {
        fs::DirBuilder::new().recursive(true).mode(0o700).create(d).map_err(fail)?;
    }
    if fsx::is_within(&dir, &path) {
        return Err("the trash is inside it".into());
    }
    let name = path.file_name().ok_or("it has no name")?.to_os_string();
    let recorded = match &top {
        Some(t) => path.strip_prefix(t).unwrap_or(&path),
        None => &path,
    };
    let now = fsx::now();
    let date = {
        let t = now as libc::time_t;
        let mut tm: libc::tm = unsafe { std::mem::zeroed() };
        // SAFETY: both pointers are valid.
        unsafe { libc::localtime_r(&t, &mut tm) };
        format!(
            "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}",
            tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec
        )
    };
    for n in 0..10_000u32 {
        let mut candidate = name.clone();
        if n > 0 {
            candidate.push(format!(".{n}"));
        }
        let mut info_name = candidate.clone();
        info_name.push(".trashinfo");
        let info = dir.join("info").join(info_name);
        let file = dir.join("files").join(&candidate);
        if file.symlink_metadata().is_ok() {
            continue;
        }
        let mut f = match fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&info) {
            Ok(f) => f,
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(fail(e)),
        };
        write!(f, "[Trash Info]\nPath={}\nDeletionDate={date}\n", encode(recorded)).map_err(fail)?;
        if let Err(e) = fs::rename(&path, &file) {
            let _ = fs::remove_file(&info);
            return Err(format!("{} could not be moved to the trash ({e}); it is where it was", path.display()));
        }
        return Ok(Trashed { original: fsx::key(&path), file: fsx::key(&file), info: fsx::key(&info) });
    }
    Err("the trash is full of things with that name".into())
}

pub fn restore(t: &Trashed) -> Result<(), String> {
    let original = fsx::unkey(&t.original);
    if original.symlink_metadata().is_ok() {
        return Err(format!("{} exists again; the trashed one stays in the trash", original.display()));
    }
    if let Some(p) = original.parent() {
        fs::create_dir_all(p).map_err(|e| e.to_string())?;
    }
    fs::rename(fsx::unkey(&t.file), &original).map_err(|e| format!("it is no longer in the trash ({e})"))?;
    let _ = fs::remove_file(fsx::unkey(&t.info));
    Ok(())
}
