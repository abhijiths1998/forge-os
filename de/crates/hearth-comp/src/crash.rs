//! After two crashes within a minute of login, the next start has the
//! effects off (the usual suspect on a sick GPU) and offers them back. A
//! clean log out, or a minute of running, forgets the count. forge.toml is
//! not touched: the override is a file in the runtime directory, and
//! removing it (the notification's button) takes it back.

use std::{
    io::Read,
    os::{
        fd::AsRawFd,
        unix::net::UnixStream,
    },
    path::{Path, PathBuf},
    sync::atomic::{AtomicI32, Ordering},
    time::Duration,
};

use smithay::reexports::calloop::{
    Interest, Mode, PostAction,
    generic::Generic,
    timer::{TimeoutAction, Timer},
};

use crate::state::Forge;

const STABLE_AFTER: Duration = Duration::from_secs(60);
/// Crashes in a row that turn the effects off.
const TOO_MANY: u32 = 2;
/// The shell and the notification service are up by then.
const OFFER_AFTER: Duration = Duration::from_secs(8);

/// What the state file says.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Record {
    crashes: u32,
    /// A compositor started and has neither ended well nor lasted a minute.
    running: bool,
}

impl Record {
    fn parse(text: &str) -> Record {
        let mut words = text.split_whitespace();
        let crashes = words.next().and_then(|w| w.parse().ok()).unwrap_or(0);
        Record { crashes, running: words.next() == Some("running") }
    }

    fn text(self) -> String {
        format!("{} {}\n", self.crashes, if self.running { "running" } else { "ended" })
    }

    /// A start: what to write down, and whether to go without effects.
    fn begin(self) -> (Record, bool) {
        let crashes = if self.running { self.crashes.saturating_add(1) } else { 0 };
        (Record { crashes, running: true }, crashes >= TOO_MANY)
    }
}

fn record_path() -> PathBuf {
    let base = std::env::var_os("XDG_STATE_HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/state"));
    base.join("forge/comp-starts")
}

fn flag_path() -> PathBuf {
    let base = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    base.join("forge-safe-effects")
}

fn write(path: &Path, record: Record) {
    let tmp = path.with_extension("tmp");
    let done = path
        .parent()
        .map_or(Ok(()), std::fs::create_dir_all)
        .and_then(|()| std::fs::write(&tmp, record.text()))
        .and_then(|()| std::fs::rename(&tmp, path));
    if let Err(e) = done {
        tracing::warn!("couldn't note this start in {}: {e}", path.display());
    }
}

/// Only the desktop itself keeps count (a nested test run with
/// FORGE_CRASH_GUARD=1).
fn counting(state: &Forge) -> bool {
    !state.nested || std::env::var_os("FORGE_CRASH_GUARD").is_some()
}

/// Notes this start and decides about effects. Call before anything is drawn.
pub fn start(state: &mut Forge) {
    if !counting(state) {
        return;
    }
    let path = record_path();
    let (record, safe) = Record::parse(&std::fs::read_to_string(&path).unwrap_or_default()).begin();
    write(&path, record);
    let flag = flag_path();
    if safe {
        state.safe_effects = std::fs::write(&flag, "").is_ok();
        tracing::warn!("{} crashes right after login: effects are off", record.crashes);
        state.apply_theme_overrides();
        let _ = state.loop_handle.insert_source(Timer::from_duration(OFFER_AFTER), |_, _, state| {
            offer(state);
            TimeoutAction::Drop
        });
    } else {
        let _ = std::fs::remove_file(&flag);
    }
    let _ = state.loop_handle.insert_source(Timer::from_duration(STABLE_AFTER), move |_, _, _| {
        write(&path, Record::default());
        TimeoutAction::Drop
    });
}

/// The session ended as it should.
pub fn ended(state: &Forge) {
    if counting(state) {
        write(&record_path(), Record::default());
    }
}

/// A notification with a button that takes the override away again.
fn offer(state: &Forge) {
    let flag = crate::apps::shell_quote(&flag_path().to_string_lossy());
    state.spawn_child(&format!(
        "[ \"$(notify-send -a Hearth -u critical -i dialog-warning -A on='Turn effects on' 'Effects are off for now' \
         'Hearth stopped twice just after login, so blur and animations are off. Your settings are unchanged.')\" = on ] \
         && rm -f {flag} && hearthctl reload"
    ));
}

/// Whether the override is still wanted (the button removes the file).
pub fn still_safe() -> bool {
    flag_path().exists()
}

static SIGNAL_PIPE: AtomicI32 = AtomicI32::new(-1);

extern "C" fn on_signal(_: libc::c_int) {
    // SAFETY: write is async-signal-safe; a full or closed pipe is harmless.
    unsafe { libc::write(SIGNAL_PIPE.load(Ordering::Relaxed), b"q".as_ptr().cast(), 1) };
}

/// Being asked to stop (log out, shutdown) is a clean end, not a crash: the
/// loop quits and tidies up after itself.
pub fn quit_on_signals(state: &Forge) -> std::io::Result<()> {
    let (read, write) = UnixStream::pair()?;
    read.set_nonblocking(true)?;
    write.set_nonblocking(true)?;
    // The write end lives as long as the process.
    SIGNAL_PIPE.store(write.as_raw_fd(), Ordering::Relaxed);
    std::mem::forget(write);
    state
        .loop_handle
        .insert_source(Generic::new(read, Interest::READ, Mode::Level), |_, pipe, state| {
            let mut pipe: &UnixStream = pipe;
            let _ = pipe.read(&mut [0; 16]);
            state.greeter_told_to_stop();
            state.quit();
            Ok(PostAction::Continue)
        })
        .map_err(|e| std::io::Error::other(e.to_string()))?;
    for signal in [libc::SIGTERM, libc::SIGINT, libc::SIGHUP] {
        // SAFETY: a zeroed sigaction with a handler that only calls write.
        // Programs we start get the default back when they exec.
        unsafe {
            let mut action: libc::sigaction = std::mem::zeroed();
            action.sa_sigaction = on_signal as extern "C" fn(libc::c_int) as libc::sighandler_t;
            action.sa_flags = libc::SA_RESTART;
            libc::sigaction(signal, &action, std::ptr::null_mut());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn two_crashes_in_a_row_turn_effects_off() {
        let (first, safe) = Record::parse("").begin();
        assert!(!safe);
        // It died while running: one crash.
        let (second, safe) = first.begin();
        assert_eq!((second.crashes, safe), (1, false));
        let (third, safe) = second.begin();
        assert_eq!((third.crashes, safe), (2, true));
        assert!(third.begin().1, "stays off while it keeps dying");
        // A clean end, or a minute of running, forgets it.
        assert_eq!(Record::default().begin(), (first, false));
    }

    #[test]
    fn the_record_reads_back() {
        for r in [Record::default(), Record { crashes: 3, running: true }] {
            assert_eq!(Record::parse(&r.text()), r);
        }
        assert_eq!(Record::parse("garbage"), Record::default());
    }
}
