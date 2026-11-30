//! Finding the programs that shortcuts and the launcher start.
//!
//! A login manager starts the session with a bare system PATH, but Forge's
//! own apps (forge-terminal, forge-files, …) live in ~/.local/bin, so
//! programs are looked up, and children started, with the user's bin
//! folders added.

use std::{
    ffi::OsString,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    sync::OnceLock,
};

/// The session's PATH with ~/.local/bin, ~/bin and the usual system folders
/// added where missing (user folders first, as a login shell has them).
pub fn search_path() -> &'static OsString {
    static PATH: OnceLock<OsString> = OnceLock::new();
    PATH.get_or_init(|| {
        let home = std::env::var_os("HOME").map(PathBuf::from);
        let current = std::env::var_os("PATH").unwrap_or_default();
        build_path(home.as_deref(), &current)
    })
}

fn build_path(home: Option<&Path>, current: &std::ffi::OsStr) -> OsString {
    let existing: Vec<PathBuf> = std::env::split_paths(current).collect();
    let mut out: Vec<PathBuf> = Vec::new();
    if let Some(home) = home {
        for p in [home.join(".local/bin"), home.join("bin"), home.join(".cargo/bin")] {
            if !existing.contains(&p) && p.is_dir() {
                out.push(p);
            }
        }
    }
    out.extend(existing.iter().cloned());
    for p in ["/usr/local/bin", "/usr/bin", "/bin", "/usr/local/sbin", "/usr/sbin"] {
        let p = PathBuf::from(p);
        if !out.contains(&p) {
            out.push(p);
        }
    }
    std::env::join_paths(out).unwrap_or_else(|_| current.to_owned())
}

/// Where `program` would run from: a path as given, else the first
/// executable of that name on `search_path`.
pub fn find_program(program: &str) -> Option<PathBuf> {
    let executable = |p: &Path| p.metadata().is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0);
    if program.contains('/') {
        let p = PathBuf::from(program);
        return executable(&p).then_some(p);
    }
    std::env::split_paths(search_path()).map(|d| d.join(program)).find(|p| executable(p))
}

/// The program a command line runs: its first word after any leading
/// `NAME=value` settings (`GSK_RENDERER=cairo forge-terminal` runs
/// forge-terminal).
pub fn program_of(command: &str) -> Option<&str> {
    command.split_whitespace().find(|w| {
        let assignment = w.split_once('=').is_some_and(|(name, _)| {
            !name.is_empty()
                && !name.starts_with(|c: char| c.is_ascii_digit())
                && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
        });
        !assignment
    })
}

/// `s` as one word for /bin/sh.
pub fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', r"'\''"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn user_bins_come_first_once() {
        let home = std::env::temp_dir().join(format!("forge-apps-test-{}", std::process::id()));
        std::fs::create_dir_all(home.join(".local/bin")).unwrap();
        let path = build_path(Some(&home), std::ffi::OsStr::new("/usr/bin:/bin"));
        let parts: Vec<PathBuf> = std::env::split_paths(&path).collect();
        assert_eq!(parts[0], home.join(".local/bin"));
        assert_eq!(parts.iter().filter(|p| p.as_path() == Path::new("/usr/bin")).count(), 1);
        // Already there: not added again.
        let again = build_path(Some(&home), &path);
        assert_eq!(std::env::split_paths(&again).filter(|p| *p == home.join(".local/bin")).count(), 1);
        std::fs::remove_dir_all(&home).ok();
    }

    #[test]
    fn finds_sh() {
        assert!(find_program("sh").is_some());
        assert!(find_program("/bin/sh").is_some());
        assert!(find_program("forge-surely-not-a-program").is_none());
    }

    #[test]
    fn program_after_settings() {
        assert_eq!(program_of("forge-terminal --dropdown"), Some("forge-terminal"));
        assert_eq!(program_of("GSK_RENDERER=cairo XDG_CONFIG_HOME=/tmp/x forge-terminal -e a=b"), Some("forge-terminal"));
        assert_eq!(program_of("  "), None);
        assert_eq!(program_of("=x foo"), Some("=x"));
    }

    #[test]
    fn quotes() {
        assert_eq!(shell_quote("it's"), r"'it'\''s'");
    }
}
