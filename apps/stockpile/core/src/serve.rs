//! JSON lines: {"id":1,"cmd":"scan",…} in; {"id":1,"ok":…} or {"id":1,"err":…}
//! out, with {"id":1,"progress":…} on the way. Long jobs run on a thread of
//! their own, one at a time; pause, resume and cancel reach them.
use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};


use serde_json::{Value, json};

use crate::backup::{self, Control};
use crate::check;
use crate::delete::{self, Around};
use crate::env::Env;
use crate::fsx;
use crate::git;
use crate::junk;
use crate::record::{self, Removed};
use crate::restore;
use crate::scan::{self, Scan};
use crate::steam;
use crate::trash::{self, Trashed};

#[derive(Default)]
struct State {
    scan: Scan,
    keep: Vec<PathBuf>,
    undo: Vec<Vec<Trashed>>,
}

fn send(v: Value) {
    let out = std::io::stdout();
    let mut out = out.lock();
    if writeln!(out, "{v}").and_then(|()| out.flush()).is_err() {
        // The window is gone.
        std::process::exit(0);
    }
}

fn text(v: &Value, k: &str) -> String {
    v.get(k).and_then(Value::as_str).unwrap_or_default().to_owned()
}

fn list(v: &Value, k: &str) -> Vec<String> {
    v.get(k)
        .and_then(Value::as_array)
        .map(|a| a.iter().filter_map(|x| x.as_str().map(str::to_owned)).collect())
        .unwrap_or_default()
}

fn flag(v: &Value, k: &str) -> bool {
    v.get(k).and_then(Value::as_bool).unwrap_or(false)
}

fn path(v: &Value, k: &str) -> Result<PathBuf, String> {
    let s = text(v, k);
    if s.is_empty() { Err(format!("{k} is missing")) } else { Ok(fsx::unkey(&s)) }
}

fn to_value<T: serde::Serialize>(t: T) -> Result<Value, String> {
    serde_json::to_value(t).map_err(|e| e.to_string())
}

fn around(s: &State, going: Vec<PathBuf>) -> Around {
    Around { repos: s.scan.repos.iter().map(|r| fsx::unkey(&r.path)).collect(), going, keep: s.keep.clone() }
}

fn settings_path(env: &Env) -> PathBuf {
    env.state_dir().join("settings.json")
}

/// The saved settings, which hold where the backups are. A file that cannot be
/// read or understood is moved aside, never written over; the text says so.
fn load_settings(env: &Env) -> (Option<Value>, Option<String>) {
    let path = settings_path(env);
    if settings_readable(&path) {
        return (std::fs::read(&path).ok().and_then(|d| serde_json::from_slice(&d).ok()), None);
    }
    let aside = (1..).map(|n| path.with_extension(format!("damaged-{n}"))).find(|p| p.symlink_metadata().is_err());
    let note = match aside.filter(|a| std::fs::rename(&path, a).is_ok()) {
        Some(a) => format!(
            "Your settings could not be read, so Stockpile starts afresh. They are kept in {}: it says where your backups are.",
            a.display()
        ),
        None => format!("Your settings in {} could not be read and are left as they are.", path.display()),
    };
    (None, Some(note))
}

/// Missing, or a file we understand.
fn settings_readable(path: &Path) -> bool {
    match std::fs::read(path) {
        Ok(d) => serde_json::from_slice::<Value>(&d).is_ok_and(|v| v.is_object()),
        Err(e) => e.kind() == std::io::ErrorKind::NotFound,
    }
}

/// "~/x" and relative paths are the user's home.
fn expand(env: &Env, p: &str) -> PathBuf {
    match p.strip_prefix('~') {
        Some(rest) => env.home.join(rest.trim_start_matches('/')),
        None if Path::new(p).is_absolute() => PathBuf::from(p),
        None => env.home.join(p),
    }
}

