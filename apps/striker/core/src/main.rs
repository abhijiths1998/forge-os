//! `striker`: the panel, or one request from a terminal.

use std::{
    io::{BufRead, IsTerminal, Write},
    process::ExitCode,
    sync::{Arc, mpsc},
};

use forge_engine::{
    host,
    settings::{Settings, Size},
    strong,
};
use serde::Deserialize;
use striker::{
    desktop::{self, Desktop, Real},
    models,
    engine::{self, Card, State},
    model::Config,
    ollama::Cancel,
    session::{self, Event},
};

macro_rules! say {
    ($($t:tt)*) => {{
        let _ = writeln!(std::io::stdout(), $($t)*);
    }};
}

const HELP: &str = "striker                    show or hide the panel
striker assistant          open the assistant window
striker engine status|start|stop|speed [model|medium|large]
striker \"turn on dark mode\"  do what is asked
striker undo               put back what the last request changed
striker actions            what Striker can do
striker history            what was done this session";

fn main() -> ExitCode {
    let raw: Vec<std::ffi::OsString> = std::env::args_os().skip(1).collect();
    match raw.first().and_then(|a| a.to_str()) {
        // The box's one way in; runs inside it.
        Some(strong::RELAY) => return ExitCode::from(strong::relay(&raw[1..]) as u8),
        Some(host::HOST) => return if host::serve_real().is_ok() { ExitCode::SUCCESS } else { ExitCode::FAILURE },
        _ => {}
    }
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>().as_slice() {
        [] => panel(&[]),
        ["assistant"] => panel(&["--assistant"]),
        ["serve"] => serve(),
        ["chat"] => striker::chat::serve(),
        ["engine", rest @ ..] => engine_command(rest),
        ["__timer", file, secs] => {
            desktop::run_timer(file, secs.parse().unwrap_or(0));
            ExitCode::SUCCESS
        }
        ["--help" | "-h" | "help"] => {
            say!("{HELP}");
            ExitCode::SUCCESS
        }
        ["actions"] => {
            say!("{}", session::actions_text());
            ExitCode::SUCCESS
        }
        ["history"] => {
            for c in engine::history(&Real) {
                say!("{}", line(&c));
            }
            ExitCode::SUCCESS
        }
        ["undo"] => terminal(|emit| session::undo(&Real, None, emit)),
        _ => {
            let text = args.join(" ");
            let mut model = models::Panel { ollama: Config::real() };
            // Nobody stays to watch for a game starting, so let go early.
            model.ollama.keep_alive = "30s";
            terminal(move |emit| session::ask(&Real, &model, &text, &Cancel::default(), emit))
        }
    }
}

/// Mettle's view of the engine: JSON, one object a line.
fn engine_command(args: &[&str]) -> ExitCode {
    let out = |v: serde_json::Value| say!("{v}");
    let size = args.get(1).and_then(|s| Size::parse(s));
    let result = match (args.first().copied(), size) {
        (Some("status"), _) => {
            out(host::status(&Settings::load()));
            Ok(())
        }
        (Some("stop"), _) => {
            host::stop();
            out(serde_json::json!({"state": "off"}));
            Ok(())
        }
        (Some("start"), Some(size)) => {
            let program = std::env::current_exe().unwrap_or_else(|_| "striker".into());
            let loading = |seconds, said: &str| out(serde_json::json!({"state": "loading", "model": size.name(), "loading_seconds": seconds, "said": said}));
            host::lease(&program, size, &Cancel::default(), loading).map(|l| out(serde_json::json!({"state": "ready", "model": size.name(), "loading_seconds": l.loading_seconds})))
        }
        (Some("speed"), Some(size)) => models::speed(size, &mut |v| out(v)),
        _ => Err("striker engine status | stop | start model|medium|large | speed model|medium|large".into()),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            out(serde_json::json!({"error": e}));
            ExitCode::FAILURE
        }
    }
}

/// The panel is a program of its own, beside this one.
fn panel(args: &[&str]) -> ExitCode {
    use std::os::unix::process::CommandExt;
    let beside = std::env::current_exe().ok().and_then(|p| Some(p.parent()?.join("striker-panel")));
    let program = std::env::var_os("STRIKER_PANEL").map(Into::into).or(beside.filter(|p| p.exists())).unwrap_or_else(|| "striker-panel".into());
    let error = std::process::Command::new(&program).args(args).exec();
    eprintln!("striker: I couldn't open the panel ({}): {error}", program.display());
    ExitCode::FAILURE
}

fn line(c: &Card) -> String {
    let mut out = c.title.clone();
    match c.state {
        State::Pending => out.push_str(" (waiting for a yes)"),
        State::Undone => out.push_str(" (undone)"),
        State::Cancelled => out.push_str(" (not done)"),
        State::Failed => out.push_str(" (failed)"),
        State::Done => {}
    }
    if !c.to.is_empty() {
        let arrow = if c.from.is_empty() { String::new() } else { format!("{} -> ", c.from) };
        out.push_str(&format!(": {arrow}{}", c.to));
    }
    if !c.note.is_empty() {
        out.push_str(&format!("\n  {}", c.note));
    }
    out
}

