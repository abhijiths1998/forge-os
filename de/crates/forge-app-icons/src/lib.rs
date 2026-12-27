//! ForgeDE's uniform app icons (de/docs/design/still-water/ICONS.md): every
//! app on Forge's own tile with a white glyph, and only the glyph differs.
//!
//! The set is one text file (data/app-icons.tsv, installed to
//! /usr/share/forge/app-icons), written by `forge-app-icons-gen` from the
//! committed snapshot. This library loads it, finds the glyph for an
//! installed app and draws the tile. It has no dependencies.
//!
//! The file, one record a line, tab separated:
//! `G name layer…` a glyph, each layer `s d` (stroked), `f d` (filled) or
//! `e d` (filled, even-odd), `d` in a 24-unit box;
//! `A desktop-id glyph brand name aliases` an app, most used first;
//! `C category glyph` the symbol for apps outside the set.

mod colour;

pub use colour::{MIN_CONTRAST, contrast_with_white, tile_colours};

use std::{collections::HashMap, fmt::Write as _, io, path::Path};

/// Where packages install the set.
pub const SYSTEM_DATA: &str = "/usr/share/forge/app-icons/app-icons.tsv";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Paint {
    Stroke,
    Fill,
    EvenOdd,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Glyph {
    /// `source:name`, such as `lucide:wine`.
    pub name: String,
    /// Path data in a 24-unit box; only ever path commands and numbers.
    pub layers: Vec<(Paint, String)>,
}

#[derive(Debug)]
pub struct App {
    pub id: String,
    pub name: String,
    pub glyph: usize,
    pub brand: [u8; 3],
    pub aliases: Vec<String>,
}

#[derive(Debug, Clone, Copy)]
pub struct Match<'a> {
    pub glyph: &'a Glyph,
    pub brand: [u8; 3],
}

/// What is known about an installed app; an unknown field is "".
#[derive(Debug, Clone, Copy, Default)]
pub struct AppKey<'a> {
    /// The desktop file's name, with or without `.desktop`.
    pub desktop_id: &'a str,
    /// `Icon=`: a theme name or a path.
    pub icon: &'a str,
    /// `Exec=`, whole.
    pub exec: &'a str,
    /// `StartupWMClass=`.
    pub wm_class: &'a str,
}

#[derive(Debug)]
pub struct Icons {
    glyphs: Vec<Glyph>,
    apps: Vec<App>,
    categories: Vec<(String, usize)>,
    ids: HashMap<String, usize>,
    aliases: HashMap<String, usize>,
    /// The user's own rows, by every key they name: (glyph, brand).
    own: HashMap<String, (usize, [u8; 3])>,
}

/// Programs that run other programs: their name says nothing about the app.
const LAUNCHERS: &[&str] = &[
    "flatpak", "snap", "env", "sh", "bash", "zsh", "dash", "fish", "python", "pythonw", "perl",
    "ruby", "node", "java", "javaw", "electron", "wine", "wine64", "mono", "dotnet", "gtk-launch",
    "xdg-open", "gio", "dbus-launch", "dbus-send", "systemd-run", "sudo", "pkexec", "nohup",
    "setsid", "nice", "gamemoderun", "mangohud", "prime-run", "gamescope", "proton", "umu-run",
    "kde-open", "kstart", "kcmshell5", "kcmshell6", "appimage-run",
];

/// Freedesktop theme names that many unrelated apps share.
const GENERIC_PREFIXES: &[&str] = &[
    "accessories-", "applications-", "folder-", "internet-", "multimedia-", "office-",
    "preferences-", "system-", "utilities-",
];
const GENERIC_ICONS: &[&str] = &[
    "application-default-icon", "application-x-executable", "exec", "icon", "logo", "web-browser",
    "text-editor", "terminal", "help-browser", "image-viewer", "package-x-generic",
];

fn is_generic_icon(name: &str) -> bool {
    GENERIC_ICONS.contains(&name) || GENERIC_PREFIXES.iter().any(|p| name.starts_with(p))
}

