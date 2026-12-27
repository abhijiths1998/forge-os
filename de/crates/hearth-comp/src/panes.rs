//! The panes of what's open on hearth-shell's overlay (launcher, quick
//! settings, toasts…). The shell lays each panel out at its final size and
//! says where it is (forge_ipc::Request::Panes); here glass and content are
//! animated together: a panel grows from its origin and fades, its size
//! springs when the content grows, and the content is clipped to the pane.
//! No GL here, so it can be tested.

use std::time::Instant;

use forge_ipc::{GlassPane, GlassThickness};
use smithay::{
    reexports::wayland_server::backend::ObjectId,
    utils::{Logical, Rectangle, Size},
};

use crate::{anim::RectF, material::Thickness};

/// Nothing sane shows more than this at once.
pub const MAX_PANES: usize = 32;
/// Spring stiffness (critically damped): about 240 ms in, 160 ms out.
const OMEGA_IN: f64 = 24.0;
const OMEGA_OUT: f64 = 36.0;
const OMEGA_SIZE: f64 = 28.0;
/// The tint a bright backdrop needs eases in over about this.
pub const OMEGA_TINT: f64 = 18.0;
/// A new pane waits this long at most for the content's first frame.
pub const WAIT_MS: u128 = 80;
/// A panel is this small when it starts to grow (scale).
pub const FROM_SCALE: f64 = 0.96;

/// One step of a critically damped spring from `(x, v)` toward `target`.
/// Exact, so any frame time is stable and it never overshoots from rest.
pub fn spring(x: f64, v: f64, target: f64, omega: f64, dt: f64) -> (f64, f64) {
    let d = x - target;
    let k = v + omega * d;
    let e = (-omega * dt).exp();
    (target + (d + k * dt) * e, (v - omega * k * dt) * e)
}

#[derive(Clone, Copy, Debug, Default)]
pub struct Spring {
    pub x: f64,
    v: f64,
}

impl Spring {
    pub fn at(x: f64) -> Self {
        Spring { x, v: 0.0 }
    }

    /// True while still on its way; snaps once within `near`.
    pub fn step(&mut self, target: f64, omega: f64, dt: f64, near: f64) -> bool {
        if (self.x - target).abs() < near && self.v.abs() < near * omega {
            *self = Spring::at(target);
            return false;
        }
        (self.x, self.v) = spring(self.x, self.v, target, omega, dt);
        true
    }
}

pub struct Pane {
    pub spec: GlassPane,
    /// Current x, y, width, height (surface-local logical px).
    rect: [Spring; 4],
    /// 0 gone, 1 fully there.
    appear: Spring,
    /// Since when it has waited for its content's first frame.
    waiting: Option<Instant>,
    /// Extra tint the contrast guard asks for (a floor for the pane's alpha).
    tint: Spring,
    pub tint_target: f64,
}

/// What to draw for one pane this frame.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct View {
    pub id: u32,
    /// The content's layout place: where the shell painted it.
    pub rest: RectF,
    /// Where it is now, before the grow scale (a spring toward `rest`).
    pub now: RectF,
    /// Where glass and content are drawn: `now`, scaled about the origin.
    pub drawn: RectF,
    /// The part of the screen the pane will cover while it gets there.
    pub reach: RectF,
    pub radius: f64,
    pub thickness: Thickness,
    pub alpha: f32,
    pub content: bool,
    pub tint_floor: f32,
}

/// A rectangle the shell sent, made safe for a surface of `size`: at least
/// 1x1, no bigger than the surface, and touching it.
pub fn clamp(rect: forge_ipc::Rect, size: Size<i32, Logical>) -> Rectangle<i32, Logical> {
    let (sw, sh) = (size.w.max(1), size.h.max(1));
    let w = rect.w.clamp(1, sw);
    let h = rect.h.clamp(1, sh);
    Rectangle::new((rect.x.clamp(1 - w, sw - 1), rect.y.clamp(1 - h, sh - 1)).into(), (w, h).into())
}

/// The list as it is kept: bounded, one pane an id, sane numbers.
pub fn sanitize(panes: Vec<GlassPane>) -> Vec<GlassPane> {
    let mut out: Vec<GlassPane> = Vec::new();
    for mut p in panes {
        if out.len() >= MAX_PANES || out.iter().any(|o| o.id == p.id) {
            continue;
        }
        let part = |v: f64| if v.is_finite() { v.clamp(0.0, 1.0) } else { 0.5 };
        p.origin_x = part(p.origin_x);
        p.origin_y = part(p.origin_y);
        let r = &mut p.rect;
        // Far enough for any screen, small enough that no sum overflows.
        r.x = r.x.clamp(-100_000, 100_000);
        r.y = r.y.clamp(-100_000, 100_000);
        r.w = r.w.clamp(1, 100_000);
        r.h = r.h.clamp(1, 100_000);
        p.radius = p.radius.min(1000);
        out.push(p);
    }
    out
}

