//! The lock screen, drawn by the compositor itself: a crashed or killed
//! shell can never unlock the session. Password checking goes through PAM
//! (service `forge-lock`, else `login`) on a thread, so the screen keeps
//! drawing while it runs.
//!
//! An external locker (swaylock, hyprlock) may lock through
//! ext-session-lock instead; its surfaces are shown in place of ours. If it
//! dies without unlocking, the session stays locked and our own lock screen
//! takes over.

use std::{
    collections::HashMap,
    time::{Duration, Instant},
};

use smithay::{
    backend::{allocator::Fourcc, renderer::element::memory::MemoryRenderBuffer},
    delegate_session_lock,
    output::Output,
    reexports::{
        calloop::{
            channel::{Event as ChannelEvent, channel},
            timer::{TimeoutAction, Timer},
        },
        wayland_server::protocol::wl_output::WlOutput,
    },
    utils::{SERIAL_COUNTER, Transform},
    wayland::session_lock::{LockSurface, SessionLockHandler, SessionLockManagerState, SessionLocker},
};
use tiny_skia::{FillRule, PathBuilder, Pixmap, Transform as Tf};

use crate::{
    deco::{draw_text_sized, font, paint, rounded_rect},
    state::Forge,
    theme::{Rgba, Theme},
};

/// How long the lock screen takes to come in and to go, and a wrong
/// password's shake (theme.json `animations` scales them).
const IN_MS: f64 = 240.0;
const OUT_MS: f64 = 260.0;
const SHAKE_MS: f64 = 400.0;
/// "Wrong password" stays this long.
const FAILED_FOR: Duration = Duration::from_secs(3);

// The design's sizes, in logical pixels.
pub const CLOCK_SIZE: (i32, i32) = (760, 230);
pub const PILL_SIZE: (i32, i32) = (300, 52);
pub const LINE_SIZE: (i32, i32) = (420, 30);
/// Shapes the pill has room for; a longer password shows its last ones.
const SHOWN: usize = 13;
/// How many shapes there are to choose from.
const SHAPES: u8 = 5;

// --- Checking the password -------------------------------------------------------------

/// What PAM said.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Outcome {
    Ok,
    Wrong,
    /// faillock refuses; for this many minutes, if it said.
    Wait(Option<u64>),
}

// A release build can only ask PAM. Tests, and debug builds made for the test
// rig (`--features fake-auth`), have a stand-in instead and no PAM code at all.
#[cfg(all(feature = "fake-auth", not(debug_assertions)))]
compile_error!("fake-auth unlocks with a fixed password: it is for debug test builds only");

/// The stand-in: "forge" unlocks, "wait" is refused as faillock would.
#[cfg(any(test, feature = "fake-auth"))]
fn authenticate(password: &str) -> Outcome {
    std::thread::sleep(Duration::from_millis(if cfg!(test) { 0 } else { 900 }));
    match password {
        "forge" => Outcome::Ok,
        "wait" => Outcome::Wait(Some(10)),
        _ => Outcome::Wrong,
    }
}

#[cfg(not(any(test, feature = "fake-auth")))]
fn authenticate(password: &str) -> Outcome {
    use pam_client::conv_mock::{Conversation, LogEntry};

    let service = if std::path::Path::new("/etc/pam.d/forge-lock").exists() { "forge-lock" } else { "login" };
    let conv = Conversation::with_credentials(whoami(), password);
    let Ok(mut ctx) = pam_client::Context::new(service, None, conv) else {
        tracing::warn!("PAM: no context for {service}");
        return Outcome::Wrong;
    };
    match ctx.authenticate(pam_client::Flag::NONE) {
        Ok(()) => {
            let _ = ctx.acct_mgmt(pam_client::Flag::NONE);
            Outcome::Ok
        }
        Err(e) => {
            tracing::info!("PAM: {e}");
            let said = ctx.conversation().log.iter().map(|l| match l {
                LogEntry::Info(m) | LogEntry::Error(m) => m.to_string_lossy().into_owned(),
            });
            faillock_wait(&said.collect::<Vec<_>>()).map_or(Outcome::Wrong, Outcome::Wait)
        }
    }
}

