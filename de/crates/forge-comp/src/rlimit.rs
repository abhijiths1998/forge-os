//! The open-file limit. Every client buffer (dmabuf, shm pool, sync file)
//! is a file descriptor the compositor holds, and the default soft limit of
//! 1024 is low for that: past it the kernel drops the fds that come with a
//! client's message, libwayland reports "file descriptor expected" and the
//! client is cut off (the panel was, on 30 Nov 2026). So forge-comp raises
//! its own soft limit to the hard one, as sway and Hyprland do, and puts the
//! old one back for the programs it starts (select()-based code breaks with
//! fds above 1024).

use std::os::unix::process::CommandExt;
use std::process::Command;
use std::sync::OnceLock;

static ORIGINAL: OnceLock<libc::rlimit> = OnceLock::new();

fn get() -> Option<libc::rlimit> {
    let mut r = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
    // SAFETY: getrlimit only writes the struct we pass.
    (unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut r) } == 0).then_some(r)
}

/// Raises the soft open-file limit to the hard limit. Call once, early.
pub fn raise() {
    let Some(orig) = get() else {
        tracing::warn!("couldn't read the open-file limit");
        return;
    };
    let _ = ORIGINAL.set(orig);
    if orig.rlim_cur >= orig.rlim_max {
        return;
    }
    let raised = libc::rlimit { rlim_cur: orig.rlim_max, rlim_max: orig.rlim_max };
    // SAFETY: setrlimit reads the struct we pass.
    if unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &raised) } == 0 {
        tracing::info!("open-file limit {} -> {}", orig.rlim_cur, orig.rlim_max);
    } else {
        tracing::warn!("couldn't raise the open-file limit from {}", orig.rlim_cur);
    }
}

/// Gives a child the limit forge-comp started with.
pub fn restore_for(cmd: &mut Command) {
    let Some(orig) = ORIGINAL.get().copied() else { return };
    // SAFETY: setrlimit is async-signal-safe, so it may run between fork and
    // exec; it touches nothing but the child's own limit.
    unsafe {
        cmd.pre_exec(move || {
            libc::setrlimit(libc::RLIMIT_NOFILE, &orig);
            Ok(())
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn raise_then_children_get_the_original() {
        let before = get().unwrap();
        raise();
        let after = get().unwrap();
        assert_eq!(after.rlim_cur, before.rlim_max);
        let mut cmd = Command::new("/bin/sh");
        cmd.arg("-c").arg("ulimit -Sn");
        restore_for(&mut cmd);
        let out = String::from_utf8(cmd.output().unwrap().stdout).unwrap();
        let want = if before.rlim_cur == libc::RLIM_INFINITY { "unlimited".to_string() } else { before.rlim_cur.to_string() };
        assert_eq!(out.trim(), want);
    }
}
