//! The unprivileged helper the screens ask: what is on this computer, and what
//! would a choice do. It never writes to a disk.
//!
//! `crucible-core probe`: the disks and the rest of the first screen.
//! `crucible-core plan`: {"choice":…, "ntfs":[…]} on stdin, plan and words out.

use std::io::Read;
use std::path::Path;

use serde_json::{Value, json};

use crucible_core::choice::{Choice, KEYBOARDS, LANGUAGES};
use crucible_core::disk::{Excluded, exclusion};
use crucible_core::facts::Ntfs;
use crucible_core::runner::SystemRunner;
use crucible_core::system::{LiveSystem, System};
use crucible_core::{MIN_BESIDE, MIN_DISK, groups, plan, size_text, summary};

fn probe() -> Result<Value, String> {
    let m = LiveSystem::default().machine(&mut SystemRunner, false)?;
    let disks: Vec<Value> = m
        .disks
        .iter()
        .map(|d| {
            let why = exclusion(d, &m.disks, &m.medium);
            json!({
                "id": d.id(), "name": d.name(), "size": d.size, "size_text": size_text(d.size), "table": d.table,
                "usb": d.tran == "usb", "removable": d.removable,
                "excluded": why, "why": why.map(Excluded::words),
                "parts": d.parts.iter().map(|p| json!({
                    "path": p.path, "size": p.size, "size_text": size_text(p.size), "fstype": p.fstype,
                    "label": crucible_core::clean(&p.label, 30), "esp": p.is_esp(), "container": p.is_container(),
                })).collect::<Vec<_>>(),
                "empty": d.parts.is_empty() && d.fstype.is_empty(),
            })
        })
        .collect();
    let memory = std::fs::read_to_string("/proc/meminfo")
        .unwrap_or_default()
        .lines()
        .find_map(|l| l.strip_prefix("MemTotal:")?.split_whitespace().next()?.parse::<u64>().ok())
        .unwrap_or(0)
        * 1024;
    Ok(json!({
        "firmware": m.firmware, "disks": disks, "memory": memory,
        "secure_boot": (m.firmware.is_uefi() && m.secure_boot).then_some(plan::SECURE_BOOT), "taken": m.taken,
        "languages": LANGUAGES.iter().map(|(id, name)| json!({"id": id, "name": name})).collect::<Vec<_>>(),
        "keyboards": KEYBOARDS.iter().map(|k| json!({"layout": k.0, "variant": k.1, "name": k.3})).collect::<Vec<_>>(),
        "min_disk": MIN_DISK, "min_beside": MIN_BESIDE,
    }))
}

#[derive(serde::Deserialize)]
struct Ask {
    choice: Choice,
    #[serde(default)]
    ntfs: Vec<Ntfs>,
}

fn make_plan() -> Result<Value, String> {
    let mut text = String::new();
    std::io::stdin().read_to_string(&mut text).map_err(|e| e.to_string())?;
    let ask: Ask = serde_json::from_str(&text).map_err(|e| format!("The choices could not be read: {e}"))?;
    let mut machine = LiveSystem::default().machine(&mut SystemRunner, false)?;
    machine.ntfs = ask.ntfs;
    let plan = plan::build(&ask.choice, &machine)?;
    // The live system's list is the copied system's: crucible-run reads that one.
    let chosen = groups::chosen(Path::new("/"), &plan.choice.groups).map_err(|e| format!("Setup can't go ahead: {e}."))?;
    let mut summary = summary::summary(&plan);
    if Path::new("/").join(groups::FILE).is_file() {
        summary.facts.push(summary::programs(&chosen));
    }
    Ok(json!({"summary": summary, "plan": plan}))
}

fn main() {
    let result = match std::env::args().nth(1).as_deref() {
        Some("probe") => probe(),
        Some("plan") => make_plan(),
        _ => Err("usage: crucible-core probe|plan".into()),
    };
    match result {
        Ok(v) => println!("{v}"),
        Err(e) => {
            println!("{}", json!({"error": e}));
            std::process::exit(1);
        }
    }
}
