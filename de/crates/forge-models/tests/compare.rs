// SPDX-License-Identifier: AGPL-3.0-or-later
//! Against what Odysseus' Python answered for the same models and computers
//! (fixtures/odysseus.json). Their sums first, fed the way they feed them, must
//! agree; then ours, where every difference is listed in
//! fixtures/differences.json. FORGE_RECORD=1 writes that list again: read its
//! diff before keeping it.

use std::collections::BTreeMap;

use forge_models::catalog::Entry;
use forge_models::fit::{
    Backend, DESKTOP_MARGIN_GB, Estimate, Fit, Limits, Model, Run, SYSTEM_RAM_GB, estimate, word,
};
use forge_models::kv_cache::CacheType;
use forge_models::profiles::{layers_moved, profiles};
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
struct Fixture {
    models: Vec<Entry>,
    computers: Vec<Computer>,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
struct Computer {
    name: String,
    card: Option<String>,
    backend: String,
    card_gb: f64,
    card_free_gb: f64,
    ram_free_gb: f64,
}

#[derive(Deserialize)]
struct Case {
    computer: String,
    model: String,
    theirs: Option<Theirs>,
    their_profiles: Vec<TheirProfile>,
}

#[derive(Deserialize)]
struct Theirs {
    run_mode: String,
    context: u64,
    required_gb: f64,
    speed_tps: f64,
}

#[derive(Deserialize)]
struct TheirProfile {
    key: String,
    ctx: u64,
    cache_type: String,
    n_cpu_moe: u32,
    est_vram_gb: f64,
}

fn fixture() -> Fixture {
    serde_json::from_str(include_str!("fixtures/odysseus.json")).unwrap()
}

impl Fixture {
    fn of(&self, case: &Case) -> (&Computer, &Entry) {
        (
            self.computers
                .iter()
                .find(|c| c.name == case.computer)
                .unwrap(),
            self.models.iter().find(|m| m.id == case.model).unwrap(),
        )
    }
}

impl Computer {
    fn backend(&self) -> Backend {
        match self.backend.as_str() {
            "cuda" => Backend::Nvidia,
            "rocm" => Backend::Amd,
            _ => Backend::Other,
        }
    }
}

/// Their fit level and run mode as one of our words.
fn their_word(theirs: &Theirs) -> Fit {
    let run = match theirs.run_mode.as_str() {
        "gpu" => Some(Run::Card),
        "cpu_offload" => Some(Run::Shared),
        "cpu_only" => Some(Run::Processor),
        "no_fit" => None,
        other => panic!("unknown run mode {other}"),
    };
    word(run, theirs.speed_tps)
}

fn close(a: f64, b: f64) -> bool {
    (a - b).abs() <= 0.05 * b.abs() + 1e-9
}

fn agrees(ours: &Estimate, theirs: &Theirs) -> bool {
    ours.fit == their_word(theirs)
        && ours.context == theirs.context
        && close(ours.needed_gb, theirs.required_gb)
        && close(ours.tokens_per_second, theirs.speed_tps)
}

/// Where ours departs from their inputs. All off is theirs, all on is ours.
const CHANGES: [&str; 6] = [
    "real file size",
    "1 GB of the card kept free",
    "free card memory",
    "card and RAM add up",
    "2 GB of RAM left free",
    "only caching layers counted",
];
const ALL: [bool; 6] = [true; 6];
const NONE: [bool; 6] = [false; 6];

fn model_with(changes: [bool; 6], entry: &Entry) -> Model {
    let mut model = entry.model();
    if !changes[0] {
        model.file_gb = None;
    }
    if !changes[5] {
        model.kv_layers = None;
        model.state_mb = 0;
    }
    model
}

fn with(changes: [bool; 6], computer: &Computer, entry: &Entry) -> Estimate {
    let [_, margin, free_card, add_up, reserve, _] = changes;
    let mut card = if free_card {
        computer.card_free_gb
    } else {
        computer.card_gb
    };
    if margin {
        card = (card - DESKTOP_MARGIN_GB).max(0.0);
    }
    let ram = (computer.ram_free_gb - if reserve { SYSTEM_RAM_GB } else { 0.0 }).max(0.0);
    let limits = Limits {
        card_gb: card,
        total_gb: if add_up { card + ram } else { ram },
        card_name: computer.card.clone().unwrap_or_default(),
        backend: computer.backend(),
        arm: false,
    };
    estimate(&model_with(changes, entry), entry.quant(), &limits)
}

/// Our profiles with some of their inputs. Without the margin, their 0.4 GB of
/// headroom; the profile rules themselves stay ours.
fn profiles_with(changes: [bool; 6], computer: &Computer, entry: &Entry) -> Vec<String> {
    let [_, margin, free_card, _, reserve, _] = changes;
    let mut card = if free_card {
        computer.card_free_gb
    } else {
        computer.card_gb
    };
    if computer.card.is_some() {
        card = (card - if margin { DESKTOP_MARGIN_GB } else { 0.4 }).max(0.0);
    }
    let ram = (computer.ram_free_gb - if reserve { SYSTEM_RAM_GB } else { 0.0 }).max(0.0);
    profiles(&model_with(changes, entry), entry.quant(), card, ram)
        .iter()
        .map(|p| {
            format!(
                "{} {}/{}/{}{}",
                p.key,
                p.context,
                p.cache_type,
                p.experts_in_ram,
                if p.fits { "" } else { " no room" }
            )
        })
        .collect()
}

/// The changes that, alone or by their absence, move the result.
fn causes<T: PartialEq>(which: &[usize], result: impl Fn([bool; 6]) -> T) -> Vec<String> {
    which
        .iter()
        .filter(|&&i| {
            let mut only = NONE;
            only[i] = true;
            let mut without = ALL;
            without[i] = false;
            result(only) != result(NONE) || result(without) != result(ALL)
        })
        .map(|&i| CHANGES[i].to_string())
        .collect()
}

#[test]
fn their_sums_agree() {
    let f = fixture();
    assert!(f.computers.len() >= 6);
    assert_eq!(f.cases.len(), f.computers.len() * f.models.len());
    for case in &f.cases {
        let (computer, entry) = f.of(case);
        let theirs = case.theirs.as_ref().expect("they always answer");
        let ours = with(NONE, computer, entry);
        assert!(
            agrees(&ours, theirs),
            "{} {}: {ours:?}",
            case.computer,
            case.model
        );
    }
}

/// Their profile sums: at their context and cache type, the same experts in RAM
/// and the same memory on the card. Which context each profile gets is ours.
#[test]
fn their_profile_sums_agree() {
    let f = fixture();
    let mut checked = 0;
    for case in &f.cases {
        let (computer, entry) = f.of(case);
        if computer.card.is_none() {
            assert!(case.their_profiles.is_empty());
            continue;
        }
        // Their 0.4 GB of headroom.
        let card = (computer.card_gb - 0.4).max(1.0);
        let mut changes = NONE;
        changes[0] = true;
        let model = model_with(changes, entry);
        for theirs in &case.their_profiles {
            let cache = match theirs.cache_type.as_str() {
                "q8_0" => CacheType::Q8,
                "q4_0" => CacheType::Q4,
                other => panic!("unknown cache type {other}"),
            };
            let (needed, moved) = layers_moved(&model, entry.quant(), theirs.ctx, cache, card);
            let what = format!("{} {} {}", case.computer, case.model, theirs.key);
            assert_eq!(
                if model.is_moe() { moved } else { 0 },
                theirs.n_cpu_moe,
                "{what}"
            );
            assert!(
                close(needed.min(card), theirs.est_vram_gb),
                "{what}: {needed}"
            );
            checked += 1;
        }
    }
    assert!(checked > 40);
}

#[derive(Serialize, Deserialize, PartialEq, Debug)]
struct Differences {
    /// "computer | model": word, GB needed, tokens/s, context.
    fit: BTreeMap<String, Difference>,
    /// "computer | model": context/cache/experts in RAM for each profile.
    profiles: BTreeMap<String, Difference>,
}

#[derive(Serialize, Deserialize, PartialEq, Debug)]
struct Difference {
    theirs: String,
    ours: String,
    because: Vec<String>,
}

fn said(fit: Fit, needed: f64, tps: f64, context: u64) -> String {
    let fit = serde_json::to_value(fit).unwrap();
    format!(
        "{}, {needed:.1} GB, {tps:.1} t/s, context {context}",
        fit.as_str().unwrap()
    )
}

fn summary(e: &Estimate) -> (Fit, u64, f64, f64) {
    (e.fit, e.context, e.needed_gb, e.tokens_per_second)
}

fn differences() -> Differences {
    let f = fixture();
    let mut all = Differences {
        fit: BTreeMap::new(),
        profiles: BTreeMap::new(),
    };
    for case in &f.cases {
        let (computer, entry) = f.of(case);
        let key = format!("{} | {}", case.computer, case.model);
        let theirs = case.theirs.as_ref().unwrap();
        let ours = with(ALL, computer, entry);
        if !agrees(&ours, theirs) {
            all.fit.insert(
                key.clone(),
                Difference {
                    theirs: said(
                        their_word(theirs),
                        theirs.required_gb,
                        theirs.speed_tps,
                        theirs.context,
                    ),
                    ours: said(
                        ours.fit,
                        ours.needed_gb,
                        ours.tokens_per_second,
                        ours.context,
                    ),
                    because: causes(&[0, 1, 2, 3, 4, 5], |c| summary(&with(c, computer, entry))),
                },
            );
        }

        let mine = profiles_with(ALL, computer, entry);
        let yours: Vec<String> = case
            .their_profiles
            .iter()
            .map(|p| format!("{} {}/{}/{}", p.key, p.ctx, p.cache_type, p.n_cpu_moe))
            .collect();
        if mine != yours {
            let mut because = causes(&[1, 2, 4, 5], |c| profiles_with(c, computer, entry));
            let mut inputs_theirs = NONE;
            inputs_theirs[0] = true;
            if yours.is_empty() {
                because.push("they give none without a card".to_string());
            } else if profiles_with(inputs_theirs, computer, entry) != yours {
                because.push("our profile rules".to_string());
            }
            let yours = if yours.is_empty() {
                "none".to_string()
            } else {
                yours.join(", ")
            };
            all.profiles.insert(
                key,
                Difference {
                    theirs: yours,
                    ours: mine.join(", "),
                    because,
                },
            );
        }
    }
    all
}

#[test]
fn every_difference_is_listed() {
    let found = differences();
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/differences.json"
    );
    if std::env::var_os("FORGE_RECORD").is_some() {
        std::fs::write(path, serde_json::to_string_pretty(&found).unwrap() + "\n").unwrap();
    }
    let listed: Differences =
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    assert_eq!(found, listed);
}
