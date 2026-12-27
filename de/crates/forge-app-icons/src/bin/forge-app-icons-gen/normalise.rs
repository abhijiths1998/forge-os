//! A source drawing made into the set's glyph: plain paths in a 24-unit box,
//! one optical size, centred by the drawing's own bounds.

use resvg::{
    tiny_skia::{self, Path, PathSegment, Rect, Transform},
    usvg,
};

use super::Result;

pub struct Drawn {
    pub layers: Vec<(char, String)>,
    /// Share of the 24-unit box the finished glyph covers.
    pub ink: f64,
    /// The mean width of what is drawn, in units (a stroke is 1.9): below
    /// about 1.5 a glyph looks fainter than its neighbours.
    pub weight: f64,
}

fn collect(group: &usvg::Group, out: &mut Vec<(char, Path)>) {
    for node in group.children() {
        match node {
            usvg::Node::Group(g) => collect(g, out),
            usvg::Node::Path(p) if p.is_visible() => {
                let Some(path) = p.data().clone().transform(p.abs_transform()) else { continue };
                if let Some(fill) = p.fill() {
                    let paint = match fill.rule() {
                        usvg::FillRule::EvenOdd => 'e',
                        usvg::FillRule::NonZero => 'f',
                    };
                    out.push((paint, path.clone()));
                }
                if p.stroke().is_some() {
                    out.push(('s', path));
                }
            }
            _ => {}
        }
    }
}

fn union(paths: &[(char, Path)]) -> Option<Rect> {
    let mut all: Option<(f32, f32, f32, f32)> = None;
    for (_, p) in paths {
        let b = p.compute_tight_bounds()?;
        let (l, t, r, bottom) = all.unwrap_or((b.left(), b.top(), b.right(), b.bottom()));
        all = Some((l.min(b.left()), t.min(b.top()), r.max(b.right()), bottom.max(b.bottom())));
    }
    let (l, t, r, b) = all?;
    Rect::from_ltrb(l, t, r, b)
}

/// The mean width of the ink: twice its area over its outline.
fn weight(pixmap: &tiny_skia::Pixmap) -> f64 {
    let (w, h) = (pixmap.width() as usize, pixmap.height() as usize);
    let on: Vec<bool> = pixmap.pixels().iter().map(|p| p.alpha() > 127).collect();
    let (mut ink, mut edges) = (0u32, 0u32);
    for y in 0..h {
        for x in 0..w {
            if on[y * w + x] {
                ink += 1;
                edges += u32::from(x == 0 || !on[y * w + x - 1]) + u32::from(x + 1 == w || !on[y * w + x + 1]);
                edges += u32::from(y == 0 || !on[(y - 1) * w + x]) + u32::from(y + 1 == h || !on[(y + 1) * w + x]);
            }
        }
    }
    // Sides counted along the pixel grid run 4/pi long on a curve.
    let outline = f64::from(edges.max(1)) * std::f64::consts::FRAC_PI_4;
    2.0 * f64::from(ink) / outline / 8.0
}

/// The share of `area` (in units, at 8 px a unit) that the paths cover.
fn coverage(paths: &[(char, Path)], area: Rect, stroke: f32) -> f64 {
    let pixmap = draw(paths, area, stroke);
    let full = 255.0 * f64::from(pixmap.width() * pixmap.height());
    pixmap.pixels().iter().map(|p| f64::from(p.alpha())).sum::<f64>() / full
}

fn draw(paths: &[(char, Path)], area: Rect, stroke: f32) -> tiny_skia::Pixmap {
    const PX: f32 = 8.0;
    let (w, h) = ((area.width() * PX).ceil().max(1.0) as u32, (area.height() * PX).ceil().max(1.0) as u32);
    let mut pixmap = tiny_skia::Pixmap::new(w, h).expect("small pixmap");
    let paint = tiny_skia::Paint::default();
    let at = Transform::from_row(PX, 0.0, 0.0, PX, -area.left() * PX, -area.top() * PX);
    let pen = tiny_skia::Stroke {
        width: stroke,
        line_cap: tiny_skia::LineCap::Round,
        line_join: tiny_skia::LineJoin::Round,
        ..Default::default()
    };
    for (kind, path) in paths {
        match kind {
            's' => pixmap.stroke_path(path, &paint, &pen, at, None),
            k => {
                let rule = if *k == 'e' { tiny_skia::FillRule::EvenOdd } else { tiny_skia::FillRule::Winding };
                pixmap.fill_path(path, &paint, rule, at, None);
            }
        }
    }
    pixmap
}