/// pam_faillock's refusal among what PAM said: "The account is locked due to
/// 3 failed logins." and "(10 minutes left to unlock)".
#[cfg_attr(any(test, feature = "fake-auth"), allow(dead_code))]
pub fn faillock_wait(said: &[String]) -> Option<Option<u64>> {
    let minutes = said.iter().find_map(|m| {
        let before = &m[..m.find("left to unlock")?];
        before.split(|c: char| !c.is_ascii_digit()).find_map(|n| n.parse().ok())
    });
    let locked = minutes.is_some() || said.iter().any(|m| m.contains("account is locked"));
    locked.then_some(minutes)
}

// --- What has been typed ---------------------------------------------------------------

/// The password field: what's typed, the shapes standing for it, and what
/// came of the last try.
#[derive(Default)]
pub struct Entry {
    password: String,
    /// One per character, picked at random: they say nothing about it.
    pub shapes: Vec<u8>,
    pub checking: bool,
    failed_at: Option<Instant>,
    /// faillock's refusal, until when (None: it didn't say).
    wait: Option<Option<Instant>>,
}

impl Entry {
    pub fn push(&mut self, c: char, random: u8) {
        if !self.checking && self.password.len() < 256 {
            self.password.push(c);
            self.shapes.push(random % SHAPES);
            self.failed_at = None;
        }
    }

    pub fn pop(&mut self) {
        if !self.checking && self.password.pop().is_some() {
            self.shapes.pop();
        }
    }

    pub fn clear(&mut self) {
        if !self.checking {
            self.password.clear();
            self.shapes.clear();
        }
    }

    /// The password to check, if there is one and nothing is being checked.
    pub fn submit(&mut self) -> Option<String> {
        if self.checking || self.password.is_empty() {
            return None;
        }
        self.checking = true;
        self.failed_at = None;
        self.wait = None;
        Some(std::mem::take(&mut self.password))
    }

    pub fn refused(&mut self, outcome: Outcome, now: Instant) {
        self.checking = false;
        self.password.clear();
        self.shapes.clear();
        match outcome {
            Outcome::Ok => {}
            Outcome::Wrong => self.failed_at = Some(now),
            Outcome::Wait(minutes) => self.wait = Some(minutes.map(|m| now + Duration::from_secs(m * 60))),
        }
    }

    /// The one plain line under the field.
    pub fn line(&self, caps: bool, now: Instant) -> Option<String> {
        if self.checking {
            return Some("Checking…".into());
        }
        match self.wait {
            Some(Some(until)) if until > now => {
                let minutes = (until - now).as_secs().div_ceil(60).max(1);
                return Some(format!("Too many tries. Try again in {minutes} min"));
            }
            Some(None) => return Some("Too many tries. Try again later".into()),
            _ => {}
        }
        if self.failed_at.is_some_and(|t| now.duration_since(t) < FAILED_FOR) {
            return Some("Wrong password".into());
        }
        caps.then(|| "Caps Lock is on".into())
    }

    /// The field's sideways offset while it shakes; None once still.
    pub fn shake(&self, now: Instant, speed: f64) -> Option<f64> {
        let t = now.duration_since(self.failed_at?).as_secs_f64() * 1000.0 * speed / SHAKE_MS;
        (speed > 0.0 && t < 1.0).then(|| 11.0 * (t * std::f64::consts::TAU * 3.0).sin() * (1.0 - t))
    }
}

/// How far a fade of `ms` that began at `since` has got, 0 to 1.
fn progress(since: Option<Instant>, ms: f64, speed: f64, now: Instant) -> f64 {
    match since {
        Some(at) if speed > 0.0 => (now.duration_since(at).as_secs_f64() * 1000.0 * speed / ms).min(1.0),
        _ => 1.0,
    }
}

// --- The session's lock ----------------------------------------------------------------

