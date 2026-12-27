//! The model on this computer, for what the rules can't place. It may only
//! name actions from the list, and nothing it says is taken on trust.

use std::{
    net::SocketAddr,
    path::Path,
    process::{Command, Stdio},
    time::Duration,
};

use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    action::{Action, CATALOGUE, Level, SETTINGS_PAGES, Spot, Target, Wall},
    ollama::{self, Cancel},
    rules,
};

const MB: u64 = 1024 * 1024;
pub const MAX_ACTIONS: usize = 5;

#[derive(Clone)]
pub struct Config {
    /// The Ollama settings that apply, as written; none may point elsewhere.
    pub hosts: Vec<String>,
    pub model: String,
    pub game: fn() -> bool,
    /// Free graphics memory in bytes (None: no card of its own).
    pub card_free: fn() -> Option<u64>,
    pub memory_free: fn() -> u64,
    pub keep_alive: &'static str,
}

impl Config {
    /// As Forge Mind's: /etc/forge/mind.conf, then the user's, then the
    /// environment.
    pub fn real() -> Self {
        let home = std::path::PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
        let user = std::env::var_os("XDG_CONFIG_HOME").map(std::path::PathBuf::from).unwrap_or_else(|| home.join(".config")).join("forge/mind.conf");
        let (mut model, mut host) = ("qwen3:4b".to_string(), "127.0.0.1:11434".to_string());
        for file in [std::path::PathBuf::from("/etc/forge/mind.conf"), user] {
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
        let mut hosts = vec![host];
        if let Ok(h) = std::env::var("OLLAMA_HOST")
            && !h.trim().is_empty()
        {
            hosts.insert(0, h);
        }
        Config { hosts, model, game: gamemode, card_free, memory_free, keep_alive: "2m" }
    }

    fn address(&self) -> Result<SocketAddr, String> {
        let mut out = None;
        for h in &self.hosts {
            let a = ollama::local_address(h).ok_or_else(|| "Ollama is set to another computer, and I only use this one.".to_string())?;
            out = out.or(Some(a));
        }
        out.ok_or_else(|| "Ollama is not set up.".into())
    }

    fn full_name(&self) -> String {
        let m = &self.model;
        if m.rsplit('/').next().unwrap_or(m).contains(':') { m.clone() } else { format!("{m}:latest") }
    }

    fn models(&self, address: SocketAddr, path: &str) -> Result<Vec<(String, u64)>, String> {
        let mut v = Value::Null;
        ollama::request(address, "GET", path, "", Duration::from_secs(5), None, |x| v = x)?;
        Ok(v["models"].as_array().into_iter().flatten().map(|m| (m["name"].as_str().unwrap_or("").into(), m["size"].as_u64().unwrap_or(0))).collect())
    }

    /// The server to ask, or why the model can't be used now.
    pub fn ready(&self) -> Result<SocketAddr, String> {
        let address = self.address()?;
        let name = self.full_name();
        let have = self.models(address, "/api/tags").map_err(|_| "Ollama isn't running.".to_string())?;
        let size = have.iter().find(|m| m.0 == name).ok_or_else(|| format!("The model {name} isn't downloaded."))?.1;
        if (self.game)() {
            return Err("A game is running, so the model is left alone.".into());
        }
        let loaded = self.models(address, "/api/ps").unwrap_or_default().iter().any(|m| m.0 == name);
        if !loaded {
            // The weights and room for the context, on the card or else in memory.
            let enough = match (self.card_free)() {
                Some(free) => free >= size + 800 * MB,
                None => (self.memory_free)() >= size + 1500 * MB,
            };
            if !enough {
                return Err("There isn't enough free memory for the model right now.".into());
            }
        }
        Ok(address)
    }

    pub fn unload(&self) {
        if let Ok(a) = self.address() {
            let body = json!({"model": self.full_name(), "keep_alive": 0}).to_string();
            let _ = ollama::request(a, "POST", "/api/generate", &body, Duration::from_secs(5), None, |_| {});
        }
    }

    /// One chat; `chunk` gets the answer's text as it comes. Only
    /// message.content is read: what a thinking model thinks is not.
    fn chat(&self, system: &str, user: &str, format: Option<Value>, cancel: &Cancel, mut chunk: impl FnMut(&str)) -> Result<String, String> {
        let address = self.ready()?;
        let mut body = json!({
            "model": self.full_name(),
            "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
            "stream": true,
            "think": true,
            "keep_alive": self.keep_alive,
            "options": {"temperature": 0.1, "num_predict": 3000, "num_ctx": 4096},
        });
        if let Some(f) = format {
            body["format"] = f;
        }
        let mut all = String::new();
        ollama::request(address, "POST", "/api/chat", &body.to_string(), Duration::from_secs(240), Some(cancel), |v| {
            if let Some(c) = v["message"]["content"].as_str()
                && !c.is_empty()
                && all.len() < 1 << 16
            {
                all.push_str(c);
                chunk(c);
            }
        })
        .map_err(|e| format!("The model didn't answer: {e}."))?;
        Ok(all)
    }

    pub fn classify(&self, request: &str, cancel: &Cancel) -> Result<Verdict, String> {
        let text = self.chat(&instructions(), request, Some(schema()), cancel, |_| {})?;
        Ok(judge(request, &text))
    }

    pub fn answer(&self, request: &str, cancel: &Cancel, mut chunk: impl FnMut(&str)) -> Result<(), String> {
        const SYSTEM: &str = "You are Striker, a helper on a Linux desktop. Answer in at most 80 words of plain text. \
            If you are not sure, say so. You cannot do anything in this reply, so never claim to have done something.";
        let all = self.chat(SYSTEM, request, None, cancel, &mut chunk)?;
        if all.trim().is_empty() { Err("The model gave no answer.".into()) } else { Ok(()) }
    }
}

/// What came of the model's reply, once checked.
#[derive(Debug, PartialEq)]
pub enum Verdict {
    Do(Vec<Action>),
    Question,
    /// Ask the user instead.
    Ask(String),
}

fn instructions() -> String {
    let list: String = CATALOGUE.iter().map(|(n, v, d)| format!("- {n}: {d}. value: {}\n", if v.is_empty() { "empty" } else { v })).collect();
    format!(
        "You turn a request made to a desktop computer into JSON. You can only use these actions:\n{list}\n\
         kind is \"actions\" when the request asks for something on the list, \"question\" when it only asks for information, \
         and \"unclear\" otherwise (then put a short question to the user in text).\n\
         For each action give action, value and window. window names the app whose window is meant, or is \"current\", \
         or is \"opened\" for the app this request opens; leave it empty when no window is involved.\n\
         Settings pages are: {}.\n\
         Never invent numbers or names the request does not contain. If in doubt, use \"unclear\".",
        SETTINGS_PAGES.join(", ")
    )
}

fn schema() -> Value {
    json!({
        "type": "object",
        "properties": {
            "kind": {"type": "string", "enum": ["actions", "question", "unclear"]},
            "actions": {"type": "array", "maxItems": MAX_ACTIONS, "items": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "enum": CATALOGUE.iter().map(|c| c.0).collect::<Vec<_>>()},
                    "value": {"type": "string"},
                    "window": {"type": "string"},
                },
                "required": ["action", "value", "window"],
            }},
            "text": {"type": "string"},
        },
        "required": ["kind", "actions", "text"],
    })
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reply {
    kind: String,
    #[serde(default)]
    actions: Vec<Step>,
    #[serde(default)]
    text: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Step {
    action: String,
    #[serde(default)]
    value: String,
    #[serde(default)]
    window: String,
}

const UNSURE: &str = "I'm not sure what to do with that. Could you say it another way?";

/// Checks the model's reply against the list and against what was asked.
pub fn judge(request: &str, reply: &str) -> Verdict {
    let ask = || Verdict::Ask(UNSURE.into());
    let Ok(reply) = serde_json::from_str::<Reply>(reply.trim()) else { return ask() };
    match reply.kind.as_str() {
        "question" if reply.actions.is_empty() => Verdict::Question,
        "unclear" => {
            // Its question, if it is one line of plain words.
            let q = crate::engine::clip(reply.text.lines().next().unwrap_or(""));
            if q.ends_with('?') && !q.contains("://") { Verdict::Ask(q) } else { ask() }
        }
        "actions" if (1..=MAX_ACTIONS).contains(&reply.actions.len()) => {
            let said = rules::normalise(request);
            let padded = format!(" {said} ");
            if [" do not ", " never ", " not "].iter().any(|n| padded.contains(n)) {
                return ask();
            }
            let mut out = Vec::new();
            for s in &reply.actions {
                match Action::parse(&s.action, &s.value, &s.window) {
                    Err(q) => return Verdict::Ask(q),
                    Ok(a) => match grounded(&a, &said, request) {
                        Ok(()) => out.push(a),
                        Err(q) => return Verdict::Ask(q),
                    },
                }
            }
            Verdict::Do(out)
        }
        _ => ask(),
    }
}

/// Some word of `name` was in the request.
fn mentioned(name: &str, said: &str) -> bool {
    let said: Vec<&str> = said.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect();
    name.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| w.len() >= 2 && !["the", "app", "forge", "org", "my"].contains(w))
        .any(|w| said.iter().any(|s| *s == w || (w.len() >= 4 && (s.starts_with(w) || (s.len() >= 4 && w.starts_with(s))))))
}