fn check_places(env: &Env, v: &Value) -> Result<Value, String> {
    let sources: Vec<PathBuf> = list(v, "sources").iter().map(|s| expand(env, s)).collect();
    let dest = text(v, "dest");
    let mut out = json!({ "sources": sources.iter().map(|p| fsx::key(p)).collect::<Vec<_>>() });
    for s in &sources {
        if !s.is_dir() {
            return Err(format!("{} is not a folder", s.display()));
        }
    }
    if !dest.is_empty() {
        let dest = expand(env, &dest);
        let set = backup::set_dir(&dest, &text(v, "name"))?;
        if !sources.is_empty() {
            backup::check_places(&sources, &dest, &set)?;
        }
        let mount = fsx::mount_of(&env.proc_root, &dest);
        let found: Vec<Value> = steam::find_shallow(&dest, 3)
            .iter()
            .map(|p| {
                let lib = steam::read(p);
                json!({ "path": lib.path, "size": lib.size, "games": lib.games.len(), "install": lib.install })
            })
            .collect();
        out["dest"] = json!(fsx::key(&dest));
        out["free"] = json!(fsx::free_space(&dest));
        out["fstype"] = json!(mount.fstype);
        out["dest_steam"] = json!(found);
    }
    Ok(out)
}

/// Moves a Steam library's games on the backup drive to that drive's trash.
fn trash_dest_steam(env: &Env, state: &mut State, v: &Value) -> Result<Value, String> {
    let dest = path(v, "dest")?;
    let lib = path(v, "path")?;
    if !steam::find_shallow(&dest, 3).contains(&lib) {
        return Err("that is not a Steam library on the backup drive".into());
    }
    for s in list(v, "sources") {
        let s = fsx::unkey(&s);
        if fsx::really_within(&lib, &s) || fsx::really_within(&s, &lib) {
            return Err("it is part of what is being backed up".into());
        }
    }
    let games = ["steamapps", "SteamApps"].iter().map(|n| lib.join(n).join("common")).find(|p| p.is_dir());
    let t = trash::put(env, &games.ok_or("it has no games folder")?)?;
    state.undo.push(vec![t]);
    Ok(json!({ "undo": state.undo.len() - 1 }))
}

fn remove_junk(env: &Env, state: &mut State, v: &Value) -> Result<Value, String> {
    let (mut removed, mut failed, mut done) = (Vec::new(), Vec::new(), Vec::new());
    for p in list(v, "paths") {
        // Only what the scan found, and only if it still is what it was.
        let Some(j) = state.scan.junk.iter().find(|j| j.path == p) else {
            failed.push(format!("{p}: not found by the scan"));
            continue;
        };
        let dir = fsx::unkey(&j.path);
        let repo = dir.ancestors().skip(1).find(|a| git::detect(a).is_some()).map(Path::to_path_buf);
        let why = match junk::classify(&dir) {
            None => Some("it no longer looks like something that can be made again".to_owned()),
            Some(_) if std::fs::symlink_metadata(&dir).is_ok_and(|m| m.is_symlink()) => Some("it is a link now".into()),
            Some(_) => junk::refuses(env, &dir, repo.as_deref()).or_else(|| junk::processes_using(env, &dir)),
        };
        match why.map_or_else(|| trash::put(env, &dir), Err) {
            Ok(t) => {
                done.push(t);
                removed.push(p);
            }
            Err(why) => failed.push(format!("{}: {why}", dir.display())),
        }
    }
    state.scan.junk.retain(|j| !removed.contains(&j.path));
    state.undo.push(done);
    Ok(json!({ "removed": removed, "failed": failed, "undo": state.undo.len() - 1 }))
}

fn undo(state: &mut State, v: &Value) -> Result<Value, String> {
    let n = v.get("undo").and_then(Value::as_u64).ok_or("nothing to undo")? as usize;
    let items = state.undo.get_mut(n).ok_or("nothing to undo")?;
    let mut failed = Vec::new();
    let mut back = 0;
    items.retain(|t| match trash::restore(t) {
        Ok(()) => {
            back += 1;
            false
        }
        Err(e) => {
            failed.push(e);
            true
        }
    });
    Ok(json!({ "restored": back, "failed": failed }))
}

