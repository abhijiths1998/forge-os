//! Reading the package database, installing through the system's password
//! prompt, and taking away only what Anvil added.

use std::collections::{BTreeMap, BTreeSet};
use std::process::Command;

use serde::{Deserialize, Serialize};

use crate::{Env, valid_package, write_atomic};

#[derive(Serialize, Clone, Debug, Default, PartialEq)]
pub struct Info {
    pub repo: String,
    pub version: String,
    /// Bytes.
    pub installed_size: u64,
    pub download_size: u64,
}

fn pacman(env: &Env, args: &[&str]) -> Result<(bool, String), String> {
    let out = Command::new(&env.pacman).env("LC_ALL", "C").args(args).output().map_err(|e| format!("pacman could not be run: {e}"))?;
    Ok((out.status.success(), String::from_utf8_lossy(&out.stdout).into_owned()))
}

/// Every installed package.
pub fn installed(env: &Env) -> Result<BTreeSet<String>, String> {
    let (ok, out) = pacman(env, &["-Qq"])?;
    if !ok {
        return Err("pacman could not list what is installed".into());
    }
    Ok(out.lines().map(str::to_string).collect())
}

/// "33.54 MiB" in bytes.
pub fn parse_size(s: &str) -> u64 {
    let mut words = s.split_whitespace();
    let n: f64 = words.next().and_then(|n| n.parse().ok()).unwrap_or(0.0);
    let unit = match words.next() {
        Some("KiB") => 1024.0,
        Some("MiB") => 1048576.0,
        Some("GiB") => 1073741824.0,
        _ => 1.0,
    };
    (n * unit) as u64
}

/// `pacman -Si`/`-Qi` output: one map per package.
fn records(out: &str) -> Vec<BTreeMap<String, String>> {
    let mut all = Vec::new();
    let mut one = BTreeMap::new();
    let mut last = String::new();
    for line in out.lines() {
        if line.trim().is_empty() {
            if !one.is_empty() {
                all.push(std::mem::take(&mut one));
            }
            continue;
        }
        match line.split_once(" : ") {
            Some((k, v)) if !line.starts_with(' ') => {
                last = k.trim().to_string();
                one.insert(last.clone(), v.trim().to_string());
            }
            _ => {
                if let Some(v) = one.get_mut(&last) {
                    v.push(' ');
                    v.push_str(line.trim());
                }
            }
        }
    }
    if !one.is_empty() {
        all.push(one);
    }
    all
}

