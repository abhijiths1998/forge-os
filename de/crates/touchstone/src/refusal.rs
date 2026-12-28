//! Telling the user that `touchstone run` wouldn't start something, when it
//! was a menu that asked: one desktop notification, at most one per program in
//! [`QUIET`] and one of any kind in [`BETWEEN`].

use std::{
    fs,
    path::Path,
    process::{Command, Stdio},
    time::{Duration, SystemTime},
};

use sha2::{Digest, Sha256};

use crate::{Paths, clean, install};

const QUIET: Duration = Duration::from_secs(60);
const BETWEEN: Duration = Duration::from_secs(5);

/// Whether `stamp` was last touched longer than `quiet` ago; touches it.
fn due(stamp: &Path, quiet: Duration) -> bool {
    let recent = fs::metadata(stamp)
        .and_then(|m| m.modified())
        .is_ok_and(|at| SystemTime::now().duration_since(at).map_or(true, |age| age < quiet));
    !recent && fs::write(stamp, []).is_ok()
}

fn markup(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

/// The name the user knows `target` by.
fn name(paths: &Paths, target: &str) -> String {
    let path = Path::new(target);
    let known = target.contains('/').then(|| install::display_name(paths, path)).flatten();
    let last = path.file_name().map_or_else(|| target.into(), |n| n.to_string_lossy());
    known.unwrap_or_else(|| clean::clean(&last, clean::NAME))
}

/// Says it over the session bus with `busctl`, or does nothing.
pub fn tell(paths: &Paths, target: &str, why: &str, busctl: &Path) {
    // A program in a box has nothing to tell the user through us.
    if Path::new("/.flatpak-info").exists() {
        return;
    }
    let dir = paths.runtime.join("ts-refused");
    let _ = fs::create_dir(&dir);
    let digest: String = Sha256::digest(target.as_bytes()).iter().take(8).map(|b| format!("{b:02x}")).collect();
    // The program's own stamp first, so that one asking over and over leaves
    // the shared one alone.
    if !(due(&dir.join(digest), QUIET) && due(&dir.join("any"), BETWEEN)) {
        return;
    }
    let summary = format!("Couldn't open {}", name(paths, target));
    let body = markup(&clean::clean(why, clean::WORDS));
    let _ = Command::new(busctl)
        .args(["--user", "--timeout=3", "call", "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify", "susssasa{sv}i", "--"])
        .args(["Touchstone", "0", "dialog-warning", &summary, &body, "0", "0", "-1"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}
