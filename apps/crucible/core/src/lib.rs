//! Crucible, Forge OS's setup: what is on the computer ([`disk`]), what Windows
//! allows ([`facts`]), what the person chose ([`choice`]), the plan that follows
//! ([`plan`]), the words about it ([`summary`]) and carrying it out ([`exec`]).
//!
//! The one rule under all of it: a plan is never trusted. `crucible-run` builds
//! it again from the choices and what it finds itself, and runs only if the two
//! are the same.

pub mod choice;
pub mod disk;
pub mod exec;
pub mod facts;
pub mod groups;
pub mod plan;
pub mod runner;
pub mod secrets;
pub mod summary;
pub mod system;

/// The name shown to people. A rename changes this, the Dart constant in
/// `lib/names.dart` and the packaging.
pub const APP_NAME: &str = "Crucible";
pub const OS_NAME: &str = "Forge OS";
/// The boot loader's folder on the EFI partition and its firmware entry.
pub const BOOT_ID: &str = "forge-os";

pub const GB: u64 = 1_000_000_000;
pub const GIB: u64 = 1 << 30;
pub const MIB: u64 = 1 << 20;

/// A disk smaller than this isn't offered.
pub const MIN_DISK: u64 = 25 * GB;
/// The least Forge OS gets beside Windows.
pub const MIN_BESIDE: u64 = 60 * GB;
/// What Windows keeps free beyond the least it could shrink to.
pub const WINDOWS_HEADROOM: u64 = 20 * GB;
pub const ESP_SIZE: u64 = GIB;
pub const BOOT_SIZE: u64 = GIB;

/// Text from outside (a disk's model, a volume label) made safe to show: no
/// control or direction characters, one line, not longer than `max`.
pub fn clean(text: &str, max: usize) -> String {
    let t: String = text
        .chars()
        .map(|c| if c.is_whitespace() { ' ' } else { c })
        .filter(|c| !c.is_control() && !matches!(*c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2069}' | '\u{feff}'))
        .collect();
    let t = t.split_whitespace().collect::<Vec<_>>().join(" ");
    if t.chars().count() <= max {
        t
    } else {
        t.chars().take(max.saturating_sub(1)).chain(['…']).collect()
    }
}

/// "1 TB", "500 GB", "1.5 TB", "512 MB": decimal, as disks are sold.
pub fn size_text(bytes: u64) -> String {
    let gb = bytes as f64 / 1e9;
    if gb >= 995.0 {
        let tb = gb / 1000.0;
        if (tb - tb.round()).abs() < 0.05 { format!("{} TB", tb.round()) } else { format!("{tb:.1} TB") }
    } else if gb >= 1.0 {
        format!("{} GB", gb.round())
    } else {
        format!("{} MB", (bytes as f64 / 1e6).round())
    }
}