/// What the repositories know. A name that isn't there (gone, renamed,
/// AUR only) is simply missing from the answer.
pub fn repo_info(env: &Env, names: &[String]) -> Result<BTreeMap<String, Info>, String> {
    let names: Vec<&str> = names.iter().map(String::as_str).filter(|n| valid_package(n)).collect();
    if names.is_empty() {
        return Ok(BTreeMap::new());
    }
    let (_, out) = pacman(env, &[&["-Si", "--"], names.as_slice()].concat())?;
    let mut all = BTreeMap::new();
    for r in records(&out) {
        let get = |k: &str| r.get(k).cloned().unwrap_or_default();
        // The first repository listed wins, as it would when installing.
        all.entry(get("Name")).or_insert(Info {
            repo: get("Repository"),
            version: get("Version"),
            installed_size: parse_size(&get("Installed Size")),
            download_size: parse_size(&get("Download Size")),
        });
    }
    Ok(all)
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Item {
    pub name: String,
    pub version: String,
    /// Set when it isn't one of Arch's own repositories (chaotic-aur, say):
    /// that has to be said before it is installed.
    pub foreign: Option<String>,
    pub installed_size: u64,
    pub download_size: u64,
    /// Asked for, not pulled in as a dependency.
    pub asked: bool,
}

#[derive(Serialize, Clone, Debug, Default, PartialEq)]
pub struct Plan {
    /// Everything that would be installed, dependencies included.
    pub install: Vec<Item>,
    /// Asked for and already there.
    pub present: Vec<String>,
    /// Asked for and not in the repositories.
    pub unavailable: Vec<String>,
    pub installed_size: u64,
    pub download_size: u64,
    /// The dependencies could not be worked out: the list is only what was
    /// asked for.
    pub partial: bool,
}

const ARCH_REPOS: &[&str] = &["core", "extra", "multilib"];

/// What installing `names` would do. Changes nothing.
pub fn plan(env: &Env, names: &[String]) -> Result<Plan, String> {
    if let Some(bad) = names.iter().find(|n| !valid_package(n)) {
        return Err(format!("{bad:?} is not a package name"));
    }
    let have = installed(env)?;
    let mut plan = Plan::default();
    let mut want: Vec<String> = Vec::new();
    let unique: BTreeSet<&String> = names.iter().collect();
    let missing: Vec<String> = unique.iter().filter(|n| !have.contains(**n)).map(|n| (*n).clone()).collect();
    plan.present = unique.iter().filter(|n| have.contains(**n)).map(|n| (*n).clone()).collect();
    let known = repo_info(env, &missing)?;
    for name in missing {
        if known.contains_key(&name) { want.push(name) } else { plan.unavailable.push(name) }
    }
    if want.is_empty() {
        return Ok(plan);
    }
    let args: Vec<&str> = ["-Sp", "--print-format", "%n", "--needed", "--"].into_iter().chain(want.iter().map(String::as_str)).collect();
    let (ok, out) = pacman(env, &args)?;
    let mut all: BTreeSet<String> = want.iter().cloned().collect();
    if ok {
        all.extend(out.lines().filter(|l| valid_package(l) && !have.contains(*l)).map(str::to_string));
    }
    plan.partial = !ok;
    let info = repo_info(env, &all.iter().cloned().collect::<Vec<_>>())?;
    for name in all {
        let i = info.get(&name).cloned().unwrap_or_default();
        plan.installed_size += i.installed_size;
        plan.download_size += i.download_size;
        let foreign = (!i.repo.is_empty() && !ARCH_REPOS.contains(&i.repo.as_str())).then_some(i.repo);
        plan.install.push(Item { foreign, asked: want.contains(&name), name, version: i.version, installed_size: i.installed_size, download_size: i.download_size });
    }
    Ok(plan)
}

/// What one set added.
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
pub struct Added {
    /// Asked for by name.
    pub asked: BTreeSet<String>,
    /// Everything that was new, dependencies included.
    pub packages: BTreeSet<String>,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct State {
    pub sets: BTreeMap<String, Added>,
}

impl State {
    pub fn load(env: &Env) -> Result<State, String> {
        match std::fs::read_to_string(env.state.join("added.json")) {
            Ok(t) => serde_json::from_str(&t).map_err(|e| format!("Anvil's record of what it added is damaged: {e}")),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(State::default()),
            Err(e) => Err(e.to_string()),
        }
    }

    pub fn save(&self, env: &Env) -> Result<(), String> {
        let text = serde_json::to_string_pretty(self).map_err(|e| e.to_string())?;
        write_atomic(&env.state.join("added.json"), &text).map_err(|e| e.to_string())
    }
}

/// Runs pacman as the administrator. The password prompt is not where the list
/// can be read: pkexec's message ("Authentication is needed to run `…' as the
/// super user"), which our agent (polkit-gnome) shows, cuts a command over 80
/// characters down to its two ends, and names only what was asked, never the
/// dependencies. The whole line goes along as a detail the agent may show
/// behind "Details". So the plan has to be shown before this is run.
fn elevated(env: &Env, op: &str, names: &[String]) -> Result<(), String> {
    let out = Command::new(&env.pkexec)
        .arg(&env.pacman)
        .args([op, "--noconfirm", "--"])
        .args(names)
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .output()
        .map_err(|e| format!("the password prompt could not be opened: {e}"))?;
    match out.status.code() {
        Some(0) => Ok(()),
        Some(126 | 127) => Err("Cancelled: no password was given.".into()),
        _ => {
            let text = String::from_utf8_lossy(&out.stderr);
            let lines: Vec<&str> = text.lines().filter(|l| !l.trim().is_empty()).collect();
            Err(format!("pacman failed: {}", lines[lines.len().saturating_sub(4)..].join(" / ")))
        }
    }
}

/// Installs what `plan` asked for and records under `set` what was new, also
/// when pacman only got part of the way.
pub fn install(env: &Env, set: &str, plan: &Plan) -> Result<Added, String> {
    let asked: Vec<String> = plan.install.iter().filter(|i| i.asked).map(|i| i.name.clone()).collect();
    if asked.is_empty() {
        return Ok(Added::default());
    }
    let mut state = State::load(env)?;
    let before = installed(env)?;
    let result = elevated(env, "-S", &asked);
    let after = installed(env)?;
    // Only what this plan listed: something else may have been installed by
    // hand meanwhile.
    let new: BTreeSet<String> =
        after.difference(&before).filter(|n| plan.partial || plan.install.iter().any(|i| &i.name == *n)).cloned().collect();
    if !new.is_empty() {
        let entry = state.sets.entry(set.to_string()).or_default();
        entry.asked.extend(asked.iter().filter(|n| new.contains(*n)).cloned());
        entry.packages.extend(new.iter().cloned());
        state.save(env)?;
    }
    result?;
    Ok(Added { asked: asked.into_iter().collect(), packages: new })
}

#[derive(Serialize, Clone, Debug, Default, PartialEq)]
pub struct Removal {
    pub remove: Vec<String>,
    /// Added by this set and staying, with why.
    pub keep: Vec<(String, String)>,
    pub size: u64,
}

fn words(s: Option<&String>) -> Vec<String> {
    s.map(|s| s.split_whitespace().filter(|w| *w != "None").map(str::to_string).collect()).unwrap_or_default()
}

/// What removing a set takes away: what Anvil added for it, less anything
/// another set added too, something else needs, or the user has since made
/// their own.
pub fn plan_removal(env: &Env, set: &str) -> Result<Removal, String> {
    let state = State::load(env)?;
    let Some(added) = state.sets.get(set) else {
        return Ok(Removal::default());
    };
    let have = installed(env)?;
    let mut removal = Removal::default();
    let mut candidates: BTreeSet<String> = added.packages.iter().filter(|p| have.contains(*p) && valid_package(p)).cloned().collect();
    let others: BTreeSet<&String> = state.sets.iter().filter(|(id, _)| *id != set).flat_map(|(_, a)| &a.packages).collect();
    candidates.retain(|p| {
        let shared = others.contains(p);
        if shared {
            removal.keep.push((p.clone(), "another set uses it too".into()));
        }
        !shared
    });
    if candidates.is_empty() {
        return Ok(removal);
    }
    let args: Vec<&str> = ["-Qi", "--"].into_iter().chain(candidates.iter().map(String::as_str)).collect();
    let (ok, out) = pacman(env, &args)?;
    if !ok {
        return Err("pacman could not say what needs these packages".into());
    }
    let mut info: BTreeMap<String, BTreeMap<String, String>> =
        records(&out).into_iter().filter_map(|r| Some((r.get("Name")?.clone(), r))).collect();
    // Keeping one can mean keeping what it needs: go round until settled.
    loop {
        let keep = candidates.iter().find_map(|p| {
            let r = info.get(p)?;
            let needed: Vec<String> =
                words(r.get("Required By")).into_iter().chain(words(r.get("Optional For"))).filter(|n| !candidates.contains(n)).collect();
            if !needed.is_empty() {
                Some((p.clone(), format!("{} needs it", needed.join(", "))))
            } else if !added.asked.contains(p) && r.get("Install Reason").is_some_and(|r| r.starts_with("Explicitly")) {
                Some((p.clone(), "you installed it yourself since".into()))
            } else {
                None
            }
        });
        let Some((name, why)) = keep else { break };
        candidates.remove(&name);
        removal.keep.push((name, why));
    }
    removal.size = candidates.iter().filter_map(|p| info.remove(p)).map(|r| parse_size(r.get("Installed Size").map(String::as_str).unwrap_or(""))).sum();
    removal.remove = candidates.into_iter().collect();
    removal.keep.sort();
    Ok(removal)
}

pub fn remove(env: &Env, set: &str) -> Result<Removal, String> {
    let removal = plan_removal(env, set)?;
    if !removal.remove.is_empty() {
        elevated(env, "-R", &removal.remove)?;
    }
    let mut state = State::load(env)?;
    // What stays because something needs it is no longer Anvil's to take.
    state.sets.remove(set);
    state.save(env)?;
    Ok(removal)
}