/// The program's own name if `exec` starts the app directly, else None.
fn exec_binary(exec: &str) -> Option<String> {
    let exec = exec.trim_start();
    let (first, rest) = match exec.strip_prefix('"') {
        Some(quoted) => quoted.split_once('"')?,
        None => exec.split_once(char::is_whitespace).unwrap_or((exec, "")),
    };
    let bin = first.rsplit('/').next()?.to_lowercase();
    // python3, python3.12, electron35 and the like.
    let stem = bin.trim_end_matches(|c: char| c.is_ascii_digit() || c == '.');
    if bin.is_empty() || LAUNCHERS.contains(&bin.as_str()) || LAUNCHERS.contains(&stem) {
        return None;
    }
    // "steam steam://rungameid/…" is a game, not Steam.
    if bin == "steam" && rest.split_whitespace().any(|a| !a.starts_with('%')) {
        return None;
    }
    Some(bin)
}

fn bare_id(id: &str) -> String {
    let id = id.to_lowercase();
    id.strip_suffix(".desktop").map(str::to_string).unwrap_or(id)
}

fn icon_name(icon: &str) -> String {
    let file = icon.rsplit('/').next().unwrap_or(icon).to_lowercase();
    match file.rsplit_once('.') {
        Some((stem, "png" | "svg" | "svgz" | "xpm" | "ico")) => stem.to_string(),
        _ => file,
    }
}

/// Path data holds commands and numbers, nothing that could leave the
/// attribute it is written into.
pub fn safe_path_data(d: &str) -> bool {
    !d.is_empty() && d.bytes().all(|b| b"MmLlHhVvCcSsQqTtAaZz0123456789.,- e".contains(&b))
}

/// Refuses a source drawing that carries anything but drawing: scripts,
/// links, references to other files, entities or embedded pictures.
pub fn check_source_svg(svg: &str) -> Result<(), &'static str> {
    let s = svg.to_ascii_lowercase();
    for (bad, why) in [
        ("<script", "script"),
        ("<!entity", "entity"),
        ("<!doctype", "doctype"),
        ("<foreignobject", "foreignObject"),
        ("<image", "embedded image"),
        ("<a ", "link"),
        ("<use", "reference"),
        ("href", "href"),
        ("@import", "style import"),
        ("javascript:", "javascript"),
        ("data:", "data URI"),
    ] {
        if s.contains(bad) {
            return Err(why);
        }
    }
    // url(#id) stays inside the file; any other url() does not.
    if s.match_indices("url(").any(|(i, _)| !s[i + 4..].trim_start_matches(['"', '\'']).starts_with('#')) {
        return Err("external url");
    }
    // Event handler attributes: a space, "on", letters, "=".
    for (i, _) in s.match_indices("on") {
        let spaced = s[..i].ends_with(char::is_whitespace);
        let rest = s[i + 2..].trim_start_matches(|c: char| c.is_ascii_lowercase());
        if spaced && rest.len() < s.len() - i - 2 && rest.trim_start().starts_with('=') {
            return Err("event handler");
        }
    }
    Ok(())
}

fn parse_hex(s: &str) -> Option<[u8; 3]> {
    let n = u32::from_str_radix(s.get(..6).filter(|_| s.len() == 6)?, 16).ok()?;
    Some([(n >> 16) as u8, (n >> 8) as u8, n as u8])
}

