//! What the person chose on the screens. It holds no secrets.

use serde::{Deserialize, Serialize};

use crate::disk::DiskId;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Mode {
    Erase,
    Beside { forge_bytes: u64 },
    /// Partitions that are there already, by device.
    Own { root: String, esp: Option<String>, boot: Option<String>, home: Option<Home> },
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Home {
    pub part: String,
    /// Erased and made new, or kept with what is on it.
    pub format: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Account {
    pub full_name: String,
    pub username: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Keyboard {
    pub layout: String,
    pub variant: String,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Choice {
    pub disk: DiskId,
    pub mode: Mode,
    pub encrypt: bool,
    pub account: Account,
    pub hostname: String,
    pub locale: String,
    pub timezone: String,
    pub keyboard: Keyboard,
    /// The tier as `forge-tier apply` takes it ("2", "3f", "4m"); empty:
    /// none chosen, and the computer keeps all the software.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub tier: String,
    /// The program groups to download while setting up, by their id in
    /// groups.json.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub groups: Vec<String>,
}

/// The shape of a tier choice: a number from 1 to 4 and a letter or two.
pub fn tier_ok(tier: &str) -> bool {
    let mut chars = tier.chars();
    tier.is_empty() || (chars.next().is_some_and(|c| ('1'..='4').contains(&c)) && tier.len() <= 3 && chars.all(|c| "lfpm".contains(c)))
}

/// (locale, name), as the first screen lists them.
pub const LANGUAGES: &[(&str, &str)] = &[
    ("en_IN.UTF-8", "English (India)"),
    ("en_GB.UTF-8", "English (United Kingdom)"),
    ("en_US.UTF-8", "English (United States)"),
    ("de_DE.UTF-8", "Deutsch"),
    ("fr_FR.UTF-8", "Français"),
    ("hi_IN.UTF-8", "हिन्दी"),
    ("te_IN.UTF-8", "తెలుగు"),
];

/// (layout, variant, console keymap, name). Latin layouts only: the screens
/// that ask for the password must be able to type it.
pub const KEYBOARDS: &[(&str, &str, &str, &str)] = &[
    ("us", "", "us", "English (US)"),
    ("in", "eng", "us", "English (India, with rupee)"),
    ("gb", "", "uk", "English (UK)"),
    ("de", "", "de-latin1", "German"),
    ("fr", "", "fr-latin1", "French"),
    ("es", "", "es", "Spanish"),
    ("it", "", "it", "Italian"),
    ("pt", "", "pt-latin1", "Portuguese"),
    ("br", "", "br-abnt2", "Portuguese (Brazil)"),
    ("se", "", "sv-latin1", "Swedish"),
    ("us", "dvorak", "dvorak", "English (Dvorak)"),
    ("us", "colemak", "colemak", "English (Colemak)"),
];

/// (layout, variant, signs, what to say). The disk is unlocked before the desktop is there,
/// by the start-up screen or, if that can't start, by the console's keymap. For
/// these signs the console's keymap wants other keys than the keyboard does
/// (or waits for a second key), so a disk password must not hold them. Found by
/// comparing `xkbcli compile-keymap` with `loadkeys -b` for every entry above.
pub const AWKWARD_AT_UNLOCK: &[(&str, &str, &str, &str)] = &[
    ("de", "", "~", "With this keyboard the unlock screen may not type ~ the same way. Leave it out of a disk password."),
    ("fr", "", "`~^", "With this keyboard the unlock screen may not type ` ~ or ^ the same way. Leave it out of a disk password."),
    ("it", "", "`~{}", "With this keyboard the unlock screen may not type ` ~ { or } the same way. Leave it out of a disk password."),
    ("se", "", "^~", "With this keyboard the unlock screen may not type ^ or ~ the same way. Leave it out of a disk password."),
];

const RESERVED_USERS: &[&str] = &[
    "root", "liveuser", "daemon", "bin", "sys", "mail", "ftp", "http", "nobody", "dbus", "sddm", "ollama", "polkitd", "avahi", "cups", "git", "wheel", "users", "video",
    "audio", "network", "storage", "lp", "adm", "tty", "disk", "kmem", "log", "proc", "games", "uuidd", "rtkit", "flatpak", "nopasswdlogin", "autologin",
];

pub fn username_problem(u: &str) -> Option<&'static str> {
    let mut chars = u.chars();
    let first_ok = chars.next().is_some_and(|c| c.is_ascii_lowercase() || c == '_');
    if !first_ok || u.len() > 32 || !chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_' || c == '-') {
        Some("A username starts with a small letter and holds small letters, digits, - and _.")
    } else if RESERVED_USERS.contains(&u) || u.starts_with("systemd") {
        Some("That username is used by the system. Choose another.")
    } else {
        None
    }
}

pub fn hostname_problem(h: &str) -> Option<&'static str> {
    let ok = !h.is_empty()
        && h.len() <= 63
        && h.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
        && !h.starts_with('-')
        && !h.ends_with('-')
        && !h.eq_ignore_ascii_case("localhost");
    (!ok).then_some("A computer name holds letters, digits and dashes.")
}

pub fn full_name_problem(n: &str) -> Option<&'static str> {
    // passwd's own separators, and nothing a terminal would act on.
    let ok = !n.trim().is_empty() && n.len() <= 200 && !n.chars().any(|c| c.is_control() || c == ':' || c == ',');
    (!ok).then_some("Enter your name, without : or ,")
}

impl Choice {
    /// The first thing wrong with what was typed.
    pub fn problem(&self) -> Option<&'static str> {
        let timezone_ok = !self.timezone.is_empty()
            && self.timezone.len() < 64
            && self.timezone.split('/').all(|p| !p.is_empty() && !p.starts_with('.') && p.chars().all(|c| c.is_ascii_alphanumeric() || "_+-".contains(c)));
        full_name_problem(&self.account.full_name)
            .or_else(|| username_problem(&self.account.username))
            .or_else(|| hostname_problem(&self.hostname))
            .or_else(|| (!LANGUAGES.iter().any(|l| l.0 == self.locale)).then_some("That language isn't offered."))
            .or_else(|| (!timezone_ok).then_some("That time zone isn't known."))
            .or_else(|| (!tier_ok(&self.tier)).then_some("That choice for this computer isn't offered."))
            .or_else(|| {
                let once = |(i, id): (usize, &String)| !id.is_empty() && !self.groups[..i].contains(id);
                (!self.groups.iter().enumerate().all(once)).then_some("That program group isn't offered.")
            })
            .or_else(|| {
                (!KEYBOARDS.iter().any(|k| k.0 == self.keyboard.layout && k.1 == self.keyboard.variant)).then_some("That keyboard isn't offered.")
            })
    }

    pub fn console_keymap(&self) -> &'static str {
        KEYBOARDS.iter().find(|k| k.0 == self.keyboard.layout && k.1 == self.keyboard.variant).map_or("us", |k| k.2)
    }
}
