//! Working an update out: the same steps for the user's side (to say what is
//! coming) and for root (to install it). pacman is given by the caller.
//!
//! System packages come from Arch and Forge's from the release, in one
//! transaction. Only what has a newer version is touched. Nothing is forced or
//! left out to make it fit.

use crate::feed::{self, Channel, REPO, Release};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::path::Path;

pub type Pacman<'a> = dyn Fn(&[&str]) -> Result<String, String> + 'a;

/// A new kernel that a driver built here did not build for.
#[derive(Serialize, Deserialize, Default, Debug, Clone, PartialEq)]
pub struct Blocked {
    /// "name version" of the kernel.
    pub packages: Vec<String>,
    /// What IgnorePkg kept back then.
    pub held: Vec<String>,
    /// The driver packages that were coming with it: a new one is a new try.
    pub drivers: Vec<String>,
}

/// The system packages that would take a library away from a Forge program,
/// and why, as root found when it last looked at them.
#[derive(Serialize, Deserialize, Default, Debug, Clone, PartialEq)]
pub struct Waits {
    pub key: String,
    pub why: String,
}

pub struct Ask<'a> {
    pub release: &'a Release,
    pub channel: &'a Channel,
    /// The package names of the release this computer has, to tell new ones.
    pub previous: &'a [String],
    pub blocked: &'a Blocked,
    pub waits: &'a Waits,
    /// A card here runs on NVIDIA's driver.
    pub nvidia: bool,
    /// The Forge version installed here.
    pub installed: &'a str,
}

#[derive(Debug, Default)]
pub struct Worked {
    /// `forge-os/<name>` of packages this computer does not have yet.
    pub targets: Vec<String>,
    /// "repo name version size" of everything that will be installed.
    pub coming: Vec<String>,
    /// Packages kept back, by IgnorePkg or by Rekindle, that have a newer
    /// version.
    pub held: Vec<String>,
    /// What Rekindle itself keeps back for this update: the `--ignore` list.
    pub ignore: Vec<String>,
    /// Those of `held` that are Rekindle's doing, not IgnorePkg's.
    pub kept: Vec<String>,
    /// Something in use by the running session changes, or may.
    pub restart: bool,
    /// Set when this is Forge's part on its own: why the system's waits.
    pub system_waits: String,
}

/// The name in a "repo name version size" line.
pub fn name_of(line: &str) -> &str {
    line.split(' ').nth(1).unwrap_or("")
}

pub fn version_of(line: &str) -> &str {
    line.split(' ').nth(2).unwrap_or("")
}

pub fn is_ours(line: &str) -> bool {
    line.split(' ').next() == Some(REPO)
}

impl Worked {
    /// The whole system upgrade, or Forge's own packages by name. The first
    /// word of the arguments for downloading (`-Suw`) and installing (`-Su`).
    pub fn operation(&self, download: bool) -> &'static str {
        match (self.system_waits.is_empty(), download) {
            (true, false) => "-Su",
            (true, true) => "-Suw",
            (false, false) => "-S",
            (false, true) => "-Sw",
        }
    }

    /// Names the system packages of one release's update.
    pub fn system_key(&self, release: &Release) -> String {
        let mut set: Vec<String> =
            self.coming.iter().filter(|l| !is_ours(l)).map(|l| format!("{} {}", name_of(l), version_of(l))).collect();
        set.sort();
        feed::sha256(format!("{}\n{}", release.version, set.join("\n")).as_bytes())
    }

    pub fn arguments<'a>(&'a self, first: &[&'a str]) -> Vec<&'a str> {
        let mut args = first.to_vec();
        for name in &self.ignore {
            args.extend(["--ignore", name.as_str()]);
        }
        args.extend(self.targets.iter().map(String::as_str));
        args
    }

    /// Names one set of changes, to tell it from another.
    pub fn id(&self) -> String {
        let mut set: Vec<String> = self.coming.iter().map(|l| format!("{} {}", name_of(l), version_of(l))).collect();
        set.sort();
        feed::sha256(set.join("\n").as_bytes())[..16].to_string()
    }

    pub fn system(&self) -> usize {
        self.coming.iter().filter(|l| !is_ours(l)).count()
    }

    /// The new version of the kernel `kernel`, if it changes.
    pub fn new_kernel(&self, kernel: &str) -> Option<String> {
        self.coming.iter().find(|l| name_of(l) == kernel).map(|l| version_of(l).to_string())
    }
}

