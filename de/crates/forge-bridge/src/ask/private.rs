//! The one filter for what the launcher may never search, show or give to
//! the model: keys, password stores, .env, browser profiles, .ssh, .gnupg,
//! and the folders the user left out. The text search, the passages and the
//! sources all go through [`Filter`].

use std::{
    io::Read,
    path::{Component, Path, PathBuf},
};

/// Folder names (any case) that hold secrets. Anything hidden is left out
/// anyway, so these are the ones that are not.
const DIRS: &[&str] = &[
    "password-store", "passwords", "keyrings", "gnupg", "ssh", "private-keys", "bravesoftware", "chromium", "google-chrome",
    "firefox", "mozilla", "microsoft-edge", "vivaldi", "librewolf", "thunderbird", "tor-browser", "forge-mind",
];

/// Extensions of key and password files.
const EXTENSIONS: &[&str] = &[
    "pem", "key", "kdbx", "kdb", "p12", "pfx", "gpg", "pgp", "asc", "keystore", "jks", "keyring", "env", "ppk", "ovpn", "psafe3",
    "opvault", "wallet",
];

/// File names, whole.
const NAMES: &[&str] = &[
    "logins.json", "key3.db", "key4.db", "cert9.db", "cookies", "cookies.sqlite", "login data", "shadow", "netrc", "_netrc", "htpasswd",
    "wallet.dat",
];

/// SSH keys, by how they start ("id_ed25519_work").
const KEYS: &[&str] = &["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"];

/// Words that mark a file or folder as a store of secrets ("wifi passwords.txt").
const WORDS: &[&str] = &["password", "passwords", "passwd", "secret", "secrets", "credential", "credentials"];

/// Whether a name alone says it holds secrets (or is hidden).
fn private_name(name: &str, is_dir: bool) -> bool {
    let n = name.to_lowercase();
    if n.starts_with('.') || n.split(|c: char| !c.is_alphanumeric()).any(|w| WORDS.contains(&w)) {
        return true;
    }
    if is_dir {
        return DIRS.contains(&n.as_str());
    }
    n.rsplit_once('.').is_some_and(|(_, e)| EXTENSIONS.contains(&e)) || NAMES.contains(&n.as_str()) || KEYS.iter().any(|k| n.starts_with(k))
}

/// Key material or an access token in a line of text.
pub fn secret_text(line: &str) -> bool {
    if line.contains("PRIVATE KEY-----") || line.contains("PRIVATE KEY BLOCK-----") {
        return true;
    }
    // A known token prefix followed by enough of a token.
    ["AKIA", "ghp_", "gho_", "github_pat_", "sk-ant-", "sk-proj-", "xoxb-", "xoxp-", "AIza", "glpat-", "nvapi-", "hf_"].iter().any(|p| {
        line.match_indices(p).any(|(at, _)| {
            line[at + p.len()..].chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-').count() >= 16
        })
    })
}

pub struct Filter {
    /// Home, with symlinks resolved.
    home: PathBuf,
    /// The folders left out, relative to home, and as they resolve.
    skip: Vec<PathBuf>,
}

impl Filter {
    pub fn new(home: &Path, skip: &[String]) -> Self {
        let real = home.canonicalize().unwrap_or_else(|_| home.to_path_buf());
        let mut folders = Vec::new();
        for s in skip.iter().map(|s| s.trim().trim_end_matches('/')).filter(|s| !s.is_empty()) {
            let s = s.strip_prefix("~/").unwrap_or(s);
            let full = home.join(s); // an absolute entry replaces home
            folders.extend([full.canonicalize().ok(), Some(full)].into_iter().flatten().filter_map(|f| {
                f.strip_prefix(&real).or_else(|_| f.strip_prefix(home)).ok().map(Path::to_path_buf).filter(|r| !r.as_os_str().is_empty())
            }));
        }
        Filter { home: real, skip: folders }
    }

    fn private_relative(&self, relative: &Path) -> bool {
        if self.skip.iter().any(|s| relative.starts_with(s)) {
            return true;
        }
        let parts: Vec<_> = relative.components().collect();
        parts.iter().enumerate().any(|(i, c)| match c {
            Component::Normal(n) => private_name(&n.to_string_lossy(), i + 1 < parts.len()),
            _ => true, // "..", a root: not a path under home
        })
    }

