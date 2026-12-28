//! If the event loop stops turning (a GPU call that never returns), abort so
//! the login screen comes back instead of a frozen screen. Aborting takes the
//! whole session with it, and a busy machine stalls a sound loop too: time the
//! loop spent waiting for a CPU isn't counted, and while CPU, disk or memory is
//! short it gets longer to recover.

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
/// The limit while the machine is short of something. A stall of 18 s from
/// another program filling memory was recoverable; a real hang still ends here.
const PRESSED_LIMIT: Duration = Duration::from_secs(60);
/// A loop silent this long is given up, however starved: nobody is waiting out
/// a screen frozen for longer.
const BOUND: Duration = Duration::from_secs(300);

/// How long the loop has been silent, as the watchdog saw it.
#[derive(Debug, Default)]
struct Stall {
    silent: Duration,
    /// Of that, what it could have used: not spent waiting for a CPU.
    own: Duration,
    pressed: bool,
}

impl Stall {
    /// One look, `since_last` after the one before, in which the loop's thread
    /// waited `queued` for a CPU; true: give up. Time the watchdog itself
    /// wasn't running (the machine asleep, or too starved to schedule
    /// anything) isn't held against the loop.
    fn look(&mut self, beat: bool, since_last: Duration, queued: Duration, pressure: bool) -> bool {
        if beat {
            *self = Stall::default();
            return false;
        }
        let step = since_last.min(CHECK + Duration::from_secs(1));
        self.silent += step;
        self.own += step.saturating_sub(queued);
        self.pressed |= pressure;
        self.own > if self.pressed { PRESSED_LIMIT } else { LIMIT } || self.silent > BOUND
    }
}

/// /proc/pressure/{cpu,io,memory}: tasks were waiting for it a good part of the
/// last ten seconds.
fn short_of(psi: &str) -> bool {
    let avg10 = |kind: &str| {
        psi.lines()
            .find_map(|l| l.strip_prefix(kind)?.split_whitespace().find_map(|f| f.strip_prefix("avg10="))?.parse::<f32>().ok())
            .unwrap_or(0.0)
    };
    avg10("full") >= 10.0 || avg10("some") >= 30.0
}

fn pressed() -> bool {
    ["cpu", "io", "memory"].iter().any(|what| std::fs::read_to_string(format!("/proc/pressure/{what}")).is_ok_and(|s| short_of(&s)))
}

/// A thread's time runnable but not running so far, from its `schedstat`.
fn queued(schedstat: &str) -> Duration {
    Duration::from_nanos(schedstat.split_whitespace().nth(1).and_then(|n| n.parse().ok()).unwrap_or(0))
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
    // This thread runs the loop.
    let schedstat = std::fs::read_link("/proc/thread-self").map(|own| std::path::Path::new("/proc").join(own).join("schedstat")).ok();
    let read = move || schedstat.as_ref().and_then(|p| std::fs::read_to_string(p).ok()).map_or(Duration::ZERO, |s| queued(&s));
    std::thread::Builder::new().name("watchdog".into()).spawn(move || {
        let mut stall = Stall::default();
        let mut seen = 0;
        let mut then = Instant::now();
        let mut waited = read();
        loop {
            std::thread::sleep(CHECK);
            let (now, count) = (Instant::now(), beats.load(Ordering::Relaxed));
            let total = read();
            if stall.look(count != seen, now - then, total.saturating_sub(waited), pressed()) {
                eprintln!("hearth-comp: event loop stuck for {}s ({}s of them its own), giving up", stall.silent.as_secs(), stall.own.as_secs());
                std::process::abort();
            }
            (seen, then, waited) = (count, now, total);
        }
    })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Looks without a beat until it gives up; how long that took.
    fn gives_up_after(pressure: bool, queued: Duration, s: &mut Stall) -> Duration {
        let mut looks = 1;
        while !s.look(false, CHECK, queued, pressure) {
            looks += 1;
            assert!(looks < 1000);
        }
        CHECK * looks
    }

    const NONE: Duration = Duration::ZERO;

    #[test]
    fn a_hang_on_an_idle_machine_ends_soon_and_pressure_only_delays_that() {
        assert_eq!(gives_up_after(false, NONE, &mut Stall::default()), Duration::from_secs(15));
        assert_eq!(gives_up_after(true, NONE, &mut Stall::default()), Duration::from_secs(63));
    }

    #[test]
    fn a_starved_loop_is_not_taken_for_a_hung_one() {
        let mut s = Stall::default();
        // Two minutes in which it got a tenth of a CPU.
        for _ in 0..40 {
            assert!(!s.look(false, CHECK, CHECK * 9 / 10, true));
        }
        assert!(!s.look(true, CHECK, NONE, true));
        // Spinning while others compete is its own time, and ends.
        assert_eq!(gives_up_after(true, CHECK / 2, &mut Stall::default()), Duration::from_secs(123));
        // Never getting a CPU at all ends too.
        assert_eq!(gives_up_after(true, CHECK, &mut Stall::default()), BOUND + CHECK);
    }

    #[test]
    fn starved_and_then_hung_still_ends() {
        let mut s = Stall::default();
        for _ in 0..30 {
            assert!(!s.look(false, CHECK, CHECK, true));
        }
        // The load goes, the loop stays silent: the pressed limit, from here.
        assert_eq!(gives_up_after(false, NONE, &mut s), Duration::from_secs(63));
    }

    #[test]
    fn a_beat_starts_again_and_a_sleep_does_not_count() {
        let mut s = Stall::default();
        for _ in 0..4 {
            assert!(!s.look(false, CHECK, NONE, false));
        }
        assert!(!s.look(true, CHECK, NONE, false));
        // An hour asleep between two looks is one look.
        assert!(!s.look(false, Duration::from_secs(3600), NONE, false));
        assert_eq!(s.silent, Duration::from_secs(4));
    }

    #[test]
    fn pressure_and_waiting_are_read_from_proc() {
        let psi = |some: f32, full: f32| format!("some avg10={some:.2} avg60=0.00 total=1\nfull avg10={full:.2} avg60=0.00 total=1\n");
        assert!(!short_of(&psi(2.0, 1.0)));
        assert!(short_of(&psi(40.0, 0.0)));
        assert!(short_of(&psi(12.0, 11.0)));
        assert!(!short_of(""));
        assert_eq!(queued("7000 2500000000 3\n"), Duration::from_millis(2500));
        assert_eq!(queued(""), NONE);
    }
}
