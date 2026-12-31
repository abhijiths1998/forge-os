//! The program groups (Gaming, Office ...) of packages/forge-groups. Package
//! names are read from the list of the system being copied, which only root can
//! change; the screens send ids and nothing else.

use std::fs;
use std::path::Path;

use serde::Deserialize;
use serde_json::Value;

/// The list, under the root of a system.
pub const FILE: &str = "usr/share/forge/groups.json";

#[derive(Clone, Debug, PartialEq)]
pub struct Group {
    pub id: String,
    pub name: String,
    /// From every source together.
    pub packages: Vec<String>,
}

#[derive(Deserialize)]
struct List {
    groups: Vec<Value>,
}

#[derive(Deserialize)]
struct Entry {
    id: String,
    name: String,
    packages: std::collections::BTreeMap<String, Vec<String>>,
}

/// A name pacman can't take for an option or anything but a package.
pub fn package_ok(name: &str) -> bool {
    !name.is_empty() && !name.starts_with('-') && name.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || "@._+-".contains(c))
}

/// The groups `ids` names, in the order of the list under `root`. None chosen
/// reads nothing.
pub fn chosen(root: &Path, ids: &[String]) -> Result<Vec<Group>, String> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let broken = || "the list of program groups on this stick can't be read".to_string();
    let list: List = fs::read_to_string(root.join(FILE)).ok().and_then(|t| serde_json::from_str(&t).ok()).ok_or_else(broken)?;
    let mut found = Vec::new();
    for entry in list.groups.into_iter().filter_map(|v| serde_json::from_value::<Entry>(v).ok()) {
        if ids.contains(&entry.id) && !found.iter().any(|g: &Group| g.id == entry.id) {
            let packages: Vec<String> = entry.packages.into_values().flatten().collect();
            if packages.is_empty() || !packages.iter().all(|p| package_ok(p)) {
                return Err(format!("the program group {} isn't listed properly", entry.id));
            }
            found.push(Group { name: crate::clean(&entry.name, 40), id: entry.id, packages });
        }
    }
    // Each id once, and each one found.
    if found.len() != ids.len() {
        return Err("a chosen program group isn't offered".into());
    }
    Ok(found)
}