/// A model's numbers and names must come from the request, not from itself.
fn grounded(a: &Action, said: &str, original: &str) -> Result<(), String> {
    let number = |n: u32| rules::number(said) == Some(n) || said.split(|c: char| !c.is_ascii_digit()).any(|w| w.parse() == Ok(n));
    let ok = |b: bool, q: &str| if b { Ok(()) } else { Err(q.to_string()) };
    let window = |t: &Target| match t {
        Target::Named(n) => ok(mentioned(n, said), "Which window do you mean?"),
        _ => Ok(()),
    };
    match a {
        Action::Volume(Level::Set(n)) => ok(number(*n), "What number should the volume be?"),
        Action::Brightness(Level::Set(n)) => ok(number(*n), "What number should the brightness be?"),
        Action::Workspace(Spot::Number(n)) => ok(number(*n), "Which workspace?"),
        Action::Move(t, n) => window(t).and_then(|()| ok(number(*n), "Which workspace?")),
        Action::Snap(t, _) | Action::Focus(t) | Action::Close(t) => window(t),
        Action::Timer { secs, .. } => ok(rules::duration(said) == Some(u64::from(*secs)), "How long should the timer be?"),
        Action::OpenApp(n) => ok(mentioned(n, said), "Which app should I open?"),
        Action::OpenPath(p) => {
            let leaf = Path::new(p).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            ok(p == "~" || mentioned(&leaf, said) || original.contains(p.as_str()), "Which file or folder?")
        }
        Action::Wallpaper(Wall::Named(n)) => ok(mentioned(n, said), "Which wallpaper?"),
        _ => Ok(()),
    }
}

