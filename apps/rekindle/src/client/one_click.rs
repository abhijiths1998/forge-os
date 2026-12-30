//! "Update": one click and one password, then everything by itself. The run is
//! a process of its own, so closing the window does not stop it; the page reads
//! where it is from `run.json` and tells it things through `run.command`.
//!
//! The root part is started first (that is when the password is asked), gets
//! the download when it is there, and stays for the one answer about restarting.
//! Its permission ends when this process does: its input closes.

use super::*;
use crate::progress::{self, Model, Step};
use crate::session::Session;
use crate::sys::power_ok;
use std::process::{Child, ChildStdin};
use std::sync::mpsc::{Receiver, RecvTimeoutError, channel};
use std::time::{Duration, Instant};

/// What the page shows of a run.
#[derive(Serialize, Deserialize, Default, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Progress {
    /// "updating", "paused", "consent", "countdown", "waiting-restart" or "later".
    pub state: String,
    /// What is going on, in plain words.
    pub line: String,
    /// 0 to 100; none where nobody can tell how long it takes.
    pub percent: Option<u8>,
    /// Left until the restart.
    pub seconds: u32,
    /// Step `step` of `steps`; both 0 where there are none to speak of.
    pub step: u8,
    pub steps: u8,
    /// This step can take minutes.
    pub long: bool,
    /// When the run began, and when its number or words last changed.
    pub started: u64,
    pub moved: u64,
    #[serde(skip)]
    model: Model,
    #[serde(skip)]
    written: (u8, u8),
}

const WORDS: [&str; 7] = ["restart", "later", "tonight", "cancel", "pause", "resume", "without-undo"];
const CANCELLED: &str = "cancelled";

impl Progress {
    /// Sets the step and gives the number to show for it.
    fn reach(&mut self, step: Step, fraction: f64) -> Option<u8> {
        let at = if step == Step::Finish && fraction >= 1.0 { self.model.done() } else { self.model.at(step, fraction) };
        (self.step, self.steps, self.long) = (at.step, at.of, step.long());
        Some(at.percent)
    }
}

/// The countdown's notification, which goes when the countdown does: cancelled,
/// put off, held up or run out.
struct Notice<'a> {
    client: &'a Client,
    /// Where the notification's number is written.
    at: PathBuf,
}

impl Drop for Notice<'_> {
    fn drop(&mut self) {
        self.client.withdraw(&self.at);
    }
}

/// The root part, waiting for us.
struct Helper {
    child: Child,
    stdin: Option<ChildStdin>,
    said: Receiver<serde_json::Value>,
    /// Its last words about why it stops.
    refused: Option<String>,
    error: Option<String>,
}

impl Helper {
    /// The next thing it says; None when nothing was said for `wait`.
    fn hear(&mut self, wait: Duration) -> Result<Option<serde_json::Value>, ()> {
        match self.said.recv_timeout(wait) {
            Ok(v) => {
                if let Some(w) = v["refused"].as_str() {
                    self.refused = Some(w.into());
                }
                if let Some(w) = v["error"].as_str() {
                    self.error = Some(w.into());
                }
                Ok(Some(v))
            }
            Err(RecvTimeoutError::Timeout) => Ok(None),
            Err(RecvTimeoutError::Disconnected) => Err(()),
        }
    }

    fn gone(&mut self) -> bool {
        matches!(self.child.try_wait(), Ok(Some(_)))
    }

    /// Whether it did what was asked; else why not.
    fn end(mut self) -> Result<(), (i32, String)> {
        drop(self.stdin.take());
        while self.hear(Duration::from_secs(3600)).is_ok_and(|v| v.is_some()) {}
        let status = self.child.wait().map_err(|e| (1, e.to_string()))?;
        if status.success() {
            return Ok(());
        }
        let said = self.refused.or(self.error).unwrap_or_else(|| "The part that installs stopped unexpectedly.".into());
        Err((status.code().unwrap_or(1), said))
    }

    fn tell(&mut self, word: &str) -> Result<(), String> {
        let to = self.stdin.as_mut().ok_or("no pipe")?;
        writeln!(to, "{word}").and_then(|()| to.flush()).map_err(|_| "The part that installs has stopped.".to_string())
    }
}

