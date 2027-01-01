//! Takes the download from the user's side, believes it or not, and works the
//! whole pacman transaction out before anything is restarted.

use super::{Phase, State, home, lock};
use crate::bundle;
use crate::feed::{self, MAX_META, REPO, Refusal, Release};
use crate::plan::{self, Ask, Why, Worked, plain};
use crate::sys::{Sys, free_space, output, power_ok, write_atomic};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::process::Command;

const MAX_SEEDS: u64 = 12 << 30;
const MAX_CHOICES: u64 = 4096;
/// pacman's own cache: what is there already is not fetched again.
pub(super) const SYSTEM_CACHE: &str = "var/cache/pacman/pkg";

/// What will be installed.
#[derive(Serialize, Deserialize, Debug)]
pub struct Plan {
    pub version: String,
    pub channel: String,
    pub targets: Vec<String>,
    pub held: Vec<String>,
    /// What Rekindle keeps back for this update, passed to pacman again.
    #[serde(default)]
    pub ignore: Vec<String>,
    /// "name version" of each new kernel.
    pub kernels: Vec<String>,
    pub drivers: Vec<String>,
    /// Only Forge's packages: the system's part waits.
    #[serde(default)]
    pub alone: bool,
    /// Forge's installed packages when this was worked out: a plan made before
    /// pacman upgraded them would put them back.
    #[serde(default)]
    pub forge: Vec<String>,
}

pub enum Fail {
    /// Not genuine: the download is thrown away.
    Forged(String),
    Other(String),
}

impl From<Refusal> for Fail {
    fn from(r: Refusal) -> Fail {
        match r {
            Refusal::Forged(s) => Fail::Forged(s),
            Refusal::Stale(s) => Fail::Other(s),
        }
    }
}

impl From<String> for Fail {
    fn from(s: String) -> Fail {
        Fail::Other(s)
    }
}

/// What was prepared.
pub enum Ready {
    /// Installs at a restart.
    ForRestart,
    /// Applications only: installed already, nothing to restart.
    Applied,
}

fn io(e: std::io::Error) -> Fail {
    Fail::Other(if e.raw_os_error() == Some(libc::ENOSPC) {
        "The disk is full.".into()
    } else {
        format!("The update could not be copied: {e}")
    })
}

pub fn stage(sys: &Sys) -> PathBuf {
    home(sys).join("stage")
}

fn step(name: &str) {
    println!("{}", serde_json::json!({ "step": name }));
    let _ = std::io::stdout().flush();
}

/// How far the drivers' trial builds are, for the user's side to show.
fn building(fraction: f64, driver: &str) {
    let said = serde_json::json!({ "step": "trying-drivers", "fraction": fraction, "driver": driver });
    // Not `println!`, which panics when nobody listens any more.
    let mut out = std::io::stdout();
    let _ = writeln!(out, "{said}").and_then(|()| out.flush());
}

/// `channel` is "stable" or "early"; `without_undo` is the user's yes to
/// updating a system that cannot be gone back on.
pub fn prepare(sys: &Sys, channel: &str, without_undo: bool, input: &mut impl Read) -> Result<Ready, Fail> {
    if !matches!(channel, "stable" | "early") {
        return Err(Fail::Other("unknown channel".into()));
    }
    let _lock = lock(sys)?;
    let mut state = State::load(sys);
    if state.phase == Phase::Installing {
        return Err(Fail::Other("An update is being installed.".into()));
    }
    super::cancel_trigger(sys);
    state.tonight = false;
    if state.phase == Phase::Prepared {
        state.phase = Phase::Idle;
    }
    // A new snapshot now would replace the way back from the one not yet proven.
    if state.phase == Phase::Installed && state.undo {
        return Err(Fail::Other("The last update is not confirmed yet. Restart, log in, and try again.".into()));
    }
    let dir = stage(sys);
    let _ = std::fs::remove_dir_all(&dir);
    let result = work(sys, &mut state, channel, without_undo, input, &dir);
    if result.is_err() {
        let _ = std::fs::remove_dir_all(&dir);
        // Not into `message`: that says why an update was undone or failed at
        // start-up, and a refusal now must not replace it.
        state.save(sys)?;
    }
    result
}

