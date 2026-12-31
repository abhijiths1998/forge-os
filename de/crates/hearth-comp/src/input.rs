//! Keyboard and pointer: the lock screen first, then the alt-tab switcher,
//! Forge's key bindings (forge.toml [keybinds]), clicks on the title bars
//! and window edges it draws, and everything else to the client under the
//! pointer or with the keyboard. Games get pointer locks and raw motion.

use std::time::{Duration, Instant};

use forge_ipc::{Binding, Request, ShellAction};
use smithay::{
    backend::input::{
        Keycode,
        AbsolutePositionEvent, Axis, AxisSource, ButtonState, Event, InputBackend, InputEvent, KeyState,
        KeyboardKeyEvent, PointerAxisEvent, PointerButtonEvent, PointerMotionEvent,
    },
    desktop::{WindowSurfaceType, layer_map_for_output},
    input::{
        keyboard::{FilterResult, Keysym, ModifiersState, XkbConfig, xkb},
        pointer::{AxisFrame, ButtonEvent, MotionEvent, RelativeMotionEvent},
    },
    reexports::{
        calloop::timer::{TimeoutAction, Timer},
        wayland_server::{protocol::wl_surface::WlSurface},
    },
    utils::{Logical, Point, SERIAL_COUNTER},
    wayland::{
        compositor::get_parent,
        pointer_constraints::{PointerConstraint, with_pointer_constraint},
        shell::wlr_layer::KeyboardInteractivity,
    },
};

use crate::{deco::Button, grabs, state::Forge, wm::Hit};

const BTN_LEFT: u32 = 0x110;
const BTN_RIGHT: u32 = 0x111;
const DOUBLE_CLICK: Duration = Duration::from_millis(400);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct Mods {
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
    pub logo: bool,
}

impl Mods {
    fn of(m: &ModifiersState) -> Self {
        Mods { ctrl: m.ctrl, alt: m.alt, shift: m.shift, logo: m.logo }
    }
}

#[derive(Clone, Debug)]
pub struct KeyBind {
    pub mods: Mods,
    pub sym: Keysym,
    pub action: Binding,
}

/// "Super+Shift+S" → modifiers and the key (case-insensitive name).
pub fn parse_combo(s: &str) -> Option<(Mods, Keysym)> {
    let mut mods = Mods::default();
    let mut key = None;
    for part in s.split('+').map(str::trim).filter(|p| !p.is_empty()) {
        match part.to_ascii_lowercase().as_str() {
            "super" | "logo" | "mod4" | "win" | "meta" => mods.logo = true,
            "ctrl" | "control" => mods.ctrl = true,
            "alt" | "mod1" => mods.alt = true,
            "shift" => mods.shift = true,
            _ => {
                let sym = xkb::keysym_from_name(part, xkb::KEYSYM_CASE_INSENSITIVE);
                if sym.raw() == 0 {
                    return None;
                }
                key = Some(Keysym::from(lower(sym.raw())));
            }
        }
    }
    Some((mods, key?))
}

pub fn xkb_config(input: &forge_ipc::config::Input) -> XkbConfig<'_> {
    XkbConfig {
        layout: &input.keyboard_layout,
        variant: &input.keyboard_variant,
        options: (!input.keyboard_options.is_empty()).then(|| input.keyboard_options.clone()),
        ..Default::default()
    }
}

/// What a key did, decided inside the keyboard filter, acted on after.
enum Act {
    Bind(Binding),
    Quit,
    Vt(i32),
    Daemon(Request),
    Switcher { reverse: bool },
    Lock(Keysym, Option<char>),
    PowerButton,
    /// Kept back for the launcher that is still opening.
    Hold(Keycode, KeyState),
    /// The release of a press taken for ourselves, and what it runs.
    Up(Option<String>),
}

/// Keys typed between asking the shell for the launcher and its search box
/// being there: kept, then given to whoever has the keyboard. Without this
/// the first letters after Super land in the window behind.
#[derive(Default)]
pub struct Held {
    since: Option<Instant>,
    keys: Vec<(Keycode, KeyState, u32)>,
    /// A frame of the launcher has arrived; they go out in a moment.
    due: bool,
}

/// A shell that never shows the launcher gets them anyway after this.
const HOLD: Duration = Duration::from_millis(700);
/// Time for the box to take the keyboard after its first frame.
const SETTLE: Duration = Duration::from_millis(40);
const MAX_HELD: usize = 64;

impl Held {
    pub fn active(&self) -> bool {
        self.since.is_some_and(|t| t.elapsed() < HOLD)
    }

