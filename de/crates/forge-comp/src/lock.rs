//! The lock screen, drawn by the compositor itself: a crashed or killed
//! shell can never unlock the session. Password checking goes through PAM
//! (service `forge-lock`, else `login`) on a thread, so the screen keeps
//! drawing while it runs.
//!
//! An external locker (swaylock, hyprlock) may lock through
//! ext-session-lock instead; its surfaces are shown in place of ours. If it
//! dies without unlocking, the session stays locked and our own lock screen
//! takes over.

use std::time::{Duration, Instant};

use smithay::{
    backend::{allocator::Fourcc, renderer::element::memory::MemoryRenderBuffer},
    delegate_session_lock,
    output::Output,
    reexports::{
        calloop::channel::{Event as ChannelEvent, channel},
        wayland_server::protocol::wl_output::WlOutput,
    },
    utils::{SERIAL_COUNTER, Size, Transform},
    wayland::session_lock::{LockSurface, SessionLockHandler, SessionLockManagerState, SessionLocker},
};
use tiny_skia::{FillRule, Pixmap, Transform as Tf};

use crate::{
    deco::{draw_text_sized, font, paint},
    state::Forge,
    theme::{Rgba, Theme},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Status {
    Idle,
    Checking,
    Failed,
}

#[derive(Default)]
pub struct LockState {
    locked: bool,
    pub manager: Option<SessionLockManagerState>,
    /// An ext-session-lock client holds the lock, with a surface per output.
    pub external: bool,
    pub surfaces: Vec<(Output, LockSurface)>,
    pub password: String,
    pub status: Option<Status>,
    failed_at: Option<Instant>,
    /// The drawn card, and what it was drawn for.
    pub view: Option<(ViewKey, MemoryRenderBuffer)>,
    pub locked_at: Option<Instant>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ViewKey {
    size: Size<i32, smithay::utils::Physical>,
    scale: i32,
    minute: i64,
    dots: usize,
    status: Status,
    dark: bool,
}

impl LockState {
    pub fn is_locked(&self) -> bool {
        self.locked
    }

    fn status(&self) -> Status {
        match (self.status, self.failed_at) {
            (Some(Status::Checking), _) => Status::Checking,
            (_, Some(t)) if t.elapsed() < Duration::from_secs(3) => Status::Failed,
            _ => Status::Idle,
        }
    }
}

impl Forge {
    pub fn init_session_lock(&mut self) {
        // Any client may lock (screen lockers are ordinary clients).
        self.lock.manager = Some(SessionLockManagerState::new::<Forge, _>(&self.display_handle, |_| true));
    }

    /// Lock now, with Forge's own lock screen.
    pub fn lock_screen(&mut self) {
        if self.lock.locked {
            return;
        }
        tracing::info!("locking");
        self.lock.locked = true;
        self.lock.locked_at = Some(Instant::now());
        self.lock.password.clear();
        self.lock.status = Some(Status::Idle);
        self.switcher.close();
        // Nothing keeps the keyboard or pointer while locked.
        let keyboard = self.seat.get_keyboard().unwrap();
        keyboard.set_focus(self, None, SERIAL_COUNTER.next_serial());
        let pointer = self.seat.get_pointer().unwrap();
        let loc = pointer.current_location();
        pointer.motion(
            self,
            None,
            &smithay::input::pointer::MotionEvent { location: loc, serial: SERIAL_COUNTER.next_serial(), time: 0 },
        );
        pointer.frame(self);
        self.ipc_event(forge_ipc::Event::Locked { locked: true });
        self.request_redraw_all();
        // The clock on the lock screen: redrawn each minute.
        let _ = self.loop_handle.insert_source(
            smithay::reexports::calloop::timer::Timer::from_duration(Duration::from_secs(1)),
            |_, _, state| {
                use smithay::reexports::calloop::timer::TimeoutAction;
                if !state.lock.locked {
                    return TimeoutAction::Drop;
                }
                state.request_redraw_all();
                let secs = chrono::Local::now().timestamp() % 60;
                TimeoutAction::ToDuration(Duration::from_secs((60 - secs).max(1) as u64))
            },
        );
    }

    fn unlock_now(&mut self) {
        tracing::info!("unlocked");
        self.lock.locked = false;
        self.lock.external = false;
        self.lock.surfaces.clear();
        self.lock.password.clear();
        self.lock.status = None;
        self.lock.failed_at = None;
        self.lock.view = None;
        self.ipc_event(forge_ipc::Event::Locked { locked: false });
        if let Some(top) = self.top_window() {
            self.focus_window(&top);
        }
        self.request_redraw_all();
    }

    /// A key while our own lock screen is up.
    pub fn lock_key(&mut self, sym: smithay::input::keyboard::Keysym, ch: Option<char>) {
        use smithay::input::keyboard::Keysym as K;
        if self.lock.external || self.lock.status == Some(Status::Checking) {
            return;
        }
        match sym {
            K::Return | K::KP_Enter => self.check_password(),
            K::BackSpace => {
                self.lock.password.pop();
            }
            K::Escape => self.lock.password.clear(),
            _ => {
                if let Some(c) = ch.filter(|c| !c.is_control()) {
                    if self.lock.password.len() < 256 {
                        self.lock.password.push(c);
                    }
                }
            }
        }
        self.request_redraw_all();
    }

    fn check_password(&mut self) {
        if self.lock.password.is_empty() {
            return;
        }
        let password = std::mem::take(&mut self.lock.password);
        self.lock.status = Some(Status::Checking);
        let (tx, rx) = channel::<bool>();
        let _ = self.loop_handle.insert_source(rx, |event, _, state| {
            if let ChannelEvent::Msg(ok) = event {
                if ok {
                    state.unlock_now();
                } else {
                    state.lock.status = Some(Status::Idle);
                    state.lock.failed_at = Some(Instant::now());
                    state.request_redraw_all();
                    // Redraw once the "wrong password" message has gone.
                    let _ = state.loop_handle.insert_source(
                        smithay::reexports::calloop::timer::Timer::from_duration(Duration::from_millis(3100)),
                        |_, _, state| {
                            state.request_redraw_all();
                            smithay::reexports::calloop::timer::TimeoutAction::Drop
                        },
                    );
                }
            }
        });
        std::thread::Builder::new()
            .name("pam".into())
            .spawn(move || {
                let ok = authenticate(&password);
                drop(password);
                let _ = tx.send(ok);
            })
            .ok();
    }

    /// The lock screen card for an output (time, date, password field).
    pub fn lock_view(&mut self, output: &Output) -> Option<MemoryRenderBuffer> {
        let size = output.current_mode()?.size;
        let scale = output.current_scale().integer_scale();
        let now = chrono::Local::now();
        let key = ViewKey {
            size,
            scale,
            minute: now.timestamp() / 60,
            dots: self.lock.password.chars().count(),
            status: self.lock.status(),
            dark: self.theme.theme.dark,
        };
        if let Some((k, buf)) = &self.lock.view {
            if *k == key {
                return Some(buf.clone());
            }
        }
        let buf = draw_lock(&key, &self.theme.theme, &now, &whoami())?;
        self.lock.view = Some((key, buf.clone()));
        Some(buf)
    }
}

fn whoami() -> String {
    std::env::var("USER").unwrap_or_else(|_| "you".into())
}

fn authenticate(password: &str) -> bool {
    let user = whoami();
    let service = if std::path::Path::new("/etc/pam.d/forge-lock").exists() { "forge-lock" } else { "login" };
    let conv = pam_client::conv_mock::Conversation::with_credentials(user, password);
    let Ok(mut ctx) = pam_client::Context::new(service, None, conv) else {
        tracing::warn!("PAM: no context for {service}");
        return false;
    };
    match ctx.authenticate(pam_client::Flag::NONE) {
        Ok(()) => {
            let _ = ctx.acct_mgmt(pam_client::Flag::NONE);
            true
        }
        Err(e) => {
            tracing::info!("PAM: {e}");
            false
        }
    }
}

fn draw_lock(key: &ViewKey, theme: &Theme, now: &chrono::DateTime<chrono::Local>, user: &str) -> Option<MemoryRenderBuffer> {
    let s = key.scale as f32;
    let (w, h) = (key.size.w as f32, key.size.h as f32);
    let mut pixmap = Pixmap::new(key.size.w as u32, key.size.h as u32)?;
    let font = font()?;
    let ink = Rgba(1.0, 1.0, 1.0, 0.96);
    let dim = Rgba(1.0, 1.0, 1.0, 0.7);
    let (cx, cy) = (w / s / 2.0, h / s / 2.0);

    // Big clock and the date above the card.
    draw_text_sized(&mut pixmap, font, &now.format("%H:%M").to_string(), cx, cy - 150.0, 600.0, s, ink, 96.0);
    draw_text_sized(&mut pixmap, font, &now.format("%A, %e %B").to_string(), cx, cy - 72.0, 600.0, s, dim, 20.0);

    // The card: the user's name and the password field.
    let card_w = 340.0;
    let card_h = 132.0;
    let (x0, y0) = (cx - card_w / 2.0, cy - 10.0);
    let tf = Tf::from_scale(s, s);
    let mut rect = |x: f32, y: f32, w: f32, h: f32, r: f32, c: Rgba| {
        if let Some(path) = crate::deco::rounded_rect(x, y, w, h, r) {
            pixmap.fill_path(&path, &paint(c), FillRule::Winding, tf, None);
        }
    };
    let card = if theme.dark { Rgba(0.08, 0.09, 0.16, 0.72) } else { Rgba(0.98, 0.98, 1.0, 0.78) };
    rect(x0, y0, card_w, card_h, 22.0, card);
    let field_border = match key.status {
        Status::Failed => Rgba(0.95, 0.45, 0.5, 1.0),
        _ => theme.accent.with_alpha(0.9),
    };
    rect(x0 + 24.0, y0 + 60.0, card_w - 48.0, 44.0, 14.0, field_border);
    rect(x0 + 26.0, y0 + 62.0, card_w - 52.0, 40.0, 12.0, if theme.dark { Rgba(0.05, 0.06, 0.1, 1.0) } else { Rgba(1.0, 1.0, 1.0, 1.0) });
    let text = if theme.dark { ink } else { Rgba(0.12, 0.13, 0.25, 1.0) };
    draw_text_sized(&mut pixmap, font, user, cx, y0 + 32.0, card_w - 40.0, s, text, 17.0);
    let field_text = match key.status {
        Status::Checking => "Checking…".to_string(),
        Status::Failed if key.dots == 0 => "Wrong password".to_string(),
        _ if key.dots == 0 => "Password".to_string(),
        _ => "●".repeat(key.dots.min(24)),
    };
    let faint = if theme.dark { Rgba(1.0, 1.0, 1.0, 0.55) } else { Rgba(0.2, 0.2, 0.3, 0.6) };
    let field_ink = if key.dots == 0 { faint } else { text };
    draw_text_sized(&mut pixmap, font, &field_text, cx, y0 + 82.0, card_w - 70.0, s, field_ink, 15.0);

    let mut buffer = MemoryRenderBuffer::new(Fourcc::Abgr8888, (key.size.w, key.size.h), 1, Transform::Normal, None);
    {
        let mut ctx = buffer.render();
        let _ = ctx.draw(|mem| {
            mem.copy_from_slice(pixmap.data());
            Ok::<_, std::convert::Infallible>(vec![smithay::utils::Rectangle::from_size((key.size.w, key.size.h).into())])
        });
    }
    let _ = key.scale;
    Some(buffer)
}

// --- ext-session-lock: external lockers ------------------------------------------------

impl SessionLockHandler for Forge {
    fn lock_state(&mut self) -> &mut SessionLockManagerState {
        self.lock.manager.as_mut().expect("session lock manager")
    }

    fn lock(&mut self, confirmation: SessionLocker) {
        if !self.lock.locked {
            self.lock_screen();
        }
        self.lock.external = true;
        confirmation.lock();
        self.request_redraw_all();
    }

    fn unlock(&mut self) {
        // Only the locker that holds the lock can unlock (smithay checks it).
        if self.lock.external {
            self.unlock_now();
        }
    }

    fn new_surface(&mut self, surface: LockSurface, wl_output: WlOutput) {
        let Some(output) = Output::from_resource(&wl_output) else { return };
        if let Some(mode) = output.current_mode() {
            let scale = output.current_scale().fractional_scale();
            let size: smithay::utils::Size<i32, smithay::utils::Logical> = mode.size.to_f64().to_logical(scale).to_i32_round();
            surface.with_pending_state(|s| s.size = Some(smithay::utils::Size::<u32, smithay::utils::Logical>::from((size.w as u32, size.h as u32))));
            surface.send_configure();
        }
        let keyboard = self.seat.get_keyboard().unwrap();
        keyboard.set_focus(self, Some(surface.wl_surface().clone().into()), SERIAL_COUNTER.next_serial());
        self.lock.surfaces.retain(|(o, _)| o != &output);
        self.lock.surfaces.push((output, surface));
        self.request_redraw_all();
    }
}
delegate_session_lock!(Forge);

impl Forge {
    /// An external locker that went away leaves our own lock screen up.
    pub fn check_lock_clients(&mut self) {
        if !self.lock.external {
            return;
        }
        self.lock.surfaces.retain(|(_, s)| s.alive());
        if self.lock.surfaces.is_empty() {
            tracing::warn!("the screen locker went away; Forge's lock screen takes over");
            self.lock.external = false;
            self.request_redraw_all();
        }
    }
}
