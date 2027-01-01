// SPDX-License-Identifier: AGPL-3.0-or-later
//! Forge's recommended models: packages/forge-groups/models.json.

use serde::Deserialize;

use crate::fit::Model;
use crate::kv_cache::GB;

#[derive(Debug, Deserialize)]
pub struct Catalog {
    pub default: String,
    pub models: Vec<Entry>,
}

#[derive(Debug, Deserialize)]
pub struct Entry {
    pub id: String,
    pub name: String,
    /// Bytes of all its files.
    pub download: u64,
    #[serde(default)]
    pub files: Vec<File>,
    pub facts: Facts,
}

#[derive(Debug, Deserialize)]
pub struct File {
    pub role: String,
    pub path: String,
}

#[derive(Debug, Deserialize)]
pub struct Facts {
    pub params: u64,
    /// Only a mixture of experts has it: the parameters one token uses.
    #[serde(default)]
    pub active_params: Option<u64>,
    pub context: u64,
    /// Long context is cheap enough to offer all of it (theirs: full_context).
    #[serde(default)]
    pub full_context: bool,
    pub layers: u32,
    #[serde(default)]
    pub kv_values_per_token: Option<u64>,
    /// How many of the layers keep a cache that grows with the context.
    #[serde(default)]
    pub kv_layers: Option<u32>,
    /// What the other layers keep, however long the context.
    #[serde(default)]
    pub state_mb: u32,
}

impl Catalog {
    pub fn parse(text: &str) -> Result<Catalog, String> {
        let catalog: Catalog = serde_json::from_str(text).map_err(|e| e.to_string())?;
        for m in &catalog.models {
            if m.facts.params == 0 || m.facts.context == 0 || m.facts.layers == 0 || m.download == 0
            {
                return Err(format!("{}: a size, context or layer count is zero", m.id));
            }
        }
        Ok(catalog)
    }
}

impl Entry {
    /// The quantisation the model file is in, from its name.
    pub fn quant(&self) -> &str {
        self.files
            .iter()
            .find(|f| f.role == "model")
            .and_then(|f| f.path.strip_suffix(".gguf"))
            .and_then(|stem| stem.rsplit('-').next())
            .unwrap_or("Q4_K_M")
    }

    /// What the sums need, with the real size of the download.
    pub fn model(&self) -> Model {
        Model {
            params: self.facts.params,
            active_params: self.facts.active_params,
            context: self.facts.context,
            full_context: self.facts.full_context,
            layers: self.facts.layers,
            kv_values_per_token: self.facts.kv_values_per_token,
            kv_layers: self.facts.kv_layers,
            state_mb: self.facts.state_mb,
            file_gb: Some(self.download as f64 / GB),
        }
    }
}
