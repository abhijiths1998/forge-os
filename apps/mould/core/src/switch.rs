//! Switching: what would change, doing it, and taking it all back.
//!
//! What was there before each change is written down before anything is
//! touched. Undoing puts a value back only while it is still what the mould
//! set: what the user changed by hand since stays theirs (a list keeps their
//! additions and removals).

use std::collections::BTreeSet;
use std::path::PathBuf;
use std::process::{Command as Process, Stdio};

use forge_ipc::Config;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::model::{Command, Mould, forge_keys, runs};
use crate::{Env, store};

/// One mould with its features folded in.
pub fn merged(env: &Env, id: &str) -> Result<(Mould, Vec<String>), String> {
    let entry = store::get(env, id)?;
    let all = store::features(env, Some(id));
    let mut m = entry.mould;
    let mut notes = Vec::new();
    for fid in m.features.clone() {
        let Some(f) = all.get(&fid) else {
            notes.push(format!("The feature {fid} isn't here; it is left out"));
            continue;
        };
        let add = |to: &mut Vec<String>, from: &[String]| {
            for x in from {
                if !to.contains(x) {
                    to.push(x.clone());
                }
            }
        };
        add(&mut m.packages, &f.packages);
        add(&mut m.anvil, &f.anvil);
        add(&mut m.apps, &f.apps);
        m.focus = f.focus.clone().or(m.focus);
        m.theme.dark = f.theme.dark.or(m.theme.dark);
        m.theme.accent = f.theme.accent.clone().or(m.theme.accent);
        for (section, v) in &f.forge {
            match (m.forge.get_mut(section).and_then(|x| x.as_table_mut()), v.as_table()) {
                (Some(to), Some(from)) => to.extend(from.clone()),
                _ => {
                    m.forge.insert(section.clone(), v.clone());
                }
            }
        }
        m.shortcuts.extend(f.shortcuts.clone());
        m.commands.extend(f.commands.clone());
    }
    Ok((m, notes))
}

/// Something that runs a program, so it needs its own yes.
#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Consent {
    /// What to hand back to allow exactly this.
    pub key: String,
    pub text: String,
    pub why: String,
}

