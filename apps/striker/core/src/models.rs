//! The models of this computer: Striker's own (llama.cpp's or colibri's)
//! through the engine host, or an Ollama set up before there was a choice.

use std::{path::PathBuf, time::Instant};

use forge_engine::{
    chat::{Backend, Delta},
    host,
    settings::{Choice, Settings, Size},
    strong::display_name,
};
use serde_json::{Value, json};

use crate::{
    assistant::{Models, SETUP_LINE, Session, Use, no_ollama},
    model::{Config, Verdict, judge},
    ollama::{self, Cancel},
    session::Brain,
    tools,
};

/// The program that answers to the engine host's arguments: this one.
fn program() -> PathBuf {
    std::env::current_exe().unwrap_or_else(|_| "striker".into())
}

pub struct Real;

impl Models for Real {
    fn choice(&self) -> Choice {
        Settings::load().choice
    }

    fn installed(&self) -> Vec<Size> {
        Settings::load().installed()
    }

    fn llama_name(&self) -> String {
        display_name(&Settings::load().llama)
    }

    fn get(&self, which: Use, cancel: &Cancel, progress: &mut dyn FnMut(u64, &str)) -> Result<Session, String> {
        match which {
            Use::Engine(size) => {
                let lease = host::lease(&program(), size, cancel, progress)?;
                Ok(Session { backend: lease.backend.clone(), _held: Some(Box::new(lease)) })
            }
            Use::Ollama => {
                let config = Config::real();
                let address = config.ready()?;
                Ok(Session { backend: Backend::Ollama { address: ollama::Address::Tcp(address), model: config.full_name() }, _held: None })
            }
            Use::Rules => Err(SETUP_LINE.into()),
        }
    }
}

/// The panel's model for what the rules can't place. It must answer soon, so
/// never the large one; thinking off.
pub struct Panel {
    pub ollama: Config,
}

const PANEL: &str = "You are Striker, a helper on a Linux desktop. If the request asks to change something, call the desktop tool; \
    never invent numbers or names it doesn't contain. Otherwise answer in at most 80 words of plain text, and say so if you are not sure. \
    You can't look anything up on the internet here: for news, weather, prices, results or anything else that changes, say that you can't look it up online here.";

const TOO_BIG: &str = "The large model takes a while to load. Continue in the assistant to ask it.";

impl Panel {
    fn engine(&self, size: Size, request: &str, tools: Vec<Value>, cancel: &Cancel, loading: &mut dyn FnMut(u64), chunk: &mut dyn FnMut(&str)) -> Result<Verdict, String> {
        let lease = host::lease(&program(), size, cancel, |seconds, _| loading(seconds))?;
        let messages = [json!({"role": "system", "content": PANEL}), json!({"role": "user", "content": request})];
        let mut any = false;
        let turn = lease
            .backend
            .chat(&messages, &tools, cancel, &mut |d| {
                if let Delta::Text(t) = d {
                    let t = if any { t } else { t.trim_start() };
                    if !t.is_empty() {
                        any = true;
                        chunk(t);
                    }
                }
            })
            .map_err(|e| format!("The model didn't answer: {e}."))?;
        let Some(call) = turn.calls.first() else {
            return if any { Ok(Verdict::Answered) } else { Err("The model gave no answer.".into()) };
        };
        // The same checks as the small model's reply gets.
        let steps = if call.name == "desktop" { tools::steps(&call.arguments)? } else { Vec::new() };
        let actions: Vec<Value> = steps.iter().map(|(a, v, w)| json!({"action": a, "value": v, "window": w})).collect();
        Ok(judge(request, &json!({"kind": "actions", "actions": actions, "text": ""}).to_string()))
    }

    fn plan(&self) -> Use {
        match Real.plan(None) {
            Use::Engine(Size::Model) => Use::Engine(Size::Model),
            Use::Engine(_) => Use::Engine(Size::Medium),
            other => other,
        }
    }

    fn ready(size: Size) -> Result<(), String> {
        if size == Size::Model || Settings::load().medium_model.is_some() { Ok(()) } else { Err(TOO_BIG.into()) }
    }

    fn friendly(e: String) -> String {
        if no_ollama(&e) { SETUP_LINE.into() } else { e }
    }
}

impl Brain for Panel {
    fn classify(&self, request: &str, cancel: &Cancel, loading: &mut dyn FnMut(u64), chunk: &mut dyn FnMut(&str)) -> Result<Verdict, String> {
        match self.plan() {
            Use::Rules => Err(SETUP_LINE.into()),
            Use::Ollama if Settings::load().choice == Choice::Unset => self.ollama.classify(request, cancel).map_err(Self::friendly),
            Use::Ollama => self.ollama.classify(request, cancel),
            Use::Engine(size) => Self::ready(size).and_then(|()| self.engine(size, request, vec![tools::desktop_schema()], cancel, loading, chunk)),
        }
    }

    fn answer(&self, request: &str, cancel: &Cancel, loading: &mut dyn FnMut(u64), chunk: &mut dyn FnMut(&str)) -> Result<(), String> {
        match self.plan() {
            Use::Rules => Err(SETUP_LINE.into()),
            Use::Ollama => self.ollama.answer(request, cancel, chunk).map_err(Self::friendly),
            Use::Engine(size) => {
                Self::ready(size)?;
                self.engine(size, request, Vec::new(), cancel, loading, chunk).map(|_| ())
            }
        }
    }
}

/// Loads `size`, has it write a short answer, and measures. Each step goes to
/// `say` as JSON.
pub fn speed(size: Size, say: &mut dyn FnMut(Value)) -> Result<(), String> {
    let cancel = Cancel::default();
    let lease = host::lease(&program(), size, &cancel, |seconds, said| say(json!({"state": "loading", "model": size.name(), "loading_seconds": seconds, "said": said})))?;
    let messages = [json!({"role": "user", "content": "In one short paragraph, why does a computer have both memory and a disk?"})];
    let (asked, mut first, mut pieces) = (Instant::now(), None::<Instant>, 0u64);
    let turn = lease.backend.chat(&messages, &[], &cancel, &mut |d| {
        if let Delta::Text(_) = d {
            first.get_or_insert_with(Instant::now);
            pieces += 1;
        }
    })?;
    let first = first.ok_or("The model gave no answer.")?;
    let tokens = turn.tokens.unwrap_or(pieces);
    let round = |x: f64| (x * 10.0).round() / 10.0;
    let rate = tokens.saturating_sub(1) as f64 / first.elapsed().as_secs_f64().max(0.001);
    say(json!({"state": "done", "model": size.name(), "load_seconds": round(lease.loading_seconds),
        "first_token_seconds": round(first.duration_since(asked).as_secs_f64()), "tokens": tokens, "tokens_per_second": round(rate)}));
    Ok(())
}