/// Path data in relative commands at a tenth of a unit. The deltas are taken
/// between rounded points, so rounding never adds up.
fn data(path: &Path) -> String {
    let mut out = String::new();
    let mut last = ' ';
    let (mut at, mut start) = ((0i32, 0i32), (0i32, 0i32));
    let tenth = |p: tiny_skia::Point| ((p.x * 10.0).round() as i32, (p.y * 10.0).round() as i32);
    let mut put = |out: &mut String, cmd: char, values: &[i32]| {
        // A repeated command's letter may be left out.
        let mut separate = cmd == last && cmd != 'm';
        if !separate {
            out.push(cmd);
        }
        last = cmd;
        for &v in values {
            let sign = if v < 0 { "-" } else { "" };
            let (whole, frac) = (v.unsigned_abs() / 10, v.unsigned_abs() % 10);
            if separate && v >= 0 {
                out.push(' ');
            }
            out.push_str(sign);
            if whole > 0 || frac == 0 {
                out.push_str(&whole.to_string());
            }
            if frac > 0 {
                out.push('.');
                out.push_str(&frac.to_string());
            }
            separate = true;
        }
    };
    for seg in path.segments() {
        match seg {
            PathSegment::MoveTo(p) => {
                let p = tenth(p);
                put(&mut out, 'm', &[p.0 - at.0, p.1 - at.1]);
                (at, start) = (p, p);
            }
            PathSegment::LineTo(p) => {
                let p = tenth(p);
                put(&mut out, 'l', &[p.0 - at.0, p.1 - at.1]);
                at = p;
            }
            PathSegment::QuadTo(a, p) => {
                let (a, p) = (tenth(a), tenth(p));
                put(&mut out, 'q', &[a.0 - at.0, a.1 - at.1, p.0 - at.0, p.1 - at.1]);
                at = p;
            }
            PathSegment::CubicTo(a, b, p) => {
                let (a, b, p) = (tenth(a), tenth(b), tenth(p));
                put(&mut out, 'c', &[a.0 - at.0, a.1 - at.1, b.0 - at.0, b.1 - at.1, p.0 - at.0, p.1 - at.1]);
                at = p;
            }
            PathSegment::Close => {
                put(&mut out, 'z', &[]);
                at = start;
            }
        }
    }
    out
}

/// The longer side the glyph is drawn at, in units of the 24 box.
fn target(source: &str, paths: &[(char, Path)], bounds: Rect) -> f32 {
    let long = bounds.width().max(bounds.height());
    let short = bounds.width().min(bounds.height());
    match source {
        // Drawn for this size already: only brought to the family's margin.
        "lucide" => long * (20.0 / long).clamp(0.92, 1.35),
        // Solid marks weigh by area: a full square is drawn smaller than an
        // open shape, a flat wordmark wider.
        "si" => {
            if short / long < 0.5 {
                return 22.0;
            }
            let k = 20.0 / long;
            let box_ = Rect::from_ltrb(bounds.left(), bounds.top(), bounds.right(), bounds.bottom()).expect("bounds");
            let covered = coverage(paths, box_, 0.0) * f64::from(box_.width() * box_.height() * k * k) / 400.0;
            (20.0 - (covered as f32 - 0.45).max(0.0) * 8.0).clamp(16.5, 20.0)
        }
        // Line drawings: a squarish frame reads larger than a round one.
        _ => {
            if short / long > 0.92 {
                19.0
            } else {
                20.0
            }
        }
    }
}

/// The mean width a solid mark should at least have, beside strokes of 1.9.
const WEIGHT: f64 = 1.75;

/// The longest side a glyph may have.
const WIDEST: f32 = 22.0;

/// Widens a thin mark's filled parts by `by` units: its outline, stroked and
/// filled over it.
fn thicken(paths: &mut Vec<(char, Path)>, by: f32) {
    let pen = tiny_skia::Stroke { width: by, line_join: tiny_skia::LineJoin::Round, ..Default::default() };
    let around: Vec<(char, Path)> =
        paths.iter().filter(|(k, _)| *k != 's').filter_map(|(_, p)| Some(('f', p.stroke(&pen, 8.0)?))).collect();
    paths.extend(around);
}

pub fn glyph(name: &str, svg: &str) -> Result<Drawn> {
    let tree = usvg::Tree::from_str(svg, &usvg::Options::default())?;
    let mut paths = Vec::new();
    collect(tree.root(), &mut paths);
    let bounds = union(&paths).ok_or("nothing to draw")?;
    let long = bounds.width().max(bounds.height());
    let source = name.split(':').next().unwrap_or("");
    let k = target(source, &paths, bounds) / long;
    let (cx, cy) = (bounds.left() + bounds.width() / 2.0, bounds.top() + bounds.height() / 2.0);
    let place = Transform::from_row(k, 0.0, 0.0, k, 12.0 - cx * k, 12.0 - cy * k);
    let paths: Vec<(char, Path)> = paths
        .into_iter()
        .map(|(paint, p)| p.transform(place).map(|p| (paint, p)).ok_or("bad transform"))
        .collect::<std::result::Result<_, _>>()?;
    let tile = Rect::from_ltrb(0.0, 0.0, 24.0, 24.0).expect("box");
    let mut paths = paths;
    let thinness = WEIGHT - weight(&draw(&paths, tile, 1.9));
    if source == "si" && thinness > 0.25 {
        thicken(&mut paths, thinness.min(1.0) as f32);
        // The wider outline may stick out of the safe area: draw it smaller.
        let b = union(&paths).ok_or("nothing to draw")?;
        let long = b.width().max(b.height());
        if long > WIDEST {
            let k = WIDEST / long;
            let back = Transform::from_row(k, 0.0, 0.0, k, 12.0 * (1.0 - k), 12.0 * (1.0 - k));
            paths = paths.into_iter().filter_map(|(paint, p)| Some((paint, p.transform(back)?))).collect();
        }
    }
    let ink = coverage(&paths, tile, 1.9);
    let weight = weight(&draw(&paths, tile, 1.9));
    let layers = paths.iter().map(|(paint, path)| (*paint, data(path))).collect();
    Ok(Drawn { layers: join(layers), ink, weight })
}

/// Neighbouring strokes share one path: each path's first move is absolute
/// when written `M`. Fills stay apart, as joining them would change what is
/// inside.
fn join(layers: Vec<(char, String)>) -> Vec<(char, String)> {
    let mut out: Vec<(char, String)> = Vec::new();
    for (paint, d) in layers {
        match out.last_mut() {
            Some((p, joined)) if *p == 's' && paint == 's' => {
                joined.push('M');
                joined.push_str(&d[1..]);
            }
            _ => out.push((paint, d)),
        }
    }
    out
}