/// A drawn piece of the lock screen, and what it was drawn for.
#[derive(Clone, PartialEq, Eq, Hash)]
pub enum Piece {
    Clock { minute: i64 },
    /// The field's content; `solid` draws its pill too, where there's no glass.
    Field { shapes: Vec<u8>, solid: bool, dark: bool },
    Line(String),
}

#[derive(Default)]
pub struct LockState {
    locked: bool,
    pub manager: Option<SessionLockManagerState>,
    /// An ext-session-lock client holds the lock, with a surface per output.
    pub external: bool,
    pub surfaces: Vec<(Output, LockSurface)>,
    pub entry: Entry,
    /// By piece, output scale (bits) and whether its ink is light.
    drawn: HashMap<(Piece, u64, bool), MemoryRenderBuffer>,
    pub locked_at: Option<Instant>,
    /// Since when the lock screen has been fading away.
    pub leaving: Option<Instant>,
    pub shadow: Option<crate::shadow::Slot>,
    /// Counts locks, so an old lock's clock timer stops.
    generation: u64,
}

impl LockState {
    pub fn is_locked(&self) -> bool {
        self.locked
    }

    /// How far the clock and field are in, 0 to 1.
    pub fn entered(&self, speed: f64, now: Instant) -> f64 {
        progress(self.locked_at, IN_MS, speed, now)
    }

    /// How much of the lock screen is left while it fades away; None once gone.
    pub fn leaving_left(&mut self, speed: f64, now: Instant) -> Option<f64> {
        let t = progress(self.leaving, OUT_MS, speed, now);
        if self.leaving.is_none() || t >= 1.0 {
            if self.leaving.take().is_some() {
                self.drawn.clear();
            }
            return None;
        }
        Some(1.0 - crate::anim::ease_out_cubic(t))
    }

    /// A piece's picture at `scale`, drawn once. `light` is the ink the
    /// wallpaper behind it wants; None (not known) goes by the theme.
    pub fn piece(&mut self, piece: Piece, scale: f64, theme: &Theme, light: Option<bool>) -> Option<MemoryRenderBuffer> {
        let light = light.unwrap_or(theme.dark);
        let key = (piece, scale.to_bits(), light);
        if let Some(buf) = self.drawn.get(&key) {
            return Some(buf.clone());
        }
        // Only what is on screen now is worth keeping.
        if self.drawn.len() >= 12 {
            self.drawn.clear();
        }
        let buf = draw_piece(&key.0, scale as f32, theme, light)?;
        self.drawn.insert(key, buf.clone());
        Some(buf)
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
        self.lock.leaving = None;
        self.lock.entry = Entry::default();
        self.lock.generation += 1;
        self.switcher.close();
        // No client's picture stays on the pointer.
        self.cursor_status = smithay::input::pointer::CursorImageStatus::default_named();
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
        // The clock on the lock screen: redrawn as each minute turns.
        let generation = self.lock.generation;
        let to_next = || Duration::from_secs((60 - chrono::Local::now().timestamp() % 60).max(1) as u64);
        let _ = self.loop_handle.insert_source(Timer::from_duration(to_next()), move |_, _, state| {
            if !state.lock.locked || state.lock.generation != generation {
                return TimeoutAction::Drop;
            }
            state.request_redraw_all();
            TimeoutAction::ToDuration(to_next())
        });
    }

    fn unlock_now(&mut self) {
        tracing::info!("unlocked");
        // Our own screen fades to the desktop; a locker's surface just goes.
        self.lock.leaving = (!self.lock.external).then(Instant::now);
        self.lock.locked = false;
        self.lock.external = false;
        self.lock.surfaces.clear();
        self.lock.entry = Entry::default();
        self.ipc_event(forge_ipc::Event::Locked { locked: false });
        if let Some(top) = self.top_window() {
            self.focus_window(&top);
        }
        self.request_redraw_all();
    }

