// SPDX-License-Identifier: AGPL-3.0-or-later
// Translated to Rust and changed from Odysseus
// (https://github.com/odysseus-dev/odysseus), services/hwfit/profiles.py at
// commit 2594a672: compute_serve_profiles for a file that is already chosen,
// and _cpu_moe_for_budget. 2027.

//! Quality, Balanced and Speed for one model file.
//!
//! Where this differs from theirs: card and RAM are used together, so a model
//! keeps its context as long as what goes to RAM fits there (theirs shrinks a
//! dense model's until it is all on the card). Quality takes the longest that
//! fits, at most 65536 for a dense model that spills; Balanced aims for 32768
//! and Speed for 8192, which leaves the most layers on the card. 1 GB of the
//! card stays free (theirs 0.4); a computer without a card gets profiles too;
//! for a dense model the layers in RAM are counted. Vision is left out: Mettle
//! loads no image encoder.

use serde::Serialize;

use crate::fit::{Model, tenth};
use crate::kv_cache::CacheType;

#[derive(Clone, Debug, Serialize)]
pub struct Profile {
    pub key: &'static str,
    pub context: u64,
    pub cache_type: &'static str,
    /// Whole layers in RAM, for a dense model. llama.cpp's --fit decides for
    /// itself; this says what to expect.
    pub layers_in_ram: u32,
    /// Layers whose experts are in RAM (--n-cpu-moe), for a mixture of experts.
    pub experts_in_ram: u32,
    pub card_gb: f64,
    pub ram_gb: f64,
    /// False: even at the shortest context there is not enough memory.
    pub fits: bool,
}

/// A dense model that spills into RAM gets no longer context than this (the
/// tested setting for Ajax in their cookbookAjax.js).
const LONGEST_SHARED: u64 = 65_536;

/// GB needed at this context, and how many layers' worth does not go on the
/// card (their _cpu_moe_for_budget).
pub fn layers_moved(
    model: &Model,
    quant: &str,
    context: u64,
    cache: CacheType,
    card_gb: f64,
) -> (f64, u32) {
    let weights = model.weights_gb(quant);
    let layers = model.layers.max(1);
    // 0.6 GB for the buffers llama.cpp needs while it runs.
    let needed = weights + model.context_gb(context, cache) + 0.6;
    let over = (needed - card_gb).max(0.0);
    let moved = if over > 0.0 {
        ((over / (weights / f64::from(layers))).ceil() as u32).min(layers)
    } else {
        0
    };
    (needed, moved)
}

/// `card_gb` is what the model may use of the card (0 without one), `ram_gb`
/// what it may use of RAM.
pub fn profiles(model: &Model, quant: &str, card_gb: f64, ram_gb: f64) -> Vec<Profile> {
    let longest = if model.full_context {
        model.context
    } else {
        model.context.min(131_072)
    };
    let specs = [
        ("quality", CacheType::Q8, longest),
        ("balanced", CacheType::Q4, longest.min(32_768)),
        ("speed", CacheType::Q4, longest.min(8192)),
    ];
    let floor = model.context.min(8192);

    let mut all: Vec<Profile> = Vec::new();
    for (key, cache, mut context) in specs {
        loop {
            let (needed, moved) = layers_moved(model, quant, context, cache, card_gb);
            let (experts, whole) = match (card_gb > 0.0, model.is_moe()) {
                (false, _) => (0, model.layers.max(1)),
                (true, true) => (moved, 0),
                (true, false) => (0, moved),
            };
            let in_card = needed.min(card_gb);
            let in_ram = needed - in_card;
            let room = in_ram <= ram_gb;
            let spills = card_gb > 0.0 && !model.is_moe() && needed > card_gb;
            let too_long = key == "quality" && spills && context > LONGEST_SHARED;
            if (room && !too_long) || context <= floor {
                all.push(Profile {
                    key,
                    context,
                    cache_type: cache.name(),
                    layers_in_ram: whole,
                    experts_in_ram: experts,
                    card_gb: tenth(in_card),
                    ram_gb: tenth(in_ram),
                    fits: room,
                });
                break;
            }
            if context / 2 < floor {
                context = floor;
            } else {
                context /= 2;
            }
        }
    }

    let mut seen = Vec::new();
    all.retain(|p| {
        let what = (p.cache_type, p.context, p.experts_in_ram, p.layers_in_ram);
        let new = !seen.contains(&what);
        seen.push(what);
        new
    });
    all
}
