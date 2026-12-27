//! Window animations: how a window's frame is drawn while it opens,
//! closes, minimises to the dock and comes back, maximises (its frame
//! glides to the new size), is dragged (it lifts a little) or is brought
//! to the front by a click (a small press).
//!
//! Animations never change where a window really is: input, placement and
//! the clients all see the real geometry. They only change where the frame
//! is drawn (`Look`), by scaling and moving its render elements.
//!
//! A closing window is gone before its animation ends, so what it last
//! showed is kept as textures (`Snapshot`). A minimising one is still
//! there, just out of the space, so it's drawn live (`Ghost::Live`).
//!
//! theme.json's `animations` scales their speed: 1 normal, 2 twice as
//! fast, 0 off.

use std::{
    f64::consts::PI,
    time::{Duration, Instant},
};

use smithay::{
    backend::renderer::{
        element::{Id, memory::MemoryRenderBuffer},
        gles::GlesTexture,
        utils::RendererSurfaceStateUserData,
    },
    desktop::Window,
    reexports::wayland_server::{backend::ObjectId, protocol::wl_surface::WlSurface},
    utils::{Logical, Point, Rectangle, Size, Transform},
    wayland::compositor::{TraversalAction, with_surface_tree_downward},
};

pub type RectF = Rectangle<f64, Logical>;

pub const OPEN_MS: u64 = 240;
pub const CLOSE_MS: u64 = 160;
pub const MINIMIZE_MS: u64 = 340;
pub const RESTORE_MS: u64 = 300;
pub const MORPH_MS: u64 = 260;
pub const POP_MS: u64 = 170;
pub const LAYER_MS: u64 = 240;
pub const SLIDE_MS: u64 = 280;
/// A window opens from this size, and closes to it.
pub const WINDOW_SCALE: f64 = 0.97;

// --- Easing --------------------------------------------------------------------------

pub fn ease_out_cubic(t: f64) -> f64 {
    1.0 - (1.0 - t).powi(3)
}

pub fn ease_in_out_cubic(t: f64) -> f64 {
    if t < 0.5 { 4.0 * t * t * t } else { 1.0 - (-2.0 * t + 2.0).powi(3) / 2.0 }
}

/// A critically damped spring from 0 to 1, scaled to arrive at t = 1: quick
/// off the mark, a long soft landing, never past the end.
pub fn settle(t: f64) -> f64 {
    const K: f64 = 7.0;
    let at = |t: f64| 1.0 - (1.0 + K * t) * (-K * t).exp();
    at(t) / at(1.0)
}

pub fn ease_out_quint(t: f64) -> f64 {
    1.0 - (1.0 - t).powi(5)
}

fn lerp(a: f64, b: f64, t: f64) -> f64 {
    a + (b - a) * t
}

pub fn lerp_rect(a: RectF, b: RectF, t: f64) -> RectF {
    Rectangle::new(
        (lerp(a.loc.x, b.loc.x, t), lerp(a.loc.y, b.loc.y, t)).into(),
        (lerp(a.size.w, b.size.w, t), lerp(a.size.h, b.size.h, t)).into(),
    )
}

/// `r` grown or shrunk by `s` about its centre.
pub fn scale_about_centre(r: RectF, s: f64) -> RectF {
    let c = (r.loc.x + r.size.w / 2.0, r.loc.y + r.size.h / 2.0);
    let (w, h) = (r.size.w * s, r.size.h * s);
    Rectangle::new((c.0 - w / 2.0, c.1 - h / 2.0).into(), (w, h).into())
}

/// A small rect at `p`, `r`'s shape: where a minimised window shrinks to.
pub fn shrunk_at(r: RectF, p: Point<f64, Logical>) -> RectF {
    let (w, h) = (r.size.w * 0.08, r.size.h * 0.08);
    Rectangle::new((p.x - w / 2.0, p.y - h / 2.0).into(), (w, h).into())
}

// --- One window's animation ---------------------------------------------------------

#[derive(Clone, Copy, Debug)]
pub enum Kind {
    /// A new window: grows from a little smaller and fades in.
    Open,
    /// Back from the dock, or in from another workspace: from wherever it
    /// was last drawn.
    Restore { from: Look },
    /// Maximise, restore, fullscreen: the frame glides from one rect to
    /// the other, the content stretched until the app catches up.
    Morph { from: RectF, to: RectF },
    /// A click brought it to the front.
    Pop,
}

