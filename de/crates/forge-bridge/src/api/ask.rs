//! The launcher's search inside files and Ask. The work is in crate::ask;
//! nothing here runs on the interface's thread.

use std::path::Path;

use flutter_rust_bridge::frb;

use crate::{
    ask::{self, Step, private::Filter, prompt::Turn, text},
    frb_generated::StreamSink,
};

pub(crate) static TYPING: text::Slot = text::Slot::new();

/// One row of text found inside a file.
#[derive(Clone, Debug)]
pub struct TextHit {
    pub path: String,
    pub name: String,
    /// The folder it is in, from home ("Documents/flat").
    pub folder: String,
    pub line: u32,
    /// The line around the match.
    pub before: String,
    pub matched: String,
    pub after: String,
}

fn hit(home: &Path, relative: &Path, line: u32, (before, matched, after): (String, String, String)) -> TextHit {
    TextHit {
        path: home.join(relative).to_string_lossy().into_owned(),
        name: relative.file_name().map(|n| text::clean(&n.to_string_lossy())).unwrap_or_default(),
        folder: relative.parent().map(|p| text::clean(&p.to_string_lossy())).filter(|p| !p.is_empty()).unwrap_or_else(|| "Home".into()),
        line,
        before,
        matched,
        after,
    }
}

/// A new key: the search for what was typed before it dies.
#[frb(sync)]
pub fn cancel_text_search(seq: u64) {
    TYPING.cancel(seq);
}

/// Files under home with `query` in them (literally, any case), newest first.
/// Empty if a newer search has begun.
pub fn search_text(seq: u64, query: String, skip: Vec<String>, limit: u32) -> Vec<TextHit> {
    let query = query.trim();
    if query.chars().count() < 3 || query.contains(['\n', '\0']) {
        return Vec::new();
    }
    let home = ask::Env::real().home;
    let filter = Filter::new(&home, &skip);
    text::search(&TYPING, seq, &home, &filter, &[query.to_string()], 0, 3)
        .into_iter()
        .take(limit as usize)
        .filter_map(|(path, lines)| {
            let line = lines.iter().find(|l| !l.matches.is_empty())?;
            Some(hit(&home, &path, line.number, text::around(&line.text, line.matches[0])))
        })
        .collect()
}

pub enum AskKind {
    Searching,
    Sources,
    Loading,
    Thinking,
    Chunk,
    Done,
    NothingFound,
    NoOllama,
    NoModel,
    NotLocal,
    Busy,
    Pulling,
    Pulled,
    Stopped,
    Failed,
}

/// One step of an answer. `text` and the rest mean what `kind` says.
pub struct AskEvent {
    pub kind: AskKind,
    /// A piece of the answer, an error, the model or the busy reason ("game",
    /// "memory"), the host that is not local, the command to run.
    pub text: String,
    /// The download's size in words.
    pub size: String,
    pub sources: Vec<TextHit>,
    pub from_files: bool,
    pub done: u64,
    pub total: u64,
}

pub struct AskTurn {
    pub question: String,
    pub answer: String,
    pub from_files: bool,
}

fn event(e: Step, home: &Path) -> AskEvent {
    let mut out =
        AskEvent { kind: AskKind::Failed, text: String::new(), size: String::new(), sources: Vec::new(), from_files: false, done: 0, total: 0 };
    out.kind = match e {
        Step::Searching => AskKind::Searching,
        Step::Sources(s) => {
            out.sources = s.into_iter().map(|(path, line, first)| hit(home, &path, line, (first, String::new(), String::new()))).collect();
            AskKind::Sources
        }
        Step::Loading => AskKind::Loading,
        Step::Thinking => AskKind::Thinking,
        Step::Chunk(c) => {
            out.text = c;
            AskKind::Chunk
        }
        Step::Done { from_files } => {
            out.from_files = from_files;
            AskKind::Done
        }
        Step::NothingFound => AskKind::NothingFound,
        Step::NoOllama { installed } => {
            out.text = if installed { "sudo systemctl enable --now ollama" } else { "sudo pacman -S ollama" }.into();
            out.from_files = installed;
            AskKind::NoOllama
        }
        Step::NoModel { model, size } => {
            (out.text, out.size) = (model, size);
            AskKind::NoModel
        }
        Step::NotLocal(h) => {
            out.text = h;
            AskKind::NotLocal
        }
        Step::Busy(why) => {
            out.text = why.into();
            AskKind::Busy
        }
        Step::Pulling { done, total } => {
            (out.done, out.total) = (done, total);
            AskKind::Pulling
        }
        Step::Pulled => AskKind::Pulled,
        Step::Stopped => AskKind::Stopped,
        Step::Failed(e) => {
            out.text = e;
            AskKind::Failed
        }
    };
    out
}