#[derive(Debug)]
pub enum Why {
    /// Not to be installed yet; nothing is wrong with this computer.
    Waiting(String),
    Other(String),
}

pub fn work_out(pacman: &Pacman, ask: &Ask) -> Result<Worked, Why> {
    let installed: HashSet<String> =
        pacman(&["-Qq"]).map_err(|e| Why::Other(plain(&e)))?.lines().map(str::to_string).collect();
    let upgrades = pacman(&["-Qu"]).unwrap_or_default();
    let ignore = if ask.nvidia { x_server_kept(pacman, &upgrades).map_err(|e| Why::Other(plain(&e)))? } else { vec![] };
    let newer = |n: &str| upgrades.lines().any(|l| l.split(' ').next() == Some(n) && !l.ends_with("[ignored]"));
    let kept: Vec<String> = ignore.iter().filter(|n| newer(n)).cloned().collect();
    let mut w = Worked {
        held: upgrades
            .lines()
            .filter(|l| l.ends_with("[ignored]"))
            .filter_map(|l| l.split(' ').next())
            .map(str::to_string)
            .collect(),
        targets: ask
            .release
            .packages
            .iter()
            .filter(|p| {
                !p.optional
                    && !installed.contains(&p.name)
                    && !ask.previous.is_empty()
                    && !ask.previous.contains(&p.name)
            })
            .map(|p| format!("{REPO}/{}", p.name))
            .collect(),
        ignore,
        kept,
        ..Worked::default()
    };
    if !w.kept.is_empty() {
        w.held.extend(w.kept.clone());
        w.held.sort();
        w.held.dedup();
    }
    const PRINT: [&str; 3] = ["--print", "--print-format", "%r %n %v %s"];
    let list = |out: String| -> Vec<String> { out.lines().filter(|l| l.split(' ').count() == 4).map(str::to_string).collect() };
    let upgrade = |w: &Worked| pacman(&w.arguments(&[&["-Su"], &PRINT[..]].concat()));
    // Set when the system's part is left out: why.
    let mut leave = String::new();
    match upgrade(&w) {
        // pacman asks whether to install a held package that something needs,
        // and --noconfirm says yes: that does not resolve either.
        Ok(out) => {
            w.coming = list(out);
            if w.coming.iter().any(|l| w.ignore.iter().any(|n| n == name_of(l)))
                || clashes(pacman, &w).map_err(|e| Why::Other(plain(&e)))?
            {
                leave = X_WAITS.into();
            }
        }
        Err(said) => {
            // Is it what was kept back that does not fit, or something else?
            let free = Worked { targets: w.targets.clone(), ..Worked::default() };
            match upgrade(&free) {
                _ if w.ignore.is_empty() => return Err(unfit(ask.release, &said)),
                Err(said) => return Err(unfit(ask.release, &said)),
                Ok(_) => leave = X_WAITS.into(),
            }
        }
    }
    let ours: Vec<String> = if !leave.is_empty() {
        let outdated = upgrades
            .lines()
            .filter(|l| !l.ends_with("[ignored]"))
            .filter_map(|l| l.split(' ').next())
            .filter(|n| ask.release.packages.iter().any(|p| p.name == *n))
            .map(|n| format!("{REPO}/{n}"));
        w.targets.iter().cloned().chain(outdated).collect()
    } else if !ask.waits.key.is_empty() && ask.waits.key == w.system_key(ask.release) {
        leave = ask.waits.why.clone();
        w.coming.iter().filter(|l| is_ours(l)).map(|l| format!("{REPO}/{}", name_of(l))).collect()
    } else {
        vec![]
    };
    // All of the system's part or none of it: without it, Forge's own packages
    // go alone, if they need nothing that is not here.
    if !leave.is_empty() {
        let why = leave;
        w.targets = ours;
        if w.targets.is_empty() {
            return Err(Why::Waiting(why));
        }
        w.system_waits = why.clone();
        let args = w.arguments(&[&["-S"], &PRINT[..]].concat());
        w.coming = list(pacman(&args).map_err(|_| Why::Waiting(why.clone()))?);
        if !w.coming.iter().all(|l| is_ours(l)) {
            return Err(Why::Waiting(why));
        }
    }
    let drivers = driver_packages(&w.coming);
    for l in &w.coming {
        let (name, version) = (name_of(l), version_of(l));
        if let Some(bad) = ask.channel.bad.iter().find(|b| b.name == name && b.version == version) {
            return Err(Why::Waiting(format!("Waiting: {name} {version} is known to be bad. {}", bad.why).trim().into()));
        }
        if ask.blocked.held == w.held
            && ask.blocked.drivers == drivers
            && ask.blocked.packages.contains(&format!("{name} {version}"))
        {
            return Err(Why::Waiting(format!("Waiting: a driver on this computer does not build for {name} {version}.")));
        }
    }
    // Only applications, all from Forge, need no restart. Anything else, and
    // anything unsure, does. Rekindle is rebuilt for every version: it is one
    // of them only when what is installed here has the very same sources.
    w.restart = !w.coming.iter().all(|l| {
        is_ours(l)
            && ask.release.packages.iter().any(|p| {
                p.live && p.name == name_of(l) && (p.name != "rekindle" || unchanged_since(p, ask.installed))
            })
    });

    Ok(w)
}

