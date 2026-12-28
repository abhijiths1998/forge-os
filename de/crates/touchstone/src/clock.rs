//! Time, so that tests can move it.

use std::{
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Instant, SystemTime, UNIX_EPOCH},
};

pub trait Clock: Send {
    /// Seconds since 1970, for what is written down.
    fn unix(&self) -> u64;
    /// Milliseconds that only go forward, for time-outs.
    fn mono(&self) -> u64;
}

pub struct SystemClock(Instant);

impl Default for SystemClock {
    fn default() -> Self {
        SystemClock(Instant::now())
    }
}

impl Clock for SystemClock {
    fn unix(&self) -> u64 {
        SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
    }
    fn mono(&self) -> u64 {
        self.0.elapsed().as_millis() as u64
    }
}

/// Moves only when told to.
#[derive(Clone)]
pub struct ManualClock(Arc<AtomicU64>, u64);

impl ManualClock {
    pub fn at(unix: u64) -> Self {
        ManualClock(Arc::new(AtomicU64::new(0)), unix)
    }
    pub fn advance_ms(&self, ms: u64) {
        self.0.fetch_add(ms, Ordering::SeqCst);
    }
}

impl Clock for ManualClock {
    fn unix(&self) -> u64 {
        self.1 + self.mono() / 1000
    }
    fn mono(&self) -> u64 {
        self.0.load(Ordering::SeqCst)
    }
}

/// The next local midnight after `now`: how long "Don't allow" lasts.
pub fn next_midnight(now: u64) -> u64 {
    let t = now as libc::time_t;
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    if unsafe { libc::localtime_r(&t, &mut tm) }.is_null() {
        return now + 86_400;
    }
    (tm.tm_sec, tm.tm_min, tm.tm_hour, tm.tm_isdst) = (0, 0, 0, -1);
    tm.tm_mday += 1;
    let next = unsafe { libc::mktime(&mut tm) };
    if next < 0 || next as u64 <= now { now + 86_400 } else { next as u64 }
}