/// Stops the question or download older than `seq`.
#[frb(sync)]
pub fn cancel_ask(seq: u64) {
    ask::ASK.cancel(seq);
}

/// Answers a question with the local model, step by step.
#[allow(clippy::too_many_arguments)]
pub fn ask_local(seq: u64, question: String, history: Vec<AskTurn>, previous: Vec<String>, model: String, skip: Vec<String>, processor: bool, sink: StreamSink<AskEvent>) {
    std::thread::spawn(move || {
        let env = ask::Env::real();
        let previous = previous.iter().filter_map(|p| Path::new(p).strip_prefix(&env.home).ok()?.to_str().map(String::from)).collect();
        let history = history.into_iter().map(|t| Turn { question: t.question, answer: t.answer, from_files: t.from_files }).collect();
        let q = ask::Question { seq, text: question, history, previous, model, skip, processor };
        ask::ask(&env, &q, &mut |e| {
            let _ = sink.add(event(e, &env.home));
        });
    });
}

/// Downloads the model; only called after the user agreed.
pub fn pull_model(seq: u64, model: String, sink: StreamSink<AskEvent>) {
    std::thread::spawn(move || {
        let env = ask::Env::real();
        ask::pull(&env, seq, &model, &mut |e| {
            let _ = sink.add(event(e, &env.home));
        });
    });
}

/// Opens a file at a line, where the editor can; quoted for the compositor's
/// shell. None: open it the usual way.
fn open_command(editor: &str, terminal: &str, path: &str, line: u32) -> Option<String> {
    let quoted = format!("'{}'", path.replace('\'', "'\\''"));
    let program = editor.split_whitespace().next()?.rsplit('/').next()?;
    Some(match program {
        // Neovim runs in a terminal.
        "smithy" | "forge-code" | "nvim" | "vim" => format!("{terminal} -e {editor} +{line} -- {quoted}"),
        "code" | "codium" | "code-oss" | "vscodium" => format!("{editor} --goto {quoted}:{line}"),
        "kate" | "kwrite" => format!("{editor} --line {line} {quoted}"),
        _ => return None,
    })
}

/// Opens a search hit in the editor at its line.
pub fn open_at(path: String, line: u32, editor: String, terminal: String) -> Result<(), String> {
    let installed = editor.split_whitespace().next().is_some_and(|p| {
        p.contains('/') && Path::new(p).exists() || std::env::var("PATH").is_ok_and(|v| v.split(':').any(|d| Path::new(d).join(p).exists()))
    });
    match open_command(&editor, &terminal, &path, line).filter(|_| installed) {
        Some(command) => forge_ipc::Client::connect(&forge_ipc::comp_socket(), "hearth-shell")
            .and_then(|mut c| c.request(forge_ipc::Request::Launch { command: format!("{command} >/dev/null 2>&1") }))
            .map(|_| ())
            .map_err(|e| e.to_string()),
        None => crate::api::apps::open_path(path),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opening_at_a_line_quotes_the_path() {
        assert_eq!(open_command("smithy", "meniscus", "/h/a b's; rm.md", 4).unwrap(), "meniscus -e smithy +4 -- '/h/a b'\\''s; rm.md'");
        assert_eq!(open_command("code", "t", "/h/$(x)", 9).unwrap(), "code --goto '/h/$(x)':9");
        assert_eq!(open_command("gedit", "t", "/h/a", 1), None);
    }
}
