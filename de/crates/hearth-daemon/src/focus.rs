//! Focus: which notifications are held, when a session ends, its breaks and
//! schedule, and the record of time spent in it.
//!
//! Nothing here ticks: [`run`] sleeps until the next minute that changes what
//! is shown, on a real-time timer that also wakes after a suspend and when
//! the clock is set. With Focus off and no schedule, no timer is armed.

use std::{
    collections::BTreeMap,
    io::Write,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use forge_ipc::{
    Config, FocusMode, FocusTotals, Notification,
    config::FocusProfile,
    focus as clock,
};
use serde::{Deserialize, Serialize};
use tokio::sync::Notify;

use crate::{notifications, state::Hub};

/// Most notifications kept for the end.
const HELD_CAP: usize = 200;
/// Most sessions kept in the record.
const RECORD_CAP: usize = 2000;
const MINUTE: i64 = 60_000;

/// The clocks a session is measured by.
#[derive(Clone, Debug, Default)]
pub struct Now {
    /// Unix milliseconds: what "until 17:30" means.
    pub wall: i64,
    /// Since boot, asleep included, unmoved by setting the clock: what "for
    /// 45 minutes" means.
    pub boot: i64,
    /// Since boot, awake only: what the record counts.
    pub mono: i64,
    pub boot_id: String,
}

impl Now {
    pub fn current() -> Now {
        let read = |clock| {
            let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
            // SAFETY: writes the one timespec given.
            unsafe { libc::clock_gettime(clock, &mut t) };
            t.tv_sec as i64 * 1000 + t.tv_nsec as i64 / 1_000_000
        };
        Now {
            wall: read(libc::CLOCK_REALTIME),
            boot: read(libc::CLOCK_BOOTTIME),
            mono: read(libc::CLOCK_MONOTONIC),
            boot_id: crate::util::read_trim("/proc/sys/kernel/random/boot_id").unwrap_or_default(),
        }
    }
}

/// What a notification says about itself, beyond what is shown.
#[derive(Clone, Debug, Default)]
pub struct Origin {
    /// The desktop's own (low battery, Focus itself).
    pub desktop: bool,
    /// The box it comes from, as Flatpak or Touchstone knows it. Its
    /// `category`, sound, `desktop-entry` and names are its own words.
    pub boxed: Option<String>,
    pub category: String,
    pub sound: String,
    pub entry: String,
}

/// Programs whose business is to ring.
const RINGERS: [&str; 6] = ["org.gnome.clocks", "org.kde.kclock", "org.gnome.Calls", "org.forgeos.daymark", "Daymark", "Focus timer"];

/// Whether the box `id` is one of `apps`: by that id alone, never by what it
/// calls itself.
fn box_among(apps: &[String], id: &str) -> bool {
    // Smelter's menu entry for what it unpacked (`unpacked.<name>.h<hash>`).
    let made = id.strip_prefix("unpacked.").and_then(|r| r.rsplit_once(".h")).map(|(name, _)| format!("smelter-{name}"));
    apps.iter().any(|a| a == id || a.strip_suffix(".desktop") == Some(id) || Some(a) == made.as_ref())
}

/// An alarm or an incoming call, by the freedesktop category and sound names
/// or by who sends it. A box says what it likes, so its word counts only if
/// it is one of `apps`, the ones allowed.
pub fn rings(apps: &[String], n: &Notification, o: &Origin) -> bool {
    let category = o.category.as_str();
    let says = category.starts_with("call") || category.starts_with("alarm") || category.starts_with("x-forge.alarm")
        || matches!(o.sound.as_str(), "alarm-clock-elapsed" | "phone-incoming-call");
    match &o.boxed {
        Some(id) => says && box_among(apps, id),
        None => says || RINGERS.iter().any(|r| [&n.app_name, &n.app_icon, &o.entry].iter().any(|s| s.eq_ignore_ascii_case(r))),
    }
}

/// The ways one app is written: "org.telegram.desktop" is also "telegram".
fn spellings(id: &str) -> Vec<String> {
    let id = id.trim().to_lowercase();
    let id = id.strip_suffix(".desktop").unwrap_or(&id).to_string();
    let last = id.rsplit('.').next().unwrap_or_default().to_string();
    [id, last].into_iter().filter(|s| !s.is_empty()).collect()
}

/// Whether `n` is from one of `apps`; `name_of` gives a desktop id's shown name.
fn from_app(apps: &[String], n: &Notification, o: &Origin, name_of: &dyn Fn(&str) -> String) -> bool {
    if let Some(id) = &o.boxed {
        return box_among(apps, id);
    }
    let said: Vec<String> = [n.app_name.as_str(), n.app_icon.as_str(), o.entry.as_str()].iter().flat_map(|s| spellings(s)).collect();
    apps.iter().any(|a| {
        let mut wanted = spellings(a);
        wanted.push(name_of(a.strip_suffix(".desktop").unwrap_or(a)).to_lowercase());
        wanted.iter().any(|w| said.contains(w))
    })
}

/// Whether the title names `person`, as a word of its own.
fn names(title: &str, person: &str) -> bool {
    let (title, person) = (title.to_lowercase(), person.trim().to_lowercase());
    !person.is_empty()
        && title.match_indices(&person).any(|(i, _)| {
            let word = |c: Option<char>| c.is_some_and(char::is_alphanumeric);
            !word(title[..i].chars().next_back()) && !word(title[i + person.len()..].chars().next())
        })
}

/// Whether a notification comes through while `p` is on.
pub fn passes(p: &FocusProfile, n: &Notification, o: &Origin, name_of: &dyn Fn(&str) -> String) -> bool {
    o.desktop
        || rings(&p.allow_apps, n, o)
        || p.allow_urgent && n.urgency >= 2
        || from_app(&p.allow_apps, n, o, name_of)
        || p.allow_people.iter().any(|x| names(&n.summary, x))
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
struct Session {
    profile: FocusProfile,
    since_ms: i64,
    /// None: until turned off. For a length of time it follows the clock.
    until_ms: Option<i64>,
    since_boot: i64,
    /// Set for a length of time: the clock being set doesn't move it.
    until_boot: Option<i64>,
    boot_id: String,
    /// The awake clock when `carried` was last brought up to date, and the
    /// boot that clock belongs to.
    mono_since: i64,
    mono_boot: String,
    /// Awake time counted up to then.
    carried: i64,
    scheduled: bool,
    on_break: bool,
}

impl Session {
    /// Milliseconds to the end.
    fn left(&self, now: &Now) -> Option<i64> {
        match self.until_boot {
            Some(t) if self.boot_id == now.boot_id => Some(t - now.boot),
            _ => self.until_ms.map(|t| t - now.wall),
        }
    }

    fn elapsed(&self, now: &Now) -> i64 {
        if self.boot_id == now.boot_id { now.boot - self.since_boot } else { now.wall - self.since_ms }.max(0)
    }

    /// Awake time in this session, never more than it was to last.
    fn counted(&self, now: &Now) -> i64 {
        let here = if self.mono_boot == now.boot_id { (now.mono - self.mono_since).max(0) } else { 0 };
        let all = self.carried + here;
        self.until_ms.map_or(all, |end| all.min(end - self.since_ms))
    }

    /// Notes the awake time so far, so that a restart doesn't lose it.
    fn note(&mut self, now: &Now) {
        self.carried = self.counted(now);
        (self.mono_since, self.mono_boot) = (now.mono, now.boot_id.clone());
    }

    /// (on a break, milliseconds to the change), with breaks.
    fn phase(&self, now: &Now) -> Option<(bool, i64)> {
        let work = i64::from(self.profile.work_minutes) * MINUTE;
        let rest = i64::from(self.profile.break_minutes) * MINUTE;
        if work == 0 || rest == 0 {
            return None;
        }
        let at = self.elapsed(now) % (work + rest);
        Some(if at < work { (false, work - at) } else { (true, work + rest - at) })
    }
}

/// Kept in `focus.json`, so that a restart goes on where it was.
#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
struct Saved {
    session: Option<Session>,
    /// Scheduled stretches already started or turned off ("name@start").
    handled: Vec<String>,
    /// The profile used last.
    last: String,
}

#[derive(Default)]
struct Inner {
    /// Where the state and record are kept; None: nowhere (tests).
    dir: Option<PathBuf>,
    saved: Saved,
    held: Vec<Notification>,
}

#[derive(Default)]
pub struct Focus {
    inner: Mutex<Inner>,
    /// Something to work out again.
    pub changed: Notify,
}

#[derive(Serialize, Deserialize)]
struct Record {
    start_ms: i64,
    minutes: u32,
    profile: String,
}

fn write_private(path: &Path, text: &str) -> std::io::Result<()> {
    use std::os::unix::fs::OpenOptionsExt;
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&tmp)?.write_all(text.as_bytes())?;
    std::fs::rename(tmp, path)
}

fn read_record(dir: &Path) -> Vec<Record> {
    std::fs::read_to_string(dir.join("focus-log.jsonl")).unwrap_or_default().lines().filter_map(|l| serde_json::from_str(l).ok()).collect()
}

impl Focus {
    /// Keep the state in `dir`, and take up what was there.
    pub fn open(&self, dir: PathBuf) {
        let mut g = self.inner.lock().unwrap();
        g.saved = std::fs::read_to_string(dir.join("focus.json")).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
        g.dir = Some(dir);
    }

    /// Note the time counted so far (the daemon is ending).
    pub fn save(&self, now: &Now) {
        let mut g = self.inner.lock().unwrap();
        if let Some(s) = &mut g.saved.session {
            s.note(now);
        }
        persist(&g);
    }

    /// The time spent: today, and the last seven days.
    pub fn totals(&self, now: &Now) -> FocusTotals {
        let dir = self.inner.lock().unwrap().dir.clone();
        let mut t = FocusTotals::default();
        let Some(dir) = dir else { return t };
        let today = clock::at(now.wall, 0, 0, 0);
        let week = clock::at(now.wall, -6, 0, 0);
        for r in read_record(&dir) {
            if r.start_ms >= week {
                t.week_minutes += r.minutes;
                t.week_sessions += 1;
                if r.start_ms >= today {
                    t.today_minutes += r.minutes;
                }
            }
        }
        t
    }

    pub fn clear_record(&self) -> Result<(), String> {
        let Some(dir) = self.inner.lock().unwrap().dir.clone() else { return Ok(()) };
        match std::fs::remove_file(dir.join("focus-log.jsonl")) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.to_string()),
            _ => Ok(()),
        }
    }
}

