// SPDX-License-Identifier: AGPL-3.0-or-later
//! Which models fit this computer, how they would run and about how fast.
//! Mettle shows it. See CREDITS.md for where the sums come from.

pub mod catalog;
pub mod fit;
pub mod hardware;
pub mod kv_cache;
pub mod library;
pub mod profiles;
pub mod score;

use serde::Serialize;

use catalog::Catalog;
use fit::{Estimate, FREE_RAM_MARGIN_GB, Fit, Limits, SYSTEM_RAM_GB, estimate};
use hardware::{Card, Computer};
use library::{Library, RowReport};
use profiles::{Profile, profiles};

/// Raised when a field changes its name or meaning.
pub const VERSION: u32 = 1;

#[derive(Debug, Serialize)]
pub struct Report {
    pub version: u32,
    pub default: String,
    pub computer: Computer,
    /// The card the estimates count on; null without one, or when left out.
    pub card: Option<String>,
    pub models: Vec<ModelReport>,
    /// Every model of library.json.
    pub library: Vec<RowReport>,
}

#[derive(Debug, Serialize)]
pub struct ModelReport {
    pub id: String,
    pub name: String,
    pub download_bytes: u64,
    pub params: u64,
    pub quant: String,
    pub context: u64,
    /// As in the table of all models.
    pub score: f64,
    /// From all of this computer's memory: does it fit here at all?
    pub at_best: Estimate,
    /// From the memory free right now.
    pub now: Estimate,
    /// "now", or "at_best" when it does not fit right now.
    pub profiles_from: &'static str,
    pub profiles: Vec<Profile>,
}

pub fn report(catalog: &Catalog, library: &Library, computer: Computer, use_card: bool) -> Report {
    let card: Option<&Card> = computer.card().filter(|_| use_card);
    let arm = cfg!(target_arch = "aarch64");
    let limits = |card_gb: fn(&Card) -> Option<f64>, ram_gb: f64| {
        Limits::shared(
            card.map(|c| (c.name.as_str(), c.backend, card_gb(c).unwrap_or(0.0))),
            ram_gb,
            arm,
        )
    };
    let best = limits(|c| c.total_gb, computer.ram_gb - SYSTEM_RAM_GB);
    let now = limits(
        |c| c.free_gb.or(c.total_gb),
        (computer.ram_free_gb - FREE_RAM_MARGIN_GB).min(computer.ram_gb - SYSTEM_RAM_GB),
    );

    let models = catalog
        .models
        .iter()
        .map(|entry| {
            let model = entry.model();
            let quant = entry.quant();
            let at_best = estimate(&model, quant, &best);
            let right_now = estimate(&model, quant, &now);
            let (profiles_from, from) = if right_now.fit == Fit::TooBig {
                ("at_best", &best)
            } else {
                ("now", &now)
            };
            ModelReport {
                id: entry.id.clone(),
                name: entry.name.clone(),
                download_bytes: entry.download,
                params: model.params,
                quant: quant.into(),
                context: model.context,
                score: score::score(&model, quant, &at_best, &best),
                at_best,
                now: right_now,
                profiles_from,
                profiles: profiles(&model, quant, from.card_gb, from.total_gb - from.card_gb),
            }
        })
        .collect();

    let library = library.report(&best, &now);
    Report {
        library,
        version: VERSION,
        default: catalog.default.clone(),
        card: card.map(|c| c.name.clone()),
        computer,
        models,
    }
}