/// The tests shorten the waits; a package can't.
fn seconds(_name: &str, usual: u64) -> u64 {
    #[cfg(feature = "test-hooks")]
    if let Some(v) = std::env::var(format!("REKINDLE_{_name}")).ok().and_then(|v| v.parse().ok()) {
        return v;
    }
    usual
}

impl Client {
    /// The run that is going on, if one is.
    pub fn running(&self) -> Option<Progress> {
        let held = self.state.join("update.lock");
        (held.exists() && lock(&held).is_none()).then(|| read_json(&self.state.join("run.json")))
    }

    /// Hands a word to the run; false if there is none.
    pub fn tell_run(&self, word: &str) -> Result<bool, String> {
        if !WORDS.contains(&word) || self.running().is_none() {
            return Ok(false);
        }
        write_atomic(&self.state.join("run.command"), word.as_bytes()).map_err(|e| e.to_string())?;
        Ok(true)
    }

    fn command_word(&self) -> Option<String> {
        let at = self.state.join("run.command");
        let word = std::fs::read_to_string(&at).ok()?;
        let _ = std::fs::remove_file(at);
        Some(word)
    }

    /// Writes where the run is. The number never goes back.
    fn show(&self, at: &mut Progress, state: &str, line: &str, percent: Option<u8>, left: u32) {
        let mut new = Progress {
            state: state.into(),
            line: line.into(),
            percent: percent.map(|p| p.max(at.percent.unwrap_or(0))),
            seconds: left,
            ..at.clone()
        };
        let moved = new.line != at.line || new.state != at.state || new.step != at.written.0 || new.percent.is_some_and(|p| Some(p) != at.percent);
        if !moved && new.seconds == at.seconds && new.percent.is_some() {
            return;
        }
        if moved {
            new.moved = feed::now();
        }
        new.written = (new.step, new.steps);
        // Kept, so that the number after an unnumbered step goes on from here.
        let kept = new.percent.or(at.percent);
        let _ = write_json(&self.state.join("run.json"), &new);
        *at = Progress { percent: kept, ..new };
    }

    /// The whole update. `without_undo` is a yes given beforehand.
    pub fn update(&self, without_undo: bool) -> Result<(), String> {
        let _held = lock(&self.state.join("update.lock")).ok_or("An update is already under way.")?;
        let _ = std::fs::remove_file(self.state.join("run.command"));
        // What a run that was killed left is not what this one is doing.
        let _ = std::fs::remove_file(self.state.join("run.json"));
        let mut at = Progress { started: feed::now(), ..Progress::default() };
        self.show(&mut at, "updating", "Looking for updates", Some(0), 0);
        let mut mine = self.mine();
        mine.note.clear();
        mine.failed.clear();
        mine.refused.clear();
        self.save(&mine)?;
        let done = self.run_update(&mut at, without_undo);
        let _ = std::fs::remove_file(self.state.join("run.command"));
        let _ = std::fs::remove_file(self.state.join("run.json"));
        match done {
            Ok(()) => Ok(()),
            Err(why) if why == CANCELLED => Ok(()),
            Err(why) => {
                let mut mine = self.mine();
                // Said on the page, whatever else it shows: nobody may have
                // been there to read it.
                if mine.failed.is_empty() && mine.refused.is_empty() {
                    mine.note = why.clone();
                }
                self.save(&mine)?;
                Err(why)
            }
        }
    }

