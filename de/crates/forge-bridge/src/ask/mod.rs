//! Search inside files and Ask, for the launcher. It lives in the bridge (not
//! behind forge-mind's D-Bus) because the shell already streams from here and
//! needs no new client; forge-mind's rules and index are reused by running
//! `forge-mind ask --json`.

pub mod ollama;
pub mod private;
pub mod prompt;
pub mod text;

use std::{
    collections::{HashMap, HashSet},
    io::Read,
    net::SocketAddr,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::atomic::{AtomicU64, Ordering},
    time::{Duration, Instant},
};

use ollama::Cancel;
use private::Filter;
use prompt::{PASSAGES, PASSAGE_CHARS, Passage, Turn};
use serde_json::{Value, json};
use text::{Line, Slot};

pub static ASK: Cancel = Cancel::new();
/// Passages are gathered with their own rg, apart from the one for typing.
static PASSAGE_SEARCH: Slot = Slot::new();

const MB: u64 = 1024 * 1024;
const KEEP_ALIVE: &str = "2m";

/// Where things are; tests point it at made-up ones.
#[derive(Clone)]
pub struct Env {
    pub home: PathBuf,
    /// The Ollama setting that applies, as written ("127.0.0.1:11434").
    pub hosts: Vec<String>,
    /// Forge Mind's configured model.
    pub model: String,
    pub forge_mind: String,
    /// Whether a game is running under GameMode.
    pub game: fn() -> bool,
    /// Free memory on the graphics card, in bytes (None: no card of its own).
    pub card_free: fn() -> Option<u64>,
}

impl Env {
    pub fn real() -> Self {
        let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
        let user = std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".config")).join("forge/mind.conf");
        let (mut model, mut host) = ("qwen3:4b".to_string(), "127.0.0.1:11434".to_string());
        for file in [PathBuf::from("/etc/forge/mind.conf"), user] {
            let Ok(text) = std::fs::read_to_string(file) else { continue };
            for (k, v) in text.lines().filter_map(|l| l.split_once('=')) {
                match (k.trim(), v.trim()) {
                    ("model", v) if !v.is_empty() => model = v.into(),
                    ("ollama", v) if !v.is_empty() => host = v.into(),
                    _ => {}
                }
            }
        }
        if let Ok(m) = std::env::var("FORGE_MIND_MODEL")
            && !m.is_empty()
        {
            model = m;
        }
        // OLLAMA_HOST wins, but neither may point away from this computer.
        let mut hosts = vec![host];
        if let Ok(h) = std::env::var("OLLAMA_HOST")
            && !h.trim().is_empty()
        {
            hosts.insert(0, h);
        }
        Env { home, hosts, model, forge_mind: "forge-mind".into(), game: gamemode, card_free }
    }

    /// The server to talk to, or the setting that points elsewhere.
    pub fn address(&self) -> Result<SocketAddr, String> {
        let mut out = None;
        for h in &self.hosts {
            out = out.or(Some(ollama::local_address(h).ok_or_else(|| h.clone())?));
        }
        out.ok_or_else(|| "nothing".into())
    }
}

