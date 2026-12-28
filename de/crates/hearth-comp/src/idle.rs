//! Idle: lock after a while without input, turn the screens off a bit
//! later, optionally suspend. One timer that wakes only at the next
//! deadline; input just stamps the time (no work per event).
//! Fullscreen windows, idle-inhibit (video players, games) and Keep awake
//! hold it off. The timers differ on battery (`[power.battery_idle]`).
//!
//! Also the rest of the power policy that needs the screens: the lid
//! (hearth-daemon tells us; logind leaves the lid switch to the desktop)
//! and the power button.

use std::time::{Duration, Instant};

use forge_ipc::{PowerAction, Request, config::PowerChoice};
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};

use crate::state::Forge;

pub struct Idle {
    pub last_activity: Instant,
    pub inhibited: bool,
    pub screens_off: bool,
    suspended_at: Option<Instant>,
    pub on_battery: bool,
    pub lid_closed: bool,
    /// Whether another screen was on when the lid action last ran.
    lid_external: bool,
    pub keep_awake: bool,
    /// How long boxes alone can hold off the lock with no input.
    pub box_hold: Duration,
}

const BOX_HOLD: Duration = Duration::from_secs(4 * 3600);

impl Default for Idle {
    fn default() -> Self {
        Idle {
            last_activity: Instant::now(),
            inhibited: false,
            screens_off: false,
            suspended_at: None,
            on_battery: on_battery_now(),
            lid_closed: false,
            lid_external: false,
            keep_awake: false,
            box_hold: BOX_HOLD,
        }
    }
}

impl Idle {
    pub fn activity(&mut self) {
        self.last_activity = Instant::now();
    }
}

/// No mains supply online but a battery present. Read once at start;
/// hearth-daemon reports changes after that.
fn on_battery_now() -> bool {
    let Ok(dir) = std::fs::read_dir("/sys/class/power_supply") else { return false };
    let mut battery = false;
    for e in dir.flatten() {
        let p = e.path();
        let kind = std::fs::read_to_string(p.join("type")).unwrap_or_default();
        match kind.trim() {
            // USB-C chargers show up as "USB".
            "Mains" | "USB" if std::fs::read_to_string(p.join("online")).is_ok_and(|s| s.trim() == "1") => return false,
            "Battery" => battery = true,
            _ => {}
        }
    }
    battery
}

/// The laptop's own panel, as opposed to a monitor plugged into it.
pub fn is_internal(output: &str) -> bool {
    ["eDP", "LVDS", "DSI"].iter().any(|p| output.starts_with(p))
}

impl Forge {
    pub fn start_idle_timer(&mut self) {
        let _ = self.loop_handle.insert_source(Timer::from_duration(Duration::from_secs(5)), |_, _, state| {
            TimeoutAction::ToDuration(state.idle_tick())
        });
    }

    /// Re-check the deadlines soon (the timers changed under the waiting
    /// timer: plugged in, unplugged, keep awake off).
    fn idle_recheck(&mut self) {
        let _ = self.loop_handle.insert_source(Timer::from_duration(Duration::from_millis(50)), |_, _, state| {
            state.idle_tick();
            TimeoutAction::Drop
        });
    }

    /// Checks the deadlines; returns how long until the next one.
    fn idle_tick(&mut self) -> Duration {
        self.update_idle_inhibit();
        let (lock_after, off_after, suspend_after) = self.config.power.idle_timers(&self.config.idle, self.idle.on_battery);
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
        consider(lock_after);
        consider(off_after);
        consider(suspend_after);

        if self.idle.inhibited || self.idle.keep_awake {
            // Check again later; activity may stay zero the whole video.
            // Soon whatever the deadlines: what holds it off may end.
            return Duration::from_secs(30);
        }
        if self.idle.screens_off && !self.idle.lid_closed && idle_for < Duration::from_secs(off_after.max(1) as u64) {
            self.set_screens_off(false);
        }
        if lock_after > 0 && idle_for >= Duration::from_secs(lock_after as u64) && !self.lock.is_locked() {
            self.lock_screen();
        }
        if off_after > 0 && idle_for >= Duration::from_secs(off_after as u64) && !self.idle.screens_off {
            self.set_screens_off(true);
        }
        if suspend_after > 0
            && idle_for >= Duration::from_secs(suspend_after as u64)
            && self.idle.suspended_at.is_none_or(|t| t < self.idle.last_activity)
        {
            self.idle.suspended_at = Some(Instant::now());
            self.suspend_now();
        }
        next.max(Duration::from_secs(1))
    }

