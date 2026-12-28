//! One icon style for all apps (appearance.uniform_icons, the second half of
//! de/docs/design/still-water/ICONS.md): every installed app's glyph on
//! Forge's tile, written to `$XDG_DATA_HOME/forge/app-icons/<desktop id>.svg`
//! (`small/` holds the 16 and 24 px drawing). The shell's app list prefers
//! these; no icon theme folder is touched. As in icons.rs, a manifest with
//! hashes keeps a file the user edited the user's.
//!
//! Redrawn at start, when the settings or the theme change, and when an
//! applications folder changes (inotify).

use std::{
    collections::{BTreeMap, HashMap, HashSet},
    ffi::OsStr,
    path::{Component, Path, PathBuf},
    sync::Once,
    time::Duration,
};

use base64::Engine;
use forge_app_icons::{AppKey, Icons, SYSTEM_DATA, logo_tile_svg, tile_colours, tile_svg};
use forge_ipc::{
    Config,
    apps::{App, IconLookup, data_dirs, scan_in, tiles_dir},
};
use futures_util::StreamExt;
use inotify::{EventMask, Inotify, WatchDescriptor, WatchMask, Watches};

use crate::{
    icons::{self, FAMILY, Family, Manifest, Rgb, hash, ours, write_atomic},
    state::Ctx,
    util::{config_dir, state_dir},
};

/// The user's own rows, in the config folder.
const PERSONAL: &str = "app-icons.tsv";
/// Larger logo files are not opened.
const LOGO_BYTES: u64 = 1 << 20;
/// Pixels a side: the logo as it is put into a tile.
const LOGO_SIDE: u32 = 192;
/// Behind a logo or symbol of an app with no brand colour.
const SLATE: [u8; 3] = [0x64, 0x70, 0x80];

/// Where the tiles go, and what remembers them.
struct Places {
    tiles: PathBuf,
    manifest: PathBuf,
}

/// How the tiles are coloured.
#[derive(Clone, Copy)]
enum Colours {
    Accent { accent: Rgb, dark: bool },
    Brand,
}

/// A desktop id is a file's name and nothing more: it cannot leave the folder.
fn safe_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 200
        && !id.starts_with('.')
        && !id.chars().any(|c| c.is_control() || c == '/' || c == '\\')
        && matches!(Path::new(id).components().collect::<Vec<_>>()[..], [Component::Normal(_)])
}

/// Apps that keep their own art: Steam's games, Forge's apps and games.
fn keeps_its_art(app: &App) -> bool {
    [app.id.as_str(), app.icon.as_str()]
        .iter()
        .any(|n| n.starts_with("steam_icon_") || n.starts_with("org.forgeos.") || FAMILY.iter().any(|f| f.name == *n))
}

/// The app's own step away from the accent: eight hues by four lightnesses,
/// picked by its id, so it keeps its colour and neighbours likely differ.
fn family_of(id: &str) -> Family {
    let h = u64::from_str_radix(&hash(id.as_bytes()), 16).unwrap_or(0);
    // FNV's low bits follow the last letter too closely.
    let h = h ^ (h >> 29);
    Family {
        name: "",
        hue: ((h % 8) as f64 - 3.0) * 20.0,
        light: (((h >> 3) % 4) as f64 - 2.0) * 0.04,
        chroma: 1.0,
        full: "",
        small: "",
    }
}

fn stops(colours: Colours, id: &str, brand: [u8; 3]) -> (String, String) {
    match colours {
        Colours::Accent { accent, dark } => {
            let (from, to) = icons::tones(accent, dark, &family_of(id));
            (icons::hex(from), icons::hex(to))
        }
        Colours::Brand => {
            let (from, to) = tile_colours(brand);
            let hex = |[r, g, b]: [u8; 3]| format!("#{r:02x}{g:02x}{b:02x}");
            (hex(from), hex(to))
        }
    }
}