#[derive(Clone, Copy, Debug)]
pub struct Anim {
    pub kind: Kind,
    start: Instant,
    dur: Duration,
}

impl Anim {
    /// None when animations are off (`speed` 0).
    pub fn new(kind: Kind, ms: u64, speed: f64) -> Option<Self> {
        if speed <= 0.0 {
            return None;
        }
        Some(Anim { kind, start: Instant::now(), dur: Duration::from_secs_f64(ms as f64 / 1000.0 / speed) })
    }

    pub fn t(&self, now: Instant) -> f64 {
        (now.saturating_duration_since(self.start).as_secs_f64() / self.dur.as_secs_f64()).clamp(0.0, 1.0)
    }

    pub fn done(&self, now: Instant) -> bool {
        self.t(now) >= 1.0
    }
}

/// Where a frame is drawn, and how opaque.
#[derive(Clone, Copy, Debug)]
pub struct Look {
    pub rect: RectF,
    pub alpha: f32,
}

/// A window's look this frame, from its real frame, its animation and
/// how lifted it is (0: resting, 1: being dragged).
pub fn window_look(frame: Rectangle<i32, Logical>, anim: Option<&Anim>, lift: f64, now: Instant) -> Look {
    let f = frame.to_f64();
    let mut look = Look { rect: f, alpha: 1.0 };
    if let Some(a) = anim {
        let t = a.t(now);
        match a.kind {
            Kind::Open => {
                look.rect = scale_about_centre(f, lerp(WINDOW_SCALE, 1.0, settle(t)));
                look.alpha = ease_out_cubic((t * 1.7).min(1.0)) as f32;
            }
            Kind::Restore { from } => {
                look.rect = lerp_rect(from.rect, f, settle(t));
                look.alpha = lerp(from.alpha as f64, 1.0, (t * 2.0).min(1.0)) as f32;
            }
            Kind::Morph { from, to } => {
                look.rect = lerp_rect(from, to, ease_out_quint(t));
            }
            Kind::Pop => {
                look.rect = scale_about_centre(f, 1.0 - 0.014 * (PI * t).sin());
            }
        }
    }
    if lift > 0.001 {
        look.rect = scale_about_centre(look.rect, 1.0 - 0.018 * lift);
        look.alpha *= (1.0 - 0.12 * lift) as f32;
    }
    look
}

/// Eases `lift` toward 1 while dragged, 0 otherwise; `dt` since the last
/// frame.
pub fn step_lift(lift: f64, target: f64, dt: f64, speed: f64) -> f64 {
    if speed <= 0.0 {
        return target;
    }
    let k = 1.0 - (-dt * speed / 0.07).exp();
    let next = lift + (target - lift) * k;
    if (next - target).abs() < 0.002 { target } else { next }
}

// --- Windows on their way out ------------------------------------------------------

/// One surface of a closed window, as it last looked.
pub struct Snap {
    pub tex: GlesTexture,
    pub id: Id,
    /// From the window's content origin.
    pub offset: Point<i32, Logical>,
    pub size: Size<i32, Logical>,
    pub src: Rectangle<f64, Logical>,
    pub scale: i32,
    pub transform: Transform,
}

/// What a closed window's surface tree last showed, while its textures are
/// still there (call before the surfaces are destroyed). Empty if it had
/// nothing on screen.
pub fn snapshot(surface: &WlSurface, ctx: &smithay::backend::renderer::ContextId<GlesTexture>) -> Vec<Snap> {
    let mut snaps = Vec::new();
    with_surface_tree_downward(
        surface,
        Point::<i32, Logical>::from((0, 0)),
        |_, states, loc| {
            let Some(data) = states.data_map.get::<RendererSurfaceStateUserData>() else {
                return TraversalAction::SkipChildren;
            };
            match data.lock().unwrap().view() {
                Some(view) => TraversalAction::DoChildren(*loc + view.offset),
                None => TraversalAction::SkipChildren,
            }
        },
        |_, states, loc| {
            let Some(data) = states.data_map.get::<RendererSurfaceStateUserData>() else { return };
            let data = data.lock().unwrap();
            let (Some(view), Some(tex)) = (data.view(), data.texture::<GlesTexture>(ctx.clone())) else { return };
            snaps.push(Snap {
                tex: tex.clone(),
                id: Id::new(),
                offset: *loc + view.offset,
                size: view.dst,
                src: view.src,
                scale: data.buffer_scale(),
                transform: data.buffer_transform(),
            });
        },
        |_, _, _| true,
    );
    snaps
}

