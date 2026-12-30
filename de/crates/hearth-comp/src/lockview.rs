//! What the lock and login screens look like (docs/design/start): where each
//! piece goes and the pictures of them. No compositor here: a [`View`] says
//! what there is, [`scene`] says where, [`paint_art`] draws it.
//!
//! The design's boards are 1280x720 and stand for a 1920x1080 screen, so its
//! sizes are taken 1.5 times there and scaled with the screen. The clock is
//! the desktop's own and stays put.

use std::sync::OnceLock;

use tiny_skia::{FillRule, GradientStop, LinearGradient, PathBuilder, Pixmap, Point, SpreadMode, Stroke, Transform as Tf};
use ttf_parser::{Face, OutlineBuilder, Tag};

use chrono::Timelike;

use crate::{backdrop::Grid, contrast::{self, Behind}, deco::rounded_rect, theme::Rgba};

/// The desktop's big clock (forge_widget_kit): 148 px light, and where it is
/// on a desktop nobody has rearranged (the panel, then 100 px).
pub const CLOCK_SIZE: (f64, f64) = (760.0, 200.0);
const CLOCK_TOP: f64 = 149.0;
const CLOCK_PT: f32 = 148.0;
/// The date ends about this far below the clock's top.
const DATE_END: f64 = 190.0;
/// Shapes the field has room for; a longer password shows its last ones.
const SHOWN: usize = 11;
pub const SHAPES: u8 = 5;
/// The row's place for a name that isn't listed.
pub const OTHER: &str = "Other user";
/// People side by side; more scroll.
const PEOPLE_SHOWN: usize = 5;

#[derive(Clone, Copy, Debug, PartialEq, Default)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    pub fn new(x: f64, y: f64, w: f64, h: f64) -> Self {
        Rect { x, y, w, h }
    }

    pub fn contains(&self, x: f64, y: f64) -> bool {
        x >= self.x && x < self.x + self.w && y >= self.y && y < self.y + self.h
    }

    fn grow(&self, by: f64) -> Rect {
        Rect::new(self.x - by, self.y - by, self.w + 2.0 * by, self.h + 2.0 * by)
    }

    /// Between `self` (0) and `to` (1).
    fn toward(&self, to: Rect, t: f64) -> Rect {
        let at = |a: f64, b: f64| a + (b - a) * t;
        Rect::new(at(self.x, to.x), at(self.y, to.y), at(self.w, to.w), at(self.h, to.h))
    }
}

/// What a click can be on.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Hit {
    /// The field's arrow.
    Go,
    Field,
    Person(usize),
    Session(usize),
    Power(usize),
}

/// The password field.
#[derive(Default)]
pub struct Field {
    pub shapes: Vec<u8>,
    /// An answer PAM lets be seen, instead of shapes.
    pub visible: Option<String>,
    pub placeholder: String,
}

/// What only the login screen has.
#[derive(Default)]
pub struct Login {
    pub people: Vec<String>,
    /// Where the highlight is, between people (it glides).
    pub person_at: f64,
    pub person: usize,
    pub sessions: Vec<String>,
    pub session_at: f64,
    pub power: [String; 3],
    /// Where the keyboard is, other than the field.
    pub focus: Option<Hit>,
}

pub struct View {
    pub size: (f64, f64),
    pub dark: bool,
    pub accent: Rgba,
    pub text: Rgba,
    pub minute: i64,
    /// The person's name, on the lock screen.
    pub name: String,
    /// None: at rest, nothing but the clock.
    pub field: Option<Field>,
    pub line: Option<String>,
    /// How far the field is shaken sideways.
    pub shake: f64,
    /// The keyboard layout, the battery.
    pub chip: String,
    /// The person's 24-hour clock setting, as the desktop's.
    pub h24: bool,
    /// How much soft shade the clock's digits and its date need to stay
    /// readable (lock.rs), each 0 to 1.
    pub scrim: [f32; 2],
    /// The clock and date in light ink, or dark: [`choose_inks`].
    pub clock_light: bool,
    /// The same for the names under the avatars, and their shade.
    pub name_light: bool,
    pub name_scrim: f32,
    pub hover: Option<Hit>,
    pub login: Option<Login>,
}

impl Default for View {
    fn default() -> Self {
        View {
            size: (1920.0, 1080.0),
            dark: true,
            accent: Rgba(0.5, 0.56, 0.96, 1.0),
            text: Rgba(0.953, 0.945, 0.965, 1.0),
            minute: 0,
            name: String::new(),
            field: None,
            line: None,
            shake: 0.0,
            chip: String::new(),
            h24: false,
            scrim: [0.0; 2],
            clock_light: true,
            name_light: true,
            name_scrim: 0.0,
            hover: None,
            login: None,
        }
    }
}

/// A colour as a cache key has it.
pub type Ink = [u8; 4];