/// Where drives and shares are mounted, from the table of mounts.
fn mounts(env: &Env) -> Vec<PathBuf> {
    // STOCKPILE_MOUNTS: another table to offer from (the screenshot runs, so
    // that nobody's real drives are shown).
    let table = std::env::var_os("STOCKPILE_MOUNTS").map(PathBuf::from).unwrap_or_else(|| env.proc_root.join("mounts"));
    let table = std::fs::read_to_string(table).unwrap_or_default();
    let mut out: Vec<PathBuf> = Vec::new();
    for line in table.lines() {
        let Some(at) = line.split(' ').nth(1) else { continue };
        // The table writes a space as \040, and so on.
        let at = at.replace("\\040", " ").replace("\\011", "\t").replace("\\012", "\n").replace("\\134", "\\");
        let dir = PathBuf::from(&at);
        if fsx::removable(&dir) && !out.contains(&dir) {
            out.push(dir);
        }
    }
    out
}

/// Drives and mounted shares that could take a backup.
fn drives(env: &Env) -> Vec<Value> {
    mounts(env)
        .into_iter()
        .map(|dir| {
            let name = dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| fsx::lossy(&dir));
            let at = dir.clone();
            let free = fsx::within_time(std::time::Duration::from_secs(3), move || fsx::free_space(&at)).flatten();
            json!({ "path": fsx::key(&dir), "name": name, "free": free })
        })
        .collect()
}

/// The usual folders of a home that are there, to offer as things to back up.
fn folders(env: &Env) -> Vec<String> {
    ["Projects", "Documents", "Pictures", "Videos", "Music", "Downloads"]
        .iter()
        .map(|n| env.home.join(n))
        .filter(|p| p.is_dir())
        .map(|p| fsx::key(&p))
        .collect()
}

fn map_of(v: &Value) -> HashMap<String, String> {
    v.get("map").and_then(|m| serde_json::from_value(m.clone()).ok()).unwrap_or_default()
}

/// The repositories about to be removed, as the scan saw them.
fn removing(state: &State, v: &Value) -> Vec<Removed> {
    let going = list(v, "removing");
    state
        .scan
        .repos
        .iter()
        .filter(|r| going.contains(&r.path))
        .filter_map(|r| {
            let dir = fsx::unkey(&r.path);
            let url = r.remote.as_ref()?;
            // A remote given relative to the repository is kept as a full path.
            let relative = !url.contains(':') && !Path::new(url).is_absolute();
            let remote = if relative { fsx::key(&fsx::resolve(&dir.join(url))) } else { record::without_secrets(url) };
            let branch = if r.branch == "detached" { String::new() } else { r.branch.clone() };
            Some(Removed { path: r.path.clone(), remote, branch })
        })
        .collect()
}