fn consents(m: &Mould) -> Vec<Consent> {
    let commands = m.commands.iter().map(|Command { run, why }| Consent { key: run.clone(), text: run.clone(), why: why.clone() });
    let keys = m.shortcuts.iter().filter(|(_, a)| runs(a)).map(|(k, a)| {
        let text = format!("{k} = {a}");
        Consent { key: text.clone(), text, why: "A key that starts a program".into() }
    });
    commands.chain(keys).collect()
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Change {
    /// "appearance.dark", or "keybinds.Super+F9".
    pub key: String,
    pub from: Option<Value>,
    pub to: Option<Value>,
}

/// Sets or takes out a dotted key, making the sections on the way.
pub fn set(table: &mut toml::Table, key: &str, value: Option<toml::Value>) {
    match key.split_once('.') {
        Some((head, rest)) => {
            let sub = table.entry(head).or_insert_with(|| toml::Value::Table(Default::default()));
            if let Some(t) = sub.as_table_mut() {
                set(t, rest, value);
            }
        }
        None => match value {
            Some(v) => {
                table.insert(key.into(), v);
            }
            None => {
                table.remove(key);
            }
        },
    }
}

fn get(table: &toml::Table, key: &str) -> Option<Value> {
    let mut parts = key.split('.');
    let mut at = table.get(parts.next()?)?;
    for p in parts {
        at = at.as_table()?.get(p)?;
    }
    serde_json::to_value(at).ok()
}

fn to_toml(v: &Value) -> Option<toml::Value> {
    toml::Value::try_from(v).ok()
}

fn table_of(c: &Config) -> Result<toml::Table, String> {
    toml::Table::try_from(c).map_err(|e| e.to_string())
}

/// forge.toml as it reads now; a broken one is refused, never written over.
fn config() -> Result<Config, String> {
    match Config::load() {
        (c, None) => Ok(c),
        (_, Some(e)) => Err(format!("forge.toml doesn't parse, so it was left as it is: {}", e.lines().next().unwrap_or(""))),
    }
}

/// theme.json's `dark` and `accent`, which win over forge.toml while the
/// desktop follows the Forge theme.
fn theme_changes(env: &Env, m: &Mould) -> Result<Vec<Change>, String> {
    let now = read_theme(env)?;
    let mut out = Vec::new();
    let mut want = |key: &str, to: Option<Value>| {
        if let Some(to) = to
            && now.get(key) != Some(&to)
        {
            out.push(Change { key: key.into(), from: now.get(key).cloned(), to: Some(to) });
        }
    };
    let section = |k: &str| m.forge.get("appearance").and_then(|a| a.get(k));
    want("dark", m.theme.dark.or_else(|| section("dark")?.as_bool()).map(Value::from));
    want("accent", m.theme.accent.clone().or_else(|| section("accent")?.as_str().map(str::to_string)).map(Value::from));
    Ok(out)
}

fn read_theme(env: &Env) -> Result<serde_json::Map<String, Value>, String> {
    match std::fs::read_to_string(&env.theme) {
        Ok(t) => match serde_json::from_str::<Value>(&t) {
            Ok(Value::Object(o)) => Ok(o),
            _ => Err("theme.json isn't readable, so it was left as it is".into()),
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Default::default()),
        Err(e) => Err(format!("theme.json: {e}")),
    }
}

/// A list the user edited by hand after the mould set it: what they had
/// before, plus what they added, less what they took out.
fn merge_list(before: &[Value], set: &[Value], now: &[Value]) -> Vec<Value> {
    let mut out: Vec<Value> = before.iter().filter(|x| !set.contains(x) || now.contains(x)).cloned().collect();
    out.extend(now.iter().filter(|x| !set.contains(x) && !before.contains(x)).cloned());
    out
}

/// What undoing one change does, given what is there now.
fn restored(c: &Change, now: &Option<Value>) -> (Option<Value>, Option<String>) {
    if *now == c.to {
        return (c.from.clone(), None);
    }
    if let (Some(Value::Array(b)), Some(Value::Array(s)), Some(Value::Array(n))) = (&c.from, &c.to, now) {
        return (Some(Value::Array(merge_list(b, s, n))), Some(format!("{}: your changes to the list are kept", c.key)));
    }
    (now.clone(), (*now != c.from).then(|| format!("{}: you changed it since, so yours stays", c.key)))
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct Journal {
    pub mould: String,
    pub name: String,
    pub forge: Vec<Change>,
    /// Keys and sections that weren't in forge.toml.
    pub absent: BTreeSet<String>,
    pub made_config: bool,
    pub theme: Vec<Change>,
    pub made_theme: bool,
    /// The profile this mould switched Focus to, and what was on before.
    pub focus: Option<String>,
    pub focus_before: Option<String>,
}

pub fn active(env: &Env) -> Result<Option<Journal>, String> {
    match std::fs::read_to_string(env.state.join("active.json")) {
        Ok(t) => serde_json::from_str(&t).map(Some).map_err(|e| format!("the record for undo is damaged ({}): {e}", env.state.join("active.json").display())),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e.to_string()),
    }
}

fn record(env: &Env, j: &Journal) -> Result<(), String> {
    crate::write_atomic(&env.state.join("active.json"), &serde_json::to_string_pretty(j).map_err(|e| e.to_string())?)
}

#[derive(Serialize, Clone, Debug, Default)]
pub struct Plan {
    pub id: String,
    pub name: String,
    pub imported: bool,
    /// The mould that is undone first.
    pub leaves: Option<String>,
    pub changes: Vec<Change>,
    pub packages: Vec<String>,
    pub missing_packages: Vec<String>,
    pub anvil: Vec<String>,
    pub apps: Vec<String>,
    pub focus: Option<String>,
    pub consents: Vec<Consent>,
    pub notes: Vec<String>,
}

fn installed(env: &Env) -> Option<BTreeSet<String>> {
    let out = Process::new(&env.pacman).env("LC_ALL", "C").arg("-Qq").output().ok().filter(|o| o.status.success())?;
    Some(String::from_utf8_lossy(&out.stdout).lines().map(str::to_string).collect())
}

/// The forge.toml changes a mould makes to `table`.
fn changes(table: &toml::Table, m: &Mould, allowed: Option<&BTreeSet<String>>) -> Vec<Change> {
    let mut want: Vec<(String, toml::Value)> = forge_keys(m);
    // `[theme]` wins over the same key in `[forge.appearance]`.
    let mut seen = BTreeSet::new();
    want = want.into_iter().rev().filter(|(k, _)| seen.insert(k.clone())).collect();
    want.reverse();
    for (combo, action) in &m.shortcuts {
        if !runs(action) || allowed.is_none_or(|a| a.contains(&format!("{combo} = {action}"))) {
            want.push((format!("keybinds.{combo}"), action.clone().into()));
        }
    }
    want.into_iter()
        .filter_map(|(key, v)| {
            let to = serde_json::to_value(&v).ok();
            let from = get(table, &key);
            (from != to).then_some(Change { key, from, to })
        })
        .collect()
}

pub fn plan(env: &Env, id: &str) -> Result<Plan, String> {
    let (m, mut notes) = merged(env, id)?;
    let entry = store::get(env, id)?;
    let mut table = table_of(&config()?)?;
    let journal = active(env)?;
    // As it will be once the current mould is undone.
    if let Some(j) = &journal {
        for c in &j.forge {
            let value = restored(c, &get(&table, &c.key)).0;
            set(&mut table, &c.key, value.as_ref().and_then(to_toml));
        }
    }
    let have = installed(env);
    if have.is_none() && !m.packages.is_empty() {
        notes.push("pacman couldn't be asked what is installed".into());
    }
    if m.focus.is_some() && !env.has_hearthctl() {
        notes.push("Focus isn't available on this computer; the rest still applies".into());
    }
    Ok(Plan {
        id: id.into(),
        name: m.name.clone(),
        imported: entry.imported,
        leaves: journal.map(|j| j.name),
        changes: changes(&table, &m, None),
        missing_packages: have.map(|h| m.packages.iter().filter(|p| !h.contains(*p)).cloned().collect()).unwrap_or_default(),
        packages: m.packages.clone(),
        anvil: m.anvil.clone(),
        apps: m.apps.clone(),
        focus: m.focus.clone(),
        consents: consents(&m),
        notes,
    })
}

#[derive(Serialize, Clone, Debug, Default)]
pub struct Outcome {
    pub done: Vec<String>,
    pub notes: Vec<String>,
    pub failed: Vec<String>,
}

fn hearthctl(env: &Env, args: &[&str]) -> Result<String, String> {
    let out = Process::new(&env.hearthctl).args(args).stdin(Stdio::null()).output().map_err(|e| e.to_string())?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).lines().next().unwrap_or("it failed").to_string())
    }
}