fn persist(g: &Inner) {
    let Some(dir) = &g.dir else { return };
    let text = serde_json::to_string(&g.saved).unwrap_or_default();
    if let Err(e) = write_private(&dir.join("focus.json"), &text) {
        tracing::warn!("focus state: {e}");
    }
}

fn record(g: &Inner, s: &Session, now: &Now, config: &Config) {
    let minutes = (s.counted(now) / MINUTE) as u32;
    let Some(dir) = g.dir.as_ref().filter(|_| config.focus.record && minutes > 0) else { return };
    let mut all = read_record(dir);
    all.push(Record { start_ms: s.since_ms, minutes, profile: s.profile.name.clone() });
    let text: String = all.iter().skip(all.len().saturating_sub(RECORD_CAP)).filter_map(|r| serde_json::to_string(r).ok()).map(|l| l + "\n").collect();
    if let Err(e) = write_private(&dir.join("focus-log.jsonl"), &text) {
        tracing::warn!("focus record: {e}");
    }
}

fn mode(g: &Inner, s: &Session, now: &Now) -> FocusMode {
    let up = |ms: i64| ((ms.max(0) + MINUTE - 1) / MINUTE) as u32;
    FocusMode {
        profile: s.profile.name.clone(),
        since_ms: s.since_ms,
        until_ms: s.until_ms,
        minutes_left: s.left(now).map(up),
        on_break: s.on_break,
        phase_minutes_left: s.phase(now).map(|p| up(p.1)),
        held: g.held.len() as u32,
        distracting: s.profile.distracting.clone(),
        scheduled: s.scheduled,
    }
}