    fn suspend_now(&mut self) {
        if self.config.idle.lock_on_suspend {
            self.lock_screen();
        }
        self.spawn_child("systemctl suspend");
    }

    /// Input after the screens went dark: wake them.
    pub fn wake_screens(&mut self) {
        // A bumped mouse must not light the panel behind a closed lid.
        if self.idle.lid_closed && !self.external_screen() {
            return;
        }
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

    pub fn set_on_battery(&mut self, on_battery: bool) {
        if self.idle.on_battery != on_battery {
            tracing::info!("{}", if on_battery { "on battery" } else { "plugged in" });
            self.idle.on_battery = on_battery;
            self.idle_recheck();
        }
    }

    pub fn set_keep_awake(&mut self, enabled: bool) {
        self.idle.keep_awake = enabled;
        self.idle.activity();
        self.ipc_event(forge_ipc::Event::KeepAwake { enabled });
        self.idle_recheck();
    }

    /// Another screen besides the laptop's own is connected and on.
    fn external_screen(&self) -> bool {
        self.space.outputs().any(|o| !is_internal(&o.name()))
    }

    pub fn lid_switch(&mut self, closed: bool) {
        if self.idle.lid_closed == closed {
            return;
        }
        self.idle.lid_closed = closed;
        let external = self.external_screen();
        tracing::info!("lid {}", if closed { "closed" } else { "opened" });
        if !closed {
            if let Some(udev) = self.udev.as_mut() {
                udev.set_internal_blank(false);
            }
            self.idle.activity();
            self.wake_screens();
            self.request_redraw_all();
            return;
        }
        self.lid_closed_with(external);
    }

    /// A screen came or went: with the lid closed, act as if it had just
    /// closed in the new situation (the monitor unplugged: now sleep; one
    /// plugged in: light it up).
    pub fn screens_changed(&mut self) {
        if !self.idle.lid_closed {
            return;
        }
        let external = self.external_screen();
        // Rescans (after resume, say) with nothing new change nothing.
        if external == self.idle.lid_external {
            return;
        }
        if external {
            self.wake_screens();
        }
        self.lid_closed_with(external);
    }

    fn lid_closed_with(&mut self, external: bool) {
        self.idle.lid_external = external;
        // Nobody sees the laptop's panel behind a closed lid.
        if let Some(udev) = self.udev.as_mut() {
            udev.set_internal_blank(true);
        }
        if !external {
            self.set_screens_off(true);
        }
        match self.config.power.lid_action(self.idle.on_battery, external) {
            PowerChoice::Suspend => self.suspend_now(),
            PowerChoice::Shutdown => crate::input::send_to_daemon(Request::Power { action: PowerAction::Shutdown }),
            PowerChoice::Lock => self.lock_screen(),
            PowerChoice::Nothing | PowerChoice::ScreenOff | PowerChoice::Menu => {}
        }
    }

    pub fn power_button(&mut self) {
        match self.config.power.power_button {
            PowerChoice::Menu => self.ipc_event(forge_ipc::Event::Shell { action: forge_ipc::ShellAction::TogglePowerMenu }),
            PowerChoice::Lock => self.lock_screen(),
            PowerChoice::ScreenOff => self.set_screens_off(true),
            PowerChoice::Suspend => self.suspend_now(),
            PowerChoice::Shutdown => crate::input::send_to_daemon(Request::Power { action: PowerAction::Shutdown }),
            PowerChoice::Nothing => {}
        }
    }
}
