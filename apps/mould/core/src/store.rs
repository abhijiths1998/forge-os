//! Where moulds and features are, and moving them in and out as one file.
//! Shipped ones are read only; saving makes the user's own copy. An imported
//! mould carries a mark beside it that nothing in the file can set.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::Env;
use crate::model::{Mould, slug, valid_id};

const MAX_FILE: u64 = 64 * 1024;

/// An ordinary small file. A link is not followed: a mould's folder holds its
/// own files only.
fn read(path: &Path) -> Result<String, String> {
    let m = std::fs::symlink_metadata(path).map_err(|e| format!("{}: {e}", path.display()))?;
    if !m.is_file() {
        return Err(format!("{} is not an ordinary file", path.display()));
    }
    if m.len() > MAX_FILE {
        return Err(format!("{} is too large for a mould", path.display()));
    }
    std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))
}

fn parse(text: &str) -> Result<Mould, String> {
    let m: Mould = toml::from_str(text).map_err(|e| e.message().to_string())?;
    m.check()?;
    Ok(m)
}

#[derive(Serialize, Clone, Debug)]
pub struct Entry {
    pub id: String,
    #[serde(flatten)]
    pub mould: Mould,
    pub builtin: bool,
    pub imported: bool,
}

fn moulds_in(dir: &Path, builtin: bool, out: &mut BTreeMap<String, Entry>, errors: &mut Vec<String>) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for e in entries.flatten() {
        let id = e.file_name().to_string_lossy().into_owned();
        if !valid_id(&id) || !e.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        match read(&e.path().join("mould.toml")).and_then(|t| parse(&t)) {
            Ok(mould) => {
                out.insert(id.clone(), Entry { id, mould, builtin, imported: e.path().join("imported").exists() });
            }
            Err(why) => errors.push(format!("{id}: {why}")),
        }
    }
}

pub fn list(env: &Env) -> (Vec<Entry>, Vec<String>) {
    let (mut all, mut errors) = (BTreeMap::new(), Vec::new());
    moulds_in(&env.data.join("moulds"), true, &mut all, &mut errors);
    moulds_in(&env.moulds, false, &mut all, &mut errors);
    let mut all: Vec<Entry> = all.into_values().collect();
    all.sort_by_key(|e| (!e.builtin, e.mould.name.to_lowercase()));
    (all, errors)
}

pub fn get(env: &Env, id: &str) -> Result<Entry, String> {
    let (all, errors) = list(env);
    // One that is there but refused says why.
    all.into_iter().find(|e| e.id == id).ok_or_else(|| {
        let why = errors.into_iter().find(|e| e.starts_with(&format!("{id}: ")));
        why.unwrap_or_else(|| format!("there is no mould {id:?}"))
    })
}

/// The features a mould can use: shipped, the user's, and its own.
pub fn features(env: &Env, mould: Option<&str>) -> BTreeMap<String, Mould> {
    let mut all = BTreeMap::new();
    let own = mould.filter(|m| valid_id(m)).map(|m| env.moulds.join(m).join("features"));
    for dir in [Some(env.data.join("features")), Some(env.features.clone()), own].into_iter().flatten() {
        let Ok(entries) = std::fs::read_dir(dir) else { continue };
        for e in entries.flatten() {
            let path = e.path();
            let Some(id) = path.file_stem().map(|s| s.to_string_lossy().into_owned()) else { continue };
            if valid_id(&id)
                && path.extension().is_some_and(|x| x == "toml")
                && let Ok(f) = read(&path).and_then(|t| parse(&t))
                && f.features.is_empty()
            {
                all.insert(id, f);
            }
        }
    }
    all
}

/// A free id for a mould named `name`.
pub fn free_id(env: &Env, name: &str) -> String {
    let base = slug(name);
    let taken: Vec<String> = list(env).0.into_iter().map(|e| e.id).collect();
    let free = |id: &String| !taken.contains(id) && !env.moulds.join(id).exists();
    std::iter::once(base.clone()).chain((2..).map(|n| format!("{base}-{n}"))).find(free).expect("endless")
}

/// Writes the user's copy of `id`.
pub fn save(env: &Env, id: &str, mould: &Mould) -> Result<(), String> {
    if !valid_id(id) {
        return Err(format!("{id:?} is not an id"));
    }
    mould.check()?;
    let text = toml::to_string_pretty(mould).map_err(|e| e.to_string())?;
    let dir = env.moulds.join(id);
    crate::write_atomic(&dir.join("mould.toml"), &text)
}