impl Icons {
    pub fn load(path: &Path) -> io::Result<Self> {
        let text = std::fs::read_to_string(path)?;
        Self::parse(&text).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))
    }

    /// Reads the set; a duplicated alias or a bad glyph is an error.
    pub fn parse(text: &str) -> Result<Self, String> {
        let mut set = Icons {
            glyphs: Vec::new(),
            apps: Vec::new(),
            categories: Vec::new(),
            ids: HashMap::new(),
            aliases: HashMap::new(),
            own: HashMap::new(),
        };
        let mut by_name: HashMap<&str, usize> = HashMap::new();
        for (n, line) in text.lines().enumerate() {
            let bad = |what: &str| format!("line {}: {what}", n + 1);
            let mut f = line.split('\t');
            match f.next() {
                Some("G") => {
                    let name = f.next().ok_or_else(|| bad("no glyph name"))?;
                    let mut layers = Vec::new();
                    for layer in f {
                        let (paint, d) = layer.split_once(' ').ok_or_else(|| bad("bad layer"))?;
                        let paint = match paint {
                            "s" => Paint::Stroke,
                            "f" => Paint::Fill,
                            "e" => Paint::EvenOdd,
                            _ => return Err(bad("unknown paint")),
                        };
                        if !safe_path_data(d) {
                            return Err(bad("unsafe path data"));
                        }
                        layers.push((paint, d.to_string()));
                    }
                    if layers.is_empty() || by_name.insert(name, set.glyphs.len()).is_some() {
                        return Err(bad("empty or repeated glyph"));
                    }
                    set.glyphs.push(Glyph { name: name.to_string(), layers });
                }
                Some("A") => {
                    let mut next = || f.next().ok_or_else(|| bad("short app record"));
                    let (id, glyph, hex, name, aliases) = (next()?, next()?, next()?, next()?, next()?);
                    let at = set.apps.len();
                    if set.ids.insert(id.to_lowercase(), at).is_some()
                        || set.aliases.insert(id.to_lowercase(), at).is_some_and(|o| o != at)
                    {
                        return Err(bad(&format!("id {id} already taken")));
                    }
                    let aliases: Vec<String> =
                        aliases.split(',').filter(|a| !a.is_empty()).map(str::to_string).collect();
                    for a in &aliases {
                        if set.aliases.insert(a.to_lowercase(), at).is_some_and(|o| o != at) {
                            return Err(bad(&format!("alias {a} already taken")));
                        }
                    }
                    set.apps.push(App {
                        id: id.to_string(),
                        name: name.to_string(),
                        glyph: *by_name.get(glyph).ok_or_else(|| bad("unknown glyph"))?,
                        brand: parse_hex(hex).ok_or_else(|| bad("bad colour"))?,
                        aliases,
                    });
                }
                Some("C") => {
                    let (Some(cat), Some(glyph)) = (f.next(), f.next()) else {
                        return Err(bad("short category record"));
                    };
                    let glyph = *by_name.get(glyph).ok_or_else(|| bad("unknown glyph"))?;
                    set.categories.push((cat.to_lowercase(), glyph));
                }
                Some(s) if s.is_empty() || s.starts_with('#') => {}
                _ => return Err(bad("unknown record")),
            }
        }
        if set.categories.iter().all(|(c, _)| c != "*") {
            return Err("no fallback symbol".into());
        }
        Ok(set)
    }

    /// The user's own file: `id name glyph brand aliases`, tab separated,
    /// the glyph any one in the set. Its rows win over the set's. A broken
    /// line is skipped and reported.
    pub fn personal(&mut self, text: &str) -> Vec<String> {
        let mut skipped = Vec::new();
        for (n, line) in text.lines().enumerate() {
            if line.trim().is_empty() || line.starts_with('#') {
                continue;
            }
            let f: Vec<&str> = line.split('\t').map(str::trim).collect();
            let row = (f.len() >= 4 && !f[0].is_empty())
                .then(|| {
                    let glyph = self.glyphs.iter().position(|g| g.name == f[2])?;
                    Some((glyph, parse_hex(f[3].trim_start_matches('#'))?))
                })
                .flatten();
            let Some(row) = row else {
                skipped.push(format!("line {}: not `id name glyph brand aliases` with a known glyph", n + 1));
                continue;
            };
            let aliases = f.get(4).copied().unwrap_or_default();
            for key in std::iter::once(f[0]).chain(aliases.split(',')).filter(|k| !k.is_empty()) {
                self.own.insert(bare_id(key), row);
            }
        }
        skipped
    }

    /// The set's app for an installed one: by desktop id, then icon name,
    pub fn apps(&self) -> &[App] {
        &self.apps
    }

    pub fn glyphs(&self) -> &[Glyph] {
        &self.glyphs
    }

    pub fn glyph_of(&self, app: &App) -> &Glyph {
        &self.glyphs[app.glyph]
    }

    fn found(&self, at: usize) -> Match<'_> {
        let app = &self.apps[at];
        Match { glyph: &self.glyphs[app.glyph], brand: app.brand }
    }

    /// The set's app for an installed one: by desktop id, then icon name,
    /// window class, and last the program it runs. The user's own rows are
    /// asked about every one of those first.
    pub fn lookup(&self, key: &AppKey) -> Option<Match<'_>> {
        let keys = [
            Some(bare_id(key.desktop_id)),
            Some(icon_name(key.icon)).filter(|i| !is_generic_icon(i)),
            Some(key.wm_class.to_lowercase()),
            exec_binary(key.exec),
        ];
        let keys = || keys.iter().flatten().filter(|k| !k.is_empty());
        if let Some(&(glyph, brand)) = keys().find_map(|k| self.own.get(k)) {
            return Some(Match { glyph: &self.glyphs[glyph], brand });
        }
        keys().find_map(|k| self.aliases.get(k)).map(|&at| self.found(at))
    }

    /// A symbol for an app the set does not know and that has no icon: from
    /// its name, keywords and desktop categories.
    pub fn symbol_for(&self, categories: &[&str], keywords: &[&str], name: &str) -> &Glyph {
        let mut words: Vec<String> = name.split_whitespace().map(str::to_lowercase).collect();
        words.extend(keywords.iter().map(|k| k.to_lowercase()));
        // Desktop categories go from broad to narrow.
        words.extend(categories.iter().rev().map(|c| c.to_lowercase()));
        let at = words
            .iter()
            .find_map(|w| self.categories.iter().find(|(c, _)| c == w))
            .or_else(|| self.categories.iter().find(|(c, _)| c == "*"))
            .map(|&(_, g)| g);
        &self.glyphs[at.expect("parse() requires a fallback")]
    }
}