fn yes(question: &str) -> bool {
    if !std::io::stdin().is_terminal() {
        return false;
    }
    let _ = write!(std::io::stdout(), "{question} [y/N] ").and_then(|()| std::io::stdout().flush());
    let mut answer = String::new();
    let _ = std::io::stdin().read_line(&mut answer);
    matches!(answer.trim().to_lowercase().as_str(), "y" | "yes")
}

fn terminal(run: impl FnOnce(&mut dyn FnMut(Event))) -> ExitCode {
    let mut failed = false;
    let pending = std::cell::RefCell::new(Vec::<Card>::new());
    let mut print = |e: Event| match e {
        Event::Card { card } if card.state == State::Pending => pending.borrow_mut().push(card),
        Event::Card { card } => {
            failed |= card.state == State::Failed;
            say!("{}", line(&card));
        }
        Event::Chunk { text } => {
            let _ = write!(std::io::stdout(), "{text}").and_then(|()| std::io::stdout().flush());
        }
        Event::Message { kind, text } => {
            failed |= kind == "error";
            if kind == "warn" {
                say!("");
            }
            say!("{text}");
        }
        Event::Thinking => eprintln!("(thinking…)"),
        Event::Loading { seconds } => eprintln!("(loading the model, {seconds} s)"),
        Event::Hide | Event::Done => {}
    };
    run(&mut print);
    for card in pending.take() {
        let answer = yes(&card.title);
        if !answer && !std::io::stdin().is_terminal() {
            say!("{} This needs a yes, so I left it. Run it in a terminal or use the panel.", card.title);
        }
        session::confirm(&Real, card.id, answer, &mut print);
    }
    if failed { ExitCode::FAILURE } else { ExitCode::SUCCESS }
}

/// What the panel sends, one JSON object a line.
#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "lowercase")]
enum In {
    Ask { text: String },
    Confirm { card: u32, yes: bool },
    Undo { card: Option<u32> },
    History,
    Cancel,
    /// Carry this conversation on in the assistant window.
    Continue { turns: Vec<striker::chat::Turn> },
}

fn send(value: &impl serde::Serialize) {
    let mut out = std::io::stdout().lock();
    if serde_json::to_writer(&mut out, value).is_ok() {
        let _ = out.write_all(b"\n").and_then(|()| out.flush());
    }
}

/// The panel's side: requests are done one at a time, in order; "cancel"
/// stops the model at once.
fn serve() -> ExitCode {
    let desktop: Arc<dyn Desktop> = Arc::new(Real);
    let model = Config::real();
    let brain = models::Panel { ollama: model.clone() };
    let cancel = Arc::new(Cancel::default());
    let (tx, rx) = mpsc::channel::<In>();
    let worker = {
        let (desktop, model, cancel) = (desktop.clone(), model.clone(), cancel.clone());
        std::thread::spawn(move || {
            let mut emit = |e: Event| send(&e);
            for msg in rx {
                match msg {
                    In::Ask { text } => {
                        cancel.reset();
                        session::ask(desktop.as_ref(), &brain, &text, &cancel, &mut emit);
                        watch_games(&model);
                    }
                    In::Confirm { card, yes } => session::confirm(desktop.as_ref(), card, yes, &mut emit),
                    In::Undo { card } => session::undo(desktop.as_ref(), card, &mut emit),
                    In::History => send(&serde_json::json!({"type": "history", "cards": engine::history(desktop.as_ref())})),
                    In::Cancel => {}
                    In::Continue { turns } => hand_over(&turns),
                }
            }
        })
    };
    for l in std::io::stdin().lock().lines() {
        let Ok(l) = l else { break };
        match serde_json::from_str::<In>(&l) {
            Ok(In::Cancel) => {
                cancel.cancel();
                send(&Event::Done);
            }
            Ok(m) => {
                if tx.send(m).is_err() {
                    break;
                }
            }
            Err(e) => eprintln!("striker serve: {e}"),
        }
    }
    // The panel has gone: stop the model and let it leave the card.
    cancel.cancel();
    drop(tx);
    let _ = worker.join();
    ExitCode::SUCCESS
}

/// Leaves the conversation where the assistant will find it, and opens it.
fn hand_over(turns: &[striker::chat::Turn]) {
    use std::os::unix::fs::DirBuilderExt;
    let file = striker::chat::handoff_file();
    let written = file.parent().is_some_and(|d| std::fs::DirBuilder::new().recursive(true).mode(0o700).create(d).is_ok())
        && serde_json::to_vec(turns).is_ok_and(|v| striker::access::write_private(&file, &v).is_ok());
    let exe = std::env::current_exe().unwrap_or_else(|_| "striker".into());
    if written && let Ok(mut c) = std::process::Command::new(exe).arg("assistant").stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).spawn() {
        std::thread::spawn(move || c.wait());
    }
    send(&Event::Hide);
}

/// While the model may still be on the card, a game starting takes it off.
fn watch_games(model: &Config) {
    use std::sync::atomic::{AtomicU64, Ordering};
    static LATEST: AtomicU64 = AtomicU64::new(0);
    let mine = LATEST.fetch_add(1, Ordering::SeqCst) + 1;
    let model = model.clone();
    std::thread::spawn(move || {
        for _ in 0..26 {
            std::thread::sleep(std::time::Duration::from_secs(5));
            if LATEST.load(Ordering::SeqCst) != mine {
                return;
            }
            if (model.game)() {
                model.unload();
                return;
            }
        }
    });
}
