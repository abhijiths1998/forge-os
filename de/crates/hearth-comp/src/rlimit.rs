//! The open-file limit. Every client buffer (dmabuf, shm pool, sync file)
//! is a file descriptor the compositor holds, and the default soft limit of
//! 1024 is low for that: past it the kernel drops the fds that come with a
//! client's message, libwayland reports "file descriptor expected" and the
//! client is cut off (the panel was, on 30 Nov 2026). So hearth-comp raises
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

/// What the programs we start are marked with for the kernel's out-of-memory
/// killer, as systemd marks ForgeDE's own services. The compositor stays at
/// its session's 0 (going below needs privilege), so an app goes first.
const CHILD_OOM_SCORE: &[u8] = b"200";

/// Gives a child the limit hearth-comp started with, and makes it a likelier
/// victim than the compositor when memory runs out.
pub fn restore_for(cmd: &mut Command) {
    let orig = ORIGINAL.get().copied();
    // SAFETY: setrlimit, open, write and close are async-signal-safe, so they
    // may run between fork and exec; they touch nothing but the child.
    unsafe {
        cmd.pre_exec(move || {
            if let Some(orig) = &orig {
                libc::setrlimit(libc::RLIMIT_NOFILE, orig);
            }
            raise_oom_score();
            Ok(())
        });
    }
}

/// Raises this process's score to the children's (never lowers it). Only
/// async-signal-safe calls: it runs between fork and exec.
fn raise_oom_score() {
    // SAFETY: plain libc calls on a static path and stack buffers.
    unsafe {
        let fd = libc::open(c"/proc/self/oom_score_adj".as_ptr(), libc::O_RDWR | libc::O_CLOEXEC);
        if fd < 0 {
            return;
        }
        let mut now = [0u8; 8];
        let n = libc::read(fd, now.as_mut_ptr().cast(), now.len());
        let mut score = 0i32;
        let mut negative = false;
        for &b in &now[..n.max(0) as usize] {
            match b {
                b'-' => negative = true,
                b'0'..=b'9' => score = score * 10 + i32::from(b - b'0'),
                _ => break,
            }
        }
        if negative || score < 200 {
            libc::write(fd, CHILD_OOM_SCORE.as_ptr().cast(), CHILD_OOM_SCORE.len());
        }
        libc::close(fd);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn children_are_marked_to_go_first() {
        let mut cmd = Command::new("/bin/cat");
        cmd.arg("/proc/self/oom_score_adj");
        restore_for(&mut cmd);
        let out = String::from_utf8(cmd.output().unwrap().stdout).unwrap();
        assert!(out.trim().parse::<i32>().unwrap() >= 200, "{out}");
    }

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