/// The profile `hearthctl focus status` names: "on: Study, until …" or "off".
fn focus_profile(status: &str) -> Option<String> {
    Some(status.trim().strip_prefix("on: ")?.split(", ").next()?.to_string())
}

fn write_theme(env: &Env, map: &serde_json::Map<String, Value>) -> Result<(), String> {
    crate::write_atomic(&env.theme, &serde_json::to_string_pretty(map).map_err(|e| e.to_string())?)
}

/// Which of the keys and their sections forge.toml doesn't have yet.
fn absent_keys(env: &Env, changes: &[Change]) -> BTreeSet<String> {
    let file: toml::Table = std::fs::read_to_string(&env.config).ok().and_then(|t| toml::from_str(&t).ok()).unwrap_or_default();
    let mut out = BTreeSet::new();
    for c in changes {
        let mut path = c.key.as_str();
        loop {
            if get(&file, path).is_none() {
                out.insert(path.to_string());
            }
            let Some((up, _)) = path.rsplit_once('.') else { break };
            path = up;
        }
    }
    out
}

pub struct Allow {
    pub commands: BTreeSet<String>,
    pub open_apps: bool,
}

pub fn apply(env: &Env, id: &str, allow: &Allow) -> Result<Outcome, String> {
    let (m, notes) = merged(env, id)?;
    m.check()?;
    // Everything that can refuse does so before anything changes.
    config()?;
    theme_changes(env, &m)?;
    let mut out = Outcome { notes, ..Default::default() };
    if active(env)?.is_some() {
        let undone = undo(env)?;
        out.notes.extend(undone.notes);
    }
    let cfg = config()?;
    let mut table = table_of(&cfg)?;
    let forge = changes(&table, &m, Some(&allow.commands));
    let theme = if cfg.appearance.follow_forge_theme { theme_changes(env, &m)? } else { Vec::new() };
    let mut journal = Journal {
        mould: id.into(),
        name: m.name.clone(),
        absent: absent_keys(env, &forge),
        made_config: !forge.is_empty() && !env.config.exists(),
        made_theme: !theme.is_empty() && !env.theme.exists(),
        forge,
        theme,
        focus: None,
        focus_before: None,
    };
    record(env, &journal)?;

    if !journal.forge.is_empty() {
        if journal.made_config {
            crate::write_atomic(&env.config, "# Made by Mould; yours to edit.\n")?;
        }
        config()?;
        for c in &journal.forge {
            set(&mut table, &c.key, c.to.as_ref().and_then(to_toml));
        }
        let new: Config = table.try_into().map_err(|e: toml::de::Error| e.to_string())?;
        new.save().map_err(|e| format!("forge.toml could not be written: {e}"))?;
        // What the file says now (old app ids are read as new ones).
        let now = table_of(&config()?)?;
        for c in &mut journal.forge {
            c.to = get(&now, &c.key);
        }
        record(env, &journal)?;
        out.done.push(format!("Changed {} desktop settings", journal.forge.len()));
    }
    if !journal.theme.is_empty() {
        let mut map = read_theme(env)?;
        if journal.made_theme {
            map.insert("id".into(), "custom".into());
            map.insert("name".into(), "Custom".into());
        }
        for c in &journal.theme {
            map.extend(c.to.clone().map(|v| (c.key.clone(), v)));
        }
        match write_theme(env, &map) {
            Ok(()) => out.done.push("Changed the theme".into()),
            Err(e) => out.failed.push(format!("Theme: {e}")),
        }
    }
    if let Some(profile) = &m.focus {
        let before = hearthctl(env, &["focus", "status"]).map(|s| focus_profile(&s));
        match before.and_then(|b| hearthctl(env, &["focus", "on", profile]).map(|_| b)) {
            Ok(before) => {
                // The daemon's own spelling of the name.
                journal.focus = hearthctl(env, &["focus", "status"]).ok().and_then(|s| focus_profile(&s)).or_else(|| Some(profile.clone()));
                journal.focus_before = before;
                record(env, &journal)?;
                out.done.push(format!("Focus on ({profile})"));
            }
            Err(e) => out.notes.push(format!("Focus wasn't switched: {e}")),
        }
    }
    for c in m.commands.iter().filter(|c| allow.commands.contains(&c.run)) {
        match Process::new("/bin/sh").args(["-c", &c.run]).current_dir(&env.home).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn() {
            Ok(mut child) => {
                // A command that stays running is left to it.
                let start = std::time::Instant::now();
                let status = loop {
                    match child.try_wait() {
                        Ok(None) if start.elapsed().as_secs() < 10 => std::thread::sleep(std::time::Duration::from_millis(20)),
                        other => break other.ok().flatten(),
                    }
                };
                match status {
                    Some(s) if !s.success() => out.failed.push(format!("Command failed: {}", c.run)),
                    _ => out.done.push(format!("Ran: {}", c.run)),
                }
            }
            Err(e) => out.failed.push(format!("{}: {e}", c.run)),
        }
    }
    let skipped = consents(&m).iter().filter(|c| !allow.commands.contains(&c.key)).count();
    if skipped > 0 {
        out.notes.push(format!("{skipped} command(s) were not allowed and did not run"));
    }
    if allow.open_apps {
        for app in &m.apps {
            // No pipes: the app it starts would hold them open for as long as
            // it runs.
            match Process::new(&env.launch).arg(app).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).status() {
                Ok(s) if s.success() => out.done.push(format!("Opened {app}")),
                _ => out.failed.push(format!("{app} could not be opened")),
            }
        }
    }
    Ok(out)
}

