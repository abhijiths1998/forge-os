//! Is the backup whole? Every pack is read and hashed; in a damaged one each
//! piece is tried on its own, so only the files that use a bad piece are named.
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::Arc;

use rustic_core::repofile::IndexFile;
use rustic_core::{DataId, OpenStatus, RepairIndexOptions, Repository};
use serde::Serialize;

use crate::backup::{Control, Progress};
use crate::store::{self, Store};

#[derive(Debug, Default, Serialize)]
pub struct Report {
    pub ok: bool,
    pub packs: u64,
    pub damaged_packs: u64,
    /// Files (and folders) that cannot be restored whole, by version.
    pub damaged: Vec<String>,
    pub notes: Vec<String>,
}

/// `repair`: move damaged packs aside and rebuild the index without them, so
/// that the next backup stores those files again.
pub fn check(set: &Path, repair: bool, control: Arc<Control>, progress: &mut dyn FnMut(&Progress)) -> Result<Report, String> {
    let store = Store::existing(set, control.clone())?;
    let _lock = store::lock(set)?;
    let mut report = Report { notes: store::heal(set), ..Report::default() };
    let repo = store::open(store.clone()).map_err(|e| store.say(e))?;
    let unreadable = std::fs::read_dir(set.join("index"))
        .and_then(|d| d.map(|e| e.map(|e| e.path())).collect::<std::io::Result<Vec<_>>>())
        .map_err(|e| format!("the index cannot be listed: {e}"))?
        .iter()
        .filter(|p| !store::intact(p))
        .count();
    if unreadable > 0 {
        report.notes.push(format!("{unreadable} damaged index file(s) with no good second copy: the index is rebuilt from the packs."));
        for e in std::fs::read_dir(set.join("index")).map_err(|e| e.to_string())? {
            let e = e.map_err(|e| e.to_string())?;
            if !store::intact(&e.path()) {
                let _ = set_aside(set, &e.path());
            }
        }
        repo.repair_index(&RepairIndexOptions::default(), false).map_err(|e| store.say(e))?;
    }

    let mut packs = HashMap::new();
    for index in repo.stream_files::<IndexFile>().map_err(|e| store.say(e))? {
        let index = index.map_err(|e| store.say(e))?;
        for pack in index.1.packs.into_iter().chain(index.1.packs_to_delete) {
            packs.entry(pack.id).or_insert_with(|| pack.blobs.iter().map(|b| (b.id, b.tpe)).collect::<Vec<_>>());
        }
    }
    report.packs = packs.len() as u64;
    let indexed = store::open(store.clone()).map_err(|e| store.say(e))?.to_indexed().map_err(|e| store.say(e))?;
    let mut bad = HashSet::new();
    let mut bad_packs = Vec::new();
    for (n, (id, blobs)) in packs.iter().enumerate() {
        if !control.go_on() {
            return Err("cancelled".into());
        }
        let path = store::path_of(set, rustic_core::FileType::Pack, id);
        if !store::intact(&path) {
            report.damaged_packs += 1;
            bad_packs.push(path);
            for (blob, tpe) in blobs {
                let good = indexed.get_blob_cached(blob, *tpe).is_ok_and(|d| store::hash_is(&d, blob.to_hex().as_str()));
                if !good {
                    bad.insert(blob.to_hex().as_str().to_owned());
                }
            }
        }
        progress(&Progress {
            phase: "checking",
            files: n as u64 + 1,
            total_files: packs.len() as u64,
            bytes: n as u64 + 1,
            total_bytes: packs.len() as u64,
            current: String::new(),
        });
    }

    let mut snaps = indexed.get_all_snapshots().map_err(|e| store.say(e))?;
    snaps.sort_by(|a, b| b.time.timestamp().cmp(&a.time.timestamp()));
    let mut damaged = HashSet::new();
    for snap in &snaps {
        let when = snap.time.strftime("%Y-%m-%d %H:%M").to_string();
        let mut stack = vec![(std::path::PathBuf::from("/"), snap.tree)];
        while let Some((at, tree)) = stack.pop() {
            if !control.go_on() {
                return Err("cancelled".into());
            }
            let lost = bad.contains(tree.to_hex().as_str());
            let Some(tree) = (!lost).then(|| indexed.get_tree(&tree).ok()).flatten() else {
                damaged.insert(format!("{} (version of {when}): the folder itself cannot be read", at.display()));
                continue;
            };
            for node in tree.nodes {
                let path = at.join(node.name());
                if let Some(sub) = node.subtree {
                    stack.push((path, sub));
                    continue;
                }
                let broken = node.content.iter().flatten().any(|id: &DataId| {
                    bad.contains(id.to_hex().as_str()) || indexed.get_index_entry(id).is_err()
                });
                if broken {
                    damaged.insert(format!("{} (version of {when})", path.display()));
                }
            }
        }
    }
    report.damaged = damaged.into_iter().collect();
    report.damaged.sort();

    if repair && !bad_packs.is_empty() {
        for p in &bad_packs {
            set_aside(set, p).map_err(|e| format!("a damaged pack could not be moved: {e}"))?;
        }
        drop(indexed);
        let repo: Repository<OpenStatus> = store::open(store.clone()).map_err(|e| store.say(e))?;
        repo.repair_index(&RepairIndexOptions::default(), false).map_err(|e| store.say(e))?;
        report.notes.push(
            "The damaged packs were moved to .stockpile/damaged. Run the backup again: files still on this computer are stored anew.".into(),
        );
    }
    store::mirror(set).map_err(|e| store.say_io(e))?;
    report.ok = report.damaged_packs == 0 && report.damaged.is_empty();
    Ok(report)
}

fn set_aside(set: &Path, file: &Path) -> std::io::Result<()> {
    let dir = set.join(".stockpile/damaged");
    std::fs::create_dir_all(&dir)?;
    std::fs::rename(file, dir.join(file.file_name().unwrap_or_default()))
}