fn unchanged_since(p: &feed::Package, installed: &str) -> bool {
    !p.since.is_empty() && !installed.is_empty() && feed::compare(installed, &p.since).is_ge()
}

const X_WAITS: &str = "The system's updates wait: they need a new X server, which can't load the NVIDIA driver held on this computer.";
const VIDEO_ABI: &str = "X-ABI-VIDEODRV_VERSION=";

/// What `pacman -Qi` and `-Si` say about one package.
#[derive(Default)]
struct About {
    name: String,
    version: String,
    provides: Vec<String>,
    depends: Vec<String>,
    conflicts: Vec<String>,
}

impl About {
    fn all(said: &str) -> Vec<About> {
        let mut out: Vec<About> = vec![];
        for line in said.lines().filter(|l| !l.starts_with(' ')) {
            let Some((key, value)) = line.split_once(" : ") else { continue };
            let words = || value.split_whitespace().filter(|v| *v != "None").map(str::to_string).collect();
            if key.trim() == "Name" {
                out.push(About { name: value.trim().into(), ..About::default() });
                continue;
            }
            let Some(p) = out.last_mut() else { continue };
            match key.trim() {
                "Version" => p.version = value.trim().into(),
                "Provides" => p.provides = words(),
                "Depends On" => p.depends = words(),
                "Conflicts With" => p.conflicts = words(),
                _ => {}
            }
        }
        out
    }

    /// The major number of the video driver ABI an X server has.
    fn video_abi(&self) -> Option<&str> {
        self.provides.iter().find_map(|p| p.strip_prefix(VIDEO_ABI)?.split('.').next())
    }

    fn needs(&self, other: &str) -> bool {
        self.depends.iter().any(|d| d.split(['<', '>', '=']).next() == Some(other))
    }
}