    fn keeps(&self, code: Keycode, state: KeyState, sym: Keysym) -> bool {
        if !self.active() || self.keys.len() >= MAX_HELD {
            return false;
        }
        match state {
            // Modifiers keep their own state; Escape must never wait.
            KeyState::Pressed => !sym.is_modifier_key() && sym != Keysym::Escape,
            // A release follows its press.
            KeyState::Released => self.keys.iter().any(|k| k.0 == code && k.1 == KeyState::Pressed),
        }
    }
}

impl Forge {
    pub fn rebuild_keybinds(&mut self) {
        let mut out = Vec::new();
        for forge_ipc::config::Keybind { combo, action } in &self.config.keybinds {
            match (parse_combo(combo), Binding::parse(action)) {
                (Some((mods, sym)), Some(action)) => out.push(KeyBind { mods, sym, action }),
                _ => tracing::warn!("ignoring key binding {combo} = {action}"),
            }
        }
        self.keybinds = out;
    }

    pub fn apply_input_config(&mut self) {
        let input = self.config.input.clone();
        let keyboard = self.seat.get_keyboard().unwrap();
        if let Err(e) = keyboard.set_xkb_config(self, xkb_config(&input)) {
            tracing::warn!("keyboard layout {}: {e:?}", input.keyboard_layout);
        }
        keyboard.change_repeat_info(input.repeat_rate as i32, input.repeat_delay as i32);
        if let Some(udev) = self.udev.as_mut() {
            udev.configure_devices(&input);
        }
    }

    /// Lets go of every key and button we think is held, and drops any drag:
    /// their releases may have gone to another VT, or come before a sleep.
    pub fn reset_input(&mut self) {
        self.super_alone = false;
        self.held = Held::default();
        self.switcher.close();
        // A talk key whose release we may never see.
        for (_, up) in std::mem::take(&mut self.swallowed) {
            if let Some(c) = up {
                self.spawn(&c);
            }
        }
        let time = self.start_time.elapsed().as_millis() as u32;
        if let Some(keyboard) = self.seat.get_keyboard() {
            for code in keyboard.pressed_keys() {
                keyboard.input(self, code, KeyState::Released, SERIAL_COUNTER.next_serial(), time, |_, _, _| FilterResult::<()>::Forward);
            }
        }
        if let Some(pointer) = self.seat.get_pointer() {
            for button in std::mem::take(&mut self.buttons_down) {
                let serial = SERIAL_COUNTER.next_serial();
                pointer.button(self, &ButtonEvent { button, state: ButtonState::Released, serial, time });
            }
            pointer.unset_grab(self, SERIAL_COUNTER.next_serial(), time);
            pointer.frame(self);
        }
        self.request_redraw_all();
    }