/// Takes keys Mould added back out of the file, where that changes nothing
/// about what the file means.
fn tidy(env: &Env, j: &Journal) -> Result<(), String> {
    let Ok(mut text) = std::fs::read_to_string(&env.config) else { return Ok(()) };
    let meaning = |t: &str| Config::parse(t).and_then(|c| table_of(&c)).ok();
    let Some(want) = meaning(&text) else { return Ok(()) };
    // Deepest first, so that a section can go once it is empty.
    let mut paths: Vec<&String> = j.absent.iter().collect();
    paths.sort_by_key(|p| std::cmp::Reverse(p.matches('.').count()));
    for path in paths {
        let Ok(mut doc) = text.parse::<toml_edit::DocumentMut>() else { return Ok(()) };
        let mut parts: Vec<&str> = path.split('.').collect();
        let Some(last) = parts.pop() else { continue };
        let mut at: Option<&mut dyn toml_edit::TableLike> = Some(doc.as_table_mut());
        for p in parts {
            at = at.and_then(|t| t.get_mut(p)).and_then(|i| i.as_table_like_mut());
        }
        let Some(table) = at else { continue };
        let whole = path == "keybinds";
        match table.get(last) {
            Some(i) if whole || !i.as_table_like().is_some_and(|t| !t.is_empty()) => {
                table.remove(last);
            }
            _ => continue,
        }
        let next = doc.to_string();
        if meaning(&next).as_ref() == Some(&want) {
            text = next;
        }
    }
    let only_comments = text.lines().all(|l| l.trim().is_empty() || l.trim_start().starts_with('#'));
    if j.made_config && only_comments {
        return std::fs::remove_file(&env.config).map_err(|e| e.to_string());
    }
    // Through a link to where the file really is.
    let real: PathBuf = std::fs::canonicalize(&env.config).map_err(|e| e.to_string())?;
    if std::fs::read_to_string(&real).ok().as_deref() != Some(text.as_str()) {
        let mode = std::fs::metadata(&real).map_err(|e| e.to_string())?.permissions();
        crate::write_atomic(&real, &text)?;
        std::fs::set_permissions(&real, mode).map_err(|e| e.to_string())?;
    }
    Ok(())
}

