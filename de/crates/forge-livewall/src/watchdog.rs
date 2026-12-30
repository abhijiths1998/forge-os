//! Is the GPU keeping up? A few frames are timed to their end (glFinish) when
//! drawing starts, then one now and then. Too slow: first half the size, then
//! give up and leave the still picture.

use std::time::Duration;

/// The median frame may take this long: longer and the whole desktop feels it.
const LIMIT: Duration = Duration::from_millis(40);
/// The first frames paint everything at once and compile what is left to.
const SKIP: u32 = 3;
/// Frames judged together.
const SAMPLES: usize = 8;
/// After the first judgement, one frame in this many is timed.
const EVERY: u32 = 150;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Verdict {
    Fine,
    Smaller,
    GiveUp,
}

#[derive(Default)]
pub struct Watchdog {
    frames: u32,
    times: Vec<Duration>,
    settled: bool,
    smaller: bool,
}

impl Watchdog {
    /// Call once per frame: should this one be timed?
    pub fn wants(&mut self) -> bool {
        self.frames = self.frames.wrapping_add(1);
        self.frames > SKIP && (!self.settled || self.frames % EVERY == 0)
    }

    pub fn frame(&mut self, took: Duration) -> Verdict {
        if self.times.len() == SAMPLES {
            self.times.remove(0);
        }
        self.times.push(took);
        if self.times.len() < SAMPLES {
            return Verdict::Fine;
        }
        self.settled = true;
        let mut sorted = self.times.clone();
        sorted.sort();
        if sorted[SAMPLES / 2] <= LIMIT {
            return Verdict::Fine;
        }
        if self.smaller {
            return Verdict::GiveUp;
        }
        *self = Watchdog { smaller: true, ..Watchdog::default() };
        Verdict::Smaller
    }
}

/// Is an RGBA picture black all over?
pub fn black(px: &[u8]) -> bool {
    !px.is_empty() && px.chunks_exact(4).all(|p| p[0] < 3 && p[1] < 3 && p[2] < 3)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(w: &mut Watchdog, ms: u64, frames: u32) -> Verdict {
        for _ in 0..frames {
            if w.wants() {
                let v = w.frame(Duration::from_millis(ms));
                if v != Verdict::Fine {
                    return v;
                }
            }
        }
        Verdict::Fine
    }

    #[test]
    fn slow_is_made_smaller_then_given_up() {
        let mut w = Watchdog::default();
        assert_eq!(run(&mut w, 90, 100), Verdict::Smaller);
        assert_eq!(run(&mut w, 90, 100), Verdict::GiveUp);
    }

    #[test]
    fn fast_stays_and_a_stray_slow_frame_is_nothing() {
        let mut w = Watchdog::default();
        assert_eq!(run(&mut w, 5, 2000), Verdict::Fine);
        assert_eq!(run(&mut w, 500, 2 * EVERY), Verdict::Fine);
        assert_eq!(run(&mut w, 5, 2000), Verdict::Fine);
        // Slow for good, later on (another program has taken the GPU).
        assert_eq!(run(&mut w, 90, 20 * EVERY), Verdict::Smaller);
    }

    #[test]
    fn black_pictures() {
        assert!(black(&[0, 0, 0, 255, 2, 1, 0, 255]));
        assert!(!black(&[0, 0, 0, 255, 90, 0, 0, 255]));
        assert!(!black(&[]));
    }
}
