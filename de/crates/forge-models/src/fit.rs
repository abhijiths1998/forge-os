// SPDX-License-Identifier: AGPL-3.0-or-later
// Translated to Rust and changed from Odysseus
// (https://github.com/odysseus-dev/odysseus), services/hwfit/fit.py and
// services/hwfit/models.py at commit 2594a672: analyze_model, _try_quant_at,
// _estimate_speed, estimate_memory_gb, GPU_BANDWIDTH and the quantisation
// tables, for one card and llama.cpp. 2027.

//! Whether a model fits, how it runs and about how fast.
//!
//! Where this differs from theirs:
//! - the real size of the download is used where there is one;
//! - 1 GB of the card is left to the desktop, and 2 GB of RAM;
//! - layers that keep no growing cache are not counted in the context;
//! - card and RAM add up (theirs asks a shared model to fit in RAM alone);
//! - one word says how it runs, instead of their fit levels and scores.

use serde::Serialize;

use crate::kv_cache::{CacheType, GB, bytes_per_token, cached_values};

/// Left on the card for the desktop.
pub const DESKTOP_MARGIN_GB: f64 = 1.0;
/// RAM left to the system and the desktop, so a model does not push them into
/// swap: taken off all the RAM.
pub const SYSTEM_RAM_GB: f64 = 2.0;
/// Taken off the free RAM, from which what runs already has its part.
pub const FREE_RAM_MARGIN_GB: f64 = 0.5;
/// The context the estimate is made for.
pub const CONTEXT: u64 = 8192;
/// From this many tokens a second a model that is not all on the card still
/// runs well.
const WELL_TPS: f64 = 12.0;

#[derive(Debug, Clone)]
pub struct Model {
    pub params: u64,
    pub active_params: Option<u64>,
    pub context: u64,
    pub full_context: bool,
    pub layers: u32,
    pub kv_values_per_token: Option<u64>,
    pub kv_layers: Option<u32>,
    pub state_mb: u32,
    /// Size of the file, if known. Else it is estimated from `params`.
    pub file_gb: Option<f64>,
}

impl Model {
    pub fn params_b(&self) -> f64 {
        self.params as f64 / 1e9
    }

    pub fn is_moe(&self) -> bool {
        self.active_params.is_some_and(|p| p > 0)
    }

    pub fn active_params_b(&self) -> f64 {
        match self.active_params {
            Some(p) if p > 0 => p as f64 / 1e9,
            _ => self.params_b(),
        }
    }

    pub fn weights_gb(&self, quant: &str) -> f64 {
        match self.file_gb {
            Some(gb) if gb > 0.0 => gb,
            _ => self.params_b() * bytes_per_param_on_disk(quant),
        }
    }

    pub fn context_gb(&self, context: u64, cache: CacheType) -> f64 {
        let values = cached_values(self.kv_values_per_token, self.layers, self.kv_layers);
        let per_token = bytes_per_token(values, self.active_params_b(), cache);
        per_token * context as f64 / GB + f64::from(self.state_mb) / 1024.0
    }
}

/// Their QUANT_BPP, GGUF rows.
fn bytes_per_param_on_disk(quant: &str) -> f64 {
    match quant {
        "F32" => 4.0,
        "F16" | "BF16" => 2.0,
        "Q8_0" => 1.05,
        "Q6_K" => 0.80,
        "Q5_K_M" => 0.68,
        "Q3_K_M" => 0.48,
        "Q2_K" => 0.37,
        _ => 0.58,
    }
}

/// Their QUANT_BYTES_PER_PARAM: what is read for each token.
fn bytes_per_param_read(quant: &str) -> f64 {
    match quant {
        "F16" | "BF16" => 2.0,
        "Q8_0" => 1.0,
        "Q6_K" => 0.75,
        "Q5_K_M" => 0.625,
        "Q3_K_M" => 0.375,
        "Q2_K" => 0.25,
        _ => 0.5,
    }
}

