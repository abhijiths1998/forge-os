//! Window motion (docs/design/still-water/MOTION.md): the movements of the
//! "Glass window motion" page (motion/motion.html), its durations, curves and
//! constants. Only the numbers: what draws them is motion_draw.rs.
//!
//! Everything here is in logical pixels, relative to the output's top left,
//! y down, z toward the viewer, as in the page.

use std::f64::consts::PI;

// --- What theme.json asks for ---------------------------------------------------------

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[derive(Hash)]
pub enum Effect {
    Pop,
    Drop,
    Fold,
    Screen,
    Blinds,
    Slices,
    Shatter,
    Swirl,
    Pour,
    Shrink,
    /// Minimise's "fold".
    Tuck,
    Stream,
    Spin,
}

pub const SHOW: [Effect; 8] = [Effect::Pop, Effect::Drop, Effect::Fold, Effect::Screen, Effect::Blinds, Effect::Slices, Effect::Shatter, Effect::Swirl];
pub const HIDE: [Effect; 5] = [Effect::Pour, Effect::Shrink, Effect::Tuck, Effect::Stream, Effect::Spin];

impl Effect {
    /// As theme.json names it.
    pub fn name(self) -> &'static str {
        match self {
            Effect::Pop => "pop",
            Effect::Drop => "drop",
            Effect::Fold | Effect::Tuck => "fold",
            Effect::Screen => "screen",
            Effect::Blinds => "blinds",
            Effect::Slices => "slices",
            Effect::Shatter => "shatter",
            Effect::Swirl => "swirl",
            Effect::Pour => "pour",
            Effect::Shrink => "shrink",
            Effect::Stream => "stream",
            Effect::Spin => "spin",
        }
    }

    /// The page's duration, in seconds at speed 100 %.
    pub fn secs(self) -> f64 {
        match self {
            Effect::Pop => 0.38,
            Effect::Drop => 0.62,
            Effect::Fold => 0.5,
            Effect::Screen => 0.46,
            Effect::Blinds => 0.62,
            Effect::Slices => 0.58,
            Effect::Shatter => 0.95,
            Effect::Swirl => 0.85,
            Effect::Pour => 0.62,
            Effect::Shrink => 0.32,
            Effect::Tuck => 0.46,
            Effect::Stream => 0.8,
            Effect::Spin => 0.62,
        }
    }

    /// Effects that cut the window into pieces. The page draws those without
    /// the window's shadow.
    pub fn pieces(self) -> bool {
        matches!(self, Effect::Blinds | Effect::Slices | Effect::Shatter | Effect::Swirl | Effect::Pour | Effect::Stream)
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Choice {
    One(Effect),
    Random,
}

impl Choice {
    fn parse(value: &serde_json::Value, of: &[Effect]) -> Option<Choice> {
        let name = value.as_str()?;
        if name == "random" {
            return Some(Choice::Random);
        }
        of.iter().copied().find(|e| e.name() == name).map(Choice::One)
    }
}

/// theme.json's `motion`. What is missing (None) moves as Still Water always
/// has.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Motion {
    pub open: Option<Choice>,
    pub close: Option<Choice>,
    pub minimise: Option<Choice>,
    /// 0..100. Set, the spring, the drag lean and the throw are on.
    pub bounce: Option<f64>,
    /// 1 is the page's 100 %: over its effects and its spring.
    pub speed: f64,
}

impl Default for Motion {
    fn default() -> Self {
        Motion { open: None, close: None, minimise: None, bounce: None, speed: 1.0 }
    }
}

/// The page's bounce, for effects when theme.json names none.
pub const BOUNCE: f64 = 42.0;

impl Motion {
    pub fn from_json(json: &serde_json::Value) -> Self {
        Motion {
            open: Choice::parse(&json["open"], &SHOW),
            close: Choice::parse(&json["close"], &SHOW),
            minimise: Choice::parse(&json["minimise"], &HIDE),
            bounce: json["bounce"].as_f64().map(|b| b.clamp(0.0, 100.0)),
            speed: json["speed"].as_f64().map_or(1.0, |s| s.clamp(10.0, 200.0) / 100.0),
        }
    }
}

/// Random, never the last one again (by name, over all three, as the page).
#[derive(Debug)]
pub struct Picker {
    rng: Rng,
    last: &'static str,
}

impl Picker {
    pub fn new(seed: u64) -> Self {
        Picker { rng: Rng::new(seed), last: "" }
    }

    pub fn pick(&mut self, choice: Choice, of: &[Effect]) -> Effect {
        match choice {
            Choice::One(e) => e,
            Choice::Random => {
                let other: Vec<Effect> = of.iter().copied().filter(|e| e.name() != self.last).collect();
                let e = other[((self.rng.next() * other.len() as f64) as usize).min(other.len() - 1)];
                self.last = e.name();
                e
            }
        }
    }
}