    /// A key while our own lock screen is up.
    pub fn lock_key(&mut self, sym: smithay::input::keyboard::Keysym, ch: Option<char>) {
        use smithay::input::keyboard::Keysym as K;
        if self.lock.external {
            return;
        }
        match sym {
            K::Return | K::KP_Enter => self.check_password(),
            K::BackSpace => self.lock.entry.pop(),
            K::Escape => self.lock.entry.clear(),
            _ => {
                if let Some(c) = ch.filter(|c| !c.is_control()) {
                    self.lock.entry.push(c, random_byte());
                }
            }
        }
        self.request_redraw_all();
    }

    fn check_password(&mut self) {
        let Some(password) = self.lock.entry.submit() else { return };
        let (tx, rx) = channel::<Outcome>();
        let generation = self.lock.generation;
        let _ = self.loop_handle.insert_source(rx, move |event, _, state| {
            let ChannelEvent::Msg(outcome) = event else { return };
            // An answer to an earlier lock's question counts for nothing.
            if !state.lock.locked || state.lock.generation != generation {
                return;
            }
            if outcome == Outcome::Ok {
                state.unlock_now();
                return;
            }
            state.lock.entry.refused(outcome, Instant::now());
            state.request_redraw_all();
            // Redraw once the message has gone.
            let _ = state.loop_handle.insert_source(Timer::from_duration(FAILED_FOR + Duration::from_millis(100)), |_, _, state| {
                state.request_redraw_all();
                TimeoutAction::Drop
            });
        });
        let spawned = std::thread::Builder::new().name("pam".into()).spawn(move || {
            let outcome = authenticate(&password);
            drop(password);
            let _ = tx.send(outcome);
        });
        if spawned.is_err() {
            self.lock.entry.refused(Outcome::Wrong, Instant::now());
        }
    }
}

#[cfg_attr(any(test, feature = "fake-auth"), allow(dead_code))]
fn whoami() -> String {
    std::env::var("USER").unwrap_or_else(|_| "you".into())
}

fn random_byte() -> u8 {
    let mut b = [0u8; 1];
    // SAFETY: one writable byte of the length given.
    unsafe { libc::getrandom(b.as_mut_ptr().cast(), 1, 0) };
    b[0]
}

// --- Drawing ---------------------------------------------------------------------------

