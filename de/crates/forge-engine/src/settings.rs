//! mind.conf: /etc/forge/mind.conf, then the user's, then the environment.
//! Lines are `key=value`; keys nobody knows are kept as they are.

use std::path::{Path, PathBuf};

/// `assistant=` in mind.conf.
#[derive(Clone, Copy, Debug, PartialEq, Default)]
pub enum Choice {
    /// Never chosen: an Ollama setup works as it always did.
    #[default]
    Unset,
    /// Instant rules only.
    None,
    Medium,
    Large,
}

/// The two models colibri runs.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Size {
    Medium,
    Large,
}

impl Size {
    pub fn name(self) -> &'static str {
        match self {
            Size::Medium => "medium",
            Size::Large => "large",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "medium" => Some(Size::Medium),
            "large" => Some(Size::Large),
            _ => Option::None,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Settings {
    pub choice: Choice,
    /// The model's name in Ollama.
    pub model: String,
    /// The Ollama settings that apply, as written; none may point elsewhere.
    pub hosts: Vec<String>,
    /// A colibri model folder, a folder of GGUF, or one GGUF.
    pub medium_model: Option<PathBuf>,
    pub large_model: Option<PathBuf>,
    /// Each stops after this long without a request.
    pub medium_idle: u64,
    pub large_idle: u64,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { choice: Choice::Unset, model: "qwen3:4b".into(), hosts: vec!["127.0.0.1:11434".into()], medium_model: Option::None, large_model: Option::None, medium_idle: 10, large_idle: 10 }
    }
}

impl Settings {
    pub fn path(&self, size: Size) -> Option<&Path> {
        match size {
            Size::Medium => self.medium_model.as_deref(),
            Size::Large => self.large_model.as_deref(),
        }
    }

    pub fn idle(&self, size: Size) -> u64 {
        match size {
            Size::Medium => self.medium_idle,
            Size::Large => self.large_idle,
        }
    }

    /// The colibri models that are set up, Medium first; none when the user
    /// chose no model.
    pub fn installed(&self) -> Vec<Size> {
        if self.choice == Choice::None {
            return Vec::new();
        }
        [Size::Medium, Size::Large].into_iter().filter(|s| self.path(*s).is_some()).collect()
    }

    /// Whether colibri is what was chosen (so a missing model is said, and
    /// Ollama isn't used instead).
    pub fn colibri(&self) -> bool {
        matches!(self.choice, Choice::Medium | Choice::Large)
    }
}

pub fn user_file() -> PathBuf {
    let home = PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from).unwrap_or_else(|| home.join(".config")).join("forge/mind.conf")
}

fn minutes(v: &str) -> u64 {
    v.parse().ok().filter(|n| (1..=240).contains(n)).unwrap_or(10)
}

fn pairs(text: &str) -> impl Iterator<Item = (&str, &str)> {
    text.lines().filter(|l| !l.trim_start().starts_with('#')).filter_map(|l| l.split_once('=')).map(|(k, v)| (k.trim(), v.trim()))
}

impl Settings {
    pub fn read(files: &[&Path]) -> Self {
        let mut s = Settings::default();
        for file in files {
            let Ok(text) = std::fs::read_to_string(file) else { continue };
            for (k, v) in pairs(&text) {
                match k {
                    "model" if !v.is_empty() => s.model = v.into(),
                    "ollama" if !v.is_empty() => s.hosts = vec![v.into()],
                    "assistant" => {
                        s.choice = match v {
                            "none" | "commands" => Choice::None,
                            "medium" => Choice::Medium,
                            "large" => Choice::Large,
                            _ => Choice::Unset,
                        }
                    }
                    "medium_model" => s.medium_model = (!v.is_empty()).then(|| v.into()),
                    "large_model" => s.large_model = (!v.is_empty()).then(|| v.into()),
                    "medium_idle_minutes" => s.medium_idle = minutes(v),
                    "large_idle_minutes" => s.large_idle = minutes(v),
                    _ => {}
                }
            }
        }
        s
    }

    pub fn load() -> Self {
        let mut s = Self::read(&[Path::new("/etc/forge/mind.conf"), &user_file()]);
        if let Ok(m) = std::env::var("FORGE_MIND_MODEL")
            && !m.is_empty()
        {
            s.model = m;
        }
        if let Ok(h) = std::env::var("OLLAMA_HOST")
            && !h.trim().is_empty()
        {
            s.hosts.insert(0, h);
        }
        s
    }
}

/// Writes these keys into `file`, keeping every other line. An empty value
/// takes the key out.
pub fn save(file: &Path, values: &[(&str, &str)]) -> std::io::Result<()> {
    let old = std::fs::read_to_string(file).unwrap_or_default();
    let ours = |l: &str| l.split_once('=').is_some_and(|(k, _)| values.iter().any(|v| v.0 == k.trim()));
    let mut out: String = old.lines().filter(|l| !ours(l)).map(|l| format!("{l}\n")).collect();
    for (k, v) in values.iter().filter(|v| !v.1.is_empty()) {
        out.push_str(&format!("{k}={}\n", v.replace(['\n', '\r'], " ")));
    }
    if let Some(dir) = file.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = file.with_extension("tmp");
    std::fs::write(&tmp, out)?;
    std::fs::rename(tmp, file)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saving_keeps_the_other_lines() {
        let dir = std::env::temp_dir().join(format!("forge-engine-conf-{}", std::process::id()));
        let file = dir.join("mind.conf");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(&file, "# mine\nmodel=llama3\nassistant=none\n").unwrap();
        assert_eq!(Settings::read(&[&file]).choice, Choice::None);
        save(&file, &[("assistant", "large"), ("large_model", "/m/a b"), ("medium_idle_minutes", "5")]).unwrap();
        let s = Settings::read(&[&file]);
        assert_eq!((s.choice, s.model.as_str(), s.medium_idle, s.large_idle), (Choice::Large, "llama3", 5, 10));
        assert_eq!(s.installed(), [Size::Large]);
        assert_eq!(s.path(Size::Large), Some(Path::new("/m/a b")));
        assert!(std::fs::read_to_string(&file).unwrap().starts_with("# mine\nmodel=llama3\n"));
        save(&file, &[("large_model", "")]).unwrap();
        assert!(Settings::read(&[&file]).installed().is_empty());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