/// The NVIDIA X driver is built for one video ABI of the X server. While the
/// driver is held, a server with another one is kept back too, with what was
/// built with it and what says which ABI it wants. Empty when there is no need.
/// `upgrades` is what `-Qu` said.
fn x_server_kept(pacman: &Pacman, upgrades: &str) -> Result<Vec<String>, String> {
    let line = |name: &str| upgrades.lines().find(|l| l.split(' ').next() == Some(name));
    // The driver comes too: it and the new server belong together.
    if line("nvidia-utils").is_some_and(|l| !l.ends_with("[ignored]")) {
        return Ok(vec![]);
    }
    let installed = About::all(&pacman(&["-Qi"])?);
    let mut kept: Vec<&About> = vec![];
    for server in installed.iter().filter(|p| p.video_abi().is_some() && line(&p.name).is_some()) {
        let coming = About::all(&pacman(&["-Si", &server.name])?);
        // The first repository that has it is the one it comes from.
        if coming.first().and_then(About::video_abi).is_some_and(|abi| Some(abi) != server.video_abi()) {
            kept.push(server);
        }
    }
    if kept.is_empty() {
        return Ok(vec![]);
    }
    // Built from one source: the same version, and one needs the other.
    let mut i = 0;
    while i < kept.len() {
        let one = kept[i];
        for p in &installed {
            if p.version == one.version && (p.needs(&one.name) || one.needs(&p.name)) && !kept.iter().any(|k| k.name == p.name)
            {
                kept.push(p);
            }
        }
        i += 1;
    }
    // Drivers, which name the server's ABI they are for.
    let wants_abi = |p: &About| p.depends.iter().chain(&p.conflicts).any(|d| d.starts_with("X-ABI-"));
    let mut names: Vec<String> =
        kept.iter().map(|p| p.name.clone()).chain(installed.iter().filter(|p| wants_abi(p)).map(|p| p.name.clone())).collect();
    names.sort();
    names.dedup();
    Ok(names)
}

/// `--print` does not look at conflicts, so one between a package that is
/// coming and one that is kept back would only stop the install itself.
fn clashes(pacman: &Pacman, w: &Worked) -> Result<bool, String> {
    if w.ignore.is_empty() || w.coming.is_empty() {
        return Ok(false);
    }
    let base = |s: &str| s.split(['<', '>', '=']).next().unwrap_or("").to_string();
    let about = |first: &str, names: Vec<&str>| {
        let mut args = vec![first];
        args.extend(names);
        pacman(&args).map(|said| About::all(&said))
    };
    let kept: HashSet<String> = about("-Qi", w.ignore.iter().map(String::as_str).collect())?
        .iter()
        .flat_map(|p| p.provides.iter().map(|v| base(v)).chain([p.name.clone()]))
        .collect();
    let coming: Vec<String> = w.coming.iter().map(|l| l.split(' ').take(2).collect::<Vec<_>>().join("/")).collect();
    let coming = about("-Si", coming.iter().map(String::as_str).collect())?;
    // `-T` succeeds when what is installed satisfies it.
    Ok(coming.iter().flat_map(|p| &p.conflicts).any(|c| kept.contains(&base(c)) && pacman(&["-T", c]).is_ok()))
}

/// "name version" of what brings a driver that is built here.
pub fn driver_packages(coming: &[String]) -> Vec<String> {
    let mut out: Vec<String> = coming
        .iter()
        .filter(|l| name_of(l).contains("dkms") || name_of(l).contains("nvidia"))
        .map(|l| format!("{} {}", name_of(l), version_of(l)))
        .collect();
    out.sort();
    out
}

/// Why pacman could not resolve it. If a Forge package is in the way, the
/// cure is a new Forge release and there is nothing for the person to do.
fn unfit(release: &Release, said: &str) -> Why {
    let ours = said
        .lines()
        .filter(|l| l.contains("breaks dependency") || l.contains("unable to satisfy dependency") || l.contains("could not satisfy"))
        .any(|l| {
            l.split([' ', '\'', ':', ',']).any(|word| release.packages.iter().any(|p| p.name == word))
        });
    if ours {
        Why::Waiting("Waiting for a Forge update: the newest system libraries don't fit this Forge yet.".into())
    } else {
        Why::Other(plain(said))
    }
}