/// The output of a command given at most `limit`.
fn output(program: &str, args: &[&str], limit: Duration) -> Option<String> {
    use std::io::Read;
    let mut child = Command::new(program).args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
    let mut out = child.stdout.take()?;
    let reader = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = out.read_to_string(&mut s);
        s
    });
    let end = std::time::Instant::now() + limit;
    while child.try_wait().ok()?.is_none() {
        if std::time::Instant::now() > end {
            let _ = child.kill();
            let _ = child.wait();
            return None;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    reader.join().ok()
}

fn gamemode() -> bool {
    output("gamemoded", &["-s"], Duration::from_secs(3)).is_some_and(|o| o.contains("is active"))
}

/// The most free memory any graphics card has.
fn card_free() -> Option<u64> {
    let mut best: Option<u64> = None;
    for e in std::fs::read_dir("/sys/class/drm").into_iter().flatten().flatten() {
        let read = |f: &str| std::fs::read_to_string(e.path().join("device").join(f)).ok()?.trim().parse::<u64>().ok();
        if let (Some(total), Some(used)) = (read("mem_info_vram_total"), read("mem_info_vram_used"))
            && total > 1024 * MB
        {
            best = best.max(Some(total.saturating_sub(used)));
        }
    }
    if Path::new("/proc/driver/nvidia/version").exists() {
        let free = output("nvidia-smi", &["--query-gpu=memory.free", "--format=csv,noheader,nounits"], Duration::from_secs(5));
        best = best.max(free.and_then(|o| o.lines().filter_map(|l| l.trim().parse::<u64>().ok()).max()).map(|m| m * MB));
    }
    best
}

fn memory_free() -> u64 {
    std::fs::read_to_string("/proc/meminfo")
        .ok()
        .and_then(|t| t.lines().find_map(|l| l.strip_prefix("MemAvailable:")?.trim().split(' ').next()?.parse::<u64>().ok()))
        .map_or(0, |kb| kb * 1024)
}