/// A PNG that decodes, at most 1024 px a side.
fn checked_png(bytes: Vec<u8>) -> Option<Vec<u8>> {
    let mut reader = png::Decoder::new(std::io::Cursor::new(&bytes)).read_info().ok()?;
    let (w, h) = (reader.info().width, reader.info().height);
    if w == 0 || h == 0 || w > 1024 || h > 1024 {
        return None;
    }
    let mut pixels = vec![0; reader.output_buffer_size()?];
    reader.next_frame(&mut pixels).ok()?;
    drop(reader);
    Some(bytes)
}

/// An SVG drawn to a PNG. Nothing outside the file is read: no linked or
/// embedded pictures, no fonts.
pub(crate) fn drawn_svg(bytes: &[u8]) -> Option<Vec<u8>> {
    use resvg::{tiny_skia, usvg};
    // Compressed files can unpack to anything.
    if bytes.starts_with(&[0x1f, 0x8b]) {
        return None;
    }
    let options = usvg::Options {
        image_href_resolver: usvg::ImageHrefResolver {
            resolve_data: Box::new(|_, _, _| None),
            resolve_string: Box::new(|_, _| None),
        },
        ..Default::default()
    };
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let tree = usvg::Tree::from_data(bytes, &options).ok()?;
        let size = tree.size();
        let scale = LOGO_SIDE as f32 / size.width().max(size.height());
        let (x, y) = ((LOGO_SIDE as f32 - size.width() * scale) / 2.0, (LOGO_SIDE as f32 - size.height() * scale) / 2.0);
        let mut pixmap = tiny_skia::Pixmap::new(LOGO_SIDE, LOGO_SIDE)?;
        resvg::render(&tree, tiny_skia::Transform::from_row(scale, 0.0, 0.0, scale, x, y), &mut pixmap.as_mut());
        if pixmap.pixels().iter().all(|p| p.alpha() == 0) {
            return None;
        }
        pixmap.encode_png().ok()
    }))
    .ok()
    .flatten()
}

/// The app's own logo, ready to be put into a tile.
fn logo(path: &str) -> Option<String> {
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() > LOGO_BYTES {
        return None;
    }
    let bytes = std::fs::read(path).ok()?;
    let png = if path.ends_with(".svg") { drawn_svg(&bytes)? } else { checked_png(bytes)? };
    Some(base64::engine::general_purpose::STANDARD.encode(png))
}

fn strs(v: &[String]) -> Vec<&str> {
    v.iter().map(String::as_str).collect()
}

/// Every tile there should be: path below the folder -> contents.
fn render(set: &Icons, apps: &[App], lookup: &IconLookup, colours: Colours) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    for app in apps.iter().filter(|a| safe_id(&a.id)) {
        let found = || lookup.find(&app.icon).or_else(|| lookup.find(&app.id));
        let symbol = || {
            set.symbol_for(&strs(&app.categories), &strs(&app.keywords), &app.name)
        };
        let glyph;
        let mut picture = None;
        let mut brand = SLATE;
        if keeps_its_art(app) {
            if found().is_some() {
                continue;
            }
            glyph = symbol();
        } else if let Some(m) = set.lookup(&AppKey { desktop_id: &app.id, icon: &app.icon, exec: &app.exec, wm_class: &app.wm_class }) {
            (glyph, brand) = (m.glyph, m.brand);
        } else if let Some(path) = found() {
            // One that can't be embedded safely stays as it is.
            let Some(p) = logo(&path) else { continue };
            picture = Some(p);
            glyph = symbol();
        } else {
            glyph = symbol();
        }
        let (from, to) = stops(colours, &app.id, brand);
        for (rel, small) in [(format!("{}.svg", app.id), false), (format!("small/{}.svg", app.id), true)] {
            let svg = match &picture {
                Some(p) => logo_tile_svg(p, &from, &to, small),
                None => tile_svg(glyph, &from, &to, small),
            };
            out.insert(rel, svg);
        }
    }
    out
}