/// Their QUANT_SPEED_MULT.
fn speed_multiplier(quant: &str) -> f64 {
    match quant {
        "F16" | "BF16" => 0.6,
        "Q8_0" => 0.8,
        "Q6_K" => 0.95,
        "Q4_K_M" | "Q4_0" => 1.15,
        "Q3_K_M" => 1.25,
        "Q2_K" => 1.35,
        _ => 1.0,
    }
}

/// Memory bandwidth in GB/s by the card's name. The first name that is part of
/// the card's wins, so a longer name comes before the shorter one inside it.
#[rustfmt::skip]
const BANDWIDTH: &[(&str, f64)] = &[
    ("4070 ti super", 672.0), ("4080 super", 736.0), ("4070 super", 504.0), ("2080 super", 496.0),
    ("2070 super", 448.0), ("2060 super", 448.0), ("1660 super", 336.0), ("1650 super", 192.0),
    ("5070 ti", 896.0), ("5060 ti", 448.0), ("4070 ti", 504.0), ("4060 ti", 288.0), ("3090 ti", 1008.0),
    ("3080 ti", 912.0), ("3070 ti", 608.0), ("3060 ti", 448.0), ("3050 ti", 192.0), ("2080 ti", 616.0),
    ("1660 ti", 288.0), ("7900 xtx", 960.0), ("7900 gre", 576.0), ("7900 xt", 800.0), ("h100 sxm", 3350.0),
    ("a100 sxm", 2039.0), ("v100 sxm", 900.0), ("9070 xt", 624.0), ("9060 xt", 322.0), ("7800 xt", 624.0),
    ("7700 xt", 432.0), ("6950 xt", 576.0), ("6900 xt", 512.0), ("6800 xt", 512.0), ("6700 xt", 384.0),
    ("6600 xt", 256.0), ("mi300x", 5300.0), ("mi250x", 3277.0), ("5090", 1792.0), ("5080", 960.0),
    ("5070", 672.0), ("5060", 256.0), ("4090", 1008.0), ("4080", 717.0), ("4070", 504.0), ("4060", 272.0),
    ("3090", 936.0), ("3080", 760.0), ("3070", 448.0), ("3060", 360.0), ("3050", 224.0), ("2080", 448.0),
    ("2070", 448.0), ("2060", 336.0), ("1660", 192.0), ("1650", 128.0), ("h100", 2039.0), ("h200", 4800.0),
    ("a100", 1555.0), ("l40s", 864.0), ("a10g", 600.0), ("v100", 897.0), ("a6000", 768.0), ("a5000", 768.0),
    ("a4000", 448.0), ("7600", 288.0), ("6800", 512.0), ("6600", 224.0), ("mi300", 5300.0),
    ("mi250", 3277.0), ("mi210", 1638.0), ("mi100", 1229.0), ("9070", 488.0), ("9060", 322.0),
    ("gb10", 273.0), ("l40", 864.0), ("a10", 600.0), ("l4", 300.0), ("t4", 320.0),
];

pub fn bandwidth(card_name: &str) -> Option<f64> {
    let name = card_name.to_lowercase();
    BANDWIDTH
        .iter()
        .find(|(key, _)| name.contains(key))
        .map(|&(_, gb)| gb)
}

/// What a card does when its name says nothing (their FALLBACK_K).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Backend {
    Nvidia,
    Amd,
    /// A card their table has nothing for.
    Other,
}

/// The memory a model may use.
#[derive(Clone, Debug)]
pub struct Limits {
    /// On the card; 0 without one.
    pub card_gb: f64,
    /// For a model that does not go on the card alone, card and RAM together.
    pub total_gb: f64,
    pub card_name: String,
    pub backend: Backend,
    pub arm: bool,
}