fn ink(c: Rgba) -> Ink {
    let b = |v: f32| (v.clamp(0.0, 1.0) * 255.0).round() as u8;
    [b(c.0), b(c.1), b(c.2), b(c.3)]
}

fn rgba(i: Ink) -> Rgba {
    Rgba(i[0] as f32 / 255.0, i[1] as f32 / 255.0, i[2] as f32 / 255.0, i[3] as f32 / 255.0)
}

/// A picture drawn on the CPU. Sizes are in hundredths of a logical pixel.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Art {
    Clock { minute: i64, light: bool, h24: bool },
    /// The soft shade behind the clock where the picture is too close to its
    /// ink; `alpha` in thousandths.
    Scrim { light: bool, alpha: u32 },
    Text { text: String, size: u32, weight: u16, ink: Ink, halo: Option<Ink> },
    Fill { radius: u32, ink: Ink },
    Ring { radius: u32, ink: Ink },
    Marks { shapes: Vec<u8>, k: u32, ink: Ink },
    Arrow { ink: Ink },
    Logo,
    /// The shade over the wallpaper that the words stand out from.
    Veil { dark: bool },
}

#[derive(Debug)]
pub enum Item {
    Art { art: Art, at: Rect },
    /// The theme's glass, blurring the wallpaper.
    Glass { at: Rect, radius: f64 },
}

impl Item {
    pub fn at(&self) -> Rect {
        match self {
            Item::Art { at, .. } | Item::Glass { at, .. } => *at,
        }
    }
}

#[derive(Default)]
pub struct Scene {
    /// Front to back.
    pub items: Vec<Item>,
    pub hits: Vec<(Rect, Hit)>,
}

impl Scene {
    pub fn hit(&self, x: f64, y: f64) -> Option<Hit> {
        self.hits.iter().find(|(r, _)| r.contains(x, y)).map(|(_, h)| *h)
    }
}

/// How big the design is taken on a screen.
pub fn scale_of(size: (f64, f64)) -> f64 {
    (size.1 / 720.0).min(size.0 / 1280.0).clamp(0.75, 1.5)
}

pub fn clock_rect(size: (f64, f64)) -> Rect {
    let top = if size.1 >= 500.0 { CLOCK_TOP } else { (size.1 * 0.12).round() };
    Rect::new(((size.0 - CLOCK_SIZE.0) / 2.0).round(), top, CLOCK_SIZE.0, CLOCK_SIZE.1)
}

/// Where the shades behind the digits and behind the date lie.
pub fn scrim_rects(size: (f64, f64)) -> [Rect; 2] {
    let c = clock_rect(size);
    let mid = c.x + c.w / 2.0;
    [Rect::new(mid - 300.0, c.y - 30.0, 600.0, 230.0), Rect::new(mid - 210.0, c.y + 130.0, 420.0, 80.0)]
}

/// Where the date is, for how readable it is.
pub fn date_rect(size: (f64, f64)) -> Rect {
    let c = clock_rect(size);
    Rect::new(c.x + c.w / 2.0 - 150.0, c.y + 155.0, 300.0, 30.0)
}

/// The field's top: where the design has it, or higher on a short screen; on
/// one so short that the avatars would run into the date, as low as the
/// bottom bars let it.
fn field_top(size: (f64, f64)) -> f64 {
    let k = scale_of(size);
    let bar_top = size.1 - (28.0 + 52.0) * k;
    let (pill_h, line_h) = (56.0 * k, 24.0 * k);
    let designed = (size.1 * 510.0 / 720.0).min(bar_top - 8.0 - line_h - 8.0 - pill_h);
    // Under the date, an avatar and a name.
    let wanted = clock_rect(size).y + DATE_END + (68.0 * k).round() + (9.0 + 23.0 + 18.0) * k;
    let lowest = bar_top - 8.0 - pill_h;
    if wanted > designed && wanted <= lowest { wanted.ceil() } else { designed.round() }
}

fn name_top(size: (f64, f64)) -> f64 {
    field_top(size) - (18.0 + 23.0) * scale_of(size)
}

/// Picks the ink of the words that are straight on the wallpaper from what is
/// behind them, and the shade they need: the same for the lock and the login
/// screen, which have the clock and the middle of the names in one place.
pub fn choose_inks(view: &mut View, grid: &Grid) {
    let size = view.size;
    let behind = |r: Rect, floor: f32| {
        let (x, y, w, h) = (r.x / size.0, r.y / size.1, r.w / size.0, r.h / size.1);
        behind_at(grid, x, y, w, h, floor)
    };
    let clock = clock_rect(size);
    let digits = Rect::new(clock.x + clock.w * 0.2, clock.y, clock.w * 0.6, clock.h);
    if let (Some(digits), Some(date)) = (behind(digits, 3.0), behind(date_rect(size), 4.5)) {
        view.clock_light = contrast::light_ink(&[digits, date]);
        view.scrim = [digits, date].map(|w| contrast::shade_needed(w, view.clock_light));
    }
    if let Some(names) = behind(names_rect(size), 4.5) {
        view.name_light = contrast::light_ink(&[names]);
        view.name_scrim = contrast::shade_needed(names, view.name_light);
    }
}

