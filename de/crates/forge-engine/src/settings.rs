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
    /// A model llama.cpp runs, described by the `model_*` lines.
    Model,
}

/// The models Forge runs itself: two by colibri, one by llama.cpp.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Size {
    Medium,
    Large,
    Model,
}

impl Size {
    pub fn name(self) -> &'static str {
        match self {
            Size::Medium => "medium",
            Size::Large => "large",
            Size::Model => "model",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "medium" => Some(Size::Medium),
            "large" => Some(Size::Large),
            "model" => Some(Size::Model),
            _ => Option::None,
        }
    }
}

/// How much of the card llama.cpp may use.
#[derive(Clone, Copy, Debug, PartialEq, Default)]
pub enum Place {
    /// The card first, the rest in ordinary memory.
    #[default]
    Shared,
    Processor,
}

/// The types the attention cache may be kept in.
pub const CACHES: [&str; 3] = ["f16", "q8_0", "q4_0"];
pub const CONTEXT: std::ops::RangeInclusive<u32> = 1024..=262_144;
/// The default model. Its file does nothing right without its adapter.
pub const AJAX: &str = "ajax-9b";

impl Llama {
    /// What was measured to be fastest for one model (docs/AJAX-SPEED.md).
    /// Mettle wrote f16 for every model without anyone choosing it, so for
    /// Ajax it means "the default" too; `model_draft=off` turns drafting off.
    fn tune(&mut self, draft: &str) {
        if self.id == AJAX {
            self.mtp = draft != "off";
            if self.cache == "f16" {
                self.cache = "q8_0";
            }
        }
    }
}

/// The `model_*` lines: what llama.cpp is to run. Mettle writes them. The
/// paths are checked again before every start.
#[derive(Clone, Debug, PartialEq)]
pub struct Llama {
    pub id: String,
    pub name: String,
    pub file: Option<PathBuf>,
    /// A LoRA adapter applied on top.
    pub adapter: Option<PathBuf>,
    pub context: u32,
    pub cache: &'static str,
    pub idle: u64,
    pub place: Place,
    /// Drafting with the model's own MTP head; on for Ajax, where it was measured.
    pub mtp: bool,
}

impl Default for Llama {
    fn default() -> Self {
        Llama { id: String::new(), name: String::new(), file: Option::None, adapter: Option::None, context: 16384, cache: "f16", idle: 10, place: Place::Shared, mtp: false }
    }
}

impl Llama {
    fn set(&mut self, key: &str, v: &str) {
        let path = || (!v.is_empty()).then(|| PathBuf::from(v));
        let word = || v.chars().filter(|c| !c.is_control()).take(80).collect::<String>();
        match key {
            "model_id" => self.id = word(),
            "model_name" => self.name = word(),
            "model_file" => self.file = path(),
            "model_adapter" => self.adapter = path(),
            "model_context" => self.context = v.parse().ok().filter(|n| CONTEXT.contains(n)).unwrap_or(16384),
            "model_cache" => self.cache = CACHES.into_iter().find(|c| *c == v).unwrap_or("f16"),
            "model_idle_minutes" => self.idle = minutes(v),
            "model_place" => self.place = if v == "processor" { Place::Processor } else { Place::Shared },
            "model_draft" => self.mtp = v == "mtp",
            _ => {}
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
    pub llama: Llama,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { choice: Choice::Unset, model: "qwen3:4b".into(), hosts: vec!["127.0.0.1:11434".into()], medium_model: Option::None, large_model: Option::None, medium_idle: 10, large_idle: 10, llama: Llama::default() }
    }
}

impl Settings {
    pub fn path(&self, size: Size) -> Option<&Path> {
        match size {
            Size::Medium => self.medium_model.as_deref(),
            Size::Large => self.large_model.as_deref(),
            Size::Model => self.llama.file.as_deref(),
        }
    }