/// The output of a command, given at most `limit` to finish.
fn output(mut command: Command, limit: Duration) -> Option<String> {
    let mut child = command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
    let mut out = child.stdout.take()?;
    let reader = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = out.read_to_string(&mut s);
        s
    });
    let end = Instant::now() + limit;
    while child.try_wait().ok()?.is_none() {
        if Instant::now() > end {
            let _ = child.kill();
            let _ = child.wait();
            return None;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    reader.join().ok()
}

fn gamemode() -> bool {
    let mut c = Command::new("gamemoded");
    c.arg("-s");
    output(c, Duration::from_secs(3)).is_some_and(|o| o.contains("is active"))
}

/// The most free memory any graphics card has.
fn card_free() -> Option<u64> {
    let mut best: Option<u64> = None;
    // AMD says so in sysfs.
    for e in std::fs::read_dir("/sys/class/drm").into_iter().flatten().flatten() {
        let read = |f: &str| std::fs::read_to_string(e.path().join("device").join(f)).ok()?.trim().parse::<u64>().ok();
        if let (Some(total), Some(used)) = (read("mem_info_vram_total"), read("mem_info_vram_used"))
            // An integrated chip's small carve-out is not where a model goes.
            && total > 1024 * MB
        {
            best = best.max(Some(total.saturating_sub(used)));
        }
    }
    if Path::new("/proc/driver/nvidia/version").exists() {
        let mut c = Command::new("nvidia-smi");
        c.args(["--query-gpu=memory.free", "--format=csv,noheader,nounits"]);
        if let Some(o) = output(c, Duration::from_secs(5)) {
            best = best.max(o.lines().filter_map(|l| l.trim().parse::<u64>().ok()).max().map(|m| m * MB));
        }
    }
    best
}

/// How Ollama names a model: "qwen3" is "qwen3:latest".
pub fn full_name(model: &str) -> String {
    if model.rsplit('/').next().unwrap_or(model).contains(':') { model.into() } else { format!("{model}:latest") }
}

/// What a download will take, for the models Forge suggests.
pub fn download_size(model: &str) -> &'static str {
    match full_name(model).as_str() {
        "qwen3:1.7b" => "about 1.4 GB",
        "qwen3:4b" => "about 2.5 GB",
        "qwen3:8b" => "about 5.2 GB",
        "qwen3:14b" => "about 9.3 GB",
        "qwen3:0.6b" => "about 0.5 GB",
        _ => "size unknown, usually several GB",
    }
}

fn ollama_installed() -> bool {
    std::env::var("PATH").is_ok_and(|p| p.split(':').any(|d| Path::new(d).join("ollama").exists()))
}

