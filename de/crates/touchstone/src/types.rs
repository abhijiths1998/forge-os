//! The words everything else speaks: apps, permissions, decisions.

use std::{fmt, str::FromStr};

use serde::{Deserialize, Serialize};

/// An app's id, as the broker and the portals know it. Dotted, at least three
/// parts (the portals demand it), and safe to use as a file name.
#[derive(Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct AppId(String);

impl AppId {
    pub fn new(id: &str) -> Option<AppId> {
        let parts: Vec<&str> = id.split('.').collect();
        let ok = id.len() <= 200
            && parts.len() >= 3
            && parts.iter().all(|p| {
                !p.is_empty()
                    && !p.starts_with(|c: char| c.is_ascii_digit() || c == '-')
                    && p.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
            });
        ok.then(|| AppId(id.to_string()))
    }

    /// The id for a desktop entry's stem: itself when it already is one,
    /// else `app.local.<stem>`.
    pub fn from_desktop(stem: &str) -> Option<AppId> {
        AppId::new(stem).or_else(|| AppId::new(&format!("app.local.{}", element(stem))))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// Any text as one part of an id.
pub fn element(text: &str) -> String {
    let mut out: String = text.chars().take(40).map(|c| if c.is_ascii_alphanumeric() || c == '-' { c } else { '_' }).collect();
    if out.is_empty() || out.starts_with(|c: char| c.is_ascii_digit() || c == '-') {
        out.insert(0, '_');
    }
    out
}

impl TryFrom<String> for AppId {
    type Error = String;
    fn try_from(s: String) -> Result<Self, String> {
        AppId::new(&s).ok_or_else(|| "not an app id".into())
    }
}

impl From<AppId> for String {
    fn from(a: AppId) -> String {
        a.0
    }
}

impl fmt::Display for AppId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// The folders that can be granted.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Folder {
    Desktop,
    Documents,
    Downloads,
    Music,
    Pictures,
    Videos,
    /// Everything in the home folder that isn't hidden.
    Home,
}

impl Folder {
    pub const ALL: [Folder; 7] =
        [Folder::Desktop, Folder::Documents, Folder::Downloads, Folder::Music, Folder::Pictures, Folder::Videos, Folder::Home];

    /// The name under the home folder (`None`: the home folder itself).
    pub fn dir_name(self) -> Option<&'static str> {
        match self {
            Folder::Desktop => Some("Desktop"),
            Folder::Documents => Some("Documents"),
            Folder::Downloads => Some("Downloads"),
            Folder::Music => Some("Music"),
            Folder::Pictures => Some("Pictures"),
            Folder::Videos => Some("Videos"),
            Folder::Home => None,
        }
    }

    fn word(self) -> &'static str {
        match self {
            Folder::Desktop => "desktop",
            Folder::Documents => "documents",
            Folder::Downloads => "downloads",
            Folder::Music => "music",
            Folder::Pictures => "pictures",
            Folder::Videos => "videos",
            Folder::Home => "home",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub enum Permission {
    Camera,
    Microphone,
    /// See the screen or a window.
    Screen,
    /// Read the clipboard without the user pasting.
    Clipboard,
    Files(Folder),
    Network,
    /// Listen to or type into other apps.
    Input,
    Location,
    Notifications,
}

impl Permission {
    /// Whether the user may give this for that long. Seeing the screen,
    /// reading the clipboard and other apps' keys are never given for good.
    pub fn allows(self, term: Term) -> bool {
        !(term == Term::Always && matches!(self, Permission::Screen | Permission::Clipboard | Permission::Input))
    }
}

impl From<Permission> for String {
    fn from(p: Permission) -> String {
        match p {
            Permission::Camera => "camera".into(),
            Permission::Microphone => "microphone".into(),
            Permission::Screen => "screen".into(),
            Permission::Clipboard => "clipboard".into(),
            Permission::Files(f) => format!("files:{}", f.word()),
            Permission::Network => "network".into(),
            Permission::Input => "input".into(),
            Permission::Location => "location".into(),
            Permission::Notifications => "notifications".into(),
        }
    }
}

impl TryFrom<String> for Permission {
    type Error = String;
    fn try_from(s: String) -> Result<Self, String> {
        s.parse()
    }
}

impl FromStr for Permission {
    type Err = String;
    fn from_str(s: &str) -> Result<Self, String> {
        Ok(match s {
            "camera" => Permission::Camera,
            "microphone" => Permission::Microphone,
            "screen" => Permission::Screen,
            "clipboard" => Permission::Clipboard,
            "network" => Permission::Network,
            "input" => Permission::Input,
            "location" => Permission::Location,
            "notifications" => Permission::Notifications,
            other => {
                let folder = other.strip_prefix("files:").and_then(|w| Folder::ALL.into_iter().find(|f| f.word() == w));
                Permission::Files(folder.ok_or("unknown permission")?)
            }
        })
    }
}

/// How long an "Allow" is for.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Term {
    Once,
    WhileOpen,
    Always,
}

/// What is remembered for an app and a permission. "Once" and "while open"
/// are never written down.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Setting {
    Ask,
    Always,
    Never,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    #[default]
    Contained,
    Full,
}

/// When a change the user made is true.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Effect {
    /// Already true.
    Now,
    /// The folder is gone from the box; files the app already has open (and
    /// the folder it stands in) stay until it restarts.
    NowButOpenFilesStay,
    /// Only true once the app has been closed and opened again.
    NeedsRestart,
}

impl Effect {
    /// The weaker promise of the two.
    pub fn worse(self, other: Effect) -> Effect {
        let rank = |e: Effect| match e {
            Effect::Now => 0,
            Effect::NowButOpenFilesStay => 1,
            Effect::NeedsRestart => 2,
        };
        if rank(other) > rank(self) { other } else { self }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_and_permissions_read_back() {
        assert!(AppId::new("org.forgeos.etch").is_some());
        for bad in ["firefox", "a.b", "a..b.c", "../.etc.x", "a.b.c/d", "a.1b.c", ""] {
            assert!(AppId::new(bad).is_none(), "{bad:?}");
        }
        assert_eq!(AppId::from_desktop("firefox").unwrap().as_str(), "app.local.firefox");
        assert_eq!(AppId::from_desktop("../x y").unwrap().as_str(), "app.local.___x_y");
        for f in Folder::ALL {
            let p = Permission::Files(f);
            assert_eq!(String::from(p).parse::<Permission>().unwrap(), p);
        }
        assert!("files:etc".parse::<Permission>().is_err());
    }
}

/// Where an app came from, as the broker worked it out: the question shows it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum Origin {
    #[default]
    Unknown,
    /// Installed by the package manager (Bloomery, pacman).
    Package,
    Flatpak,
    /// A website added as an app.
    Website,
    DownloadedFile,
    DownloadedPackage,
}
