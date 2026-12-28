//! Focus: the shell names the apps to ask about, and a window of one of them
//! waits, minimised and without the keyboard, until the shell has asked. A new
//! one is held; an existing one is not brought forward (`activate`).
//!
//! Focus never swallows a program. The shell says within [`ANSWER`] that it is
//! asking, or the window is shown; if the shell ends, every waiting window is.
//! Only the shell may say any of this.

use std::{
    collections::{HashMap, HashSet},
    os::fd::{FromRawFd, OwnedFd},
    time::{Duration, Instant},
};

use smithay::{
    desktop::Window,
    reexports::calloop::{Interest, Mode, PostAction, generic::Generic, timer::{TimeoutAction, Timer}},
};

use crate::{
    state::{Forge, win_data},
    win,
};

/// How long the shell has to say it is asking.
pub const ANSWER: Duration = Duration::from_secs(3);

#[derive(Default)]
pub struct FocusGate {
    /// The listed apps, in every spelling.
    apps: HashSet<String>,
    /// The shell's process.
    shell: u32,
    waiting: HashMap<u32, Waiting>,
}

struct Waiting {
    /// Held as it opened, not asked for again.
    new: bool,
    /// When it is shown unless the shell has spoken. None: it is asking.
    until: Option<Instant>,
}

/// The ways one app is written: "org.telegram.desktop" is also "telegram".
fn spellings(id: &str) -> impl Iterator<Item = String> {
    let id = id.trim().to_lowercase();
    let full = id.strip_suffix(".desktop").unwrap_or(&id).to_string();
    let last = full.rsplit('.').next().unwrap_or_default().to_string();
    [full, last].into_iter().filter(|s| !s.is_empty())
}

impl Forge {
    pub fn gate_on(&self) -> bool {
        !self.gate.apps.is_empty()
    }

    /// Whether a window is one to ask about before it comes forward.
    pub fn gate_holds(&self, window: &Window) -> bool {
        if !self.gate_on() || win::is_override_redirect(window) || win_data(window, |d| d.passed) {
            return false;
        }
        // A box's window says any app id it likes: its box names it.
        let id = self.boxed_app(window).unwrap_or_else(|| win::app_id(window));
        spellings(&id).any(|s| self.gate.apps.contains(&s))
    }

    /// From the shell, process `pid`: the apps to ask about, none to stop.
    pub fn set_focus_gate(&mut self, pid: u32, apps: Vec<String>) -> Result<(), String> {
        if apps.is_empty() {
            self.lift_focus_gate();
            return Ok(());
        }
        if self.gate.shell != pid {
            self.watch_shell(pid)?;
            self.gate.shell = pid;
        }
        let apps: HashSet<String> = apps.iter().flat_map(|a| spellings(a)).collect();
        // More to ask about than before (another mode): what was let through
        // is asked about again.
        if !apps.is_subset(&self.gate.apps) {
            self.forget_passed();
        }
        self.gate.apps = apps;
        Ok(())
    }

    fn watch_shell(&mut self, pid: u32) -> Result<(), String> {
        // SAFETY: a new descriptor or -1, owned from here.
        let fd = unsafe { libc::syscall(libc::SYS_pidfd_open, pid, 0) };
        if fd < 0 {
            return Err(format!("can't watch the shell: {}", std::io::Error::last_os_error()));
        }
        // SAFETY: just opened, nobody else has it.
        let fd = unsafe { OwnedFd::from_raw_fd(fd as i32) };
        // Readable once the process has ended.
        let source = Generic::new(fd, Interest::READ, Mode::Level);
        self.loop_handle
            .insert_source(source, move |_, _, state| {
                if state.gate.shell == pid {
                    state.gate.shell = 0;
                    state.lift_focus_gate();
                }
                Ok(PostAction::Remove)
            })
            .map(drop)
            .map_err(|e| format!("can't watch the shell: {e}"))
    }

    /// No more asking: whatever waits is shown.
    fn lift_focus_gate(&mut self) {
        self.gate.apps.clear();
        let waiting: Vec<u32> = self.gate.waiting.keys().copied().collect();
        for id in waiting {
            self.stop_waiting(id, false);
        }
        self.forget_passed();
    }

    fn forget_passed(&mut self) {
        for window in self.all_windows() {
            win_data(&window, |d| d.passed = false);
        }
    }

    /// Has the shell ask about a window; `new`: it is held as it opens.
    pub fn ask_focus(&mut self, window: &Window, new: bool) {
        let id = win_data(window, |d| d.id);
        let until = Instant::now() + ANSWER;
        let asking = match self.gate.waiting.get_mut(&id) {
            // The shell may have put its question away: told again.
            Some(w) => w.until.is_none(),
            None => {
                self.gate.waiting.insert(id, Waiting { new, until: Some(until) });
                false
            }
        };
        if !asking {
            if let Some(w) = self.gate.waiting.get_mut(&id) {
                w.until = Some(until);
            }
            let timer = self.loop_handle.insert_source(Timer::from_duration(ANSWER), move |_, _, state| {
                if state.gate.waiting.get(&id).is_some_and(|w| w.until.is_some_and(|t| t <= Instant::now())) {
                    tracing::warn!("Focus: the shell didn't answer; showing the window");
                    state.stop_waiting(id, false);
                }
                TimeoutAction::Drop
            });
            if timer.is_err() {
                self.stop_waiting(id, false);
                return;
            }
        }
        self.ipc_focus_ask(id);
    }

    /// The shell's word on a window: None, it is asking; else whether to open.
    pub fn answer_focus(&mut self, id: u32, open: Option<bool>) {
        match open {
            None => {
                if let Some(w) = self.gate.waiting.get_mut(&id) {
                    w.until = None;
                }
            }
            Some(true) => self.stop_waiting(id, true),
            // Back: it stays where it is, a new one in the dock.
            Some(false) => {
                self.gate.waiting.remove(&id);
            }
        }
    }

    /// Lets a waiting window through. `by_user`: they said to open it.
    fn stop_waiting(&mut self, id: u32, by_user: bool) {
        let Some(waiting) = self.gate.waiting.remove(&id) else { return };
        let Some(window) = self.window_by_id(id) else { return };
        win_data(&window, |d| d.passed = true);
        // A box's new window that nobody asked to see comes as it would have
        // without Focus: not before what the user is typing into.
        if by_user || !waiting.new || self.may_take_window(&window) {
            self.activate_now(&window);
        } else {
            self.show_behind(&window);
        }
        self.ipc_changed();
    }

    fn may_take_window(&self, window: &Window) -> bool {
        match window.x11_surface() {
            Some(x) => self.boxed_x11(x).is_none_or(|p| self.may_take(&p)),
            None => win::surface(window).is_none_or(|s| self.may_take_focus(&s)),
        }
    }

    /// Out of the minimised list, under what is there.
    fn show_behind(&mut self, window: &Window) {
        let Some(i) = self.minimized.iter().position(|w| w == window) else { return };
        let window = self.minimized.remove(i);
        let loc = win_data(&window, |d| d.parked.take()).unwrap_or(self.usable_area().loc);
        if win_data(&window, |d| d.workspace) != self.active_workspace {
            win_data(&window, |d| d.ws_loc = Some(loc));
            self.offscreen.push(window.clone());
        } else {
            self.move_window(&window, loc, false);
            self.keep_behind(&window);
        }
        self.wants_attention(&window);
        self.relayout();
    }
}
