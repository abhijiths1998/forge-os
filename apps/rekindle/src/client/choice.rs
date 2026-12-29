//! The clean-up the person may choose (root/cleanup.rs does it). A new choice
//! waits in a file of the user's side that root never reads, goes to root with
//! the next update under its password, and can be changed until then.

use super::*;
use crate::root::Choices;

/// Not the `choices.json` that root may take from a home by itself.
const PENDING: &str = "chosen.json";

impl Client {
    fn pending_bytes(&self) -> Option<Vec<u8>> {
        std::fs::read(self.config.join(PENDING)).ok().filter(|b| b.len() <= 4096)
    }

    /// The file an older Rekindle's computer hands root a choice with.
    fn request(&self) -> Option<Choices> {
        root::parse_choices(&std::fs::read(self.config.join("choices.json")).ok()?).ok()
    }

    /// What holds without a new choice: root's copy, or else what it will take.
    fn standing(&self) -> Choices {
        let mut had = root::kept_choices(&self.sys).or_else(|| self.request()).unwrap_or_default();
        // Done once: a later change by hand stays, unless asked for again.
        if root::record(&self.sys).kernel_done {
            had.newest_kernel = false;
        }
        had
    }

    fn chosen(&self) -> Choices {
        self.pending_bytes().and_then(|b| root::parse_choices(&b).ok()).unwrap_or_else(|| self.standing())
    }

    /// "kernel" or "remove", on or off.
    pub fn choose(&self, what: &str, on: bool) -> Result<(), String> {
        let mut new = self.chosen();
        match what {
            "kernel" => new.newest_kernel = on,
            _ => new.remove = if on { root::offer(&self.sys).1.into_iter().map(|p| p.0).collect() } else { vec![] },
        }
        // Taking back is at once where root has no copy yet; adding never is.
        if root::kept_choices(&self.sys).is_none()
            && let Some(mut request) = self.request()
        {
            request.newest_kernel &= new.newest_kernel;
            request.remove.retain(|n| new.remove.contains(n));
            write_json(&self.config.join("choices.json"), &request)?;
        }
        if new == self.standing() {
            let _ = std::fs::remove_file(self.config.join(PENDING));
            return Ok(());
        }
        write_json(&self.config.join(PENDING), &new)
    }

    /// What goes along with the download, for root to check.
    pub(super) fn choice_to_send(&self) -> Option<Vec<u8>> {
        self.pending_bytes()
    }

    /// Root has it now. One changed since it was sent waits for the next time.
    pub(super) fn choice_taken(&self, sent: Option<Vec<u8>>) {
        if sent.is_some() && sent == self.pending_bytes() {
            let _ = std::fs::remove_file(self.config.join(PENDING));
        }
    }

    /// For the page: what is offered or chosen; null when there is nothing to.
    pub(super) fn choices_said(&self) -> serde_json::Value {
        let (mut offer_kernel, mut packages) = root::offer(&self.sys);
        let chosen = self.chosen();
        offer_kernel |= chosen.newest_kernel;
        let removing = packages.iter().any(|(n, _)| chosen.remove.contains(n));
        if removing {
            packages.retain(|(n, _)| chosen.remove.contains(n));
        }
        if !offer_kernel && packages.is_empty() {
            return serde_json::Value::Null;
        }
        serde_json::json!({
            "kernel": offer_kernel.then(|| serde_json::json!({ "chosen": chosen.newest_kernel })),
            "remove": (!packages.is_empty()).then(|| serde_json::json!({
                "chosen": removing,
                "packages": packages.iter().map(|(n, b)| serde_json::json!({ "name": n, "bytes": b })).collect::<Vec<_>>(),
            })),
        })
    }
}
