//! The user's side: looks, downloads, and hands the download to the root part.
//! Nothing here is trusted by root.

use crate::bundle;
use crate::feed::{self, Channel, REPO, Refusal, Release};
use crate::plan::{self, Ask, Why, Worked};
use crate::root::{self, Phase, State};
use crate::sys::{Sys, free_space, lock, output, write_atomic};
use serde::{Deserialize, Serialize};
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

mod choice;
mod one_click;
mod security;
pub use one_click::Progress;

const HELPER: &str = "/usr/lib/rekindle/rekindle-root";
const SYSTEM_CACHE: &str = "var/cache/pacman/pkg";

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(default)]
pub struct Settings {
    /// "daily", "weekly" or "asked" (only when the user asks).
    pub look: String,
    /// Download by itself; never on a metered connection.
    pub download: bool,
    pub early: bool,
    /// Check installed programs against Arch's security list.
    pub security: bool,
}

/// Files of a release downloaded at the same time.
const AT_ONCE: usize = 5;
const NOT_THERE: &str = "A file of this version is not on the server.";

impl Default for Settings {
    fn default() -> Self {
        Settings { look: "daily".into(), download: true, early: false, security: true }
    }
}

/// Between the quiet downloads and between the notifications for Arch's
/// updates alone: a week, less what the timer's own spread can add.
const WEEK: u64 = 7 * 86400 - 4 * 3600;
const LARGEST: usize = 5;

/// One of the largest packages of Arch's that are coming.
#[derive(Serialize, Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Item {
    pub name: String,
    pub bytes: u64,
    /// Downloaded already.
    pub here: bool,
}

#[derive(Serialize, Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Available {
    pub version: String,
    /// A new Forge version, and not only system packages.
    pub forge: bool,
    pub notes: Vec<feed::Note>,
    /// What still has to come over the network.
    pub download_bytes: u64,
    /// The parts of that: Forge's and Arch's. None from before 2.0.2.
    pub forge_bytes: Option<u64>,
    pub system_bytes: Option<u64>,
    pub largest: Vec<Item>,
    /// The Forge parts that change.
    pub forge_packages: Vec<String>,
    pub system_packages: usize,
    /// The new version of the kernel in use.
    pub kernel: Option<String>,
    /// False: applications only, applied at once.
    pub restart: bool,
    pub urgent: String,
    /// Names this set of changes.
    pub set: String,
}

#[derive(Serialize, Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct Mine {
    pub checked: u64,
    pub serial: std::collections::BTreeMap<String, u64>,
    pub available: Option<Available>,
    /// Every file of `available` is here and was checked.
    pub ready: bool,
    pub offline: bool,
    pub refused: String,
    pub failed: String,
    /// Why the newest updates are not to be installed yet.
    pub waiting: String,
    /// Why only Forge's part of the offered update is installed.
    pub system_waits: String,
    pub held: Vec<String>,
    /// Those of `held` that Rekindle keeps back by itself.
    pub kept_back: Vec<String>,
    pub step: String,
    /// A set of changes the user would rather not be offered again.
    pub skipped: String,
    /// What the last notification was about; cleared by an installed update.
    pub notified: String,
    pub urgent_told: String,
    pub welcomed: u64,
    /// It was said once that the firewall is on.
    pub firewall_told: bool,
    /// Why the last "Update" stopped, when nothing else on the page says it.
    pub note: String,
    /// Bytes of the download that were here before it began.
    pub have: u64,
    /// When the timer last downloaded by itself, and for which news.
    pub fetched: u64,
    pub fetched_forge: String,
    pub fetched_urgent: String,
    /// When the last notification was shown.
    pub told: u64,
}

/// The clock of the weekly rhythm, which the tests can put forward.
fn now() -> u64 {
    #[cfg(feature = "test-hooks")]
    if let Some(later) = std::env::var("REKINDLE_LATER").ok().and_then(|v| v.parse::<u64>().ok()) {
        return feed::now() + later;
    }
    feed::now()
}

pub struct Client {
    pub sys: Sys,
    cache: PathBuf,
    config: PathBuf,
    state: PathBuf,
}

fn home_dir(var: &str, fallback: &str) -> PathBuf {
    std::env::var_os(var)
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(fallback))
        .join("rekindle")
}

