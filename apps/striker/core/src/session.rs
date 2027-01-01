//! A request from start to end: rules, else the model, then the actions.

use serde::Serialize;

use crate::{
    action::CATALOGUE,
    desktop::Desktop,
    engine::{self, Card, Note},
    assistant::SETUP_LINE,
    model::{Config, Verdict},
    ollama::Cancel,
    rules::{self, Topic, Understood},
};

#[derive(Serialize, Debug, Clone)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum Event {
    /// The model is at work.
    Thinking,
    /// It is being loaded first.
    Loading { seconds: u64 },
    /// A piece of the model's answer.
    Chunk { text: String },
    /// kind: "info", "ask", "warn" (the model's answer may be wrong), "web"
    /// (NEEDS_WEB), "error".
    Message { kind: &'static str, text: String },
    Card { card: Card },
    /// Get out of the screenshot.
    Hide,
    Done,
}

/// Under an answer that says it lacks what only the web has (kind "web"): the
/// panel puts a button beside it that takes the question to the assistant.
pub const NEEDS_WEB: &str = "This needs the web.";
pub const MAYBE_WRONG: &str = "From the model on this computer; it may be wrong.";

/// What answers when the rules can't place a request.
pub trait Brain {
    /// May answer at once, through `chunk` ([`Verdict::Answered`]).
    fn classify(&self, request: &str, cancel: &Cancel, loading: &mut dyn FnMut(u64), chunk: &mut dyn FnMut(&str)) -> Result<Verdict, String>;
    fn answer(&self, request: &str, cancel: &Cancel, loading: &mut dyn FnMut(u64), chunk: &mut dyn FnMut(&str)) -> Result<(), String>;
}

impl Brain for Config {
    fn classify(&self, request: &str, cancel: &Cancel, _: &mut dyn FnMut(u64), _: &mut dyn FnMut(&str)) -> Result<Verdict, String> {
        Config::classify(self, request, cancel)
    }

    fn answer(&self, request: &str, cancel: &Cancel, _: &mut dyn FnMut(u64), chunk: &mut dyn FnMut(&str)) -> Result<(), String> {
        Config::answer(self, request, cancel, chunk)
    }
}

fn say(emit: &mut dyn FnMut(Event), kind: &'static str, text: impl Into<String>) {
    emit(Event::Message { kind, text: text.into() });
}

fn notes(emit: &mut dyn FnMut(Event)) -> impl FnMut(Note) {
    move |n| match n {
        Note::Card(c) => emit(Event::Card { card: c.clone() }),
        Note::Hide => emit(Event::Hide),
    }
}

/// What the list of actions says.
pub fn actions_text() -> String {
    let mut out = String::from("What I can do (disruptive ones ask first; everything else has Undo):\n");
    for (_, _, what) in CATALOGUE {
        out.push_str(&format!("  {what}\n"));
    }
    out.push_str("I never delete, install, send or buy anything.");
    out
}

pub(crate) fn status(d: &dyn Desktop, topic: Topic) -> Result<String, String> {
    let s = d.daemon()?;
    let on = |b| if b { "on" } else { "off" };
    Ok(match topic {
        Topic::Volume if !s.audio.available => "There is no sound device.".into(),
        Topic::Volume => format!("Volume is {}%{}.", s.audio.volume, if s.audio.muted { ", muted" } else { "" }),
        Topic::Brightness if s.brightness.available => format!("Brightness is {}%.", s.brightness.percent),
        Topic::Brightness => "This screen's brightness can't be read from here.".into(),
        Topic::Wifi => format!("Wi-Fi is {}{}.", on(s.network.wifi_enabled), s.network.ssid.map(|n| format!(", connected to {}", engine::clip(&n))).unwrap_or_default()),
        Topic::Bluetooth => format!("Bluetooth is {}.", on(s.bluetooth.enabled)),
        Topic::Theme => format!("The appearance is {}.", if s.dark { "dark" } else { "light" }),
        Topic::Battery if s.battery.available => format!("Battery is at {}%{}.", s.battery.percent, if s.battery.charging { ", charging" } else { "" }),
        Topic::Battery => "There is no battery here.".into(),
        Topic::Power if s.power.available => format!("The power profile is {}.", s.power.active),
        Topic::Power => "There are no power profiles here.".into(),
        Topic::Dnd => format!("Do not disturb is {}.", on(s.dnd)),
    })
}