    pub fn process_input_event<I: InputBackend>(&mut self, event: InputEvent<I>) {
        let activity = !matches!(event, InputEvent::DeviceAdded { .. } | InputEvent::DeviceRemoved { .. });
        if activity {
            self.notify_activity();
            self.wake_screens();
        }
        match event {
            InputEvent::Keyboard { event } => self.on_key(event.key_code(), event.state(), event.time_msec()),
            InputEvent::PointerMotionAbsolute { event } => {
                let Some(output) = self.output.as_ref() else { return };
                let geo = self.space.output_geometry(output).unwrap_or_default();
                let pos = event.position_transformed(geo.size) + geo.loc.to_f64();
                self.pointer_to(pos, event.time_msec());
            }
            InputEvent::PointerMotion { event } => {
                let pointer = self.seat.get_pointer().unwrap();
                let current = pointer.current_location();
                let delta = event.delta();
                // A game that locked the pointer gets raw motion only.
                let mut locked = false;
                let mut confined = false;
                if let Some(surface) = pointer.current_focus() {
                    with_pointer_constraint(&surface, &pointer, |c| match c {
                        Some(c) if c.is_active() => match &*c {
                            PointerConstraint::Locked(_) => locked = true,
                            PointerConstraint::Confined(_) => confined = true,
                        },
                        _ => {}
                    });
                }
                pointer.relative_motion(
                    self,
                    pointer.current_focus().map(|s| (s, self.surface_origin(&pointer.current_focus().unwrap()))),
                    &RelativeMotionEvent { delta, delta_unaccel: event.delta_unaccel(), utime: event.time() },
                );
                if locked {
                    pointer.frame(self);
                    return;
                }
                let mut pos = current + delta;
                // Keep it on some screen.
                let on_screen = self.space.outputs().any(|o| self.space.output_geometry(o).is_some_and(|g| g.to_f64().contains(pos)));
                if !on_screen {
                    if let Some(geo) = self
                        .space
                        .outputs()
                        .find(|o| self.space.output_geometry(o).is_some_and(|g| g.to_f64().contains(current)))
                        .and_then(|o| self.space.output_geometry(o))
                    {
                        let geo = geo.to_f64();
                        pos.x = pos.x.clamp(geo.loc.x, geo.loc.x + geo.size.w - 1.0);
                        pos.y = pos.y.clamp(geo.loc.y, geo.loc.y + geo.size.h - 1.0);
                    }
                }
                if confined {
                    // Confined: stay inside the focused window's content.
                    if let Some(w) = pointer.current_focus().and_then(|s| self.window_for(&s)) {
                        if let Some(loc) = self.space.element_location(&w) {
                            let size = w.geometry().size;
                            pos.x = pos.x.clamp(loc.x as f64, (loc.x + size.w) as f64 - 1.0);
                            pos.y = pos.y.clamp(loc.y as f64, (loc.y + size.h) as f64 - 1.0);
                        }
                    }
                }
                self.pointer_to(pos, event.time_msec());
            }
            InputEvent::PointerButton { event } => self.on_button(event.button_code(), event.state(), event.time_msec()),
            InputEvent::PointerAxis { event } => {
                if self.lock.is_locked() {
                    return;
                }
                let source = event.source();
                let amount = |axis| event.amount(axis).unwrap_or_else(|| event.amount_v120(axis).unwrap_or(0.0) * 15.0 / 120.0);
                let mut frame = AxisFrame::new(event.time_msec()).source(source);
                for axis in [Axis::Horizontal, Axis::Vertical] {
                    let value = amount(axis);
                    if value != 0.0 {
                        frame = frame.value(axis, value);
                        if let Some(v120) = event.amount_v120(axis) {
                            frame = frame.v120(axis, v120 as i32);
                        }
                    }
                    if source == AxisSource::Finger && event.amount(axis) == Some(0.0) {
                        frame = frame.stop(axis);
                    }
                }
                let pointer = self.seat.get_pointer().unwrap();
                if matches!(self.under(pointer.current_location()), Hit::Surface(..)) {
                    self.note_input();
                }
                pointer.axis(self, frame);
                pointer.frame(self);
            }
            // Not handed to programs, but the user's doing all the same.
            InputEvent::TouchDown { .. }
            | InputEvent::TouchMotion { .. }
            | InputEvent::TabletToolTip { .. }
            | InputEvent::TabletToolButton { .. } => self.note_input(),
            _ => {}
        }
    }

    /// Where a surface's origin is on screen (for relative motion).
    fn surface_origin(&self, surface: &WlSurface) -> Point<f64, Logical> {
        let mut root = surface.clone();
        while let Some(p) = get_parent(&root) {
            root = p;
        }
        self.window_for(&root)
            .and_then(|w| self.space.element_location(&w).map(|l| (l - w.geometry().loc).to_f64()))
            .unwrap_or_default()
    }