fn draw_piece(piece: &Piece, s: f32, theme: &Theme, light: bool) -> Option<MemoryRenderBuffer> {
    let font = font()?;
    let (lw, lh) = match piece {
        Piece::Clock { .. } => CLOCK_SIZE,
        Piece::Field { .. } => PILL_SIZE,
        Piece::Line(_) => LINE_SIZE,
    };
    let (w, h) = ((lw as f32 * s).round() as i32, (lh as f32 * s).round() as i32);
    let mut pixmap = Pixmap::new(w as u32, h as u32)?;
    let cx = lw as f32 / 2.0;
    // Over the wallpaper, as the desktop clock: white on a dark picture, the
    // dark ink on a light one (a pale morning sky swallows white).
    let (ink, shadow) = if light {
        (Rgba(1.0, 1.0, 1.0, 0.95), Rgba(0.1, 0.12, 0.27, 0.11))
    } else {
        (Rgba(0.078, 0.188, 0.184, 1.0), Rgba(1.0, 1.0, 1.0, 0.11))
    };
    // Text over the wallpaper itself carries its own soft shadow.
    let text = |pixmap: &mut Pixmap, t: &str, cy: f32, pt: f32, c: Rgba| {
        // Three faint offsets for a soft edge (no blur to be had here).
        for dy in [1.0, 2.0, 3.5] {
            draw_text_sized(pixmap, font, t, cx, cy + dy, lw as f32, s, shadow, pt);
        }
        draw_text_sized(pixmap, font, t, cx, cy, lw as f32, s, c, pt);
    };
    match piece {
        Piece::Clock { minute } => {
            let at = chrono::DateTime::from_timestamp(minute * 60, 0)?.with_timezone(&chrono::Local);
            // The desktop clock's tracking (-0.045 em): a character at a time.
            let time = at.format("%H:%M").to_string();
            let track = -148.0 * 0.045;
            let advance = |c: char| font.metrics(c, 148.0 * s).advance_width / s;
            let mut x = cx - (time.chars().map(advance).sum::<f32>() + track * 4.0) / 2.0;
            for c in time.chars() {
                let mut one = [0; 4];
                let one: &str = c.encode_utf8(&mut one);
                for dy in [1.0, 2.0, 3.5] {
                    draw_text_sized(&mut pixmap, font, one, x + advance(c) / 2.0, 75.0 + dy, lw as f32, s, shadow, 148.0);
                }
                draw_text_sized(&mut pixmap, font, one, x + advance(c) / 2.0, 75.0, lw as f32, s, ink, 148.0);
                x += advance(c) + track;
            }
            text(&mut pixmap, &at.format("%A, %-d %B").to_string(), 170.0, 21.0, ink);
        }
        Piece::Line(line) => {
            // Small dark text over deep water needs a little glass under it.
            if !light {
                let width = line.chars().map(|c| font.metrics(c, 14.0 * s).advance_width / s).sum::<f32>() + 28.0;
                let height = (lh as f32).min(26.0);
                let under = rounded_rect(cx - width / 2.0, (lh as f32 - height) / 2.0, width, height, height / 2.0)?;
                pixmap.fill_path(&under, &paint(Rgba(0.96, 0.98, 0.98, 0.6)), FillRule::Winding, Tf::from_scale(s, s), None);
            }
            text(&mut pixmap, line, lh as f32 / 2.0, 14.0, ink)
        }
        Piece::Field { shapes, solid, dark } => {
            let tf = Tf::from_scale(s, s);
            if *solid {
                let fill = if *dark { Rgba(0.12, 0.13, 0.24, 0.86) } else { Rgba(0.96, 0.98, 0.98, 0.88) };
                pixmap.fill_path(&rounded_rect(0.0, 0.0, lw as f32, lh as f32, lh as f32 / 2.0)?, &paint(fill), FillRule::Winding, tf, None);
            }
            let ink = if *dark { Rgba(1.0, 1.0, 1.0, 0.95) } else { theme.text() };
            if shapes.is_empty() {
                let faint = ink.with_alpha(0.6);
                draw_text_sized(&mut pixmap, font, "Password", cx, lh as f32 / 2.0, lw as f32, s, faint, 15.0);
            }
            let shown = &shapes[shapes.len().saturating_sub(SHOWN)..];
            let step = 20.0;
            let x0 = cx - step * (shown.len() as f32 - 1.0) / 2.0;
            for (i, shape) in shown.iter().enumerate() {
                if let Some(path) = shape_path(*shape, x0 + step * i as f32, lh as f32 / 2.0, 6.0) {
                    pixmap.fill_path(&path, &paint(ink), FillRule::Winding, tf, None);
                }
            }
        }
    }
    let mut buffer = MemoryRenderBuffer::new(Fourcc::Abgr8888, (w, h), 1, Transform::Normal, None);
    let _ = buffer.render().draw(|mem| {
        mem.copy_from_slice(pixmap.data());
        Ok::<_, std::convert::Infallible>(vec![smithay::utils::Rectangle::from_size((w, h).into())])
    });
    Some(buffer)
}

