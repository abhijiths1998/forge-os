//! What Striker will open: folders and ordinary files under home. Nothing
//! hidden, nothing that holds secrets, nothing that could run.

use std::{
    os::unix::fs::PermissionsExt,
    path::{Component, Path, PathBuf},
};

const WORDS: &[&str] = &["password", "passwords", "passwd", "secret", "secrets", "credential", "credentials"];
const FOLDERS: &[&str] = &["password-store", "keyrings", "gnupg", "ssh", "private-keys"];
const RUNS: &[&str] = &["desktop", "sh", "bash", "zsh", "fish", "py", "pl", "rb", "js", "run", "appimage", "exe", "msi", "bat", "jar", "deb", "apk"];
const SECRETS: &[&str] = &["pem", "key", "kdbx", "kdb", "p12", "pfx", "gpg", "pgp", "asc", "keystore", "jks", "keyring", "env", "ppk", "ovpn", "wallet"];

fn private(name: &str) -> bool {
    let n = name.to_lowercase();
    n.starts_with('.') || n.starts_with("id_rsa") || n.starts_with("id_ed25519") || FOLDERS.contains(&n.as_str())
        || n.split(|c: char| !c.is_alphanumeric()).any(|w| WORDS.contains(&w))
}

/// The real path of `asked` ("~/x", "Documents/x", or absolute), if it may be
/// opened.
pub fn openable(home: &Path, asked: &str) -> Result<PathBuf, String> {
    let asked = asked.trim();
    if asked.contains("://") || asked.chars().any(char::is_control) {
        return Err("I only open files and folders in your home folder.".into());
    }
    let relative = asked.strip_prefix("~/").unwrap_or(if asked == "~" { "" } else { asked });
    let real_home = home.canonicalize().map_err(|_| "I can't find your home folder.".to_string())?;
    // An absolute path replaces home here, and must still be inside it.
    let real = home.join(relative).canonicalize().map_err(|_| format!("I can't find \"{}\" in your home folder.", short(asked)))?;
    let inside = real.strip_prefix(&real_home).map_err(|_| "I only open files and folders in your home folder.".to_string())?;
    if inside.components().any(|c| matches!(c, Component::Normal(n) if private(&n.to_string_lossy()))) {
        return Err("That is hidden or holds secrets, so I leave it alone.".into());
    }
    if real.is_file() {
        let ext = real.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
        let executable = real.metadata().is_ok_and(|m| m.permissions().mode() & 0o111 != 0);
        if SECRETS.contains(&ext.as_str()) {
            return Err("That looks like a key or password file, so I leave it alone.".into());
        }
        // A mode set by a FAT or NTFS disk says nothing about a document.
        if RUNS.contains(&ext.as_str()) || (executable && ext.is_empty()) {
            return Err("That is a program or script. I don't run files.".into());
        }
    } else if !real.is_dir() {
        return Err("That isn't a file or folder.".into());
    }
    Ok(real)
}

fn short(s: &str) -> String {
    s.chars().take(60).collect()
}

/// For the compositor's shell: one word, whatever is in it.
pub fn quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', r"'\''"))
}