    fn run_update(&self, at: &mut Progress, without_undo: bool) -> Result<(), String> {
        let session = Session::new(&self.sys);
        // A download that is already running is waited for, not doubled.
        self.wait_for_download(at, &session)?;
        let checked = self.check();
        let mine = self.mine();
        if let Err(why) = checked
            && !(mine.offline && mine.ready)
        {
            return Err(why);
        }
        let Some(available) = mine.available.clone() else {
            return Ok(());
        };
        // Everything that can be known to stop it is looked at before the
        // password, not an hour later.
        if !power_ok(&self.sys) {
            return Err("The battery is below 30 %. Plug the computer in first.".into());
        }
        let need = available.download_bytes.saturating_add(500 << 20);
        if !mine.ready && free_space(&self.cache) < need {
            return Err("There is not enough room for the download.".into());
        }
        // Root copies the download and installs at least as much again.
        let system = available.download_bytes.saturating_mul(2).saturating_add(1 << 30);
        if free_space(&self.sys.path("var")) < system {
            return Err(format!("The system disk needs at least {} GB free for this update.", system.div_ceil(1 << 30)));
        }

        at.model = Model::new(available.restart, progress::has_drivers(&self.sys));
        let percent = at.reach(Step::Download, 0.0);
        self.show(at, "updating", "Waiting for your password", percent, 0);
        let mut helper = self.start_helper(without_undo, &session)?;
        self.fetch_all(at, &mut helper, &session)?;
        let choice = self.choice_to_send();
        self.hand_over(at, &mut helper, &session, choice.as_deref())?;
        let prepared = self.prepare_with(at, &mut helper, &session, choice.as_deref())?;
        self.choice_taken(choice);
        let Some(prepared) = prepared else {
            // Applications only: done already.
            helper.end().map_err(|(code, why)| self.root_failed(code, why))?;
            let percent = at.reach(Step::Finish, 1.0);
            self.show(at, "updating", "Finished", percent, 0);
            let mut mine = self.mine();
            self.installed(&mut mine);
            mine.welcomed = State::load(&self.sys).when;
            return self.save(&mine);
        };
        self.restart_when_free(at, helper, &session, prepared)
    }

    /// Commands that end a run at any point before the restart is decided.
    fn stopped(&self, session: &Session, word: Option<&str>) -> Result<(), String> {
        if word == Some("cancel") {
            return Err(CANCELLED.into());
        }
        if session.ended() {
            return Err("You logged out before the update was finished.".into());
        }
        Ok(())
    }

    fn wait_for_download(&self, at: &mut Progress, session: &Session) -> Result<(), String> {
        let held = self.cache.join("download.lock");
        while held.exists() && lock(&held).is_none() {
            self.show(at, "updating", "Waiting for the download that is running", Some(0), 0);
            self.stopped(session, self.command_word().as_deref())?;
            std::thread::sleep(Duration::from_millis(500));
        }
        Ok(())
    }

    /// Asks for the password. The helper says "ready" once it has been given.
    fn start_helper(&self, without_undo: bool, session: &Session) -> Result<Helper, String> {
        let mut c = self.helper();
        c.args(["install", self.channel_name()]);
        if without_undo {
            c.arg("--without-undo");
        }
        let mut child = c.stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().map_err(|e| format!("pkexec: {e}"))?;
        let stdin = child.stdin.take();
        let out = child.stdout.take().ok_or("no pipe")?;
        let (send, said) = channel();
        std::thread::spawn(move || {
            for line in BufReader::new(out).lines().map_while(Result::ok) {
                if let Ok(v) = serde_json::from_str(&line)
                    && send.send(v).is_err()
                {
                    break;
                }
            }
        });
        let mut helper = Helper { child, stdin, said, refused: None, error: None };
        loop {
            match helper.hear(Duration::from_millis(500)) {
                Ok(Some(v)) if v["ready"] == true => return Ok(helper),
                Ok(_) => {}
                Err(()) => {
                    let dismissed = helper.child.wait().is_ok_and(|s| matches!(s.code(), Some(126 | 127)));
                    return Err(match helper.error {
                        Some(why) => why,
                        None if dismissed => "The password was not given.".into(),
                        None => "The update could not be started.".into(),
                    });
                }
            }
            if let Err(e) = self.stopped(session, self.command_word().as_deref()) {
                // The password window is pkexec's; ending it is enough.
                let _ = helper.child.kill();
                return Err(e);
            }
        }
    }

