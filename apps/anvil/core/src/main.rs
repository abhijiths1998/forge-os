//! `anvil`: the window, or one request from a terminal (`--json` for the
//! window itself).

use std::collections::BTreeSet;
use std::io::{BufRead, IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use anvil::{Env, health, pacman, project, sets, template};
use serde_json::{Value, json};

macro_rules! say {
    ($($t:tt)*) => {{ let _ = writeln!(std::io::stdout(), $($t)*); }};
}

const HELP: &str = "anvil                                   open the window
anvil list                              the sets and what of them is here
anvil add SET… [--parts a,b] [--yes]    install a set, or parts of it
anvil add --packages a,b [--yes]        install packages by name
      --expect name=version,…           only if the plan is still exactly this
anvil remove SET [--yes]                take away what Anvil added for it
anvil doctor                            versions, and what is wrong with PATH
anvil templates                         the project templates
anvil new TEMPLATE NAME [FOLDER]        a new project
anvil open [FOLDER]                     what a project needs
Add --json to any of them; with add and remove, --dry-run only shows the plan.";

struct Args {
    words: Vec<String>,
    json: bool,
    yes: bool,
    dry: bool,
    parts: Option<Vec<String>>,
    packages: Option<Vec<String>>,
    /// "name=version" of everything the plan that was shown would install.
    expect: Option<Vec<String>>,
}

fn parse(args: impl Iterator<Item = String>) -> Result<Args, String> {
    let mut a = Args { words: Vec::new(), json: false, yes: false, dry: false, parts: None, packages: None, expect: None };
    let mut args = args;
    let list = |v: Option<String>| v.map(|v| v.split(',').filter(|s| !s.is_empty()).map(str::to_string).collect()).ok_or("a list is missing");
    while let Some(x) = args.next() {
        match x.as_str() {
            "--json" => a.json = true,
            "--yes" | "-y" => a.yes = true,
            "--dry-run" => a.dry = true,
            "--parts" => a.parts = Some(list(args.next())?),
            "--packages" => a.packages = Some(list(args.next())?),
            "--expect" => a.expect = Some(list(args.next())?),
            "--help" | "-h" => a.words.insert(0, "help".into()),
            s if s.starts_with('-') => return Err(format!("unknown option {s}")),
            _ => a.words.push(x),
        }
    }
    Ok(a)
}

fn main() -> ExitCode {
    let args = std::env::args().skip(1).collect::<Vec<_>>();
    if args.is_empty() {
        return window();
    }
    let json = args.iter().any(|a| a == "--json");
    match parse(args.into_iter()).and_then(|a| run(&Env::real(), &a)) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            if json {
                say!("{}", json!({ "error": e }));
            } else {
                eprintln!("anvil: {e}");
            }
            ExitCode::FAILURE
        }
    }
}

/// The window is a program of its own, beside this one.
fn window() -> ExitCode {
    use std::os::unix::process::CommandExt;
    let beside = std::env::current_exe().ok().and_then(|p| Some(std::fs::canonicalize(p).ok()?.parent()?.join("anvil-ui")));
    let program = beside.filter(|p| p.exists()).unwrap_or_else(|| "anvil-ui".into());
    let error = std::process::Command::new(&program).exec();
    eprintln!("anvil: the window could not be opened ({}): {error}\n\n{HELP}", program.display());
    ExitCode::FAILURE
}

fn human(bytes: u64) -> String {
    let mib = bytes as f64 / 1048576.0;
    if mib >= 1024.0 { format!("{:.1} GiB", mib / 1024.0) } else { format!("{mib:.0} MiB") }
}

fn print_json(v: &impl serde::Serialize) {
    say!("{}", serde_json::to_string(v).unwrap_or_default());
}

fn confirm(a: &Args, question: &str) -> bool {
    if a.yes {
        return true;
    }
    if !std::io::stdin().is_terminal() {
        return false;
    }
    let _ = write!(std::io::stdout(), "{question} [y/N] ");
    let _ = std::io::stdout().flush();
    let mut line = String::new();
    let _ = std::io::stdin().lock().read_line(&mut line);
    matches!(line.trim(), "y" | "Y" | "yes")
}