fn thickness(t: GlassThickness) -> Thickness {
    match t {
        GlassThickness::Thin => Thickness::Thin,
        GlassThickness::Regular => Thickness::Regular,
        GlassThickness::Thick => Thickness::Thick,
    }
}

pub struct Panes<K = ObjectId> {
    /// The overlay surface the list belongs to.
    surface: Option<K>,
    seq: u64,
    list: Vec<Pane>,
    stepped: Option<Instant>,
}

impl<K> Default for Panes<K> {
    fn default() -> Self {
        Panes { surface: None, seq: 0, list: Vec::new(), stepped: None }
    }
}

impl<K: Clone + PartialEq> Panes<K> {
    /// A new list from the shell. False if it was stale.
    pub fn apply(&mut self, surface: K, seq: u64, panes: Vec<GlassPane>, now: Instant) -> bool {
        if self.surface.as_ref() != Some(&surface) {
            *self = Panes { surface: Some(surface), ..Panes::default() };
        } else if seq <= self.seq {
            return false;
        }
        self.seq = seq;
        let mut old = std::mem::take(&mut self.list);
        for spec in sanitize(panes) {
            let pane = match old.iter().position(|p| p.spec.id == spec.id) {
                Some(i) => {
                    let mut p = old.swap_remove(i);
                    p.spec = spec;
                    p
                }
                None => {
                    let r = spec.rect;
                    Pane {
                        spec,
                        rect: [r.x, r.y, r.w, r.h].map(|v| Spring::at(v as f64)),
                        appear: Spring::at(0.0),
                        waiting: Some(now),
                        tint: Spring::at(0.0),
                        tint_target: 0.0,
                    }
                }
            };
            self.list.push(pane);
        }
        true
    }

    /// Whether the shell has said anything about this surface: from then on
    /// only what's in a pane is drawn.
    pub fn declared(&self, surface: &K) -> bool {
        self.surface.as_ref() == Some(surface)
    }

    #[cfg(test)]
    pub fn len(&self) -> usize {
        self.list.len()
    }

    pub fn has_open(&self) -> bool {
        self.list.iter().any(|p| p.spec.open)
    }

    /// The overlay committed a frame: the content of new panes is there.
    pub fn committed(&mut self) {
        for p in &mut self.list {
            p.waiting = None;
        }
    }

    /// The contrast guard's answer for a pane.
    pub fn set_tint(&mut self, id: u32, target: f64) {
        if let Some(p) = self.list.iter_mut().find(|p| p.spec.id == id) {
            // Before it shows there is nothing to ease.
            if p.appear.x < 0.3 {
                p.tint = Spring::at(target);
            }
            p.tint_target = target;
        }
    }

    pub fn tint_target(&self, id: u32) -> f64 {
        self.list.iter().find(|p| p.spec.id == id).map_or(0.0, |p| p.tint_target)
    }

    /// Moves every pane on to `now`. True while anything is still moving.
    pub fn step(&mut self, now: Instant, speed: f64) -> bool {
        // After a rest the first step is one frame, not the whole pause.
        let dt = self.stepped.map_or(0.0, |t| now.saturating_duration_since(t).as_secs_f64()).min(1.0 / 30.0);
        self.stepped = Some(now);
        let mut moving = false;
        for p in &mut self.list {
            let target = if p.spec.open { 1.0 } else { 0.0 };
            let r = p.spec.rect;
            let rect = [r.x, r.y, r.w, r.h].map(f64::from);
            if speed <= 0.0 {
                p.appear = Spring::at(target);
                p.rect = rect.map(Spring::at);
                p.tint = Spring::at(p.tint_target);
                p.waiting = None;
                continue;
            }
            if p.waiting.is_some_and(|since| now.saturating_duration_since(since).as_millis() >= WAIT_MS) {
                p.waiting = None;
            }
            let dt = dt * speed;
            if p.waiting.is_some() {
                moving = true;
            } else {
                let omega = if p.spec.open { OMEGA_IN } else { OMEGA_OUT };
                moving |= p.appear.step(target, omega, dt, 0.004);
                p.appear.x = p.appear.x.clamp(0.0, 1.0);
            }
            for (s, t) in p.rect.iter_mut().zip(rect) {
                moving |= s.step(t, OMEGA_SIZE, dt, 0.4);
            }
            moving |= p.tint.step(p.tint_target, OMEGA_TINT, dt, 0.004);
        }
        // The next step after a rest starts from nothing.
        if !moving {
            self.stepped = None;
        }
        moving
    }