/// What is behind a rect given as fractions of the screen.
pub fn behind_at(grid: &Grid, x: f64, y: f64, w: f64, h: f64, floor: f32) -> Option<Behind> {
    Some(Behind {
        mean: grid.mean(x, y, w, h)?,
        for_light: grid.worst(x, y, w, h, true)?,
        for_dark: grid.worst(x, y, w, h, false)?,
        y: y + h / 2.0,
        area: (w * h) as f32,
        floor,
    })
}

/// The middle of the row of names, whoever is in it.
fn names_rect(size: (f64, f64)) -> Rect {
    Rect::new(size.0 / 2.0 - 140.0, name_top(size), 280.0, 23.0 * scale_of(size))
}

/// What a 12- or 24-hour clock shows, as the desktop's does.
pub fn clock_words(hour: u32, minute: u32, h24: bool) -> String {
    if h24 {
        format!("{hour:02}:{minute:02}")
    } else {
        format!("{}:{minute:02}", if hour % 12 == 0 { 12 } else { hour % 12 })
    }
}

struct Build<'a> {
    view: &'a View,
    /// Glass and what is behind, added after everything in front.
    front: Vec<Item>,
    glass: Vec<Item>,
    hits: Vec<(Rect, Hit)>,
    /// The ink the wallpaper behind a rect wants: true is light.
    light: &'a dyn Fn(Rect) -> bool,
}

impl Build<'_> {
    fn art(&mut self, art: Art, at: Rect) {
        self.front.push(Item::Art { art, at });
    }

    fn glass(&mut self, at: Rect, radius: f64) {
        self.glass.push(Item::Glass { at, radius });
    }

    fn text(&mut self, text: &str, size: f64, weight: u16, at: Rect, colour: Rgba) {
        let art = Art::Text { text: text.into(), size: (size * 100.0) as u32, weight, ink: ink(colour), halo: None };
        self.art(art, at);
    }

    /// Words straight on the wallpaper, as the desktop clock's: white on a
    /// dark picture, the dark ink on a light one, with a soft edge.
    fn on_wallpaper(&mut self, text: &str, size: f64, weight: u16, at: Rect, light: bool) {
        let (colour, halo) = wallpaper_ink(light);
        let art = Art::Text { text: text.into(), size: (size * 100.0) as u32, weight, ink: colour, halo: Some(halo) };
        self.art(art, at.grow(6.0));
    }

    /// The chosen row: white glass.
    fn chosen(&mut self, at: Rect, radius: f64, strength: f32) {
        let alpha = if self.view.dark { 0.2 } else { 0.65 };
        self.art(Art::Fill { radius: (radius * 100.0) as u32, ink: ink(Rgba(1.0, 1.0, 1.0, alpha * strength)) }, at);
    }

    fn focus_ring(&mut self, at: Rect, radius: f64) {
        self.art(Art::Ring { radius: ((radius + 3.0) * 100.0) as u32, ink: ink(self.view.accent) }, at.grow(3.0));
    }

    /// A pill of buttons with a highlight that glides. Returns nothing; the
    /// pill's left edge is `x`.
    fn segmented(&mut self, x: f64, y: f64, k: f64, labels: &[&str], chosen: Option<f64>, hit: fn(usize) -> Hit) {
        let widths = segment_widths(labels, k);
        let (pad, h) = (4.0 * k, 52.0 * k);
        let pill = Rect::new(x, y, widths.iter().sum::<f64>() + 2.0 * pad, h);
        let mut left = x + pad;
        let buttons: Vec<Rect> = widths
            .iter()
            .map(|w| {
                let r = Rect::new(left, y + pad, *w, h - 2.0 * pad);
                left += w;
                r
            })
            .collect();
        let radius = (h - 2.0 * pad) / 2.0;
        let focus = self.view.login.as_ref().and_then(|l| l.focus);
        for (i, (label, at)) in labels.iter().zip(&buttons).enumerate() {
            self.text(label, 14.0 * k, 600, *at, self.view.text);
            if focus == Some(hit(i)) {
                self.focus_ring(*at, radius);
            }
            self.hits.push((*at, hit(i)));
        }
        if let Some(at) = chosen.filter(|_| !buttons.is_empty()) {
            let at = at.clamp(0.0, (buttons.len() - 1) as f64);
            let from = buttons[at.floor() as usize];
            let to = buttons[at.ceil() as usize];
            self.chosen(from.toward(to, at.fract()), radius, 1.0);
        }
        if let Some(i) = labels.iter().enumerate().position(|(i, _)| self.view.hover == Some(hit(i))) {
            self.chosen(buttons[i], radius, 0.55);
        }
        self.glass(pill, h / 2.0);
    }
}