fn work(
    sys: &Sys,
    state: &mut State,
    channel_name: &str,
    without_undo: bool,
    input: &mut impl Read,
    dir: &Path,
) -> Result<Ready, Fail> {
    step("checking");
    // Root's alone to write; pacman's download user may read it.
    std::fs::DirBuilder::new().recursive(true).mode(0o755).create(dir).map_err(io)?;
    let repo = dir.join("repo");
    let cache = dir.join("cache");
    std::fs::create_dir_all(&repo).map_err(io)?;
    std::fs::create_dir_all(&cache).map_err(io)?;

    bundle::expect_start(input).map_err(io)?;
    let mut meta = Vec::new();
    for name in ["channel.json", "channel.json.minisig", "release.json", "release.json.minisig"] {
        match bundle::next(input).map_err(io)? {
            Some((n, size)) if n == name && size <= MAX_META => {
                let mut data = vec![0; size as usize];
                input.read_exact(&mut data).map_err(io)?;
                meta.push(data);
            }
            _ => return Err(Fail::Forged("The download is not laid out as an update.".into())),
        }
    }
    let text = |b: &[u8]| String::from_utf8_lossy(b).into_owned();
    let keys = sys.keys();
    let seen = state.serial.get(channel_name).copied().unwrap_or(0);
    let channel = feed::channel(&keys, &meta[0], &text(&meta[1]), channel_name, seen, feed::now())?;
    let installed = sys.installed_version();
    let release = feed::release(&keys, &meta[2], &text(&meta[3]), &channel, &installed)?;
    state.serial.insert(channel_name.into(), channel.serial);
    state.save(sys)?;

    let asked = receive(input, &release, &repo, &cache)?;

    if !power_ok(sys) {
        return Err(Fail::Other("The battery is below 30 %. Plug the computer in first.".into()));
    }
    if sys.path("var/lib/pacman/db.lck").exists() {
        return Err(Fail::Other(
            "Another program is installing or removing software. Wait for it, then try again.".into(),
        ));
    }
    let undo = super::undo::possible(sys);
    if let Err(why) = &undo
        && !without_undo
    {
        return Err(Fail::Other(format!("NO-UNDO {why}")));
    }

    step("working-out");
    let config = write_config(sys, dir).map_err(Fail::Other)?;
    let db = dir.join("db");
    std::fs::create_dir_all(db.join("sync")).map_err(io)?;
    std::os::unix::fs::symlink(sys.path("var/lib/pacman/local"), db.join("local")).map_err(io)?;
    pacman(sys, &config, &db, &["-Sy"]).map_err(failed)?;
    upgrade_keyrings(sys, &config, &db, &cache)?;

    let run = |args: &[&str]| pacman(sys, &config, &db, args);
    let mut waits = state.waits.clone();
    let (worked, found) = loop {
        let ask = Ask {
            release: &release,
            channel: &channel,
            previous: &state.packages,
            blocked: &state.blocked,
            waits: &waits,
            nvidia: super::uses_nvidia(sys),
            installed: &installed,
        };
        let worked = plan::work_out(&run, &ask).map_err(|w| match w {
            Why::Waiting(s) | Why::Other(s) => Fail::Other(s),
        })?;
        if worked.coming.is_empty() {
            return Err(Fail::Other("There is nothing to install.".into()));
        }

        step("downloading-system");
        let caches = [cache.to_string_lossy().into_owned(), sys.path(SYSTEM_CACHE).to_string_lossy().into_owned()];
        let fetch = [worked.operation(true), "--noconfirm", "--cachedir", &caches[0], "--cachedir", &caches[1]];
        pacman(sys, &config, &db, &worked.arguments(&fetch)).map_err(failed)?;

        step("checking-files");
        let found = Found::new(sys, &config, &db, &cache, &worked)?;
        let Some(why) = found.lost_library(sys, &config, &db, &release)? else {
            found.file_conflicts(sys, &config, &db, &worked)?;
            break (worked, found);
        };
        if !worked.system_waits.is_empty() || worked.system() == 0 {
            return Err(Fail::Other(why));
        }
        // The system's part waits; see whether Forge's goes without it.
        waits = plan::Waits { key: worked.system_key(&release), why };
        state.waits = waits.clone();
        state.save(sys)?;
    };
    // Something replaced or removed on the way is not a small matter.
    // So is a chosen clean-up, which may change what starts.
    let restart = worked.restart || asked.is_some() || found.removes_something(sys, &config, &db)?;
    if found.room(sys, &worked, restart, without_undo)? {
        state.kept.clear();
    }
    let installed_kernels = super::drivers::built(sys);
    let kernels: Vec<String> = worked
        .coming
        .iter()
        .filter(|l| installed_kernels.contains_key(plan::name_of(l)))
        .map(|l| format!("{} {}", plan::name_of(l), plan::version_of(l)))
        .collect();
    if restart {
        step("trying-drivers");
        if let Err(why) = super::drivers::trial(sys, &found.files, &dir.join("try"), &running_kernel(sys), &mut building) {
            state.blocked = plan::Blocked {
                packages: kernels,
                held: worked.held.clone(),
                drivers: plan::driver_packages(&worked.coming),
            };
            state.save(sys)?;
            return Err(Fail::Other(format!("{why} Nothing was installed.")));
        }
    }

    state.system_packages = worked.system() as u32;
    state.foreign = pacman(sys, &config, &db, &["-Qmq"])
        .unwrap_or_default()
        .lines()
        .filter(|n| !release.packages.iter().any(|p| p.name == *n))
        .map(str::to_string)
        .collect();
    state.held = worked.held.clone();
    state.set = worked.id();
    state.from = installed;
    state.version = release.version.clone();
    state.without_undo = undo.is_err();
    state.message.clear();
    state.when = feed::now();
    state.starts = 0;
    state.live = !restart;
    // Everything that could stop the update has been looked at, and the
    // transaction, whose hooks act on the choice, is still to come.
    if let Some(asked) = &asked {
        super::cleanup::take(sys, asked).map_err(Fail::Other)?;
    }

    if !restart {
        apply_now(sys, state, &found, &config, undo.is_ok())?;
        state.packages = release.packages.iter().map(|p| p.name.clone()).collect();
        state.save(sys)?;
        let _ = std::fs::remove_dir_all(dir);
        step("applied");
        return Ok(Ready::Applied);
    }

    let plan = Plan {
        version: release.version.clone(),
        channel: channel_name.into(),
        targets: worked.targets.clone(),
        held: worked.held.clone(),
        ignore: worked.ignore.clone(),
        kernels,
        drivers: plan::driver_packages(&worked.coming),
        alone: !worked.system_waits.is_empty(),
        forge: super::update::forge_installed(sys, &config, &release),
    };
    write_atomic(&dir.join("plan.json"), &serde_json::to_vec(&plan).map_err(|e| e.to_string())?).map_err(io)?;
    write_atomic(&dir.join("release.json"), &meta[2]).map_err(io)?;
    state.phase = Phase::Prepared;
    state.stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos() as u64);
    state.save(sys)?;
    step("prepared");
    Ok(Ready::ForRestart)
}