    fn on_key(&mut self, code: smithay::backend::input::Keycode, state: KeyState, time: u32) {
        let serial = SERIAL_COUNTER.next_serial();
        let keyboard = self.seat.get_keyboard().unwrap();
        let mut super_tap = false;
        let mut alt_released = false;
        let locked = self.lock.is_locked();
        let inhibited = self.shortcuts_inhibited();
        let action = keyboard.input(self, code, state, serial, time, |forge, mods, handle| {
            let sym = handle.modified_sym();
            let raw = sym.raw();
            // Always: VT switching and the emergency exit.
            if state == KeyState::Pressed {
                if (Keysym::XF86_Switch_VT_1.raw()..=Keysym::XF86_Switch_VT_12.raw()).contains(&raw) {
                    return FilterResult::Intercept(Act::Vt((raw - Keysym::XF86_Switch_VT_1.raw() + 1) as i32));
                }
                if mods.ctrl && mods.alt && sym == Keysym::BackSpace && forge.nested {
                    return FilterResult::Intercept(Act::Quit);
                }
            }
            // A press taken for ourselves takes its release with it.
            if state == KeyState::Released {
                if let Some(i) = forge.swallowed.iter().position(|k| k.0 == code) {
                    return FilterResult::Intercept(Act::Up(forge.swallowed.swap_remove(i).1));
                }
            }
            // logind leaves the power key to us (hearth-daemon holds the inhibitor).
            if sym == Keysym::XF86_PowerOff {
                return FilterResult::Intercept(if state == KeyState::Pressed { Act::PowerButton } else { Act::Lock(Keysym::NoSymbol, None) });
            }
            if locked {
                if state == KeyState::Pressed {
                    return FilterResult::Intercept(Act::Lock(sym, handle.modified_sym().key_char()));
                }
                return FilterResult::Intercept(Act::Lock(Keysym::NoSymbol, None));
            }
            if state == KeyState::Released && forge.held.keeps(code, state, sym) {
                return FilterResult::Intercept(Act::Hold(code, state));
            }
            let is_super = matches!(sym, Keysym::Super_L | Keysym::Super_R);
            let is_alt = matches!(sym, Keysym::Alt_L | Keysym::Alt_R);
            match state {
                KeyState::Pressed => forge.super_alone = is_super,
                KeyState::Released if is_super => super_tap = std::mem::take(&mut forge.super_alone),
                KeyState::Released if is_alt => alt_released = true,
                KeyState::Released => {}
            }
            if state != KeyState::Pressed {
                return FilterResult::Forward;
            }
            // Hardware keys (with or without modifiers) work even in games.
            let daemon = match sym {
                Keysym::XF86_AudioRaiseVolume => Some(Request::ChangeVolume { delta: 5 }),
                Keysym::XF86_AudioLowerVolume => Some(Request::ChangeVolume { delta: -5 }),
                Keysym::XF86_AudioMute => Some(Request::ToggleMute),
                Keysym::XF86_AudioMicMute => Some(Request::ToggleMicMute),
                Keysym::XF86_MonBrightnessUp => Some(Request::ChangeBrightness { delta: 5 }),
                Keysym::XF86_MonBrightnessDown => Some(Request::ChangeBrightness { delta: -5 }),
                Keysym::XF86_AudioPlay | Keysym::XF86_AudioPause => Some(Request::Media { action: forge_ipc::MediaAction::PlayPause }),
                Keysym::XF86_AudioNext => Some(Request::Media { action: forge_ipc::MediaAction::Next }),
                Keysym::XF86_AudioPrev => Some(Request::Media { action: forge_ipc::MediaAction::Previous }),
                _ => None,
            };
            if let Some(req) = daemon {
                return FilterResult::Intercept(Act::Daemon(req));
            }
            // A program may hold every key but the lock's.
            if inhibited {
                let m = Mods::of(mods);
                let lock = forge.keybinds.iter().any(|kb| {
                    matches!(kb.action, Binding::Lock) && kb.mods == m && handle.raw_syms().iter().any(|s| Keysym::from(lower(s.raw())) == kb.sym)
                });
                if lock {
                    forge.super_alone = false;
                    return FilterResult::Intercept(Act::Bind(Binding::Lock));
                }
                return FilterResult::Forward;
            }
            // Esc ends voice typing while it listens or thinks, and only then.
            if sym == Keysym::Escape && Mods::of(mods) == Mods::default() && forge.dictating() {
                forge.swallowed.push((code, None));
                return FilterResult::Intercept(Act::Bind(Binding::Spawn("bellows cancel".into())));
            }
            if mods.alt && !mods.ctrl && (sym == Keysym::Tab || sym == Keysym::ISO_Left_Tab) {
                return FilterResult::Intercept(Act::Switcher { reverse: mods.shift || sym == Keysym::ISO_Left_Tab });
            }
            let m = Mods::of(mods);
            let lower: Vec<Keysym> = handle.raw_syms().iter().map(|s| Keysym::from(lower(s.raw()))).collect();
            for kb in &forge.keybinds {
                if kb.mods == m && lower.contains(&kb.sym) {
                    forge.super_alone = false;
                    let action = match &kb.action {
                        Binding::Hold(cmd) => {
                            forge.swallowed.push((code, Some(format!("{cmd} stop"))));
                            Binding::Spawn(format!("{cmd} start"))
                        }
                        other => other.clone(),
                    };
                    return FilterResult::Intercept(Act::Bind(action));
                }
            }
            if forge.held.keeps(code, state, sym) {
                return FilterResult::Intercept(Act::Hold(code, state));
            }
            FilterResult::Forward
        });
        // Whoever got this key, or if it was one of ours (switching windows,
        // a workspace), the user has moved on.
        if !locked {
            if action.is_none() {
                self.note_window_input(serial, state == KeyState::Pressed);
            } else if state == KeyState::Pressed {
                self.note_input();
            }
        }
        if state == KeyState::Pressed && action.is_none() {
            self.grant_clipboard();
        }
        if alt_released {
            self.switcher_commit();
        }
        if super_tap && self.config.general.super_opens_launcher && !inhibited {
            self.hold_for_launcher();
            self.ipc_event(forge_ipc::Event::Shell { action: ShellAction::SuperTap });
        }
        let Some(action) = action else { return };
        match action {
            Act::Bind(b) => self.run_binding(b),
            Act::Up(command) => {
                if let Some(c) = command {
                    self.spawn(&c);
                }
            }
            Act::Quit => self.quit(),
            Act::Vt(vt) => self.change_vt(vt),
            Act::Daemon(req) => send_to_daemon(req),
            Act::Switcher { reverse } => self.switcher_open(reverse),
            Act::Lock(sym, ch) => {
                if sym != Keysym::NoSymbol {
                    self.lock_key(sym, ch);
                }
            }
            Act::PowerButton => self.power_button(),
            Act::Hold(code, state) => {
                // A later press of Super or the bound key cancels nothing:
                // the shell decides what opens.
                self.held.keys.push((code, state, time));
            }
        }
    }

