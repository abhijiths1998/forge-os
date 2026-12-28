//! The conversations, one file each in ~/.local/share/striker/chats, readable
//! by the user alone.

use std::{
    os::unix::fs::DirBuilderExt,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};

use serde::{Deserialize, Serialize};

use crate::{access::write_private, engine::Card};

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Attached {
    pub name: String,
    pub text: String,
}

/// A tool call as the model made it.
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Call {
    pub id: String,
    pub name: String,
    pub arguments: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum Item {
    User {
        text: String,
        #[serde(default)]
        files: Vec<Attached>,
    },
    Assistant {
        text: String,
        #[serde(default)]
        calls: Vec<Call>,
    },
    /// What a tool gave back; `label` is what the window shows of it.
    Tool {
        id: String,
        name: String,
        content: String,
        #[serde(default)]
        label: String,
    },
    Card {
        card: Box<Card>,
    },
    /// "info", "ask", "warn", "error" or "setup": shown, never sent to the
    /// model.
    Note {
        note: String,
        text: String,
    },
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Chat {
    pub id: String,
    pub title: String,
    pub updated: u64,
    #[serde(default = "yes")]
    pub keep: bool,
    /// It holds text from files or elsewhere: every action needs a click.
    #[serde(default)]
    pub tainted: bool,
    /// "medium" or "large", once the user picked.
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default)]
    pub items: Vec<Item>,
}

fn yes() -> bool {
    true
}

pub fn seconds() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

impl Chat {
    pub fn new(keep: bool) -> Self {
        let nanos = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_nanos());
        Chat { id: format!("{nanos}-{}", std::process::id()), title: String::new(), updated: seconds(), keep, tainted: false, model: None, items: Vec::new() }
    }

    fn holds(&self, words: &str) -> bool {
        let has = |t: &str| t.to_lowercase().contains(words);
        has(&self.title)
            || self.items.iter().any(|i| match i {
                Item::User { text, .. } | Item::Assistant { text, .. } => has(text),
                _ => false,
            })
    }
}

pub struct Store(PathBuf);

impl Store {
    pub fn new(dir: &Path) -> Self {
        Store(dir.to_path_buf())
    }

    fn file(&self, id: &str) -> Option<PathBuf> {
        (!id.is_empty() && id.chars().all(|c| c.is_ascii_digit() || c == '-')).then(|| self.0.join(format!("{id}.json")))
    }

    /// Written if it is to be kept and has something in it; else removed.
    pub fn save(&self, chat: &Chat) -> Result<(), String> {
        let file = self.file(&chat.id).ok_or("bad conversation")?;
        if !chat.keep || chat.items.is_empty() {
            let _ = std::fs::remove_file(file);
            return Ok(());
        }
        std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&self.0).map_err(|e| e.to_string())?;
        write_private(&file, serde_json::to_string(chat).map_err(|e| e.to_string())?.as_bytes()).map_err(|e| format!("I couldn't save the conversation: {e}"))
    }

    pub fn load(&self, id: &str) -> Option<Chat> {
        serde_json::from_str(&std::fs::read_to_string(self.file(id)?).ok()?).ok()
    }

    pub fn delete(&self, id: &str) {
        if let Some(f) = self.file(id) {
            let _ = std::fs::remove_file(f);
        }
    }

    /// (id, title, updated), newest first, of those that hold the words.
    pub fn list(&self, words: &str) -> Vec<(String, String, u64)> {
        let words = words.trim().to_lowercase();
        let mut out: Vec<_> = std::fs::read_dir(&self.0)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|e| self.load(e.file_name().to_str()?.strip_suffix(".json")?))
            .filter(|c| words.is_empty() || c.holds(&words))
            .map(|c| (c.id, c.title, c.updated))
            .collect();
        out.sort_by(|a, b| b.2.cmp(&a.2).then_with(|| b.0.cmp(&a.0)));
        out
    }
}