/// Everything but the long jobs.
fn quick(env: &Env, state: &mut State, cmd: &str, v: &Value) -> Result<Value, String> {
    match cmd {
        "hello" => {
            let (settings, note) = load_settings(env);
            Ok(json!({
            "home": fsx::key(&env.home),
            "folders": folders(env),
            "settings": settings,
            "settings_note": note,
        }))
        }
        "save_settings" => {
            std::fs::create_dir_all(env.state_dir()).map_err(|e| e.to_string())?;
            if !settings_readable(&settings_path(env)) {
                return Err("the settings on disk cannot be read, so they are not written over".into());
            }
            fsx::write_atomic(&settings_path(env), v["settings"].to_string().as_bytes()).map_err(|e| e.to_string())?;
            Ok(Value::Null)
        }
        "drives" => Ok(json!(drives(env))),
        "places" => check_places(env, v),
        "children" => to_value(scan::children(&state.scan, &path(v, "path")?)),
        "commit_preview" => to_value(git::commit_preview(env, &path(v, "repo")?)?),
        "commit" => {
            let repo = path(v, "repo")?;
            let id = git::commit(env, &repo, &list(v, "files"), &text(v, "message"), flag(v, "trusted"))?;
            Ok(json!({ "commit": id, "info": refresh(env, state, &repo) }))
        }
        "push_preview" => to_value(git::push_preview(env, &path(v, "repo")?)?),
        "push" => {
            let repo = path(v, "repo")?;
            let p = git::push(env, &repo, flag(v, "trusted"), &list(v, "branches"), &list(v, "tags"))?;
            Ok(json!({ "pushed": p, "info": refresh(env, state, &repo) }))
        }
        "delete_check" => {
            let repo = path(v, "repo")?;
            let going = list(v, "going").iter().map(|s| fsx::unkey(s)).collect();
            to_value(delete::check(env, &repo, &around(state, going)))
        }
        "delete" => {
            let repo = path(v, "repo")?;
            let going = list(v, "going").iter().map(|s| fsx::unkey(s)).collect();
            let d = delete::delete(env, &repo, &text(v, "token"), flag(v, "permanent"), &around(state, going))?;
            state.scan.repos.retain(|r| fsx::unkey(&r.path) != repo);
            let undo = d.trashed.map(|t| {
                state.undo.push(vec![t]);
                state.undo.len() - 1
            });
            Ok(json!({ "undo": undo }))
        }
        "junk_remove" => remove_junk(env, state, v),
        "undo" => undo(state, v),
        "dest_steam_trash" => trash_dest_steam(env, state, v),
        "plan" => to_value(backup::plan(&serde_json::from_value(v.clone()).map_err(|e| e.to_string())?)?),
        "sets" => Ok(json!(restore::sets(&expand(env, &text(v, "dest")), true))),
        "removed" => to_value(restore::removed(env, &path(v, "set")?, &text(v, "version"), &map_of(v))?),
        "browse" => to_value(restore::browse(&path(v, "set")?, &text(v, "version"), &text(v, "under"))?),
        "find" => to_value(restore::find(&path(v, "set")?, &text(v, "version"), &text(v, "text"))?),
        _ => Err(format!("unknown command {cmd}")),
    }
}

fn refresh(env: &Env, state: &mut State, repo: &Path) -> Option<git::Info> {
    let at = state.scan.repos.iter().position(|r| fsx::unkey(&r.path) == repo)?;
    let info = git::inspect(env, git::detect(repo)?, state.scan.repos[at].size);
    state.scan.repos[at] = info.clone();
    Some(info)
}

fn long(env: &Env, state: &Mutex<State>, control: &Arc<Control>, id: &Value, cmd: &str, v: &Value) -> Result<Value, String> {
    let progress = |p: Value| send(json!({ "id": id, "progress": p }));
    match cmd {
        "scan" => {
            let sources: Vec<PathBuf> = list(v, "sources").iter().map(|s| expand(env, s)).collect();
            let dest = text(v, "dest");
            let keep: Vec<PathBuf> = if dest.is_empty() { vec![] } else { vec![expand(env, &dest)] };
            let skip: Vec<PathBuf> = keep.iter().map(|d| d.join("Stockpile")).collect();
            let days = v.get("days").and_then(Value::as_i64).unwrap_or(30);
            let mut last = std::time::Instant::now();
            let found = scan::scan(env, &sources, days, &skip, &control.cancel, &mut |seen, at| {
                if last.elapsed().as_millis() > 100 {
                    last = std::time::Instant::now();
                    progress(json!({ "seen": seen, "current": at.to_string_lossy() }));
                }
            })?;
            let out = to_value(&found)?;
            let mut s = state.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
            s.scan = found;
            s.keep = keep;
            Ok(out)
        }
        "backup" => {
            let mut o: backup::Options = serde_json::from_value(v.clone()).map_err(|e| e.to_string())?;
            // Only what the scan itself saw is recorded.
            o.removed = removing(&state.lock().unwrap_or_else(std::sync::PoisonError::into_inner), v);
            backup::be_gentle();
            to_value(backup::run(env, &o, control.clone(), &mut |p| progress(json!(p)))?)
        }
        "restore" => {
            let q = serde_json::from_value(v.clone()).map_err(|e| e.to_string())?;
            backup::be_gentle();
            to_value(restore::restore(env, &q, control.clone(), &mut |p| progress(json!(p)))?)
        }
        "restore_plan" => {
            let q = serde_json::from_value(v.clone()).map_err(|e| e.to_string())?;
            to_value(restore::preview(env, &q, control.clone())?)
        }
        "clone" => {
            let to = restore::clone_back(env, &path(v, "set")?, &text(v, "version"), &text(v, "path"), &map_of(v))?;
            Ok(json!({ "to": to }))
        }
        "check" => {
            backup::be_gentle();
            to_value(check::check(&path(v, "set")?, flag(v, "repair"), control.clone(), &mut |p| progress(json!(p)))?)
        }
        _ => Err("unknown job".into()),
    }
}