/// xorshift: the pieces' scatter needs no better.
#[derive(Debug, Clone)]
pub struct Rng(u64);

impl Rng {
    pub fn new(seed: u64) -> Self {
        Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1)
    }

    /// 0 up to 1.
    pub fn next(&mut self) -> f64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 11) as f64 / (1u64 << 53) as f64
    }
}

// --- One effect's clock ----------------------------------------------------------------

/// Where an effect is: `p` 0 is the whole window, 1 is gone. It can turn
/// round anywhere and goes back the way it came.
#[derive(Clone, Copy, Debug)]
pub struct Clock {
    pub effect: Effect,
    pub p: f64,
    pub to: f64,
    /// Started by coming in: Pop, Drop and Fold have their own curve for it.
    pub into: bool,
}

impl Clock {
    pub fn coming(effect: Effect) -> Self {
        Clock { effect, p: 1.0, to: 0.0, into: true }
    }

    pub fn going(effect: Effect) -> Self {
        Clock { effect, p: 0.0, to: 1.0, into: false }
    }

    /// `dt` in seconds, speed already in it.
    pub fn step(&mut self, dt: f64) {
        let d = dt / self.effect.secs();
        self.p = if self.to > self.p { (self.p + d).min(self.to) } else { (self.p - d).max(self.to) };
    }

    pub fn done(&self) -> bool {
        self.p == self.to
    }
}

// --- The spring ------------------------------------------------------------------------

fn spring_constants(bounce: f64) -> (f64, f64) {
    let (f, z) = (16.5, 1.0 - 0.0068 * bounce);
    (f * f, 2.0 * z * f)
}

/// Sub-steps of 4 ms at most.
fn substeps(dt: f64) -> (usize, f64) {
    let n = ((dt / 0.004).ceil() as usize).max(1);
    (n, dt / n as f64)
}

/// The page's spring over several values at once (x, y, w, h).
#[derive(Clone, Copy, Debug)]
pub struct Spring {
    pub at: [f64; 4],
    pub vel: [f64; 4],
}

impl Spring {
    pub fn new(at: [f64; 4]) -> Self {
        Spring { at, vel: [0.0; 4] }
    }

    /// Moves toward `to`; false once it has arrived and stopped.
    pub fn step(&mut self, to: [f64; 4], dt: f64, bounce: f64) -> bool {
        let (k, c) = spring_constants(bounce);
        let (n, h) = substeps(dt);
        let mut busy = false;
        for (i, &to) in to.iter().enumerate() {
            let (at, v) = (&mut self.at[i], &mut self.vel[i]);
            for _ in 0..n {
                *v += ((to - *at) * k - *v * c) * h;
                *at += *v * h;
            }
            if (to - *at).abs() < 0.05 && v.abs() < 1.0 {
                (*at, *v) = (to, 0.0);
            } else {
                busy = true;
            }
        }
        busy
    }
}

/// The sideways lean while dragged or thrown, in degrees.
#[derive(Clone, Copy, Debug, Default)]
pub struct Lean {
    pub k: f64,
    vel: f64,
}

impl Lean {
    /// `vx` is the window's sideways speed in px/s; false once it is upright.
    pub fn step(&mut self, vx: f64, dt: f64, bounce: f64) -> bool {
        let lean = (vx * -0.0042).clamp(-7.0, 7.0) * (bounce / 42.0);
        let (n, h) = substeps(dt);
        for _ in 0..n {
            self.vel += ((lean - self.k) * 210.0 - self.vel * (22.0 - bounce * 0.12)) * h;
            self.k += self.vel * h;
        }
        if self.k.abs() > 0.01 || self.vel.abs() > 0.05 {
            true
        } else {
            (self.k, self.vel) = (0.0, 0.0);
            false
        }
    }
}

/// A drag's speed, smoothed as the page does.
pub fn smoothed(v: f64, moved: f64, dt: f64) -> f64 {
    lerp(v, moved / dt.max(0.001), 0.4)
}

/// Where a thrown window lands: `(x, y)` it was let go at, `(w, ..)` its
/// width, `screen` the output's size.
pub fn throw(at: (f64, f64), vel: (f64, f64), w: f64, screen: (f64, f64)) -> (f64, f64) {
    let v = |v: f64| v.clamp(-2600.0, 2600.0);
    (clamp(at.0 + v(vel.0) * 0.16, 60.0 - w, screen.0 - 60.0), clamp(at.1 + v(vel.1) * 0.16, 6.0, screen.1 - 130.0))
}

// --- Curves ------------------------------------------------------------------------------

fn clamp(v: f64, a: f64, b: f64) -> f64 {
    v.max(a).min(b)
}

