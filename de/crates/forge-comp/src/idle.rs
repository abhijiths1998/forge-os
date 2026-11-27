//! Idle: lock after a while without input, turn the screens off a bit
//! later, optionally suspend. One timer that wakes only at the next
//! deadline; input just stamps the time (no work per event).
//! Fullscreen windows and idle-inhibit (video players, games) hold it off.

use std::time::{Duration, Instant};

use smithay::reexports::calloop::timer::{TimeoutAction, Timer};

use crate::state::Forge;

pub struct Idle {
    pub last_activity: Instant,
    pub inhibited: bool,
    pub screens_off: bool,
    suspended_at: Option<Instant>,
}

impl Default for Idle {
    fn default() -> Self {
        Idle { last_activity: Instant::now(), inhibited: false, screens_off: false, suspended_at: None }
    }
}

impl Idle {
    pub fn activity(&mut self) {
        self.last_activity = Instant::now();
    }
}

impl Forge {
    pub fn start_idle_timer(&mut self) {
        let _ = self.loop_handle.insert_source(Timer::from_duration(Duration::from_secs(5)), |_, _, state| {
            TimeoutAction::ToDuration(state.idle_tick())
        });
    }

    /// Checks the deadlines; returns how long until the next one.
    fn idle_tick(&mut self) -> Duration {
        let cfg = self.config.idle.clone();
        let idle_for = self.idle.last_activity.elapsed();
        let mut next = Duration::from_secs(3600);
        let mut consider = |secs: u32| {
            if secs > 0 {
                let at = Duration::from_secs(secs as u64);
                if at > idle_for {
                    next = next.min(at - idle_for);
                }
            }
        };
        consider(cfg.lock_after_secs);
        consider(cfg.screen_off_after_secs);
        consider(cfg.suspend_after_secs);

        if self.idle.inhibited {
            // Check again later; activity may stay zero the whole video.
            return next.max(Duration::from_secs(30));
        }
        if self.idle.screens_off && idle_for < Duration::from_secs(cfg.screen_off_after_secs.max(1) as u64) {
            self.set_screens_off(false);
        }
        if cfg.lock_after_secs > 0 && idle_for >= Duration::from_secs(cfg.lock_after_secs as u64) && !self.lock.is_locked() {
            self.lock_screen();
        }
        if cfg.screen_off_after_secs > 0 && idle_for >= Duration::from_secs(cfg.screen_off_after_secs as u64) && !self.idle.screens_off {
            self.set_screens_off(true);
        }
        if cfg.suspend_after_secs > 0
            && idle_for >= Duration::from_secs(cfg.suspend_after_secs as u64)
            && self.idle.suspended_at.is_none_or(|t| t < self.idle.last_activity)
        {
            self.idle.suspended_at = Some(Instant::now());
            if cfg.lock_on_suspend {
                self.lock_screen();
            }
            self.spawn_child("systemctl suspend");
        }
        next.max(Duration::from_secs(1))
    }

    /// Input after the screens went dark: wake them.
    pub fn wake_screens(&mut self) {
        if self.idle.screens_off {
            self.set_screens_off(false);
        }
    }

    fn set_screens_off(&mut self, off: bool) {
        self.idle.screens_off = off;
        tracing::info!("screens {}", if off { "off" } else { "on" });
        if let Some(udev) = self.udev.as_mut() {
            udev.set_screens_active(!off);
        }
        self.request_redraw_all();
    }
}