/// Applications alone: installed into the running system, from exactly the
/// files that were checked. A program that is open keeps the old ones.
fn apply_now(sys: &Sys, state: &mut State, found: &Found, config: &Path, undo: bool) -> Result<(), Fail> {
    step("snapshot");
    state.undo = false;
    super::undo::disarm(sys);
    if undo {
        super::undo::make_before(sys, state).inspect_err(|_| super::undo::forget(sys))?;
        state.undo = true;
    }
    state.phase = Phase::Installing;
    state.save(sys)?;
    step("installing");
    let mut args: Vec<String> = vec!["-U".into(), "--noconfirm".into(), "--".into()];
    args.extend(found.files.iter().map(|(_, p)| p.to_string_lossy().into_owned()));
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let done = pacman(sys, config, &sys.path("var/lib/pacman"), &args);
    state.when = feed::now();
    match done {
        Ok(_) => {
            state.phase = Phase::Good;
            state.installed = state.version.clone();
            Ok(())
        }
        Err(said) => {
            state.phase = Phase::Failed;
            Err(failed(said))
        }
    }
}

/// Copies every file, only listed ones, into root's own folder, checking size
/// and hash as it is written: what is checked is what will be installed.
/// Also hands back the clean-up choice, if one came along.
fn receive(input: &mut impl Read, release: &Release, repo: &Path, cache: &Path) -> Result<Option<Vec<u8>>, Fail> {
    let mut wanted: HashMap<&str, &feed::File> = release.files.iter().map(|f| (f.name.as_str(), f)).collect();
    let mut seeded = 0u64;
    let mut buf = vec![0u8; 1 << 20];
    let mut asked = None;
    while let Some((name, size)) = bundle::next(input).map_err(io)? {
        if name == "choices.json" && asked.is_none() && size <= MAX_CHOICES {
            let mut data = vec![0; size as usize];
            input.read_exact(&mut data).map_err(io)?;
            asked = Some(data);
            continue;
        }
        let (to, sha) = if let Some(seed) = name.strip_prefix("seed/") {
            // A package of the system's that the user's side fetched already.
            // pacman checks its signature and hash before it is used.
            seeded = seeded.saturating_add(size);
            let package = seed.strip_suffix(".sig").unwrap_or(seed);
            if !feed::good_file_name(seed)
                || !(package.ends_with(".pkg.tar.zst") || package.ends_with(".pkg.tar.xz"))
                || release.files.iter().any(|f| f.name == package)
                || seeded > MAX_SEEDS
            {
                return Err(Fail::Forged("The download holds a file it may not.".into()));
            }
            (cache.join(seed), None)
        } else {
            let Some(f) = wanted.remove(name.as_str()) else {
                return Err(Fail::Forged(format!("The download holds a file that is not listed: {name:?}.")));
            };
            if size != f.size {
                return Err(Fail::Forged(format!("{name} does not have the listed size.")));
            }
            (repo.join(&name), Some(f.sha256.clone()))
        };
        if free_space(repo) < size.saturating_add(200 << 20) {
            return Err(Fail::Other("There is not enough room on the disk for the update.".into()));
        }
        let mut out = std::fs::OpenOptions::new().write(true).create_new(true).open(&to).map_err(io)?;
        let mut left = size;
        let mut hasher = <sha2::Sha256 as sha2::Digest>::new();
        while left > 0 {
            let n = left.min(buf.len() as u64) as usize;
            input.read_exact(&mut buf[..n]).map_err(io)?;
            sha2::Digest::update(&mut hasher, &buf[..n]);
            out.write_all(&buf[..n]).map_err(io)?;
            left -= n as u64;
        }
        out.sync_all().map_err(io)?;
        if let Some(sha) = sha
            && feed::hex(&sha2::Digest::finalize(hasher)) != sha
        {
            return Err(Fail::Forged(format!("{name} is not the listed file.")));
        }
    }
    // Not every package has to come: only what this computer needs, which
    // pacman finds out. The database it finds that with does.
    if wanted.contains_key(format!("{REPO}.db").as_str()) {
        return Err(Fail::Other("The download is not complete: the package database is missing.".into()));
    }
    // Every package is what its name says.
    for p in release.packages.iter().filter(|p| repo.join(&p.file).exists()) {
        let info = pkginfo(&repo.join(&p.file)).map_err(|_| Fail::Forged(format!("{} is not a package.", p.file)))?;
        let has = |line: String| info.lines().any(|l| l == line);
        if !has(format!("pkgname = {}", p.name)) || !has(format!("pkgver = {}", p.version)) {
            return Err(Fail::Forged(format!("{} is not the package {} {}.", p.file, p.name, p.version)));
        }
    }
    Ok(asked)
}

