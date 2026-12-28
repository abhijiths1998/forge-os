//! What this computer can spare right now.

use std::{
    path::Path,
    process::{Command, Stdio},
    time::Duration,
};

pub const MB: u64 = 1024 * 1024;

/// The output of a command given at most `limit`.
pub fn output(program: &str, args: &[&str], limit: Duration) -> Option<String> {
    use std::io::Read;
    let mut child = Command::new(program).args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
    let mut out = child.stdout.take()?;
    let reader = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = out.read_to_string(&mut s);
        s
    });
    let end = std::time::Instant::now() + limit;
    while child.try_wait().ok()?.is_none() {
        if std::time::Instant::now() > end {
            let _ = child.kill();
            let _ = child.wait();
            return None;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    reader.join().ok()
}

/// A game is running under GameMode.
pub fn gamemode() -> bool {
    output("gamemoded", &["-s"], Duration::from_secs(3)).is_some_and(|o| o.contains("is active"))
}

/// The most free memory any graphics card has (None: no card of its own).
pub fn card_free() -> Option<u64> {
    let mut best: Option<u64> = None;
    for e in std::fs::read_dir("/sys/class/drm").into_iter().flatten().flatten() {
        let read = |f: &str| std::fs::read_to_string(e.path().join("device").join(f)).ok()?.trim().parse::<u64>().ok();
        if let (Some(total), Some(used)) = (read("mem_info_vram_total"), read("mem_info_vram_used"))
            && total > 1024 * MB
        {
            best = best.max(Some(total.saturating_sub(used)));
        }
    }
    if Path::new("/proc/driver/nvidia/version").exists() {
        let free = output("nvidia-smi", &["--query-gpu=memory.free", "--format=csv,noheader,nounits"], Duration::from_secs(5));
        best = best.max(free.and_then(|o| o.lines().filter_map(|l| l.trim().parse::<u64>().ok()).max()).map(|m| m * MB));
    }
    best
}

pub fn memory_free() -> u64 {
    std::fs::read_to_string("/proc/meminfo")
        .ok()
        .and_then(|t| t.lines().find_map(|l| l.strip_prefix("MemAvailable:")?.trim().split(' ').next()?.parse::<u64>().ok()))
        .map_or(0, |kb| kb * 1024)
}
