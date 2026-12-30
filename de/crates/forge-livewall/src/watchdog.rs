//! Is the GPU keeping up? Every frame is timed to its end (the fence drawing
//! waits on). Too slow: first half the size, then give up and leave the still
//! picture.

use std::time::Duration;

/// A frame may always take this long. A GPU with time to spare runs slowly on
/// purpose, so for a slow shader the limit is most of its frame interval.
const LIMIT: Duration = Duration::from_millis(40);
/// The first frames paint everything at once and compile what is left to.
const SKIP: u32 = 3;
/// Frames judged together, by their median: a few seconds' worth.
const SAMPLES: usize = 60;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Verdict {
    Fine,
    Smaller,
    GiveUp,
}

pub struct Watchdog {
    limit: Duration,
    frames: u32,
    /// Which of the last frames were too slow.
    slow: std::collections::VecDeque<bool>,
    smaller: bool,
}

impl Watchdog {
    pub fn new(interval: Duration) -> Watchdog {
        Watchdog { limit: LIMIT.max(interval * 3 / 4), frames: 0, slow: Default::default(), smaller: false }
    }

    /// Call with how long each frame took.
    pub fn frame(&mut self, took: Duration) -> Verdict {
        self.frames = self.frames.saturating_add(1);
        if self.frames <= SKIP {
            return Verdict::Fine;
        }
        if self.slow.len() == SAMPLES {
            self.slow.pop_front();
        }
        self.slow.push_back(took > self.limit);
        if self.slow.len() < SAMPLES || self.slow.iter().filter(|s| **s).count() <= SAMPLES / 2 {
            return Verdict::Fine;
        }
        if self.smaller {
            return Verdict::GiveUp;
        }
        (self.frames, self.smaller) = (0, true);
        self.slow.clear();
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
            let v = w.frame(Duration::from_millis(ms));
            if v != Verdict::Fine {
                return v;
            }
        }
        Verdict::Fine
    }

    #[test]
    fn slow_is_made_smaller_then_given_up() {
        let mut w = Watchdog::new(Duration::from_millis(33));
        assert_eq!(run(&mut w, 90, 100), Verdict::Smaller);
        assert_eq!(run(&mut w, 90, 100), Verdict::GiveUp);
    }

    #[test]
    fn fast_stays_and_a_few_slow_frames_are_nothing() {
        let mut w = Watchdog::new(Duration::from_millis(33));
        assert_eq!(run(&mut w, 5, 2000), Verdict::Fine);
        assert_eq!(run(&mut w, 500, SAMPLES as u32 / 2), Verdict::Fine);
        assert_eq!(run(&mut w, 5, 2000), Verdict::Fine);
        // Slow for good, later on (another program has taken the GPU).
        assert_eq!(run(&mut w, 90, 100), Verdict::Smaller);
    }

    #[test]
    fn a_slow_shader_has_longer() {
        let mut w = Watchdog::new(Duration::from_secs(1) / 15);
        assert_eq!(run(&mut w, 45, 200), Verdict::Fine);
        assert_eq!(run(&mut w, 60, 200), Verdict::Smaller);
    }

    #[test]
    fn black_pictures() {
        assert!(black(&[0, 0, 0, 255, 2, 1, 0, 255]));
        assert!(!black(&[0, 0, 0, 255, 90, 0, 0, 255]));
        assert!(!black(&[]));
    }
}