fn read_json<T: Default + for<'a> Deserialize<'a>>(p: &Path) -> T {
    std::fs::read(p).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

fn read_json_strict<T: for<'a> Deserialize<'a>>(p: &Path) -> Result<T, String> {
    let b = std::fs::read(p).map_err(|e| format!("{}: {e}", p.display()))?;
    serde_json::from_slice(&b).map_err(|e| e.to_string())
}

fn write_json(p: &Path, v: &impl Serialize) -> Result<(), String> {
    let data = serde_json::to_vec_pretty(v).map_err(|e| e.to_string())?;
    write_atomic(p, &data).map_err(|e| format!("{}: {e}", p.display()))
}

enum Get {
    Offline(String),
    Failed(String),
}

type Trouble = Result<Refusal, Get>;

impl Client {
    pub fn new() -> Client {
        Client {
            sys: Sys::new(),
            cache: home_dir("XDG_CACHE_HOME", ".cache"),
            config: home_dir("XDG_CONFIG_HOME", ".config"),
            state: home_dir("XDG_STATE_HOME", ".local/state"),
        }
    }

    pub fn settings(&self) -> Settings {
        read_json(&self.config.join("settings.json"))
    }

    pub fn save_settings(&self, s: &Settings) -> Result<(), String> {
        write_json(&self.config.join("settings.json"), s)
    }

    pub fn mine(&self) -> Mine {
        read_json(&self.state.join("state.json"))
    }

    fn save(&self, m: &Mine) -> Result<(), String> {
        write_json(&self.state.join("state.json"), m)
    }

    fn channel_name(&self) -> &'static str {
        if self.settings().early { "early" } else { "stable" }
    }

    fn feed_base(&self) -> String {
        std::fs::read_to_string(self.sys.path("usr/share/rekindle/feed"))
            .map(|s| s.trim().trim_end_matches('/').to_string())
            .unwrap_or_default()
    }

    fn url(&self, channel: &Channel, f: &feed::File) -> String {
        let tag = if f.tag.is_empty() { &channel.tag } else { &f.tag };
        format!("{}/{tag}/{}", self.feed_base(), f.name)
    }

    /// Downloads `url` into `to`, going on where an earlier try stopped.
    fn fetch(&self, url: &str, to: &Path, max: u64) -> Result<(), Get> {
        let protocols = if cfg!(feature = "test-hooks") { "=https,http" } else { "=https" };
        for resume in [true, false] {
            if !resume {
                let _ = std::fs::remove_file(to);
            }
            let out = self
                .sys
                .command("curl")
                // -q first: no ~/.curlrc. A plain name, nothing about this computer.
                .args(["-q", "--fail", "--silent", "--show-error", "--location", "--user-agent", "rekindle"])
                .args(["--proto", protocols, "--proto-redir", protocols, "--connect-timeout", "20"])
                .args(["--speed-limit", "100", "--speed-time", "60", "--max-filesize", &max.to_string()])
                .args(["--continue-at", "-", "--output"])
                .arg(to)
                .args(["--", url])
                .output()
                .map_err(|e| Get::Failed(format!("curl: {e}")))?;
            if out.status.success() {
                return Ok(());
            }
            let said = String::from_utf8_lossy(&out.stderr).trim().to_string();
            match out.status.code() {
                Some(5 | 6 | 7 | 16 | 18 | 28 | 35 | 52 | 56 | 92) => return Err(Get::Offline(said)),
                // The server would not go on from there: start again.
                Some(22 | 33 | 36) if resume && to.exists() => continue,
                Some(23) => return Err(Get::Failed("There is not enough room for the download.".into())),
                Some(22) if said.ends_with("404") => return Err(Get::Failed(NOT_THERE.into())),
                Some(63) => return Err(Get::Failed("The server sent more than the listed size.".into())),
                _ => return Err(Get::Failed(said)),
            }
        }
        Err(Get::Failed("The download could not be started again.".into()))
    }

    /// The signed channel file and release, verified as far as the user's side
    /// can; root does it all again.
    fn feed(&self, mine: &mut Mine) -> Result<(Channel, Release), Trouble> {
        let name = self.channel_name();
        let dir = self.cache.join("feed");
        std::fs::create_dir_all(&dir).map_err(|e| Err(Get::Failed(e.to_string())))?;
        let base = self.feed_base();
        let get = |url: String, name: &str| -> Result<Vec<u8>, Trouble> {
            let at = dir.join(name);
            let _ = std::fs::remove_file(&at);
            self.fetch(&url, &at, feed::MAX_META).map_err(Err)?;
            std::fs::read(&at).map_err(|e| Err(Get::Failed(e.to_string())))
        };
        let text = |b: &[u8]| String::from_utf8_lossy(b).into_owned();
        let keys = self.sys.keys();
        let pair = || -> Result<(Vec<u8>, Vec<u8>), Trouble> {
            Ok((
                get(format!("{base}/feed/channel-{name}.json"), "channel.json")?,
                get(format!("{base}/feed/channel-{name}.json.minisig"), "channel.json.minisig")?,
            ))
        };
        let (mut c, mut cs) = pair().map_err(|e| match e {
            Err(Get::Failed(s)) if s == NOT_THERE => Err(Get::Failed("No version of Forge has been published here yet. It is looked for again every day.".into())),
            e => e,
        })?;
        // The two files are replaced one after the other when a release goes
        // out; a mismatch in that moment is not a forgery.
        if feed::signed(&keys, &c, &text(&cs)).is_err() {
            std::thread::sleep(std::time::Duration::from_secs(if self.sys.is_real() { 20 } else { 0 }));
            (c, cs) = pair()?;
        }
        let seen = |m: &std::collections::BTreeMap<String, u64>| m.get(name).copied().unwrap_or(0);
        let seen = seen(&mine.serial).max(seen(&State::load(&self.sys).serial));
        let channel = feed::channel(&keys, &c, &text(&cs), name, seen, feed::now()).map_err(Ok)?;
        let r = get(format!("{base}/{}/release.json", channel.tag), "release.json")?;
        let rs = get(format!("{base}/{}/release.json.minisig", channel.tag), "release.json.minisig")?;
        let installed = self.sys.installed_version();
        let release = feed::release(&keys, &r, &text(&rs), &channel, &installed).map_err(Ok)?;
        mine.serial.insert(name.into(), channel.serial);
        Ok((channel, release))
    }

    /// Records why looking or downloading did not work.
    fn trouble(&self, mine: &mut Mine, why: Trouble) -> Result<(), String> {
        mine.offline = false;
        mine.step.clear();
        let said = match why {
            Ok(Refusal::Forged(s)) => {
                mine.refused = s.clone();
                mine.ready = false;
                mine.available = None;
                let _ = std::fs::remove_dir_all(self.files());
                s
            }
            Ok(Refusal::Stale(s)) | Err(Get::Failed(s)) => {
                mine.refused.clear();
                mine.failed = s.clone();
                s
            }
            Err(Get::Offline(s)) => {
                mine.offline = true;
                s
            }
        };
        self.save(mine)?;
        Err(said)
    }

    /// Forge's downloaded files, and the folder pacman reads them from.
    fn files(&self) -> PathBuf {
        self.cache.join("files")
    }

    /// pacman under fakeroot with a database of its own, as `checkupdates`
    /// does: says what is coming without changing anything.
    fn pacman(&self, config: &Path, args: &[&str]) -> Result<String, String> {
        let mut c = self.sys.command("fakeroot");
        c.args(["--", "/usr/bin/pacman", "--disable-sandbox", "--noconfirm", "--logfile", "/dev/null", "--dbpath"])
            .arg(self.cache.join("db"))
            .arg("--config")
            .arg(config);
        if !self.sys.is_real() {
            c.arg("--root").arg(&self.sys.root).arg("--gpgdir").arg(self.sys.path("etc/pacman.d/gnupg"));
        }
        output(c.args(args))
    }

    /// What this release and Arch together would change here.
    fn work_out(&self, channel: &Channel, release: &Release) -> Result<(PathBuf, Worked), Why> {
        let e = |e: std::io::Error| Why::Other(e.to_string());
        let db = self.cache.join("db");
        std::fs::create_dir_all(db.join("sync")).map_err(e)?;
        let local = db.join("local");
        if local.symlink_metadata().is_err() {
            std::os::unix::fs::symlink(self.sys.path("var/lib/pacman/local"), local).map_err(e)?;
        }
        let system = std::fs::read_to_string(self.sys.path("etc/pacman.conf")).map_err(e)?;
        let config = self.cache.join("pacman.conf");
        std::fs::write(&config, plan::config(&system, &self.files())).map_err(e)?;
        // A rebuilt database can be older by its date than the one before it.
        let _ = std::fs::remove_file(db.join(format!("sync/{REPO}.db")));
        self.pacman(&config, &["-Sy"]).map_err(|s| Why::Other(plan::plain(&s)))?;
        let root = State::load(&self.sys);
        let run = |args: &[&str]| self.pacman(&config, args);
        let installed = self.sys.installed_version();
        let ask = Ask {
            release,
            channel,
            previous: &root.packages,
            blocked: &root.blocked,
            waits: &root.waits,
            nvidia: root::uses_nvidia(&self.sys),
            installed: &installed,
        };
        let mut worked = plan::work_out(&run, &ask)?;
        // A clean-up chosen with this update is done with the restart's trial.
        worked.restart |= self.choice_to_send().is_some();
        Ok((config, worked))
    }

    /// The database of the release, which working an update out needs.
    fn database(&self, channel: &Channel, release: &Release) -> Result<(), Trouble> {
        let name = format!("{REPO}.db");
        let Some(f) = release.files.iter().find(|f| f.name == name) else { return Ok(()) };
        std::fs::create_dir_all(self.files()).map_err(|e| Err(Get::Failed(e.to_string())))?;
        self.one_file(&self.url(channel, f), f)
    }

    pub fn check(&self) -> Result<(), String> {
        let mut mine = self.mine();
        let (channel, release) = match self.feed(&mut mine) {
            Ok(f) => f,
            Err(e) => return self.trouble(&mut mine, e),
        };
        if let Err(e) = self.database(&channel, &release) {
            return self.trouble(&mut mine, e);
        }
        mine.checked = now();
        mine.offline = false;
        mine.refused.clear();
        mine.failed.clear();
        mine.waiting.clear();
        mine.system_waits.clear();
        let worked = match self.work_out(&channel, &release) {
            Ok((_, w)) => w,
            Err(Why::Waiting(why)) => {
                mine.waiting = why;
                mine.available = None;
                mine.ready = false;
                return self.save(&mine);
            }
            Err(Why::Other(why)) => {
                mine.failed = why.clone();
                self.save(&mine)?;
                return Err(why);
            }
        };
        mine.held = worked.held.clone();
        mine.kept_back = worked.kept.clone();
        mine.system_waits = worked.system_waits.clone();
        if worked.coming.is_empty() {
            mine.available = None;
            mine.ready = false;
            return self.save(&mine);
        }
        let offer = self.offer(&channel, &release, &worked);
        if mine.available.as_ref().is_none_or(|a| a.set != offer.set) {
            mine.ready = false;
        }
        mine.available = Some(offer);
        self.save(&mine)
    }

    /// The update as the page says it, with what is still to download.
    fn offer(&self, channel: &Channel, release: &Release, worked: &Worked) -> Available {
        let ours: Vec<String> =
            worked.coming.iter().filter(|l| plan::is_ours(l)).map(|l| plan::name_of(l).to_string()).collect();
        let forge = !ours.is_empty() && feed::compare(&release.version, &self.sys.installed_version()).is_gt();
        let files: u64 = self
            .wanted(release, worked)
            .iter()
            .filter(|f| !self.files().join(&f.name).exists())
            .map(|f| f.size)
            .sum();
        // pacman says 0 for what is in its own cache; the file says how large.
        let mut system: Vec<Item> = worked
            .coming
            .iter()
            .filter(|l| !plan::is_ours(l))
            .map(|l| {
                let name = plan::name_of(l);
                let here = self.cached(name, plan::version_of(l));
                let listed = l.rsplit(' ').next().and_then(|s| s.parse().ok()).unwrap_or(0);
                Item { name: name.into(), bytes: here.unwrap_or(listed), here: here.is_some() }
            })
            .collect();
        let still: u64 = system.iter().filter(|i| !i.here).map(|i| i.bytes).sum();
        system.sort_by(|a, b| b.bytes.cmp(&a.bytes).then_with(|| a.name.cmp(&b.name)));
        system.truncate(LARGEST);
        Available {
            version: release.version.clone(),
            forge,
            notes: if forge { release.notes.clone() } else { vec![] },
            download_bytes: still + files,
            forge_bytes: Some(files),
            system_bytes: Some(still),
            largest: system,
            forge_packages: ours,
            system_packages: worked.system(),
            kernel: worked.new_kernel(&running_kernel(&self.sys)),
            restart: worked.restart,
            urgent: channel.urgent.clone(),
            set: worked.id(),
        }
    }

    /// The size of a system package that is already in a cache.
    fn cached(&self, name: &str, version: &str) -> Option<u64> {
        let start = format!("{name}-{version}-");
        [self.cache.join("seed"), self.sys.path(SYSTEM_CACHE)].iter().find_map(|d| {
            std::fs::read_dir(d).into_iter().flatten().flatten().find_map(|e| {
                let n = e.file_name().to_string_lossy().into_owned();
                let package = n.starts_with(&start) && (n.ends_with(".pkg.tar.zst") || n.ends_with(".pkg.tar.xz"));
                package.then(|| e.metadata().map_or(0, |m| m.len()))
            })
        })
    }

    /// The release's files that this update needs: the database and the
    /// packages that will be installed, nothing else.
    fn wanted<'a>(&self, release: &'a Release, worked: &Worked) -> Vec<&'a feed::File> {
        let coming: Vec<&str> =
            worked.coming.iter().filter(|l| plan::is_ours(l)).map(|l| plan::name_of(l)).collect();
        release
            .files
            .iter()
            .filter(|f| {
                f.name == format!("{REPO}.db")
                    || release.packages.iter().any(|p| p.file == f.name && coming.contains(&p.name.as_str()))
            })
            .collect()
    }

    pub fn download(&self) -> Result<(), String> {
        let Some(mut held) = lock(&self.cache.join("download.lock")) else {
            return Err("A download is already running.".into());
        };
        let _ = held.set_len(0);
        let _ = write!(held, "{}", std::process::id());
        let mut mine = self.mine();
        let (channel, release) = match self.feed(&mut mine) {
            Ok(f) => f,
            Err(e) => return self.trouble(&mut mine, e),
        };
        if mine.available.as_ref().is_none_or(|a| a.version != release.version) {
            return Err("Look for updates first.".into());
        }
        mine.offline = false;
        mine.refused.clear();
        mine.failed.clear();
        mine.ready = false;
        mine.have = 0;
        self.save(&mine)?;
        if let Err(e) = self.database(&channel, &release) {
            return self.trouble(&mut mine, e);
        }
        let (config, worked) = match self.work_out(&channel, &release) {
            Ok(w) => w,
            Err(Why::Waiting(s) | Why::Other(s)) => return self.trouble(&mut mine, Err(Get::Failed(s))),
        };
        let files = self.wanted(&release, &worked);
        // Older downloads are of no more use.
        for e in std::fs::read_dir(self.files()).into_iter().flatten().flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if !files.iter().any(|f| f.name == name || format!("{}.part", f.name) == name) {
                let _ = std::fs::remove_file(e.path());
            }
        }
        let offer = self.offer(&channel, &release, &worked);
        let need = offer.download_bytes;
        mine.available = Some(offer);
        if free_space(&self.files()) < need.saturating_add(500 << 20) {
            return self.trouble(&mut mine, Err(Get::Failed("There is not enough room for the download.".into())));
        }
        // The system's packages that are not coming any more, so that only the
        // difference is fetched.
        let seed = self.cache.join("seed");
        std::fs::create_dir_all(&seed).map_err(|e| e.to_string())?;
        let wanted: Vec<String> = worked
            .coming
            .iter()
            .map(|l| format!("{}-{}-", plan::name_of(l), plan::version_of(l)))
            .collect();
        for e in std::fs::read_dir(&seed).into_iter().flatten().flatten() {
            if !wanted.iter().any(|w| e.file_name().to_string_lossy().starts_with(w)) {
                let _ = std::fs::remove_file(e.path());
            }
        }
        mine.have = [self.files(), seed.clone()]
            .iter()
            .flat_map(|d| std::fs::read_dir(d).into_iter().flatten().flatten())
            .filter(|e| !e.file_name().to_string_lossy().ends_with(".part"))
            .filter_map(|e| e.metadata().ok())
            .filter(|m| m.is_file())
            .map(|m| m.len())
            .sum();
        self.save(&mine)?;
        if let Err(e) = self.all_files(&channel, files) {
            return self.trouble(&mut mine, e);
        }
        // So that "ready" means ready: the system's packages too.
        let caches = [seed.to_string_lossy().into_owned(), self.sys.path(SYSTEM_CACHE).to_string_lossy().into_owned()];
        let fetch = [worked.operation(true), "--cachedir", &caches[0], "--cachedir", &caches[1]];
        if let Err(e) = self.pacman(&config, &worked.arguments(&fetch)) {
            let why = plan::plain(&e);
            return self.trouble(&mut mine, Err(if e.contains("failed retrieving") { Get::Offline(why) } else { Get::Failed(why) }));
        }
        mine.ready = true;
        self.save(&mine)
    }

    /// Several at once: one connection alone is often far slower than the line.
    /// The largest go first, so that none is left over at the end. After an
    /// error no other is started; the ones under way are finished and kept.
    fn all_files(&self, channel: &Channel, mut files: Vec<&feed::File>) -> Result<(), Trouble> {
        files.sort_by_key(|f| std::cmp::Reverse(f.size));
        let next = AtomicUsize::new(0);
        let stop = AtomicBool::new(false);
        let work = || {
            while !stop.load(Ordering::Relaxed) {
                let Some(f) = files.get(next.fetch_add(1, Ordering::Relaxed)) else { break };
                if let Err(e) = self.one_file(&self.url(channel, f), f) {
                    stop.store(true, Ordering::Relaxed);
                    return Err(e);
                }
            }
            Ok(())
        };
        let mut wrong: Vec<Trouble> = std::thread::scope(|s| {
            let all: Vec<_> = (0..AT_ONCE.min(files.len())).map(|_| s.spawn(work)).collect();
            all.into_iter()
                .filter_map(|t| t.join().unwrap_or_else(|_| Err(Err(Get::Failed("The download stopped.".into())))).err())
                .collect()
        });
        // A file that is not genuine is said before a line that went away.
        wrong.sort_by_key(|e| e.is_err());
        if wrong.is_empty() { Ok(()) } else { Err(wrong.swap_remove(0)) }
    }

    fn one_file(&self, url: &str, f: &feed::File) -> Result<(), Trouble> {
        let done = self.files().join(&f.name);
        let good = |p: &Path| {
            p.metadata().is_ok_and(|m| m.len() == f.size)
                && std::fs::File::open(p).and_then(feed::sha256_of).is_ok_and(|h| h == f.sha256)
        };
        if good(&done) {
            return Ok(());
        }
        let _ = std::fs::remove_file(&done);
        let part = self.files().join(format!("{}.part", f.name));
        // Twice: a part left from another build of the same name is not forgery.
        for _ in 0..2 {
            if part.metadata().map_or(0, |m| m.len()) < f.size {
                self.fetch(url, &part, f.size).map_err(Err)?;
            }
            if good(&part) {
                return std::fs::rename(&part, &done).map_err(|e| Err(Get::Failed(e.to_string())));
            }
            let _ = std::fs::remove_file(&part);
        }
        Err(Ok(Refusal::Forged(format!("{} is not the file the release lists.", f.name))))
    }

    /// Stops a running download; it goes on from there next time.
    pub fn pause(&self) -> Result<(), String> {
        let path = self.cache.join("download.lock");
        if !path.exists() || lock(&path).is_some() {
            return Ok(());
        }
        let pid: i32 = std::fs::read_to_string(&path).ok().and_then(|s| s.trim().parse().ok()).ok_or("cannot find the download")?;
        // Its own process group, with curl in it.
        if pid > 1 {
            unsafe { libc::kill(-pid, libc::SIGTERM) };
        }
        Ok(())
    }

    /// Writes the download for root to check: no paths, only names and bytes.
    /// `choice` is a clean-up chosen since the last update.
    fn send(&self, to: &mut impl Write, choice: Option<&[u8]>) -> Result<(), String> {
        let e = |e: std::io::Error| e.to_string();
        let file = |to: &mut dyn Write, name: &str, at: &Path| -> Result<(), String> {
            let mut f = std::fs::File::open(at).map_err(e)?;
            let size = f.metadata().map_err(e)?.len();
            bundle::entry(&mut &mut *to, name, size, &mut f).map_err(e)
        };
        bundle::start(to).map_err(e)?;
        for name in ["channel.json", "channel.json.minisig", "release.json", "release.json.minisig"] {
            file(to, name, &self.cache.join("feed").join(name))?;
        }
        let release: Release = read_json_strict(&self.cache.join("feed/release.json"))?;
        for f in &release.files {
            let at = self.files().join(&f.name);
            if at.is_file() {
                file(to, &f.name, &at)?;
            }
        }
        for entry in std::fs::read_dir(self.cache.join("seed")).into_iter().flatten().flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            let package = name.strip_suffix(".sig").unwrap_or(&name);
            if (package.ends_with(".pkg.tar.zst") || package.ends_with(".pkg.tar.xz"))
                && feed::good_file_name(&name)
                && !release.files.iter().any(|f| f.name == package)
                && entry.file_type().is_ok_and(|t| t.is_file())
            {
                file(to, &format!("seed/{name}"), &entry.path())?;
            }
        }
        if let Some(mut choice) = choice {
            bundle::entry(to, "choices.json", choice.len() as u64, &mut choice).map_err(e)?;
        }
        bundle::end(to).map_err(e)
    }

    fn helper(&self) -> Command {
        if self.sys.is_real() {
            let mut c = Command::new("/usr/bin/pkexec");
            c.arg(HELPER);
            c
        } else {
            self.sys.command("pkexec")
        }
    }

    /// Asks for the password and hands the download over. Root installs apps at
    /// once, or prepares the rest for a restart, which is left to the caller
    /// (true: one is needed).
    pub fn apply(&self, tonight: bool, without_undo: bool, progress: &mut dyn FnMut(&str)) -> Result<bool, String> {
        let _held = lock(&self.cache.join("apply.lock")).ok_or("The update is already being prepared.")?;
        let mut mine = self.mine();
        if mine.available.is_none() || !mine.ready {
            return Err("No update is downloaded.".into());
        }
        let mut c = self.helper();
        c.args(["install", self.channel_name()]);
        if tonight {
            c.arg("--tonight");
        }
        if without_undo {
            c.arg("--without-undo");
        }
        mine.failed.clear();
        mine.refused.clear();
        mine.step = "asking".into();
        self.save(&mine)?;
        let mut child = c.stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().map_err(|e| format!("pkexec: {e}"))?;
        let mut stdin = child.stdin.take().ok_or("no pipe")?;
        let out = child.stdout.take().ok_or("no pipe")?;
        let (mut said, mut refused) = (String::new(), false);
        let choice = self.choice_to_send();
        let sent = std::thread::scope(|s| {
            let asked = choice.as_deref();
            let sender = s.spawn(move || self.send(&mut stdin, asked));
            for line in BufReader::new(out).lines().map_while(Result::ok) {
                let Ok(v) = serde_json::from_str::<serde_json::Value>(&line) else { continue };
                if let Some(step) = v["step"].as_str() {
                    // A driver's build says its step again and again.
                    if mine.step != step {
                        mine.step = step.into();
                        let _ = self.save(&mine);
                        progress(step);
                    }
                } else if let Some(why) = v["refused"].as_str() {
                    said = why.into();
                    refused = true;
                } else if let Some(why) = v["error"].as_str() {
                    said = why.into();
                }
            }
            sender.join().unwrap_or(Err("sending failed".into()))
        });
        let status = child.wait().map_err(|e| e.to_string())?;
        mine.step.clear();
        if status.success() {
            self.choice_taken(choice);
            let root = State::load(&self.sys);
            let restart = root.phase == Phase::Prepared;
            if !restart {
                self.installed(&mut mine);
                mine.welcomed = root.when;
            }
            self.save(&mine)?;
            return Ok(restart);
        }
        let dismissed = matches!(status.code(), Some(126 | 127));
        if said.is_empty() {
            said = if dismissed {
                "The password was not given.".into()
            } else {
                sent.err().unwrap_or_else(|| "The update could not be prepared.".into())
            };
        }
        if refused {
            mine.refused = said.clone();
            mine.ready = false;
            mine.available = None;
            let _ = std::fs::remove_dir_all(self.files());
        } else if !dismissed && !said.starts_with("NO-UNDO ") {
            mine.failed = said.clone();
        }
        self.save(&mine)?;
        Err(said)
    }

    /// The download of an installed update is of no more use.
    fn installed(&self, mine: &mut Mine) {
        let _ = std::fs::remove_dir_all(self.files());
        let _ = std::fs::remove_dir_all(self.cache.join("seed"));
        mine.available = None;
        mine.ready = false;
        mine.have = 0;
        mine.notified.clear();
        // What the security check listed has been installed, or will be found
        // again at its next look.
        let _ = std::fs::remove_file(self.state.join("security.json"));
    }

    fn root_step(&self, args: &[&str]) -> Result<(), String> {
        output(self.helper().args(args)).map(|_| ()).map_err(|e| {
            e.lines().next().unwrap_or("it was not done").trim_start_matches("rekindle-root: ").to_string()
        })
    }

    pub fn back(&self) -> Result<(), String> {
        self.root_step(&["back"])
    }

    pub fn cancel(&self) -> Result<(), String> {
        self.root_step(&["cancel"])
    }

    /// Names the update that is prepared, if one is.
    fn prepared_id(&self) -> Option<String> {
        let root = State::load(&self.sys);
        (root.phase == Phase::Prepared).then(|| root.stamp.to_string())
    }

    /// "restart" or "later". `about` is the update a notification spoke of: one
    /// that has been left on the screen must not restart a computer for an
    /// update that was cancelled, installed or replaced since.
    pub fn answer(&self, word: &str, about: Option<&str>) -> Result<(), String> {
        let ready = self.prepared_id();
        if ready.is_none() || about.is_some_and(|a| ready.as_deref() != Some(a)) {
            let Some(_) = about else {
                return Err("Nothing is ready to install, so nothing was done.".into());
            };
            let why = "That notification was about an update that is no longer waiting. Nothing was done.";
            let _ = self.notify("updates", "Nothing was restarted", why);
            return Err(why.into());
        }
        if self.tell_run(word)? || word != "restart" {
            return Ok(());
        }
        self.restart()
    }

    /// Restarts into the prepared update, when no run is there to do it.
    fn restart(&self) -> Result<(), String> {
        // Kept for tonight, it has to be asked for again before a restart.
        if State::load(&self.sys).tonight {
            self.root_step(&["restart"])?;
        }
        self.sys.run("systemctl", &["reboot"]).map(|_| ())
    }

    pub fn tonight(&self) -> Result<(), String> {
        self.root_step(&["tonight"])
    }

    pub fn skip(&self) -> Result<(), String> {
        let mut mine = self.mine();
        if let Some(a) = &mine.available {
            mine.skipped = a.set.clone();
        }
        self.save(&mine)
    }

    /// Everything the page shows.
    pub fn status(&self) -> serde_json::Value {
        let mine = self.mine();
        let root = State::load(&self.sys);
        let now = feed::now();
        let held = |name: &str| self.cache.join(name).exists() && lock(&self.cache.join(name)).is_none();
        let available = mine.available.as_ref().filter(|a| a.set != mine.skipped);
        let can_undo = root.undo
            && matches!(root.phase, Phase::Good | Phase::Installed)
            && now <= root.when + root::KEEP_DAYS * 86400;
        let same = available.is_some_and(|a| a.set == root.set);
        // What root last did is newer than what was last seen here.
        let fresh = root.when >= mine.checked;
        let run = self.running();
        let (state, message) = if root.phase == Phase::Installing && !root.live {
            ("installing", String::new())
        } else if let Some(r) = run.as_ref().filter(|r| !r.state.is_empty()) {
            let state = match r.state.as_str() {
                "later" => "needs-restart",
                "countdown" => "countdown",
                "waiting-restart" => "waiting-restart",
                "paused" => "paused",
                "consent" => "consent",
                _ => "updating",
            };
            (state, r.line.clone())
        } else if root.phase == Phase::Installing {
            ("installing", String::new())
        } else if root.phase == Phase::Prepared {
            ("needs-restart", String::new())
        } else if held("download.lock") {
            ("downloading", String::new())
        } else if held("apply.lock") {
            ("preparing", mine.step.clone())
        } else if !mine.refused.is_empty() {
            ("refused", mine.refused.clone())
        } else if !mine.failed.is_empty() {
            ("failed", mine.failed.clone())
        } else if root.phase == Phase::WentBack && (same || fresh) {
            ("went-back", root.message.clone())
        } else if root.phase == Phase::Failed && (same || fresh) {
            ("failed", root.message.clone())
        } else if available.is_some() && mine.ready {
            ("ready", String::new())
        } else if mine.offline {
            ("offline", String::new())
        } else if available.is_some() {
            ("available", String::new())
        } else if !mine.waiting.is_empty() {
            ("waiting", mine.waiting.clone())
        } else if can_undo {
            ("updated", String::new())
        } else {
            ("up-to-date", String::new())
        };
        let done: u64 = [self.files(), self.cache.join("seed")]
            .iter()
            .flat_map(|d| std::fs::read_dir(d).into_iter().flatten().flatten())
            .filter_map(|e| e.metadata().ok())
            .filter(|m| m.is_file())
            .map(|m| m.len())
            .sum();
        serde_json::json!({
            "state": state,
            "message": message.trim_start_matches("NO-UNDO "),
            // The page asks before updating a system with no way back.
            "needs_no_undo_consent": message.starts_with("NO-UNDO "),
            "installed": self.sys.installed_version(),
            "available": available,
            // Where a run of "Update" is.
            "percent": run.as_ref().and_then(|r| r.percent),
            "seconds": run.as_ref().map_or(0, |r| r.seconds),
            // Step x of y, what takes long, and how long it has been.
            "step": run.as_ref().filter(|r| r.steps > 0).map(|r| r.step),
            "steps": run.as_ref().filter(|r| r.steps > 0).map(|r| r.steps),
            "long": run.as_ref().is_some_and(|r| r.long),
            "elapsed": run.as_ref().filter(|r| r.started > 0).map(|r| now.saturating_sub(r.started)),
            "quiet_since": run.as_ref().and_then(|r| quiet_since(r, now)),
            "run": run.is_some(),
            "note": if run.is_some() { "" } else { mine.note.as_str() },
            "downloaded_bytes": done.saturating_sub(mine.have),
            "choices": self.choices_said(),
            "security": self.security_said(),
            "tonight": root.tonight,
            "checked": mine.checked,
            "held": mine.held,
            "kept_back": mine.kept_back,
            "held_why": kept_why(&mine.kept_back),
            "cleanup": cleanup_said(&root::record(&self.sys)),
            "system_waits": mine.system_waits,
            "can_go_back": can_undo,
            "back_version": root.from,
            // What was on the system disk before going back.
            "kept": (root::kept_until(&root.kept) > now).then(|| serde_json::json!({
                "name": root.kept, "device": root.kept_device, "until": root::kept_until(&root.kept),
            })),
            "back_until": root.when + root::KEEP_DAYS * 86400,
            "updated_at": root.when,
            "without_restart": root.live,
            "new_config_files": root.pacnew,
            "other_programs": root.foreign,
            "settings": self.settings(),
        })
    }

    fn metered(&self) -> bool {
        let prop = self.sys.run(
            "busctl",
            &["get-property", "org.freedesktop.NetworkManager", "/org/freedesktop/NetworkManager", "org.freedesktop.NetworkManager", "Metered"],
        );
        // 1 is yes, 3 is "probably".
        matches!(prop.as_deref().map(str::trim), Ok("u 1" | "u 3"))
    }

    /// The timer, every few hours: the small signed list each time, so that an
    /// urgent fix is told at once; a full look once a day or a week.
    pub fn scheduled(&self) -> Result<(), String> {
        self.welcome()?;
        let settings = self.settings();
        if settings.look == "asked" {
            return Ok(());
        }
        let looked = self.look(&settings);
        // Offline or a list that cannot be read: silent, and tried again.
        if let Err(e) = self.security_watch() {
            eprintln!("rekindle: {e}");
        }
        if looked? { self.tell() } else { Ok(()) }
    }

    /// The look for updates and the quiet download; true: there may be
    /// something to tell.
    fn look(&self, settings: &Settings) -> Result<bool, String> {
        let mut mine = self.mine();
        let every = if settings.look == "weekly" { 7 * 86400 - 4 * 3600 } else { 20 * 3600 };
        if now().saturating_sub(mine.checked) < every {
            // A failure is said at the next full look.
            let Ok((c, _)) = self.feed(&mut mine) else { return Ok(false) };
            if c.urgent.is_empty() || c.urgent == mine.urgent_told {
                return Ok(false);
            }
        }
        self.check()?;
        let Some(a) = self.mine().available else { return Ok(false) };
        let root = State::load(&self.sys);
        if a.set == mine.skipped || (matches!(root.phase, Phase::WentBack | Phase::Failed) && a.set == root.set) {
            return Ok(false);
        }
        // Arch changes every day: downloaded once a week, unless there is news.
        let mine = self.mine();
        let news = (a.forge && mine.fetched_forge != a.version)
            || (!a.urgent.is_empty() && mine.fetched_urgent != a.urgent);
        let due = mine.ready || news || now().saturating_sub(mine.fetched) >= WEEK;
        if settings.download && due && !self.metered() {
            self.download()?;
            if !mine.ready {
                let mut mine = self.mine();
                mine.fetched = now();
                if a.forge {
                    mine.fetched_forge = a.version.clone();
                }
                mine.fetched_urgent = a.urgent.clone();
                self.save(&mine)?;
            }
        }
        Ok(true)
    }

    /// A new Forge version and an urgent fix are told at once, once. Arch's
    /// updates alone: at most one notification a week.
    fn tell(&self) -> Result<(), String> {
        let mut mine = self.mine();
        let Some(a) = mine.available.clone() else { return Ok(()) };
        let mark = if a.forge { format!("forge {}", a.version) } else { "system".into() };
        let urgent = !a.urgent.is_empty() && a.urgent != mine.urgent_told;
        let due = if a.forge { mine.notified != mark } else { now().saturating_sub(mine.told) >= WEEK };
        if !urgent && !due {
            return Ok(());
        }
        mine.told = now();
        mine.notified = mark;
        mine.urgent_told = a.urgent.clone();
        self.save(&mine)?;
        let what = if a.forge { format!("Forge {}", a.version) } else { "An update".into() };
        let word = if mine.ready { "ready" } else { "here" };
        let head = if urgent { format!("An important fix is {word}") } else { format!("{what} is {word}") };
        let text = match (urgent, mine.ready) {
            (true, _) => a.urgent.as_str(),
            (_, false) => "Open Updates to download it.",
            _ if a.restart => "It installs with a restart, whenever it suits you.",
            _ => "Apps only: no restart needed.",
        };
        self.notify("updates", &head, text)
    }

    /// At login: says once how the last update went.
    pub fn welcome(&self) -> Result<(), String> {
        self.firewall_news()?;
        let root = State::load(&self.sys);
        let mut mine = self.mine();
        if root.when <= mine.welcomed || !matches!(root.phase, Phase::Installed | Phase::Good | Phase::WentBack | Phase::Failed) {
            return Ok(());
        }
        mine.welcomed = root.when;
        if matches!(root.phase, Phase::Installed | Phase::Good) {
            self.installed(&mut mine);
        }
        self.save(&mine)?;
        match root.phase {
            Phase::WentBack => {
                let mut text = root.message.clone();
                if root::kept_until(&root.kept) > feed::now() {
                    text.push_str(" Anything saved on the system disk since the update is kept for 14 days: see Updates.");
                }
                self.notify("updates", &format!("You are back on Forge {}", self.sys.installed_version()), &text)
            }
            Phase::Failed => self.notify("updates", "The update was not installed", &root.message),
            // Applications applied at once were seen being applied.
            _ if root.live => Ok(()),
            // The one that is heard: an update that went through.
            _ => self.notify_with(
                "string:sound-name:complete",
                "updates",
                &format!("You are on Forge {}", self.sys.installed_version()),
                if root.undo { "If something is not right, you can go back for 14 days." } else { "The update went well." },
            ),
        }
    }

    /// Says once that forge-firewall switched itself on (not where it found
    /// another firewall and stayed off).
    fn firewall_news(&self) -> Result<(), String> {
        let conf = std::fs::read_to_string(self.sys.path("etc/forge-firewall.conf")).unwrap_or_default();
        let says = |line: &str| conf.lines().any(|l| l == line);
        let mut mine = self.mine();
        // Not on the installation medium.
        if mine.firewall_told || !says("first=on") || !says("enabled=yes") || self.sys.path("run/archiso").exists() {
            return Ok(());
        }
        mine.firewall_told = true;
        self.save(&mine)?;
        self.notify(
            "firewall",
            "The firewall is now on",
            "Connections nobody here asked for are now refused. Change it in Settings.",
        )
    }

    /// Quiet, and opening that page of Temper if asked. It waits for that in a
    /// unit of its own so that the caller can end.
    fn notify(&self, page: &str, head: &str, text: &str) -> Result<(), String> {
        self.notify_with("boolean:suppress-sound:true", page, head, text)
    }

    fn notify_with(&self, hint: &str, page: &str, head: &str, text: &str) -> Result<(), String> {
        if !self.sys.is_real() {
            return self.sys.run("notify-send", &[head, text]).map(|_| ());
        }
        let script = "a=$(notify-send -a Forge -i org.forgeos.temper -h \"$4\" -A open=Open -- \"$1\" \"$2\") && [ \"$a\" = open ] && exec temper --page \"$3\"";
        let mut c = Command::new("/usr/bin/systemd-run");
        c.args(["--user", "--collect", "--quiet", "--property=KillMode=process", "--", "/usr/bin/sh", "-c", script, "sh", head, text, page, hint]);
        output(&mut c).map(|_| ())
    }
}

