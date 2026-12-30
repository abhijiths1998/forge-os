//! What one screen's shader is drawn into, and when. The frame is drawn at up
//! to twice the screen's size and scaled down. A shader may also keep its
//! slow-moving parts in a "layer" texture (`layer=N` on its `// forge:` line):
//! the layer is painted a strip per frame over N frames and the last two
//! finished ones are cross-faded, so each frame costs about the same.
//!
//! In cycle c, A is the layer started in cycle c-2 and B the one started in
//! c-1; `uLayerMix` is (k+1)/N on the cycle's frame k. The last frame shows B
//! alone, and the next frame is one step from it towards the newer layer: the
//! motion is even, about 2N frames behind the clock. Every uniform of a layer
//! is as it was on the first frame of its cycle.

use std::time::{Duration, SystemTime};

use crate::gfx::{Gfx, Inputs, Shader, Target};
use crate::sky;

/// Longer than this between two frames (a pause, sleep): the layers are old.
const STALE: Duration = Duration::from_secs(5);

/// What a shader asks for on its `// forge:` line.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct Hints {
    pub fps: Option<u32>,
    pub scale: Option<f32>,
    /// The most the frame's width may be, in pixels.
    pub max: Option<u32>,
    /// Frames over which the layer is painted.
    pub layer: Option<u32>,
    /// The layer's height as a part of the frame's.
    pub height: Option<f32>,
}

/// Reads the `// forge:` line, if there is one among the first ten.
pub fn hints(source: &str) -> Hints {
    let mut h = Hints::default();
    let number = |v: &str| v.parse::<f32>().ok().filter(|n| n.is_finite());
    for line in source.lines().take(10) {
        let Some(rest) = line.trim().strip_prefix("// forge:") else { continue };
        for (k, v) in rest.split_whitespace().filter_map(|kv| kv.split_once('=')) {
            match k {
                "fps" => h.fps = v.parse().ok(),
                "scale" => h.scale = number(v),
                "max" => h.max = v.parse().ok().filter(|m| *m > 0),
                "layer" => h.layer = v.parse().ok().map(|n: u32| n.clamp(1, 120)),
                "height" => h.height = number(v).map(|n| n.clamp(0.01, 1.0)),
                _ => {}
            }
        }
    }
    h
}

pub fn clamp_scale(scale: f32) -> f32 {
    if scale.is_finite() { scale.clamp(0.1, 2.0) } else { 1.0 }
}

/// The frame's size: `screen` times `scale`, shrunk (both sides alike) until
/// it is no wider than `max` and no side is over the GPU's `limit`.
pub fn frame_size(screen: (i32, i32), scale: f32, max: Option<u32>, limit: i32) -> (i32, i32) {
    let (w, h) = (screen.0.max(1) as f32, screen.1.max(1) as f32);
    let widest = max.map_or(limit as f32, |m| (m as f32).min(limit as f32));
    let scale = clamp_scale(scale).min(widest / w).min(limit as f32 / h);
    ((w * scale + 0.001).max(1.0) as i32, (h * scale + 0.001).max(1.0) as i32)
}

pub fn layer_size(frame: (i32, i32), height: f32) -> (i32, i32) {
    (frame.0, ((height * frame.1 as f32).round() as i32).clamp(1, frame.1.max(1)))
}

/// Strip `k` of `n` over `height` rows: its first row and how many.
pub fn strip(k: u32, n: u32, height: i32) -> (i32, i32) {
    let row = |k: u32| (k as i64 * height as i64 / n as i64) as i32;
    (row(k), row(k + 1) - row(k))
}

/// Has the sky moved more than a slow cycle could (another timezone, or the
/// clock set)? About a degree of hour angle or of elevation.
pub fn jumped(last: &sky::Uniforms, now: &sky::Uniforms) -> bool {
    (now.sun[0] - last.sun[0]).abs() > 1.0 / 180.0 || (now.sun[1] - last.sun[1]).abs() > 1.0
}

/// Which of the three layer textures does what on each frame.
#[derive(Debug, Clone, Copy)]
pub struct Schedule {
    n: u32,
    k: u32,
    a: usize,
    b: usize,
    painting: usize,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Step {
    /// The strip to paint (0 starts a cycle), and into which texture.
    pub k: u32,
    pub paint: usize,
    /// What the frame shows: textures A and B, and how far from A to B.
    pub a: usize,
    pub b: usize,
    pub mix: f32,
}

impl Schedule {
    pub fn new(n: u32) -> Schedule {
        Schedule { n: n.max(1), k: 0, a: 0, b: 1, painting: 2 }
    }