fn segment_widths(labels: &[&str], k: f64) -> Vec<f64> {
    labels.iter().map(|l| (text_width(l, (14.0 * k) as f32, 600) as f64 + 32.0 * k).max(44.0 * k).ceil()).collect()
}

fn wallpaper_ink(light: bool) -> (Ink, Ink) {
    if light {
        ([255, 255, 255, 242], [26, 31, 68, 28])
    } else {
        ([20, 48, 47, 255], [255, 255, 255, 40])
    }
}

/// The name's first letter, for the avatar.
fn initial(name: &str) -> String {
    if name == OTHER {
        return "+".into();
    }
    name.chars().find(|c| c.is_alphanumeric()).map(|c| c.to_uppercase().collect()).unwrap_or_else(|| "?".into())
}

pub fn scene(view: &View, light: &dyn Fn(Rect) -> bool) -> Scene {
    let (w, h) = view.size;
    let k = scale_of(view.size);
    let mut b = Build { view, front: Vec::new(), glass: Vec::new(), hits: Vec::new(), light };

    let clock = clock_rect(view.size);
    let light = view.clock_light;
    b.art(Art::Clock { minute: view.minute, light, h24: view.h24 }, clock);
    let mut scrims: Vec<Item> = view
        .scrim
        .iter()
        .zip(scrim_rects(view.size))
        .filter(|(a, _)| **a > 0.0)
        .map(|(a, at)| Item::Art { art: Art::Scrim { light, alpha: (a.min(1.0) * 1000.0).round() as u32 }, at })
        .collect();

    // The bars along the bottom.
    let (margin, bar) = (28.0 * k, 52.0 * k);
    let bar_top = h - margin - bar;

    // The field, where the design has it, or higher on a short screen.
    let (pill_w, pill_h) = ((320.0 * k).min(w - 2.0 * margin), 56.0 * k);
    let line_h = 24.0 * k;
    let pill_top = field_top(view.size);
    let pill = Rect::new(((w - pill_w) / 2.0).round() + view.shake, pill_top, pill_w, pill_h);
    let name_h = 23.0 * k;
    let name_top = self::name_top(view.size);
    let d = (68.0 * k).round();
    let avatar_top = name_top - 9.0 * k - d;
    let avatar = avatar_top >= clock.y + DATE_END;

    if let Some(field) = &view.field {
        let single;
        let (people, chosen_at, chosen) = match &view.login {
            Some(l) => (&l.people, l.person_at, l.person),
            None => {
                single = vec![view.name.clone()];
                (&single, 0.0, 0)
            }
        };
        let slot = (d + 34.0 * k).round();
        let fit = (((w - 2.0 * margin) / slot) as usize).clamp(1, PEOPLE_SHOWN);
        let shown = people.len().min(fit);
        let first = (chosen + 1).saturating_sub(shown).min(people.len() - shown);
        let left = ((w - slot * shown as f64) / 2.0).round();
        let top = if avatar { avatar_top } else { name_top };
        let cell = |i: f64| Rect::new(left + (i - first as f64) * slot + 6.0, top - 8.0 * k, slot - 12.0, name_top + name_h - top + 12.0 * k);
        for (i, name) in people.iter().enumerate().skip(first).take(shown) {
            let centre = left + ((i - first) as f64 + 0.5) * slot;
            let name_at = Rect::new(centre - slot / 2.0 + 4.0, name_top, slot - 8.0, name_h);
            // One person has the screen's width for their name.
            let name_at = if shown == 1 { Rect::new(centre - 200.0, name_top, 400.0, name_h) } else { name_at };
            b.on_wallpaper(name, 17.0 * k, 600, name_at, view.name_light);
            if avatar {
                let circle = Rect::new((centre - d / 2.0).round(), top, d, d);
                b.text(&initial(name), 27.0 * k, 600, circle, view.text);
                b.glass(circle, d / 2.0);
            }
            if view.login.is_some() && people.len() > 1 {
                b.hits.push((cell(i as f64), Hit::Person(i)));
                if view.login.as_ref().and_then(|l| l.focus) == Some(Hit::Person(i)) {
                    b.focus_ring(cell(i as f64), 18.0 * k);
                }
                if view.hover == Some(Hit::Person(i)) && i != chosen {
                    b.chosen(cell(i as f64), 18.0 * k, 0.45);
                }
            }
        }
        if view.login.is_some() && people.len() > 1 {
            let at = chosen_at.clamp(first as f64, (first + shown - 1) as f64);
            b.chosen(cell(at), 18.0 * k, 1.0);
        }

        // The field: its words or shapes, the arrow, then the glass.
        let go_d = 44.0 * k;
        let go = Rect::new(pill.x + pill.w - 6.0 * k - go_d, pill.y + 6.0 * k, go_d, go_d);
        let typed = !field.shapes.is_empty() || field.visible.as_deref().is_some_and(|v| !v.is_empty());
        let (go_fill, go_ink) = if typed {
            (ink(view.accent), if view.dark { [14, 18, 48, 255] } else { [255, 255, 255, 255] })
        } else {
            (ink(Rgba(1.0, 1.0, 1.0, if view.dark { 0.11 } else { 0.4 })), ink(view.text))
        };
        b.art(Art::Arrow { ink: go_ink }, go);
        b.art(Art::Fill { radius: (go_d * 50.0) as u32, ink: go_fill }, go);
        // What's typed stays in the middle of the pill, clear of the arrow.
        let inside = Rect::new(pill.x + go_d, pill.y, pill.w - 2.0 * go_d, pill.h);
        match &field.visible {
            Some(text) if !text.is_empty() => {
                let tail: String = text.chars().skip(text.chars().count().saturating_sub(24)).collect();
                b.text(&tail, 15.0 * k, 500, inside, view.text);
            }
            _ if field.shapes.is_empty() => {
                let dim = view.text.with_alpha(if view.dark { 0.82 } else { 1.0 });
                b.text(&field.placeholder, 15.0 * k, 500, inside, dim);
            }
            _ => {
                let shapes = field.shapes[field.shapes.len().saturating_sub(SHOWN)..].to_vec();
                b.art(Art::Marks { shapes, k: (k * 100.0) as u32, ink: ink(view.text) }, inside);
            }
        }
        if view.name_scrim > 0.0 {
            let row = (slot * shown as f64).max(280.0);
            let at = Rect::new((w - row) / 2.0, name_top, row, name_h).grow(14.0 * k);
            let art = Art::Scrim { light: view.name_light, alpha: (view.name_scrim.min(1.0) * 1000.0).round() as u32 };
            scrims.push(Item::Art { art, at });
        }
        b.hits.push((go, Hit::Go));
        b.hits.push((pill, Hit::Field));
        b.glass(pill, pill_h / 2.0);
    }

    if let Some(line) = &view.line {
        let at = Rect::new((w - 560.0_f64.min(w)) / 2.0, pill.y + pill_h + 8.0 * k, 560.0_f64.min(w), line_h);
        let light = (b.light)(Rect::new(w / 2.0 - 90.0, at.y, 180.0, at.h));
        // Small dark text over deep water needs a little glass under it.
        if !light {
            let width = (text_width(line, (15.0 * k) as f32, 600) as f64 + 28.0 * k).min(at.w);
            b.on_wallpaper(line, 15.0 * k, 600, at, light);
            let under = Rect::new((w - width) / 2.0, at.y, width, at.h);
            b.art(Art::Fill { radius: (line_h * 50.0) as u32, ink: [245, 250, 250, 153] }, under);
        } else {
            b.on_wallpaper(line, 15.0 * k, 600, at, light);
        }
    }

    if let Some(login) = &view.login {
        b.art(Art::Logo, Rect::new(margin, margin, 36.0 * k, 36.0 * k));
        let power: Vec<&str> = login.power.iter().map(String::as_str).collect();
        let power_w = segment_widths(&power, k).iter().sum::<f64>() + 8.0 * k;
        b.segmented(w - margin - power_w, bar_top, k, &power, None, Hit::Power);
        let sessions: Vec<&str> = login.sessions.iter().map(String::as_str).collect();
        let sessions_w = segment_widths(&sessions, k).iter().sum::<f64>() + 8.0 * k;
        if sessions.len() > 1 {
            // Stacked above the power bar where the two would meet.
            let y = if margin + sessions_w + 12.0 > w - margin - power_w { bar_top - bar - 8.0 } else { bar_top };
            b.segmented(margin, y, k, &sessions, Some(login.session_at), Hit::Session);
        }
        if !view.chip.is_empty() {
            let cw = text_width(&view.chip, (14.0 * k) as f32, 500) as f64 + 40.0 * k;
            let x = w - margin - power_w - 10.0 * k - cw;
            // Only where it has room of its own.
            if x > margin + if sessions.len() > 1 { sessions_w + 10.0 } else { 0.0 } {
                let at = Rect::new(x, bar_top + 2.0 * k, cw, bar - 4.0 * k);
                b.text(&view.chip, 14.0 * k, 500, at, view.text);
                b.glass(at, at.h / 2.0);
            }
        }
    } else if !view.chip.is_empty() {
        let cw = text_width(&view.chip, (14.0 * k) as f32, 500) as f64 + 40.0 * k;
        let at = Rect::new(w - margin - cw, h - margin - 48.0 * k, cw, 48.0 * k);
        b.text(&view.chip, 14.0 * k, 500, at, view.text);
        b.glass(at, at.h / 2.0);
    }

    // The veil helps the ink that was chosen, whatever the theme.
    b.art(Art::Veil { dark: view.clock_light }, Rect::new(0.0, 0.0, w, h));
    let Build { mut front, mut glass, hits, .. } = b;
    // The veil stays behind the glass.
    let veil = front.pop();
    front.append(&mut glass);
    front.extend(scrims);
    front.extend(veil);
    Scene { items: front, hits }
}

