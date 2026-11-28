//! The logo: which way this terminal can show a picture, and the picture
//! made ready for it (cached, so a warm start costs no image work).
//!
//! - Forge Terminal and other VTE terminals: chafa's coloured text blocks.
//!   VTE 0.84 removed sixel, and VTE never had the kitty protocol.
//! - kitty, Ghostty, WezTerm, Konsole: the kitty protocol (fastfetch's
//!   kitty-direct: the terminal scales the file itself).
//! - foot: sixel (fastfetch draws it through ImageMagick and caches it).
//! - Anything else: chafa if it's installed, else the ASCII preset; the Linux
//!   console always gets ASCII.

use std::path::{Path, PathBuf};
use std::process::Command;

use crate::settings;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Protocol {
    Chafa,
    Kitty,
    Sixel,
    Ascii,
}

impl Protocol {
    pub fn parse(s: &str) -> Option<Protocol> {
        Some(match s {
            "chafa" | "blocks" => Protocol::Chafa,
            "kitty" | "kitty-direct" => Protocol::Kitty,
            "sixel" => Protocol::Sixel,
            "ascii" | "none" => Protocol::Ascii,
            _ => return None,
        })
    }

    pub fn name(self) -> &'static str {
        match self {
            Protocol::Chafa => "chafa",
            Protocol::Kitty => "kitty",
            Protocol::Sixel => "sixel",
            Protocol::Ascii => "ascii",
        }
    }
}

/// What the environment says about the terminal.
pub fn detect(env: impl Fn(&str) -> Option<String>, have_chafa: bool) -> Protocol {
    let term = env("TERM").unwrap_or_default();
    let program = env("TERM_PROGRAM").unwrap_or_default().to_lowercase();
    if term == "linux" || term == "dumb" {
        return Protocol::Ascii;
    }
    let chafa_or_ascii = if have_chafa { Protocol::Chafa } else { Protocol::Ascii };
    if env("FORGE_TERMINAL").is_some() || env("VTE_VERSION").is_some() {
        return chafa_or_ascii;
    }
    if env("KITTY_WINDOW_ID").is_some()
        || term == "xterm-kitty"
        || term == "xterm-ghostty"
        || program == "ghostty"
        || program == "wezterm"
        || env("KONSOLE_VERSION").is_some()
    {
        return Protocol::Kitty;
    }
    if term.starts_with("foot") {
        return Protocol::Sixel;
    }
    chafa_or_ascii
}

pub fn have(program: &str) -> bool {
    std::env::var_os("PATH")
        .map(|p| std::env::split_paths(&p).any(|d| d.join(program).is_file()))
        .unwrap_or(false)
}

/// The logo file: Forge's emblem for now (Phase 4 adds the cast and
/// rotation). A user's own forge.png in ~/.local/share/forge/logos wins.
pub fn pick() -> Option<PathBuf> {
    settings::find_data("logos", &["forge.png", "forge.svg"])
}

/// fastfetch's logo arguments.
#[derive(Debug, Clone, PartialEq)]
pub struct LogoArgs {
    pub kind: &'static str,
    pub source: PathBuf,
    /// In cells; None leaves the size to the preset or the file.
    pub size: Option<(u32, u32)>,
}

/// Makes the logo ready for `protocol` at `w`×`h` cells. None means the
/// ASCII preset should be used instead.
pub fn prepare(protocol: Protocol, path: &Path, w: u32, h: u32) -> Option<LogoArgs> {
    match protocol {
        Protocol::Ascii => None,
        Protocol::Kitty => Some(LogoArgs { kind: "kitty-direct", source: path.to_path_buf(), size: Some((w, h)) }),
        Protocol::Sixel => Some(LogoArgs { kind: "sixel", source: path.to_path_buf(), size: Some((w, h)) }),
        // fastfetch can't measure text with escape codes in it: it's told.
        Protocol::Chafa => chafa(path, w, h).and_then(|source| {
            let size = measure(&std::fs::read_to_string(&source).ok()?);
            Some(LogoArgs { kind: "file-raw", source, size: Some(size) })
        }),
    }
}