#[derive(Debug, PartialEq, Clone)]
pub enum Step {
    /// Looking for passages in the files.
    Searching,
    /// The files the answer comes from (relative to home) with the line that
    /// matched; sent before the answer.
    Sources(Vec<(PathBuf, u32, String)>),
    Loading,
    Thinking,
    Chunk(String),
    /// `from_files`: the answer came from the user's files.
    Done { from_files: bool },
    NothingFound,
    /// Set up needed: the command to run.
    NoOllama { installed: bool },
    NoModel { model: String, size: String },
    NotLocal(String),
    /// Not on the graphics card now ("game" or "memory").
    Busy(&'static str),
    Pulling { done: u64, total: u64 },
    Pulled,
    Stopped,
    Failed(String),
}

pub struct Question {
    pub seq: u64,
    pub text: String,
    pub history: Vec<Turn>,
    /// The sources of the last answer (relative to home).
    pub previous: Vec<String>,
    /// Empty: Forge Mind's.
    pub model: String,
    pub skip: Vec<String>,
    /// On the processor: the card is left alone.
    pub processor: bool,
}

/// Name, size in bytes.
fn models(address: SocketAddr, path: &str) -> Result<Vec<(String, u64)>, String> {
    let v = ollama::call(address, "GET", path, "")?;
    Ok(v["models"].as_array().map(|m| m.iter().map(|m| (m["name"].as_str().unwrap_or("").to_string(), m["size"].as_u64().unwrap_or(0))).collect()).unwrap_or_default())
}

/// The model and server, or what is missing.
fn ready(env: &Env, model: &str) -> Result<(SocketAddr, String, u64), Step> {
    let address = env.address().map_err(Step::NotLocal)?;
    let model = full_name(if model.trim().is_empty() { &env.model } else { model.trim() });
    let have = models(address, "/api/tags").map_err(|_| Step::NoOllama { installed: ollama_installed() })?;
    let Some((_, size)) = have.into_iter().find(|(n, _)| *n == model) else {
        let size = download_size(&model).to_string();
        return Err(Step::NoModel { model, size });
    };
    Ok((address, model, size))
}

/// Answers a question, telling `emit` each step.
pub fn ask(env: &Env, q: &Question, emit: &mut dyn FnMut(Step)) {
    let end = run(env, q, emit).unwrap_or_else(|e| e);
    // A question that was stopped or replaced says nothing more.
    emit(if ASK.current(q.seq) { end } else { Step::Stopped });
}

fn run(env: &Env, q: &Question, emit: &mut dyn FnMut(Step)) -> Result<Step, Step> {
    let (address, model, size) = ready(env, &q.model)?;
    let from_files = prompt::about_files(&q.text, &q.history);
    let mut passages = Vec::new();
    if from_files {
        emit(Step::Searching);
        let found = gather(env, q);
        if found.is_empty() {
            return Ok(Step::NothingFound);
        }
        let mut sources: Vec<(PathBuf, u32, String)> = Vec::new();
        for f in &found {
            if !sources.iter().any(|s| s.0 == f.path) {
                sources.push((f.path.clone(), f.line, f.first.clone()));
            }
        }
        passages = found.into_iter().map(|f| Passage { file: f.path.to_string_lossy().into_owned(), text: f.text }).collect();
        emit(Step::Sources(sources));
    }
    if !ASK.current(q.seq) {
        return Ok(Step::Stopped);
    }
    let loaded = models(address, "/api/ps").unwrap_or_default().iter().any(|(n, _)| *n == model);
    if !q.processor {
        if (env.game)() {
            return Err(Step::Busy("game"));
        }
        // The weights, and room for the context.
        if !loaded && (env.card_free)().is_some_and(|free| free < size + 800 * MB) {
            return Err(Step::Busy("memory"));
        }
    }
    emit(if loaded && !q.processor { Step::Thinking } else { Step::Loading });
    let messages: Vec<Value> = prompt::messages(&q.text, &passages, &q.history).into_iter().map(|(role, content)| json!({"role": role, "content": content})).collect();
    let mut options = json!({"temperature": 0.2, "num_predict": 400, "num_ctx": 4096});
    if q.processor {
        options["num_gpu"] = json!(0);
    }
    let body = json!({"model": model, "messages": messages, "stream": true, "think": false, "keep_alive": KEEP_ALIVE, "options": options}).to_string();
    let mut thinking = false;
    let mut any = false;
    let result = ollama::stream(address, "/api/chat", &body, &ASK, q.seq, |v| {
        if let Some(c) = v["message"]["content"].as_str() {
            // A model that thinks out loud anyway is not shown doing it.
            let c = visible(c, &mut thinking);
            let c = if any { c } else { c.trim_start().to_string() };
            if !c.is_empty() {
                any = true;
                emit(Step::Chunk(c));
            }
        }
        Ok(())
    });
    if !ASK.current(q.seq) {
        return Ok(Step::Stopped);
    }
    if !q.processor {
        watch_games(env.clone(), address, model);
    }
    result.map_err(Step::Failed)?;
    Ok(if any { Step::Done { from_files } } else { Step::Failed("the model gave no answer".into()) })
}

/// The part of a chunk outside <think>…</think>.
fn visible(chunk: &str, thinking: &mut bool) -> String {
    let mut out = String::new();
    let mut rest = chunk;
    loop {
        let mark = if *thinking { "</think>" } else { "<think>" };
        match rest.split_once(mark) {
            Some((before, after)) => {
                if !*thinking {
                    out.push_str(before);
                }
                *thinking = !*thinking;
                rest = after;
            }
            None => {
                if !*thinking {
                    out.push_str(rest);
                }
                return out;
            }
        }
    }
}

/// While the model may still be on the card (two minutes), a game starting
/// takes it off at once.
fn watch_games(env: Env, address: SocketAddr, model: String) {
    static LATEST: AtomicU64 = AtomicU64::new(0);
    let mine = LATEST.fetch_add(1, Ordering::SeqCst) + 1;
    std::thread::spawn(move || {
        for _ in 0..26 {
            std::thread::sleep(Duration::from_secs(5));
            if LATEST.load(Ordering::SeqCst) != mine {
                return;
            }
            if (env.game)() {
                unload(address, &model);
                return;
            }
        }
    });
}

pub fn unload(address: SocketAddr, model: &str) {
    let _ = ollama::call(address, "POST", "/api/generate", &json!({"model": model, "keep_alive": 0}).to_string());
}

/// Downloads the model (only ever after the user agreed).
pub fn pull(env: &Env, seq: u64, model: &str, emit: &mut dyn FnMut(Step)) {
    let end = (|| {
        let address = env.address().map_err(Step::NotLocal)?;
        let model = full_name(if model.trim().is_empty() { &env.model } else { model.trim() });
        let body = json!({"model": model, "stream": true}).to_string();
        // Ollama reports each layer apart; together they are the download.
        let mut layers: HashMap<String, (u64, u64)> = HashMap::new();
        let mut last = Instant::now() - Duration::from_secs(1);
        let mut success = false;
        ollama::stream(address, "/api/pull", &body, &ASK, seq, |v| {
            success |= v["status"] == "success";
            if let (Some(d), Some(total)) = (v["digest"].as_str(), v["total"].as_u64()) {
                layers.insert(d.into(), (v["completed"].as_u64().unwrap_or(0), total));
                if last.elapsed() > Duration::from_millis(300) {
                    last = Instant::now();
                    let (done, total) = layers.values().fold((0, 0), |a, l| (a.0 + l.0, a.1 + l.1));
                    emit(Step::Pulling { done, total });
                }
            }
            Ok(())
        })
        .map_err(Step::Failed)?;
        Ok(if success { Step::Pulled } else { Step::Failed("the download did not finish".into()) })
    })()
    .unwrap_or_else(|e: Step| e);
    emit(if ASK.current(seq) { end } else { Step::Stopped });
}

// ---- passages ---------------------------------------------------------------

struct Found {
    path: PathBuf,
    line: u32,
    /// The first line that matched, to show on the source's row.
    first: String,
    text: String,
    score: usize,
}

/// Files Forge Mind picks for this request (relative to home).
fn mind(env: &Env, question: &str) -> (Vec<PathBuf>, bool) {
    let mut c = Command::new(&env.forge_mind);
    c.args(["ask", question, "--json"]).env("HOME", &env.home);
    let Some(v) = output(c, Duration::from_secs(4)).and_then(|o| serde_json::from_str::<Value>(&o).ok()) else { return (Vec::new(), false) };
    let f = &v["filters"];
    // Asked for by when or where, not only by words.
    let narrowed = ["after", "before", "place", "origin"].iter().any(|k| !f[*k].is_null()) || f["kinds"].as_array().is_some_and(|k| !k.is_empty());
    let files = v["results"].as_array().into_iter().flatten().filter_map(|r| Path::new(r["path"].as_str()?).strip_prefix(&env.home).ok().map(Path::to_path_buf)).collect();
    (files, narrowed)
}

/// The start of a text file, for one that was picked by its name.
fn head(home: &Path, file: &Path) -> Option<String> {
    let path = home.join(file);
    if std::fs::metadata(&path).ok()?.len() > 2 * MB {
        return None;
    }
    let mut bytes = Vec::new();
    std::fs::File::open(path).ok()?.take(4 * PASSAGE_CHARS as u64).read_to_end(&mut bytes).ok()?;
    if bytes.contains(&0) || bytes.starts_with(b"%PDF") {
        return None;
    }
    let text = String::from_utf8_lossy(&bytes);
    let text: String = text.lines().filter(|l| !private::secret_text(l)).collect::<Vec<_>>().join("\n").trim().chars().take(PASSAGE_CHARS).collect();
    (!text.is_empty()).then_some(text)
}

/// Those of `files` that .gitignore and the like do not hide.
fn unignored(home: &Path, filter: &Filter, files: &[PathBuf]) -> HashSet<PathBuf> {
    if files.is_empty() {
        return HashSet::new();
    }
    let folders: HashSet<PathBuf> = files.iter().map(|f| match f.parent() {
        Some(p) if !p.as_os_str().is_empty() => Path::new(".").join(p),
        _ => ".".into(),
    }).collect();
    let mut c = Command::new("rg");
    c.args(["--no-config", "--no-messages", "--no-require-git", "--files", "--max-depth", "1"]);
    for g in filter.globs() {
        c.arg(format!("--iglob={g}"));
    }
    c.arg("--").args(folders).current_dir(home);
    let listed = output(c, Duration::from_secs(2)).unwrap_or_default();
    let listed: HashSet<&str> = listed.lines().map(|l| l.strip_prefix("./").unwrap_or(l)).collect();
    files.iter().filter(|f| f.to_str().is_some_and(|s| listed.contains(s))).cloned().collect()
}

/// Lines that follow one another, as one passage.
fn blocks(lines: &[Line]) -> Vec<&[Line]> {
    let mut out = Vec::new();
    let mut start = 0;
    for i in 1..=lines.len() {
        if i == lines.len() || lines[i].number != lines[i - 1].number + 1 {
            out.push(&lines[start..i]);
            start = i;
        }
    }
    out
}

/// At most six short pieces of the user's files that bear on the question.
fn gather(env: &Env, q: &Question) -> Vec<Found> {
    let filter = Filter::new(&env.home, &q.skip);
    let mut words = prompt::keywords(&q.text);
    // A follow-up is about what was just asked, too.
    if let Some(last) = q.history.last().filter(|t| t.from_files) {
        for w in prompt::keywords(&last.question) {
            if !words.contains(&w) && words.len() < 8 {
                words.push(w);
            }
        }
    }
    let (named, narrowed) = mind(env, &q.text);
    let named: Vec<PathBuf> = named.into_iter().filter(|f| filter.allows(f)).take(12).collect();
    let named_set = unignored(&env.home, &filter, &named);
    let in_name = |f: &Path| {
        let n = f.to_string_lossy().to_lowercase();
        words.iter().filter(|w| n.contains(w.as_str())).count()
    };
    let mut found: Vec<Found> = Vec::new();
    if !words.is_empty() {
        for (path, lines) in text::search(&PASSAGE_SEARCH, q.seq, &env.home, &filter, &words, 1, 5) {
            let name = in_name(&path);
            let bonus = name * 5 + if named_set.contains(&path) { 3 } else { 0 };
            let mut mine: Vec<Found> = blocks(&lines)
                .into_iter()
                .filter_map(|b| {
                    let hit = b.iter().find(|l| !l.matches.is_empty())?;
                    let joined = b.iter().map(|l| l.text.as_str()).collect::<Vec<_>>().join("\n");
                    let lower = joined.to_lowercase();
                    let distinct = words.iter().filter(|w| lower.contains(w.as_str())).count();
                    // Cut around the match if the lines are long.
                    let text = if joined.chars().count() > PASSAGE_CHARS {
                        let (before, matched, after) = text::around(&hit.text, hit.matches[0]);
                        format!("{before}{matched}{after}")
                    } else {
                        joined
                    };
                    Some(Found { path: path.clone(), line: hit.number, first: text::clean(hit.text.trim()).chars().take(120).collect(), text, score: distinct * 10 + bonus })
                })
                .collect();
            mine.sort_by_key(|f| std::cmp::Reverse(f.score));
            found.extend(mine.into_iter().take(2));
        }
    }
    // Files picked by name, date or place whose words did not match: their start.
    let previous = q.previous.iter().map(PathBuf::from).filter(|f| filter.allows(f));
    let by_name = named.iter().filter(|f| named_set.contains(*f) && (in_name(f) > 0 || (narrowed && found.is_empty()))).cloned();
    let extra: Vec<PathBuf> = if found.is_empty() { by_name.chain(previous).collect() } else { by_name.collect() };
    for f in extra.into_iter() {
        if found.len() >= 3 * PASSAGES || found.iter().any(|x| x.path == f) {
            continue;
        }
        if let Some(text) = head(&env.home, &f) {
            let first = text::clean(text.lines().next().unwrap_or("")).chars().take(120).collect();
            found.push(Found { score: in_name(&f) * 5 + 3, path: f, line: 1, first, text });
        }
        if found.len() >= PASSAGES * 2 {
            break;
        }
    }
    found.sort_by_key(|f| std::cmp::Reverse(f.score));
    // Weak matches beside a strong one only mislead.
    if let Some(best) = found.first().map(|f| f.score) {
        found.retain(|f| f.score * 2 >= best);
    }
    found.truncate(PASSAGES);
    found
}

#[cfg(test)]
pub mod testing;
#[cfg(test)]
mod tests;