    /// Downloads what is not there yet, as a child of its own that "pause" can
    /// stop without taking the permission with it.
    fn fetch_all(&self, at: &mut Progress, helper: &mut Helper, session: &Session) -> Result<(), String> {
        loop {
            let mine = self.mine();
            if mine.ready {
                return Ok(());
            }
            let total = mine.available.as_ref().map_or(0, |a| a.download_bytes);
            let start = self.downloaded();
            let mut c = Command::new(std::env::current_exe().map_err(|e| e.to_string())?);
            let mut child = c
                .arg("download")
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .map_err(|e| format!("cannot start the download: {e}"))?;
            let mut paused = false;
            let status = loop {
                if let Some(status) = child.try_wait().map_err(|e| e.to_string())? {
                    break status;
                }
                let done = self.downloaded().saturating_sub(start).min(total);
                let line = format!("Downloading: {} MB of {} MB", done.div_ceil(1_000_000), total.div_ceil(1_000_000));
                let percent = at.reach(Step::Download, done as f64 / total.max(1) as f64);
                self.show(at, "updating", &line, percent, 0);
                let word = self.command_word();
                paused |= word.as_deref() == Some("pause");
                let stop = self.stopped(session, word.as_deref()).and_then(|()| {
                    if helper.gone() { Err("The part that installs stopped unexpectedly.".to_string()) } else { Ok(()) }
                });
                if paused || stop.is_err() {
                    // Its own group: curl and pacman go with it.
                    unsafe { libc::kill(-(child.id() as i32), libc::SIGTERM) };
                    let _ = child.kill();
                    let status = child.wait().map_err(|e| e.to_string())?;
                    stop?;
                    break status;
                }
                std::thread::sleep(Duration::from_millis(300));
            };
            let mine = self.mine();
            if mine.ready {
                return Ok(());
            }
            // Ended by a signal: paused, from here or from the command line.
            if paused || status.code().is_none() {
                self.show(at, "paused", "The download is paused", at.percent, 0);
                loop {
                    let word = self.command_word();
                    self.stopped(session, word.as_deref())?;
                    if word.as_deref() == Some("resume") {
                        break;
                    }
                    if helper.gone() {
                        return Err("The part that installs stopped unexpectedly.".into());
                    }
                    std::thread::sleep(Duration::from_millis(300));
                }
                continue;
            }
            return Err(if mine.offline {
                "The internet connection was lost. Try again when you are connected.".into()
            } else if !mine.refused.is_empty() {
                mine.refused
            } else if !mine.failed.is_empty() {
                mine.failed
            } else {
                "The download did not finish.".into()
            });
        }
    }

    fn downloaded(&self) -> u64 {
        [self.files(), self.cache.join("seed")]
            .iter()
            .flat_map(|d| std::fs::read_dir(d).into_iter().flatten().flatten())
            .filter_map(|e| e.metadata().ok())
            .filter(|m| m.is_file())
            .map(|m| m.len())
            .sum()
    }

    fn hand_over(&self, at: &mut Progress, helper: &mut Helper, session: &Session, choice: Option<&[u8]>) -> Result<(), String> {
        self.stopped(session, self.command_word().as_deref())?;
        let percent = at.reach(Step::Check, 0.0);
        self.show(at, "updating", "Handing over the download", percent, 0);
        let mut stdin = helper.stdin.take().ok_or("no pipe")?;
        // A helper that stops early breaks the pipe, and says why itself.
        let _ = self.send(&mut stdin, choice);
        helper.stdin = Some(stdin);
        Ok(())
    }

    fn root_failed(&self, code: i32, why: String) -> String {
        let mut mine = self.mine();
        if code == 3 {
            mine.refused = why.clone();
            mine.ready = false;
            mine.available = None;
            let _ = std::fs::remove_dir_all(self.files());
        } else {
            mine.failed = why.clone();
        }
        let _ = self.save(&mine);
        why
    }

