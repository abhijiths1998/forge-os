//! What the NTFS partitions allow (safety rule 5). Reading only: nothing is
//! mounted and `ntfsresize` is only asked, with --info and --no-action. Needs
//! root, so `crucible-run inspect` gathers it.

use serde::{Deserialize, Serialize};

use crate::disk::{Disk, Part};
use crate::runner::{Cmd, Runner};
use crate::{MIB, MIN_BESIDE, WINDOWS_HEADROOM};

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum Shrink {
    /// Passed the test shrink: Windows may be made as small as `keep` bytes.
    Possible { keep: u64 },
    Bitlocker,
    Hibernated,
    /// Fast startup or an unclean shutdown left the file system marked.
    Dirty,
    NoRoom,
    Failed { why: String },
}

impl Shrink {
    /// What is wrong and what to do about it.
    pub fn words(&self) -> Option<String> {
        Some(match self {
            Shrink::Possible { .. } => return None,
            Shrink::Bitlocker => "BitLocker is on, so Windows can't be made smaller. In Windows, open “Manage BitLocker”, turn it off and wait until it has finished decrypting. Then start this setup again.".into(),
            Shrink::Hibernated => "Windows is hibernated. Start Windows, then shut it down completely: hold Shift while you choose Shut down.".into(),
            Shrink::Dirty => "Windows didn't close its disk properly, usually because fast startup is on. Start Windows, turn fast startup off (Control Panel, Power options), then shut down. If it asks to check the disk, let it.".into(),
            Shrink::NoRoom => format!("Windows doesn't have {} of free space to give. Delete or move files in Windows first.", crate::size_text(MIN_BESIDE)),
            Shrink::Failed { why } => format!("The test of shrinking Windows failed, so it isn't offered. In Windows, run “chkdsk /f” and shut down completely. ({why})"),
        })
    }
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Ntfs {
    pub part: String,
    pub windows: bool,
    pub shrink: Shrink,
}

fn align_up(x: u64) -> u64 {
    x.div_ceil(MIB) * MIB
}

fn last_line(s: &str) -> String {
    crate::clean(s.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("no message"), 200)
}

/// "You might resize at 123456 bytes or 124 MB".
pub fn parse_minimum(text: &str) -> Option<u64> {
    let rest = text.split("You might resize at ").nth(1)?;
    rest.split_whitespace().next()?.parse().ok()
}

/// The file system's size for a partition of `bytes`: a little under it.
pub fn fs_size(bytes: u64) -> u64 {
    bytes - MIB
}

pub fn test_shrink(run: &mut dyn Runner, part: &str, bytes: u64) -> Result<(), String> {
    let out = run.run(&Cmd::new("ntfsresize", ["--no-action", "--no-progress-bar", "--size", &bytes.to_string(), part]))?;
    if out.ok() { Ok(()) } else { Err(last_line(&format!("{}\n{}", out.text(), out.stderr))) }
}

fn shrink_of(run: &mut dyn Runner, part: &Part) -> Result<Shrink, String> {
    let dev = part.path.as_str();
    // A hibernated (or fast-started) Windows marks the first bytes of this file.
    let head = run.run_head(&Cmd::new("ntfscat", [dev, "hiberfil.sys"]), 4)?;
    if head.stdout.eq_ignore_ascii_case(b"hibr") {
        return Ok(Shrink::Hibernated);
    }
    let info = run.run(&Cmd::new("ntfsinfo", ["-m", dev]))?;
    if info.text().lines().any(|l| l.contains("Volume Flags") && l.contains("DIRTY")) {
        return Ok(Shrink::Dirty);
    }
    let out = run.run(&Cmd::new("ntfsresize", ["--info", "--no-progress-bar", dev]))?;
    let all = format!("{}\n{}", out.text(), out.stderr);
    let low = all.to_lowercase();
    if low.contains("hibernat") {
        return Ok(Shrink::Hibernated);
    }
    if low.contains("scheduled for check") || low.contains("is dirty") || low.contains("unclean") {
        return Ok(Shrink::Dirty);
    }
    let Some(min) = parse_minimum(&all).filter(|_| out.ok()) else {
        return Ok(Shrink::Failed { why: last_line(&all) });
    };
    let keep = align_up(min.saturating_add(min / 20).saturating_add(WINDOWS_HEADROOM));
    if keep.saturating_add(MIN_BESIDE) > part.size {
        return Ok(Shrink::NoRoom);
    }
    Ok(match test_shrink(run, dev, fs_size(keep)) {
        Ok(()) => Shrink::Possible { keep },
        Err(why) => Shrink::Failed { why },
    })
}

/// Looks at every NTFS or BitLocker partition of `disk`.
pub fn inspect(run: &mut dyn Runner, disk: &Disk) -> Result<Vec<Ntfs>, String> {
    let mut found = Vec::new();
    for part in &disk.parts {
        if part.fstype.eq_ignore_ascii_case("bitlocker") {
            found.push(Ntfs { part: part.path.clone(), windows: true, shrink: Shrink::Bitlocker });
        } else if part.fstype == "ntfs" && part.mountpoints.is_empty() {
            let windows = run.run_head(&Cmd::new("ntfsls", ["--path", "Windows/System32", part.path.as_str()]), 64)?.ok();
            let shrink = if windows { shrink_of(run, part)? } else { Shrink::Failed { why: "no Windows on it".into() } };
            found.push(Ntfs { part: part.path.clone(), windows, shrink });
        }
    }
    Ok(found)
}