impl Default for Client {
    fn default() -> Self {
        Self::new()
    }
}

/// Since when nothing has moved, once that is two minutes: only while the run
/// is working, not while it waits for an answer or a restart.
fn quiet_since(r: &Progress, now: u64) -> Option<u64> {
    (r.state == "updating" && r.moved > 0 && now.saturating_sub(r.moved) >= 120).then_some(r.moved)
}

/// Why Rekindle itself keeps these back, for the page.
fn kept_why(names: &[String]) -> String {
    if names.is_empty() {
        return String::new();
    }
    format!(
        "{} stay as they are for now: the new X server can't load the NVIDIA driver held on this computer.",
        names.join(", ")
    )
}

/// What the chosen clean-up has done and what it still waits for, for the page.
fn cleanup_said(r: &root::Record) -> serde_json::Value {
    let mut done = vec![];
    if r.kernel_done {
        done.push("The newest kernel starts by default.".to_string());
    }
    if !r.removed.is_empty() {
        done.push(format!("Removed: {}.", r.removed.join(", ")));
    }
    let waits: Vec<String> = [("The newest kernel waits", &r.kernel_why), ("Removing waits", &r.packages_why)]
        .iter()
        .filter(|(_, why)| !why.is_empty())
        .map(|(what, why)| format!("{what}: {why}."))
        .collect();
    serde_json::json!({ "done": done.join(" "), "waiting": waits.join(" ") })
}

fn running_kernel(sys: &Sys) -> String {
    let release = sys.run("uname", &["-r"]).unwrap_or_default();
    std::fs::read_to_string(sys.path("usr/lib/modules").join(release.trim()).join("pkgbase"))
        .map(|s| s.trim().to_string())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quiet_is_said_after_two_minutes_and_only_while_working() {
        let run = |state: &str, moved| {
            let mut r = Progress::default();
            (r.state, r.moved) = (state.into(), moved);
            r
        };
        assert_eq!(quiet_since(&run("updating", 1000), 1119), None);
        assert_eq!(quiet_since(&run("updating", 1000), 1120), Some(1000));
        assert_eq!(quiet_since(&run("countdown", 1000), 5000), None);
        assert_eq!(quiet_since(&run("updating", 0), 5000), None);
    }
}