    /// Bellows is listening or thinking: it keeps a surface of this name
    /// mapped exactly then.
    fn dictating(&self) -> bool {
        self.space.outputs().any(|o| crate::render::find_layer(o, "bellows-listening").is_some())
    }

    /// The launcher was asked for: if it is about to open (its overlay has no
    /// keyboard yet), keep what is typed until it is there.
    fn hold_for_launcher(&mut self) {
        let Some(overlay) = self.overlay_surface() else { return };
        let keyboard = self.seat.get_keyboard().unwrap();
        if keyboard.current_focus() == Some(crate::focus::KbFocus::from(overlay.clone())) {
            return;
        }
        self.held = Held { since: Some(Instant::now()), ..Held::default() };
        self.release_held_in(HOLD);
    }

    fn release_held_in(&mut self, wait: Duration) {
        let asked = self.held.since;
        let timer = Timer::from_duration(wait);
        let _ = self.loop_handle.insert_source(timer, move |_, _, state| {
            // Not a newer hold's timer.
            if state.held.since == asked {
                state.release_held();
            }
            TimeoutAction::Drop
        });
    }

    fn overlay_surface(&self) -> Option<WlSurface> {
        let output = self.output.as_ref()?;
        Some(crate::render::find_layer(output, "forge-overlay")?.0.wl_surface().clone())
    }

    /// The overlay drew a frame: new panels' content is there, and if it is
    /// the launcher with the keyboard, the keys kept for it can go.
    pub fn overlay_committed(&mut self, surface: &WlSurface) {
        if self.overlay_surface().as_ref() != Some(surface) {
            return;
        }
        self.panes.committed();
        let focus = self.seat.get_keyboard().unwrap().current_focus();
        if self.held.since.is_some() && !self.held.due && self.panes.has_open() && focus == Some(crate::focus::KbFocus::from(surface.clone())) {
            self.held.due = true;
            self.release_held_in(SETTLE);
        }
    }

    pub fn release_held(&mut self) {
        let held = std::mem::take(&mut self.held);
        let keyboard = self.seat.get_keyboard().unwrap();
        for (code, state, time) in held.keys {
            keyboard.input(self, code, state, SERIAL_COUNTER.next_serial(), time, |_, _, _| FilterResult::<()>::Forward);
        }
    }