    /// Follows root's steps. None: installed already. Else what names the
    /// prepared update, and whether a cancel came while it was being made.
    fn prepare_with(
        &self,
        at: &mut Progress,
        helper: &mut Helper,
        session: &Session,
        choice: Option<&[u8]>,
    ) -> Result<Option<bool>, String> {
        let mut cancelled = false;
        loop {
            let word = self.command_word();
            cancelled |= word.as_deref() == Some("cancel");
            if session.ended() {
                return Err("You logged out before the update was finished.".into());
            }
            let heard = helper.hear(Duration::from_millis(300));
            let v = match heard {
                Ok(Some(v)) => v,
                Ok(None) => continue,
                Err(()) => {
                    let (code, why) = match helper.child.wait() {
                        Ok(s) => (s.code().unwrap_or(1), helper.refused.take().or(helper.error.take())),
                        Err(e) => (1, Some(e.to_string())),
                    };
                    return Err(self.root_failed(code, why.unwrap_or_else(|| "The part that installs stopped unexpectedly.".into())));
                }
            };
            if v["waiting"] == true {
                return Ok(Some(cancelled));
            }
            if let Some(why) = v["ask"].as_str() {
                let why = why.trim_start_matches("NO-UNDO ");
                let _ = self.notify("updates", "Updates needs an answer", why);
                self.show(at, "consent", why, at.percent, 0);
                loop {
                    let word = self.command_word();
                    self.stopped(session, word.as_deref())?;
                    if word.as_deref() == Some("without-undo") {
                        break;
                    }
                    if helper.gone() {
                        return Err("The part that installs stopped unexpectedly.".into());
                    }
                    std::thread::sleep(Duration::from_millis(300));
                }
                helper.tell("without-undo")?;
                self.hand_over(at, helper, session, choice)?;
                continue;
            }
            let Some(step) = v["step"].as_str() else { continue };
            let graphics = v["driver"].as_str().is_none_or(|d| d.starts_with("nvidia"));
            let (line, step, fraction) = match step {
                "checking" => ("Checking the download", Step::Check, 0.1),
                "keys" => ("Updating the signing keys", Step::Check, 0.3),
                "working-out" => ("Working out what changes", Step::Check, 0.4),
                "downloading-system" => ("Getting the rest of the download", Step::Check, 0.6),
                "checking-files" => ("Checking the files", Step::Check, 0.8),
                "trying-drivers" => (Step::Trial.sentence(graphics), Step::Trial, v["fraction"].as_f64().unwrap_or(0.0)),
                "snapshot" => ("Keeping a way back", Step::Prepare, 0.5),
                "installing" => ("Installing", Step::Install, 0.0),
                "prepared" => ("Ready to install", Step::Prepare, 1.0),
                "applied" => return Ok(None),
                _ => continue,
            };
            let percent = at.reach(step, fraction);
            self.show(at, "updating", line, percent, 0);
        }
    }

    fn restart_when_free(&self, at: &mut Progress, mut helper: Helper, session: &Session, cancelled: bool) -> Result<(), String> {
        if cancelled {
            helper.tell("cancel")?;
            helper.end().map_err(|(_, why)| why)?;
            return Err(CANCELLED.into());
        }
        let countdown = Duration::from_secs(seconds("COUNTDOWN", 60));
        let Some(update) = self.prepared_id() else { return Ok(()) };
        // None while waiting, or after "Later".
        let mut until: Option<(Instant, Notice)> = None;
        let mut later = false;
        let mut told = String::new();
        let mut looked = Instant::now() - Duration::from_secs(60);
        let mut busy = None;
        loop {
            // Cancelled from elsewhere, installed, or another one prepared.
            if self.prepared_id().as_ref() != Some(&update) {
                return Ok(());
            }
            match self.command_word().as_deref() {
                Some("cancel") => {
                    helper.tell("cancel")?;
                    return helper.end().map_err(|(_, why)| why);
                }
                Some("restart") => {
                    drop(until.take());
                    return self.restart_into(helper);
                }
                Some("later") => {
                    later = true;
                    until = None;
                }
                Some("tonight") => {
                    helper.tell("tonight")?;
                    helper.end().map_err(|(_, why)| why)?;
                    return Ok(());
                }
                _ => {}
            }
            // Logged out: the helper's input closes with this process, and the
            // prepared update installs at the next restart.
            if session.ended() || helper.gone() {
                return Ok(());
            }
            if looked.elapsed() >= Duration::from_secs(seconds("POLL", 3)) {
                looked = Instant::now();
                busy = if later { None } else { session.busy() };
            }
            if later {
                self.show(at, "later", "", at.percent, 0);
            } else if let Some(why) = &busy {
                until = None;
                // Without a notification the page still says it.
                if told != *why {
                    told = why.clone();
                    let _ = self.notify("updates", "The update is ready; the restart waits", why);
                }
                self.show(at, "waiting-restart", why, at.percent, 0);
            } else {
                let end = until
                    .get_or_insert_with(|| (Instant::now() + countdown, self.announce_restart(countdown.as_secs(), &update)))
                    .0;
                let left = end.saturating_duration_since(Instant::now());
                if left.is_zero() {
                    // Looked at once more, at the last moment.
                    busy = session.busy();
                    if busy.is_none() {
                        drop(until.take());
                        return self.restart_into(helper);
                    }
                    continue;
                }
                told.clear();
                let left = left.as_secs_f64().ceil() as u32;
                self.show(at, "countdown", "Restarting to finish the update. Save your work", at.percent, left);
            }
            std::thread::sleep(Duration::from_millis(250));
        }
    }

