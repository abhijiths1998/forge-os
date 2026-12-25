//! The decisions behind getting a screen going again, kept apart from the
//! hardware so they can be tested: how long to wait after a failed frame,
//! when a vblank is taken for lost, whether the machine slept, and where the
//! pointer and windows go when screens come and go.

use std::time::Duration;

use smithay::utils::{Logical, Point, Rectangle, Size};

const FIRST_RETRY: Duration = Duration::from_millis(16);
const MAX_RETRY: Duration = Duration::from_secs(2);
/// Failures in a row before everything is composited (no planes).
const COMPOSITE_AFTER: u32 = 2;
/// A frame whose vblank hasn't come by now is taken for lost. Longer than
/// any modeset.
pub const VBLANK_LIMIT: Duration = Duration::from_secs(3);

/// Frames that failed in a row on one screen.
#[derive(Debug, Default)]
pub struct Streak(u32);

impl Streak {
    /// One more: how long to wait before the next try, and whether it is the
    /// first (the one to log).
    pub fn failed(&mut self) -> (Duration, bool) {
        self.0 = self.0.saturating_add(1);
        (retry_delay(self.0), self.0 == 1)
    }

    /// A frame worked; how many failures that ends, if any.
    pub fn worked(&mut self) -> Option<u32> {
        Some(std::mem::take(&mut self.0)).filter(|n| *n > 0)
    }

    /// Enough failures that the planes (the pointer's too) are suspect.
    pub fn suspects_planes(&self) -> bool {
        self.0 >= COMPOSITE_AFTER
    }
}

/// 16 ms, doubled each time, up to 2 s.
pub fn retry_delay(failures: u32) -> Duration {
    FIRST_RETRY.saturating_mul(1 << failures.saturating_sub(1).min(16)).min(MAX_RETRY)
}

/// What the vblank watchdog does when its timer fires.
#[derive(Debug, PartialEq, Eq)]
pub enum Watch {
    /// The frame is lost: forget it and draw again.
    Recover,
    /// Still within the limit: look again after this long.
    Again(Duration),
    /// Nothing is waiting.
    Done,
}

/// `waiting`: how long the frame on its way has been out, if there is one.
pub fn vblank_watch(waiting: Option<Duration>) -> Watch {
    match waiting {
        None => Watch::Done,
        Some(w) if w >= VBLANK_LIMIT => Watch::Recover,
        Some(w) => Watch::Again(VBLANK_LIMIT - w),
    }
}

/// The monotonic clock stands still while the machine sleeps and the boot
/// clock doesn't: the gap between them growing means it slept.
pub fn slept(gap_before: Duration, gap_now: Duration) -> bool {
    gap_now.saturating_sub(gap_before) >= Duration::from_secs(1)
}

/// How far the boot clock is ahead of the monotonic one.
pub fn clock_gap() -> Duration {
    let now = |id| {
        let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
        // SAFETY: clock_gettime only writes the struct we pass.
        unsafe { libc::clock_gettime(id, &mut t) };
        Duration::new(t.tv_sec.max(0) as u64, t.tv_nsec.clamp(0, 999_999_999) as u32)
    };
    now(libc::CLOCK_BOOTTIME).saturating_sub(now(libc::CLOCK_MONOTONIC))
}

/// Where a pointer that is on no screen goes: the nearest point of the
/// nearest one. None if it is on a screen already, or there are none.
pub fn pointer_home(pos: Point<f64, Logical>, screens: &[Rectangle<i32, Logical>]) -> Option<Point<f64, Logical>> {
    if screens.iter().any(|s| s.to_f64().contains(pos)) {
        return None;
    }
    screens
        .iter()
        .filter(|s| s.size.w > 0 && s.size.h > 0)
        .map(|s| {
            let s = s.to_f64();
            Point::<f64, Logical>::from((
                pos.x.max(s.loc.x).min(s.loc.x + s.size.w - 1.0),
                pos.y.max(s.loc.y).min(s.loc.y + s.size.h - 1.0),
            ))
        })
        .min_by(|a, b| {
            let far = |p: &Point<f64, Logical>| (p.x - pos.x).powi(2) + (p.y - pos.y).powi(2);
            far(a).total_cmp(&far(b))
        })
}

/// A floating window's frame after the free area got smaller: inside `area`,
/// shrunk if it must be, but never below `least` (0: no limit). What can't
/// fit even so keeps its top-left in the area, so the title bar is in reach.
pub fn fit(frame: Rectangle<i32, Logical>, area: Rectangle<i32, Logical>, least: Size<i32, Logical>) -> Rectangle<i32, Logical> {
    let side = |at: i32, len: i32, min: i32, lo: i32, room: i32| {
        let len = len.min(room).max(min).max(1);
        (at.min(lo.saturating_add((room - len).max(0))).max(lo), len)
    };
    let (x, w) = side(frame.loc.x, frame.size.w, least.w, area.loc.x, area.size.w);
    let (y, h) = side(frame.loc.y, frame.size.h, least.h, area.loc.y, area.size.h);
    Rectangle::new((x, y).into(), (w, h).into())
}

