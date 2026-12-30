//! forge-tier: find out which tier this computer is, and set it.
//!
//!   forge-tier detect [--json]        tier, reasons and the facts
//!   forge-tier show [--json]          what was chosen
//!   forge-tier apply CHOICE [--trim]  write it (root); --trim also removes
//!                                     what the tier leaves out (setup only)
//!   forge-tier learn                  an updated computer: note its tier
//!   forge-tier installer DIR          write Calamares' tier page into DIR
//!   forge-tier choices --json         the same choices, for Crucible
//!   forge-tier monster                at start: monster mode's profile
//!
//! FORGE_TIER_FILE and FORGE_TIER_LISTS stand in for the system's files.

use std::{
    env,
    path::{Path, PathBuf},
    process::{Command, ExitCode},
};

use forge_tier::{apply, decide, draw, installer, probe};

fn file(var: &str, default: &str) -> PathBuf {
    env::var_os(var).map_or_else(|| default.into(), PathBuf::from)
}

fn run(args: &[&str]) -> Result<(), String> {
    let json = args.contains(&"--json");
    let chosen_file = file("FORGE_TIER_FILE", apply::FILE);
    match args {
        ["detect", ..] => {
            let facts = probe::facts();
            let d = decide(&facts);
            if json {
                let mut v = serde_json::to_value(&d).map_err(|e| e.to_string())?;
                v["facts"] = serde_json::to_value(&facts).map_err(|e| e.to_string())?;
                println!("{v:#}");
            } else {
                println!("Tier {}, {} glass", d.tier, d.look.name());
                d.reasons.iter().for_each(|r| println!("  {r}"));
            }
        }
        ["show", ..] => match apply::read(&chosen_file) {
            Some(c) if json => println!("{}", serde_json::to_string(&c).map_err(|e| e.to_string())?),
            Some(c) => println!("Tier {}, chosen by {}{}", c.tier, c.chosen_by, if c.monster { ", monster mode" } else { "" }),
            None => return Err("no tier chosen yet".into()),
        },
        ["apply", choice, rest @ ..] => {
            let chosen = apply::parse(choice).ok_or_else(|| format!("no such choice: {choice}"))?;
            apply::write(&chosen_file, &chosen).map_err(|e| format!("{}: {e}", chosen_file.display()))?;
            if rest.contains(&"--trim") {
                let lists_file = file("FORGE_TIER_LISTS", apply::LISTS);
                let text = std::fs::read_to_string(&lists_file).map_err(|e| format!("{}: {e}", lists_file.display()))?;
                let lists: apply::Lists = serde_json::from_str(&text).map_err(|e| format!("{}: {e}", lists_file.display()))?;
                if !lists.left_out(chosen.tier).is_empty() {
                    // Fails quietly for one that isn't installed.
                    for name in &lists.keep {
                        apply::pacman(&["-D", "--asexplicit", name]);
                    }
                }
                let left = apply::remove(&lists.left_out(chosen.tier), &apply::pacman);
                if !left.is_empty() {
                    eprintln!("forge-tier: still needed, so kept: {}", left.join(" "));
                }
            }
        }
        ["learn"] => {
            if !chosen_file.exists() {
                let d = decide(&probe::facts());
                let chosen = apply::Chosen { tier: d.tier, chosen_by: "update".into(), look: None, monster: false };
                apply::write(&chosen_file, &chosen).map_err(|e| format!("{}: {e}", chosen_file.display()))?;
                println!("forge-tier: this computer is tier {}", d.tier);
            }
        }
        ["installer", dir] => {
            let out = Path::new(dir).join("modules/packagechooser_tier.conf");
            let d = decide(&probe::facts());
            std::fs::write(&out, installer::config(&d)).map_err(|e| format!("{}: {e}", out.display()))?;
        }
        // The same page for Crucible.
        ["choices", "--json"] => {
            let (proposed, list) = installer::choices(&decide(&probe::facts()));
            let items: Vec<_> = list.into_iter().map(|(id, name, text)| serde_json::json!({"id": id, "name": name, "description": text})).collect();
            println!("{}", serde_json::json!({"proposed": proposed, "items": items}));
        }
        ["monster"] => {
            let on = apply::read(&chosen_file).is_some_and(|c| c.monster);
            if on && apply::plugged_in(Path::new("/sys/class/power_supply")) {
                let ok = Command::new("powerprofilesctl").args(["set", "performance"]).status().is_ok_and(|s| s.success());
                if !ok {
                    return Err("this computer has no performance profile".into());
                }
            }
        }
        ["draw-test"] => {
            let d = draw::run()?;
            println!("{}", serde_json::to_string(&d).map_err(|e| e.to_string())?);
        }
        _ => return Err("usage: forge-tier detect [--json] | show | apply CHOICE [--trim] | learn | installer DIR | choices --json | monster".into()),
    }
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("forge-tier: {e}");
            ExitCode::FAILURE
        }
    }
}