// --- Drawing ---------------------------------------------------------------------------

fn font_data() -> Option<&'static [u8]> {
    static DATA: OnceLock<Option<Vec<u8>>> = OnceLock::new();
    DATA.get_or_init(|| {
        [
            "/usr/share/fonts/plus-jakarta-sans/PlusJakartaSans-Variable.ttf",
            "/usr/share/fonts/TTF/DejaVuSans.ttf",
            "/usr/share/fonts/noto/NotoSans-Regular.ttf",
        ]
        .iter()
        .find_map(|path| std::fs::read(path).ok().filter(|b| Face::parse(b, 0).is_ok()))
    })
    .as_deref()
}

/// The font at a weight (a static one has only its own).
fn face(weight: u16) -> Option<Face<'static>> {
    let mut face = Face::parse(font_data()?, 0).ok()?;
    let _ = face.set_variation(Tag::from_bytes(b"wght"), weight as f32);
    Some(face)
}

fn advance(face: &Face, c: char, size: f32) -> f32 {
    let glyph = face.glyph_index(c).unwrap_or_default();
    face.glyph_hor_advance(glyph).unwrap_or(0) as f32 * size / face.units_per_em() as f32
}

pub fn text_width(text: &str, size: f32, weight: u16) -> f32 {
    face(weight).map_or(text.chars().count() as f32 * size * 0.55, |f| text.chars().map(|c| advance(&f, c, size)).sum())
}