/// A CSS 160deg linear gradient across the 50-unit tile, as SVG end points.
const GRADIENT: &str = "x1=\"14.041\" y1=\"-5.11\" x2=\"35.959\" y2=\"55.11\"";

/// The tile itself, open: gradient and top highlight.
fn tile_head(ns: &str, from: &str, to: &str) -> String {
    format!(
        "<svg xmlns=\"http://www.w3.org/2000/svg\"{ns} width=\"50\" height=\"50\" viewBox=\"0 0 50 50\">\
         <defs><linearGradient id=\"g\" gradientUnits=\"userSpaceOnUse\" {GRADIENT}>\
         <stop offset=\"0\" stop-color=\"{from}\"/><stop offset=\"1\" stop-color=\"{to}\"/></linearGradient></defs>\
         <rect width=\"50\" height=\"50\" rx=\"14.5\" fill=\"url(#g)\"/>\
         <path d=\"M0 14.5A14.5 14.5 0 0 1 14.5 0H35.5A14.5 14.5 0 0 1 50 14.5\
         A14.5 13.5 0 0 0 35.5 1H14.5A14.5 13.5 0 0 0 0 14.5Z\" fill=\"#ffffff\" fill-opacity=\"0.4\"/>"
    )
}

/// An app's own logo (a PNG, base64) on the tile, at 62 % of it (68 % small).
pub fn logo_tile_svg(png_base64: &str, from: &str, to: &str, small: bool) -> String {
    let size = if small { 34.0 } else { 31.0 };
    let at = (50.0 - size) / 2.0;
    format!(
        "{}<image x=\"{at:?}\" y=\"{at:?}\" width=\"{size:?}\" height=\"{size:?}\" xlink:href=\"data:image/png;base64,{png_base64}\"/></svg>\n",
        tile_head(" xmlns:xlink=\"http://www.w3.org/1999/xlink\"", from, to)
    )
}

