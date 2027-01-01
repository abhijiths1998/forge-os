// SPDX-License-Identifier: AGPL-3.0-or-later
// Translated to Rust and changed from Odysseus
// (https://github.com/odysseus-dev/odysseus), services/hwfit/fit.py at commit
// 2594a672: _quality_score, _speed_score, _fit_score, _context_score and the
// "general" weights, with QUANT_QUALITY_PENALTY from models.py. 2027.

//! One number to sort by: quality by size, speed, fit and context.
//!
//! Where this differs from theirs: no bonus for the name of a model's maker or
//! family, and no weights by use.

use crate::fit::{Estimate, Limits, Model, Run, tenth};

/// Their weights for general use: quality, speed, fit, context.
const WEIGHTS: (f64, f64, f64, f64) = (0.45, 0.30, 0.15, 0.10);
/// Tokens a second that count as full marks, and the context.
const SPEED_TARGET: f64 = 40.0;
const CONTEXT_TARGET: u64 = 4096;

fn quality(params_b: f64, quant: &str) -> f64 {
    let size: f64 = match params_b {
        p if p < 1.0 => 30.0,
        p if p < 3.0 => 45.0,
        p if p < 7.0 => 60.0,
        p if p < 10.0 => 75.0,
        p if p < 20.0 => 82.0,
        p if p < 40.0 => 89.0,
        _ => 95.0,
    };
    let penalty = match quant {
        "Q6_K" => 1.0,
        "Q5_K_M" | "Q5_K_S" => 2.0,
        "Q4_K_M" | "Q4_K_S" | "Q4_K_L" | "Q4_0" | "IQ4_XS" | "IQ4_NL" => 5.0,
        "Q3_K_L" | "Q3_K_M" => 8.0,
        _ => 0.0,
    };
    (size - penalty).clamp(0.0, 100.0)
}

fn fit(needed: f64, available: f64) -> f64 {
    if available <= 0.0 || needed > available {
        return 0.0;
    }
    match needed / available {
        r if r <= 0.5 => 60.0 + r / 0.5 * 40.0,
        r if r <= 0.8 => 100.0,
        r if r <= 0.9 => 70.0,
        _ => 50.0,
    }
}

pub fn score(model: &Model, quant: &str, estimate: &Estimate, limits: &Limits) -> f64 {
    let Some(run) = estimate.run else { return 0.0 };
    let budget = if run == Run::Card {
        limits.card_gb
    } else {
        limits.total_gb
    };
    let speed = (estimate.tokens_per_second / SPEED_TARGET * 100.0).clamp(0.0, 100.0);
    let context = match model.context {
        c if c >= CONTEXT_TARGET => 100.0,
        c if c >= CONTEXT_TARGET / 2 => 70.0,
        _ => 30.0,
    };
    let (q, s, f, c) = WEIGHTS;
    tenth(
        quality(model.params_b(), quant) * q
            + speed * s
            + fit(estimate.needed_gb, budget) * f
            + context * c,
    )
}
