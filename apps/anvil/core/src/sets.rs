//! The ready sets. They are data (data/sets/*.toml and
//! ~/.config/anvil/sets/*.toml); a new file is a new set.

use serde::{Deserialize, Serialize};

use crate::{Env, valid_package};

#[derive(Deserialize, Serialize, Clone, Debug)]
#[serde(deny_unknown_fields)]
pub struct Set {
    pub id: String,
    pub name: String,
    pub summary: String,
    #[serde(default)]
    pub order: u32,
    #[serde(rename = "part")]
    pub parts: Vec<Part>,
}

#[derive(Deserialize, Serialize, Clone, Debug)]
#[serde(deny_unknown_fields)]
pub struct Part {
    pub id: String,
    pub name: String,
    /// compiler, language server, debugger, formatter, build tool…
    pub role: String,
    #[serde(default)]
    pub packages: Vec<String>,
    /// Another package that already does the job (`rust` for `rustup`).
    #[serde(default)]
    pub satisfied_by: Vec<String>,
    /// Not in Arch's repositories: what it is, never installed by Anvil.
    #[serde(default)]
    pub aur: Option<String>,
    #[serde(default)]
    pub note: Option<String>,
    /// Part of "the whole set".
    #[serde(default = "yes")]
    pub default: bool,
}

fn yes() -> bool {
    true
}

fn valid_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 40 && id.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

impl Set {
    fn check(&self) -> Result<(), String> {
        if !valid_id(&self.id) {
            return Err(format!("bad set id {:?}", self.id));
        }
        for part in &self.parts {
            if !valid_id(&part.id) {
                return Err(format!("bad part id {:?}", part.id));
            }
            if part.packages.is_empty() && part.aur.is_none() {
                return Err(format!("part {} brings nothing", part.id));
            }
            if let Some(bad) = part.packages.iter().chain(&part.satisfied_by).find(|p| !valid_package(p)) {
                return Err(format!("bad package name {bad:?}"));
            }
        }
        Ok(())
    }
}

/// Every set, and what was wrong with the files that aren't one. A user's set
/// with a shipped id replaces it.
pub fn load(env: &Env) -> (Vec<Set>, Vec<String>) {
    let mut sets: Vec<Set> = Vec::new();
    let mut errors = Vec::new();
    for dir in [env.data.join("sets"), env.user.join("sets")] {
        let Ok(entries) = std::fs::read_dir(&dir) else { continue };
        let mut files: Vec<_> = entries.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|e| e == "toml")).collect();
        files.sort();
        for file in files {
            let set = std::fs::read_to_string(&file)
                .map_err(|e| e.to_string())
                .and_then(|t| toml::from_str::<Set>(&t).map_err(|e| e.to_string()))
                .and_then(|s| s.check().map(|()| s));
            match set {
                Ok(s) => {
                    sets.retain(|o| o.id != s.id);
                    sets.push(s);
                }
                Err(e) => errors.push(format!("{}: {e}", file.display())),
            }
        }
    }
    sets.sort_by(|a, b| (a.order, &a.name).cmp(&(b.order, &b.name)));
    (sets, errors)
}