pub enum Body {
    /// Still alive, out of the space (minimising).
    Live(Window),
    /// Gone; what it last showed (closing).
    Snapshot(Vec<Snap>),
}

/// What it takes to draw a window as it is (or last was), wherever that is.
pub struct Subject {
    pub body: Body,
    /// The whole frame, title bar included, when it started.
    pub frame: Rectangle<i32, Logical>,
    /// The content's rect then (for its rounded corners).
    pub content: Rectangle<i32, Logical>,
    /// Where the surface's origin was (the content less its own shadow
    /// margins).
    pub origin: Point<i32, Logical>,
    pub bar: Option<MemoryRenderBuffer>,
    pub key: ObjectId,
    pub radius: f32,
    /// The glass behind it, if any.
    pub glass: Option<crate::material::Thickness>,
    /// A Forge app that draws no frame: all its corners are rounded.
    pub own: bool,
    pub focused: bool,
}

/// A window on its way out: closing, or minimising to the dock.
pub struct Ghost {
    pub sub: Subject,
    /// How it was drawn when it left: an interrupted animation goes on
    /// from there.
    pub from: Look,
    pub to: RectF,
    pub anim: Anim,
    pub minimizing: bool,
}

impl Ghost {
    pub fn look(&self, now: Instant) -> Look {
        let t = self.anim.t(now);
        let (e, gone) = if self.minimizing {
            (ease_in_out_cubic(t), ease_in_out_cubic((t * 1.15).min(1.0)))
        } else {
            (settle(t), ease_out_cubic(t))
        };
        Look { rect: lerp_rect(self.from.rect, self.to, e), alpha: self.from.alpha * (1.0 - gone) as f32 }
    }

    pub fn window(&self) -> Option<&Window> {
        match &self.sub.body {
            Body::Live(w) => Some(w),
            Body::Snapshot(_) => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame() -> Rectangle<i32, Logical> {
        Rectangle::new((100, 100).into(), (1000, 600).into())
    }

    #[test]
    fn settles_without_overshoot() {
        let mut last = 0.0;
        for i in 0..=100 {
            let x = settle(i as f64 / 100.0);
            assert!(x >= last && x <= 1.0, "{x}");
            last = x;
        }
        assert_eq!(settle(0.0), 0.0);
        assert!((last - 1.0).abs() < 1e-12);
    }

    #[test]
    fn opens_from_a_little_smaller() {
        let a = Anim::new(Kind::Open, OPEN_MS, 1.0).unwrap();
        let look = window_look(frame(), Some(&a), 0.0, a.start);
        assert!((look.rect.size.w - 1000.0 * WINDOW_SCALE).abs() < 1e-6);
        assert_eq!(look.alpha, 0.0);
    }

    #[test]
    fn comes_back_from_where_it_was() {
        let from = Look { rect: Rectangle::new((5.0, 6.0).into(), (100.0, 60.0).into()), alpha: 0.4 };
        let a = Anim::new(Kind::Restore { from }, RESTORE_MS, 1.0).unwrap();
        let start = window_look(frame(), Some(&a), 0.0, a.start);
        assert_eq!((start.rect, start.alpha), (from.rect, from.alpha));
        let end = window_look(frame(), Some(&a), 0.0, a.start + Duration::from_secs(1));
        assert_eq!((end.rect, end.alpha), (frame().to_f64(), 1.0));
    }

    #[test]
    fn off_means_instant_and_slower_means_longer() {
        assert!(Anim::new(Kind::Open, OPEN_MS, 0.0).is_none());
        let slow = Anim::new(Kind::Open, 100, 0.5).unwrap();
        assert!(!slow.done(slow.start + Duration::from_millis(150)));
    }
}