    pub fn run_binding(&mut self, b: Binding) {
        let focused = self.focused_window();
        match b {
            Binding::Spawn(cmd) => self.spawn(&cmd),
            // Keys handle this themselves (on_key).
            Binding::Hold(cmd) => self.spawn(&format!("{cmd} start")),
            Binding::Close => {
                if let Some(w) = focused {
                    self.close(&w);
                }
            }
            Binding::Maximize => {
                if let Some(w) = focused {
                    self.toggle_maximize(&w);
                }
            }
            Binding::Minimize => {
                if let Some(w) = focused {
                    self.minimize(&w);
                }
            }
            Binding::Fullscreen => {
                if let Some(w) = focused {
                    let on = !crate::state::win_data(&w, |d| d.fullscreen);
                    self.set_fullscreen(&w, on);
                }
            }
            Binding::Snap(edge) => {
                if let Some(w) = focused {
                    // Snapping the other way from a snapped half restores it.
                    let cur = crate::state::win_data(&w, |d| d.snapped);
                    let opposite = matches!(
                        (cur, edge),
                        (Some(forge_ipc::SnapEdge::Left), forge_ipc::SnapEdge::Right) | (Some(forge_ipc::SnapEdge::Right), forge_ipc::SnapEdge::Left)
                    );
                    if opposite {
                        self.snap(&w, forge_ipc::SnapEdge::Restore);
                    } else {
                        self.snap(&w, edge);
                    }
                }
            }
            Binding::Workspace(n) => self.switch_workspace(n),
            Binding::MoveToWorkspace(n) => {
                if let Some(w) = focused {
                    self.move_to_workspace(&w, n);
                }
            }
            Binding::NextWorkspace => self.cycle_workspace(1),
            Binding::PrevWorkspace => self.cycle_workspace(-1),
            Binding::ToggleTiling => self.toggle_tiling(self.active_workspace),
            Binding::Lock => self.lock_screen(),
            Binding::Screenshot => {
                let path = crate::capture::default_screenshot_path();
                self.screenshot = Some((path, None));
                self.request_redraw_all();
            }
            Binding::ScreenshotRegion => self.spawn("hallmark region || grim -g \"$(slurp)\" - | wl-copy"),
            // Through the daemon, which plays the sound first; if it doesn't
            // answer, the session ends all the same.
            Binding::Quit => {
                if std::os::unix::net::UnixStream::connect(forge_ipc::daemon_socket()).is_err() {
                    return self.quit();
                }
                send_to_daemon(Request::Power { action: forge_ipc::PowerAction::Logout });
                let _ = self.loop_handle.insert_source(Timer::from_duration(Duration::from_millis(2500)), |_, _, state| {
                    state.quit();
                    TimeoutAction::Drop
                });
            }
            Binding::ReloadConfig => self.reload_config(),
            Binding::Shell(action) => {
                if matches!(action, ShellAction::ToggleLauncher | ShellAction::SuperTap) {
                    self.hold_for_launcher();
                }
                self.ipc_event(forge_ipc::Event::Shell { action });
            }
        }
        self.ipc_changed();
    }

    /// Test input (IPC, FORGE_TEST_INPUT=1): as if the mouse did it.
    pub fn test_pointer(&mut self, pos: Point<f64, Logical>) {
        let time = self.start_time.elapsed().as_millis() as u32;
        self.notify_activity();
        self.pointer_to(pos, time);
    }

    pub fn test_key(&mut self, evdev: u32) {
        let time = self.start_time.elapsed().as_millis() as u32;
        let (press, release) = match evdev & (forge_ipc::TEST_KEY_PRESS | forge_ipc::TEST_KEY_RELEASE) {
            f if f == forge_ipc::TEST_KEY_PRESS => (true, false),
            f if f == forge_ipc::TEST_KEY_RELEASE => (false, true),
            _ => (true, true),
        };
        let code = Keycode::new((evdev & 0xffff) + 8);
        self.notify_activity();
        if press {
            self.on_key(code, KeyState::Pressed, time);
        }
        if release {
            self.on_key(code, KeyState::Released, time + 1);
        }
    }

    pub fn test_button(&mut self, press: bool, right: bool) {
        let time = self.start_time.elapsed().as_millis() as u32;
        let state = if press { ButtonState::Pressed } else { ButtonState::Released };
        self.notify_activity();
        self.on_button(if right { BTN_RIGHT } else { BTN_LEFT }, state, time);
    }