/// What pacman said, in words a person can act on.
pub fn plain(said: &str) -> String {
    let line = |pat: &str| {
        said.lines()
            .filter(|l| l.contains(pat))
            .map(|l| l.trim_start_matches("error: ").trim_start_matches(":: ").trim_start_matches("warning: "))
            .take(4)
            .collect::<Vec<_>>()
            .join("; ")
    };
    let has = |pat: &str| said.contains(pat);
    if has("unable to lock database") {
        "Another program is installing or removing software. Wait for it, then try again.".into()
    } else if has("are in conflict") || has("conflicting dependencies") {
        format!("Two programs can't be installed together: {}. Remove one of them, then try again.", line("conflict"))
    } else if has("could not satisfy dependencies") {
        format!("The update does not fit the programs on this computer: {}{}", line("breaks dependency"), line("unable to satisfy"))
    } else if has("invalid or corrupted package") || has("signature") || has("PGP") {
        format!("A system package's signature was not accepted: {}", line("error:"))
    } else if has("not enough free disk space") || has("No space left") {
        "There is not enough room on the disk for the update.".into()
    } else if has("failed retrieving file") || has("Could not resolve host") || has("failed to synchronize") {
        "The system's package servers could not be reached. Check the internet connection and try again.".into()
    } else {
        let mut why = line("error:");
        if why.is_empty() {
            why = said.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("it said nothing").trim().to_string();
        }
        format!("pacman could not work the update out: {why}")
    }
}

/// The system's pacman.conf with the release's repository, at `repo`, in front.
/// Whatever else it lists (chaotic-aur or not) and IgnorePkg stay as they are.
pub fn config(system: &str, repo: &Path) -> String {
    let ours = format!("[{REPO}]\nSigLevel = Optional TrustAll\nServer = file://{}\n\n", repo.display());
    let (mut out, mut added, mut skip, mut in_options) = (String::new(), false, false, false);
    for line in system.lines() {
        let t = line.trim();
        if t.starts_with('[') {
            let name = t.trim_matches(['[', ']']);
            in_options = name == "options";
            // Our own, and the ISO build's local repository, which isn't there.
            skip = name == REPO || name == "forge-os-local";
            if !in_options && !added {
                out.push_str(&ours);
                added = true;
            }
        }
        // Where the database and cache are is decided on the command line.
        let key = t.split('=').next().unwrap_or("").trim();
        if skip || (in_options && matches!(key, "DBPath" | "CacheDir" | "RootDir")) {
            continue;
        }
        out.push_str(line);
        out.push('\n');
        if t == "[options]" {
            out.push_str("CheckSpace\n");
            // pacman's own default is one at a time.
            if !system.lines().any(|l| l.split('=').next().is_some_and(|k| k.trim() == "ParallelDownloads")) {
                out.push_str("ParallelDownloads = 5\n");
            }
        }
    }
    if !added {
        out.push('\n');
        out.push_str(&ours);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_gets_our_repository_first() {
        let got = config(
            "[options]\nDBPath = /x\nIgnorePkg = a\n\n[forge-os-local]\nServer = file:///gone\n\n[core]\nInclude = /m\n",
            Path::new("/s"),
        );
        assert!(!got.contains("forge-os-local") && !got.contains("/gone") && !got.contains("DBPath"));
        assert!(got.find("[forge-os]").unwrap() < got.find("[core]").unwrap());
        // The system's own block, as forge-keyring writes it, gives way to ours.
        let theirs = config(
            "[options]\n# >>> forge-keyring\n[forge-os]\nSigLevel = Required DatabaseRequired\nInclude = /etc/pacman.d/forge-mirrorlist\n\n# <<< forge-keyring\n[core]\n",
            Path::new("/s"),
        );
        assert!(!theirs.contains("forge-mirrorlist") && !theirs.contains("Required"), "{theirs}");
        assert_eq!(theirs.matches("[forge-os]").count(), 1, "{theirs}");
        assert!(got.contains("CheckSpace") && got.contains("IgnorePkg = a"));
        assert!(got.contains("ParallelDownloads = 5"));
        let theirs = config("[options]\nParallelDownloads = 2\n", Path::new("/s"));
        assert_eq!(theirs.matches("ParallelDownloads").count(), 1, "{theirs}");
    }
}