/// Brings the folder to `want`, writing only what differs and removing only
/// what is still as we wrote it. True if anything changed.
fn apply(places: &Places, want: BTreeMap<String, String>) -> std::io::Result<bool> {
    let old: Manifest = std::fs::read_to_string(&places.manifest).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    let mut new = Manifest::default();
    let mut changed = false;
    for (rel, text) in want {
        let path = places.tiles.join(&rel);
        let now = std::fs::read(&path).ok();
        if now.as_deref() != Some(text.as_bytes()) {
            if !ours(&path, &rel, &old) {
                continue;
            }
            write_atomic(&path, &text)?;
            changed = true;
        }
        new.files.insert(rel, hash(text.as_bytes()));
    }
    for rel in old.files.keys().filter(|rel| !new.files.contains_key(*rel)) {
        let path = places.tiles.join(rel);
        if ours(&path, rel, &old) && std::fs::remove_file(&path).is_ok() {
            changed = true;
        }
    }
    if new.files.is_empty() {
        let _ = std::fs::remove_file(&places.manifest);
    } else if new.files != old.files {
        write_atomic(&places.manifest, &serde_json::to_string(&new).unwrap_or_default())?;
    }
    Ok(changed)
}

/// The set and the user's rows over it; None (said once) if not installed.
fn load(data: &Path, personal: &Path) -> Option<Icons> {
    static MISSING: Once = Once::new();
    let mut set = match Icons::load(data) {
        Ok(s) => s,
        Err(e) => {
            MISSING.call_once(|| tracing::warn!("app icons: {}: {e}; apps keep their own icons", data.display()));
            return None;
        }
    };
    if std::fs::metadata(personal).is_ok_and(|m| m.is_file() && m.len() <= LOGO_BYTES)
        && let Ok(text) = std::fs::read_to_string(personal)
    {
        for why in set.personal(&text) {
            tracing::warn!("app icons: {}: skipped {why}", personal.display());
        }
    }
    Some(set)
}

/// Brings the tiles up to what these settings ask for.
fn update(config: &Config, theme: Option<&str>, data: &Path, personal: &Path, dirs: &[PathBuf], places: &Places) -> bool {
    let want = config
        .appearance
        .uniform_icons
        .then(|| load(data, personal))
        .flatten()
        .map(|set| {
            let (accent, dark) = icons::shown(config, theme);
            let colours = match icons::parse_hex(&accent) {
                Some(accent) if config.appearance.app_icons != "original" => Colours::Accent { accent, dark },
                _ => Colours::Brand,
            };
            render(&set, &scan_in(dirs), &IconLookup::new(&config.appearance.icon_theme), colours)
        })
        .unwrap_or_default();
    match apply(places, want) {
        Ok(changed) => changed,
        Err(e) => {
            tracing::warn!("app icons: {e}");
            false
        }
    }
}

/// Reads the settings and the installed apps and brings the tiles up to date.
/// Blocking.
fn refresh() -> bool {
    let (config, error) = Config::load();
    if error.is_some() {
        // Half-written or broken: leave what there is.
        return false;
    }
    let data = std::env::var_os("FORGE_APP_ICONS").map(PathBuf::from).unwrap_or_else(|| SYSTEM_DATA.into());
    let theme = std::fs::read_to_string(config_dir().join("theme.json")).ok();
    let places = Places { tiles: tiles_dir(), manifest: state_dir().join("app-icons.json") };
    update(&config, theme.as_deref(), &data, &config_dir().join(PERSONAL), &data_dirs(), &places)
}

/// What the dock and the launcher show of the installed apps, as one number.
fn listing(dirs: &[PathBuf]) -> String {
    let mut apps: Vec<_> = scan_in(dirs).into_iter().map(|a| [a.id, a.name, a.icon, a.exec, a.wm_class].join("\n")).collect();
    apps.sort();
    hash(apps.join("\n\n").as_bytes())
}

/// What an inotify watch is there for.
#[derive(Default)]
struct Watch {
    /// Inside an applications folder.
    apps: bool,
    /// The config folder.
    config: bool,
    /// Above a folder that isn't there yet: the names that lead to it.
    toward: HashSet<std::ffi::OsString>,
}

