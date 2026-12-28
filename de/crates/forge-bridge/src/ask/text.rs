//! Text inside files, by ripgrep. The query is a literal string passed as an
//! argument (never through a shell). One search at a time: the next key kills
//! it, and it is gone after two seconds whatever happens.

use std::{
    collections::HashMap,
    io::{BufRead, BufReader, Read},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        Mutex,
        mpsc::{self, RecvTimeoutError},
    },
    time::{Duration, Instant},
};

use super::private::{Filter, secret_text};

const DEADLINE: Duration = Duration::from_secs(2);
/// Files looked at before the newest are picked.
const ENOUGH: usize = 60;

/// One line of a file with matches in it.
#[derive(Clone, Debug)]
pub struct Line {
    pub number: u32,
    pub text: String,
    /// Byte ranges of the matches (empty on a line of context).
    pub matches: Vec<(usize, usize)>,
}

/// The one rg that may be running: who may start it, and the process.
pub struct Slot {
    state: Mutex<(u64, Option<Child>)>,
}

impl Slot {
    pub const fn new() -> Self {
        Slot { state: Mutex::new((0, None)) }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, (u64, Option<Child>)> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Kills whatever runs for a search older than `seq`, and refuses those
    /// that have not started yet.
    pub fn cancel(&self, seq: u64) {
        let mut s = self.lock();
        if seq >= s.0 {
            s.0 = seq;
            reap(s.1.take());
        }
    }

    /// A newer search than `seq` has begun.
    pub fn stale(&self, seq: u64) -> bool {
        seq < self.lock().0
    }

    /// Starts `command` as search `seq`; its output, unless it is stale.
    pub fn start(&self, seq: u64, mut command: Command) -> Option<std::process::ChildStdout> {
        let mut s = self.lock();
        if seq < s.0 {
            return None;
        }
        s.0 = seq;
        reap(s.1.take());
        let mut child = command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
        let out = child.stdout.take();
        s.1 = Some(child);
        out
    }

    /// Ends search `seq`'s process, if it is still the one running.
    pub fn finish(&self, seq: u64) {
        let mut s = self.lock();
        if s.0 == seq {
            reap(s.1.take());
        }
    }

    pub fn current(&self, seq: u64) -> bool {
        self.lock().0 == seq
    }

    #[cfg(test)]
    pub fn pid(&self) -> Option<u32> {
        self.lock().1.as_ref().map(Child::id)
    }
}

fn reap(child: Option<Child>) {
    if let Some(mut c) = child {
        let _ = c.kill();
        let _ = c.wait();
    }
}

/// rg, at low priority, dying with this process.
fn ripgrep(home: &Path, filter: &Filter, patterns: &[String], context: u32, per_file: u32) -> Command {
    let mut c = Command::new("setpriv");
    c.args(["--pdeathsig", "KILL", "--", "nice", "-n", "10", "rg"]);
    c.args(["--no-config", "--no-messages", "--no-require-git", "--json", "--ignore-case", "--fixed-strings"]);
    c.args(["--threads", "2", "--max-filesize", "2M"]);
    c.arg(format!("--max-count={per_file}")).arg(format!("--context={context}"));
    for g in filter.globs() {
        c.arg(format!("--iglob={g}"));
    }
    for p in patterns {
        c.arg("-e").arg(p);
    }
    c.args(["--", "."]).current_dir(home);
    c
}

/// The files (relative to home) with the lines of each that rg reported,
/// newest file first. Only files the filter allows.
pub fn search(slot: &Slot, seq: u64, home: &Path, filter: &Filter, patterns: &[String], context: u32, per_file: u32) -> Vec<(PathBuf, Vec<Line>)> {
    let Some(out) = slot.start(seq, ripgrep(home, filter, patterns, context, per_file)) else { return Vec::new() };
    let (done, rest) = mpsc::channel::<()>();
    let files = std::thread::scope(|scope| {
        scope.spawn(move || {
            if rest.recv_timeout(DEADLINE) == Err(RecvTimeoutError::Timeout) {
                slot.finish(seq);
            }
        });
        let files = read(out, filter, Instant::now() + DEADLINE);
        drop(done);
        files
    });
    let current = slot.current(seq);
    slot.finish(seq);
    if !current {
        return Vec::new();
    }
    let mut files: Vec<_> = files.into_iter().map(|(p, l)| (std::fs::metadata(home.join(&p)).and_then(|m| m.modified()).ok(), p, l)).collect();
    files.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    files.into_iter().map(|(_, p, l)| (p, l)).collect()
}

fn read(out: impl Read, filter: &Filter, deadline: Instant) -> Vec<(PathBuf, Vec<Line>)> {
    let mut files: Vec<(PathBuf, Vec<Line>)> = Vec::new();
    // None: a file that is not allowed.
    let mut seen: HashMap<String, Option<usize>> = HashMap::new();
    for line in BufReader::new(out).split(b'\n') {
        let Ok(line) = line else { break };
        if Instant::now() > deadline {
            break;
        }
        let Ok(v) = serde_json::from_slice::<serde_json::Value>(&line) else { continue };
        if !matches!(v["type"].as_str(), Some("match" | "context")) {
            continue;
        }
        // Names and lines that are not text come as base64: left out.
        let data = &v["data"];
        let (Some(path), Some(text)) = (data["path"]["text"].as_str(), data["lines"]["text"].as_str()) else { continue };
        let path = path.strip_prefix("./").unwrap_or(path);
        let at = *seen.entry(path.to_string()).or_insert_with(|| {
            (files.len() < ENOUGH && filter.allows(Path::new(path))).then(|| {
                files.push((PathBuf::from(path), Vec::new()));
                files.len() - 1
            })
        });
        let Some(at) = at else {
            if files.len() >= ENOUGH {
                break;
            }
            continue;
        };
        if secret_text(text) {
            continue;
        }
        let matches = data["submatches"]
            .as_array()
            .map(|m| m.iter().filter_map(|s| Some((s["start"].as_u64()? as usize, s["end"].as_u64()? as usize))).collect())
            .unwrap_or_default();
        files[at].1.push(Line { number: data["line_number"].as_u64().unwrap_or(0) as u32, text: text.trim_end_matches(['\n', '\r']).to_string(), matches });
    }
    files.retain(|f| !f.1.is_empty());
    files
}

/// Text for one line of the interface: no control or direction characters.
pub fn clean(s: &str) -> String {
    s.chars()
        .map(|c| if c == '\t' || c == '\n' { ' ' } else { c })
        .filter(|c| !c.is_control() && !matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{feff}'))
        .collect()
}

/// The line around its first match: what comes before, the match, the rest.
pub fn around(line: &str, at: (usize, usize)) -> (String, String, String) {
    let (start, end) = at;
    let (Some(before), Some(matched), Some(after)) = (line.get(..start), line.get(start..end), line.get(end..)) else {
        return (clean(line).chars().take(120).collect(), String::new(), String::new());
    };
    let before = clean(before);
    let before = before.trim_start();
    let count = before.chars().count();
    let before = if count > 28 { format!("…{}", before.chars().skip(count - 28).collect::<String>()) } else { before.to_string() };
    (before, clean(matched).chars().take(80).collect(), clean(after).chars().take(100).collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ask::testing::Home;

    fn find(home: &Home, skip: &[String], query: &str) -> Vec<String> {
        let slot = Slot::new();
        let filter = Filter::new(home.path(), skip);
        search(&slot, 1, home.path(), &filter, &[query.to_string()], 0, 3).into_iter().map(|(p, _)| p.to_string_lossy().into_owned()).collect()
    }

    #[test]
    fn queries_are_literal() {
        let home = Home::new("literal");
        home.write("a.txt", "price (net) is [a.b*] $HOME `id` ; rm -rf x\n");
        home.write("b.txt", "--files and -e flags, \"quoted\" 'too' \\ back\n");
        home.write("c.txt", "aXbbbb\n");
        for q in ["(net)", "[a.b*]", "$HOME `id`", "; rm -rf x", "a.b*"] {
            assert_eq!(find(&home, &[], q), ["a.txt"], "{q}");
        }
        for q in ["--files", "-e flags", "\"quoted\"", "'too' \\", "--FILES"] {
            assert_eq!(find(&home, &[], q), ["b.txt"], "{q}");
        }
        assert!(find(&home, &[], "nowhere at all").is_empty());
    }

    #[test]
    fn what_is_skipped() {
        let home = Home::new("skipped");
        for f in ["keep.md", ".env", ".hidden/a.md", "server.pem", "passwords.txt", "node_modules/a.js", "left/out.md", "repo/ignored.log"] {
            home.write(f, "the needle\n");
        }
        home.write("repo/.gitignore", "*.log\n");
        home.write("big.txt", &format!("the needle\n{}", "x".repeat(3 << 20)));
        std::os::unix::fs::symlink(home.path().join(".env"), home.path().join("env-link.txt")).unwrap();
        assert_eq!(find(&home, &["left".into()], "needle"), ["keep.md"]);
    }

    #[test]
    fn lines_are_cut_around_the_match() {
        let line = format!("{} deposit is due\u{202e}\u{1b}", "word ".repeat(40));
        let at = line.find("deposit").unwrap();
        let (before, matched, after) = around(&line, (at, at + 7));
        assert!(before.starts_with('…') && before.len() < 40, "{before}");
        assert_eq!((matched.as_str(), after.as_str()), ("deposit", " is due"));
    }

    fn alive(pid: u32) -> bool {
        Path::new(&format!("/proc/{pid}")).exists()
    }

    #[test]
    fn the_next_key_kills_the_search() {
        let slot = Slot::new();
        let sleep = || {
            let mut c = Command::new("sleep");
            c.arg("30");
            c
        };
        let mut out = slot.start(1, sleep()).unwrap();
        let pid = slot.pid().unwrap();
        slot.cancel(2);
        assert!(!alive(pid), "killed and reaped");
        assert_eq!(out.read_to_end(&mut Vec::new()).unwrap(), 0);
        // A search that was overtaken before it started does not start.
        assert!(slot.start(1, sleep()).is_none());
        slot.start(2, sleep()).unwrap();
        let pid = slot.pid().unwrap();
        slot.start(3, sleep()).unwrap();
        assert!(!alive(pid));
        slot.finish(3);
        assert!(slot.pid().is_none());
    }

    #[test]
    fn two_hundred_keys_leave_nothing_behind() {
        let home = Home::new("keys");
        for i in 0..300 {
            home.write(&format!("d{}/f{i}.txt", i % 10), &"some line of words\n".repeat(200));
        }
        let slot = Slot::new();
        let filter = Filter::new(home.path(), &[]);
        std::thread::scope(|s| {
            let mut running = Vec::new();
            for seq in 1..=200u64 {
                slot.cancel(seq);
                let (slot, filter, home) = (&slot, &filter, home.path());
                running.push(s.spawn(move || search(slot, seq, home, filter, &["words".into()], 0, 3)));
                std::thread::sleep(Duration::from_millis(2));
            }
            slot.cancel(201);
        });
        assert!(slot.pid().is_none());
        // Nothing of ours still runs or waits to be reaped.
        let me = std::process::id().to_string();
        let children = std::fs::read_dir("/proc").unwrap().flatten().filter_map(|e| std::fs::read_to_string(e.path().join("stat")).ok()).filter(|stat| {
            let (name, rest) = stat.rsplit_once(')').unwrap_or((stat, ""));
            name.ends_with("(rg") && rest.split_whitespace().nth(1) == Some(me.as_str())
        });
        assert_eq!(children.count(), 0);
    }
}