pub fn create(env: &Env, name: &str) -> Result<String, String> {
    let mould = Mould { name: name.trim().into(), icon: "star".into(), ..Default::default() };
    let id = free_id(env, name);
    save(env, &id, &mould)?;
    Ok(id)
}

pub fn copy(env: &Env, id: &str, name: &str) -> Result<String, String> {
    let from = get(env, id)?;
    let mut mould = from.mould;
    mould.name = name.trim().into();
    mould.check()?;
    let new = free_id(env, name);
    save(env, &new, &mould)?;
    let own = env.moulds.join(&new);
    if from.imported {
        crate::write_atomic(&own.join("imported"), "")?;
    }
    if let Ok(entries) = std::fs::read_dir(env.moulds.join(id).join("features")) {
        for e in entries.flatten() {
            if let Ok(text) = read(&e.path()) {
                crate::write_atomic(&own.join("features").join(e.file_name()), &text)?;
            }
        }
    }
    Ok(new)
}

/// Removes the user's copy; a shipped mould of the same id comes back.
pub fn delete(env: &Env, id: &str) -> Result<(), String> {
    if !valid_id(id) || !env.moulds.join(id).join("mould.toml").exists() {
        return Err("Only your own moulds can be deleted".into());
    }
    let dir = env.moulds.join(id);
    // Only what Mould writes; anything else there is left, with the folder.
    if let Ok(entries) = std::fs::read_dir(dir.join("features")) {
        for e in entries.flatten() {
            if e.path().extension().is_some_and(|x| x == "toml") {
                let _ = std::fs::remove_file(e.path());
            }
        }
    }
    let _ = std::fs::remove_dir(dir.join("features"));
    let _ = std::fs::remove_file(dir.join("imported"));
    std::fs::remove_file(dir.join("mould.toml")).map_err(|e| e.to_string())?;
    let _ = std::fs::remove_dir(&dir);
    Ok(())
}

/// One file: a mould, and the features it needs that may not be elsewhere.
#[derive(Serialize, Deserialize)]
pub struct Bundle {
    #[serde(flatten)]
    pub mould: Mould,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub bundled: BTreeMap<String, Mould>,
}

pub fn export(env: &Env, id: &str, to: &Path) -> Result<(), String> {
    let mould = get(env, id)?.mould;
    let all = features(env, Some(id));
    let bundled = mould.features.iter().filter_map(|f| Some((f.clone(), all.get(f)?.clone()))).collect();
    let text = toml::to_string_pretty(&Bundle { mould, bundled }).map_err(|e| e.to_string())?;
    if to.exists() {
        return Err(format!("{} is already there", to.display()));
    }
    std::fs::write(to, text).map_err(|e| format!("{}: {e}", to.display()))
}

/// Reads and checks a mould file without keeping anything.
pub fn inspect(file: &Path) -> Result<Bundle, String> {
    let text = read(file)?;
    // `flatten` can't refuse unknown keys, so the two halves are read apart.
    let mut table: toml::Table = toml::from_str(&text).map_err(|e| format!("this is not a mould: {}", e.message()))?;
    let bundled = match table.remove("bundled") {
        Some(v) => v.try_into::<BTreeMap<String, Mould>>().map_err(|e| e.to_string())?,
        None => BTreeMap::new(),
    };
    let mould: Mould = table.try_into().map_err(|e: toml::de::Error| format!("this is not a mould: {}", e.message()))?;
    mould.check()?;
    for (id, f) in &bundled {
        if !valid_id(id) || !f.features.is_empty() {
            return Err(format!("the feature {id:?} in it is not one"));
        }
        f.check()?;
    }
    Ok(Bundle { mould, bundled })
}

pub fn import(env: &Env, file: &Path) -> Result<String, String> {
    let bundle = inspect(file)?;
    let id = free_id(env, &bundle.mould.name);
    let dir: PathBuf = env.moulds.join(&id);
    // The mark first: there is never an unmarked imported mould.
    crate::write_atomic(&dir.join("imported"), "")?;
    for (name, f) in &bundle.bundled {
        let text = toml::to_string_pretty(f).map_err(|e| e.to_string())?;
        crate::write_atomic(&dir.join("features").join(format!("{name}.toml")), &text)?;
    }
    save(env, &id, &bundle.mould)?;
    Ok(id)
}