fn pkginfo(path: &Path) -> Result<String, String> {
    output(Command::new("/usr/bin/bsdtar").env("LC_ALL", "C.UTF-8").arg("-xOqf").arg(path).arg(".PKGINFO"))
}

fn capital(word: &str) -> String {
    let mut c = word.chars();
    c.next().map(|f| f.to_uppercase().chain(c).collect()).unwrap_or_default()
}

fn write_config(sys: &Sys, dir: &Path) -> Result<PathBuf, String> {
    let system = std::fs::read_to_string(sys.path("etc/pacman.conf")).map_err(|e| format!("pacman.conf: {e}"))?;
    let path = dir.join("pacman.conf");
    std::fs::write(&path, plan::config(&system, &dir.join("repo"))).map_err(|e| e.to_string())?;
    Ok(path)
}

pub(super) fn running_kernel(sys: &Sys) -> String {
    let release = sys.run("uname", &["-r"]).unwrap_or_default();
    std::fs::read_to_string(sys.path("usr/lib/modules").join(release.trim()).join("pkgbase"))
        .map(|s| s.trim().to_string())
        .unwrap_or_default()
}

pub(super) fn pacman_command(sys: &Sys, config: &Path, db: &Path) -> Command {
    let mut c = sys.command("pacman");
    // Read by the note that pacman prints about upgrades made outside Updates.
    c.env("REKINDLE_RUN", "1");
    c.arg("--config").arg(config).arg("--dbpath").arg(db);
    if !sys.is_real() {
        c.arg("--root").arg(&sys.root).arg("--logfile").arg(sys.path("var/log/pacman.log"));
        c.arg("--disable-sandbox").arg("--gpgdir").arg(sys.path("etc/pacman.d/gnupg"));
    }
    c
}

