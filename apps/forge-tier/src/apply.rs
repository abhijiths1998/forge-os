//! Acting on a choice: the one system file, and at setup the software a
//! tier leaves out. Nothing is ever removed outside setup.

use std::{fs, io, path::Path, process::Command};

use serde::{Deserialize, Serialize};

use crate::Look;

pub const FILE: &str = "/etc/forge/tier.json";
/// Which packages a tier leaves out (packages/forge-groups).
pub const LISTS: &str = "/usr/share/forge/tiers.json";

/// What hearth-comp and Temper read.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Chosen {
    pub tier: u8,
    /// "setup" (the person at setup) or "update" (learnt afterwards).
    pub chosen_by: String,
    /// The glass this computer starts with. Absent after an update: the
    /// computer keeps the look it had.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub look: Option<Look>,
    #[serde(default)]
    pub monster: bool,
}

/// A choice as setup names it: the tier, then `l`iquid, `f`rosted or
/// `p`lain where it differs from the tier's usual glass, then `m`onster.
/// "2", "2l", "3f", "4m".
pub fn parse(choice: &str) -> Option<Chosen> {
    let mut chars = choice.trim().chars();
    let tier = chars.next()?.to_digit(10).filter(|t| (1..=4).contains(t))? as u8;
    let mut look = if tier >= 3 { Look::Liquid } else { Look::Frosted };
    let mut monster = false;
    for c in chars {
        match c {
            'l' => look = Look::Liquid,
            'f' => look = Look::Frosted,
            'p' => look = Look::Plain,
            'm' if tier == 4 => monster = true,
            _ => return None,
        }
    }
    Some(Chosen { tier, chosen_by: "setup".into(), look: Some(look), monster })
}

pub fn read(file: &Path) -> Option<Chosen> {
    serde_json::from_str(&fs::read_to_string(file).ok()?).ok()
}

pub fn write(file: &Path, chosen: &Chosen) -> io::Result<()> {
    if let Some(dir) = file.parent() {
        fs::create_dir_all(dir)?;
    }
    let part = file.with_extension("part");
    fs::write(&part, serde_json::to_string_pretty(chosen)? + "\n")?;
    fs::rename(part, file)
}

#[derive(Deserialize, Default)]
pub struct Lists {
    /// Stay although they came as a dependency of something left out:
    /// tools people and apps use on their own.
    #[serde(default)]
    pub keep: Vec<String>,
    /// The AI features: not in tiers 1 and 2.
    #[serde(default)]
    pub ai: Vec<String>,
    /// Also left out of tier 1.
    #[serde(default)]
    pub light: Vec<String>,
}

impl Lists {
    pub fn left_out(&self, tier: u8) -> Vec<&str> {
        let ai = if tier <= 2 { self.ai.as_slice() } else { &[] };
        let light = if tier == 1 { self.light.as_slice() } else { &[] };
        ai.iter().chain(light).map(String::as_str).collect()
    }
}

/// Removes what of `names` is installed, with what only they needed. One
/// that something else still needs stays; several rounds let those that
/// need each other go one after another. Returns what is left installed.
pub fn remove(names: &[&str], pacman: &dyn Fn(&[&str]) -> bool) -> Vec<String> {
    let mut left: Vec<&str> = names.iter().copied().filter(|n| pacman(&["-Qq", n])).collect();
    loop {
        let before = left.len();
        left.retain(|n| pacman(&["-Qq", n]) && !pacman(&["-Rns", "--noconfirm", n]));
        if left.len() == before {
            return left.into_iter().map(str::to_string).collect();
        }
    }
}

pub fn pacman(args: &[&str]) -> bool {
    let mut cmd = Command::new("pacman");
    cmd.args(args);
    if args[0] == "-Qq" {
        cmd.stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null());
    }
    cmd.status().is_ok_and(|s| s.success())
}

/// Monster mode's one part that runs: the performance profile while plugged
/// in (hearth-daemon changes it when the cable goes, and back).
///
/// Not there yet: the live wallpaper at full rate and the larger local model
/// (`forge-assistant install large` needs a network and a person).
pub fn plugged_in(power_supply: &Path) -> bool {
    let supplies = fs::read_dir(power_supply).into_iter().flatten().flatten();
    let mains: Vec<bool> = supplies
        .filter(|e| fs::read_to_string(e.path().join("type")).is_ok_and(|t| t.trim() == "Mains"))
        .map(|e| fs::read_to_string(e.path().join("online")).is_ok_and(|v| v.trim() == "1"))
        .collect();
    // A desktop has no "Mains" supply to report.
    mains.is_empty() || mains.contains(&true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;

    #[test]
    fn choices() {
        let c = |s| parse(s).map(|c| (c.tier, c.look.unwrap(), c.monster));
        assert_eq!(c("1"), Some((1, Look::Frosted, false)));
        assert_eq!(c("2l"), Some((2, Look::Liquid, false)));
        assert_eq!(c("3f"), Some((3, Look::Frosted, false)));
        assert_eq!(c("4"), Some((4, Look::Liquid, false)));
        assert_eq!(c("4m"), Some((4, Look::Liquid, true)));
        assert_eq!(c("1p"), Some((1, Look::Plain, false)));
        for bad in ["", "5", "0", "3m", "2x"] {
            assert_eq!(c(bad), None, "{bad}");
        }
    }

    #[test]
    fn written_and_read_back() {
        let file = std::env::temp_dir().join(format!("forge-tier-{}/tier.json", std::process::id()));
        let chosen = parse("2l").unwrap();
        write(&file, &chosen).unwrap();
        assert_eq!(read(&file), Some(chosen));
        // An update's file names no look.
        write(&file, &Chosen { tier: 3, chosen_by: "update".into(), look: None, monster: false }).unwrap();
        assert!(!fs::read_to_string(&file).unwrap().contains("look"));
        fs::remove_dir_all(file.parent().unwrap()).unwrap();
    }

    #[test]
    fn each_tier_leaves_out_its_own() {
        let l = Lists { keep: vec![], ai: vec!["a".into()], light: vec!["g".into()] };
        assert_eq!(l.left_out(1), ["a", "g"]);
        assert_eq!(l.left_out(2), ["a"]);
        assert!(l.left_out(3).is_empty() && l.left_out(4).is_empty());
    }

    #[test]
    fn removal_waits_for_what_needs_what() {
        // "lib" can go only after "app"; "kept" is needed by something else.
        let installed = RefCell::new(vec!["app", "lib", "kept"]);
        let fake = |args: &[&str]| {
            let name = *args.last().unwrap();
            let mut there = installed.borrow_mut();
            if args[0] == "-Qq" {
                return there.contains(&name);
            }
            if name == "kept" || (name == "lib" && there.contains(&"app")) {
                return false;
            }
            there.retain(|n| *n != name);
            true
        };
        assert_eq!(remove(&["lib", "app", "kept", "absent"], &fake), ["kept"]);
        assert_eq!(*installed.borrow(), ["kept"]);
    }

    #[test]
    fn plugged_in_or_not() {
        let dir = std::env::temp_dir().join(format!("forge-tier-ps-{}", std::process::id()));
        fs::create_dir_all(dir.join("AC")).unwrap();
        assert!(plugged_in(&dir.join("none")));
        fs::write(dir.join("AC/type"), "Mains\n").unwrap();
        fs::write(dir.join("AC/online"), "0\n").unwrap();
        assert!(!plugged_in(&dir));
        fs::write(dir.join("AC/online"), "1\n").unwrap();
        assert!(plugged_in(&dir));
        fs::remove_dir_all(dir).unwrap();
    }
}