fn publish(hub: &Hub, g: &Inner, now: &Now) {
    hub.set(|s| &mut s.focus, g.saved.session.as_ref().map(|s| mode(g, s, now)));
}

/// How a session comes to its end.
#[derive(PartialEq)]
enum End {
    /// Its time was up.
    Time,
    /// Turned off.
    Off,
}

fn length(minutes: i64) -> String {
    match (minutes / 60, minutes % 60) {
        (0, 0) => "under a minute".into(),
        (0, m) => format!("{m} min"),
        (h, 0) => format!("{h} h"),
        (h, m) => format!("{h} h {m} min"),
    }
}

/// "3 held: Chat 2, Mail 1".
fn counted_by_app(held: &[Notification]) -> String {
    if held.is_empty() {
        return "nothing was waiting".into();
    }
    let mut by: BTreeMap<&str, usize> = BTreeMap::new();
    for n in held {
        *by.entry(n.app_name.as_str()).or_default() += 1;
    }
    let mut by: Vec<(&str, usize)> = by.into_iter().collect();
    by.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    let mut text: Vec<String> = by.iter().take(3).map(|(app, n)| format!("{app} {n}")).collect();
    if by.len() > 3 {
        text.push(format!("{} more apps", by.len() - 3));
    }
    format!("{} held: {}", held.len(), text.join(", "))
}