fn pacman(sys: &Sys, config: &Path, db: &Path, args: &[&str]) -> Result<String, String> {
    output(pacman_command(sys, config, db).args(args))
}

fn failed(said: String) -> Fail {
    Fail::Other(plain(&said))
}

/// New signing keys have to be in place before packages signed with them can be
/// checked, so the keyring packages go first, on their own.
fn upgrade_keyrings(sys: &Sys, config: &Path, db: &Path, cache: &Path) -> Result<(), Fail> {
    let outdated: Vec<String> = pacman(sys, config, db, &["-Quq"])
        .unwrap_or_default()
        .lines()
        .filter(|n| matches!(*n, "archlinux-keyring" | "chaotic-keyring"))
        .map(str::to_string)
        .collect();
    if outdated.is_empty() {
        return Ok(());
    }
    step("keys");
    let cache_arg = cache.to_string_lossy().into_owned();
    let mut args = vec!["-Sw", "--noconfirm", "--cachedir", &cache_arg];
    args.extend(outdated.iter().map(String::as_str));
    pacman(sys, config, db, &args).map_err(failed)?;
    // Installed into the running system, with its own database and lock.
    let mut args = vec!["-U".to_string(), "--noconfirm".into(), "--needed".into()];
    for name in &outdated {
        let shown = pacman(sys, config, db, &["-Sddp", "--print-format", "%f", name]).map_err(failed)?;
        for f in shown.lines().filter(|l| l.contains(".pkg.tar.")) {
            args.push(cache.join(f).to_string_lossy().into_owned());
        }
    }
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    pacman(sys, config, &sys.path("var/lib/pacman"), &args).map_err(failed)?;
    Ok(())
}

/// The package files pacman will install, and what they say about themselves.
struct Found {
    files: Vec<(String, PathBuf)>,
    info: Vec<String>,
}