/// The sets as the window shows them.
fn listing(env: &Env) -> Result<Value, String> {
    let (all, errors) = sets::load(env);
    let have = pacman::installed(env)?;
    let names: Vec<String> = all.iter().flat_map(|s| &s.parts).flat_map(|p| p.packages.clone()).collect();
    let info = pacman::repo_info(env, &names)?;
    let state = pacman::State::load(env)?;
    let sets: Vec<Value> = all
        .iter()
        .map(|s| {
            let parts: Vec<Value> = s
                .parts
                .iter()
                .map(|p| {
                    let by = p.satisfied_by.iter().find(|n| have.contains(*n));
                    let present = by.is_some() || (!p.packages.is_empty() && p.packages.iter().all(|n| have.contains(n)));
                    let gone: Vec<&String> = p.packages.iter().filter(|n| !info.contains_key(*n) && !have.contains(*n)).collect();
                    let size: u64 = if present { 0 } else { p.packages.iter().filter(|n| !have.contains(*n)).filter_map(|n| info.get(n)).map(|i| i.installed_size).sum() };
                    json!({
                        "id": p.id, "name": p.name, "role": p.role, "packages": p.packages,
                        "present": present, "satisfied_by": by, "aur": p.aur, "note": p.note,
                        "default": p.default, "unavailable": gone, "size": size,
                    })
                })
                .collect();
            let counted = |v: &&Value| v["default"] == true && v["aur"].is_null();
            let wanted = parts.iter().filter(counted).count();
            let here = parts.iter().filter(counted).filter(|v| v["present"] == true).count();
            let size: u64 = parts.iter().filter(counted).filter_map(|v| v["size"].as_u64()).sum();
            json!({
                "id": s.id, "name": s.name, "summary": s.summary, "parts": parts,
                "wanted": wanted, "present": here, "size": size, "added": state.sets.contains_key(&s.id),
            })
        })
        .collect();
    Ok(json!({ "sets": sets, "errors": errors, "extras": state.sets.contains_key("extras") }))
}

/// The packages `set` (or some of its parts) still needs.
fn wanted(env: &Env, set: &str, parts: Option<&[String]>) -> Result<Vec<String>, String> {
    let (all, _) = sets::load(env);
    let set = all.into_iter().find(|s| s.id == set).ok_or_else(|| format!("there is no set {set:?}"))?;
    if let Some(bad) = parts.and_then(|p| p.iter().find(|id| !set.parts.iter().any(|x| &x.id == *id))) {
        return Err(format!("{} has no part {bad:?}", set.id));
    }
    let have = pacman::installed(env)?;
    Ok(set
        .parts
        .into_iter()
        .filter(|p| parts.map_or(p.default, |ids| ids.contains(&p.id)))
        .filter(|p| !p.satisfied_by.iter().any(|n| have.contains(n)))
        .flat_map(|p| p.packages)
        .collect())
}

