//! Passwords and the recovery key (safety rule 6). They are never in a plan,
//! an argument, a file or the log: `Secret` prints as stars and can't be
//! serialised.

use crate::choice::{AWKWARD_AT_UNLOCK, Keyboard};

/// Characters of the recovery key: no 0/O, 1/I to misread.
const ALPHABET: &[u8; 32] = b"23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
pub const KEY_GROUPS: usize = 8;

#[derive(Clone)]
pub struct Secret(String);

impl Secret {
    pub fn new(s: impl Into<String>) -> Secret {
        Secret(s.into())
    }

    pub fn expose(&self) -> &str {
        &self.0
    }
}

impl std::fmt::Debug for Secret {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("***")
    }
}

impl Drop for Secret {
    fn drop(&mut self) {
        // SAFETY: zeroes are valid UTF-8.
        for b in unsafe { self.0.as_bytes_mut() } {
            // SAFETY: a plain write through a live reference.
            unsafe { std::ptr::write_volatile(b, 0) };
        }
    }
}

/// Eight groups of four, 160 bits, typed with its dashes.
pub fn recovery_key() -> Result<Secret, String> {
    let mut random = [0u8; KEY_GROUPS * 4];
    getrandom::fill(&mut random).map_err(|e| format!("no randomness: {e}"))?;
    let chars: Vec<u8> = random.iter().map(|b| ALPHABET[usize::from(b % 32)]).collect();
    Ok(Secret(chars.chunks(4).map(|c| String::from_utf8_lossy(c).into_owned()).collect::<Vec<_>>().join("-")))
}

/// Why this password can't be used, if it can't.
pub fn password_problem(password: &str, encrypt: bool, keyboard: &Keyboard) -> Option<&'static str> {
    let awkward = AWKWARD_AT_UNLOCK.iter().find(|a| a.0 == keyboard.layout && a.1 == keyboard.variant);
    if password.chars().count() < 8 {
        Some("Use at least 8 characters.")
    } else if password.chars().any(char::is_control) || password.len() > 500 {
        Some("That password can't be used.")
    } else if encrypt && !password.bytes().all(|b| (0x20..0x7f).contains(&b)) {
        // The unlock screen has only the plain keyboard map.
        Some("To lock the disk, use letters, digits and signs found on an English keyboard.")
    } else {
        awkward.filter(|a| encrypt && password.chars().any(|c| a.2.contains(c))).map(|a| a.3)
    }
}
