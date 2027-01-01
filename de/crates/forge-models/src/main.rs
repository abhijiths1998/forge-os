// SPDX-License-Identifier: AGPL-3.0-or-later
//! `forge-models fit`: which models fit this computer.

use std::io::Write;
use std::path::PathBuf;
use std::process::ExitCode;

use forge_models::catalog::Catalog;
use forge_models::fit::{Estimate, Fit, Run};
use forge_models::hardware::{Computer, Sources};
use forge_models::library::Library;
use forge_models::{Report, report};

const USAGE: &str = "Usage: forge-models fit [--json] [--no-card] [--list FILE] [--library FILE]";
const LIST: &str = "/usr/share/forge/models.json";
const LIBRARY: &str = "/usr/share/forge/library.json";

fn main() -> ExitCode {
    match run(std::env::args_os().skip(1).collect()) {
        Ok(text) => {
            // A reader that stops early, such as head, is not an error.
            let _ = std::io::stdout().write_all(text.as_bytes());
            ExitCode::SUCCESS
        }
        Err(message) => {
            eprintln!("forge-models: {message}");
            ExitCode::FAILURE
        }
    }
}

fn run(args: Vec<std::ffi::OsString>) -> Result<String, String> {
    let mut args = args.into_iter();
    match args.next() {
        Some(a) if a == "fit" => {}
        Some(a) if a == "--help" || a == "-h" => return Ok(format!("{USAGE}\n")),
        _ => return Err(USAGE.into()),
    }
    let (mut json, mut use_card) = (false, true);
    let mut list = std::env::var_os("FORGE_MODELS")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);
    let mut library = std::env::var_os("FORGE_LIBRARY")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from);
    while let Some(a) = args.next() {
        match a.to_str() {
            Some("--json") => json = true,
            Some("--no-card") => use_card = false,
            Some("--list") => list = Some(args.next().ok_or("--list needs a file")?.into()),
            Some("--library") => library = Some(args.next().ok_or("--library needs a file")?.into()),
            _ => return Err(format!("unknown argument {a:?}\n{USAGE}")),
        }
    }
    let list = list.unwrap_or_else(|| LIST.into());
    let text = std::fs::read_to_string(&list).map_err(|e| format!("{}: {e}", list.display()))?;
    let catalog = Catalog::parse(&text).map_err(|e| format!("{}: {e}", list.display()))?;
    let library = read_library(library)?;
    let computer = Computer::probe(&Sources::from_env())?;
    let report = report(&catalog, &library, computer, use_card);
    if json {
        serde_json::to_string_pretty(&report)
            .map(|s| s + "\n")
            .map_err(|e| e.to_string())
    } else {
        Ok(table(&report))
    }
}

/// The table of all models. Without the installed file there is none.
fn read_library(named: Option<PathBuf>) -> Result<Library, String> {
    let path = match &named {
        Some(path) => path.clone(),
        None if !std::path::Path::new(LIBRARY).is_file() => return Ok(Library::default()),
        None => LIBRARY.into(),
    };
    let text = std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    Library::parse(&text).map_err(|e| format!("{}: {e}", path.display()))
}

fn word(e: &Estimate) -> &'static str {
    match e.fit {
        Fit::RunsFast => "runs fast",
        Fit::RunsWell => "runs well",
        Fit::RunsSlowly => "runs slowly",
        Fit::TooBig => "too big",
    }
}

fn table(r: &Report) -> String {
    let c = &r.computer;
    let mut out = format!(
        "{}, {} threads\nRAM: {:.1} GB, {:.1} GB free\n",
        c.cpu, c.threads, c.ram_gb, c.ram_free_gb
    );
    for card in &c.cards {
        let gb = |v: Option<f64>| v.map_or("?".into(), |v| format!("{v:.1}"));
        let left_out = if r.card.as_ref() == Some(&card.name) {
            ""
        } else {
            " (not used)"
        };
        out += &format!(
            "Card: {}, {} GB, {} GB free{left_out}\n",
            card.name,
            gb(card.total_gb),
            gb(card.free_gb)
        );
    }
    for note in &c.notes {
        out += &format!("{note}\n");
    }
    out += &format!(
        "\n{:<16} {:<12} {:<10} {:>7} {:>6} {:>8}  {}\n",
        "Model", "Now", "On", "Card GB", "RAM GB", "Tokens/s", "At best"
    );
    for m in &r.models {
        let e = &m.now;
        let on = match e.run {
            Some(Run::Card) => "card",
            Some(Run::Shared) => "card + RAM",
            Some(Run::Processor) => "processor",
            None => "-",
        };
        let speed = if e.run.is_some() {
            format!("~{:.1}", e.tokens_per_second)
        } else {
            "-".into()
        };
        out += &format!(
            "{:<16} {:<12} {:<10} {:>7.1} {:>6.1} {:>8}  {}\n",
            m.name,
            word(e),
            on,
            e.card_gb,
            e.ram_gb,
            speed,
            word(&m.at_best)
        );
    }
    if !r.library.is_empty() {
        out += &format!("{} more models are listed with --json.\n", r.library.len());
    }
    out + "Speeds are estimates.\n"
}