impl Limits {
    /// This computer: 1 GB of the card stays free, the rest of the model goes
    /// into RAM.
    pub fn shared(card: Option<(&str, Backend, f64)>, ram_gb: f64, arm: bool) -> Limits {
        let (card_name, backend, card_gb) = card.unwrap_or(("", Backend::Other, 0.0));
        let card_gb = (card_gb - DESKTOP_MARGIN_GB).max(0.0);
        Limits {
            card_gb,
            total_gb: card_gb + ram_gb.max(0.0),
            card_name: card_name.into(),
            backend,
            arm,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Fit {
    RunsFast,
    RunsWell,
    RunsSlowly,
    TooBig,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Run {
    Card,
    Shared,
    Processor,
}

#[derive(Clone, Debug, Serialize)]
pub struct Estimate {
    pub fit: Fit,
    /// None when it is too big.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub run: Option<Run>,
    pub context: u64,
    pub needed_gb: f64,
    pub card_gb: f64,
    pub ram_gb: f64,
    pub tokens_per_second: f64,
    /// "estimate": the window will show measured speeds too.
    pub speed_is: &'static str,
}

fn memory_gb(model: &Model, quant: &str, context: u64) -> f64 {
    model.weights_gb(quant) + model.context_gb(context, CacheType::F16) + 0.5
}

/// The way to run it and the context it gets: the asked one, else halved down
/// to 1024.
fn place(model: &Model, quant: &str, context: u64, limits: &Limits) -> Option<(Run, u64, f64)> {
    let mut context = context;
    let mut first = true;
    while first || context >= 1024 {
        let needed = memory_gb(model, quant, context);
        if limits.card_gb > 0.0 && needed <= limits.card_gb {
            return Some((Run::Card, context, needed));
        }
        if needed <= limits.total_gb {
            let run = if limits.card_gb > 0.0 {
                Run::Shared
            } else {
                Run::Processor
            };
            return Some((run, context, needed));
        }
        context /= 2;
        first = false;
    }
    None
}

fn speed(model: &Model, quant: &str, run: Run, limits: &Limits, needed: f64) -> f64 {
    let params = model.active_params_b();
    let moe = if model.is_moe() { 0.8 } else { 1.0 };
    if params <= 0.0 {
        return 0.0;
    }
    if run != Run::Processor
        && let Some(card) = bandwidth(&limits.card_name)
    {
        let read = params * bytes_per_param_read(quant);
        if run == Run::Card {
            return card / read * 0.55 * moe;
        }
        // The part in RAM is slow, and the more there is the more it counts.
        let mut in_ram = ((needed - limits.card_gb) / needed).clamp(0.0, 1.0);
        if in_ram <= 0.0 {
            in_ram = 0.5;
        }
        let blend = 1.0 / (in_ram / 55.0 + (1.0 - in_ram) / card);
        return blend / read * 0.55 * moe;
    }
    let k = match (run, limits.backend) {
        (Run::Processor, _) if limits.arm => 90.0,
        (Run::Processor, _) => 70.0,
        (_, Backend::Nvidia) => 220.0,
        (_, Backend::Amd) => 180.0,
        (_, Backend::Other) => 70.0,
    };
    k / params * speed_multiplier(quant)
}

pub fn word(run: Option<Run>, tps: f64) -> Fit {
    match run {
        None => Fit::TooBig,
        Some(Run::Card) => Fit::RunsFast,
        Some(_) if tps >= WELL_TPS => Fit::RunsWell,
        Some(_) => Fit::RunsSlowly,
    }
}

pub fn estimate(model: &Model, quant: &str, limits: &Limits) -> Estimate {
    let context = model.context.min(CONTEXT);
    let Some((run, context, needed)) = place(model, quant, context, limits) else {
        return Estimate {
            fit: Fit::TooBig,
            run: None,
            context,
            needed_gb: tenth(memory_gb(model, quant, context)),
            card_gb: 0.0,
            ram_gb: 0.0,
            tokens_per_second: 0.0,
            speed_is: "estimate",
        };
    };
    let tps = tenth(speed(model, quant, run, limits, needed));
    let card = needed.min(limits.card_gb);
    Estimate {
        fit: word(Some(run), tps),
        run: Some(run),
        context,
        needed_gb: tenth(needed),
        card_gb: tenth(card),
        ram_gb: tenth(needed - card),
        tokens_per_second: tps,
        speed_is: "estimate",
    }
}

pub fn tenth(x: f64) -> f64 {
    (x * 10.0).round() / 10.0
}
