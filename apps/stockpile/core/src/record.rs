//! What a version remembers beside its files: where home was, which drive each
//! backed-up folder was on, and the repositories that were removed after being
//! pushed. It sits in the snapshot's description (restic ignores it).
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::fsx;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Root {
    pub path: String,
    /// The mount it was on.
    pub mount: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Removed {
    pub path: String,
    /// The address, without any password.
    pub remote: String,
    /// Empty for a detached checkout.
    #[serde(default)]
    pub branch: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Record {
    #[serde(default)]
    pub home: String,
    #[serde(default)]
    pub roots: Vec<Root>,
    #[serde(default)]
    pub removed: Vec<Removed>,
}

impl Record {
    pub fn read(description: Option<&str>) -> Record {
        description.and_then(|d| serde_json::from_str(d).ok()).unwrap_or_default()
    }

    pub fn write(&self) -> String {
        serde_json::to_string(self).unwrap_or_default()
    }

    /// Takes over what `before` had removed and is still not there.
    pub fn carry(&mut self, before: &Record) {
        for r in &before.removed {
            if !self.removed.iter().any(|x| x.path == r.path) && fsx::unkey(&r.path).symlink_metadata().is_err() {
                self.removed.push(r.clone());
            }
        }
    }
}

/// A remote's address without its password. A name is kept for SSH only,
/// where it says who to be rather than how to get in.
pub fn without_secrets(url: &str) -> String {
    let Some((scheme, rest)) = url.split_once("://") else { return url.to_owned() };
    let (host, path) = rest.find(['/', '?', '#']).map_or((rest, ""), |i| rest.split_at(i));
    let ssh = scheme.contains("ssh");
    let host = match host.rsplit_once('@') {
        Some((who, host)) if ssh => format!("{}@{host}", who.split(':').next().unwrap_or("")),
        Some((_, host)) => host.to_owned(),
        None => host.to_owned(),
    };
    // Tokens also travel after "?".
    let path = if ssh { path } else { path.split(['?', '#']).next().unwrap_or("") };
    format!("{scheme}://{host}{path}")
}

/// Whether an address out of a backup may be handed to `git clone`: the drive
/// could have been written by anyone, and some forms of address run programs.
pub fn safe_address(url: &str) -> bool {
    if url.is_empty() || url.starts_with('-') || url.contains("::") || url.chars().any(char::is_control) {
        return false;
    }
    match url.split_once("://") {
        Some((scheme, _)) => matches!(scheme, "https" | "http" | "ssh" | "git" | "file" | "git+ssh" | "ssh+git"),
        // host:path, or a folder on this computer.
        None => Path::new(url).is_absolute() || url.split('/').next().is_some_and(|f| f.contains(':') && !f.starts_with('-') && !f.contains("@-")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_lose_their_secrets() {
        for (from, to) in [
            ("https://me:ghp_secret@github.com/a/b.git", "https://github.com/a/b.git"),
            ("https://ghp_secret@github.com/a/b.git?token=x", "https://github.com/a/b.git"),
            ("ssh://git:pw@host:22/a", "ssh://git@host:22/a"),
            ("git@github.com:a/b.git", "git@github.com:a/b.git"),
            ("/srv/repo.git", "/srv/repo.git"),
        ] {
            assert_eq!(without_secrets(from), to);
        }
    }

    #[test]
    fn addresses_that_run_things_are_refused() {
        for bad in ["ext::sh -c id", "-oProxyCommand=id", "--upload-pack=id", "fd::17", "foo://x", "ssh://x\n", "relative/path", "-h:x", ""] {
            assert!(!safe_address(bad), "{bad}");
        }
        for good in ["https://h/a", "git@h:a.git", "/srv/a.git", "ssh://git@h/a", "file:///srv/a.git"] {
            assert!(safe_address(good), "{good}");
        }
    }
}