    /// Whether this file (relative to home) may be read and shown: its own
    /// name and the one it resolves to are both fine, it stays under home,
    /// and it does not start with a key.
    pub fn allows(&self, relative: &Path) -> bool {
        if relative.as_os_str().is_empty() || relative.is_absolute() || self.private_relative(relative) {
            return false;
        }
        let Ok(real) = self.home.join(relative).canonicalize() else { return false };
        let Ok(inside) = real.strip_prefix(&self.home) else { return false };
        if self.private_relative(inside) || !real.is_file() {
            return false;
        }
        let mut head = Vec::new();
        match std::fs::File::open(&real).and_then(|f| f.take(4096).read_to_end(&mut head)) {
            Ok(_) => !secret_text(&String::from_utf8_lossy(&head)),
            Err(_) => false,
        }
    }

    /// rg's `-g` patterns for the same names, so they are not even read.
    pub fn globs(&self) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        out.extend(["node_modules", "__pycache__"].map(|d| format!("!{d}")));
        out.extend(DIRS.iter().map(|d| format!("!**/{d}/**")));
        out.extend(EXTENSIONS.iter().map(|e| format!("!*.{e}")));
        out.extend(NAMES.iter().map(|n| format!("!{n}")));
        out.extend(KEYS.iter().map(|k| format!("!{k}*")));
        for s in &self.skip {
            let escaped: String = s.to_string_lossy().chars().flat_map(|c| "*?[]{}!\\".contains(c).then_some('\\').into_iter().chain([c])).collect();
            out.push(format!("!/{escaped}/**"));
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ask::testing::Home;
    use std::os::unix::fs::symlink;

    #[test]
    fn secrets_are_never_allowed() {
        let home = Home::new("private");
        for f in [
            ".env", ".ssh/id_rsa", ".gnupg/trustdb", "work/prod.env", "work/server.pem", "work/id_ed25519", "work/vault.kdbx",
            "wifi passwords.txt", "notes/client-secrets.json", "backup/password-store/mail.txt", "old/google-chrome/Default/History",
            "old/firefox/abc/prefs.js", "a/.hidden.txt", "a/credentials",
        ] {
            home.write(f, "plain words");
            assert!(!Filter::new(home.path(), &[]).allows(Path::new(f)), "{f}");
        }
        for f in ["notes.md", "work/secretary.md", "work/keynote-ideas.txt", "Documents/env notes.txt", "cookies.md", "shadow-play.txt"] {
            home.write(f, "plain words");
            assert!(Filter::new(home.path(), &[]).allows(Path::new(f)), "{f}");
        }
        home.write("innocent.txt", "-----BEGIN OPENSSH PRIVATE KEY-----\nabc");
        assert!(!Filter::new(home.path(), &[]).allows(Path::new("innocent.txt")));
    }

    #[test]
    fn symlinks_and_left_out_folders() {
        let home = Home::new("links");
        home.write(".ssh/config", "Host x");
        home.write("vault/a.txt", "a");
        home.write("Work/private/b.txt", "b");
        home.write("ok.txt", "ok");
        symlink(home.path().join(".ssh/config"), home.path().join("ssh-config.txt")).unwrap();
        symlink(home.path().join(".ssh"), home.path().join("folder")).unwrap();
        symlink("/etc/hostname", home.path().join("outside.txt")).unwrap();
        symlink(home.path().join("ok.txt"), home.path().join("link.txt")).unwrap();
        symlink(home.path().join("Work/private"), home.path().join("shortcut")).unwrap();
        let f = Filter::new(home.path(), &["Work/private".into(), "vault/".into()]);
        for p in ["ssh-config.txt", "folder/config", "outside.txt", "vault/a.txt", "Work/private/b.txt", "shortcut/b.txt", "../x", "/etc/passwd", "gone.txt"] {
            assert!(!f.allows(Path::new(p)), "{p}");
        }
        assert!(f.allows(Path::new("link.txt")));
        assert!(f.allows(Path::new("ok.txt")));
        assert!(f.globs().contains(&"!/Work/private/**".to_string()));
    }

    #[test]
    fn tokens_in_a_line() {
        assert!(secret_text("key: AKIAABCDEFGHIJKLMNOP"));
        assert!(secret_text("-----BEGIN RSA PRIVATE KEY-----"));
        assert!(!secret_text("the hf_ prefix is Hugging Face's"));
        assert!(!secret_text("the deposit is 1200 euros"));
    }
}