    pub fn step(&mut self) -> Step {
        let s = Step { k: self.k, paint: self.painting, a: self.a, b: self.b, mix: (self.k + 1) as f32 / self.n as f32 };
        self.k += 1;
        if self.k == self.n {
            self.k = 0;
            (self.a, self.b, self.painting) = (self.b, self.painting, self.a);
        }
        s
    }
}

struct Layer {
    textures: [Target; 3],
    plan: Schedule,
    /// The uniforms of the cycle being painted, and when a frame was last
    /// drawn. None: nothing painted yet.
    painted: Option<(Inputs, SystemTime)>,
}

/// One screen's textures. `free` them before dropping.
pub struct Canvas {
    pub frame: Target,
    layer: Option<Layer>,
    /// What the last frame showed: A, B and the mix.
    view: (usize, usize, f32),
}

impl Canvas {
    pub fn new(g: &Gfx, shader: &Shader, size: (i32, i32)) -> Result<Canvas, String> {
        let frame = g.target(size.0, size.1)?;
        let layer = match &shader.layer {
            Some(l) => {
                let (w, h) = layer_size(size, l.height);
                Some(Layer { textures: [g.target(w, h)?, g.target(w, h)?, g.target(w, h)?], plan: Schedule::new(l.frames), painted: None })
            }
            None => None,
        };
        Ok(Canvas { frame, layer, view: (0, 1, 1.0) })
    }

    /// The layer's size, if there is one.
    pub fn layer_size(&self) -> Option<(i32, i32)> {
        self.layer.as_ref().map(|l| (l.textures[0].w, l.textures[0].h))
    }

    /// Draws the next frame into `frame`, painting its share of the layer.
    pub fn render(&mut self, g: &Gfx, shader: &Shader, now: &Inputs) {
        if let (Some(l), Some(slow)) = (&mut self.layer, &shader.layer) {
            let fresh = l.painted.is_some_and(|(then, at)| at.elapsed().is_ok_and(|gap| gap <= STALE) && !jumped(&then.sky, &now.sky));
            if !fresh {
                // All at once, A and B alike: nothing old or black is shown.
                l.plan = Schedule::new(slow.frames);
                for t in &l.textures[..2] {
                    g.draw(&slow.program, t, now, None, None);
                }
            }
            let step = l.plan.step();
            let frozen = match l.painted {
                Some((then, _)) if fresh && step.k != 0 => then,
                _ => *now,
            };
            let target = &l.textures[step.paint];
            let (y, rows) = strip(step.k, slow.frames, target.h);
            if rows > 0 {
                g.draw(&slow.program, target, &frozen, None, Some((y, rows)));
            }
            l.painted = Some((frozen, SystemTime::now()));
            self.view = (step.a, step.b, step.mix);
        }
        self.redraw(g, shader, now);
    }

    /// Draws the frame again with the layers as the last `render` showed them.
    pub fn redraw(&self, g: &Gfx, shader: &Shader, now: &Inputs) {
        let (a, b, mix) = self.view;
        let layers = self.layer.as_ref().map(|l| (&l.textures[a], &l.textures[b], mix));
        g.draw(&shader.frame, &self.frame, now, layers, None);
    }