/// Ends the session: recorded, the held notifications put in the history, and
/// one summary of them.
fn end(hub: &Hub, config: &Config, now: &Now, how: End) {
    let (session, held) = {
        let mut g = hub.focus.inner.lock().unwrap();
        let Some(s) = g.saved.session.take() else { return };
        record(&g, &s, now, config);
        if how == End::Off {
            // The schedule doesn't start again what was just turned off.
            for p in &config.focus_profiles {
                if let Some((start, _)) = clock::window(p, now.wall) {
                    g.saved.handled.push(format!("{}@{start}", p.name));
                }
            }
        }
        let held = std::mem::take(&mut g.held);
        persist(&g);
        publish(hub, &g, now);
        (s, held)
    };
    notifications::release(hub, held.clone());
    if how == End::Time || !held.is_empty() {
        let minutes = (session.counted(now) + MINUTE / 2) / MINUTE;
        let body = format!("{} · {}, {}.", session.profile.name, length(minutes), counted_by_app(&held));
        notifications::post_focus(hub, "Focus ended", &body);
    }
}

/// The profile meant: by name, else the one used last, else the first.
fn profile(config: &Config, last: &str, name: &str) -> Result<FocusProfile, String> {
    let find = |n: &str| config.focus_profiles.iter().find(|p| p.name.eq_ignore_ascii_case(n)).cloned();
    if !name.is_empty() {
        return find(name).ok_or_else(|| {
            let all: Vec<&str> = config.focus_profiles.iter().map(|p| p.name.as_str()).collect();
            format!("no Focus profile \"{name}\" (there are: {})", all.join(", "))
        });
    }
    Ok(find(last).or_else(|| config.focus_profiles.first().cloned()).unwrap_or_else(|| FocusProfile { name: "Focus".into(), ..Default::default() }))
}

/// A new session in place of any running one. `minutes` (0: open) is a length
/// of time, `until_ms` a time of day.
fn begin(hub: &Hub, config: &Config, now: &Now, p: FocusProfile, minutes: u32, until_ms: Option<i64>, scheduled: bool) {
    let mut g = hub.focus.inner.lock().unwrap();
    if let Some(old) = g.saved.session.take() {
        record(&g, &old, now, config);
    }
    let lasts = (until_ms.is_none() && minutes > 0).then(|| i64::from(minutes) * MINUTE);
    g.saved.last = p.name.clone();
    g.saved.session = Some(Session {
        since_ms: now.wall,
        until_ms: until_ms.or(lasts.map(|l| now.wall + l)),
        since_boot: now.boot,
        until_boot: lasts.map(|l| now.boot + l),
        boot_id: now.boot_id.clone(),
        mono_since: now.mono,
        mono_boot: now.boot_id.clone(),
        carried: 0,
        scheduled,
        on_break: false,
        profile: p,
    });
    persist(&g);
    publish(hub, &g, now);
}