    fn restart_into(&self, mut helper: Helper) -> Result<(), String> {
        helper.tell("restart")?;
        helper.end().map_err(|(_, why)| why)?;
        self.sys.run("systemctl", &["reboot"]).map(|_| ()).map_err(|_| {
            "The computer could not be restarted by itself. Restart it, and the update installs.".into()
        })
    }

    /// A countdown nobody can see is no warning: a notification with both
    /// answers, and the page if it is not open. The answers name the update.
    fn announce_restart(&self, seconds: u64, update: &str) -> Notice<'_> {
        let head = format!("Restarting in {seconds} seconds");
        let text = "Save your work to let the update install.";
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_nanos());
        let notice = Notice { client: self, at: self.state.join(format!("countdown.{now}")) };
        if !self.sys.is_real() {
            let _ = self.sys.run("notify-send", &[&head, text, "--for", update]);
            let _ = std::fs::write(&notice.at, "7\n");
            return notice;
        }
        // The first line is the notification's number, the second the answer.
        let script = "notify-send -p -a Forge -i org.forgeos.temper -u critical -t \"$3\" -A restart='Restart now' -A later='Later' -- \"$1\" \"$2\" >\"$4\"; a=$(sed -n 2p \"$4\" 2>/dev/null); [ -n \"$a\" ] && exec rekindle \"$a\" --for \"$5\"";
        let mut c = Command::new("/usr/bin/systemd-run");
        c.args(["--user", "--collect", "--quiet", "--", "/usr/bin/sh", "-c", script, "sh", &head, text])
            .arg((seconds * 1000).to_string())
            .arg(&notice.at)
            .arg(update);
        let _ = output(&mut c);
        let seen = std::fs::metadata(self.state.join("seen")).and_then(|m| m.modified()).ok();
        if seen.is_none_or(|t| t.elapsed().is_ok_and(|e| e > Duration::from_secs(5))) {
            let mut c = Command::new("/usr/bin/systemd-run");
            c.args(["--user", "--collect", "--quiet", "--property=KillMode=process", "--", "/usr/bin/temper", "--page", "updates"]);
            let _ = output(&mut c);
        }
        notice
    }

    /// Takes a countdown's notification off the screen.
    fn withdraw(&self, at: &Path) {
        // Its number may still be on the way.
        let mut number = None;
        for _ in 0..20 {
            number = std::fs::read_to_string(at).ok().and_then(|s| s.lines().next()?.trim().parse::<u32>().ok());
            if number.is_some() {
                break;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        let _ = std::fs::remove_file(at);
        let Some(number) = number else { return };
        let mut c = if self.sys.is_real() { Command::new("/usr/bin/busctl") } else { self.sys.command("busctl") };
        let _ = output(c.args([
            "--user", "call", "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
            "org.freedesktop.Notifications", "CloseNotification", "u", &number.to_string(),
        ]));
    }

    /// The page's poll: it is open.
    pub fn seen(&self) {
        let _ = std::fs::create_dir_all(&self.state);
        let _ = std::fs::write(self.state.join("seen"), "");
    }
}
