//! `mould`: the window, or one request from a terminal (`--json` for the
//! window itself).

use std::collections::BTreeSet;
use std::io::{Read, Write};
use std::path::Path;
use std::process::ExitCode;

use mould::{Env, model, store, switch};
use serde_json::json;

macro_rules! say {
    ($($t:tt)*) => {{ let _ = writeln!(std::io::stdout(), $($t)*); }};
}

const HELP: &str = "mould                          open the window
mould list                     the moulds, and which one is on
mould plan ID                  what switching would change
mould apply ID [--allow-command TEXT]… [--no-open]
mould undo                     take the mould off again
mould new NAME | copy ID NAME | delete ID
mould save ID                  write a mould given as JSON on standard input
mould feature add|remove ID FEATURE
mould features [ID]
mould export ID FILE | inspect FILE | import FILE
Add --json for machine-readable answers.";

fn main() -> ExitCode {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() {
        return window();
    }
    let (mut json, mut open, mut commands) = (false, true, BTreeSet::new());
    let mut words = Vec::new();
    let mut it = args.drain(..);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--json" => json = true,
            "--no-open" => open = false,
            "--allow-command" => commands.extend(it.next()),
            "--help" | "-h" => words.insert(0, "help".into()),
            _ => words.push(a),
        }
    }
    drop(it);
    match run(&Env::real(), &words, json, switch::Allow { commands, open_apps: open }) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            if json {
                say!("{}", json!({ "error": e }));
            } else {
                eprintln!("mould: {e}");
            }
            ExitCode::FAILURE
        }
    }
}

fn window() -> ExitCode {
    use std::os::unix::process::CommandExt;
    let beside = std::env::current_exe().ok().and_then(|p| Some(std::fs::canonicalize(p).ok()?.parent()?.join("mould-ui")));
    let program = beside.filter(|p| p.exists()).unwrap_or_else(|| "mould-ui".into());
    let error = std::process::Command::new(&program).exec();
    eprintln!("mould: the window could not be opened ({}): {error}\n\n{HELP}", program.display());
    ExitCode::FAILURE
}

fn print(v: &impl serde::Serialize) {
    say!("{}", serde_json::to_string(v).unwrap_or_default());
}

fn outcome(o: &switch::Outcome, json: bool) {
    if json {
        return print(o);
    }
    o.done.iter().for_each(|d| say!("{d}"));
    o.notes.iter().for_each(|d| say!("note: {d}"));
    o.failed.iter().for_each(|d| say!("failed: {d}"));
}

fn show_plan(p: &switch::Plan) {
    if let Some(l) = &p.leaves {
        say!("First takes off: {l}");
    }
    for c in &p.changes {
        let show = |v: &Option<serde_json::Value>| v.as_ref().map_or("(not set)".into(), |v| v.to_string());
        say!("  {}: {} -> {}", c.key, show(&c.from), show(&c.to));
    }
    let list = |name: &str, l: &[String]| {
        if !l.is_empty() {
            say!("{name}: {}", l.join(", "));
        }
    };
    list("Opens", &p.apps);
    list("Packages to install first", &p.missing_packages);
    list("Anvil sets", &p.anvil);
    if let Some(f) = &p.focus {
        say!("Focus: {f}");
    }
    for c in &p.consents {
        say!("Needs your yes (--allow-command '{}'): {}", c.key, c.why);
    }
    p.notes.iter().for_each(|n| say!("note: {n}"));
}

fn run(env: &Env, words: &[String], json: bool, allow: switch::Allow) -> Result<(), String> {
    let words: Vec<&str> = words.iter().map(String::as_str).collect();
    let made = |id: String| {
        if json { print(&json!({ "id": id })) } else { say!("{id}") }
    };
    match words.as_slice() {
        ["help", ..] => say!("{HELP}"),
        ["list"] => {
            let (all, errors) = store::list(env);
            let journal = switch::active(env)?;
            let on = journal.map(|j| j.mould);
            if json {
                print(&json!({ "moulds": all, "errors": errors, "active": on, "features": store::features(env, None), "icons": model::ICONS }));
            } else {
                for e in all {
                    let mark = if Some(&e.id) == on.as_ref() { "*" } else { " " };
                    say!("{mark} {:<20} {}{}", e.id, e.mould.name, if e.imported { " (imported)" } else { "" });
                }
                errors.iter().for_each(|e| eprintln!("{e}"));
            }
        }
        ["features"] | ["features", _] => {
            let all = store::features(env, words.get(1).copied());
            if json {
                print(&all);
            } else {
                all.iter().for_each(|(id, f)| say!("{id:<20} {}", f.description));
            }
        }
        ["plan", id] => {
            let p = switch::plan(env, id)?;
            if json { print(&p) } else { show_plan(&p) }
        }
        ["apply", id] => outcome(&switch::apply(env, id, &allow)?, json),
        ["undo"] => outcome(&switch::undo(env)?, json),
        ["new", name] => made(store::create(env, name)?),
        ["copy", id, name] => made(store::copy(env, id, name)?),
        ["delete", id] => {
            if switch::active(env)?.is_some_and(|j| j.mould == *id) {
                return Err("Take this mould off before deleting it".into());
            }
            store::delete(env, id)?;
        }
        ["save", id] => {
            let mut text = String::new();
            std::io::stdin().take(1 << 16).read_to_string(&mut text).map_err(|e| e.to_string())?;
            // The window sends back what `list` gave it.
            let mut v: serde_json::Value = serde_json::from_str(&text).map_err(|e| e.to_string())?;
            if let Some(o) = v.as_object_mut() {
                for k in ["id", "builtin", "imported"] {
                    o.remove(k);
                }
            }
            let m: model::Mould = serde_json::from_value(v).map_err(|e| e.to_string())?;
            store::save(env, id, &m)?;
        }
        ["feature", verb @ ("add" | "remove"), id, feature] => {
            let mut m = store::get(env, id)?.mould;
            m.features.retain(|f| f != feature);
            if *verb == "add" {
                if !store::features(env, Some(id)).contains_key(*feature) {
                    return Err(format!("there is no feature {feature:?}"));
                }
                m.features.push(feature.to_string());
            }
            store::save(env, id, &m)?;
        }
        ["export", id, file] => store::export(env, id, Path::new(file))?,
        ["inspect", file] => {
            let b = store::inspect(Path::new(file))?;
            if json {
                print(&b);
            } else {
                say!("{}", toml::to_string_pretty(&b).map_err(|e| e.to_string())?);
            }
        }
        ["import", file] => made(store::import(env, Path::new(file))?),
        _ => return Err(format!("I don't know that one.\n{HELP}")),
    }
    Ok(())
}