/// Turned on by hand.
pub fn start(hub: &Hub, config: &Config, now: &Now, name: &str, minutes: Option<u32>, until_ms: Option<i64>) -> Result<(), String> {
    let last = hub.focus.inner.lock().unwrap().saved.last.clone();
    let p = profile(config, &last, name)?;
    if until_ms.is_some_and(|t| t <= now.wall) {
        return Err("that time has passed".into());
    }
    let minutes = minutes.unwrap_or(p.minutes).min(7 * 24 * 60);
    begin(hub, config, now, p, minutes, until_ms, false);
    hub.focus.changed.notify_one();
    Ok(())
}

/// Turned off by hand.
pub fn stop(hub: &Hub, config: &Config, now: &Now) {
    end(hub, config, now, End::Off);
    hub.focus.changed.notify_one();
}

/// Brings everything up to `now`, and says when (wall milliseconds) to look
/// again; None: not until something changes.
pub fn tick(hub: &Hub, config: &Config, now: &Now) -> Option<i64> {
    let over = hub.focus.inner.lock().unwrap().saved.session.as_ref().is_some_and(|s| s.left(now).is_some_and(|l| l <= 0));
    if over {
        end(hub, config, now, End::Time);
    }
    let due = {
        let mut g = hub.focus.inner.lock().unwrap();
        // Old marks go: no stretch lasts two days.
        g.saved.handled.retain(|k| k.rsplit_once('@').and_then(|k| k.1.parse::<i64>().ok()).is_some_and(|t| t > now.wall - 2 * 24 * 60 * MINUTE));
        let free = g.saved.session.is_none();
        config.focus_profiles.iter().filter(|_| free).find_map(|p| {
            let (start, stop) = clock::window(p, now.wall)?;
            let key = format!("{}@{start}", p.name);
            (!g.saved.handled.contains(&key)).then(|| {
                g.saved.handled.push(key);
                (p.clone(), stop)
            })
        })
    };
    if let Some((p, stop)) = due {
        begin(hub, config, now, p, 0, Some(stop), true);
    }

    let mut notice = None;
    let wake = {
        let mut g = hub.focus.inner.lock().unwrap();
        let wake = match &mut g.saved.session {
            Some(s) => {
                // Changes made in Temper apply at once.
                if let Some(p) = config.focus_profiles.iter().find(|p| p.name == s.profile.name) {
                    s.profile = p.clone();
                }
                s.note(now);
                let phase = s.phase(now);
                let on_break = phase.is_some_and(|p| p.0);
                if on_break != s.on_break {
                    s.on_break = on_break;
                    notice = Some(if on_break {
                        ("Time for a break", format!("{} minutes off.", s.profile.break_minutes))
                    } else {
                        ("Back to it", format!("{} minutes of {}.", s.profile.work_minutes, s.profile.name))
                    });
                }
                let left = s.left(now);
                if let (Some(_), Some(left)) = (s.until_boot, left) {
                    let until = now.wall + left;
                    // The clock was set: the end is shown by the new one.
                    if s.until_ms.is_none_or(|t| (t - until).abs() > 1000) {
                        s.since_ms += until - s.until_ms.unwrap_or(until);
                        s.until_ms = Some(until);
                    }
                }
                // To the next whole minute of what is shown.
                let to_change = |ms: i64| (ms - 1).rem_euclid(MINUTE) + 1;
                [left, phase.map(|p| p.1)].into_iter().flatten().map(|ms| now.wall + to_change(ms)).min()
            }
            None => config.focus_profiles.iter().filter_map(|p| clock::next_start(p, now.wall)).min(),
        };
        persist(&g);
        publish(hub, &g, now);
        wake
    };
    if let Some((summary, body)) = notice {
        notifications::post_focus(hub, summary, &body);
    }
    wake
}

/// Whether `n` rings for the session that is on, so Quiet lets it by too.
pub fn rings_now(hub: &Hub, n: &Notification, o: &Origin) -> bool {
    let g = hub.focus.inner.lock().unwrap();
    g.saved.session.as_ref().is_some_and(|s| rings(&s.profile.allow_apps, n, o))
}