impl Found {
    fn new(sys: &Sys, config: &Path, db: &Path, cache: &Path, worked: &Worked) -> Result<Found, Fail> {
        let names: Vec<String> =
            worked.coming.iter().map(|l| l.split(' ').take(2).collect::<Vec<_>>().join("/")).collect();
        let mut args = vec!["-Sdd", "--print", "--print-format", "%n %f"];
        args.extend(names.iter().map(String::as_str));
        let out = pacman(sys, config, db, &args).map_err(failed)?;
        let mut files = Vec::new();
        for (name, file) in out.lines().filter_map(|l| l.split_once(' ')) {
            let at = [cache.to_path_buf(), stage(sys).join("repo"), sys.path(SYSTEM_CACHE)]
                .iter()
                .map(|d| d.join(file))
                .find(|p| p.exists())
                .ok_or_else(|| Fail::Other(format!("The download is not complete: {file} is missing.")))?;
            files.push((name.to_string(), at));
        }
        let info = files.iter().map(|(_, p)| pkginfo(p).unwrap_or_default()).collect();
        Ok(Found { files, info })
    }

    /// The values of one key over all the packages.
    fn says<'a>(&'a self, key: &'a str) -> impl Iterator<Item = &'a str> {
        self.info.iter().flat_map(|i| i.lines()).filter_map(move |l| l.strip_prefix(key)?.strip_prefix(" = "))
    }

    fn replaced(&self) -> HashSet<String> {
        self.says("replaces")
            .chain(self.says("conflict"))
            .map(|v| v.split(['<', '>', '=']).next().unwrap_or("").to_string())
            .collect()
    }

    fn removes_something(&self, sys: &Sys, config: &Path, db: &Path) -> Result<bool, Fail> {
        let installed = pacman(sys, config, db, &["-Qq"]).map_err(failed)?;
        let coming: HashSet<&str> = self.files.iter().map(|(n, _)| n.as_str()).collect();
        let replaced = self.replaced();
        Ok(installed.lines().any(|p| replaced.contains(p) && !coming.contains(p)))
    }

    /// pacman notices a file that is in the way only when it installs. Found
    /// here instead: a file that exists, that no package being replaced owns.
    fn file_conflicts(&self, sys: &Sys, config: &Path, db: &Path, worked: &Worked) -> Result<(), Fail> {
        let changing: HashSet<&str> = worked.coming.iter().map(|l| plan::name_of(l)).collect();
        let mut owner: HashMap<String, String> = HashMap::new();
        for line in pacman(sys, config, db, &["-Ql"]).map_err(failed)?.lines() {
            if let Some((pkg, path)) = line.split_once(' ') {
                let path = if sys.is_real() {
                    path
                } else {
                    path.strip_prefix(&*sys.root.to_string_lossy()).unwrap_or(path)
                };
                owner.insert(path.trim_start_matches('/').to_string(), pkg.to_string());
            }
        }
        let replaced = self.replaced();
        let no_extract = no_extract(config);
        let mut blocked = Vec::new();
        for (package, path) in &self.files {
            let members = output(Command::new("/usr/bin/bsdtar").env("LC_ALL", "C.UTF-8").arg("-tf").arg(path))
                .map_err(|e| Fail::Other(format!("{} cannot be read: {e}", path.display())))?;
            for file in members.lines() {
                if file.ends_with('/') || file.starts_with('.') || no_extract.iter().any(|g| glob(g, file)) {
                    continue;
                }
                let Ok(meta) = sys.path(file).symlink_metadata() else { continue };
                if meta.is_dir() {
                    continue;
                }
                match owner.get(file) {
                    Some(o) if changing.contains(o.as_str()) || replaced.contains(o) => {}
                    Some(o) => blocked.push(format!("/{file} belongs to {o} and {package} wants it")),
                    None => blocked.push(format!("/{file} is in the way of {package}")),
                }
                if blocked.len() == 4 {
                    break;
                }
            }
        }
        if blocked.is_empty() {
            Ok(())
        } else {
            Err(Fail::Other(format!(
                "Files on this computer are in the way of the update: {}. Move them away, then try again.",
                blocked.join("; ")
            )))
        }
    }