pub fn undo(d: &dyn Desktop, card: Option<u32>, emit: &mut dyn FnMut(Event)) {
    let r = engine::undo(d, card, &mut notes(emit));
    if let Err(e) = r {
        say(emit, "info", e);
    }
}

pub fn confirm(d: &dyn Desktop, card: u32, yes: bool, emit: &mut dyn FnMut(Event)) {
    let r = engine::confirm(d, card, yes, &mut notes(emit));
    if let Err(e) = r {
        say(emit, "error", e);
    }
}

fn run(d: &dyn Desktop, actions: &[crate::action::Action], emit: &mut dyn FnMut(Event)) {
    let r = engine::run(d, actions, &mut notes(emit));
    if let Err(e) = r {
        say(emit, "error", e);
    }
}

/// What stands under a finished answer. The panel itself never goes online.
fn answered(text: &str, emit: &mut dyn FnMut(Event)) {
    say(emit, "warn", MAYBE_WRONG);
    if crate::harness::needs_web(text) || crate::harness::claims_search(text) {
        say(emit, "web", NEEDS_WEB);
    }
}

fn answer(model: &dyn Brain, text: &str, cancel: &Cancel, emit: &mut dyn FnMut(Event)) {
    emit(Event::Thinking);
    let mut any = false;
    let mut all = String::new();
    let emit = std::cell::RefCell::new(emit);
    let r = model.answer(text, cancel, &mut |seconds| (emit.borrow_mut())(Event::Loading { seconds }), &mut |c| {
        let c = if any { c } else { c.trim_start() };
        if !c.is_empty() {
            any = true;
            all.push_str(c);
            (emit.borrow_mut())(Event::Chunk { text: c.into() });
        }
    });
    let emit = emit.into_inner();
    match r {
        Ok(()) => answered(&all, emit),
        Err(_) if cancel.cancelled() => {}
        Err(e) if e == SETUP_LINE => say(emit, "setup", e),
        Err(e) => say(emit, "error", e),
    }
}

fn unknown(d: &dyn Desktop, model: &dyn Brain, text: &str, cancel: &Cancel, emit: &mut dyn FnMut(Event)) {
    emit(Event::Thinking);
    let (shared, mut all) = (std::cell::RefCell::new(emit), String::new());
    let verdict = model.classify(text, cancel, &mut |seconds| (shared.borrow_mut())(Event::Loading { seconds }), &mut |c| {
        all.push_str(c);
        (shared.borrow_mut())(Event::Chunk { text: c.into() })
    });
    let emit = shared.into_inner();
    match verdict {
        Ok(Verdict::Do(actions)) if !cancel.cancelled() => run(d, &actions, emit),
        Ok(Verdict::Question) if !cancel.cancelled() => answer(model, text, cancel, emit),
        Ok(Verdict::Ask(q)) => say(emit, "ask", q),
        Ok(Verdict::Answered) => answered(&all, emit),
        Ok(_) => {}
        Err(_) if cancel.cancelled() => {}
        Err(e) if e == SETUP_LINE => say(emit, "setup", e),
        Err(e) => say(emit, "ask", format!("{e} Simple requests still work, like \"dark mode\" or \"volume 30\".")),
    }
}

/// Handles one request.
pub fn ask(d: &dyn Desktop, model: &dyn Brain, text: &str, cancel: &Cancel, emit: &mut dyn FnMut(Event)) {
    match rules::interpret(text) {
        Understood::Do(actions) => run(d, &actions, emit),
        Understood::Undo => undo(d, None, emit),
        Understood::Say(t) => say(emit, "info", t),
        Understood::Ask(t) => say(emit, "ask", t),
        Understood::Status(t) => match status(d, t) {
            Ok(t) => say(emit, "info", t),
            Err(e) => say(emit, "error", e),
        },
        // No model knows this, and a small one makes it up.
        Understood::Question | Understood::Unknown if crate::harness::asks_live(text) => say(emit, "web", NEEDS_WEB),
        Understood::Question => answer(model, text, cancel, emit),
        Understood::Unknown => unknown(d, model, text, cancel, emit),
    }
    emit(Event::Done);
}
