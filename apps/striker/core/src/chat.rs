//! `striker chat`: the assistant window's line, one JSON object a line each
//! way. Stop, a waited-for answer and the engine's Stop button are taken at
//! once; the rest in order.

use std::{
    io::{BufRead, Write},
    process::{Command, Stdio},
    sync::{Arc, mpsc},
    time::Duration,
};

use forge_engine::host;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    assistant::{Answer, Assistant, Places},
    chats::{Chat, Item},
    desktop::Real,
    models,
};

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum In {
    New { #[serde(default = "yes")] keep: bool },
    Open { id: String },
    List { #[serde(default)] query: String },
    Send { text: String, #[serde(default)] files: Vec<String>, #[serde(default)] think: bool },
    Regenerate { #[serde(default)] think: bool },
    Delete { id: String },
    Keep { on: bool },
    Model { model: String },
    Confirm { card: u32, yes: bool },
    Allow { id: String, yes: bool },
    Undo { card: Option<u32> },
    Revoke { what: String },
    AddFolder { path: String },
    Stop,
    EngineStop,
    Mettle,
}

fn yes() -> bool {
    true
}

enum Job {
    Window(In),
    Continue(Chat),
}

fn send(value: &Value) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{value}").and_then(|()| out.flush());
}

/// What the quick panel hands over, once.
pub fn handoff_file() -> std::path::PathBuf {
    host::run_dir().join("handoff.json")
}

#[derive(Deserialize, serde::Serialize)]
pub struct Turn {
    pub role: String,
    pub text: String,
}

/// The panel's conversation, as a new one of the assistant's.
pub fn continued(turns: &[Turn]) -> Chat {
    let mut chat = Chat::new(true);
    for t in turns.iter().filter(|t| !t.text.trim().is_empty()).take(100) {
        chat.items.push(match t.role.as_str() {
            "user" => Item::User { text: t.text.clone(), files: Vec::new() },
            _ => Item::Assistant { text: t.text.clone(), calls: Vec::new() },
        });
    }
    chat.title = turns.iter().find(|t| t.role == "user").map(|t| crate::engine::clip(&t.text)).unwrap_or_default();
    chat
}

pub fn serve() -> std::process::ExitCode {
    let (jobs, work) = mpsc::channel::<Job>();
    let (answers, waited) = mpsc::channel::<Answer>();
    let mut assistant = Assistant::new(Arc::new(Real), Box::new(models::Real), Places::real(), waited, Box::new(|v| send(&v)));
    let (cancel, waiting) = (assistant.cancel.clone(), assistant.waiting());
    let worker = std::thread::spawn(move || {
        assistant.list("");
        assistant.new_chat(true);
        for job in work {
            match job {
                Job::Continue(chat) => assistant.take(chat),
                Job::Window(m) => match m {
                    In::New { keep } => assistant.new_chat(keep),
                    In::Open { id } => assistant.open(&id),
                    In::List { query } => assistant.list(&query),
                    In::Send { text, files, think } => assistant.send(&text, &files, think),
                    In::Regenerate { think } => assistant.regenerate(think),
                    In::Delete { id } => assistant.delete(&id),
                    In::Keep { on } => assistant.keep(on),
                    In::Model { model } => assistant.pick(&model),
                    In::Confirm { card, yes } => assistant.confirm(card, yes),
                    In::Undo { card } => assistant.undo(card),
                    In::Revoke { what } => assistant.revoke(&what),
                    In::AddFolder { path } => assistant.add_folder(&path),
                    In::Allow { .. } | In::Stop | In::EngineStop | In::Mettle => {}
                },
            }
        }
    });
    // Tells the window how the engine is, only when that changes; and takes
    // over what the panel hands on.
    let watcher = jobs.clone();
    std::thread::spawn(move || {
        let mut last = json!(null);
        loop {
            let now = host::peek().map_or_else(|| json!({"state": "off", "model": null, "why": ""}), |s| json!({"state": s["state"], "model": s["model"], "why": s["why"]}));
            if now != last {
                let mut event = now.clone();
                event["type"] = json!("engine");
                send(&event);
                last = now;
            }
            if let Ok(text) = std::fs::read_to_string(handoff_file()) {
                let _ = std::fs::remove_file(handoff_file());
                if let Ok(turns) = serde_json::from_str::<Vec<Turn>>(&text)
                    && watcher.send(Job::Continue(continued(&turns))).is_err()
                {
                    break;
                }
            }
            std::thread::sleep(Duration::from_secs(2));
        }
    });
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        let waiting_for = |id: &str| waiting.lock().unwrap_or_else(|e| e.into_inner()).as_deref() == Some(id);
        match serde_json::from_str::<In>(&line) {
            Ok(In::Stop) => cancel.cancel(),
            Ok(In::EngineStop) => {
                cancel.cancel();
                host::stop();
            }
            Ok(In::Mettle) => {
                if let Ok(mut c) = Command::new("mettle").stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn() {
                    std::thread::spawn(move || c.wait());
                } else {
                    send(&json!({"type": "entry", "entry": {"kind": "note", "note": "info", "text": "Mettle isn't installed here yet."}}));
                }
            }
            Ok(In::Allow { id, yes }) => {
                let _ = answers.send(Answer { id, yes });
            }
            Ok(In::Confirm { card, yes }) if waiting_for(&format!("card-{card}")) => {
                let _ = answers.send(Answer { id: format!("card-{card}"), yes });
            }
            Ok(m) => {
                if jobs.send(Job::Window(m)).is_err() {
                    break;
                }
            }
            Err(e) => eprintln!("striker chat: {e}"),
        }
    }
    // The window has gone: stop what is being written. The model itself
    // leaves after its idle time. (The watcher still holds a sender, so the
    // worker is not waited for past its current job.)
    cancel.cancel();
    std::thread::sleep(Duration::from_millis(300));
    drop(worker);
    std::process::ExitCode::SUCCESS
}
