//! The signed files of a release, and the rules for believing them. Nothing is
//! parsed before its signature has been checked. Fields a later release adds are
//! passed over, so that this version can still read it and update; what an older
//! one must not install gets a higher `format`.

use minisign_verify::{PublicKey, Signature};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::io::Read;

pub const MAX_META: u64 = 1 << 20;
pub const MAX_FILE: u64 = 4 << 30;
pub const MAX_TOTAL: u64 = 16 << 30;
pub const MAX_FILES: usize = 300;
/// The name of the pacman repository a release carries.
pub const REPO: &str = "forge-os";

/// `channel-<name>.json`: which version is the newest one. Re-signed with a
/// higher serial and a later expiry even when the version stays.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Channel {
    pub format: u32,
    pub channel: String,
    pub serial: u64,
    /// Seconds since 1970.
    pub expires: u64,
    pub version: String,
    pub tag: String,
    pub release_sha256: String,
    /// Package versions known to be bad: an update holding one waits.
    #[serde(default)]
    pub bad: Vec<Bad>,
    /// Why this one should not wait for the daily look; empty if it can.
    #[serde(default)]
    pub urgent: String,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Bad {
    pub name: String,
    pub version: String,
    #[serde(default)]
    pub why: String,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct File {
    pub name: String,
    pub size: u64,
    pub sha256: String,
    /// The release that holds the file: a package that did not change stays
    /// where it was first published. Empty means the one of this description.
    #[serde(default)]
    pub tag: String,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Package {
    pub name: String,
    pub version: String,
    pub file: String,
    /// Not added to a computer that doesn't have it.
    #[serde(default)]
    pub optional: bool,
    /// An application nothing in the session depends on: it can be replaced
    /// while the computer runs. Unsure means false.
    #[serde(default)]
    pub live: bool,
    /// A hash of the sources it was built from, for the release tool.
    #[serde(default)]
    pub source: String,
    /// The Forge version since which the sources are the same: a later rebuild
    /// only gave it a new number. Empty means unknown.
    #[serde(default)]
    pub since: String,
    /// The versioned libraries it names, for the release tool.
    #[serde(default)]
    pub libs: Vec<String>,
    /// The library sonames its programs load and it does not bring itself. A
    /// system update that would take one of them away waits.
    #[serde(default)]
    pub needs: Vec<String>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Note {
    pub title: String,
    pub text: String,
}

/// `release.json`: everything a version consists of.
#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Release {
    pub format: u32,
    pub version: String,
    /// The oldest version that may update straight to this one.
    pub min_from: String,
    #[serde(default)]
    pub notes: Vec<Note>,
    pub files: Vec<File>,
    pub packages: Vec<Package>,
}

/// Why a download is not believed. `Forged` is "this download was not
/// genuine"; `Stale` is genuine but not one to take.
#[derive(Debug, Clone, PartialEq)]
pub enum Refusal {
    Forged(String),
    Stale(String),
}

impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Refusal::Forged(s) | Refusal::Stale(s) => f.write_str(s),
        }
    }
}

fn forged(s: impl Into<String>) -> Refusal {
    Refusal::Forged(s.into())
}

/// Checks `data` against a minisign signature by any of `keys` (the text of
/// `.pub` files, or the bare base64 line).
pub fn signed(keys: &[String], data: &[u8], signature: &str) -> Result<(), Refusal> {
    if keys.is_empty() {
        return Err(forged("This computer has no update key, so nothing can be checked."));
    }
    let sig = Signature::decode(signature).map_err(|_| forged("The signature is not readable."))?;
    for key in keys {
        let Some(line) = key.lines().map(str::trim).rfind(|l| !l.is_empty()) else { continue };
        let Ok(pk) = PublicKey::from_base64(line) else { continue };
        // No legacy (unhashed) signatures.
        if pk.verify(data, &sig, false).is_ok() {
            return Ok(());
        }
    }
    Err(forged("It does not carry the Forge signature."))
}

pub fn good_file_name(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 200
        && !s.starts_with(['.', '-'])
        && s.bytes().all(|b| b.is_ascii_alphanumeric() || b"._+-:@".contains(&b))
}

pub fn good_package_name(s: &str) -> bool {
    good_file_name(s) && !s.contains(':')
}

fn good_version(s: &str) -> bool {
    !s.is_empty() && s.len() <= 32 && s.bytes().all(|b| b.is_ascii_alphanumeric() || b".".contains(&b))
}