/// Holds `n` for the end if Focus says so (true), else forgets any held copy
/// of it.
pub fn hold(hub: &Hub, n: &Notification, transient: bool, o: &Origin, name_of: &dyn Fn(&str) -> String) -> bool {
    let mut g = hub.focus.inner.lock().unwrap();
    let held = g.saved.session.as_ref().is_some_and(|s| !s.on_break && !passes(&s.profile, n, o, name_of));
    let before = g.held.len();
    g.held.retain(|x| x.id != n.id);
    if held && !transient {
        g.held.push(n.clone());
        if g.held.len() > HELD_CAP {
            g.held.remove(0);
        }
    }
    let count = g.held.len() as u32;
    if count as usize != before {
        hub.modify(|s| {
            if let Some(f) = &mut s.focus {
                f.held = count;
            }
        });
    }
    held
}

/// Whether `id` is waiting for the end.
pub fn is_held(hub: &Hub, id: u32) -> bool {
    hub.focus.inner.lock().unwrap().held.iter().any(|n| n.id == id)
}

/// The app took a held notification back.
pub fn unhold(hub: &Hub, id: u32) {
    let mut g = hub.focus.inner.lock().unwrap();
    let before = g.held.len();
    g.held.retain(|n| n.id != id);
    if g.held.len() != before {
        let count = g.held.len() as u32;
        hub.modify(|s| {
            if let Some(f) = &mut s.focus {
                f.held = count;
            }
        });
    }
}

/// A timer on the wall clock that also fires when the clock is set.
struct Alarm(tokio::io::unix::AsyncFd<std::os::fd::OwnedFd>);

impl Alarm {
    fn new() -> std::io::Result<Alarm> {
        use std::os::fd::{FromRawFd, OwnedFd};
        // SAFETY: a new descriptor, owned from here on.
        let fd = unsafe { libc::timerfd_create(libc::CLOCK_REALTIME, libc::TFD_NONBLOCK | libc::TFD_CLOEXEC) };
        if fd < 0 {
            return Err(std::io::Error::last_os_error());
        }
        // SAFETY: fd is valid and nobody else's.
        let fd = unsafe { OwnedFd::from_raw_fd(fd) };
        // SAFETY: the AsyncFd owns the descriptor, open for as long as it lives.
        Ok(Alarm(unsafe { tokio::io::unix::AsyncFd::register(fd) }?))
    }

    /// Fire at `at` (wall milliseconds); None: not at all.
    fn set(&self, at: Option<i64>) {
        use std::os::fd::AsRawFd;
        let zero = libc::timespec { tv_sec: 0, tv_nsec: 0 };
        // A little late, never early: the minute must have turned.
        let value = at.map_or(0, |t| t + 20).max(0);
        let spec = libc::itimerspec {
            it_interval: zero,
            it_value: if at.is_some() { libc::timespec { tv_sec: (value / 1000) as _, tv_nsec: (value % 1000 * 1_000_000) as _ } } else { zero },
        };
        // SAFETY: the descriptor is ours and spec is valid.
        unsafe { libc::timerfd_settime(self.0.as_raw_fd(), libc::TFD_TIMER_ABSTIME | libc::TFD_TIMER_CANCEL_ON_SET, &spec, std::ptr::null_mut()) };
    }

    /// The time came, or the clock was set.
    async fn rang(&self) {
        use std::os::fd::AsRawFd;
        loop {
            let Ok(mut ready) = self.0.readable().await else { return std::future::pending().await };
            let mut count = 0u64;
            // SAFETY: reads at most the eight bytes of `count`.
            let n = unsafe { libc::read(self.0.as_raw_fd(), (&raw mut count).cast(), 8) };
            if n >= 0 || std::io::Error::last_os_error().raw_os_error() != Some(libc::EAGAIN) {
                return;
            }
            ready.clear_ready();
        }
    }
}

pub async fn run(hub: Arc<Hub>) {
    let alarm = match Alarm::new() {
        Ok(a) => a,
        Err(e) => {
            tracing::warn!("Focus can't keep time: {e}");
            return;
        }
    };
    loop {
        alarm.set(tick(&hub, &Config::load().0, &Now::current()));
        tokio::select! {
            _ = alarm.rang() => {}
            _ = hub.focus.changed.notified() => {}
        }
    }
}

#[cfg(test)]
#[path = "focus_tests.rs"]
mod tests;
