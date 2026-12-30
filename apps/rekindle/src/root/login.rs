//! Forge's own login screen (the `forge-login` package), switched on once after
//! an update that brought it, when that update is already marked good: it acts
//! from the start after, so a fault in it cannot look like a failed update.
//! Its own watchdog goes back to SDDM, and that is never undone from here.

use crate::sys::{Sys, write_atomic};
use serde::{Deserialize, Serialize};

const HELPER: &str = "forge-login";
/// The package carries this once its login screen has been tried on real
/// computers. Without it, only the person switches it on.
const FOR_EVERYONE: &str = "usr/share/forge-login/for-everyone";

/// A file of its own, as the clean-up's: an older Rekindle keeps it as it is.
#[derive(Serialize, Deserialize, Default, Debug, Clone, PartialEq)]
#[serde(default)]
struct Record {
    /// Decided for good: the login screen is the person's from here on.
    done: bool,
    /// It was Rekindle that switched it on.
    enabled: bool,
    why: String,
}

fn record(sys: &Sys) -> Record {
    std::fs::read(super::home(sys).join("login.json"))
        .ok()
        .and_then(|b| serde_json::from_slice(&b).ok())
        .unwrap_or_default()
}

fn keep(sys: &Sys, record: &Record) -> Result<(), String> {
    let data = serde_json::to_vec(record).map_err(|e| e.to_string())?;
    write_atomic(&super::home(sys).join("login.json"), &data).map_err(|e| e.to_string())
}

/// Whether there is still something to switch.
pub(super) fn pending(sys: &Sys) -> bool {
    sys.path("usr/bin").join(HELPER).exists()
        && sys.path(FOR_EVERYONE).exists()
        && !record(sys).done
        && !super::cleanup::choices(sys).keep_sddm
}

/// Only for an update that is marked good.
pub(super) fn switch(sys: &Sys) {
    if !pending(sys) {
        return;
    }
    let status = match sys.run(HELPER, &["status"]) {
        Ok(s) => s.trim().to_string(),
        Err(e) => return println!("The login screen is left as it is: {}", e.trim()),
    };
    let done = |why: &str| Record { done: true, enabled: false, why: why.into() };
    let result = match status.as_str() {
        "sddm" => {
            // Kept first: stopped half way, it is not tried a second time.
            if let Err(e) = keep(sys, &Record { done: true, enabled: true, why: String::new() }) {
                return println!("The login screen is left as it is: {e}");
            }
            match sys.run(HELPER, &["enable"]) {
                Ok(_) => return println!("Forge's login screen starts from the next start."),
                // It said no and changed nothing: asked again at the next start.
                Err(e) => Record { why: e.trim().into(), ..Record::default() },
            }
        }
        "forge" => done("it was already on"),
        "fallback" => done("it failed, and SDDM is back"),
        "other" => done("another login screen is in use"),
        _ => return println!("The login screen is left as it is: forge-login says {status:?}."),
    };
    println!("The login screen: {}.", result.why);
    if let Err(e) = keep(sys, &result) {
        println!("That could not be kept: {e}");
    }
}

/// Before the person goes back: what Rekindle switched on is switched off.
/// Nothing here may stop going back.
pub(super) fn off(sys: &Sys) {
    if record(sys).enabled
        && let Err(e) = sys.run(HELPER, &["disable"])
    {
        println!("Forge's login screen could not be switched off: {}", e.trim());
    }
}

/// Going back: `target`, the system gone back to, does not switch it on again.
pub(super) fn stay(sys: &Sys, target: &Sys) {
    let mut there = record(target);
    if record(sys).enabled && !there.done {
        there.done = true;
        there.why = "you went back to the version before".into();
        let _ = keep(target, &there);
    }
}