fn run(env: &Env, a: &Args) -> Result<(), String> {
    let words: Vec<&str> = a.words.iter().map(String::as_str).collect();
    match words.as_slice() {
        ["help", ..] => say!("{HELP}"),
        ["list"] => {
            let l = listing(env)?;
            if a.json {
                print_json(&l);
                return Ok(());
            }
            for s in l["sets"].as_array().into_iter().flatten() {
                say!("{:<10} {:<18} {}/{} here, {} to add", s["id"].as_str().unwrap_or(""), s["name"].as_str().unwrap_or(""), s["present"], s["wanted"], human(s["size"].as_u64().unwrap_or(0)));
                for p in s["parts"].as_array().into_iter().flatten() {
                    let mark = if p["present"] == true { "+" } else if !p["aur"].is_null() { "AUR" } else { "-" };
                    say!("    {mark:<3} {:<22} {}", p["id"].as_str().unwrap_or(""), p["name"].as_str().unwrap_or(""));
                }
            }
            for e in l["errors"].as_array().into_iter().flatten() {
                eprintln!("{}", e.as_str().unwrap_or(""));
            }
        }
        ["add", ids @ ..] => {
            let (record, names) = match (&a.packages, ids) {
                (Some(p), []) => ("extras".to_string(), p.clone()),
                (None, [id]) => (id.to_string(), wanted(env, id, a.parts.as_deref())?),
                (None, [_, _, ..]) if a.parts.is_none() && a.expect.is_none() => {
                    for id in ids {
                        let one = Args { words: vec!["add".into(), id.to_string()], packages: None, parts: None, expect: None, ..*a };
                        run(env, &one)?;
                    }
                    return Ok(());
                }
                _ => return Err("add what? (anvil add SET, or anvil add --packages a,b)".into()),
            };
            let plan = pacman::plan(env, &names)?;
            if let Some(shown) = &a.expect {
                let now: BTreeSet<String> = plan.install.iter().map(|i| format!("{}={}", i.name, i.version)).collect();
                if plan.partial || now != shown.iter().cloned().collect() {
                    return Err("The plan has changed since it was shown, so nothing was installed.".into());
                }
            }
            if a.dry {
                if a.json {
                    print_json(&plan);
                    return Ok(());
                }
            } else if !a.json {
                for i in &plan.install {
                    let from = i.foreign.as_ref().map(|r| format!("  from {r}, which is not one of Arch's own repositories")).unwrap_or_default();
                    say!("  {} {} ({}){from}", i.name, i.version, human(i.installed_size));
                }
            }
            for n in &plan.unavailable {
                if !a.json {
                    say!("  {n}: not in the repositories, left out");
                }
            }
            if plan.install.is_empty() {
                if a.json {
                    print_json(&json!({ "added": [] }));
                } else {
                    say!("Nothing to install.");
                }
                return Ok(());
            }
            let summary = format!("{} packages, {} to download, {} on disk", plan.install.len(), human(plan.download_size), human(plan.installed_size));
            if a.dry {
                say!("{summary}");
                return Ok(());
            }
            if !confirm(a, &format!("Install {summary}?")) {
                return Err("nothing installed (say --yes, or answer y)".into());
            }
            let added = pacman::install(env, &record, &plan)?;
            if a.json {
                print_json(&json!({ "added": added.packages }));
            } else {
                say!("Installed {} packages.", added.packages.len());
            }
        }
        ["remove", id] => {
            let removal = pacman::plan_removal(env, id)?;
            if a.dry && a.json {
                print_json(&removal);
                return Ok(());
            }
            if !a.json {
                for n in &removal.remove {
                    say!("  remove {n}");
                }
                for (n, why) in &removal.keep {
                    say!("  keep {n}: {why}");
                }
            }
            if a.dry {
                return Ok(());
            }
            if removal.remove.is_empty() && !a.json {
                say!("Anvil added nothing here that can go.");
            } else if !removal.remove.is_empty() && !confirm(a, &format!("Remove {} packages?", removal.remove.len())) {
                return Err("nothing removed (say --yes, or answer y)".into());
            }
            let done = pacman::remove(env, id)?;
            if a.json {
                print_json(&done);
            }
        }
        ["doctor"] => {
            let r = health::doctor(env)?;
            if a.json {
                print_json(&r);
                return Ok(());
            }
            for t in &r.tools {
                say!("{:<28} {:<14} {}", t.command, t.version.as_deref().unwrap_or(if t.broken.is_some() { "BROKEN" } else { "here" }), t.path.as_deref().unwrap_or(""));
            }
            if r.problems.is_empty() {
                say!("\nNo problems.");
            }
            for p in &r.problems {
                say!("{}: {}", p.level, p.text);
            }
        }
        ["templates"] => {
            let all = template::load(env);
            if a.json {
                print_json(&all);
                return Ok(());
            }
            for t in all {
                say!("{:<10} {}", t.id, t.summary);
            }
        }
        ["new", id, name, rest @ ..] if rest.len() <= 1 => {
            let parent = rest.first().map(PathBuf::from).unwrap_or_else(|| ".".into());
            let t = template::load(env).into_iter().find(|t| t.id == *id);
            let dir = template::create(env, id, name, &parent)?;
            let next = t.map(|t| t.next).unwrap_or_default();
            if a.json {
                print_json(&json!({ "path": dir, "next": next }));
            } else {
                say!("Made {}\nNext: {next}", dir.display());
            }
        }
        ["open", rest @ ..] if rest.len() <= 1 => {
            let o = project::open(env, Path::new(rest.first().copied().unwrap_or(".")))?;
            if a.json {
                print_json(&o);
                return Ok(());
            }
            if o.files.is_empty() {
                say!("No project files Anvil knows here.");
            }
            for n in &o.needs {
                let want = n.wanted.as_deref().map(|w| format!(" (wants {w}+)")).unwrap_or_default();
                say!("{:<8} {:<28} {}{want}, package {}", n.status, n.command, n.found.as_deref().unwrap_or("-"), n.package);
            }
            for n in &o.notes {
                say!("note: {n}");
            }
        }
        _ => return Err(format!("I don't know that one.\n{HELP}")),
    }
    Ok(())
}
