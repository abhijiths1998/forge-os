//! Contact sheets: every icon with its name, the most used at 96 px, and the
//! apps of this machine at the dock's size and at 24 px.

use std::{fmt::Write as _, fs, path::Path, sync::Arc};

use forge_app_icons::{AppKey, Glyph, Icons, tile_colours, tile_svg};
use resvg::{tiny_skia, usvg};

use super::Result;

fn hex(c: [u8; 3]) -> String {
    format!("#{:02x}{:02x}{:02x}", c[0], c[1], c[2])
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

struct Sheet {
    body: String,
    tiles: usize,
}

impl Sheet {
    fn new() -> Self {
        Sheet { body: String::new(), tiles: 0 }
    }

    fn tile(&mut self, glyph: &Glyph, brand: [u8; 3], x: usize, y: usize, size: usize) {
        let (from, to) = tile_colours(brand);
        self.tiles += 1;
        let n = self.tiles;
        let svg = tile_svg(glyph, &hex(from), &hex(to), size <= 24)
            .replacen("width=\"50\" height=\"50\"", &format!("x=\"{x}\" y=\"{y}\" width=\"{size}\" height=\"{size}\""), 1)
            .replace("id=\"g\"", &format!("id=\"g{n}\""))
            .replace("url(#g)", &format!("url(#g{n})"));
        self.body.push_str(&svg);
    }

    fn label(&mut self, text: &str, x: usize, y: usize, max: usize, colour: &str) {
        let mut short: String = text.chars().take(max).collect();
        if short.len() < text.len() {
            short.push('…');
        }
        let _ = write!(
            self.body,
            "<text x=\"{x}\" y=\"{y}\" font-family=\"sans-serif\" font-size=\"11\" text-anchor=\"middle\" fill=\"{colour}\">{}</text>",
            escape(&short)
        );
    }

    fn save(self, width: usize, height: usize, options: &usvg::Options, out: &Path) -> std::result::Result<(), String> {
        let svg = format!(
            "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{width}\" height=\"{height}\">\
             <rect width=\"100%\" height=\"100%\" fill=\"#1a1c24\"/>{}</svg>",
            self.body
        );
        let tree = usvg::Tree::from_str(&svg, options).map_err(|e| e.to_string())?;
        let mut pixmap = tiny_skia::Pixmap::new(width as u32, height as u32).ok_or("sheet too large")?;
        resvg::render(&tree, tiny_skia::Transform::identity(), &mut pixmap.as_mut());
        pixmap.save_png(out).map_err(|e| e.to_string())
    }
}

/// `count` apps from `first`, in `columns` columns of `size` px tiles.
fn grid(set: &Icons, first: usize, count: usize, columns: usize, size: usize) -> (Sheet, usize, usize) {
    let (cell_w, cell_h) = ((size + 40).max(108), size + 30);
    let mut sheet = Sheet::new();
    let apps = &set.apps()[first.min(set.apps().len())..];
    for (i, app) in apps.iter().take(count).enumerate() {
        let (x, y) = (i % columns * cell_w, i / columns * cell_h + 8);
        sheet.tile(set.glyph_of(app), app.brand, x + (cell_w - size) / 2, y, size);
        sheet.label(&app.name, x + cell_w / 2, y + size + 14, cell_w / 7, "#c9ccd8");
    }
    (sheet, columns * cell_w, count.div_ceil(columns) * cell_h + 16)
}

struct Local {
    id: String,
    name: String,
    icon: String,
    exec: String,
    wm_class: String,
}

/// The visible apps of this machine, without Forge's own and Steam's games,
/// which have their own pictures.
fn local_apps() -> Vec<Local> {
    let home = std::env::var("HOME").unwrap_or_default();
    let mut out = Vec::new();
    for dir in ["/usr/share/applications".to_string(), format!("{home}/.local/share/applications")] {
        for entry in fs::read_dir(dir).into_iter().flatten().flatten() {
            let path = entry.path();
            let Some(id) = path.file_name().and_then(|n| n.to_str()).and_then(|n| n.strip_suffix(".desktop")) else {
                continue;
            };
            let Ok(text) = fs::read_to_string(&path) else { continue };
            let section = text.split("[Desktop Entry]").nth(1).unwrap_or("");
            let section = section.split("\n[").next().unwrap_or("");
            let get = |key: &str| {
                section.lines().find_map(|l| l.strip_prefix(key)?.strip_prefix('=')).unwrap_or("").to_string()
            };
            let (icon, exec, categories) = (get("Icon"), get("Exec"), get("Categories"));
            let forge_game = icon == "applications-games" && categories.contains("ArcadeGame");
            if get("NoDisplay") == "true" || id.starts_with("org.forgeos.") || icon.starts_with("steam_icon_") || forge_game {
                continue;
            }
            out.push(Local { id: id.to_string(), name: get("Name"), icon, exec, wm_class: get("StartupWMClass") });
        }
    }
    out.sort_by_key(|a| a.name.to_lowercase());
    out
}

fn laptop(set: &Icons) -> (Sheet, usize, usize) {
    const COLUMNS: usize = 8;
    const CELL: (usize, usize) = (150, 100);
    let apps = local_apps();
    let mut sheet = Sheet::new();
    let mut unknown = Vec::new();
    for (i, app) in apps.iter().enumerate() {
        let (x, y) = (i % COLUMNS * CELL.0, i / COLUMNS * CELL.1 + 8);
        let key = AppKey { desktop_id: &app.id, icon: &app.icon, exec: &app.exec, wm_class: &app.wm_class };
        let (glyph, brand, colour) = match set.lookup(&key) {
            Some(m) => (m.glyph, m.brand, "#c9ccd8"),
            None => {
                unknown.push(app.id.clone());
                (set.symbol_for(&[], &[], &app.name), [110, 116, 128], "#ff8f8f")
            }
        };
        sheet.tile(glyph, brand, x + 30, y, 50);
        sheet.tile(glyph, brand, x + 96, y + 13, 24);
        sheet.label(&app.name, x + CELL.0 / 2, y + 68, 22, colour);
    }
    println!("{} local apps, not in the set: {unknown:?}", apps.len());
    (sheet, COLUMNS * CELL.0, apps.len().div_ceil(COLUMNS) * CELL.1 + 16)
}

/// Every app with a logo, at 24 px beside the dock's 50: where a brand's mark
/// turns to a blob.
fn logos(set: &Icons) -> (Sheet, usize, usize) {
    const COLUMNS: usize = 12;
    const CELL: (usize, usize) = (100, 74);
    let mut sheet = Sheet::new();
    let marks: Vec<_> = set.apps().iter().filter(|a| !set.glyph_of(a).name.starts_with("lucide:")).collect();
    for (i, app) in marks.iter().enumerate() {
        let (x, y) = (i % COLUMNS * CELL.0, i / COLUMNS * CELL.1 + 8);
        sheet.tile(set.glyph_of(app), app.brand, x + 10, y, 50);
        sheet.tile(set.glyph_of(app), app.brand, x + 68, y + 13, 24);
        sheet.label(&app.name, x + CELL.0 / 2, y + 62, 15, "#c9ccd8");
    }
    (sheet, COLUMNS * CELL.0, marks.len().div_ceil(COLUMNS) * CELL.1 + 16)
}

pub fn draw(root: &Path, out: &Path) -> Result<()> {
    let set = Icons::load(&root.join("data/app-icons.tsv"))?;
    fs::create_dir_all(out)?;
    let mut options = usvg::Options::default();
    let mut fonts = usvg::fontdb::Database::new();
    fonts.load_system_fonts();
    options.fontdb = Arc::new(fonts);

    let mut jobs: Vec<(String, (Sheet, usize, usize))> = (0..5)
        .map(|n| (format!("all-{}.png", n + 1), grid(&set, n * 300, 300, 15, 64)))
        .collect();
    jobs.push(("top200-96.png".into(), grid(&set, 0, 200, 12, 96)));
    jobs.push(("laptop.png".into(), laptop(&set)));
    jobs.push(("logos-24.png".into(), logos(&set)));
    // At most five at once.
    while !jobs.is_empty() {
        let batch: Vec<_> = jobs.drain(..jobs.len().min(5)).collect();
        std::thread::scope(|scope| {
            let running: Vec<_> = batch
                .into_iter()
                .map(|(name, (sheet, w, h))| {
                    let (options, path) = (&options, out.join(&name));
                    scope.spawn(move || sheet.save(w, h, options, &path))
                })
                .collect();
            running.into_iter().try_for_each(|t| t.join().expect("sheet thread"))
        })?;
    }
    Ok(())
}