/// The logo as chafa text, made once per file, size and version of it.
fn chafa(path: &Path, w: u32, h: u32) -> Option<PathBuf> {
    let meta = std::fs::metadata(path).ok()?;
    let stamp = meta.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_secs();
    let stem = path.file_stem()?.to_string_lossy();
    let dir = settings::cache_dir();
    let cached = dir.join(format!("{stem}-{:x}-{}-{w}x{h}.txt", hash(path.to_string_lossy().as_bytes()), stamp));
    if cached.is_file() {
        return Some(cached);
    }
    let out = Command::new("chafa")
        .args(["--format", "symbols", "--colors", "full", "--animate", "off", "--polite", "on"])
        // Blocks only: no box-drawing characters that could be mistaken for
        // the boxes' edges.
        .args(["--symbols", "block+space-wide", "--work", "9"])
        .arg(format!("--size={w}x{h}"))
        .arg(path)
        .output()
        .ok()?;
    if !out.status.success() || out.stdout.is_empty() {
        return None;
    }
    std::fs::create_dir_all(&dir).ok()?;
    // Written whole, then renamed: two terminals starting at once never read
    // half a file.
    let tmp = cached.with_extension(format!("tmp{}", std::process::id()));
    std::fs::write(&tmp, &out.stdout).ok()?;
    std::fs::rename(&tmp, &cached).ok()?;
    Some(cached)
}

/// Columns and lines of text with escape codes in it.
fn measure(text: &str) -> (u32, u32) {
    use unicode_width::UnicodeWidthChar;
    let mut widest = 0;
    let mut lines = 0;
    for line in text.lines() {
        let mut w = 0;
        let mut chars = line.chars();
        while let Some(c) = chars.next() {
            if c == '\x1b' {
                // CSI: up to the final byte.
                if chars.next() == Some('[') {
                    for n in chars.by_ref() {
                        if ('\x40'..='\x7e').contains(&n) {
                            break;
                        }
                    }
                }
                continue;
            }
            w += c.width().unwrap_or(0);
        }
        widest = widest.max(w);
        lines += 1;
    }
    (widest as u32, lines)
}

/// FNV-1a: a stable name for the cache file.
fn hash(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ *b as u64).wrapping_mul(0x0100_0000_01b3))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env<'a>(vars: &'a [(&'a str, &'a str)]) -> impl Fn(&str) -> Option<String> + 'a {
        move |k| vars.iter().find(|(n, _)| *n == k).map(|(_, v)| v.to_string())
    }

    #[test]
    fn detection() {
        assert_eq!(detect(env(&[("TERM", "xterm-256color"), ("FORGE_TERMINAL", "2.0.0")]), true), Protocol::Chafa);
        assert_eq!(detect(env(&[("TERM", "xterm-256color"), ("VTE_VERSION", "8400")]), false), Protocol::Ascii);
        assert_eq!(detect(env(&[("TERM", "xterm-kitty")]), true), Protocol::Kitty);
        assert_eq!(detect(env(&[("TERM_PROGRAM", "ghostty")]), true), Protocol::Kitty);
        assert_eq!(detect(env(&[("KONSOLE_VERSION", "260802")]), true), Protocol::Kitty);
        assert_eq!(detect(env(&[("TERM", "foot")]), true), Protocol::Sixel);
        assert_eq!(detect(env(&[("TERM", "linux")]), true), Protocol::Ascii);
        assert_eq!(detect(env(&[("TERM", "xterm")]), true), Protocol::Chafa);
        assert_eq!(detect(env(&[]), false), Protocol::Ascii);
    }

    #[test]
    fn measures_past_escapes() {
        assert_eq!(measure("\x1b[38;2;1;2;3m██\x1b[0m▀\n\x1b[0m█\n"), (3, 2));
    }

    #[test]
    fn protocol_names() {
        for p in [Protocol::Chafa, Protocol::Kitty, Protocol::Sixel, Protocol::Ascii] {
            assert_eq!(Protocol::parse(p.name()), Some(p));
        }
    }
}
