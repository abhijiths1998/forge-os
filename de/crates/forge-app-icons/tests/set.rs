//! The shipped set itself: its size, its glyphs, its colours and the traps.

use std::collections::HashSet;

use forge_app_icons::{AppKey, Glyph, Icons, MIN_CONTRAST, check_source_svg, contrast_with_white, tile_colours, tile_svg};
use resvg::usvg;

const DATA: &str = include_str!("../data/app-icons.tsv");

fn set() -> Icons {
    Icons::parse(DATA).expect("the shipped set parses")
}

#[test]
fn fifteen_hundred_distinct_apps() {
    let set = set();
    assert_eq!(set.apps().len(), 1500);
    let ids: HashSet<String> = set.apps().iter().map(|a| a.id.to_lowercase()).collect();
    assert_eq!(ids.len(), 1500);
}

/// The bounds of what a glyph draws, without the stroke's own width.
fn bounds(glyph: &Glyph) -> (f32, f32, f32, f32) {
    let paths: String = glyph.layers.iter().map(|(_, d)| format!("<path d=\"{d}\"/>")).collect();
    let svg = format!("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\">{paths}</svg>");
    let tree = usvg::Tree::from_str(&svg, &usvg::Options::default()).expect("glyph parses");
    assert_eq!(tree.root().children().len(), glyph.layers.len(), "{}: a layer draws nothing", glyph.name);
    let b = tree.root().abs_bounding_box();
    (b.left(), b.top(), b.right(), b.bottom())
}

#[test]
fn every_glyph_is_centred_in_the_safe_area() {
    for glyph in set().glyphs() {
        let (l, t, r, b) = bounds(glyph);
        assert!(l >= 0.9 && t >= 0.9 && r <= 23.1 && b <= 23.1, "{}: {l} {t} {r} {b}", glyph.name);
        assert!(((l + r) / 2.0 - 12.0).abs() < 0.2 && ((t + b) / 2.0 - 12.0).abs() < 0.2, "{}: off centre", glyph.name);
        assert!((r - l).max(b - t) >= 16.0, "{}: too small", glyph.name);
    }
}

#[test]
fn every_tile_parses() {
    for glyph in set().glyphs() {
        for small in [false, true] {
            let svg = tile_svg(glyph, "#336699", "#224466", small);
            usvg::Tree::from_str(&svg, &usvg::Options::default()).unwrap_or_else(|e| panic!("{}: {e}", glyph.name));
        }
    }
}

/// The tile must be generate.py's, to the byte, up to the glyph: held against
/// a template generate.py wrote.
#[test]
fn tile_is_generate_pys() {
    let glyph = &set().glyphs()[0].clone();
    for (small, theirs) in [
        (false, include_str!("../../hearth-daemon/icons/org.forgeos.ingot.svg")),
        (true, include_str!("../../hearth-daemon/icons/org.forgeos.ingot.small.svg")),
    ] {
        let ours = tile_svg(glyph, "@FROM@", "@TO@", small);
        let head = |s: &str| s[..s.find("stroke-linejoin=\"round\">").expect("group")].to_string();
        assert_eq!(head(&ours), head(theirs));
    }
}

#[test]
fn white_reads_on_every_brand() {
    for app in set().apps() {
        let (from, to) = tile_colours(app.brand);
        for stop in [from, to] {
            assert!(contrast_with_white(stop) >= MIN_CONTRAST, "{}: {stop:?}", app.id);
        }
    }
    for brand in [[255, 255, 255], [255, 255, 0], [0, 0, 0], [0, 255, 0], [0, 255, 255]] {
        let (from, to) = tile_colours(brand);
        assert!(contrast_with_white(from) >= MIN_CONTRAST && contrast_with_white(to) >= MIN_CONTRAST);
    }
}

fn glyph_for(set: &Icons, key: AppKey) -> Option<String> {
    set.lookup(&key).map(|m| m.glyph.name.clone())
}

fn by_id(set: &Icons, id: &str) -> String {
    glyph_for(set, AppKey { desktop_id: id, ..Default::default() }).unwrap_or_else(|| panic!("{id} not found"))
}

/// Phone apps in Arcticons share these names; none may lend its logo.
#[test]
fn generic_names_get_symbols() {
    let set = set();
    for id in [
        "org.gnome.Boxes",
        "org.gnome.clocks",
        "org.gnome.Calendar",
        "org.gnome.Calculator",
        "org.gnome.Weather",
        "org.gnome.Nautilus",
        "org.gnome.TextEditor",
        "org.gnome.Snapshot",
        "org.gnome.Notes",
        "net.nokyan.Resources",
        "org.gnome.Maps",
        "org.gnome.Contacts",
        "io.github.kolunmi.Bazaar",
        "org.gnome.Music",
        "org.kde.dolphin",
    ] {
        let glyph = by_id(&set, id);
        assert!(glyph.starts_with("lucide:"), "{id} wears {glyph}");
    }
    assert_eq!(by_id(&set, "org.gnome.Boxes"), "lucide:box");
}

#[test]
fn matches_by_each_key() {
    let set = set();
    let firefox = by_id(&set, "firefox");
    for key in [
        AppKey { desktop_id: "org.mozilla.Firefox.desktop", ..Default::default() },
        AppKey { desktop_id: "userapp-x", icon: "/usr/share/pixmaps/firefox.png", ..Default::default() },
        AppKey { desktop_id: "userapp-x", wm_class: "Firefox", ..Default::default() },
        AppKey { desktop_id: "userapp-x", exec: "/usr/bin/firefox %u", ..Default::default() },
    ] {
        assert_eq!(glyph_for(&set, key).as_deref(), Some(firefox.as_str()), "{key:?}");
    }
    assert_ne!(by_id(&set, "code-oss"), by_id(&set, "com.visualstudio.code"));
    assert_eq!(by_id(&set, "steam"), by_id(&set, "com.valvesoftware.Steam"));
}

#[test]
fn launchers_and_theme_names_say_nothing() {
    let set = set();
    for exec in [
        "flatpak run org.mozilla.firefox",
        "/usr/bin/flatpak run --command=firefox x.y.Z",
        "env A=1 firefox",
        "sh -c firefox",
        "bash /opt/run.sh",
        "python3 /opt/x.py",
        "java -jar firefox.jar",
        "electron /opt/app.asar",
        "wine /opt/firefox.exe",
        "steam steam://rungameid/1665460",
    ] {
        let key = AppKey { desktop_id: "userapp-x", exec, ..Default::default() };
        assert_eq!(glyph_for(&set, key), None, "{exec}");
    }
    for icon in ["utilities-terminal", "system-file-manager", "applications-games", "preferences-desktop-theme"] {
        let key = AppKey { desktop_id: "userapp-x", icon, ..Default::default() };
        assert_eq!(glyph_for(&set, key), None, "{icon}");
    }
}

#[test]
fn symbols_for_the_rest() {
    let set = set();
    assert_eq!(set.symbol_for(&["Game"], &[], "Thing").name, "lucide:gamepad-2");
    assert_eq!(set.symbol_for(&["Utility", "TerminalEmulator"], &[], "Thing").name, "lucide:square-terminal");
    assert_eq!(set.symbol_for(&[], &[], "Thing").name, "lucide:app-window");
}

#[test]
fn every_source_drawing_is_only_drawing() {
    for line in include_str!("../snapshot/sources.tsv").lines().filter(|l| !l.starts_with('#')) {
        let (name, svg) = line.split_once('\t').expect("name and drawing");
        assert_eq!(check_source_svg(svg), Ok(()), "{name}");
    }
}
