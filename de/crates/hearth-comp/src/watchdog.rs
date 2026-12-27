//! If the event loop stops turning (a GPU call that never returns), abort so
//! the login screen comes back instead of a frozen screen. A machine out of
//! memory stalls the loop too, for a while: that gets longer to recover.

use std::{
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use smithay::reexports::calloop::{
    EventLoop,
    timer::{TimeoutAction, Timer},
};

use crate::state::Forge;

/// The loop's heartbeat: cheap, and well inside the limit.
const BEAT: Duration = Duration::from_secs(5);
const CHECK: Duration = Duration::from_secs(3);
const LIMIT: Duration = Duration::from_secs(12);
/// The limit while memory is short. A stall of 18 s from another program
/// filling memory was recoverable; a real hang still ends here.
const PRESSED_LIMIT: Duration = Duration::from_secs(60);

/// How long the loop has been silent, as the watchdog saw it.
#[derive(Debug, Default)]
struct Stall {
    silent: Duration,
    pressed: bool,
}

impl Stall {
    /// One look, `since_last` after the one before; true: give up.
    /// Time the watchdog itself wasn't running (the machine asleep, or too
    /// starved to schedule anything) isn't held against the loop.
    fn look(&mut self, beat: bool, since_last: Duration, pressure: bool) -> bool {
        if beat {
            *self = Stall::default();
            return false;
        }
        self.silent += since_last.min(CHECK + Duration::from_secs(1));
        self.pressed |= pressure;
        self.silent > if self.pressed { PRESSED_LIMIT } else { LIMIT }
    }
}

/// /proc/pressure/memory: tasks were waiting for memory a good part of the
/// last ten seconds.
fn short_of_memory(psi: &str) -> bool {
    let avg10 = |kind: &str| {
        psi.lines()
            .find_map(|l| l.strip_prefix(kind)?.split_whitespace().find_map(|f| f.strip_prefix("avg10="))?.parse::<f32>().ok())
            .unwrap_or(0.0)
    };
    avg10("full") >= 10.0 || avg10("some") >= 30.0
}

pub fn start(event_loop: &EventLoop<'static, Forge>) -> Result<(), Box<dyn std::error::Error>> {
    if std::env::var_os("FORGE_NO_WATCHDOG").is_some() {
        return Ok(());
    }
    let beats = Arc::new(AtomicU64::new(0));
    let loop_beats = beats.clone();
    event_loop.handle().insert_source(Timer::from_duration(BEAT), move |_, _, _| {
        loop_beats.fetch_add(1, Ordering::Relaxed);
        TimeoutAction::ToDuration(BEAT)
    })?;
    std::thread::Builder::new().name("watchdog".into()).spawn(move || {
        let mut stall = Stall::default();
        let mut seen = 0;
        let mut then = Instant::now();
        loop {
            std::thread::sleep(CHECK);
            let (now, count) = (Instant::now(), beats.load(Ordering::Relaxed));
            let pressure = std::fs::read_to_string("/proc/pressure/memory").is_ok_and(|s| short_of_memory(&s));
            if stall.look(count != seen, now - then, pressure) {
                eprintln!("hearth-comp: event loop stuck for {}s, giving up", stall.silent.as_secs());
                std::process::abort();
            }
            (seen, then) = (count, now);
        }
    })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Looks without a beat until it gives up; how long that took.
    fn gives_up_after(pressure: bool, gap: Duration) -> Duration {
        let mut s = Stall::default();
        let mut looks = 1;
        while !s.look(false, gap, pressure) {
            looks += 1;
            assert!(looks < 100);
        }
        CHECK * looks
    }

    #[test]
    fn a_hang_ends_it_and_memory_pressure_only_delays_that() {
        assert_eq!(gives_up_after(false, CHECK), Duration::from_secs(15));
        assert_eq!(gives_up_after(true, CHECK), Duration::from_secs(63));
    }

    #[test]
    fn a_beat_starts_again_and_a_sleep_does_not_count() {
        let mut s = Stall::default();
        for _ in 0..4 {
            assert!(!s.look(false, CHECK, false));
        }
        assert!(!s.look(true, CHECK, false));
        // An hour asleep between two looks is one look.
        assert!(!s.look(false, Duration::from_secs(3600), false));
        assert_eq!(s.silent, Duration::from_secs(4));
    }

    #[test]
    fn pressure_is_read_from_psi() {
        let psi = |some: f32, full: f32| format!("some avg10={some:.2} avg60=0.00 total=1\nfull avg10={full:.2} avg60=0.00 total=1\n");
        assert!(!short_of_memory(&psi(2.0, 1.0)));
        assert!(short_of_memory(&psi(40.0, 1.0)));
        assert!(short_of_memory(&psi(12.0, 11.0)));
        assert!(!short_of_memory(""));
    }
}
