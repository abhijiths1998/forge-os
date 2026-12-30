//! The security check (docs/UPDATES.md, "Security fixes"): what is installed,
//! against Arch's public list of security problems.
//!
//! The list is fetched as a plain file, nothing about this computer is sent, and
//! nothing in it is trusted: it is read strictly, only names that look like
//! names are kept, and all it can lead to is a notice that opens Updates. A
//! problem is said only when an update that can be installed here fixes it.

use super::{Client, WEEK, now, read_json, write_json};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet, HashMap};

/// The list is under 1 MB today.
const MAX: u64 = 16 << 20;
/// How old the list may be before it is fetched again: a day, so that a
/// critical problem is heard of soon. The ordinary notice stays weekly.
const AGAIN: u64 = 20 * 3600;

#[derive(Deserialize, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
enum Severity {
    Unknown,
    Low,
    Medium,
    High,
    Critical,
}

#[derive(Deserialize, PartialEq)]
enum Status {
    Unknown,
    Vulnerable,
    Testing,
    Fixed,
    #[serde(rename = "Not affected")]
    NotAffected,
}

#[derive(Deserialize)]
struct Entry {
    packages: Vec<String>,
    status: Status,
    severity: Severity,
    #[serde(rename = "type")]
    kind: String,
    fixed: Option<String>,
    issues: Vec<String>,
}

/// One program that an update here would make safer.
#[derive(Serialize, Deserialize, Default, Clone, Debug, PartialEq)]
#[serde(default)]
pub struct Item {
    pub package: String,
    /// "critical", "high", "medium", "low" or "unknown".
    pub severity: String,
    pub installed: String,
    pub fixed: String,
    /// What could happen, in words of our own.
    pub what: String,
    pub cves: Vec<String>,
}

#[derive(Serialize, Deserialize, Default, Debug)]
#[serde(default)]
pub struct Security {
    /// When the list was last fetched.
    pub checked: u64,
    pub items: Vec<Item>,
    /// When the last security notice was shown.
    pub told: u64,
    /// "package fixed" of the critical ones that were said.
    pub told_urgent: BTreeSet<String>,
}

fn good(text: &str, most: usize, more: &str) -> bool {
    !text.is_empty()
        && text.len() <= most
        && !text.starts_with('-')
        && text.chars().all(|c| c.is_ascii_alphanumeric() || more.contains(c))
}

fn parse(data: &[u8]) -> Result<Vec<Entry>, String> {
    let bad = |why: &str| format!("Arch's security list could not be read: {why}");
    let list: Vec<Entry> = serde_json::from_slice(data).map_err(|e| bad(&e.to_string()))?;
    let fits = |e: &Entry| {
        e.packages.len() <= 64
            && e.packages.iter().all(|p| good(p, 128, "@._+-"))
            && e.fixed.as_ref().is_none_or(|v| good(v, 128, "._+:~-"))
            && e.issues.len() <= 2000
    };
    if list.len() > 50_000 || !list.iter().all(fits) {
        return Err(bad("it is not what such a list looks like"));
    }
    Ok(list)
}

fn words(kind: &str) -> &'static str {
    match kind {
        "arbitrary code execution" | "arbitrary command execution" => "An attacker could run programs on this computer.",
        "privilege escalation" => "A program could get more rights than it should.",
        "sandbox escape" => "A web page or app could break out of its sandbox.",
        "information disclosure" | "private key recovery" => "Private information could be read.",
        "authentication bypass" | "access restriction bypass" | "certificate verification bypass" | "signature forgery" => {
            "Someone could get past a check that should stop them."
        }
        "denial of service" => "Something could make it crash or hang.",
        _ => "It fixes a security problem.",
    }
}