fn good_hash(s: &str) -> bool {
    s.len() == 64 && s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Dotted versions, number by number; a missing part is 0.
pub fn compare(a: &str, b: &str) -> std::cmp::Ordering {
    let parts = |s: &str| -> Vec<(u64, String)> {
        s.split('.')
            .map(|p| {
                let digits: String = p.chars().take_while(char::is_ascii_digit).collect();
                (digits.parse().unwrap_or(0), p[digits.len()..].to_string())
            })
            .collect()
    };
    let (mut a, mut b) = (parts(a), parts(b));
    let n = a.len().max(b.len());
    a.resize(n, (0, String::new()));
    b.resize(n, (0, String::new()));
    a.cmp(&b)
}

/// The channel file, believed only if signed, meant for `channel`, not older
/// than the newest one seen and not expired.
pub fn channel(
    keys: &[String],
    data: &[u8],
    signature: &str,
    channel: &str,
    seen_serial: u64,
    now: u64,
) -> Result<Channel, Refusal> {
    signed(keys, data, signature)?;
    let c: Channel = serde_json::from_slice(data).map_err(|_| forged("The channel file is not readable."))?;
    if c.format != 1 {
        return Err(Refusal::Stale("This update needs a newer updater.".into()));
    }
    if c.channel != channel {
        return Err(forged("The channel file is for another channel."));
    }
    if !good_version(&c.version) || !good_file_name(&c.tag) || !good_hash(&c.release_sha256) {
        return Err(forged("The channel file holds names it may not."));
    }
    if c.serial < seen_serial {
        return Err(forged("It is an older list of updates than one already seen."));
    }
    if now > c.expires {
        return Err(Refusal::Stale(
            "The list of updates has expired. Check the computer's clock; if it is right, Forge has not been refreshed for a while.".into(),
        ));
    }
    Ok(c)
}

/// The release the channel file names: signed, the very one it names, and
/// allowed on a computer with `installed`.
pub fn release(
    keys: &[String],
    data: &[u8],
    signature: &str,
    channel: &Channel,
    installed: &str,
) -> Result<Release, Refusal> {
    signed(keys, data, signature)?;
    if sha256(data) != channel.release_sha256 {
        return Err(forged("The description of the version is not the one the channel names."));
    }
    let r: Release = serde_json::from_slice(data).map_err(|_| forged("The description of the version is not readable."))?;
    if r.format != 1 {
        return Err(Refusal::Stale("This update needs a newer updater.".into()));
    }
    if r.version != channel.version {
        return Err(forged("The version does not match the channel file."));
    }
    check_shape(&r)?;
    if compare(&r.version, installed).is_lt() {
        return Err(Refusal::Stale(format!("Version {} is older than the installed {installed}.", r.version)));
    }
    if compare(installed, &r.min_from).is_lt() {
        return Err(Refusal::Stale(format!(
            "Version {} can only be installed from {} or newer.",
            r.version, r.min_from
        )));
    }
    Ok(r)
}

fn check_shape(r: &Release) -> Result<(), Refusal> {
    let bad = |s: &str| Err(forged(format!("The description of the version {s}.")));
    if !good_version(&r.version) || !good_version(&r.min_from) {
        return bad("holds a version that is none");
    }
    if r.files.len() > MAX_FILES || r.packages.len() > MAX_FILES || r.notes.len() > 30 {
        return bad("lists too much");
    }
    let mut names = std::collections::HashSet::new();
    let mut total = 0u64;
    for f in &r.files {
        if !good_file_name(&f.name) || !(f.tag.is_empty() || good_file_name(&f.tag)) || !good_hash(&f.sha256) || f.size > MAX_FILE || !names.insert(f.name.as_str()) {
            return bad("lists a file it may not");
        }
        total += f.size;
    }
    if total > MAX_TOTAL {
        return bad("is too large");
    }
    if !names.contains(format!("{REPO}.db").as_str()) {
        return bad("has no package database");
    }
    let mut packages = std::collections::HashSet::new();
    for p in &r.packages {
        if !good_package_name(&p.name) || !names.contains(p.file.as_str()) || !packages.insert(p.name.as_str()) {
            return bad("lists a package it may not");
        }
    }
    Ok(())
}

pub fn sha256(data: &[u8]) -> String {
    hex(&Sha256::digest(data))
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn sha256_of(mut r: impl Read) -> std::io::Result<String> {
    let mut h = Sha256::new();
    let mut buf = vec![0; 1 << 20];
    loop {
        let n = r.read(&mut buf)?;
        if n == 0 {
            return Ok(hex(&h.finalize()));
        }
        h.update(&buf[..n]);
    }
}

pub fn now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

#[cfg(test)]
mod later {
    /// A computer that has not updated for a while must still read what a newer
    /// release says, or it could never update again.
    #[test]
    fn fields_added_later_are_passed_over() {
        let c = r#"{"format":1,"channel":"stable","serial":7,"expires":9,"version":"3.0","tag":"v3.0","release_sha256":"","new":{"a":[1]}}"#;
        assert_eq!(serde_json::from_str::<super::Channel>(c).unwrap().serial, 7);
        let p = r#"{"name":"etch","new":true}"#;
        let e = serde_json::from_str::<super::Package>(p).unwrap_err().to_string();
        assert!(e.contains("missing field"), "{e}");
    }
}