    pub fn free(self, g: &Gfx) {
        g.free(self.frame);
        for t in self.layer.into_iter().flat_map(|l| l.textures) {
            g.free(t);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hint_lines() {
        let h = hints("// Valley.\n// forge: fps=15 scale=2.0 max=3840 layer=5 height=0.62\nvoid main() {}");
        assert_eq!(h, Hints { fps: Some(15), scale: Some(2.0), max: Some(3840), layer: Some(5), height: Some(0.62) });
        assert_eq!(hints("  // forge: scale=0.75 other=1"), Hints { scale: Some(0.75), ..Hints::default() });
        assert_eq!(hints("// forge: fps=x scale=NaN max=0 layer=-1 height=inf"), Hints::default());
        assert_eq!(hints("// forge: layer=0 height=3"), Hints { layer: Some(1), height: Some(1.0), ..Hints::default() });
        assert_eq!(hints(&format!("{}// forge: fps=5", "\n".repeat(10))), Hints::default());
    }

    #[test]
    fn sizes() {
        let limit = 16384;
        assert_eq!(frame_size((1920, 1080), 2.0, Some(3840), limit), (3840, 2160));
        assert_eq!(frame_size((2560, 1440), 2.0, Some(3840), limit), (3840, 2160));
        assert_eq!(frame_size((5120, 2880), 2.0, Some(3840), limit), (3840, 2160));
        assert_eq!(frame_size((1920, 1080), 0.5, None, limit), (960, 540));
        assert_eq!(frame_size((1920, 1080), 9.0, None, limit), (3840, 2160));
        assert_eq!(frame_size((1080, 1920), 2.0, None, 3840), (2160, 3840));
        assert_eq!(layer_size((3840, 2160), 0.62), (3840, 1339));
        assert_eq!(layer_size((10, 10), 0.01), (10, 1));
    }

    #[test]
    fn strips_cover_every_row_once() {
        for (n, h) in [(1, 7), (5, 1339), (8, 3), (120, 1080)] {
            let mut next = 0;
            for k in 0..n {
                let (y, rows) = strip(k, n, h);
                assert_eq!(y, next);
                assert!(rows >= h / n as i32 && rows <= h / n as i32 + 1);
                next += rows;
            }
            assert_eq!(next, h);
        }
    }

    /// Each texture holds the frame its painting began on; what a frame shows
    /// is then a time, which must move one frame at a time.
    #[test]
    fn the_mix_moves_evenly() {
        for n in [1, 2, 5, 8] {
            let mut plan = Schedule::new(n);
            let mut holds = [0.0f32; 3];
            let mut began = 0.0;
            for i in 0..10 * n {
                let s = plan.step();
                assert!(s.paint != s.a && s.paint != s.b && s.a != s.b);
                if s.k == 0 {
                    began = i as f32;
                }
                let shown = holds[s.a] + (holds[s.b] - holds[s.a]) * s.mix;
                let expected = (i as f32 - (2 * n - 1) as f32).max(0.0);
                assert!((shown - expected).abs() < 1e-3, "n={n} frame {i}: {shown} not {expected}");
                if s.k == n - 1 {
                    holds[s.paint] = began;
                }
            }
        }
    }

    #[test]
    fn a_moved_sky_is_a_jump() {
        let sky = |x, e| sky::Uniforms { sun: [x, e], ..Default::default() };
        assert!(!jumped(&sky(0.5, 30.0), &sky(0.5001, 30.01)));
        assert!(jumped(&sky(0.5, 30.0), &sky(0.51, 30.0)));
        assert!(jumped(&sky(0.5, 30.0), &sky(0.5, 32.0)));
    }

    /// On the GPU: over 6N frames of a moving gradient and bar, each frame
    /// painted a strip at a time matches the same mix of layers painted whole.
    #[test]
    fn strips_and_rotation_leave_no_seam_or_jump() {
        const N: u32 = 5;
        const SOURCE: &str = "// forge: layer=5 height=0.6
void mainImage(out vec4 c, in vec2 p) {
    vec2 uv = p / iResolution;
#if FORGE_LAYER
    float bar = step(abs(uv.x - fract(iTime * 0.7 + uv.y * 0.2)), 0.04);
    c = vec4(uv.x * 0.25 + iTime, uv.y, bar, 1.0);
#else
    c = mix(texture(uLayerA, uv), texture(uLayerB, uv), uLayerMix);
#endif
}";
        let g = match Gfx::headless() {
            Ok(g) => g,
            Err(e) => return eprintln!("skipped, no GPU: {e}"),
        };
        let shader = g.shader(SOURCE).unwrap();
        let slow = shader.layer.as_ref().unwrap();
        let size = (64, 48);
        let mut canvas = Canvas::new(&g, &shader, size).unwrap();
        let (lw, lh) = canvas.layer_size().unwrap();
        assert_eq!((lw, lh), (64, 29));
        let whole = [g.target(lw, lh).unwrap(), g.target(lw, lh).unwrap()];
        let reference = g.target(size.0, size.1).unwrap();
        // The gradient gains four steps of 255 a frame.
        let at = |frame: u32| Inputs { time: frame as f32 * 4.0 / 255.0, accent: [0.0; 3], dark: true, sky: Default::default() };
        let mut last: Option<Vec<u8>> = None;
        for i in 0..6 * N {
            canvas.render(&g, &shader, &at(i));
            let got = g.read(Some(canvas.frame.fb), size.0, size.1);
            let (cycle, k) = (i / N, i % N);
            let began = |c: u32| at(c * N);
            let (a, b) = if cycle < 2 { (at(0), at(0)) } else { (began(cycle - 2), began(cycle - 1)) };
            g.draw(&slow.program, &whole[0], &a, None, None);
            g.draw(&slow.program, &whole[1], &b, None, None);
            g.draw(&shader.frame, &reference, &at(i), Some((&whole[0], &whole[1], (k + 1) as f32 / N as f32)), None);
            let want = g.read(Some(reference.fb), size.0, size.1);
            let worst = got.iter().zip(&want).map(|(x, y)| x.abs_diff(*y)).max().unwrap();
            assert!(worst <= 1, "frame {i}: off by {worst}");
            // Once moving, every pixel of the gradient gains the same amount.
            if let Some(last) = last.filter(|_| i >= 2 * N) {
                for (now, then) in got.chunks(4).zip(last.chunks(4)) {
                    let gain = now[0] as i32 - then[0] as i32;
                    assert!((3..=5).contains(&gain), "frame {i}: jumped by {gain}");
                }
            }
            last = Some(got);
        }
        canvas.free(&g);
    }
}