impl Watch {
    /// How long to wait before redrawing after this event, if at all.
    fn wants(&self, name: Option<&OsStr>, mask: EventMask) -> Option<Duration> {
        let gone = mask.intersects(EventMask::DELETE_SELF | EventMask::MOVE_SELF);
        let text = name.and_then(OsStr::to_str).unwrap_or_default();
        if self.apps && (gone || mask.contains(EventMask::ISDIR) || text.ends_with(".desktop"))
            || name.is_some_and(|n| self.toward.contains(n))
        {
            return Some(Duration::from_secs(1));
        }
        (self.config && matches!(text, "forge.toml" | "theme.json" | PERSONAL)).then_some(Duration::from_millis(700))
    }
}

/// Watches every applications folder and what leads to the missing ones.
/// Asked again after each change: a watch that exists keeps its descriptor.
fn watch(mut watches: Watches, apps: &[PathBuf], config: &Path) -> HashMap<WatchDescriptor, Watch> {
    let mask = WatchMask::CREATE
        | WatchMask::CLOSE_WRITE
        | WatchMask::MOVED_TO
        | WatchMask::MOVED_FROM
        | WatchMask::DELETE
        | WatchMask::DELETE_SELF
        | WatchMask::MOVE_SELF;
    let mut out: HashMap<WatchDescriptor, Watch> = HashMap::new();
    let mut add = |dir: &Path, f: &dyn Fn(&mut Watch)| {
        if let Ok(wd) = watches.add(dir, mask) {
            f(out.entry(wd).or_default());
        }
    };
    add(config, &|w| w.config = true);
    for dir in apps {
        if dir.is_dir() {
            let mut stack = vec![dir.clone()];
            while let Some(d) = stack.pop() {
                add(&d, &|w| w.apps = true);
                let Ok(rd) = std::fs::read_dir(&d) else { continue };
                stack.extend(rd.flatten().filter(|e| e.file_type().is_ok_and(|t| t.is_dir())).map(|e| e.path()));
            }
        }
        // The nearest folder that is there, and the next name down.
        let mut below = dir.as_path();
        while let (Some(parent), Some(name)) = (below.parent(), below.file_name()) {
            if parent.is_dir() {
                // Also above a folder that exists: it may be swapped out.
                add(parent, &|w| {
                    w.toward.insert(name.to_os_string());
                });
                break;
            }
            below = parent;
        }
    }
    out
}

pub async fn run(ctx: std::sync::Arc<Ctx>) {
    let apps = data_dirs().into_iter().map(|d| d.join("applications")).collect();
    let config = config_dir();
    let _ = std::fs::create_dir_all(&config);
    // The shell reads the apps again on the same event: an app that gets no
    // tile (Forge's own, a site made into an app) has to say so too.
    let last = std::sync::Arc::new(std::sync::Mutex::new(None));
    let refresh = move || {
        let tiles = refresh();
        let apps = listing(&data_dirs());
        let before = last.lock().unwrap_or_else(|e| e.into_inner()).replace(apps.clone());
        tiles || before.is_some_and(|b| b != apps)
    };
    follow(apps, config, refresh, move || ctx.hub.emit(forge_ipc::Event::IconsChanged)).await;
}