    pub(crate) fn pointer_to(&mut self, pos: Point<f64, Logical>, time: u32) {
        let pointer = self.seat.get_pointer().unwrap();
        // The output under the pointer is where new windows open.
        if let Some(o) = self.space.outputs().find(|o| self.space.output_geometry(o).is_some_and(|g| g.to_f64().contains(pos))).cloned() {
            if self.output.as_ref() != Some(&o) {
                self.output = Some(o);
            }
        }
        if self.lock.is_locked() {
            pointer.motion(self, None, &MotionEvent { location: pos, serial: SERIAL_COUNTER.next_serial(), time });
            pointer.frame(self);
            self.request_redraw_all();
            return;
        }
        let hit = self.under(pos);
        let hover = match &hit {
            Hit::Bar(w, Some(b)) => Some((w.clone(), *b)),
            _ => None,
        };
        if hover.as_ref().map(|h| h.1) != self.hover.as_ref().map(|h| h.1) {
            self.request_redraw_all();
        }
        self.hover = hover;
        let focus = match hit {
            Hit::Surface(surface, origin) => Some((surface, origin)),
            _ => None,
        };
        // Focus follows the mouse, when asked for, onto windows only.
        if self.config.general.focus_follows_mouse && !pointer.is_grabbed() {
            if let Some((s, _)) = &focus {
                let mut root = s.clone();
                while let Some(p) = get_parent(&root) {
                    root = p;
                }
                if let Some(w) = self.window_for(&root) {
                    if self.focused_window().as_ref() != Some(&w) {
                        self.give_keyboard(crate::win::focus(&w));
                        self.ipc_changed();
                    }
                }
            }
        }
        // Hot corner: the top-left pixel opens the shortcut panel.
        if self.config.general.hot_corner && !pointer.is_grabbed() {
            let at_corner = self
                .space
                .outputs()
                .filter_map(|o| self.space.output_geometry(o))
                .any(|g| pos.x <= g.loc.x as f64 + 1.0 && pos.y <= g.loc.y as f64 + 1.0);
            if at_corner && !self.in_hot_corner {
                self.ipc_event(forge_ipc::Event::Shell { action: ShellAction::ToggleShortcutPanel });
            }
            self.in_hot_corner = at_corner;
        }
        pointer.motion(self, focus, &MotionEvent { location: pos, serial: SERIAL_COUNTER.next_serial(), time });
        pointer.frame(self);
        // The cursor moved: the screen it's on needs a new frame.
        self.request_redraw_all();
    }

    fn on_button(&mut self, button: u32, state: ButtonState, time: u32) {
        let pointer = self.seat.get_pointer().unwrap();
        let serial = SERIAL_COUNTER.next_serial();
        let pressed = state == ButtonState::Pressed;
        self.super_alone = false;
        self.buttons_down.retain(|b| *b != button);
        if pressed {
            self.buttons_down.push(button);
        }
        if self.lock.is_locked() {
            if pressed && button == BTN_LEFT {
                self.lock_click();
            }
            return;
        }
        if pressed && self.switcher.open {
            self.switcher_commit();
        }
        let mut start: Option<Box<dyn FnOnce(&mut Forge)>> = None;
        let super_held = self.seat.get_keyboard().is_some_and(|k| k.modifier_state().logo);

        if pressed && !pointer.is_grabbed() {
            match self.under(pointer.current_location()) {
                // Super + drag anywhere on a window moves it.
                Hit::Surface(surface, _) if super_held && button == BTN_LEFT => {
                    let mut root = surface.clone();
                    while let Some(p) = get_parent(&root) {
                        root = p;
                    }
                    if let Some(window) = self.window_for(&root) {
                        self.click_focus(&window);
                        start = Some(Box::new(move |s| grabs::start_move(s, &window, serial)));
                        // The click doesn't reach the app.
                        if let Some(start) = start.take() {
                            start(self);
                        }
                        return;
                    }
                    self.focus_surface(&surface);
                }
                Hit::Surface(surface, _) => self.focus_surface(&surface),
                Hit::Bar(window, Some(b)) => {
                    match b {
                        Button::Close => self.close(&window),
                        Button::Maximize => self.toggle_maximize(&window),
                        Button::Minimize => self.minimize(&window),
                    }
                    self.hover = None;
                }
                Hit::Bar(window, None) if button == BTN_LEFT => {
                    self.click_focus(&window);
                    let now = Instant::now();
                    let double = self.last_bar_click.take().is_some_and(|(t, w)| w == window && now - t < DOUBLE_CLICK);
                    if double {
                        self.toggle_maximize(&window);
                    } else {
                        self.last_bar_click = Some((now, window.clone()));
                        start = Some(Box::new(move |s| grabs::start_move(s, &window, serial)));
                    }
                }
                // Right-click on a title bar: the shortcut panel, for this window.
                Hit::Bar(window, None) if button == BTN_RIGHT => {
                    self.click_focus(&window);
                    self.ipc_event(forge_ipc::Event::Shell { action: ShellAction::ToggleShortcutPanel });
                }
                Hit::Bar(window, None) => self.click_focus(&window),
                Hit::Edge(window, edges) if button == BTN_LEFT => {
                    self.focus_window(&window);
                    start = Some(Box::new(move |s| grabs::start_resize(s, &window, edges, serial)));
                }
                Hit::Edge(window, _) => self.focus_window(&window),
                Hit::Nothing => self.unfocus(),
            }
        }

        // A click inside the focused window, not on its frame or elsewhere.
        if pressed && matches!(self.under(pointer.current_location()), Hit::Surface(..)) {
            self.grant_clipboard();
        }
        // In the window that has the keyboard, a click its program may answer
        // for; on the shell, a title bar or the desktop, only that the user
        // did something.
        let in_focused = match self.under(pointer.current_location()) {
            Hit::Surface(surface, _) => self.seat.get_keyboard().and_then(|k| k.current_focus()).and_then(|f| f.wl()).is_some_and(|f| surface_root(&f) == surface_root(&surface)),
            _ => false,
        };
        if in_focused {
            self.note_window_input(serial, pressed);
        } else if pressed {
            self.note_input();
        }
        pointer.button(self, &ButtonEvent { button, state, serial, time });
        pointer.frame(self);
        if let Some(start) = start {
            start(self);
        }
        self.request_redraw_all();
    }

