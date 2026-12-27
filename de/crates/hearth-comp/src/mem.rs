//! Where the memory is, for the soak test: with FORGE_MEM_STATS=SECONDS the
//! allocator's own count is logged that often. "In use" growing is a leak;
//! "kept" growing alone is memory freed and not yet given back.

use std::time::Duration;

use smithay::reexports::calloop::{
    EventLoop,
    timer::{TimeoutAction, Timer},
};

use crate::state::Forge;

/// Megabytes in use, and freed but kept by the allocator.
fn heap() -> (f64, f64) {
    // SAFETY: only reads the allocator's counters.
    let m = unsafe { libc::mallinfo2() };
    let mb = |n: usize| n as f64 / (1024.0 * 1024.0);
    (mb(m.uordblks + m.hblkhd), mb(m.fordblks))
}

/// Big blocks come from the system and go back to it when freed. Left to
/// itself glibc raises this threshold to the largest block it has seen (a
/// decoded wallpaper, up to 32 MB) and then keeps such blocks in the arena of
/// whichever thread made them: up to 40 MB a time, more with every picture or
/// screen size that landed in another thread's arena.
pub fn settle_allocator() {
    // SAFETY: a setting of the allocator, made before any other thread.
    unsafe { libc::mallopt(libc::M_MMAP_THRESHOLD, 4 << 20) };
}

pub fn start(event_loop: &EventLoop<'static, Forge>) -> Result<(), Box<dyn std::error::Error>> {
    let Some(every) = std::env::var("FORGE_MEM_STATS").ok().and_then(|s| s.parse().ok()).filter(|s| *s > 0) else { return Ok(()) };
    let every = Duration::from_secs(every);
    event_loop.handle().insert_source(Timer::from_duration(every), move |_, _, _| {
        let (used, kept) = heap();
        tracing::info!("memory: {used:.1} MB in use, {kept:.1} MB kept");
        TimeoutAction::ToDuration(every)
    })?;
    // A leak on purpose, to show that the soak test sees one. Only in the
    // test build with the stand-in password (refused in release builds).
    #[cfg(feature = "fake-auth")]
    if let Some(kb) = std::env::var("FORGE_TEST_LEAK_KB").ok().and_then(|s| s.parse::<usize>().ok()) {
        event_loop.handle().insert_source(Timer::from_duration(Duration::from_secs(1)), move |_, _, _| {
            std::mem::forget(vec![1u8; kb * 1024]);
            TimeoutAction::ToDuration(Duration::from_secs(1))
        })?;
    }
    Ok(())
}