pub fn undo(env: &Env) -> Result<Outcome, String> {
    let Some(j) = active(env)? else { return Err("No mould is on".into()) };
    let mut out = Outcome::default();
    if !j.forge.is_empty() && env.config.exists() {
        let mut table = table_of(&config()?)?;
        for c in &j.forge {
            let (value, note) = restored(c, &get(&table, &c.key));
            out.notes.extend(note);
            set(&mut table, &c.key, value.as_ref().and_then(to_toml));
        }
        let new: Config = table.try_into().map_err(|e: toml::de::Error| e.to_string())?;
        new.save().map_err(|e| format!("forge.toml could not be written: {e}"))?;
        tidy(env, &j)?;
        out.done.push("Desktop settings are back".into());
    }
    if !j.theme.is_empty() && env.theme.exists() {
        let mut map = read_theme(env)?;
        for c in &j.theme {
            let (value, note) = restored(c, &map.get(&c.key).cloned());
            out.notes.extend(note);
            match value {
                Some(v) => map.insert(c.key.clone(), v),
                None => map.remove(&c.key),
            };
        }
        if j.made_theme && map.keys().all(|k| k == "id" || k == "name") {
            std::fs::remove_file(&env.theme).map_err(|e| e.to_string())?;
        } else {
            write_theme(env, &map)?;
        }
        out.done.push("The theme is back".into());
    }
    if let Some(ours) = &j.focus {
        // Only while it is still as the mould left it.
        match hearthctl(env, &["focus", "status"]).map(|s| focus_profile(&s)) {
            Ok(Some(now)) if now.eq_ignore_ascii_case(ours) => {
                let back = match &j.focus_before {
                    Some(p) => hearthctl(env, &["focus", "on", p]),
                    None => hearthctl(env, &["focus", "off"]),
                };
                match back {
                    Ok(_) => out.done.push("Focus is back".into()),
                    Err(e) => out.notes.push(format!("Focus wasn't switched back: {e}")),
                }
            }
            Ok(_) => out.notes.push("Focus: you changed it since, so yours stays".into()),
            Err(e) => out.notes.push(format!("Focus wasn't switched back: {e}")),
        }
    }
    std::fs::remove_file(env.state.join("active.json")).map_err(|e| e.to_string())?;
    Ok(out)
}