    /// A click on a client surface: raise and focus its window, or give a
    /// shell surface the keyboard if it takes it.
    fn focus_surface(&mut self, surface: &WlSurface) {
        let mut root = surface.clone();
        while let Some(parent) = get_parent(&root) {
            root = parent;
        }
        if let Some(window) = self.window_for(&root) {
            self.click_focus(&window);
            return;
        }
        let takes_keyboard = self.space.outputs().any(|output| {
            let map = layer_map_for_output(output);
            map.layer_for_surface(&root, WindowSurfaceType::ALL)
                .is_some_and(|l| l.cached_state().keyboard_interactivity != KeyboardInteractivity::None)
        });
        if takes_keyboard {
            self.give_keyboard(Some(root.into()));
        }
    }
}

/// One of the system sounds, if hearth-daemon finds it is to be heard.
pub(crate) fn sound(id: &str) {
    send_to_daemon(Request::PlaySound { id: id.into(), preview: false });
}

/// Hands a request to hearth-daemon off the event loop; if the daemon isn't
/// running, the classic tools do it.
pub(crate) fn send_to_daemon(req: Request) {
    std::thread::spawn(move || {
        let ok = forge_ipc::Client::connect(&forge_ipc::daemon_socket(), "hearth-comp")
            .and_then(|mut c| c.request(req.clone()))
            .is_ok();
        if ok {
            return;
        }
        let cmd = match req {
            Request::ChangeVolume { delta } if delta > 0 => format!("wpctl set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ {delta}%+"),
            Request::ChangeVolume { delta } => format!("wpctl set-volume @DEFAULT_AUDIO_SINK@ {}%-", -delta),
            Request::ToggleMute => "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle".into(),
            Request::ToggleMicMute => "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle".into(),
            Request::ChangeBrightness { delta } if delta > 0 => format!("brightnessctl set {delta}%+"),
            Request::ChangeBrightness { delta } => format!("brightnessctl set {}%-", -delta),
            Request::Media { action } => format!(
                "playerctl {}",
                match action {
                    forge_ipc::MediaAction::PlayPause => "play-pause",
                    forge_ipc::MediaAction::Next => "next",
                    forge_ipc::MediaAction::Previous => "previous",
                    forge_ipc::MediaAction::Stop => "stop",
                }
            ),
            _ => return,
        };
        let mut sh = std::process::Command::new("/bin/sh");
        sh.arg("-c").arg(cmd);
        crate::rlimit::restore_for(&mut sh);
        let _ = sh.status();
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn combos() {
        let (m, k) = parse_combo("Super+Shift+S").unwrap();
        assert!(m.logo && m.shift && !m.ctrl);
        assert_eq!(k, Keysym::s);
        let (m, k) = parse_combo("Alt+F4").unwrap();
        assert!(m.alt);
        assert_eq!(k, Keysym::F4);
        assert_eq!(parse_combo("Super+Return").unwrap().1, Keysym::Return);
        assert_eq!(parse_combo("Print").unwrap().1, Keysym::Print);
        assert!(parse_combo("Super+Nonsense").is_none());
        for kb in forge_ipc::config_io::default_keybinds() {
            assert!(parse_combo(&kb.combo).is_some(), "{}", kb.combo);
        }
    }
}

/// ASCII upper-case letters to lower (what binding names and raw syms use).
fn lower(raw: u32) -> u32 {
    if (0x41..=0x5a).contains(&raw) { raw + 0x20 } else { raw }
}

fn surface_root(surface: &WlSurface) -> WlSurface {
    let mut root = surface.clone();
    while let Some(parent) = get_parent(&root) {
        root = parent;
    }
    root
}