    /// A library that a Forge program loads and the update would take away, as
    /// a sentence about it. Only the default library folders count, and what
    /// was missing before is no reason to wait.
    fn lost_library(&self, sys: &Sys, config: &Path, db: &Path, release: &Release) -> Result<Option<String>, Fail> {
        if release.packages.iter().all(|p| p.needs.is_empty()) {
            return Ok(None);
        }
        let library = |path: &str| -> Option<String> {
            let name = path.strip_prefix("usr/lib/").or_else(|| path.strip_prefix("usr/lib32/"))?;
            (!name.is_empty() && !name.contains('/')).then(|| name.to_string())
        };
        let changing: HashSet<&str> = self.files.iter().map(|(n, _)| n.as_str()).collect();
        let replaced = self.replaced();
        let stays = |p: &str| !changing.contains(p) && !replaced.contains(p);
        let (mut before, mut after) = (HashSet::new(), HashSet::new());
        let mut installed = HashSet::new();
        for line in pacman(sys, config, db, &["-Ql"]).map_err(failed)?.lines() {
            let Some((package, path)) = line.split_once(' ') else { continue };
            installed.insert(package.to_string());
            let path = if sys.is_real() { path } else { path.strip_prefix(&*sys.root.to_string_lossy()).unwrap_or(path) };
            let Some(name) = library(path.trim_start_matches('/')) else { continue };
            if stays(package) {
                after.insert(name.clone());
            }
            before.insert(name);
        }
        for (_, file) in &self.files {
            let members = output(Command::new("/usr/bin/bsdtar").env("LC_ALL", "C.UTF-8").arg("-tf").arg(file))
                .map_err(|e| Fail::Other(format!("{} cannot be read: {e}", file.display())))?;
            after.extend(members.lines().filter_map(library));
        }
        // `libx.so.1` is also there as `libx.so.1.2`, its link made by ldconfig.
        let has = |set: &HashSet<String>, so: &str| {
            set.iter().any(|f| f.strip_prefix(so).is_some_and(|rest| rest.is_empty() || rest.starts_with('.')))
        };
        for p in &release.packages {
            let changes = changing.contains(p.name.as_str());
            if !changes && (!installed.contains(&p.name) || replaced.contains(&p.name)) {
                continue;
            }
            for so in p.needs.iter().filter(|so| !has(&after, so)) {
                let name = p.name.split('-').map(capital).collect::<Vec<_>>().join(" ");
                if has(&before, so) {
                    return Ok(Some(format!("{name} still needs {so}; the system part waits for a new {name}.")));
                }
                // A new version of it that wants another number of a library
                // that is here would not start.
                let stem = so.find(".so").map_or(so.as_str(), |i| &so[..i + 3]);
                if changes && before.iter().any(|f| f.starts_with(stem)) {
                    return Ok(Some(format!("The new {name} needs {so}, which this computer would not have; it waits.")));
                }
            }
        }
        Ok(None)
    }