fn lerp(a: f64, b: f64, t: f64) -> f64 {
    a + (b - a) * t
}

/// Smoothstep.
fn sm(t: f64) -> f64 {
    let t = clamp(t, 0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// Staggers the pieces.
fn wait(p: f64, d: f64, k: f64) -> f64 {
    sm(p * (1.0 + k) - d * k)
}

/// How far from whole Pop, Drop, Fold are: 1 gone, 0 whole, a little under
/// while a window coming in overshoots.
pub fn away(g: f64, into: bool, bounce: f64) -> f64 {
    let t = 1.0 - g;
    let b = bounce / 100.0 * 2.6;
    if into { -((b + 1.0) * (t - 1.0).powi(3) + b * (t - 1.0).powi(2)) } else { g * g * (1.4 - 0.4 * g) }
}

// --- Geometry ------------------------------------------------------------------------------

/// A rectangle: x, y, w, h.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Box4 {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

/// One piece of the window: a convex polygon of it (window-local, may reach
/// past the edges into the shadow) and where each corner is drawn, as
/// homogeneous points (X, Y, W) on the output.
#[derive(Clone, Debug)]
pub struct Piece {
    pub src: Vec<[f64; 2]>,
    pub dst: Vec<[f64; 3]>,
    pub alpha: f32,
    /// The white of the Screen effect, 0..1.
    pub glow: f32,
}

/// One cut of the window: its corners, its centre from the window's, and
/// three dice.
#[derive(Clone, Debug)]
pub struct Shape {
    pub corners: Vec<[f64; 2]>,
    pub dx: f64,
    pub dy: f64,
    pub dice: [f64; 3],
}

const CUTS: usize = 30;

/// How `effect` cuts a window `w` by `h` (empty for the whole-window ones).
pub fn shapes(effect: Effect, w: f64, h: f64, rng: &mut Rng) -> Vec<Shape> {
    let mut polys: Vec<Vec<[f64; 2]>> = Vec::new();
    let mut grid = |cols: usize, rows: usize| {
        for j in 0..rows {
            for i in 0..cols {
                let (x0, x1) = (i as f64 * w / cols as f64, (i + 1) as f64 * w / cols as f64);
                let (y0, y1) = (j as f64 * h / rows as f64, (j + 1) as f64 * h / rows as f64);
                polys.push(vec![[x0, y0], [x1, y0], [x1, y1], [x0, y1]]);
            }
        }
    };
    match effect {
        Effect::Pour => grid(1, CUTS),
        Effect::Blinds => grid(1, 9),
        Effect::Slices => grid(9, 1),
        Effect::Swirl | Effect::Stream => grid(clamp((w / 52.0).round(), 4.0, 9.0) as usize, clamp((h / 52.0).round(), 3.0, 6.0) as usize),
        Effect::Shatter => {
            let (c, r) = (6usize, 4usize);
            let mut p = vec![[0.0; 2]; (c + 1) * (r + 1)];
            for j in 0..=r {
                for i in 0..=c {
                    let mut jit = |k: usize, n: usize| k as f64 + if k % n != 0 { (rng.next() - 0.5) * 0.62 } else { 0.0 };
                    p[j * (c + 1) + i] = [jit(i, c) * w / c as f64, jit(j, r) * h / r as f64];
                }
            }
            for j in 0..r {
                for i in 0..c {
                    let at = |i: usize, j: usize| p[j * (c + 1) + i];
                    let (a, b, d, e) = (at(i, j), at(i + 1, j), at(i, j + 1), at(i + 1, j + 1));
                    if rng.next() < 0.5 {
                        polys.push(vec![a, b, d]);
                        polys.push(vec![b, e, d]);
                    } else {
                        polys.push(vec![a, b, e]);
                        polys.push(vec![a, e, d]);
                    }
                }
            }
        }
        _ => {}
    }
    polys
        .into_iter()
        .map(|corners| {
            let span = |k: usize| {
                let v = corners.iter().map(|p| p[k]);
                (v.clone().fold(f64::MAX, f64::min) + v.fold(f64::MIN, f64::max)) / 2.0
            };
            let (dx, dy) = (span(0) - w / 2.0, span(1) - h / 2.0);
            let dice = [rng.next(), rng.next(), rng.next()];
            Shape { corners, dx, dy, dice }
        })
        .collect()
}

type V3 = [f64; 3];

fn rot_x(p: V3, a: f64) -> V3 {
    let (s, c) = a.sin_cos();
    [p[0], p[1] * c - p[2] * s, p[1] * s + p[2] * c]
}

fn rot_y(p: V3, a: f64) -> V3 {
    let (s, c) = a.sin_cos();
    [p[0] * c + p[2] * s, p[1], -p[0] * s + p[2] * c]
}

fn rot_z(p: V3, a: f64) -> V3 {
    let (s, c) = a.sin_cos();
    [p[0] * c - p[1] * s, p[0] * s + p[1] * c, p[2]]
}

/// CSS rotate3d(): about `axis`, by `a`.
fn rot_axis(p: V3, axis: V3, a: f64) -> V3 {
    let n = axis.iter().map(|v| v * v).sum::<f64>().sqrt();
    if n < 1e-9 {
        return p;
    }
    let k = axis.map(|v| v / n);
    let (s, c) = a.sin_cos();
    let dot = k[0] * p[0] + k[1] * p[1] + k[2] * p[2];
    let cross = [k[1] * p[2] - k[2] * p[1], k[2] * p[0] - k[0] * p[2], k[0] * p[1] - k[1] * p[0]];
    std::array::from_fn(|i| p[i] * c + cross[i] * s + k[i] * dot * (1.0 - c))
}

/// `v` (from `origin`) seen from `d` away (0: no perspective), then scaled by
/// `s` about the origin: a homogeneous point.
fn project(v: V3, origin: (f64, f64), d: f64, s: f64) -> V3 {
    let w = if d > 0.0 { (d - v[2]) / d } else { 1.0 };
    [origin.0 * w + s * v[0], origin.1 * w + s * v[1], w]
}

/// What a frame of an effect is made from.
#[derive(Clone, Copy, Debug)]
pub struct Scene {
    /// The window's frame.
    pub window: Box4,
    /// Its icon in the dock, already inset.
    pub icon: Box4,
    /// The output's height.
    pub screen_h: f64,
    pub bounce: f64,
    /// Lean, degrees.
    pub lean: f64,
    /// How far the texture reaches past the window.
    pub margin: f64,
}

/// Pieces reach this far past the window's edge, so its own antialiased
/// outline is what is seen.
const BLEED: f64 = 2.0;

/// The whole window, one quad, each corner put where `place` says (from the
/// window's centre).
fn whole(s: &Scene, alpha: f64, glow: f64, place: impl Fn(V3) -> V3) -> Vec<Piece> {
    let Box4 { w, h, .. } = s.window;
    let m = s.margin;
    let src = vec![[-m, -m], [w + m, -m], [w + m, h + m], [-m, h + m]];
    let dst = src.iter().map(|p| place([p[0] - w / 2.0, p[1] - h / 2.0, 0.0]));
    let dst = dst.collect();
    vec![Piece { src, dst, alpha: alpha as f32, glow: glow as f32 }]
}

/// The window as it rests.
pub fn at_rest(s: &Scene) -> Vec<Piece> {
    let c = (s.window.x + s.window.w / 2.0, s.window.y + s.window.h / 2.0);
    whole(s, 1.0, 0.0, |p| project(p, c, 0.0, 1.0))
}

/// The window drawn over `drawn` (the spring has it there), leaning as the
/// page's skewX: about its middle, after any stretch.
pub fn leaning(s: &Scene, drawn: Box4) -> Vec<Piece> {
    let c = (drawn.x + drawn.w / 2.0, drawn.y + drawn.h / 2.0);
    let (kx, ky) = (drawn.w / s.window.w.max(1.0), drawn.h / s.window.h.max(1.0));
    let skew = s.lean.to_radians().tan();
    whole(s, 1.0, 0.0, |p| {
        let (x, y) = (p[0] * kx, p[1] * ky);
        project([x + skew * y, y, 0.0], c, 0.0, 1.0)
    })
}

/// The frame of `clock` in `scene`, back to front. Empty when gone.
pub fn frame(clock: &Clock, scene: &Scene, cuts: &[Shape]) -> Vec<Piece> {
    let p = clock.p;
    if p >= 1.0 {
        return Vec::new();
    }
    if p <= 0.0 {
        return at_rest(scene);
    }
    let Box4 { x, y, w, h } = scene.window;
    let icon = scene.icon;
    let (cx, cy) = (x + w / 2.0, y + h / 2.0);
    let a = away(p, clock.into, scene.bounce);
    match clock.effect {
        Effect::Pop => {
            let s = 1.0 - 0.3 * a;
            whole(scene, clamp((1.0 - p) * 2.4, 0.0, 1.0), 0.0, |q| project(q, (cx, cy), 0.0, s))
        }
        Effect::Drop => {
            let (dy, turn) = if clock.into { (-a * (y + h + 30.0), a * -7.0) } else { (a * (scene.screen_h - y + 80.0), a * 17.0) };
            whole(scene, 1.0, 0.0, |q| project(rot_z(q, turn.to_radians()), (cx, cy + dy), 0.0, 1.0))
        }
        Effect::Fold => whole(scene, clamp((1.0 - p) * 3.0, 0.0, 1.0), 0.0, |q| {
            let mut q = rot_x(q, (a * -86.0).to_radians());
            q[1] += a * -h * 0.22;
            project(q, (cx, cy), 1000.0, 1.0)
        }),
        Effect::Screen => {
            let (v, hz) = (sm(p / 0.6), sm((p - 0.55) / 0.45));
            let (sx, sy) = (lerp(1.0, 0.004, hz), lerp(1.0, 0.012, v));
            whole(scene, 1.0, sm(p / 0.5), |q| project([q[0] * sx, q[1] * sy, 0.0], (cx, cy), 0.0, 1.0))
        }
        Effect::Shrink | Effect::Tuck | Effect::Spin => {
            // smooth(m) both ways.
            let e = sm(p);
            let arc = if clock.effect == Effect::Spin { (e * PI).sin() * -90.0 } else { 0.0 };
            let ey = if clock.effect == Effect::Tuck { e * e } else { e };
            let at = (lerp(cx, icon.x + icon.w / 2.0, e), lerp(cy, icon.y + icon.h / 2.0, ey) + arc);
            let s = lerp(1.0, icon.w / w, e);
            let alpha = 1.0 - e.powi(4);
            match clock.effect {
                Effect::Tuck => whole(scene, alpha, 0.0, |q| project(rot_x(q, (-68.0 * (e * PI * 0.5).sin()).to_radians()), at, 900.0, s)),
                Effect::Spin => whole(scene, alpha, 0.0, |q| {
                    let q = rot_y(q, ((e * PI).sin() * 50.0).to_radians());
                    project(rot_z(q, (e * 360.0).to_radians()), at, 900.0, s)
                }),
                _ => whole(scene, alpha, 0.0, |q| project(q, at, 0.0, s)),
            }
        }
        Effect::Pour => pour(p, scene, cuts),
        Effect::Blinds | Effect::Slices | Effect::Shatter | Effect::Swirl | Effect::Stream => scatter(clock.effect, p, scene, cuts),
    }
}

/// A shape's corners, those on the window's edge pushed a little past it.
fn bled(shape: &Shape, w: f64, h: f64) -> Vec<[f64; 2]> {
    let push = |v: f64, max: f64| {
        if v <= 0.01 {
            v - BLEED
        } else if v >= max - 0.01 {
            v + BLEED
        } else {
            v
        }
    };
    shape.corners.iter().map(|c| [push(c[0], w), push(c[1], h)]).collect()
}

/// Every strip of the window mapped to a trapezoid, so the sides stay smooth
/// curves down into the icon.
fn pour(p: f64, s: &Scene, cuts: &[Shape]) -> Vec<Piece> {
    let Box4 { x, y, w, h } = s.window;
    let icon = s.icon;
    let (a, b) = (sm(p / 0.46), sm((p - 0.16) / 0.84));
    let (yt, yb) = (lerp(y, icon.y, b), lerp(y + h, icon.y + icon.h, sm(p / 0.56)));
    let edge = |at: f64| {
        let t = sm((at - y) / (icon.y - y).max(1.0)) * a;
        (lerp(x, icon.x, t), lerp(x + w, icon.x + icon.w, t))
    };
    let alpha = clamp((1.0 - p) * 9.0, 0.0, 1.0) as f32;
    let n = cuts.len() as f64;
    let strip = h / n;
    cuts.iter()
        .enumerate()
        .map(|(i, shape)| {
            let (y0, y1) = (lerp(yt, yb, i as f64 / n), lerp(yt, yb, (i + 1) as f64 / n));
            let ((l0, r0), (l1, r1)) = (edge(y0), edge(y1));
            let d = (r0 - l0) / (r1 - l1).max(1e-6);
            let (g, shear, e) = ((d - 1.0) / strip, (l1 * d - l0) / strip, (y1 * d - y0) / strip);
            let src = bled(shape, w, h);
            let dst = src
                .iter()
                .map(|c| {
                    let (u, v) = (c[0], c[1] - i as f64 * strip);
                    [(r0 - l0) / w * u + shear * v + l0, e * v + y0, g * v + 1.0]
                })
                .collect();
            Piece { src, dst, alpha, glow: 0.0 }
        })
        .collect()
}

fn scatter(effect: Effect, p: f64, s: &Scene, cuts: &[Shape]) -> Vec<Piece> {
    let Box4 { x, y, w, h } = s.window;
    let centre = (x + w / 2.0, y + h / 2.0);
    let icon = (s.icon.x + s.icon.w / 2.0, s.icon.y + s.icon.h / 2.0);
    let to_icon = |q: &Shape| (icon.0 - centre.0 - q.dx, icon.1 - centre.1 - q.dy);
    let far = cuts.iter().map(|q| to_icon(q).0.hypot(to_icon(q).1)).fold(1e-6, f64::max);
    let n = cuts.len();
    cuts.iter()
        .enumerate()
        .map(|(i, q)| {
            let [a, b, c] = q.dice;
            // Turn about the piece's centre, move, then fade.
            let (turn, moved, alpha): (Box<dyn Fn(V3) -> V3>, V3, f64) = match effect {
                Effect::Blinds => {
                    let e = wait(p, i as f64 / (n - 1) as f64, 0.9);
                    (Box::new(move |v| rot_x(v, (-92.0 * e).to_radians())), [0.0, 0.0, -60.0 * e], 1.0 - e.powi(5))
                }
                Effect::Slices => {
                    let e = wait(p, (i as f64 - (n - 1) as f64 / 2.0).abs() / (n as f64 / 2.0), 0.45);
                    let dir = if i % 2 == 1 { 1.0 } else { -1.0 };
                    (Box::new(|v| v), [0.0, dir * e * e * h * 1.05, 0.0], 1.0 - e * e)
                }
                Effect::Shatter => {
                    let t = (p - 0.1 * (q.dx / w).hypot(q.dy / h)).max(0.0);
                    let k = 0.6 + a * 0.9;
                    let moved = [q.dx * t * 1.9 * k + (b - 0.5) * 160.0 * t, q.dy * t * 1.1 * k - 150.0 * t * k + 760.0 * t * t, (c - 0.25) * 520.0 * t];
                    let axis = [a - 0.5, b - 0.5, (c - 0.5) * 0.6];
                    let angle = (t * (260.0 + b * 300.0)).to_radians();
                    (Box::new(move |v| rot_axis(v, axis, angle)), moved, clamp((1.0 - p) * 3.0, 0.0, 1.0))
                }
                Effect::Swirl => {
                    let e = wait(p, 1.0 - q.dx.hypot(q.dy) / w.hypot(h) * 2.0, 0.5);
                    let (angle, r) = (e * e * 5.2, 1.0 - e);
                    let (sin, cos) = angle.sin_cos();
                    let moved = [(q.dx * cos - q.dy * sin) * r - q.dx, (q.dx * sin + q.dy * cos) * r - q.dy, 0.0];
                    let k = (1.0 - e * 0.9).max(0.02);
                    (Box::new(move |v| rot_z([v[0] * k, v[1] * k, 0.0], angle)), moved, 1.0 - e.powi(4))
                }
                _ => {
                    let (tx, ty) = to_icon(q);
                    let e = wait(p, clamp(tx.hypot(ty) / far, 0.0, 1.0), 1.1);
                    let f = (e * PI).sin();
                    let moved = [tx * e + f * (a - 0.5) * 150.0, ty * e.powf(1.5) + f * (b - 0.5) * 50.0, 0.0];
                    let (angle, k) = ((f * (c - 0.5) * 150.0).to_radians(), lerp(1.0, 0.14, e));
                    (Box::new(move |v| rot_z([v[0] * k, v[1] * k, 0.0], angle)), moved, 1.0 - e.powi(8))
                }
            };
            let src = bled(q, w, h);
            let dst = src
                .iter()
                .map(|corner| {
                    let v = turn([corner[0] - w / 2.0 - q.dx, corner[1] - h / 2.0 - q.dy, 0.0]);
                    project([q.dx + moved[0] + v[0], q.dy + moved[1] + v[1], moved[2] + v[2]], centre, 1100.0, 1.0)
                })
                .collect();
            Piece { src, dst, alpha: alpha as f32, glow: 0.0 }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn near(a: f64, b: f64) {
        assert!((a - b).abs() < 2e-5, "{a} != {b}");
    }

    fn scene() -> Scene {
        Scene {
            window: Box4 { x: 200.0, y: 100.0, w: 600.0, h: 400.0 },
            icon: Box4 { x: 941.0, y: 1010.0, w: 38.0, h: 38.0 },
            screen_h: 1080.0,
            bounce: 42.0,
            lean: 0.0,
            margin: 0.0,
        }
    }

    // The numbers here are what the page's own JavaScript gives
    // (motion/motion.html: response(), SCATTER).

    #[test]
    fn the_spring_is_the_pages() {
        let want = [0.0, 0.26009, 0.62293, 0.87218, 0.99194, 1.02856, 1.02759, 1.01650, 1.00693];
        let mut spring = Spring::new([0.0; 4]);
        near(spring.at[0], want[0]);
        for want in &want[1..] {
            // response(k, c, 0.4 s, 8 points): 8 sub-steps each, 6.25 ms.
            let (k, c) = spring_constants(42.0);
            let h = 0.4 / 8.0 / 8.0;
            for _ in 0..8 {
                spring.vel[0] += ((1.0 - spring.at[0]) * k - spring.vel[0] * c) * h;
                spring.at[0] += spring.vel[0] * h;
            }
            near(spring.at[0], *want);
        }
    }

    #[test]
    fn the_spring_arrives_and_stops() {
        let mut spring = Spring::new([0.0, 0.0, 100.0, 100.0]);
        let to = [500.0, 20.0, 900.0, 700.0];
        let mut frames = 0;
        while spring.step(to, 1.0 / 60.0, 42.0) {
            frames += 1;
            assert!(frames < 200);
        }
        assert_eq!(spring.at, to);
        assert!(frames > 20, "{frames}");
    }

    #[test]
    fn the_curve_for_pop_drop_and_fold() {
        near(away(0.3, true, 0.0), 0.027);
        near(away(0.3, true, 42.0), -0.041796);
        near(away(0.3, true, 100.0), -0.1368);
        near(away(0.3, false, 42.0), 0.1152);
        for into in [true, false] {
            near(away(0.0, into, 42.0), 0.0);
            near(away(1.0, into, 42.0), 1.0);
        }
    }

    /// Piece 1 of nine, halfway: where the page puts its centre, and how
    /// opaque it is.
    #[test]
    fn the_pieces_scatter_as_the_pages() {
        let s = scene();
        let centre = (500.0, 300.0);
        let q = (-250.0, -150.0);
        let piece = Shape { corners: vec![[300.0 + q.0, 200.0 + q.1]], dx: q.0, dy: q.1, dice: [0.2, 0.7, 0.9] };
        let cuts = vec![piece; 9];
        let at = |effect| {
            let got = &scatter(effect, 0.5, &s, &cuts)[1];
            let d = got.dst[0];
            ((d[0] / d[2], d[1] / d[2]), got.alpha as f64)
        };
        // Where a point at `v` from the window's centre lands (perspective
        // 1100 about it).
        let seen = |v: [f64; 3]| {
            let k = 1100.0 / (1100.0 - v[2]);
            (centre.0 + v[0] * k, centre.1 + v[1] * k)
        };
        let check = |effect, v: [f64; 3], alpha: f64| {
            let (p, a) = at(effect);
            let want = seen(v);
            assert!((p.0 - want.0).abs() < 1e-3 && (p.1 - want.1).abs() < 1e-3, "{effect:?} {p:?} {want:?}");
            assert!((a - alpha).abs() < 1e-5, "{effect:?} {a}");
        };
        check(Effect::Blinds, [q.0, q.1, -55.761796875], 0.306690);
        check(Effect::Slices, [q.0, q.1 + 63.34056462890623, 0.0], 0.849189);
        check(Effect::Shatter, [q.0 - 150.27478441693978, q.1 + 40.70819924690272, 150.05281280037119], 1.0);
        check(Effect::Swirl, [q.0 + 329.8045621652203, q.1 + 160.05654498547176, 0.0], 0.725076);
    }

    #[test]
    fn every_effect_is_whole_at_one_end_and_gone_at_the_other() {
        let s = scene();
        let mut rng = Rng::new(7);
        for effect in SHOW.into_iter().chain(HIDE) {
            let cuts = shapes(effect, s.window.w, s.window.h, &mut rng);
            let mut clock = Clock::coming(effect);
            assert!(frame(&clock, &s, &cuts).is_empty(), "{effect:?}");
            clock.p = 0.0;
            let whole = frame(&clock, &s, &cuts);
            let corner = whole[0].dst[0];
            assert_eq!((corner[0] / corner[2], corner[1] / corner[2]), (200.0, 100.0), "{effect:?}");
            // Halfway there is something, all of it finite.
            clock.p = 0.5;
            let half = frame(&clock, &s, &cuts);
            assert!(!half.is_empty() && half.iter().all(|p| p.src.len() == p.dst.len() && p.dst.iter().flatten().all(|v| v.is_finite())), "{effect:?}");
        }
    }

    #[test]
    fn pour_ends_in_the_icon() {
        let s = scene();
        let cuts = shapes(Effect::Pour, 600.0, 400.0, &mut Rng::new(1));
        assert_eq!(cuts.len(), 30);
        let clock = Clock { effect: Effect::Pour, p: 0.999, to: 1.0, into: false };
        for piece in frame(&clock, &s, &cuts) {
            for d in piece.dst {
                let (x, y) = (d[0] / d[2], d[1] / d[2]);
                assert!((935.0..985.0).contains(&x) && (1005.0..1055.0).contains(&y), "{x} {y}");
            }
        }
    }

    #[test]
    fn turning_round_halfway_is_continuous() {
        let s = scene();
        for effect in SHOW.into_iter().chain(HIDE) {
            let cuts = shapes(effect, 600.0, 400.0, &mut Rng::new(3));
            for mut clock in [Clock::coming(effect), Clock::going(effect)] {
                clock.step(effect.secs() * 0.5);
                let before = frame(&clock, &s, &cuts);
                clock.to = 1.0 - clock.to;
                let after = frame(&clock, &s, &cuts);
                assert_eq!(before.len(), after.len());
                for (a, b) in before.iter().zip(&after) {
                    assert_eq!((&a.dst, a.alpha), (&b.dst, b.alpha), "{effect:?} jumps");
                }
                // And then goes back the way it came.
                let was = clock.p;
                clock.step(0.01);
                assert!((clock.p - was).abs() > 0.0 && (clock.p - clock.to).abs() < (was - clock.to).abs());
                clock.step(10.0);
                assert!(clock.done() && clock.p == clock.to);
            }
        }
    }

    #[test]
    fn random_never_repeats_the_last_one() {
        let mut picker = Picker::new(11);
        let mut last = "";
        let mut seen = std::collections::HashSet::new();
        for i in 0..600 {
            let e = picker.pick(Choice::Random, if i % 3 == 2 { &HIDE } else { &SHOW });
            assert_ne!(e.name(), last);
            last = e.name();
            seen.insert(e);
        }
        assert_eq!(seen.len(), 13);
        assert_eq!(picker.pick(Choice::One(Effect::Drop), &SHOW), Effect::Drop);
    }

    #[test]
    fn theme_json_motion() {
        let parse = |v: serde_json::Value| Motion::from_json(&v);
        assert_eq!(parse(serde_json::Value::Null), Motion::default());
        assert_eq!(parse(serde_json::json!("glass")), Motion::default());
        let glass = parse(serde_json::json!({"open": "drop", "close": "shatter", "minimise": "pour", "bounce": 42, "speed": 100}));
        assert_eq!(glass.open, Some(Choice::One(Effect::Drop)));
        assert_eq!(glass.close, Some(Choice::One(Effect::Shatter)));
        assert_eq!(glass.minimise, Some(Choice::One(Effect::Pour)));
        assert_eq!((glass.bounce, glass.speed), (Some(42.0), 1.0));
        // "fold" is its own thing for minimise; unknown names, and names of
        // the wrong list, are today's motion; numbers are kept in range.
        let odd = parse(serde_json::json!({"open": "random", "close": "pour", "minimise": "fold", "bounce": 900, "speed": 1}));
        assert_eq!((odd.open, odd.close, odd.minimise), (Some(Choice::Random), None, Some(Choice::One(Effect::Tuck))));
        assert_eq!((odd.bounce, odd.speed), (Some(100.0), 0.1));
        assert_eq!(parse(serde_json::json!({"open": "Drop", "close": 3, "bounce": "lots"})), Motion::default());
    }

    #[test]
    fn a_thrown_window_stays_in_reach() {
        assert_eq!(throw((100.0, 100.0), (1000.0, 0.0), 600.0, (1920.0, 1080.0)), (260.0, 100.0));
        assert_eq!(throw((100.0, 900.0), (-9000.0, 9000.0), 200.0, (1920.0, 1080.0)), (-140.0, 950.0));
    }

    #[test]
    fn lean_is_bounded_and_settles() {
        let mut lean = Lean::default();
        for _ in 0..120 {
            lean.step(-9000.0, 1.0 / 60.0, 42.0);
        }
        near(lean.k, 7.0);
        let mut frames = 0;
        while lean.step(0.0, 1.0 / 60.0, 42.0) {
            frames += 1;
            assert!(frames < 600);
        }
        assert_eq!(lean.k, 0.0);
    }
}

#[cfg(test)]
mod lean_tests {
    use super::*;

    #[test]
    fn a_leaning_window_skews_about_its_middle_where_the_spring_has_it() {
        let window = Box4 { x: 0.0, y: 0.0, w: 600.0, h: 400.0 };
        let mut s = Scene { window, icon: window, screen_h: 1080.0, bounce: 42.0, lean: 0.0, margin: 0.0 };
        assert_eq!(leaning(&s, window)[0].dst, at_rest(&s)[0].dst);
        s.lean = 7.0;
        let k = 7f64.to_radians().tan();
        let drawn = Box4 { x: 100.0, y: 50.0, w: 1200.0, h: 800.0 };
        let dst = &leaning(&s, drawn)[0].dst;
        // Top left and bottom left: the top goes one way, the bottom the other.
        for (got, want) in [(dst[0], [100.0 - 400.0 * k, 50.0, 1.0]), (dst[3], [100.0 + 400.0 * k, 850.0, 1.0])] {
            assert!(got.iter().zip(want).all(|(a, b)| (a - b).abs() < 1e-9), "{got:?} {want:?}");
        }
    }
}
