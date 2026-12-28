//! "New project": a folder of files with {{name}} filled in, and git.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::Env;

#[derive(Deserialize, Serialize, Clone, Debug)]
pub struct Template {
    #[serde(default)]
    pub id: String,
    pub name: String,
    pub summary: String,
    /// The set that has what it needs.
    pub set: String,
    /// What to type, in the project's folder.
    pub next: String,
    #[serde(skip)]
    pub dir: PathBuf,
}

pub fn load(env: &Env) -> Vec<Template> {
    let mut all: Vec<Template> = Vec::new();
    for root in [env.data.join("templates"), env.user.join("templates")] {
        let Ok(entries) = std::fs::read_dir(root) else { continue };
        for e in entries.flatten() {
            let Ok(text) = std::fs::read_to_string(e.path().join("template.toml")) else { continue };
            let Ok(mut t) = toml::from_str::<Template>(&text) else { continue };
            t.id = e.file_name().to_string_lossy().into_owned();
            t.dir = e.path();
            all.retain(|o| o.id != t.id);
            all.push(t);
        }
    }
    all.sort_by(|a, b| a.name.cmp(&b.name));
    all
}

pub fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 64
        && name.starts_with(|c: char| c.is_ascii_alphabetic())
        && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

fn copy(from: &Path, to: &Path, fill: &dyn Fn(&str) -> String) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for e in std::fs::read_dir(from)? {
        let e = e?;
        let target = to.join(fill(&e.file_name().to_string_lossy()));
        let kind = e.file_type()?;
        if kind.is_dir() {
            copy(&e.path(), &target, fill)?;
        } else if kind.is_file() {
            let text = std::fs::read_to_string(e.path())?;
            std::fs::write(&target, fill(&text))?;
        }
    }
    Ok(())
}

/// Makes `parent/name`, which must not have anything in it.
pub fn create(env: &Env, template: &str, name: &str, parent: &Path) -> Result<PathBuf, String> {
    let t = load(env).into_iter().find(|t| t.id == template).ok_or_else(|| format!("there is no template {template:?}"))?;
    if !valid_name(name) {
        return Err("A name starts with a letter and has only letters, digits, - and _".into());
    }
    if !parent.is_dir() {
        return Err(format!("{} is not a folder", parent.display()));
    }
    let dir = parent.join(name);
    if std::fs::read_dir(&dir).map(|mut d| d.next().is_some()).unwrap_or(dir.exists()) {
        return Err(format!("{} is already there", dir.display()));
    }
    let ident = name.replace('-', "_");
    copy(&t.dir.join("files"), &dir, &|s| s.replace("{{name}}", name).replace("{{ident}}", &ident)).map_err(|e| e.to_string())?;
    // Without git the files are still a project.
    if let Some(git) = env.which("git") {
        let _ = std::process::Command::new(git).args(["init", "-q", "-b", "main"]).current_dir(&dir).output();
    }
    Ok(dir)
}
