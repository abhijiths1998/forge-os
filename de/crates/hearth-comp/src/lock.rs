//! The lock screen, drawn by the compositor itself: a crashed or killed
//! shell can never unlock the session. Password checking goes through PAM
//! (service `forge-lock`, else `login`) on a thread, so the screen keeps
//! drawing while it runs.
//!
//! This is the only locker: `ext-session-lock` is not offered, so no client can
//! lock or unlock the session, and only the password here does.

use std::{
    collections::HashMap,
    time::{Duration, Instant},
};

use smithay::input::keyboard::{Keysym, xkb, xkb::compose};
use smithay::wayland::shell::wlr_layer::KeyboardInteractivity;
use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{
            element::{
                Kind,
                memory::{MemoryRenderBuffer, MemoryRenderBufferRenderElement},
            },
            gles::GlesRenderer,
        },
    },
    output::Output,
    reexports::{
        calloop::{
            channel::{Event as ChannelEvent, channel},
            timer::{TimeoutAction, Timer},
        },
        wayland_server::backend::ObjectId,
    },
    utils::{Logical, Point, Rectangle, SERIAL_COUNTER, Size, Transform},
};
use zeroize::{Zeroize, Zeroizing};

use crate::{
    focus::KbFocus,
    contrast,
    glass::{Glass, Look, Pane, Part},
    greeter,
    lockview::{self, Art, Field, Hit, Item, Login, SHAPES, View},
    material::Thickness,
    render::ForgeElement,
    state::Forge,
};

/// How long the lock screen takes to come in and to go, and a wrong
/// password's shake (theme.json `animations` scales them).
const IN_MS: f64 = 240.0;
const OUT_MS: f64 = 260.0;
const SHAKE_MS: f64 = 400.0;

/// A key or a click shows the field; left alone it goes again, and the
/// screen is the clock alone.
const AWAKE_FOR: Duration = Duration::from_secs(30);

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
    let service = if std::path::Path::new("/etc/pam.d/forge-lock").exists() { "forge-lock" } else { "login" };
    match crate::pam::check(service, &whoami(), password) {
        Ok(()) => Outcome::Ok,
        Err(said) => faillock_wait(&said).map_or(Outcome::Wrong, Outcome::Wait),
    }
}

/// While a password is in this program's memory, no core dump of it is made
/// (nor can it be attached to); otherwise crashes can be looked into as ever.
fn guard_secret(held: bool) {
    // SAFETY: a setting of this process.
    unsafe { libc::prctl(libc::PR_SET_DUMPABLE, libc::c_ulong::from(!held)) };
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
    password: Zeroizing<String>,
    /// One per character, picked at random: they say nothing about it.
    pub shapes: Vec<u8>,
    pub checking: bool,
    failed_at: Option<Instant>,
    /// faillock's refusal, until when (None: it didn't say).
    wait: Option<Option<Instant>>,
}

/// Characters a password can be.
const LONGEST: usize = 256;

impl Entry {
    pub fn push(&mut self, c: char, random: u8) {
        if !self.checking && self.shapes.len() < LONGEST {
            // Room for all of it at once: growing would leave copies behind.
            if self.password.capacity() < 4 * LONGEST {
                let mut room = Zeroizing::new(String::with_capacity(4 * LONGEST));
                room.push_str(&self.password);
                self.password = room;
            }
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
            self.password.zeroize();
            self.shapes.clear();
        }
    }

    /// What was typed, for an answer PAM lets be seen.
    pub fn visible(&self) -> &str {
        &self.password
    }

    /// Everything as new: another person, another question.
    pub fn reset(&mut self) {
        *self = Entry::default();
    }

    /// What was typed, even nothing, and the field is being checked (the
    /// login screen; the lock screen goes by `submit`).
    pub fn take(&mut self) -> Zeroizing<String> {
        self.checking = true;
        self.failed_at = None;
        self.wait = None;
        self.shapes.clear();
        std::mem::take(&mut self.password)
    }

    /// A key was pressed: "Wrong password" has been read.
    pub fn read(&mut self) {
        self.failed_at = None;
    }