    pub fn idle(&self, size: Size) -> u64 {
        match size {
            Size::Medium => self.medium_idle,
            Size::Large => self.large_idle,
            Size::Model => self.llama.idle,
        }
    }

    /// The models Striker runs itself that the assistant may use, the default
    /// first; none when the user chose no model. llama.cpp's is among them
    /// only when chosen, and then even before its file is named, so that the
    /// start can say so and nothing else is used in its place.
    pub fn installed(&self) -> Vec<Size> {
        if self.choice == Choice::None {
            return Vec::new();
        }
        let chosen = (self.choice == Choice::Model).then_some(Size::Model);
        chosen.into_iter().chain([Size::Medium, Size::Large].into_iter().filter(|s| self.path(*s).is_some())).collect()
    }

    /// Whether one of these is what was chosen (so a missing model is said,
    /// and Ollama isn't used instead).
    pub fn own(&self) -> bool {
        matches!(self.choice, Choice::Medium | Choice::Large | Choice::Model)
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
        let mut draft = String::new();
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
                            "model" => Choice::Model,
                            _ => Choice::Unset,
                        }
                    }
                    "medium_model" => s.medium_model = (!v.is_empty()).then(|| v.into()),
                    "large_model" => s.large_model = (!v.is_empty()).then(|| v.into()),
                    "medium_idle_minutes" => s.medium_idle = minutes(v),
                    "large_idle_minutes" => s.large_idle = minutes(v),
                    k if k.starts_with("model_") => {
                        if k == "model_draft" {
                            draft = v.into();
                        }
                        s.llama.set(k, v);
                    }
                    _ => {}
                }
            }
        }
        s.llama.tune(&draft);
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

    #[test]
    fn the_model_lines_are_checked_and_old_choices_stay() {
        let dir = std::env::temp_dir().join(format!("forge-engine-model-conf-{}", std::process::id()));
        let file = dir.join("mind.conf");
        std::fs::create_dir_all(&dir).unwrap();
        let read = |text: &str| {
            std::fs::write(&file, text).unwrap();
            Settings::read(&[&file])
        };
        let s = read("assistant=model\nmodel_id=ajax-9b\nmodel_name=Ajax 9B\nmodel_file=/m/a.gguf\nmodel_adapter=/m/l.gguf\nmodel_context=32768\nmodel_cache=q8_0\nmodel_idle_minutes=3\nmodel_place=processor\nmodel_draft=mtp\n");
        assert_eq!((s.choice, s.installed(), s.idle(Size::Model)), (Choice::Model, vec![Size::Model], 3));
        assert_eq!(s.llama, Llama { id: "ajax-9b".into(), name: "Ajax 9B".into(), file: Some("/m/a.gguf".into()), adapter: Some("/m/l.gguf".into()), context: 32768, cache: "q8_0", idle: 3, place: Place::Processor, mtp: true });
        let s = read("model_context=12\nmodel_cache=q2\nmodel_place=cloud\nmodel_draft=yes\nmodel_adapter=\nmodel=llama3\n");
        assert_eq!((s.llama, s.model.as_str()), (Llama::default(), "llama3"));
        // Ajax is drafted for, also where Mettle wrote the lines before; others aren't.
        let s = read("model_cache=f16\nmodel_id=ajax-9b\n").llama;
        assert_eq!((s.cache, s.mtp), ("q8_0", true));
        let s = read("model_id=ajax-9b\nmodel_cache=q4_0\nmodel_draft=off\n").llama;
        assert_eq!((s.cache, s.mtp), ("q4_0", false));
        let s = read("model_id=minicpm5-15b\nmodel_cache=f16\n").llama;
        assert_eq!((s.cache, s.mtp), ("f16", false));
        // A model that only sits there changes nothing for the others.
        let s = read("assistant=medium\nmedium_model=/m\nmodel_file=/m/a.gguf\n");
        assert_eq!(s.installed(), [Size::Medium]);
        assert_eq!(read("assistant=huge\n").choice, Choice::Unset);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