/// Whether the person is not to be interrupted: a game, Focus or Do Not Disturb.
fn quiet() -> bool {
    use std::path::PathBuf;
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let state = std::env::var_os("XDG_STATE_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".local/state")).join("forge");
    let json = |name: &str| -> serde_json::Value { read_json(&state.join(name)) };
    let game = std::env::var_os("XDG_RUNTIME_DIR")
        .is_some_and(|d| PathBuf::from(d).join("forge/thermal-held-by-game").exists());
    game || json("dnd.json")["enabled"] == true || !json("focus.json")["session"].is_null()
}

impl Client {
    fn security_file(&self) -> std::path::PathBuf {
        self.state.join("security.json")
    }

    fn security(&self) -> Security {
        read_json(&self.security_file())
    }

    /// Fetches the list if it is due and works out what it means here. Offline,
    /// a metered line or no list yet: nothing happens.
    pub fn security_refresh(&self) -> Result<(), String> {
        let mut known = self.security();
        let Ok(url) = std::fs::read_to_string(self.sys.path("usr/share/rekindle/advisories")) else { return Ok(()) };
        // Written by the last look for updates.
        let config = self.cache.join("pacman.conf");
        if !config.exists() {
            return Ok(());
        }
        let at = self.cache.join("advisories.json");
        let fresh = at.exists() && now().saturating_sub(known.checked) < AGAIN;
        if !fresh {
            if self.metered() {
                return Ok(());
            }
            let part = self.cache.join("advisories.part");
            let _ = std::fs::remove_file(&part);
            if self.fetch(url.trim(), &part, MAX).is_err() {
                return Ok(());
            }
            if std::fs::metadata(&part).map_or(true, |m| m.len() > MAX) {
                return Err("Arch's security list is larger than any such list should be.".into());
            }
            std::fs::rename(&part, &at).map_err(|e| e.to_string())?;
            known.checked = now();
        }
        let list = parse(&std::fs::read(&at).map_err(|e| e.to_string())?)?;
        known.items = self.matter(&config, list)?;
        write_json(&self.security_file(), &known)
    }

    /// The problems of installed packages that an update from here fixes.
    fn matter(&self, config: &std::path::Path, list: Vec<Entry>) -> Result<Vec<Item>, String> {
        let installed: HashMap<String, String> = self
            .pacman(config, &["-Q"])?
            .lines()
            .filter_map(|l| l.split_once(' '))
            .map(|(n, v)| (n.into(), v.into()))
            .collect();
        // "repo name version [installed]"; the first repository wins, as it does
        // for pacman.
        let mut offered: HashMap<String, String> = HashMap::new();
        for line in self.pacman(config, &["-Sl"])?.lines() {
            let mut w = line.split(' ').skip(1);
            if let (Some(n), Some(v)) = (w.next(), w.next()) {
                offered.entry(n.into()).or_insert_with(|| v.into());
            }
        }
        let mine = self.mine();
        // What is kept back, or waits, cannot be installed: nothing to do now.
        if !mine.waiting.is_empty() || !mine.system_waits.is_empty() {
            return Ok(vec![]);
        }
        let mut compared: HashMap<(String, String), i8> = HashMap::new();
        let mut compare = |a: &str, b: &str| -> Result<i8, String> {
            if let Some(c) = compared.get(&(a.into(), b.into())) {
                return Ok(*c);
            }
            let c = self.sys.run("vercmp", &[a, b])?.trim().parse::<i8>().map_err(|e| e.to_string())?;
            compared.insert((a.into(), b.into()), c);
            Ok(c)
        };
        let mut found: BTreeMap<String, (Severity, Item)> = BTreeMap::new();
        for e in list {
            let Some(fixed) = e.fixed.as_ref().filter(|_| e.status != Status::NotAffected) else { continue };
            for name in &e.packages {
                let (Some(have), Some(next)) = (installed.get(name), offered.get(name)) else { continue };
                if mine.held.contains(name) || compare(have, fixed)? >= 0 || compare(next, fixed)? < 0 {
                    continue;
                }
                let (worst, item) = found.entry(name.clone()).or_insert_with(|| {
                    (Severity::Unknown, Item { package: name.clone(), installed: have.clone(), fixed: fixed.clone(), ..Item::default() })
                });
                if item.what.is_empty() || e.severity > *worst {
                    *worst = e.severity;
                    item.what = words(&e.kind).into();
                }
                if compare(fixed, &item.fixed)? > 0 {
                    item.fixed = fixed.clone();
                }
                item.cves.extend(e.issues.iter().filter(|i| good(i, 40, "-")).cloned());
            }
        }
        let mut items: Vec<(Severity, Item)> = found.into_values().collect();
        items.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.package.cmp(&b.1.package)));
        Ok(items
            .into_iter()
            .map(|(s, mut i)| {
                i.severity = format!("{s:?}").to_lowercase();
                i.cves.sort();
                i.cves.dedup();
                i.cves.truncate(8);
                i
            })
            .collect())
    }

    /// From the timer: looks, and says what is due. A critical problem at once,
    /// once; otherwise one notice a week. In a game or Focus nothing is done,
    /// and what was due is said afterwards.
    pub(super) fn security_watch(&self) -> Result<(), String> {
        if !self.settings().security || quiet() {
            return Ok(());
        }
        self.security_refresh()?;
        let mut known = self.security();
        let critical: Vec<&Item> = known.items.iter().filter(|i| i.severity == "critical").collect();
        let mark = |i: &&Item| format!("{} {}", i.package, i.fixed);
        let news = critical.iter().any(|i| !known.told_urgent.contains(&mark(i)));
        let count = known.items.len();
        if !news && (count == 0 || now().saturating_sub(known.told) < WEEK) {
            return Ok(());
        }
        let (head, text) = if news {
            let what = match critical.as_slice() {
                [one] => format!("An update fixes a critical problem in {}.", one.package),
                more => format!("An update fixes critical problems in {} programs.", more.len()),
            };
            ("An urgent security fix is waiting".to_string(), what)
        } else {
            let what = match known.items.as_slice() {
                [one] => format!("The next update makes {} safer.", one.package),
                _ => format!("The next update fixes security problems in {count} programs."),
            };
            ("Security fixes are waiting".to_string(), what)
        };
        let said: Vec<String> = critical.iter().map(mark).collect();
        known.told = now();
        known.told_urgent.extend(said);
        write_json(&self.security_file(), &known)?;
        // One notice, not this and "an update is here" beside it.
        let mut mine = self.mine();
        mine.told = now();
        self.save(&mine)?;
        self.notify("updates", &head, &text)
    }

    /// For the page. What was updated since the last look is left out.
    pub(super) fn security_said(&self) -> serde_json::Value {
        let on = self.settings().security;
        let known = self.security();
        let mut items = if on { known.items } else { vec![] };
        if !items.is_empty()
            && let Ok(here) = self.pacman(&self.cache.join("pacman.conf"), &["-Q"])
        {
            items.retain(|i| here.lines().any(|l| l == format!("{} {}", i.package, i.installed)));
        }
        serde_json::json!({ "on": on, "checked": known.checked, "items": items })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ONE: &str = r#"[{"name":"AVG-1","packages":["vim"],"status":"Fixed","severity":"High","type":"denial of service",
        "affected":"1-1","fixed":"2-1","ticket":null,"issues":["CVE-2026-1"],"advisories":[]}]"#;

    #[test]
    fn the_list_is_read_strictly() {
        assert_eq!(parse(ONE.as_bytes()).unwrap().len(), 1);
        for (from, to) in [
            ("\"vim\"", "\"-Rdd\""),
            ("\"vim\"", "\"vim; reboot\""),
            ("\"2-1\"", "\"2 1\""),
            ("\"2-1\"", "7"),
            ("\"High\"", "\"Dire\""),
            ("\"Fixed\"", "\"Maybe\""),
            ("\"packages\":[\"vim\"],", ""),
            ("[{", "{\"a\":[{"),
        ] {
            assert!(parse(ONE.replace(from, to).as_bytes()).is_err(), "{to}");
        }
        assert!(parse(b"<html>").is_err());
        // Something Arch adds later is not a reason to stop.
        assert!(parse(ONE.replace("\"name\"", "\"new\":1,\"name\"").as_bytes()).is_ok());
    }
}