    /// A password is here, or on its way to PAM.
    pub fn holds_secret(&self) -> bool {
        self.checking || !self.password.is_empty()
    }

    /// The password to check, if there is one and nothing is being checked.
    pub fn submit(&mut self) -> Option<Zeroizing<String>> {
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
        self.password.zeroize();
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
        // Stays until the next key.
        if self.failed_at.is_some() {
            // Caps Lock is the likeliest reason, so it is said beside it.
            return Some(if caps { "Wrong password · Caps Lock is on" } else { "Wrong password" }.into());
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

// --- Dead keys and Compose -------------------------------------------------------------

/// A key's symbol alone says nothing for a dead key: "^" on a German keyboard,
/// "´", the quotes of us-intl. A password with one would be impossible to type.
pub struct Composer(Option<compose::State>);

impl Default for Composer {
    fn default() -> Composer {
        let context = xkb::Context::new(xkb::CONTEXT_NO_FLAGS);
        // The login screen has no locale of its own; this table is every
        // Latin locale's.
        let table = compose::Table::new_from_locale(&context, "en_US.UTF-8".as_ref(), compose::COMPILE_NO_FLAGS);
        if table.is_err() {
            tracing::warn!("no Compose table: dead keys type nothing");
        }
        Composer(table.ok().map(|t| compose::State::new(&t, compose::STATE_NO_FLAGS)))
    }
}

impl Composer {
    /// What a key press types: None while a sequence is under way (and for one
    /// that leads nowhere), else the key with its character.
    pub fn feed(&mut self, sym: Keysym, ch: Option<char>) -> Option<(Keysym, Option<char>)> {
        let Some(state) = self.0.as_mut() else { return Some((sym, ch)) };
        // Shift and the like leave a sequence as it is.
        if state.feed(sym) == compose::FeedResult::Ignored {
            return Some((sym, ch));
        }
        match state.status() {
            compose::Status::Composing => None,
            compose::Status::Composed => {
                let ch = state.utf8().and_then(|s| s.chars().next());
                state.reset();
                Some((sym, ch))
            }
            compose::Status::Cancelled => {
                state.reset();
                None
            }
            compose::Status::Nothing => Some((sym, ch)),
        }
    }
}

// --- The session's lock ----------------------------------------------------------------

#[derive(Default)]
pub struct LockState {
    locked: bool,
    pub entry: Entry,
    /// By picture, which of its kind on the screen, and output scale (bits).
    drawn: HashMap<(Art, u16, u64, (u32, u32)), Picture>,
    pub locked_at: Option<Instant>,
    /// Since when the lock screen has been fading away.
    pub leaving: Option<Instant>,
    /// One for each pane of glass.
    shadows: Vec<Option<crate::shadow::Slot>>,
    /// Counts locks, so an old lock's clock timer stops.
    generation: u64,
    /// The last key or click (the field shows for a while after it).
    woken: Option<Instant>,
    /// Percent, read when locking and as each minute turns.
    battery: Option<u8>,
    /// The locked account's name.
    name: String,
    /// Made at the first key.
    composer: Option<Composer>,
}

/// The first battery's charge.
fn battery() -> Option<u8> {
    std::fs::read_dir("/sys/class/power_supply").ok()?.flatten().find_map(|d| {
        d.file_name().to_string_lossy().starts_with("BAT").then(|| std::fs::read_to_string(d.path().join("capacity")).ok()?.trim().parse().ok())?
    })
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

    /// Something is typed, being checked or said, or a key was just pressed.
    fn awake(&self, now: Instant) -> bool {
        self.entry.checking
            || !self.entry.shapes.is_empty()
            || self.entry.line(false, now).is_some()
            || self.woken.is_some_and(|t| now.duration_since(t) < AWAKE_FOR)
    }

    /// A piece's picture at `scale`, drawn once.
    fn picture(&mut self, art: &Art, size: (f64, f64), nth: u16, scale: f64) -> Option<Picture> {
        // The size too: the same fill is drawn at another size for another line
        // or screen.
        let key = (art.clone(), nth, scale.to_bits(), (size.0.round() as u32, size.1.round() as u32));
        if let Some(picture) = self.drawn.get(&key) {
            return Some(picture.clone());
        }
        // Only what is on screen now is worth keeping.
        if self.drawn.len() >= 64 {
            self.drawn.clear();
        }
        let pixmap = lockview::paint_art(art, size, scale as f32)?;
        let (w, h) = (pixmap.width() as i32, pixmap.height() as i32);
        let mut buffer = MemoryRenderBuffer::new(Fourcc::Abgr8888, (w, h), 1, Transform::Normal, None);
        let _ = buffer.render().draw(|mem| {
            mem.copy_from_slice(pixmap.data());
            Ok::<_, std::convert::Infallible>(vec![smithay::utils::Rectangle::from_size((w, h).into())])
        });
        let picture = Picture { buffer, pixels: (w, h) };
        self.drawn.insert(key, picture.clone());
        Some(picture)
    }
}

/// A drawn piece, and the pixels it has.
#[derive(Clone)]
struct Picture {
    buffer: MemoryRenderBuffer,
    pixels: (i32, i32),
}

impl Forge {
    /// Lock now, with Forge's own lock screen.
    pub fn lock_screen(&mut self) {
        if self.lock.locked {
            return;
        }
        tracing::info!("locking");
        self.lock.locked = true;
        self.tell_broker(touchstone::ipc::Request::Locked(true));
        self.lock.locked_at = Some(Instant::now());
        self.lock.leaving = None;
        self.lock.entry = Entry::default();
        self.lock.composer = None;
        self.lock.woken = None;
        self.lock.battery = battery();
        // SAFETY: getuid has no preconditions.
        self.lock.name = crate::greeter::people::by_uid(unsafe { libc::getuid() }).map(|p| p.name).unwrap_or_else(whoami);
        self.lock.generation += 1;
        // Keys, buttons and drags in progress are let go: a grab would keep
        // the pointer on its window behind the lock.
        self.reset_input();
        // No client's picture stays on the pointer.
        self.cursor_status = smithay::input::pointer::CursorImageStatus::default_named();
        // Nothing keeps the keyboard or pointer while locked.
        let keyboard = self.seat.get_keyboard().unwrap();
        keyboard.set_focus(self, None, SERIAL_COUNTER.next_serial());
        self.update_idle_inhibit();
        let pointer = self.seat.get_pointer().unwrap();
        let loc = pointer.current_location();
        pointer.motion(
            self,
            None,
            &smithay::input::pointer::MotionEvent { location: loc, serial: SERIAL_COUNTER.next_serial(), time: 0 },
        );
        pointer.frame(self);
        self.ipc_event(forge_ipc::Event::Locked { locked: true });
        crate::input::sound("lock");
        self.request_redraw_all();
        // The clock on the lock screen: redrawn as each minute turns.
        let generation = self.lock.generation;
        let to_next = || Duration::from_secs((60 - chrono::Local::now().timestamp() % 60).max(1) as u64);
        let _ = self.loop_handle.insert_source(Timer::from_duration(to_next()), move |_, _, state| {
            if !state.lock.locked || state.lock.generation != generation {
                return TimeoutAction::Drop;
            }
            state.lock.battery = battery();
            state.request_redraw_all();
            TimeoutAction::ToDuration(to_next())
        });
    }

    fn unlock_now(&mut self) {
        tracing::info!("unlocked");
        // The lock screen fades to the desktop.
        self.lock.leaving = Some(Instant::now());
        self.lock.locked = false;
        self.update_idle_inhibit();
        self.lock.entry = Entry::default();
        guard_secret(false);
        self.tell_broker(touchstone::ipc::Request::Locked(false));
        self.ipc_event(forge_ipc::Event::Locked { locked: false });
        crate::input::sound("unlock");
        if let Some(top) = self.top_window() {
            self.focus_window(&top);
        }
        // A launcher or the like that appeared behind the lock takes over.
        self.focus_exclusive_layer();
        self.request_redraw_all();
    }

    /// Gives a surface the keyboard: nothing gets it while locked, not even a
    /// window or layer that appears then.
    pub fn give_keyboard(&mut self, focus: Option<KbFocus>) {
        let focus = focus.filter(|_| !self.lock.locked);
        // Nothing takes the keyboard from the permission question.
        let question = self
            .question()
            .filter(|l| l.cached_state().keyboard_interactivity != KeyboardInteractivity::None)
            .map(|l| KbFocus::from(l.wl_surface().clone()));
        let focus = question.or(focus);
        let keyboard = self.seat.get_keyboard().unwrap();
        keyboard.set_focus(self, focus, SERIAL_COUNTER.next_serial());
    }

    /// A key while the lock screen is up.
    pub fn lock_key(&mut self, sym: smithay::input::keyboard::Keysym, ch: Option<char>) {
        use smithay::input::keyboard::Keysym as K;
        let Some((sym, ch)) = self.lock.composer.get_or_insert_default().feed(sym, ch) else { return };
        if self.greeter.is_some() {
            self.greeter_key(sym, ch);
            return;
        }
        self.lock_wake();
        self.lock.entry.read();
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
        guard_secret(self.lock.entry.holds_secret());
        self.request_redraw_all();
    }

    /// Shows the field, and hides it again after a while without a key.
    fn lock_wake(&mut self) {
        self.lock.woken = Some(Instant::now());
        let _ = self.loop_handle.insert_source(Timer::from_duration(AWAKE_FOR + Duration::from_millis(100)), |_, _, state| {
            if state.lock.locked {
                state.request_redraw_all();
            }
            TimeoutAction::Drop
        });
    }

    /// A left click while the screen is locked.
    pub fn lock_click(&mut self) {
        let Some(pointer) = self.seat.get_pointer() else { return };
        let at = pointer.current_location();
        let Some(output) = self.space.outputs().find(|o| self.space.output_geometry(o).is_some_and(|g| g.to_f64().contains(at))).cloned() else {
            return;
        };
        let Some(geo) = self.space.output_geometry(&output) else { return };
        let view = self.lock_view(&output);
        let local = at - geo.loc.to_f64();
        let hit = lockview::scene(&view, &|_| true).hit(local.x, local.y);
        if self.greeter.is_some() {
            if let Some(hit) = hit {
                self.greeter_click(hit);
            }
            return;
        }
        self.lock_wake();
        if hit == Some(Hit::Go) {
            self.check_password();
        }
        self.request_redraw_all();
    }

    /// What `output`'s lock or login screen shows now.
    fn lock_view(&mut self, output: &Output) -> View {
        let now = Instant::now();
        let theme = self.theme.theme.clone();
        let speed = theme.animations as f64;
        let mode = output.current_mode().map(|m| m.size).unwrap_or_default();
        let scale = output.current_scale().fractional_scale();
        let size = (mode.w as f64 / scale, mode.h as f64 / scale);
        let keyboard = self.seat.get_keyboard();
        let caps = keyboard.as_ref().is_some_and(|k| k.modifier_state().caps_lock);
        let index = keyboard
            .map(|k| k.with_xkb_state(self, |ctx| ctx.xkb().lock().map(|x| x.active_layout().0).unwrap_or(0)))
            .unwrap_or(0) as usize;
        let layouts: Vec<&str> = self.config.input.keyboard_layout.split(',').filter(|l| !l.is_empty()).collect();
        let layout = layouts.get(index).or(layouts.first()).copied().unwrap_or("us").to_uppercase();
        let chip = self.lock.battery.map_or(layout.clone(), |b| format!("{layout} · {b} %"));
        let shake = self.lock.entry.shake(now, speed).unwrap_or(0.0);
        let pointer = self.seat.get_pointer().map(|p| p.current_location());
        let local = pointer
            .zip(self.space.output_geometry(output))
            .filter(|(at, g)| g.to_f64().contains(*at))
            .map(|(at, g)| at - g.loc.to_f64());

        let mut view = View {
            size,
            dark: theme.dark,
            accent: theme.accent,
            text: theme.text(),
            minute: chrono::Local::now().timestamp() / 60,
            h24: self.config.panel.clock_24h,
            name: self.lock.name.clone(),
            shake,
            chip,
            ..View::default()
        };
        let entry = &self.lock.entry;
        let shapes = entry.shapes.clone();
        match self.greeter.as_deref() {
            None => {
                if self.lock.awake(now) {
                    view.field = Some(Field { shapes, visible: None, placeholder: "Password".into() });
                    view.line = entry.line(caps, now);
                }
            }
            Some(g) => {
                let secret = g.prompt.as_ref().is_none_or(|p| p.1);
                let placeholder = g.prompt.as_ref().filter(|p| !p.0.is_empty()).map_or_else(|| "Password".into(), |p| p.0.clone());
                view.field = Some(Field { shapes, visible: (!secret).then(|| entry.visible().to_string()), placeholder });
                view.line = greeter::line(g, entry, caps, now);
                view.login = Some(Login {
                    people: g.people.iter().map(|p| p.name.clone()).collect(),
                    person_at: g.person_glide.at(now, speed),
                    person: g.person,
                    sessions: g.sessions.iter().map(|s| s.name.clone()).collect(),
                    session_at: g.session_glide.at(now, speed),
                    power: g.power_labels(),
                    focus: g.focus,
                });
            }
        }
        // Hover, by where the buttons are with none hovered.
        view.hover = local.and_then(|at| lockview::scene(&view, &|_| true).hit(at.x, at.y));
        view
    }

    /// Something on the lock screen is mid-way: draw again.
    pub fn lock_moving(&self, now: Instant) -> bool {
        let speed = self.theme.theme.animations as f64;
        self.lock.entered(speed, now) < 1.0
            || self.lock.entry.shake(now, speed).is_some()
            || self.greeter.as_ref().is_some_and(|g| g.person_glide.moving(now, speed) || g.session_glide.moving(now, speed))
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
            crate::input::sound("refused");
            guard_secret(false);
            state.request_redraw_all();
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

fn whoami() -> String {
    std::env::var("USER").unwrap_or_else(|_| "you".into())
}

pub fn random_byte() -> u8 {
    let mut b = [0u8; 1];
    // SAFETY: one writable byte of the length given.
    unsafe { libc::getrandom(b.as_mut_ptr().cast(), 1, 0) };
    b[0]
}

// --- Drawing ---------------------------------------------------------------------------

/// The lock or login screen on `output`, front to back: `ui` is how far the
/// clock and field are in, `whole` how opaque all of it is (less than 1 only
/// as it leaves). The wallpaper and what is under it are render.rs's.
pub fn layers(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>, ui: f64, whole: f32) -> Vec<ForgeElement> {
    let mut out = Vec::new();
    let Some(mode) = output.current_mode().map(|m| m.size) else { return out };
    let scale = output.current_scale().fractional_scale();
    let theme = state.theme.theme.clone();
    let now = Instant::now();
    let software = state.greeter.as_ref().is_some_and(|g| g.software);
    // The processor can't blur and bend for every frame: plain panes.
    let glass = glass.filter(|_| !software);
    let alpha = ui as f32 * whole;
    let rise = (1.0 - ui) * 10.0;
    let look = state.glass_look();
    let shadows = state.config.effects.shadows && look != Look::Plain;
    let mut view = state.lock_view(output);
    let grid = state.wallpaper.grid((mode.w, mode.h), now);
    let (width, height) = view.size;
    // Without the picture's grid, the scheme's guess.
    (view.clock_light, view.name_light) = (theme.dark, theme.dark);
    if let Some(grid) = &grid {
        lockview::choose_inks(&mut view, grid);
    }
    let fallback = theme.dark;
    // For the line under the field.
    let light = |r: lockview::Rect| {
        let (x, y, w, h) = (r.x / width, r.y / height, r.w / width, r.h / height);
        grid.as_ref()
            .and_then(|g| lockview::behind_at(g, x, y, w, h, 4.5))
            .map_or(fallback, |behind| contrast::light_ink(&[behind]))
    };
    let scene = lockview::scene(&view, &light);
    let mut panes = 0;
    let mut kinds: HashMap<Art, u16> = HashMap::new();
    for item in scene.items {
        let at = item.at();
        // The veil stays put; everything else comes in from a little below.
        let still = matches!(&item, Item::Art { art: Art::Veil { .. }, .. });
        let y = if still { at.y } else { at.y + rise };
        let alpha = if still { whole } else { alpha };
        match item {
            Item::Art { art, .. } => {
                let nth = kinds.entry(art.clone()).or_default();
                let n = *nth;
                *nth += 1;
                if let Some(buf) = state.lock.picture(&art, (at.w, at.h), n, scale) {
                    push_art(renderer, &mut out, &buf, (at.x, y), (at.w, at.h), scale, alpha);
                }
            }
            Item::Glass { radius, .. } => {
                let rect = Rectangle::<f64, Logical>::new((at.x, y).into(), (at.w, at.h).into());
                if let Some(g) = glass {
                    let pane = Pane {
                        rect: rect.to_physical(scale).to_i32_round(),
                        radii: [(radius * scale) as f32; 4],
                        thickness: Thickness::Thick,
                        alpha,
                        focused: true,
                        rim: 1.0,
                        part: Part::Whole,
                        live: false,
                        floor: 0.0,
                    };
                    out.extend(g.pane(renderer, &ObjectId::null(), panes, pane, &theme));
                    if let Some(shader) = crate::render::shadow_program(state, renderer).filter(|_| shadows) {
                        if state.lock.shadows.len() <= panes {
                            state.lock.shadows.resize_with(panes + 1, || None);
                        }
                        let e = crate::shadow::element(&mut state.lock.shadows[panes], &shader, rect.to_i32_round(), radius as f32, look.shadow(Thickness::Thick), true, alpha);
                        out.push(ForgeElement::Shadow(e));
                    }
                } else {
                    let fill = if theme.dark { [31, 33, 61, 219] } else { [245, 250, 250, 225] };
                    let art = Art::Fill { radius: (radius * 100.0) as u32, ink: fill };
                    if let Some(buf) = state.lock.picture(&art, (at.w, at.h), panes as u16, scale) {
                        push_art(renderer, &mut out, &buf, (at.x, y), (at.w, at.h), scale, alpha);
                    }
                }
                panes += 1;
            }
        }
    }
    out
}

fn push_art(renderer: &mut GlesRenderer, out: &mut Vec<ForgeElement>, picture: &Picture, at: (f64, f64), size: (f64, f64), scale: f64, alpha: f32) {
    let at = Point::<f64, Logical>::from(at).to_physical(scale);
    let size: Size<i32, Logical> = (size.0.round() as i32, size.1.round() as i32).into();
    // The whole picture: left out, only its first `size` pixels are shown,
    // which at any scale but 1 is a corner of it.
    let whole = Rectangle::<f64, Logical>::from_size((picture.pixels.0 as f64, picture.pixels.1 as f64).into());
    if let Ok(e) = MemoryRenderBufferRenderElement::from_buffer(renderer, at.to_i32_round::<i32>().to_f64(), &picture.buffer, Some(alpha), Some(whole), Some(size), Kind::Unspecified) {
        out.push(ForgeElement::Bar(e));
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
        assert_eq!(e.submit().as_deref().map(String::as_str), Some("forge"));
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
        assert_eq!(e.line(true, now).as_deref(), Some("Wrong password · Caps Lock is on"));
        assert_eq!(e.line(false, now).as_deref(), Some("Wrong password"));
        assert!(e.shake(now + Duration::from_millis(60), 1.0).is_some_and(|x| x.abs() > 1.0));
        assert_eq!(e.shake(now + Duration::from_millis(500), 1.0), None);
        assert_eq!(e.shake(now, 0.0), None);
        // It stays, however long, until the next key.
        let later = now + Duration::from_secs(3600);
        assert_eq!(e.line(false, later).as_deref(), Some("Wrong password"));
        e.read();
        assert_eq!(e.line(true, later).as_deref(), Some("Caps Lock is on"));
        assert_eq!(e.line(false, later), None);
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
    fn what_is_typed_never_moves() {
        let mut e = typed("a");
        let at = e.visible().as_ptr();
        for _ in 0..300 {
            e.push('🦀', 0);
        }
        assert_eq!((e.visible().as_ptr(), e.shapes.len()), (at, LONGEST), "grown once, then never again");
    }

    // --- What the lock holds to, whatever it looks like ----------------------------
    //
    // Only the right password opens it; an answer to an earlier lock's question
    // counts for nothing; a key or a click shows the field and no more. That no
    // client can lift it or get the keyboard or pointer behind it, and the idle
    // and lid paths, are in sandbox_tests.rs.

    use smithay::reexports::{calloop::EventLoop, wayland_server::Display};

    fn locked() -> (EventLoop<'static, Forge>, Forge) {
        let mut event_loop = EventLoop::try_new().unwrap();
        let display = Display::new().unwrap();
        let mut state = Forge::new(&mut event_loop, display, true);
        state.lock_screen();
        (event_loop, state)
    }

    fn enter(state: &mut Forge, text: &str) {
        use smithay::input::keyboard::Keysym as K;
        for c in text.chars() {
            state.lock_key(K::a, Some(c));
        }
        state.lock_key(K::Return, None);
    }

    fn answered(event_loop: &mut EventLoop<'static, Forge>, state: &mut Forge) {
        let from = Instant::now();
        while state.lock.entry.checking && state.lock.is_locked() {
            event_loop.dispatch(Some(Duration::from_millis(5)), state).unwrap();
            assert!(from.elapsed() < Duration::from_secs(5), "no answer");
        }
    }

    #[test]
    fn only_the_right_password_unlocks() {
        let (mut event_loop, mut state) = locked();
        for wrong in ["nope", "wait", "forge ", ""] {
            enter(&mut state, wrong);
            answered(&mut event_loop, &mut state);
            assert!(state.lock.is_locked(), "{wrong:?}");
        }
        state.lock.entry.reset();
        enter(&mut state, "forge");
        assert!(state.lock.is_locked(), "not before PAM has answered");
        answered(&mut event_loop, &mut state);
        assert!(!state.lock.is_locked());
    }

    #[test]
    fn an_earlier_lock_s_answer_counts_for_nothing() {
        let (mut event_loop, mut state) = locked();
        enter(&mut state, "forge");
        // The session was locked afresh while PAM was thinking.
        state.lock.generation += 1;
        for _ in 0..40 {
            event_loop.dispatch(Some(Duration::from_millis(5)), &mut state).unwrap();
        }
        assert!(state.lock.is_locked());
    }

    #[test]
    fn dead_keys_type_their_character() {
        use smithay::input::keyboard::Keysym as K;
        let (_event_loop, mut state) = locked();
        let mut press = |sym: K| state.lock_key(sym, sym.key_char());
        // German "^" alone, "é", and a sequence given up.
        press(K::dead_circumflex);
        press(K::space);
        press(K::dead_acute);
        press(K::Shift_L);
        press(K::e);
        press(K::dead_acute);
        press(K::Escape);
        press(K::x);
        assert_eq!(state.lock.entry.visible(), "^\u{e9}x");
    }

    #[test]
    fn at_rest_until_a_key() {
        let (_event_loop, mut state) = locked();
        let now = Instant::now();
        assert!(!state.lock.awake(now));
        state.lock_key(smithay::input::keyboard::Keysym::Shift_L, None);
        assert!(state.lock.awake(now));
        assert!(!state.lock.awake(now + AWAKE_FOR * 2));
        // The first character is not lost to the waking.
        state.lock_key(smithay::input::keyboard::Keysym::a, Some('a'));
        assert!(state.lock.awake(now + AWAKE_FOR * 2) && state.lock.entry.shapes.len() == 1);
    }
}