/// Forge's small shapes, about 2`r` across, centred on (x, y): circle,
/// rounded square, triangle, diamond, four-pointed spark.
fn shape_path(shape: u8, x: f32, y: f32, r: f32) -> Option<tiny_skia::Path> {
    let mut pb = PathBuilder::new();
    match shape % SHAPES {
        0 => pb.push_circle(x, y, r * 0.92),
        1 => return rounded_rect(x - r * 0.83, y - r * 0.83, r * 1.66, r * 1.66, r * 0.4),
        2 => {
            pb.move_to(x, y - r);
            pb.line_to(x + r * 1.05, y + r * 0.82);
            pb.line_to(x - r * 1.05, y + r * 0.82);
            pb.close();
        }
        3 => {
            pb.move_to(x, y - r * 1.12);
            pb.line_to(x + r * 1.12, y);
            pb.line_to(x, y + r * 1.12);
            pb.line_to(x - r * 1.12, y);
            pb.close();
        }
        _ => {
            let r = r * 1.3;
            pb.move_to(x, y - r);
            pb.quad_to(x, y, x + r, y);
            pb.quad_to(x, y, x, y + r);
            pb.quad_to(x, y, x - r, y);
            pb.quad_to(x, y, x, y - r);
            pb.close();
        }
    }
    pb.finish()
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

#[cfg(test)]
mod tests {
    use super::*;

    fn typed(text: &str) -> Entry {
        let mut e = Entry::default();
        for (i, c) in text.chars().enumerate() {
            e.push(c, i as u8);
        }
        e
    }

    #[test]
    fn shapes_count_the_keys_and_nothing_else() {
        let mut a = Entry::default();
        let mut b = Entry::default();
        for (c, d) in "hunter2".chars().zip("aaaaaaa".chars()) {
            a.push(c, 201);
            b.push(d, 201);
        }
        assert_eq!(a.shapes, b.shapes);
        assert_eq!(a.shapes.len(), 7);
        a.pop();
        assert_eq!(a.shapes.len(), 6);
        a.clear();
        assert!(a.shapes.is_empty() && a.submit().is_none());
    }

    #[test]
    fn one_try_at_a_time() {
        let mut e = typed("forge");
        assert_eq!(e.submit().as_deref(), Some("forge"));
        e.push('x', 0);
        assert!(e.submit().is_none());
        assert_eq!(e.line(true, Instant::now()).as_deref(), Some("Checking…"));
    }

    #[test]
    fn a_wrong_password_shakes_and_says_so_for_a_while() {
        let now = Instant::now();
        let mut e = typed("nope");
        let outcome = authenticate(&e.submit().unwrap());
        assert_eq!(outcome, Outcome::Wrong);
        e.refused(outcome, now);
        assert!(e.shapes.is_empty());
        assert_eq!(e.line(true, now).as_deref(), Some("Wrong password"));
        assert!(e.shake(now + Duration::from_millis(60), 1.0).is_some_and(|x| x.abs() > 1.0));
        assert_eq!(e.shake(now + Duration::from_millis(500), 1.0), None);
        assert_eq!(e.shake(now, 0.0), None);
        assert_eq!(e.line(true, now + FAILED_FOR).as_deref(), Some("Caps Lock is on"));
        assert_eq!(e.line(false, now + FAILED_FOR), None);
    }

    #[test]
    fn faillock_says_how_long() {
        let said = ["The account is locked due to 3 failed logins.".to_string(), "(10 minutes left to unlock)".to_string()];
        assert_eq!(faillock_wait(&said), Some(Some(10)));
        assert_eq!(faillock_wait(&said[..1]), Some(None));
        assert_eq!(faillock_wait(&["Password: ".to_string()]), None);
        let now = Instant::now();
        let mut e = typed("wait");
        let outcome = authenticate(&e.submit().unwrap());
        e.refused(outcome, now);
        assert_eq!(e.line(false, now).as_deref(), Some("Too many tries. Try again in 10 min"));
        assert_eq!(e.line(false, now + Duration::from_secs(541)).as_deref(), Some("Too many tries. Try again in 1 min"));
        assert_eq!(e.line(false, now + Duration::from_secs(600)), None);
    }

    #[test]
    fn every_piece_draws_at_any_scale() {
        let theme = Theme::default();
        for s in [1.0, 1.25, 2.0] {
            for piece in [Piece::Clock { minute: 29_000_000 }, Piece::Field { shapes: (0..40).collect(), solid: true, dark: false }, Piece::Line("Wrong password".into())] {
                for light in [true, false] {
                    assert!(draw_piece(&piece, s, &theme, light).is_some());
                }
            }
        }
    }
}
