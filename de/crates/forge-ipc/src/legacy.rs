//! The names Forge's apps had before 2.0 (docs/RENAME-MAP.md), so that pins,
//! window rules and a still-running old binary are found as the new app.
//! The Dart copy (apps/forge_ui/lib/legacy.dart) is tested against this file.

/// (old app id, new app id).
pub const APP_IDS: &[(&str, &str)] = &[
    ("org.forgeos.browser", "org.forgeos.prospector"),
    ("org.forgeos.files", "org.forgeos.ingot"),
    ("org.forgeos.notes", "org.forgeos.etch"),
    ("org.forgeos.calendar", "org.forgeos.daymark"),
    ("org.forgeos.store", "org.forgeos.bloomery"),
    ("org.forgeos.gaming", "org.forgeos.firebrand"),
    ("org.forgeos.arcade", "org.forgeos.cinder"),
    ("org.forgeos.shot", "org.forgeos.hallmark"),
    ("org.forgeos.themes", "org.forgeos.patina"),
    ("org.forgeos.thermal", "org.forgeos.quench"),
    ("org.forgeos.launcher", "org.forgeos.firesteel"),
    ("org.forgeos.desktopsettings", "org.forgeos.temper"),
    ("org.forgeos.welcome", "org.forgeos.firstheat"),
    ("org.forgeos.code", "org.forgeos.smithy"),
    ("org.forgeos.emacs", "org.forgeos.drophammer"),
];

/// The id an app goes by now. A `.desktop` suffix or a rule's trailing `*`
/// is kept; any other id is returned as it is.
pub fn app_id(id: &str) -> String {
    let stem = id.strip_suffix(".desktop").or_else(|| id.strip_suffix('*')).unwrap_or(id);
    match APP_IDS.iter().find(|(old, _)| *old == stem) {
        Some((_, new)) => format!("{new}{}", &id[stem.len()..]),
        None => id.to_string(),
    }
}

/// The old id a new one had.
pub fn old_app_id(id: &str) -> Option<&'static str> {
    APP_IDS.iter().find(|(_, new)| *new == id).map(|(old, _)| *old)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn old_ids_map_to_new() {
        assert_eq!(app_id("org.forgeos.files"), "org.forgeos.ingot");
        assert_eq!(app_id("org.forgeos.files.desktop"), "org.forgeos.ingot.desktop");
        assert_eq!(app_id("org.forgeos.notes*"), "org.forgeos.etch*");
        assert_eq!(app_id("org.forgeos.ingot"), "org.forgeos.ingot");
        assert_eq!(app_id("org.forgeos.meniscus"), "org.forgeos.meniscus");
        assert_eq!(app_id("org.forgeos.filesystem"), "org.forgeos.filesystem");
        assert_eq!(app_id("org.forgeos.*"), "org.forgeos.*");
        assert_eq!(app_id(""), "");
        assert_eq!(old_app_id("org.forgeos.ingot"), Some("org.forgeos.files"));
    }

    /// An old forge.toml: its pins and rules come out under the new ids, and
    /// its commands stay (the old commands are links).
    #[test]
    fn old_config_reads_as_new() {
        let c = crate::Config::parse(concat!(
            "[default_apps]\nbrowser = \"forge-browser\"\n",
            "[dock]\npinned = [\"org.forgeos.files\", \"org.forgeos.browser.desktop\", \"firefox\", \"org.forgeos.ingot\"]\n",
            "[panel]\npinned = [\"org.forgeos.gaming\"]\n",
            "[[window_rules]]\napp_id = \"org.forgeos.notes\"\nfloat = true\n",
            "[keybinds]\n\"Super+E\" = \"spawn forge-files\"\n",
        ))
        .unwrap();
        assert_eq!(c.dock.pinned.unwrap(), ["org.forgeos.ingot", "org.forgeos.prospector.desktop", "firefox"]);
        assert_eq!(c.panel.pinned, ["org.forgeos.firebrand"]);
        assert_eq!(c.window_rules[0].app_id, "org.forgeos.etch");
        assert_eq!(c.default_apps.browser, "forge-browser");
    }
}