    /// Room for the installed files and the snapshot on the system disk, and
    /// for new kernel images on /boot.
    fn room(&self, sys: &Sys, worked: &Worked, restart: bool, without_undo: bool) -> Result<bool, Fail> {
        // The old files stay in the snapshot, so the new ones are all extra.
        let need = self.says("size").filter_map(|s| s.parse::<u64>().ok()).sum::<u64>() + (1 << 30);
        // A root kept from going back gives way to an update.
        let cleared = free_space(&sys.root) < need && super::undo::make_room(sys);
        if free_space(&sys.root) < need {
            return Err(Fail::Other(format!(
                "The system disk needs {} GB free for this update and its way back.",
                need.div_ceil(1 << 30)
            )));
        }
        if !restart {
            return Ok(cleared);
        }
        let (images, biggest) = boot_images(sys);
        let new_images = worked.coming.iter().map(|l| plan::name_of(l)).any(|n| {
            n.starts_with("linux") || n.starts_with("nvidia") || n.ends_with("-ucode") || n == "mkinitcpio" || n == "systemd"
                // A new restart screen makes every start-up image again.
                || n == "rekindle"
        });

        // Images may grow, and one is written beside its old self.
        let need = if new_images { images / 10 + biggest + biggest / 2 + (16 << 20) } else { 16 << 20 };
        // GRUB can read the old kernel from the system disk itself, unless that
        // is locked; then it must fit on /boot as well.
        if new_images
            && !without_undo
            && super::undo::locked(sys)
            && free_space(&sys.path("boot")) < need + 2 * biggest
        {
            return Err(Fail::Other(
                "NO-UNDO /boot is too small to keep the old kernel too. If the new one did not start at all, you would have to repair the computer by hand."
                    .into(),
            ));
        }
        if free_space(&sys.path("boot")) < need {
            return Err(Fail::Other(boot_full(need, kernels(sys))));
        }
        Ok(cleared)
    }
}

/// How many kernels lie on /boot.
fn kernels(sys: &Sys) -> usize {
    std::fs::read_dir(sys.path("boot"))
        .map(|d| d.flatten().filter(|e| e.file_name().to_string_lossy().starts_with("vmlinuz-")).count())
        .unwrap_or(0)
}

/// What to say when /boot is full. Only somebody with a second kernel can
/// remove one.
fn boot_full(need: u64, kernels: usize) -> String {
    let mb = need.div_ceil(1 << 20);
    if kernels > 1 {
        format!("/boot needs {mb} MB free for this update; remove a kernel that you do not use to make room.")
    } else {
        format!("The start partition (/boot) is too small: this update needs {mb} MB free on it.")
    }
}

fn no_extract(config: &Path) -> Vec<String> {
    std::fs::read_to_string(config)
        .unwrap_or_default()
        .lines()
        .filter_map(|l| l.trim().strip_prefix("NoExtract"))
        .filter_map(|l| l.trim_start().strip_prefix('='))
        .flat_map(|l| l.split_whitespace().map(str::to_string).collect::<Vec<_>>())
        .collect()
}

/// pacman's simple patterns: `*` for anything.
fn glob(pattern: &str, text: &str) -> bool {
    match pattern.split_once('*') {
        None => pattern == text,
        Some((head, rest)) => {
            text.starts_with(head)
                && (head.len()..=text.len()).any(|i| text.is_char_boundary(i) && glob(rest, &text[i..]))
        }
    }
}

/// The size of the kernels and start-up images, and of the biggest.
fn boot_images(sys: &Sys) -> (u64, u64) {
    let sizes: Vec<u64> = std::fs::read_dir(sys.path("boot"))
        .map(|d| {
            d.flatten()
                .filter(|e| {
                    let n = e.file_name();
                    let n = n.to_string_lossy();
                    n.starts_with("vmlinuz") || n.starts_with("initramfs")
                })
                .filter_map(|e| e.metadata().ok())
                .map(|m| m.len())
                .collect()
        })
        .unwrap_or_default();
    (sizes.iter().sum(), sizes.iter().copied().max().unwrap_or(0))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn advice_when_boot_is_full() {
        assert!(!boot_full(46 << 20, 1).contains("remove"));
        assert!(boot_full(46 << 20, 1).contains("46 MB"));
        assert!(boot_full(46 << 20, 2).contains("remove a kernel"));
    }

    #[test]
    fn globs() {
        assert!(glob("usr/share/*.desktop", "usr/share/a/b.desktop"));
        assert!(!glob("usr/share/*.desktop", "usr/share/a/b.png"));
        assert!(glob("a", "a") && !glob("a", "ab"));
    }
}