pub fn run(env: Env) {
    let env = Arc::new(env);
    let state = Arc::new(Mutex::new(State::default()));
    let mut job: Option<std::thread::JoinHandle<()>> = None;
    let mut control = Arc::new(Control::default());
    // Cleared before a job answers, so that the next command is not refused.
    let running = Arc::new(AtomicBool::new(false));
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        let Ok(v) = serde_json::from_str::<Value>(&line) else { continue };
        let (id, cmd) = (v["id"].clone(), text(&v, "cmd"));
        let answer = |r: Result<Value, String>| match r {
            Ok(ok) => send(json!({ "id": id, "ok": ok })),
            Err(err) => send(json!({ "id": id, "err": err })),
        };
        let busy = running.load(Ordering::SeqCst);
        match cmd.as_str() {
            "pause" | "resume" => {
                control.pause.store(cmd == "pause", Ordering::Relaxed);
                answer(Ok(Value::Null));
            }
            "cancel" => {
                control.cancel.store(true, Ordering::Relaxed);
                answer(Ok(Value::Null));
            }
            // Only reads, and may wait for a dead share: beside everything else.
            "detect" => {
                let env = env.clone();
                std::thread::spawn(move || {
                    let dest = text(&v, "dest");
                    let dest = (!dest.is_empty()).then(|| expand(&env, &dest));
                    let found = restore::detect(mounts(&env), dest, std::time::Duration::from_secs(10));
                    send(json!({ "id": id, "ok": found }));
                });
            }
            "scan" | "backup" | "restore" | "restore_plan" | "clone" | "check" => {
                if busy {
                    answer(Err("something else is still running".into()));
                    continue;
                }
                control = Arc::new(Control::default());
                let (env, state, control) = (env.clone(), state.clone(), control.clone());
                running.store(true, Ordering::SeqCst);
                let done = running.clone();
                let spawned = std::thread::Builder::new().stack_size(64 << 20).spawn(move || {
                    // A job that panics must not leave the core busy for ever.
                    let r = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| long(&env, &state, &control, &id, &cmd, &v)))
                        .unwrap_or_else(|_| Err("Stockpile hit a fault and stopped this job".into()));
                    done.store(false, Ordering::SeqCst);
                    match r {
                        Ok(ok) => send(json!({ "id": id, "ok": ok })),
                        Err(err) => send(json!({ "id": id, "err": err })),
                    }
                });
                job = spawned.ok();
                if job.is_none() {
                    running.store(false, Ordering::SeqCst);
                }
            }
            _ => {
                if busy {
                    answer(Err("something else is still running".into()));
                    continue;
                }
                let mut s = state.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
                answer(quick(&env, &mut s, &cmd, &v));
            }
        }
    }
    // The window closed: stop cleanly at the next file.
    control.cancel.store(true, Ordering::Relaxed);
    control.pause.store(false, Ordering::Relaxed);
    if let Some(j) = job {
        let _ = j.join();
    }
}