struct Outline {
    path: PathBuilder,
    x: f32,
    y: f32,
    s: f32,
}

impl Outline {
    fn at(&self, x: f32, y: f32) -> (f32, f32) {
        (self.x + x * self.s, self.y - y * self.s)
    }
}

impl OutlineBuilder for Outline {
    fn move_to(&mut self, x: f32, y: f32) {
        let (x, y) = self.at(x, y);
        self.path.move_to(x, y);
    }
    fn line_to(&mut self, x: f32, y: f32) {
        let (x, y) = self.at(x, y);
        self.path.line_to(x, y);
    }
    fn quad_to(&mut self, x1: f32, y1: f32, x: f32, y: f32) {
        let ((x1, y1), (x, y)) = (self.at(x1, y1), self.at(x, y));
        self.path.quad_to(x1, y1, x, y);
    }
    fn curve_to(&mut self, x1: f32, y1: f32, x2: f32, y2: f32, x: f32, y: f32) {
        let ((x1, y1), (x2, y2), (x, y)) = (self.at(x1, y1), self.at(x2, y2), self.at(x, y));
        self.path.cubic_to(x1, y1, x2, y2, x, y);
    }
    fn close(&mut self) {
        self.path.close();
    }
}

/// One line with its left end at `x`, its line box's middle at `cy` (pixels);
/// `track` is added after each character.
fn draw_run(pixmap: &mut Pixmap, face: &Face, text: &str, x: f32, cy: f32, size: f32, track: f32, colour: Rgba) {
    let s = size / face.units_per_em() as f32;
    let baseline = cy + (face.ascender() as f32 + face.descender() as f32) / 2.0 * s;
    let mut out = Outline { path: PathBuilder::new(), x, y: baseline, s };
    for c in text.chars() {
        if let Some(glyph) = face.glyph_index(c) {
            face.outline_glyph(glyph, &mut out);
        }
        out.x += advance(face, c, size) + track;
    }
    if let Some(path) = out.path.finish() {
        pixmap.fill_path(&path, &crate::deco::paint(colour), FillRule::Winding, Tf::identity(), None);
    }
}

/// A line centred on (cx, cy) in `room`, cut with an ellipsis if too long,
/// with its soft edge if it has one.
#[allow(clippy::too_many_arguments)]
fn draw_line(pixmap: &mut Pixmap, text: &str, cx: f32, cy: f32, room: f32, size: f32, weight: u16, colour: Rgba, halo: Option<Rgba>, s: f32) {
    let Some(face) = face(weight) else { return };
    let mut shown: String = text.chars().take(256).collect();
    let width = |t: &str| t.chars().map(|c| advance(&face, c, size)).sum::<f32>();
    if width(&shown) > room {
        while !shown.is_empty() && width(&shown) + advance(&face, '…', size) > room {
            shown.pop();
        }
        shown = shown.trim_end().to_string() + "…";
    }
    let x = cx - width(&shown) / 2.0;
    if let Some(halo) = halo {
        // Three faint offsets for a soft edge (no blur to be had here).
        for dy in [1.0, 2.0, 3.5] {
            draw_run(pixmap, &face, &shown, x, cy + dy * s, size, 0.0, halo);
        }
    }
    draw_run(pixmap, &face, &shown, x, cy, size, 0.0, colour);
}