/// One icon on a 50-unit tile, as branding-source/icons/generate.py's
/// `tile()`. `small` (16 and 24 px) draws the glyph larger and heavier.
/// `from` and `to` are `#rrggbb` (or generate.py's `@FROM@`/`@TO@`).
pub fn tile_svg(glyph: &Glyph, from: &str, to: &str, small: bool) -> String {
    let (size, stroke) = if small { (32.0, "2.3") } else { (25.0, "1.9") };
    let scale = (size / 24.0 * 100000.0_f64).round() / 100000.0;
    let at = (50.0 - size) / 2.0;
    let mut out = tile_head("", from, to);
    let _ = write!(
        out,
        "<g transform=\"translate({at:?} {at:?}) scale({scale})\" fill=\"none\" stroke=\"#ffffff\" \
         stroke-width=\"{stroke}\" stroke-linecap=\"round\" stroke-linejoin=\"round\">"
    );
    for (paint, d) in &glyph.layers {
        let extra = match paint {
            Paint::Stroke => "",
            Paint::Fill => " fill=\"#ffffff\" stroke=\"none\"",
            Paint::EvenOdd => " fill=\"#ffffff\" fill-rule=\"evenodd\" stroke=\"none\"",
        };
        let _ = write!(out, "<path d=\"{d}\"{extra}/>");
    }
    out.push_str("</g></svg>\n");
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exec_binary_skips_launchers() {
        for exec in [
            "flatpak run org.mozilla.firefox",
            "/usr/bin/flatpak run --command=vlc org.videolan.VLC",
            "env FOO=1 firefox",
            "sh -c firefox",
            "python3.12 /opt/x.py",
            "electron35 app.asar",
            "java -jar x.jar",
            "wine start x.exe",
            "steam steam://rungameid/1",
        ] {
            assert_eq!(exec_binary(exec), None, "{exec}");
        }
        assert_eq!(exec_binary("/usr/bin/steam %U").as_deref(), Some("steam"));
        assert_eq!(exec_binary("\"/opt/My App/thing\" --x").as_deref(), Some("thing"));
    }

    #[test]
    fn sanitiser() {
        let ok = "<svg xmlns=\"http://www.w3.org/2000/svg\"><style>.a{fill:none}</style><path d=\"M0 0h1\"/></svg>";
        assert_eq!(check_source_svg(ok), Ok(()));
        for bad in [
            "<svg><script>x()</script></svg>",
            "<svg><a href=\"http://x\"><path/></a></svg>",
            "<svg><use xlink:href=\"o.svg#a\"/></svg>",
            "<svg onload=\"x()\"/>",
            "<svg><path style=\"fill:url(http://x/y)\"/></svg>",
            "<!DOCTYPE svg [<!ENTITY a \"b\">]><svg/>",
            "<svg><style>@import 'x.css';</style></svg>",
            "<svg><image/></svg>",
        ] {
            assert!(check_source_svg(bad).is_err(), "{bad}");
        }
        assert!(!safe_path_data("M0 0\"/><script>"));
        assert!(Icons::parse("G\tx\ts M0 0\" onload=\"\nC\t*\tx").is_err());
    }

    #[test]
    fn personal_rows_win_and_broken_ones_are_skipped() {
        let mut set = Icons::parse("G\tg\ts M0 0h1\nG\th\ts M0 0h2\nC\t*\tg\nA\ta\tg\t000000\tA\tz\n").unwrap();
        let skipped = set.personal("# id name glyph brand aliases\nmine\tMine\th\t#102030\tz,other\nbad\nb\tB\tnope\t000000\t\nc\tC\th\tzz\n\n");
        assert_eq!(skipped.len(), 3, "{skipped:?}");
        // By an alias the set also names, even when the id matches the set's.
        let m = set.lookup(&AppKey { desktop_id: "a", wm_class: "Z", ..Default::default() }).unwrap();
        assert_eq!((m.glyph.name.as_str(), m.brand), ("h", [0x10, 0x20, 0x30]));
        assert_eq!(set.lookup(&AppKey { desktop_id: "a", ..Default::default() }).unwrap().glyph.name, "g");
        assert_eq!(set.lookup(&AppKey { desktop_id: "mine.desktop", ..Default::default() }).unwrap().glyph.name, "h");
    }

    #[test]
    fn alias_collisions_fail() {
        let base = "G\tg\ts M0 0h1\nC\t*\tg\nA\ta\tg\t000000\tA\tz\n";
        assert!(Icons::parse(base).is_ok());
        for clash in ["A\tb\tg\t000000\tB\tZ\n", "A\tz\tg\t000000\tB\t\n", "A\ta\tg\t000000\tB\t\n"] {
            assert!(Icons::parse(&format!("{base}{clash}")).is_err(), "{clash}");
        }
    }
}