    /// Back to front, as the shell listed them, for a surface of `size`.
    pub fn views(&self, size: Size<i32, Logical>) -> Vec<View> {
        self.list
            .iter()
            .map(|p| {
                let rest = clamp(p.spec.rect, size).to_f64();
                let [x, y, w, h] = p.rect.map(|s| s.x);
                let now = RectF::new((x, y).into(), (w.max(1.0), h.max(1.0)).into());
                let a = p.appear.x;
                let s = FROM_SCALE + (1.0 - FROM_SCALE) * a;
                let (px, py) = (now.loc.x + now.size.w * p.spec.origin_x, now.loc.y + now.size.h * p.spec.origin_y);
                let drawn = RectF::new((px + (now.loc.x - px) * s, py + (now.loc.y - py) * s).into(), (now.size.w * s, now.size.h * s).into());
                View {
                    id: p.spec.id,
                    rest,
                    now,
                    drawn,
                    reach: rest.merge(now),
                    radius: (p.spec.radius as f64).min(now.size.w.min(now.size.h) / 2.0),
                    thickness: thickness(p.spec.thickness),
                    alpha: a as f32,
                    content: p.spec.content,
                    tint_floor: p.tint.x as f32,
                }
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    fn spec(id: u32, x: i32, y: i32, w: i32, h: i32) -> GlassPane {
        GlassPane {
            id,
            rect: forge_ipc::Rect { x, y, w, h },
            radius: 28,
            thickness: GlassThickness::Thick,
            origin_x: 0.5,
            origin_y: 0.0,
            open: true,
            content: true,
        }
    }

    fn surface() -> u8 {
        1
    }

    fn size() -> Size<i32, Logical> {
        (1920, 1080).into()
    }

    fn run(p: &mut Panes<u8>, from: Instant, ms: u64) -> (Instant, bool) {
        let mut now = from;
        let mut moving = false;
        for _ in 0..ms / 16 {
            now += Duration::from_millis(16);
            moving = p.step(now, 1.0);
        }
        (now, moving)
    }

    #[test]
    fn messages_parse() {
        let req = forge_ipc::Request::Panes { seq: 7, panes: vec![spec(1, 620, 250, 680, 340)] };
        let msg = forge_ipc::ClientMsg::Request { id: 1, req: req.clone() };
        let frame = forge_ipc::encode(&msg).unwrap();
        let mut dec = forge_ipc::FrameDecoder::default();
        dec.push(&frame);
        match dec.next::<forge_ipc::ClientMsg>().unwrap().unwrap() {
            forge_ipc::ClientMsg::Request { req: got, .. } => assert_eq!(got, req),
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn absurd_rects_are_clamped() {
        let s = size();
        let r = |x, y, w, h| clamp(forge_ipc::Rect { x, y, w, h }, s);
        assert_eq!(r(620, 250, 680, 340), Rectangle::new((620, 250).into(), (680, 340).into()));
        // Off screen: kept touching it.
        assert_eq!(r(5000, -5000, 100, 100), Rectangle::new((1919, -99).into(), (100, 100).into()));
        // Negative, zero and enormous sizes.
        assert_eq!(r(0, 0, -4, 0).size, (1, 1).into());
        assert_eq!(r(0, 0, i32::MAX, i32::MAX).size, s);
        let mut bad = spec(1, i32::MIN, i32::MAX, i32::MIN, i32::MAX);
        bad.origin_x = f64::NAN;
        bad.origin_y = 9.0;
        bad.radius = u32::MAX;
        let got = sanitize(vec![bad])[0];
        assert_eq!((got.origin_x, got.origin_y, got.radius), (0.5, 1.0, 1000));
        clamp(got.rect, s);
        // One pane an id, and no more than the cap.
        assert_eq!(sanitize(vec![spec(1, 0, 0, 1, 1), spec(1, 0, 0, 1, 1)]).len(), 1);
        assert_eq!(sanitize((0..100).map(|i| spec(i, 0, 0, 1, 1)).collect()).len(), MAX_PANES);
    }

    #[test]
    fn stale_lists_are_ignored_and_order_is_kept() {
        let t = Instant::now();
        let mut p = Panes::<u8>::default();
        assert!(!p.declared(&surface()));
        assert!(p.apply(surface(), 5, vec![spec(1, 0, 0, 10, 10), spec(2, 0, 0, 10, 10)], t));
        assert!(p.declared(&surface()));
        assert!(!p.apply(surface(), 4, vec![], t));
        assert!(!p.apply(surface(), 5, vec![], t));
        assert_eq!(p.len(), 2);
        assert!(p.apply(surface(), 6, vec![spec(2, 0, 0, 10, 10)], t));
        assert_eq!(p.views(size())[0].id, 2);
        assert!(p.apply(surface(), 7, vec![], t));
        assert_eq!(p.len(), 0);
        assert!(p.declared(&surface()));
        // A new shell (a new surface) starts over.
        assert!(!p.declared(&2));
        assert!(p.apply(2, 1, vec![spec(9, 0, 0, 10, 10)], t));
        assert_eq!(p.len(), 1);
    }

    #[test]
    fn waits_for_the_content_then_grows_from_the_origin() {
        let t = Instant::now();
        let mut p = Panes::<u8>::default();
        p.apply(surface(), 1, vec![spec(1, 600, 250, 680, 340)], t);
        // Message first, no commit yet: nothing shows.
        assert!(p.step(t + Duration::from_millis(16), 1.0));
        assert_eq!(p.views(size())[0].alpha, 0.0);
        // Commit (or the wait running out) starts it.
        p.committed();
        let (now, _) = run(&mut p, t + Duration::from_millis(16), 48);
        let v = p.views(size())[0];
        assert!(v.alpha > 0.1 && v.alpha < 1.0, "{}", v.alpha);
        assert_eq!(v.drawn.loc.y, 250.0, "grows from its top edge");
        assert!(v.drawn.size.w < 680.0 && v.drawn.size.w >= 680.0 * FROM_SCALE);
        let (_, moving) = run(&mut p, now, 600);
        assert!(!moving);
        assert_eq!(p.views(size())[0].drawn, v.rest);

        // No commit ever: it shows all the same.
        let mut q = Panes::<u8>::default();
        q.apply(surface(), 1, vec![spec(1, 0, 0, 100, 100)], t);
        let (_, _) = run(&mut q, t, 400);
        assert!(q.views(size())[0].alpha > 0.9);
    }

    #[test]
    fn close_and_reopen_reverse_from_where_they_are() {
        let t = Instant::now();
        let mut p = Panes::<u8>::default();
        let mut s = spec(1, 100, 100, 400, 300);
        p.apply(surface(), 1, vec![s], t);
        p.committed();
        let (now, _) = run(&mut p, t, 96);
        let before = p.views(size())[0].alpha;
        s.open = false;
        p.apply(surface(), 2, vec![s], now);
        let next = now + Duration::from_millis(16);
        p.step(next, 1.0);
        let turning = p.views(size())[0].alpha;
        assert!((turning - before).abs() < 0.3, "no jump: {before} -> {turning}");
        s.open = true;
        p.apply(surface(), 3, vec![s], next);
        p.step(next + Duration::from_millis(16), 1.0);
        assert!((p.views(size())[0].alpha - turning).abs() < 0.3);
        // Never past its ends.
        let (_, moving) = run(&mut p, next, 800);
        assert!(!moving);
        assert_eq!(p.views(size())[0].alpha, 1.0);
    }

    #[test]
    fn a_grown_panel_springs_to_its_new_size_without_overshoot() {
        let t = Instant::now();
        let mut p = Panes::<u8>::default();
        p.apply(surface(), 1, vec![spec(1, 620, 250, 680, 90)], t);
        p.committed();
        let (mut now, _) = run(&mut p, t, 800);
        p.apply(surface(), 2, vec![spec(1, 620, 250, 680, 340)], now);
        let mut last = 90.0;
        for _ in 0..40 {
            now += Duration::from_millis(16);
            p.step(now, 1.0);
            let h = p.views(size())[0].now.size.h;
            assert!(h >= last && h <= 340.0, "{h}");
            last = h;
        }
        assert_eq!(last, 340.0);
        // The blur covers the whole way there.
        assert_eq!(p.views(size())[0].reach.size.h, 340.0);
    }

    #[test]
    fn animations_off_is_instant() {
        let mut p = Panes::<u8>::default();
        p.apply(surface(), 1, vec![spec(1, 0, 0, 100, 100)], Instant::now());
        p.set_tint(1, 0.7);
        assert!(!p.step(Instant::now(), 0.0));
        let v = p.views(size())[0];
        assert_eq!((v.alpha, v.tint_floor, v.drawn), (1.0, 0.7, v.rest));
    }
}