fn draw_clock(pixmap: &mut Pixmap, minute: i64, light: bool, h24: bool, s: f32) -> Option<()> {
    let at = chrono::DateTime::from_timestamp(minute * 60, 0)?.with_timezone(&chrono::Local);
    let (colour, halo) = wallpaper_ink(light);
    let (colour, halo) = (rgba(colour), rgba(halo));
    let face = face(300)?;
    let time = clock_words(at.hour(), at.minute(), h24);
    let size = CLOCK_PT * s;
    // The desktop clock's tracking (-0.045 em).
    let track = -0.045 * size;
    let width = time.chars().map(|c| advance(&face, c, size)).sum::<f32>() + track * (time.len() as f32 - 1.0);
    // Half a tracking right of centre, as the desktop's sits.
    let x = (CLOCK_SIZE.0 as f32 * s - width) / 2.0 + (CLOCK_PT * 0.045 / 2.0 + 0.5) * s;
    for dy in [1.0, 2.0, 3.5] {
        draw_run(pixmap, &face, &time, x, (74.0 + dy) * s, size, track, halo);
    }
    draw_run(pixmap, &face, &time, x, 74.0 * s, size, track, colour);
    let cx = CLOCK_SIZE.0 as f32 * s / 2.0;
    let date = at.format("%A, %-d %B").to_string();
    draw_line(pixmap, &date, cx, 169.0 * s, CLOCK_SIZE.0 as f32 * s, 21.0 * s, 500, colour, Some(halo), s);
    Some(())
}

/// Forge's small shapes, about 2`r` across, centred on (x, y): circle,
/// rounded square, triangle, diamond, four-pointed spark.
fn shape_path(shape: u8, x: f32, y: f32, r: f32) -> Option<tiny_skia::Path> {
    let mut pb = PathBuilder::new();
    match shape % SHAPES {
        0 => pb.push_circle(x, y, r * 0.95),
        1 => return rounded_rect(x - r * 0.87, y - r * 0.87, r * 1.73, r * 1.73, r * 0.37),
        2 => {
            pb.move_to(x, y - r);
            pb.line_to(x + r * 1.05, y + r * 0.83);
            pb.line_to(x - r * 1.05, y + r * 0.83);
            pb.close();
        }
        3 => {
            pb.move_to(x, y - r * 1.12);
            pb.line_to(x + r * 1.12, y);
            pb.line_to(x, y + r * 1.12);
            pb.line_to(x - r * 1.12, y);
            pb.close();
        }
        _ => {
            let r = r * 1.33;
            pb.move_to(x, y - r);
            pb.quad_to(x, y, x + r, y);
            pb.quad_to(x, y, x, y + r);
            pb.quad_to(x, y, x - r, y);
            pb.quad_to(x, y, x, y - r);
            pb.close();
        }
    }
    pb.finish()
}

