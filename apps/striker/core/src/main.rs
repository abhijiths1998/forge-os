//! `striker`: the panel, or one request from a terminal.

use std::{
    io::{BufRead, IsTerminal, Write},
    process::ExitCode,
    sync::{Arc, mpsc},
};

use serde::Deserialize;
use striker::{
    desktop::{self, Desktop, Real},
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
striker \"turn on dark mode\"  do what is asked
striker undo               put back what the last request changed
striker actions            what Striker can do
striker history            what was done this session";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>().as_slice() {
        [] => panel(),
        ["serve"] => serve(),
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
            let mut model = Config::real();
            // Nobody stays to watch for a game starting, so let go early.
            model.keep_alive = "30s";
            terminal(move |emit| session::ask(&Real, &model, &text, &Cancel::default(), emit))
        }
    }
}

/// The panel is a program of its own, beside this one.
fn panel() -> ExitCode {
    use std::os::unix::process::CommandExt;
    let beside = std::env::current_exe().ok().and_then(|p| Some(p.parent()?.join("striker-panel")));
    let program = std::env::var_os("STRIKER_PANEL").map(Into::into).or(beside.filter(|p| p.exists())).unwrap_or_else(|| "striker-panel".into());
    let error = std::process::Command::new(&program).exec();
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
                        session::ask(desktop.as_ref(), &model, &text, &cancel, &mut emit);
                        watch_games(&model);
                    }
                    In::Confirm { card, yes } => session::confirm(desktop.as_ref(), card, yes, &mut emit),
                    In::Undo { card } => session::undo(desktop.as_ref(), card, &mut emit),
                    In::History => send(&serde_json::json!({"type": "history", "cards": engine::history(desktop.as_ref())})),
                    In::Cancel => {}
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