/// A window whose frame can't be reached on any screen: where its frame's
/// top-left should go (inside the first one). None if enough of its top is
/// on a screen to take hold of.
pub fn rescue(frame: Rectangle<i32, Logical>, screens: &[Rectangle<i32, Logical>]) -> Option<Point<i32, Logical>> {
    const GRIP: i32 = 40;
    let top = Rectangle::new(frame.loc, (frame.size.w.max(1), GRIP.min(frame.size.h.max(1))).into());
    let held = |s: &Rectangle<i32, Logical>| s.intersection(top).is_some_and(|i| i.size.w >= GRIP.min(top.size.w) && i.size.h > 0);
    if screens.iter().any(held) {
        return None;
    }
    let s = screens.first()?;
    let fit = |at: i32, len: i32, lo: i32, room: i32| at.min(lo.saturating_add((room - len).max(0))).max(lo);
    Some((fit(frame.loc.x, frame.size.w, s.loc.x, s.size.w), fit(frame.loc.y, frame.size.h, s.loc.y, s.size.h)).into())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rect(x: i32, y: i32, w: i32, h: i32) -> Rectangle<i32, Logical> {
        Rectangle::new((x, y).into(), (w, h).into())
    }

    #[test]
    fn retries_grow_and_stop_growing() {
        let ms: Vec<u128> = (1..=10).map(|n| retry_delay(n).as_millis()).collect();
        assert_eq!(ms, [16, 32, 64, 128, 256, 512, 1024, 2000, 2000, 2000]);
        assert_eq!(retry_delay(u32::MAX), MAX_RETRY);
    }

    #[test]
    fn one_log_per_streak() {
        let mut s = Streak::default();
        assert_eq!(s.worked(), None);
        assert!(s.failed().1 && !s.suspects_planes());
        assert!(!s.failed().1 && s.suspects_planes());
        assert_eq!(s.worked(), Some(2));
        assert!(s.failed().1);
    }

    #[test]
    fn a_lost_vblank_is_given_up_on() {
        assert_eq!(vblank_watch(None), Watch::Done);
        assert_eq!(vblank_watch(Some(Duration::from_secs(1))), Watch::Again(Duration::from_secs(2)));
        assert_eq!(vblank_watch(Some(VBLANK_LIMIT)), Watch::Recover);
    }

    #[test]
    fn sleep_shows_in_the_clocks() {
        let s = Duration::from_secs;
        assert!(!slept(s(5), s(5)));
        assert!(!slept(s(5), s(5) + Duration::from_millis(3)));
        assert!(slept(s(5), s(600)));
    }

    #[test]
    fn the_pointer_stays_on_a_screen() {
        let screens = [rect(0, 0, 1920, 1080), rect(1920, 0, 1280, 720)];
        assert_eq!(pointer_home((100.0, 100.0).into(), &screens), None);
        assert_eq!(pointer_home((4000.0, 100.0).into(), &screens), Some((3199.0, 100.0).into()));
        assert_eq!(pointer_home((-5.0, 2000.0).into(), &screens), Some((0.0, 1079.0).into()));
        assert_eq!(pointer_home((1.0, 1.0).into(), &[]), None);
    }

    #[test]
    fn a_smaller_screen_refits_floating_windows() {
        let area = rect(0, 40, 1280, 600);
        let none = (0, 0).into();
        assert_eq!(fit(rect(100, 100, 600, 400), area, none), rect(100, 100, 600, 400));
        // Off to the side or under the bar: moved in, same size.
        assert_eq!(fit(rect(-300, 0, 600, 400), area, none), rect(0, 40, 600, 400));
        assert_eq!(fit(rect(900, 500, 600, 400), area, none), rect(680, 240, 600, 400));
        // Too big: shrunk to the area.
        assert_eq!(fit(rect(200, 90, 1600, 900), area, none), area);
        // The app won't go that small: its corner stays in reach.
        assert_eq!(fit(rect(200, 90, 1600, 900), area, (1400, 700).into()), rect(0, 40, 1400, 700));
    }

    #[test]
    fn windows_left_off_screen_come_back() {
        let screens = [rect(0, 0, 1280, 720)];
        assert_eq!(rescue(rect(100, 100, 600, 400), &screens), None);
        // Half off to the side is where the user left it.
        assert_eq!(rescue(rect(-300, 100, 600, 400), &screens), None);
        assert_eq!(rescue(rect(2000, 100, 600, 400), &screens), Some((680, 100).into()));
        assert_eq!(rescue(rect(100, 900, 600, 400), &screens), Some((100, 320).into()));
        // Bigger than the screen: its top-left corner, at least.
        assert_eq!(rescue(rect(3000, 3000, 2000, 900), &screens), Some((0, 0).into()));
        assert_eq!(rescue(rect(2000, 100, 600, 400), &[]), None);
    }
}