/// `art` for a rect of `size` logical pixels at output scale `s`.
pub fn paint_art(art: &Art, size: (f64, f64), s: f32) -> Option<Pixmap> {
    // The veil is a few pixels wide and stretched.
    let (pw, ph) = match art {
        Art::Veil { .. } => (4, 256),
        _ => ((size.0 as f32 * s).round().max(1.0) as u32, (size.1 as f32 * s).round().max(1.0) as u32),
    };
    let mut pixmap = Pixmap::new(pw, ph)?;
    let (w, h) = (pw as f32, ph as f32);
    match art {
        Art::Clock { minute, light, h24 } => draw_clock(&mut pixmap, *minute, *light, *h24, s)?,
        Art::Scrim { light, alpha } => {
            let a = (*alpha as f32 / 1000.0 * 255.0).round() as u8;
            let shade = |a: u8| if *light { tiny_skia::Color::from_rgba8(10, 14, 34, a) } else { tiny_skia::Color::from_rgba8(255, 255, 255, a) };
            // A circle squeezed to the rect's shape, soft at its edge.
            let r = w / 2.0;
            let shader = tiny_skia::RadialGradient::new(
                Point::from_xy(0.0, 0.0),
                0.0,
                Point::from_xy(0.0, 0.0),
                r,
                vec![GradientStop::new(0.0, shade(a)), GradientStop::new(0.5, shade(a)), GradientStop::new(1.0, shade(0))],
                SpreadMode::Pad,
                Tf::from_row(1.0, 0.0, 0.0, h / w, w / 2.0, h / 2.0),
            )?;
            let paint = tiny_skia::Paint { shader, ..Default::default() };
            pixmap.fill_rect(tiny_skia::Rect::from_xywh(0.0, 0.0, w, h)?, &paint, Tf::identity(), None);
        }
        Art::Text { text, size, weight, ink, halo } => {
            // A halo's rect is 6 px bigger all round than the words'.
            let room = if halo.is_some() { w - 12.0 * s } else { w };
            draw_line(&mut pixmap, text, w / 2.0, h / 2.0, room, *size as f32 / 100.0 * s, *weight, rgba(*ink), halo.map(rgba), s);
        }
        Art::Fill { radius, ink } => {
            let r = (*radius as f32 / 100.0 * s).min(w / 2.0).min(h / 2.0);
            pixmap.fill_path(&rounded_rect(0.0, 0.0, w, h, r)?, &crate::deco::paint(rgba(*ink)), FillRule::Winding, Tf::identity(), None);
        }
        Art::Ring { radius, ink } => {
            let line = 2.0 * s;
            let r = (*radius as f32 / 100.0 * s).min(w / 2.0).min(h / 2.0);
            let path = rounded_rect(line / 2.0, line / 2.0, w - line, h - line, r)?;
            pixmap.stroke_path(&path, &crate::deco::paint(rgba(*ink)), &Stroke { width: line, ..Default::default() }, Tf::identity(), None);
        }
        Art::Marks { shapes, k, ink } => {
            let k = *k as f32 / 100.0;
            let step = 20.0 * k * s;
            let x0 = w / 2.0 - step * (shapes.len() as f32 - 1.0) / 2.0;
            for (i, shape) in shapes.iter().enumerate() {
                if let Some(path) = shape_path(*shape, x0 + step * i as f32, h / 2.0, 6.0 * k * s) {
                    pixmap.fill_path(&path, &crate::deco::paint(rgba(*ink)), FillRule::Winding, Tf::identity(), None);
                }
            }
        }
        Art::Arrow { ink } => {
            // The design's 18 px arrow in a 44 px button, on its 24 grid.
            let u = w * 18.0 / 44.0 / 24.0;
            let (ox, oy) = (w / 2.0 - 12.0 * u, h / 2.0 - 12.0 * u);
            let mut pb = PathBuilder::new();
            pb.move_to(ox + 5.0 * u, oy + 12.0 * u);
            pb.line_to(ox + 19.0 * u, oy + 12.0 * u);
            pb.move_to(ox + 13.0 * u, oy + 6.0 * u);
            pb.line_to(ox + 19.0 * u, oy + 12.0 * u);
            pb.line_to(ox + 13.0 * u, oy + 18.0 * u);
            let stroke = Stroke { width: 2.4 * u, line_cap: tiny_skia::LineCap::Round, line_join: tiny_skia::LineJoin::Round, ..Default::default() };
            pixmap.stroke_path(&pb.finish()?, &crate::deco::paint(rgba(*ink)), &stroke, Tf::identity(), None);
        }
        Art::Logo => {
            // The Spark-F, on the design's 100 x 100 grid, cropped to the mark.
            let u = w / 62.0;
            let tf = Tf::from_translate(-22.0, -20.0).post_scale(u, u);
            let cream = crate::deco::paint(Rgba(0.949, 0.937, 0.918, 1.0));
            for (x, y, rw, rh) in [(26.0, 22.0, 13.0, 58.0), (26.0, 22.0, 46.0, 13.0), (26.0, 45.0, 30.0, 12.0)] {
                pixmap.fill_path(&rounded_rect(x, y, rw, rh, 3.0)?, &cream, FillRule::Winding, tf, None);
            }
            let mut pb = PathBuilder::new();
            pb.push_circle(68.0, 51.0, 6.5);
            pixmap.fill_path(&pb.finish()?, &crate::deco::paint(Rgba(1.0, 0.416, 0.102, 1.0)), FillRule::Winding, tf, None);
        }
        Art::Veil { dark } => {
            let night = |a: u8| tiny_skia::Color::from_rgba8(10, 14, 34, a);
            let day = |a: u8| tiny_skia::Color::from_rgba8(255, 255, 255, a);
            let stops = if *dark {
                vec![GradientStop::new(0.0, night(0x52)), GradientStop::new(0.45, night(0)), GradientStop::new(1.0, night(0x40))]
            } else {
                vec![GradientStop::new(0.0, day(0x26)), GradientStop::new(0.5, day(0)), GradientStop::new(1.0, day(0))]
            };
            let shader = LinearGradient::new(Point::from_xy(0.0, 0.0), Point::from_xy(0.0, h), stops, SpreadMode::Pad, Tf::identity())?;
            let paint = tiny_skia::Paint { shader, ..Default::default() };
            pixmap.fill_rect(tiny_skia::Rect::from_xywh(0.0, 0.0, w, h)?, &paint, Tf::identity(), None);
        }
    }
    Some(pixmap)
}

#[cfg(test)]
mod tests;