/// Calls `refresh` now and after every change that matters, and `changed`
/// when it says something did.
async fn follow(apps: Vec<PathBuf>, config: PathBuf, refresh: impl Fn() -> bool + Clone + Send + 'static, changed: impl Fn()) {
    let inotify = match Inotify::init() {
        Ok(i) => i,
        Err(e) => return tracing::warn!("app icons: {e}"),
    };
    let mut watched = watch(inotify.watches(), &apps, &config);
    let Ok(mut events) = inotify.into_event_stream([0u8; 4096]) else { return };
    let mut at = Some(tokio::time::Instant::now());
    loop {
        let due = async {
            match at {
                Some(t) => tokio::time::sleep_until(t).await,
                None => std::future::pending().await,
            }
        };
        tokio::select! {
            _ = due => {
                at = None;
                // Before the scan: what appears after it raises a new event.
                watched = watch(events.watches(), &apps, &config);
                // Off the one runtime thread, and one at a time.
                if tokio::task::spawn_blocking(refresh.clone()).await.unwrap_or(false) {
                    changed();
                }
            }
            ev = events.next() => {
                let Some(Ok(ev)) = ev else { return };
                // The queue overflowed: anything may have changed.
                let wait = if ev.mask.contains(EventMask::Q_OVERFLOW) {
                    Some(Duration::from_secs(1))
                } else {
                    watched.get(&ev.wd).and_then(|w| w.wants(ev.name.as_deref(), ev.mask))
                };
                if let Some(wait) = wait {
                    at = Some(tokio::time::Instant::now() + wait);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    use super::*;
    use crate::icons::tests::ACCENTS;

    fn data() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../forge-app-icons/data/app-icons.tsv")
    }

    /// A private XDG data folder, its tiles and its manifest.
    struct Home {
        root: PathBuf,
        places: Places,
    }

    impl Home {
        fn new(name: &str) -> Home {
            let root = std::env::temp_dir().join(format!("forge-tiles-{}-{name}", std::process::id()));
            let _ = std::fs::remove_dir_all(&root);
            std::fs::create_dir_all(&root).unwrap();
            let places = Places { tiles: root.join("data/forge/app-icons"), manifest: root.join("state/app-icons.json") };
            Home { root, places }
        }

        fn app(&self, id: &str, icon: &str) {
            let dir = self.root.join("data/applications");
            std::fs::create_dir_all(&dir).unwrap();
            let entry = format!("[Desktop Entry]\nType=Application\nName={id}\nExec={id} %U\nIcon={icon}\n");
            std::fs::write(dir.join(format!("{id}.desktop")), entry).unwrap();
        }

        fn update(&self, config: &Config) -> bool {
            update(config, None, &data(), &self.root.join(PERSONAL), &[self.root.join("data")], &self.places)
        }

        fn tile(&self, id: &str) -> Option<String> {
            std::fs::read_to_string(self.places.tiles.join(format!("{id}.svg"))).ok()
        }
    }

    impl Drop for Home {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.root);
        }
    }

    fn config() -> Config {
        let mut c = Config::default();
        c.appearance.follow_forge_theme = false;
        c.appearance.accent = "#f4b08f".into();
        c
    }

    #[test]
    fn accent_off_and_an_edited_tile() {
        let h = Home::new("accent");
        h.app("firefox", "firefox");
        h.app("org.mozilla.Thunderbird", "thunderbird");
        h.app("steam_app", "steam_icon_1");
        let mut c = config();
        assert!(h.update(&c));
        assert!(!h.update(&c), "nothing new: nothing written");
        let first = h.tile("firefox").unwrap();
        assert!(h.places.tiles.join("small/firefox.svg").is_file());
        // A Steam game with no art at all still gets a symbol.
        assert!(h.tile("steam_app").is_some());

        c.appearance.accent = "#1f6d6b".into();
        assert!(h.update(&c));
        assert_ne!(h.tile("firefox").unwrap(), first);
        let by_accent = h.tile("firefox").unwrap();
        c.appearance.app_icons = "original".into();
        assert!(h.update(&c));
        assert_ne!(h.tile("firefox").unwrap(), by_accent);

        let edited = h.places.tiles.join("org.mozilla.Thunderbird.svg");
        std::fs::write(&edited, "mine").unwrap();
        c.appearance.app_icons = "accent".into();
        assert!(h.update(&c));
        assert_eq!(std::fs::read_to_string(&edited).unwrap(), "mine");

        c.appearance.uniform_icons = false;
        assert!(h.update(&c));
        assert!(h.tile("firefox").is_none() && !h.places.manifest.exists());
        assert_eq!(std::fs::read_to_string(&edited).unwrap(), "mine", "not ours to remove");
    }

    #[test]
    fn hostile_ids_stay_out() {
        for id in ["", ".", "..", "../../.bashrc", "a/b", "a\\b", "/etc/passwd", ".hidden", "a\nb", "a\0b"] {
            assert!(!safe_id(id), "{id:?}");
        }
        assert!(safe_id("org.kde.kate") && safe_id("My App (2)") && safe_id("a..b"));
        let h = Home::new("ids");
        let set = load(&data(), &h.root.join(PERSONAL)).unwrap();
        let apps = [App { id: "../../out".into(), ..Default::default() }, App { id: "..".into(), ..Default::default() }];
        assert!(render(&set, &apps, &IconLookup::new("none"), Colours::Brand).is_empty());
        // A file named to look like a way out is just a name.
        h.app("x..%2f..%2fout", "");
        h.update(&config());
        for rel in serde_json::from_str::<Manifest>(&std::fs::read_to_string(&h.places.manifest).unwrap()).unwrap().files.keys() {
            assert!(!rel.split('/').any(|p| p == ".."), "{rel}");
        }
    }

    #[test]
    fn hostile_logos_are_only_ever_pictures() {
        let h = Home::new("logo");
        let svg = |name: &str, body: &str| {
            let p = h.root.join(format!("{name}.svg"));
            std::fs::write(&p, body).unwrap();
            p.to_string_lossy().into_owned()
        };
        let secret = h.root.join("secret.png");
        std::fs::write(&secret, base64::engine::general_purpose::STANDARD.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==").unwrap()).unwrap();
        let bad = format!(
            "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"10\" height=\"10\" onload=\"evil()\">\
             <script>evil()</script><image xlink:href=\"{}\" width=\"10\" height=\"10\"/>\
             <image xlink:href=\"http://example.invalid/x.png\" width=\"10\" height=\"10\"/><rect width=\"5\" height=\"5\"/></svg>",
            secret.display()
        );
        h.app("evil", &svg("evil", &bad));
        let laughs = "<!DOCTYPE svg [<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;\">\
             <!ENTITY c \"&b;&b;&b;&b;&b;&b;&b;&b;&b;&b;\"><!ENTITY d \"&c;&c;&c;&c;&c;&c;&c;&c;&c;&c;\">\
             <!ENTITY e \"&d;&d;&d;&d;&d;&d;&d;&d;&d;&d;\"><!ENTITY f \"&e;&e;&e;&e;&e;&e;&e;&e;&e;&e;\">]>\
             <svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"><text>&f;</text></svg>";
        h.app("laughs", &svg("laughs", laughs));
        h.app("junk", &svg("junk", "not an svg at all"));
        h.app("big", &svg("big", &format!("<svg xmlns=\"http://www.w3.org/2000/svg\"><!--{}--></svg>", "x".repeat(LOGO_BYTES as usize))));
        let gz = h.root.join("gz.svg");
        std::fs::write(&gz, [0x1f, 0x8b, 8, 0, 0, 0]).unwrap();
        h.app("gz", &gz.to_string_lossy());
        let png = h.root.join("broken.png");
        std::fs::write(&png, b"\x89PNG\r\n\x1a\nnope").unwrap();
        h.app("broken", &png.to_string_lossy());
        h.app("good", &secret.to_string_lossy());
        assert!(h.update(&config()));
        for id in ["laughs", "junk", "big", "gz", "broken"] {
            assert!(h.tile(id).is_none(), "{id} stays as it is");
        }
        assert!(h.tile("good").unwrap().contains("data:image/png;base64,"));
        let tile = h.tile("evil").unwrap();
        for gone in ["script", "evil()", "onload", "example.invalid", "secret"] {
            assert!(!tile.contains(gone), "{gone}");
        }
        assert_eq!(tile.matches("<image").count(), 1);
    }

    #[test]
    fn the_users_own_rows_win() {
        let h = Home::new("own");
        h.app("firefox", "firefox");
        h.app("my.private.App", "");
        h.update(&config());
        let (fox, private) = (h.tile("firefox").unwrap(), h.tile("my.private.App").unwrap());
        std::fs::write(
            h.root.join(PERSONAL),
            "firefox\tFirefox\tlucide:mic\t80679A\t\nbroken line\nmy.private.App\tMine\tlucide:scan-text\t647A9E\t\n",
        )
        .unwrap();
        assert!(h.update(&config()));
        assert_ne!(h.tile("firefox").unwrap(), fox);
        assert_ne!(h.tile("my.private.App").unwrap(), private);
    }

    #[test]
    fn every_step_keeps_contrast_and_no_olive() {
        // Every id lands on one of these 32.
        let ids: Vec<String> = (0..2000).map(|i| format!("app{i}")).collect();
        let mut seen = BTreeMap::new();
        for id in &ids {
            let f = family_of(id);
            seen.insert(((f.hue * 100.0) as i64, (f.light * 100.0) as i64), id);
        }
        assert_eq!(seen.len(), 32);
        for a in ACCENTS {
            for dark in [true, false] {
                for id in seen.values() {
                    let (from, to) = icons::tones(icons::parse_hex(a).unwrap(), dark, &family_of(id));
                    for c in [from, to] {
                        let l = icons::luminance(c);
                        assert!(1.05 / (l + 0.05) >= 3.0 && l > 0.015, "{a} {dark} {id}: {}", icons::hex(c));
                        let (_, chroma, hue) = icons::to_oklch(c);
                        assert!(chroma < 0.03 || !(70.0..140.0).contains(&hue.rem_euclid(360.0)), "{a} {dark} {id}: olive");
                    }
                }
            }
        }
    }

    #[test]
    fn a_hundred_apps_are_quick() {
        let h = Home::new("speed");
        let set = load(&data(), &h.root.join(PERSONAL)).unwrap();
        for a in set.apps().iter().take(70) {
            h.app(&a.id, &a.id);
        }
        // And thirty the set doesn't know, each with an SVG logo to draw.
        let logo = h.root.join("logo.svg");
        std::fs::write(&logo, include_str!("../icons/org.forgeos.ingot.svg").replace("@FROM@", "#3a6ea5").replace("@TO@", "#5a8ec5")).unwrap();
        for i in 0..30 {
            h.app(&format!("zz.unknown.App{i}"), &logo.to_string_lossy());
        }
        let start = std::time::Instant::now();
        assert!(h.update(&config()));
        let first = start.elapsed();
        let start = std::time::Instant::now();
        assert!(!h.update(&config()));
        println!("100 apps: {first:?} to draw, {:?} to check again", start.elapsed());
        assert_eq!(std::fs::read_dir(h.places.tiles.join("small")).unwrap().count(), 100);
        if !cfg!(debug_assertions) {
            assert!(first < Duration::from_millis(200), "{first:?}");
        }
    }

    /// Forge's own apps get no tile, but the shell must still hear of them.
    #[test]
    fn the_listing_changes_as_apps_come_and_go() {
        let h = Home::new("listing");
        let dirs = [h.root.join("data")];
        let empty = listing(&dirs);
        h.app("org.forgeos.diecast.mail", "mail");
        let added = listing(&dirs);
        assert_ne!(empty, added);
        assert_eq!(added, listing(&dirs));
        std::fs::remove_file(h.root.join("data/applications/org.forgeos.diecast.mail.desktop")).unwrap();
        assert_eq!(empty, listing(&dirs));
    }

    /// The running loop: an applications folder that isn't there yet, an app
    /// installed into it and taken away again.
    #[test]
    fn follows_installs_and_removals() {
        let h = Arc::new(Home::new("follow"));
        let config_dir = h.root.join("config");
        std::fs::create_dir_all(&config_dir).unwrap();
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        rt.block_on(async {
            let said = Arc::new(AtomicUsize::new(0));
            let (home, count) = (h.clone(), said.clone());
            let task = tokio::spawn(follow(
                vec![h.root.join("data/applications")],
                config_dir,
                move || home.update(&config()),
                move || {
                    count.fetch_add(1, Ordering::SeqCst);
                },
            ));
            let until = async |want: bool| {
                for _ in 0..100 {
                    if h.tile("firefox").is_some() == want {
                        return;
                    }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                panic!("no tile change to {want}");
            };
            tokio::time::sleep(Duration::from_millis(200)).await;
            h.app("firefox", "firefox");
            until(true).await;
            std::fs::remove_file(h.root.join("data/applications/firefox.desktop")).unwrap();
            until(false).await;
            tokio::time::sleep(Duration::from_millis(200)).await;
            assert_eq!(said.load(Ordering::SeqCst), 2);
            task.abort();
        });
    }
}
