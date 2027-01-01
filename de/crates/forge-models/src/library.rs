// SPDX-License-Identifier: AGPL-3.0-or-later
//! The table of all models: packages/forge-groups/library.json, made by
//! refresh-library from Hugging Face's API.

use serde::{Deserialize, Serialize};

use crate::fit::{Estimate, Limits, Model, estimate};
use crate::kv_cache::GB;
use crate::score::score;

#[derive(Debug, Default, Deserialize)]
pub struct Library {
    pub models: Vec<Row>,
}

/// One row, as the file has it. What the API does not give (the layout of the
/// context) is estimated from the parameters.
#[derive(Debug, Deserialize)]
pub struct Row {
    pub id: String,
    pub name: String,
    pub maker: String,
    pub repo: String,
    pub quant: String,
    pub license: String,
    pub params: u64,
    #[serde(default)]
    pub active_params: Option<u64>,
    pub context: u64,
    #[serde(default)]
    pub date: String,
    #[serde(default)]
    pub uses: Vec<String>,
    pub files: Vec<File>,
}

#[derive(Debug, Deserialize)]
pub struct File {
    pub size: u64,
}

#[derive(Debug, Serialize)]
pub struct RowReport {
    pub id: String,
    pub name: String,
    pub maker: String,
    pub repo: String,
    pub quant: String,
    pub license: String,
    pub params: u64,
    pub context: u64,
    pub date: String,
    pub uses: Vec<String>,
    pub download_bytes: u64,
    /// From all of this computer's memory. The memory and speed are
    /// estimates.
    pub at_best: Estimate,
    /// From the memory free right now.
    pub now: Estimate,
    /// 0 to 100; 0 when it is too big.
    pub score: f64,
}

impl Library {
    pub fn parse(text: &str) -> Result<Library, String> {
        let library: Library = serde_json::from_str(text).map_err(|e| e.to_string())?;
        // A row that makes no sense is left out; the rest still show.
        Ok(Library {
            models: library
                .models
                .into_iter()
                .filter(|m| m.params > 0 && m.context > 0 && m.files.iter().any(|f| f.size > 0))
                .collect(),
        })
    }

    pub fn report(&self, best: &Limits, now: &Limits) -> Vec<RowReport> {
        self.models
            .iter()
            .map(|row| {
                let bytes = row.files.iter().map(|f| f.size).sum::<u64>();
                let model = Model {
                    params: row.params,
                    active_params: row.active_params,
                    context: row.context,
                    full_context: false,
                    // Only the profiles and a known cache layout use layers.
                    layers: 0,
                    kv_values_per_token: None,
                    kv_layers: None,
                    state_mb: 0,
                    file_gb: Some(bytes as f64 / GB),
                };
                let at_best = estimate(&model, &row.quant, best);
                RowReport {
                    score: score(&model, &row.quant, &at_best, best),
                    now: estimate(&model, &row.quant, now),
                    at_best,
                    id: row.id.clone(),
                    name: row.name.clone(),
                    maker: row.maker.clone(),
                    repo: row.repo.clone(),
                    quant: row.quant.clone(),
                    license: row.license.clone(),
                    params: row.params,
                    context: row.context,
                    date: row.date.clone(),
                    uses: row.uses.clone(),
                    download_bytes: bytes,
                }
            })
            .collect()
    }
}
