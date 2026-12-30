//! Forge Glass in the compositor: the liquid glass panes behind windows, the
//! panel and the dock, and rounded window corners. The look is
//! docs/design/still-water; its numbers are in material.rs.
//!
//! The backdrop is the wallpaper (the shell's bottom layers), drawn into a
//! texture whenever it changes and then blurred once for each thickness of
//! glass (a Gaussian, at half or quarter size for the wide ones). Each pane
//! draws its piece of that with the pane shader: bent near the rim, more
//! vivid, tinted, with a sheen, a soft glow and a lit rim. Windows behind
//! don't show through, only the wallpaper: clean, and no blur per frame.
//!
//! What pops up over the desktop (the shell's overlay, the window switcher)
//! is the exception: its panes blur what is really below them. While one is
//! open, that scene is drawn into a second texture and blurred again only
//! where a pane is, and only when something under it changed (`live_update`).
//! If that fails, the panes show the wallpaper's blur like all the others.
//!
//! When the shader or the textures can't be made, a pane is a plain tinted
//! rounded rectangle drawn on the CPU: never black, never missing.
//!
//! Older computers have two cheaper looks ([`Look`], by tier or Temper):
//! frosted (one blur per wallpaper, a shader that reads it once a pixel, no
//! bending, no live blur, one small shadow) and plain (opaque colour, drawn
//! on the CPU, no shadow).

use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{
            Bind, ExportMem, Frame, ImportMem, Offscreen, Renderer, Texture, TextureFilter,
            damage::OutputDamageTracker,
            element::{
                Element, Id, Kind, RenderElement, UnderlyingStorage,
                memory::{MemoryRenderBuffer, MemoryRenderBufferRenderElement},
                texture::TextureRenderElement,
            },
            gles::{GlesError, GlesFrame, GlesMapping, GlesRenderer, GlesTexProgram, GlesTexture, Uniform, UniformName, UniformType, element::TextureShaderElement, ffi},
            utils::{CommitCounter, DamageSet, OpaqueRegions},
        },
    },
    utils::{Buffer, Logical, Physical, Point, Rectangle, Scale, Size, Transform},
};
use tiny_skia::{FillRule, PathBuilder, Pixmap, Stroke, Transform as Tf};

use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    hash::{DefaultHasher, Hash, Hasher},
};

use smithay::reexports::wayland_server::backend::ObjectId;

use crate::{
    contrast,
    material::{self, MAX_LEVELS, Material, THICKNESSES, Thickness},
    panes::{OMEGA_TINT, Spring},
    render::ForgeElement,
    theme::{Rgba, Theme},
};

/// One direction of a Gaussian, two texels to a sample (bilinear), 16 texels
/// either way: enough for sigmas up to material::PASS_SIGMA.
const GAUSS: &str = r#"#version 100
//_DEFINES_
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
uniform sampler2D tex;
uniform float alpha;
uniform vec2 dir;
uniform vec2 edge;
uniform float sigma;
varying vec2 v_coords;

vec3 at(vec2 uv) {
    return texture2D(tex, clamp(uv, edge, vec2(1.0) - edge)).rgb;
}

void main() {
    float k = 0.5 / (sigma * sigma);
    vec3 sum = at(v_coords);
    float norm = 1.0;
    for (int i = 0; i < 8; i++) {
        float a = float(i) * 2.0 + 1.0;
        float b = a + 1.0;
        float wa = exp(-a * a * k);
        float wb = exp(-b * b * k);
        float w = wa + wb;
        if (w > 0.0001) {
            vec2 o = dir * ((a * wa + b * wb) / w);
            sum += (at(v_coords + o) + at(v_coords - o)) * w;
            norm += 2.0 * w;
        }
    }
    gl_FragColor = vec4(sum / norm, 1.0);
}
"#;

/// The frosted pane: the blurred wallpaper, its tint, a light from above on
/// the face and along the edge. One texture read a pixel. It takes the same
/// uniforms as PANE and leaves the lens and the glow unused.
const FROSTED: &str = r#"#version 100
//_DEFINES_
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
uniform sampler2D tex;
uniform float alpha;
uniform vec4 uv_rect;
uniform vec2 size;
uniform vec4 radius;
uniform vec4 tint;
uniform vec4 lens;    // band, bend, step (a logical pixel), saturation
uniform vec4 glow;
uniform vec4 sheen;
uniform vec4 rim_dir; // direction, width, strength
uniform vec4 rim_a;
uniform vec4 stops;   // -, -, -, grain
uniform vec4 parts;   // body, rim, sample the backdrop, darkness
uniform vec2 edge;
varying vec2 v_coords;

float hash(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

void main() {
    vec2 local = (v_coords - uv_rect.xy) / uv_rect.zw * size;
    vec2 p = local - size * 0.5;
    float r = p.x < 0.0 ? (p.y < 0.0 ? radius.x : radius.w) : (p.y < 0.0 ? radius.y : radius.z);
    vec2 q = abs(p) - size * 0.5 + r;
    float d = min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
    float inside = clamp(0.5 - d, 0.0, 1.0);
    float down = local.y / max(size.y, 1.0);
    vec4 c = vec4(0.0);
    if (parts.x > 0.5) {
        vec3 colour = tint.rgb;
        float a = tint.a;
        if (parts.z > 0.5) {
            vec3 b = texture2D(tex, clamp(v_coords, edge, vec2(1.0) - edge)).rgb;
            float grey = dot(b, vec3(0.213, 0.715, 0.072));
            colour = mix(clamp(mix(vec3(grey), b, lens.w), 0.0, 1.0), tint.rgb, tint.a);
            a = 1.0;
        }
        colour += 0.035 * (1.0 - clamp(down * 2.0, 0.0, 1.0));
        colour += (hash(local) - 0.5) * stops.w;
        c = vec4(clamp(colour, 0.0, 1.0) * a, a);
    }
    if (parts.y > 0.5) {
        // One logical pixel of edge, brightest at the top.
        float ring = inside - clamp(0.5 - (d + lens.z), 0.0, 1.0);
        float a = ring * clamp(rim_dir.w * mix(0.42, 0.10, clamp(down * 1.6, 0.0, 1.0)), 0.0, 1.0);
        // Light glass needs a darker edge to be seen on a pale picture.
        vec3 line = mix(vec3(0.45, 0.52, 0.56), vec3(1.0), parts.w);
        c = vec4(line * a, a) + c * (1.0 - a);
    }
    gl_FragColor = c * (inside * alpha);
}
"#;

/// How the glass is drawn: forge.toml's `effects.look`, else the tier's.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Look {
    #[default]
    Liquid,
    Frosted,
    Plain,
}

impl Look {
    pub fn named(name: &str) -> Option<Look> {
        match name {
            "liquid" => Some(Look::Liquid),
            "frosted" => Some(Look::Frosted),
            "plain" => Some(Look::Plain),
            _ => None,
        }
    }

    /// The smaller shadow (one layer, a third of the reach) off liquid glass.
    pub fn shadow(self, t: Thickness) -> Thickness {
        if self == Look::Liquid { t } else { Thickness::Thin }
    }
}

/// What /etc/forge/tier.json (apps/forge-tier) says.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Tier {
    /// The glass setup chose; None after an update, which changes no look.
    pub look: Option<Look>,
    /// Tier 1 as chosen at setup: shorter animations.
    pub short_motion: bool,
}

impl Tier {
    pub fn parse(text: &str) -> Tier {
        let v: serde_json::Value = serde_json::from_str(text).unwrap_or_default();
        let setup = v["chosen_by"].as_str().is_some_and(|by| by != "update");
        Tier {
            look: v["look"].as_str().and_then(Look::named).filter(|_| setup),
            short_motion: setup && v["tier"].as_u64() == Some(1),
        }
    }

    pub fn read() -> Tier {
        let file = std::env::var_os("FORGE_TIER_FILE").unwrap_or_else(|| "/etc/forge/tier.json".into());
        Tier::parse(&std::fs::read_to_string(file).unwrap_or_default())
    }
}

/// The look to draw: the safe start after crashes wins, then what the person
/// chose, then the tier.
pub fn chosen_look(setting: &str, tier: Tier, safe: bool) -> Look {
    if safe {
        return Look::Plain;
    }
    Look::named(setting).or(tier.look).unwrap_or_default()
}

/// Frosted glass bends nothing and blurs nothing behind a popup, so its tint
/// is denser: never less than liquid glass has, and nearly solid on what pops
/// up over windows.
fn frosted_alpha(tint: f32, popup: bool) -> f32 {
    (tint + 0.10).max(if popup { 0.86 } else { 0.0 }).min(0.97)
}

/// Where the glass is nearly or wholly opaque: in light mode a soft grey,
/// so that the white tiles apps and popups lay on it still show.
fn solid_base(tint: [f32; 3], darkness: f32) -> [f32; 3] {
    let shade = [18.0, 18.0, 10.0].map(|v: f32| v / 255.0 * (1.0 - darkness));
    [0, 1, 2].map(|i| tint[i] - shade[i])
}

/// The pane. `uv_rect` is the pane's part of the screen (and so of the
/// blurred picture); everything else is in screen pixels. Layers as in
/// s.css: backdrop (bent, saturated), the inset glow, the tint, the sheen,
/// the dither, the rim. `parts` draws the body, the rim or both.
const PANE: &str = r#"#version 100
//_DEFINES_
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
uniform sampler2D tex;
uniform float alpha;
uniform vec4 uv_rect;
uniform vec2 size;
uniform vec4 radius;
uniform vec4 tint;
uniform vec4 lens;    // band, bend, step, saturation
uniform vec4 glow;    // y, sigma, spread, alpha
uniform vec4 sheen;   // direction, first alpha, last alpha
uniform vec4 rim_dir; // direction, width, strength
uniform vec4 rim_a;   // the rim's four stops
uniform vec4 stops;   // rim stop 2, rim stop 3, sheen's last stop, grain
uniform vec4 parts;   // body, rim, sample the backdrop, darkness
uniform vec2 edge;    // half a texel of the backdrop
varying vec2 v_coords;

// The distance to the rounded rect of half size b, negative inside; r is
// top-left, top-right, bottom-right, bottom-left.
float sd(vec2 p, vec2 b, vec4 r) {
    float c = p.x < 0.0 ? (p.y < 0.0 ? r.x : r.w) : (p.y < 0.0 ? r.y : r.z);
    vec2 q = abs(p) - b + c;
    vec2 o = max(q, 0.0);
    return min(max(q.x, q.y), 0.0) + length(o) - c;
}

// CSS linear-gradient: 0 at its start, 1 at its end.
float along(vec2 p, vec2 dir) {
    float len = abs(size.x * dir.x) + abs(size.y * dir.y);
    return clamp(dot(p, dir) / max(len, 1.0) + 0.5, 0.0, 1.0);
}

float erf1(float x) {
    x = clamp(x, -3.0, 3.0);
    float a = abs(x);
    float t = 1.0 + (0.278393 + (0.230389 + 0.078108 * a * a) * a) * a;
    t *= t;
    return sign(x) * (1.0 - 1.0 / (t * t));
}

vec4 over(vec4 under, vec3 colour, float a) {
    return vec4(colour * a, a) + under * (1.0 - a);
}

// Grain noise that only ever works with small numbers. The usual
// fract(sin(dot(p, (12.9, 78.2))) * 43758) overflows 16-bit floats (max
// 65504) a few hundred pixels into a pane, gives NaN and paints the rest
// of the pane black: that was the dark wedge in big windows on NVIDIA.
float hash(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

void main() {
    vec2 local = (v_coords - uv_rect.xy) / uv_rect.zw * size;
    vec2 half_size = size * 0.5;
    vec2 p = local - half_size;
    float d = sd(p, half_size, radius);
    float inside = clamp(0.5 - d, 0.0, 1.0);
    vec4 c = vec4(0.0);
    if (parts.x > 0.5) {
        if (parts.z > 0.5) {
            // The lens: near the rim, look further inside.
            vec2 uv = v_coords;
            float k = lens.x > 0.0 ? clamp(1.0 + d / lens.x, 0.0, 1.0) : 0.0;
            if (k > 0.0) {
                float s = lens.z;
                vec2 g = vec2(
                    sd(p + vec2(s, 0.0), half_size, radius) - sd(p - vec2(s, 0.0), half_size, radius),
                    sd(p + vec2(0.0, s), half_size, radius) - sd(p - vec2(0.0, s), half_size, radius)) / (2.0 * s);
                uv -= g * (lens.y * pow(k, 2.2)) * (uv_rect.zw / size);
            }
            vec3 b = texture2D(tex, clamp(uv, edge, vec2(1.0) - edge)).rgb;
            float grey = dot(b, vec3(0.213, 0.715, 0.072));
            c = vec4(clamp(mix(vec3(grey), b, lens.w), 0.0, 1.0), 1.0);
            // A bright, pale, warm light (the sun) turns khaki under the
            // navy tint, as it does in s.css: a little green comes out of
            // it so that it glows warm. Nothing else is bright, pale and
            // warm at once (material::warm has the same sums).
            float pale = smoothstep(0.75, 0.92, grey) * (1.0 - smoothstep(0.35, 0.6, b.r - b.b)) * parts.w;
            c.g = max(c.g - pale * max(c.r - c.b, 0.0) * 0.35, 0.0);
        }
        // The inset glow: what a blurred, grown and lifted copy of the
        // shape leaves uncovered.
        float hole = sd(p - vec2(0.0, glow.x), half_size - glow.z, max(radius - glow.z, 0.0));
        float lit = 0.5 + 0.5 * erf1(hole / (glow.y * 1.41421));
        c = over(c, vec3(1.0), glow.w * lit);
        c = over(c, tint.rgb, tint.a);
        float t = clamp(along(p, sheen.xy) / max(stops.z, 0.01), 0.0, 1.0);
        c = over(c, vec3(1.0), mix(sheen.z, sheen.w, t));
        c.rgb = clamp(c.rgb + (hash(local) - 0.5) * stops.w * c.a, 0.0, c.a);
    }
    if (parts.y > 0.5) {
        float ring = inside - clamp(0.5 - (d + rim_dir.z), 0.0, 1.0);
        if (ring > 0.0) {
            float t = along(p, rim_dir.xy);
            float a = t < stops.x ? mix(rim_a.x, rim_a.y, t / stops.x)
                : t < stops.y ? mix(rim_a.y, rim_a.z, (t - stops.x) / (stops.y - stops.x))
                : mix(rim_a.z, rim_a.w, (t - stops.y) / (1.0 - stops.y));
            // ring is how much of this pixel the rim covers; over() takes
            // it out of the pane's own coverage, which `inside` adds back.
            c = over(c, vec3(1.0), clamp(a * rim_dir.w, 0.0, 1.0) * ring / max(inside, 0.001));
        }
    }
    gl_FragColor = c * inside * alpha;
}
"#;

/// Window content with rounded corners (under a title bar only the bottom
/// ones). Works in screen pixels, as a window is many surfaces.
const CLIP: &str = r#"#version 100
//_DEFINES_
#if defined(EXTERNAL)
#extension GL_OES_EGL_image_external : require
#endif
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
#if defined(EXTERNAL)
uniform samplerExternalOES tex;
#else
uniform sampler2D tex;
#endif
uniform float alpha;
uniform vec4 rect;
uniform float radius;
uniform float top;
uniform float fb_height;
uniform float flip;
varying vec2 v_coords;

void main() {
    vec4 color = texture2D(tex, v_coords);
#if defined(NO_ALPHA)
    color = vec4(color.rgb, 1.0);
#endif
    vec2 p = vec2(gl_FragCoord.x, flip > 0.5 ? fb_height - gl_FragCoord.y : gl_FragCoord.y);
    vec2 local = p - rect.xy;
    vec2 corner = vec2(clamp(local.x, radius, max(rect.z - radius, radius)),
                       clamp(local.y, top > 0.5 ? radius : 0.0, max(rect.w - radius, radius)));
    vec2 off = local - corner;
    float d = (off.x != 0.0 && off.y != 0.0) ? length(off) - radius : -1.0;
    float inside = 1.0 - smoothstep(-0.5, 0.5, d);
    gl_FragColor = color * alpha * inside;
}
"#;

/// Which layers of a pane an element draws. Windows draw their rim above
/// their content (a part of its own), the rest all at once.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Part {
    Whole,
    Body,
    Rim,
}

/// One pane to draw, in output pixels.
#[derive(Clone, Copy, Debug)]
pub struct Pane {
    pub rect: Rectangle<i32, Physical>,
    /// Top-left, top-right, bottom-right, bottom-left.
    pub radii: [f32; 4],
    pub thickness: Thickness,
    pub alpha: f32,
    pub focused: bool,
    /// 0 for none (a maximised window meets the screen edges).
    pub rim: f32,
    pub part: Part,
    /// Blurs what is below it (`live_update`), not just the wallpaper.
    pub live: bool,
    /// The least tint it may have (the contrast guard), else 0.
    pub floor: f32,
}

/// A live pane: who it is, where it is and will be, how thick.
#[derive(Clone, Copy, Debug)]
pub struct Want {
    pub id: u32,
    pub rect: Rectangle<i32, Physical>,
    /// All it covers on the way to where it's going.
    pub reach: Rectangle<i32, Physical>,
    pub thickness: Thickness,
}

/// What `live_update` found out.
#[derive(Default)]
pub struct LiveReport {
    /// (pane id, colours behind it) for the contrast guard.
    pub samples: Vec<(u32, Vec<[f32; 3]>)>,
    /// Some are still on their way from the GPU: draw another frame.
    pub pending: bool,
}

/// The backdrop of what pops up. Dropped when nothing is open.
#[derive(Default)]
struct Live {
    /// The scene below, its damage tracker, and whether it holds a frame.
    scene: Option<(GlesTexture, OutputDamageTracker, bool)>,
    levels: Vec<(GlesTexture, GlesTexture)>,
    result: [Option<GlesTexture>; 3],
    /// For each thickness, what of its result is up to date.
    covered: [Vec<Rectangle<i32, Physical>>; 3],
    made: [f32; 3],
    /// Readbacks under way, and where each pane was last read.
    reading: Vec<(u32, GlesMapping)>,
    read: HashMap<u32, (Rectangle<i32, Physical>, u64)>,
}

/// The side of the little picture the contrast guard reads.
const PROBE: i32 = 16;

/// Starts reading `rect` (screen pixels) of a blurred picture of the screen,
/// shrunk to PROBE pixels a side.
fn probe_rect(renderer: &mut GlesRenderer, texture: &GlesTexture, screen: Size<i32, Physical>, rect: Rectangle<i32, Physical>) -> Result<GlesMapping, GlesError> {
    let size = texture.size();
    let (kx, ky) = (size.w as f64 / screen.w as f64, size.h as f64 / screen.h as f64);
    let src = Rectangle::<f64, Buffer>::new((rect.loc.x as f64 * kx, rect.loc.y as f64 * ky).into(), (rect.size.w as f64 * kx, rect.size.h as f64 * ky).into());
    let mut small: GlesTexture = renderer.create_buffer(Fourcc::Abgr8888, (PROBE, PROBE).into())?;
    let whole: Rectangle<i32, Physical> = Rectangle::from_size((PROBE, PROBE).into());
    let mut bound = renderer.bind(&mut small)?;
    let mut frame = renderer.render(&mut bound, (PROBE, PROBE).into(), Transform::Normal)?;
    frame.render_texture_from_to(texture, src, whole, &[whole], &[whole], Transform::Normal, 1.0, None, &[])?;
    let _sync = frame.finish()?;
    renderer.copy_framebuffer(&bound, Rectangle::from_size((PROBE, PROBE).into()), Fourcc::Abgr8888)
}

fn colours(bytes: &[u8]) -> Vec<[f32; 3]> {
    bytes.chunks_exact(4).map(|p| [p[0], p[1], p[2]].map(|c| c as f32 / 255.0)).collect()
}

/// What a guarded piece's backdrop asks (contrast::needed_on_card, _pill):
/// samples, material, dark, already raised.
pub type Need = fn(&[[f32; 3]], &Material, bool, bool) -> f32;

/// The contrast guard of one widget card or bar pill (they have no panes of
/// their own: they are pieces of the surface's input region).
struct Card {
    rect: Rectangle<i32, Physical>,
    /// Where and in which blur it was last read, and the read under way.
    /// Where it was read, which wallpaper blur, and for which tint and mode.
    read: Option<(Rectangle<i32, Physical>, u64, (u32, bool))>,
    reading: Option<GlesMapping>,
    answered: bool,
    target: f32,
    tint: Spring,
}

/// Which of `old` is the card now at `rect`: the one it covers most of. A
/// card dragged or resized keeps its state.
fn same_card(old: &[Rectangle<i32, Physical>], rect: Rectangle<i32, Physical>) -> Option<usize> {
    let shared = |o: &Rectangle<i32, Physical>| o.intersection(rect).map_or(0, |i| i.size.w as i64 * i.size.h as i64);
    old.iter().enumerate().map(|(i, o)| (i, shared(o))).filter(|(_, a)| *a > 0).max_by_key(|(_, a)| *a).map(|(i, _)| i)
}

fn inflate(r: Rectangle<i32, Physical>, by: i32) -> Rectangle<i32, Physical> {
    Rectangle::new((r.loc.x - by, r.loc.y - by).into(), (r.size.w + 2 * by, r.size.h + 2 * by).into())
}

/// Whether the blur has to be made again: `need` (what the panes cover) is
/// not all `covered`, or something within `reach` of it changed. `need`
/// inside `covered` over an unchanged scene costs nothing, whatever changed
/// elsewhere.
pub fn reblur_needed(covered: &[Rectangle<i32, Physical>], need: &[Rectangle<i32, Physical>], damage: &[Rectangle<i32, Physical>], reach: i32) -> bool {
    need.iter().any(|n| !covered.iter().any(|c| c.contains_rect(*n)))
        || damage.iter().any(|d| need.iter().any(|n| inflate(*n, reach).overlaps(*d)))
}

/// `r` (screen pixels) in a picture halved `level` times that is `size` big.
fn at_level(r: Rectangle<i32, Physical>, level: usize, size: (i32, i32)) -> Rectangle<i32, Physical> {
    let f = 1 << level;
    let (x0, y0) = (r.loc.x.div_euclid(f).clamp(0, size.0 - 1), r.loc.y.div_euclid(f).clamp(0, size.1 - 1));
    let (x1, y1) = (((r.loc.x + r.size.w + f - 1).div_euclid(f)).clamp(x0 + 1, size.0), ((r.loc.y + r.size.h + f - 1).div_euclid(f)).clamp(y0 + 1, size.1));
    Rectangle::new((x0, y0).into(), (x1 - x0, y1 - y0).into())
}

/// The glass's own GPU textures.
struct Blur {
    /// For each halving: the picture that size and a scratch of the same.
    levels: Vec<(GlesTexture, GlesTexture)>,
    /// The blurred picture for each thickness.
    result: [Option<GlesTexture>; 3],
    /// The sigmas (screen pixels) they were made with.
    made: [f32; 3],
}

pub struct Glass {
    /// The blur failing is logged once.
    blur_warned: bool,
    /// With FORGE_GLASS_DUMP: where each pane was last logged.
    dumped: RefCell<HashMap<(ObjectId, usize), Rectangle<i32, Physical>>>,
    gauss: Option<GlesTexProgram>,
    pane: Option<GlesTexProgram>,
    frosted: Option<GlesTexProgram>,
    /// Set with `set_look`.
    pub look: Look,
    clip: Option<GlesTexProgram>,
    /// A 1x1 texture for panes that sample nothing (effects.blur off).
    blank: Option<GlesTexture>,
    /// The drawn wallpaper, its damage tracker, and whether it holds the
    /// previous frame yet (then only what changed is drawn again).
    background: Option<(GlesTexture, OutputDamageTracker, bool)>,
    blur: Option<Blur>,
    /// Counts the blurs; a pane whose blur is out of date is redrawn.
    generation: u64,
    /// While the wallpaper fades: the old picture's blurs, their generation,
    /// which fade it is and how much of the new one shows.
    from: Option<([Option<GlesTexture>; 3], u64)>,
    fade: u64,
    mix: f32,
    /// Blur passes drawn since the start: none while the wallpaper and the
    /// theme stay as they are and nothing moves under an open popup.
    passes: Cell<u64>,
    live: RefCell<Live>,
    cards: RefCell<HashMap<ObjectId, Vec<Card>>>,
    /// Counts the live blurs, like `generation`.
    live_generation: Cell<u64>,
    live_warned: Cell<bool>,
    /// Each pane's element id (by the surface it sits behind and which piece
    /// of it) and what it looked like. Panes need ids of their own: the
    /// damage tracker follows each id's position, so a shared id leaves
    /// stale glass behind when a window moves; and it can't see uniforms, so
    /// a new look needs a new id.
    ids: RefCell<HashMap<(ObjectId, usize, Part), (u64, Id)>>,
    /// The plain panes' images, drawn once for each look.
    plain: RefCell<HashMap<(ObjectId, usize, Part), (u64, MemoryRenderBuffer)>>,
    /// Shadows of the shell's pieces (windows keep theirs on the window).
    pub shadows: RefCell<HashMap<(ObjectId, usize), crate::shadow::Slot>>,
    size: Size<i32, Physical>,
    scale: f64,
    /// Added to a pane's place to find what is behind it on the screen: set
    /// while a window is drawn into a texture of its own (motion_draw.rs).
    pub shift: Cell<Point<i32, Physical>>,
    /// effects.blur: off draws tinted panes that sample nothing.
    pub blur_on: bool,
    /// Where to save the textures whenever they are made (debug).
    pub dump_to: Option<std::path::PathBuf>,
}

/// FORGE_GLASS_FAIL=shader or blur: act as if that failed, to see the
/// fallback (tools/shot.sh).
fn forced_failure(what: &str) -> bool {
    std::env::var("FORGE_GLASS_FAIL").is_ok_and(|v| v.split(',').any(|w| w == what))
}

impl Glass {
    pub fn new(renderer: &mut GlesRenderer) -> Self {
        let gauss = renderer
            .compile_custom_texture_shader(
                GAUSS,
                &[UniformName::new("dir", UniformType::_2f), UniformName::new("edge", UniformType::_2f), UniformName::new("sigma", UniformType::_1f)],
            )
            .inspect_err(|e| tracing::warn!("no glass blur (shader): {e}; plain panes instead"))
            .ok();
        let source = if forced_failure("shader") { "#version 100\n//_DEFINES_\nthis does not compile\n" } else { PANE };
        let names = ["uv_rect", "radius", "tint", "lens", "glow", "sheen", "rim_dir", "rim_a", "stops", "parts"];
        let mut uniforms: Vec<UniformName<'_>> = names.iter().map(|n| UniformName::new(*n, UniformType::_4f)).collect();
        uniforms.push(UniformName::new("size", UniformType::_2f));
        uniforms.push(UniformName::new("edge", UniformType::_2f));
        let pane = renderer
            .compile_custom_texture_shader(source, &uniforms)
            .inspect_err(|e| tracing::warn!("no liquid glass (pane shader): {e}; plain panes instead"))
            .ok();
        let source = if forced_failure("shader") { "#version 100\n//_DEFINES_\nthis does not compile\n" } else { FROSTED };
        let frosted = renderer
            .compile_custom_texture_shader(source, &uniforms)
            .inspect_err(|e| tracing::warn!("no frosted glass (shader): {e}; plain panes instead"))
            .ok();
        let clip = renderer
            .compile_custom_texture_shader(
                CLIP,
                &[
                    UniformName::new("rect", UniformType::_4f),
                    UniformName::new("radius", UniformType::_1f),
                    UniformName::new("top", UniformType::_1f),
                    UniformName::new("fb_height", UniformType::_1f),
                    UniformName::new("flip", UniformType::_1f),
                ],
            )
            .inspect_err(|e| tracing::warn!("no rounded corners (shader): {e}"))
            .ok();
        let blank = renderer.import_memory(&[0, 0, 0, 255], Fourcc::Abgr8888, (1, 1).into(), false).ok();
        Glass {
            blur_warned: false,
            dumped: Default::default(),
            gauss,
            pane,
            frosted,
            look: Look::default(),
            clip,
            blank,
            background: None,
            blur: None,
            generation: 0,
            from: None,
            fade: 0,
            mix: 1.0,
            passes: Cell::new(0),
            live: RefCell::default(),
            cards: RefCell::default(),
            live_generation: Cell::new(1 << 63),
            live_warned: Cell::new(false),
            ids: RefCell::default(),
            plain: RefCell::default(),
            shadows: RefCell::default(),
            size: Size::default(),
            scale: 1.0,
            shift: Cell::default(),
            blur_on: true,
            dump_to: std::env::var_os("FORGE_GLASS_DUMP").map(Into::into),
        }
    }

    pub fn blur_passes(&self) -> u64 {
        self.passes.get()
    }

    /// Whether the glass can be drawn at all (else panes are plain and there
    /// is nothing to blur).
    pub fn wants_backdrop(&self) -> bool {
        self.look != Look::Plain && self.blur_on && self.shader().is_some() && self.gauss.is_some()
    }

    /// The pane shader of this look; none for plain colour.
    fn shader(&self) -> Option<&GlesTexProgram> {
        match self.look {
            Look::Liquid => self.pane.as_ref(),
            Look::Frosted => self.frosted.as_ref(),
            Look::Plain => None,
        }
    }

    /// A change of look starts afresh: the blurs and every kept pane go.
    pub fn set_look(&mut self, look: Look) {
        if std::mem::replace(&mut self.look, look) == look {
            return;
        }
        self.background = None;
        self.blur = None;
        self.from = None;
        self.live = RefCell::default();
        self.cards = RefCell::default();
        self.ids.borrow_mut().clear();
        self.plain.borrow_mut().clear();
    }

    /// The screen the panes are on. Every pane needs it, the plain ones and
    /// those drawn without the blur included.
    pub fn set_output(&mut self, size: Size<i32, Physical>, scale: f64) {
        if size != self.size || scale != self.scale {
            self.size = size;
            self.scale = scale;
            self.background = None;
            self.blur = None;
            self.from = None;
            self.live = RefCell::default();
        }
    }

    /// Draws the wallpaper elements and, if they or the theme's blur
    /// changed, blurs them again for each thickness. Nothing otherwise.
    /// `fading` is the wallpaper's crossfade (which one, how far): the old
    /// blurs are kept and mixed with the new ones by the panes, so no frame
    /// of it blurs anything.
    pub fn update<E: RenderElement<GlesRenderer>>(&mut self, renderer: &mut GlesRenderer, size: Size<i32, Physical>, scale: f64, theme: &Theme, wallpaper: &[E], fading: Option<(u64, f32)>) -> Result<(), GlesError> {
        self.set_output(size, scale);
        if self.background.is_none() {
            self.blur = None;
            let tex: GlesTexture = renderer.create_buffer(Fourcc::Abgr8888, (size.w, size.h).into())?;
            clamp_edges(renderer, &tex)?;
            self.background = Some((tex, OutputDamageTracker::new(size, scale, Transform::Normal), false));
        }
        let (bg, tracker, drawn) = self.background.as_mut().unwrap();
        // Age 1 once the texture holds the last frame: only changes are
        // drawn and reported, so an unchanged wallpaper isn't blurred again
        // (age 0 redrew and re-blurred everything on every frame).
        let age = if *drawn { 1 } else { 0 };
        *drawn = true;
        let changed = {
            let mut target = renderer.bind(bg)?;
            let result = tracker
                .render_output(renderer, &mut target, age, wallpaper, [0.10, 0.11, 0.20, 1.0])
                .map_err(|e| match e {
                    smithay::backend::renderer::damage::Error::Rendering(e) => e,
                    _ => GlesError::FramebufferBindingError,
                })?;
            result.damage.is_some_and(|d| !d.is_empty())
        };
        let mut captured = false;
        // Frosted takes the new picture at once: two layers a pane for every
        // frame of a fade is what a weak computer can't draw.
        match fading.filter(|_| self.look == Look::Liquid) {
            Some((fade, mix)) => {
                if fade != self.fade {
                    self.fade = fade;
                    captured = self.keep_blurs(renderer)?;
                }
                self.mix = mix;
            }
            None => self.from = None,
        }
        let (bg, _, _) = self.background.as_ref().unwrap();
        let sigmas = THICKNESSES.map(|t| t.material(theme).sigma * scale as f32);
        let stale = captured || self.blur.as_ref().is_none_or(|b| b.made != sigmas);
        if !changed && !stale {
            return Ok(());
        }
        let bg = bg.clone();
        match self.reblur(renderer, &bg, sigmas) {
            Ok(()) => self.generation += 1,
            Err(e) => {
                // Plain panes until something changes again.
                if !std::mem::replace(&mut self.blur_warned, true) {
                    tracing::warn!("no glass blur: {e}; plain panes instead");
                }
                self.blur = Some(Blur { levels: Vec::new(), result: [None, None, None], made: sigmas });
                self.generation += 1;
            }
        }
        if let Some(dir) = self.dump_to.clone() {
            if let Err(e) = self.dump(renderer, &dir) {
                tracing::warn!("glass dump: {e}");
            }
        }
        Ok(())
    }

    /// A new fade: what the panes show now becomes what they fade from. A
    /// fade cut short is mixed down first (a copy, not a blur). True if the
    /// new blurs have to be made again.
    fn keep_blurs(&mut self, renderer: &mut GlesRenderer) -> Result<bool, GlesError> {
        let Some(blur) = self.blur.as_mut().filter(|b| b.result.iter().any(Option::is_some)) else { return Ok(false) };
        match self.from.as_mut() {
            Some((from, generation)) => {
                for (from, now) in from.iter_mut().zip(&blur.result) {
                    if let (Some(a), Some(b)) = (from.as_mut(), now.as_ref()) {
                        if a.size() == b.size() {
                            draw_over(renderer, a, b, self.mix)?;
                            continue;
                        }
                    }
                    *from = now.clone();
                }
                self.generation += 1;
                *generation = self.generation;
                // The old results are read by nothing now; new ones are made.
                blur.result = [None, None, None];
            }
            None => self.from = Some((std::mem::take(&mut blur.result), self.generation)),
        }
        Ok(true)
    }

    fn reblur(&mut self, renderer: &mut GlesRenderer, bg: &GlesTexture, sigmas: [f32; 3]) -> Result<(), GlesError> {
        if forced_failure("blur") {
            return Err(GlesError::FramebufferBindingError);
        }
        let Some(program) = self.gauss.clone() else { return Err(GlesError::FramebufferBindingError) };
        renderer.downscale_filter(TextureFilter::Linear)?;
        renderer.upscale_filter(TextureFilter::Linear)?;
        let mut blur = match self.blur.take() {
            Some(b) if !b.levels.is_empty() => b,
            _ => Blur { levels: self.levels(renderer)?, result: [None, None, None], made: sigmas },
        };
        let whole = [Rectangle::from_size(self.size)];
        if self.look == Look::Frosted {
            // One blur, the widest, serves every thickness.
            let i = index_of(Thickness::Thick);
            let result = self.gaussian(renderer, &program, bg, &blur.levels, blur.result[i].take(), sigmas[i], &whole)?;
            blur.result = [Some(result.clone()), Some(result.clone()), Some(result)];
        } else {
            for i in 0..3 {
                let result = self.gaussian(renderer, &program, bg, &blur.levels, blur.result[i].take(), sigmas[i], &whole)?;
                blur.result[i] = Some(result);
            }
        }
        blur.made = sigmas;
        tracing::debug!("glass blurred: sigmas {sigmas:?} px, {} passes so far", self.passes.get());
        self.blur = Some(blur);
        Ok(())
    }

    /// `src` (the whole screen) blurred by `sigma` around the rects `need`,
    /// into `result` (made if it isn't the right size). The pictures halved
    /// on the way are in `levels`.
    #[allow(clippy::too_many_arguments)]
    fn gaussian(&self, renderer: &mut GlesRenderer, program: &GlesTexProgram, src: &GlesTexture, levels: &[(GlesTexture, GlesTexture)], result: Option<GlesTexture>, sigma: f32, need: &[Rectangle<i32, Physical>]) -> Result<GlesTexture, GlesError> {
        let plan = material::blur_plan(sigma);
        // What the passes read around a rect (3 sigmas and a texel or two).
        let around: Vec<_> = need.iter().map(|r| inflate(*r, (sigma * 3.0).ceil() as i32 + (2 << plan.levels))).collect();
        let dims = |t: &GlesTexture| (t.size().w, t.size().h);
        let mut small = src.clone();
        for level in 1..=plan.levels {
            let dst = levels[level].0.clone();
            let rects: Vec<_> = around.iter().map(|r| at_level(*r, level, dims(&dst))).collect();
            pass(renderer, &small, &dst, None, &[], &rects)?;
            self.passes.set(self.passes.get() + 1);
            small = dst;
        }
        let size = small.size();
        let scratch = levels[plan.levels].1.clone();
        let result = match result.filter(|t| t.size() == size) {
            Some(t) => t,
            None => target(renderer, (size.w, size.h).into())?,
        };
        let rects: Vec<_> = around.iter().map(|r| at_level(*r, plan.levels, (size.w, size.h))).collect();
        let edge = [0.5 / size.w as f32, 0.5 / size.h as f32];
        let uniforms = |dir: [f32; 2]| [Uniform::new("dir", dir), Uniform::new("edge", edge), Uniform::new("sigma", plan.low_sigma)];
        pass(renderer, &small, &scratch, Some(program), &uniforms([1.0 / size.w as f32, 0.0]), &rects)?;
        pass(renderer, &scratch, &result, Some(program), &uniforms([0.0, 1.0 / size.h as f32]), &rects)?;
        self.passes.set(self.passes.get() + 2);
        Ok(result)
    }

    /// The halved pictures for a screen this size.
    fn levels(&self, renderer: &mut GlesRenderer) -> Result<Vec<(GlesTexture, GlesTexture)>, GlesError> {
        let mut levels = Vec::new();
        let mut s: Size<i32, Physical> = self.size;
        for _ in 0..=MAX_LEVELS {
            levels.push((target(renderer, s)?, target(renderer, s)?));
            s = (((s.w + 1) / 2).max(1), ((s.h + 1) / 2).max(1)).into();
        }
        Ok(levels)
    }

    /// Nothing is open: the live textures go.
    pub fn live_off(&self) {
        let live = &mut *self.live.borrow_mut();
        if live.scene.is_some() || !live.read.is_empty() || !live.reading.is_empty() {
            *live = Live::default();
        }
    }

    /// While something is open: draws the scene `below` the popups (only what
    /// changed) and blurs it again where the panes are, if that changed or a
    /// pane moved past what was blurred. Also reads back, a frame later and
    /// without waiting, what each pane has behind it. Call outside a frame.
    pub fn live_update<E: RenderElement<GlesRenderer>>(&self, renderer: &mut GlesRenderer, below: &[E], wants: &[Want], theme: &Theme, clear: [f32; 4]) -> LiveReport {
        let mut report = LiveReport::default();
        if wants.is_empty() || self.size.w <= 0 || !self.wants_backdrop() {
            self.live_off();
            return report;
        }
        let live = &mut *self.live.borrow_mut();
        for (id, mapping) in live.reading.drain(..) {
            match renderer.map_texture(&mapping) {
                Ok(bytes) => report.samples.push((id, colours(bytes))),
                Err(e) => tracing::debug!("glass readback: {e}"),
            }
        }
        if let Err(e) = self.live_blur(renderer, live, below, wants, theme, clear) {
            if !self.live_warned.replace(true) {
                tracing::warn!("no live glass blur: {e}; the wallpaper's blur instead");
            }
            *live = Live { read: std::mem::take(&mut live.read), ..Live::default() };
        }
        if let Err(e) = self.probe(renderer, live, wants) {
            tracing::debug!("glass probe: {e}");
        }
        report.pending = !live.reading.is_empty();
        report
    }

    fn live_blur<E: RenderElement<GlesRenderer>>(&self, renderer: &mut GlesRenderer, live: &mut Live, below: &[E], wants: &[Want], theme: &Theme, clear: [f32; 4]) -> Result<(), GlesError> {
        if forced_failure("live") {
            return Err(GlesError::FramebufferBindingError);
        }
        let Some(program) = self.gauss.clone() else { return Ok(()) };
        renderer.downscale_filter(TextureFilter::Linear)?;
        renderer.upscale_filter(TextureFilter::Linear)?;
        if live.scene.is_none() {
            let tex: GlesTexture = renderer.create_buffer(Fourcc::Abgr8888, (self.size.w, self.size.h).into())?;
            clamp_edges(renderer, &tex)?;
            live.scene = Some((tex, OutputDamageTracker::new(self.size, self.scale, Transform::Normal), false));
            live.levels = self.levels(renderer)?;
        }
        let (scene, tracker, drawn) = live.scene.as_mut().unwrap();
        let age = if *drawn { 1 } else { 0 };
        let damage = {
            let mut bound = renderer.bind(scene)?;
            let result = tracker.render_output(renderer, &mut bound, age, below, clear).map_err(|e| match e {
                smithay::backend::renderer::damage::Error::Rendering(e) => e,
                _ => GlesError::FramebufferBindingError,
            })?;
            result.damage.cloned().unwrap_or_default()
        };
        *drawn = true;
        let scene = scene.clone();
        let sigmas = THICKNESSES.map(|t| t.material(theme).sigma * self.scale as f32);
        if live.made != sigmas {
            live.made = sigmas;
            live.covered = Default::default();
        }
        let screen = Rectangle::from_size(self.size);
        for (i, t) in THICKNESSES.into_iter().enumerate() {
            let need: Vec<_> = wants.iter().filter(|w| w.thickness == t).filter_map(|w| inflate(w.reach, 2).intersection(screen)).collect();
            if need.is_empty() {
                live.covered[i].clear();
                continue;
            }
            if live.result[i].is_some() && !reblur_needed(&live.covered[i], &need, &damage, (sigmas[i] * 3.0).ceil() as i32) {
                // Only what's watched for changes stays good.
                live.covered[i] = need;
                continue;
            }
            let result = self.gaussian(renderer, &program, &scene, &live.levels, live.result[i].take(), sigmas[i], &need)?;
            live.result[i] = Some(result);
            live.covered[i] = need;
            self.live_generation.set(self.live_generation.get() + 1);
            tracing::debug!("live glass blurred ({t:?}), {} passes so far", self.passes.get());
        }
        Ok(())
    }

    /// Starts reading what is behind each pane whose backdrop is new to it.
    fn probe(&self, renderer: &mut GlesRenderer, live: &mut Live, wants: &[Want]) -> Result<(), GlesError> {
        live.read.retain(|id, _| wants.iter().any(|w| w.id == *id));
        for want in wants {
            let which = index_of(want.thickness);
            let (texture, generation) = match (&live.result[which], &self.blur) {
                (Some(t), _) => (t.clone(), self.live_generation.get()),
                (None, Some(b)) => match &b.result[which] {
                    Some(t) => (t.clone(), self.generation),
                    None => continue,
                },
                (None, None) => continue,
            };
            let Some(rect) = want.rect.intersection(Rectangle::from_size(self.size)) else { continue };
            if live.read.get(&want.id).is_some_and(|(r, g)| *g == generation && (r.size.w - rect.size.w).abs() + (r.size.h - rect.size.h).abs() < 24) {
                continue;
            }
            live.read.insert(want.id, (rect, generation));
            let mapping = probe_rect(renderer, &texture, self.size, rect)?;
            live.reading.push((want.id, mapping));
        }
        Ok(())
    }

    /// The contrast guard for the widget cards and bar pills behind the
    /// surface `key`: the least tint each of `rects` may have, as `need` sees
    /// its backdrop. Each is read once for every place it is in (give or take
    /// `slack` px of size, so a figure's width costs nothing) and every new
    /// wallpaper, a frame later and without
    /// waiting. Also true while another frame is needed: an answer is on its
    /// way or a tint still easing. Call outside a frame.
    #[allow(clippy::too_many_arguments)]
    pub fn guard_cards(&self, renderer: &mut GlesRenderer, key: &ObjectId, rects: &[Rectangle<i32, Physical>], theme: &Theme, dt: f64, need: Need, slack: i32) -> (Vec<f32>, bool) {
        let mut all = self.cards.borrow_mut();
        let mut old = all.remove(key).unwrap_or_default();
        let which = index_of(Thickness::Thin);
        let blurred = self.blur.as_ref().filter(|_| self.wants_backdrop()).and_then(|b| b.result[which].clone());
        let material = Thickness::Thin.material(theme);
        let mut floors = Vec::new();
        let mut busy = false;
        let mut cards = Vec::new();
        for &rect in rects {
            let was = same_card(&old.iter().map(|c| c.rect).collect::<Vec<_>>(), rect);
            let mut card = match was {
                Some(i) => old.swap_remove(i),
                None => Card { rect, read: None, reading: None, answered: false, target: 0.0, tint: Spring::at(0.0) },
            };
            card.rect = rect;
            if let Some(mapping) = card.reading.take() {
                match renderer.map_texture(&mapping) {
                    Ok(bytes) => {
                        let needed = need(&colours(bytes), &material, theme.dark, card.target > 0.0);
                        card.target = contrast::settle(card.target, needed);
                        // The first answer comes with the card: nothing to ease.
                        if !std::mem::replace(&mut card.answered, true) {
                            card.tint = Spring::at(card.target as f64);
                        }
                    }
                    Err(e) => tracing::debug!("glass readback: {e}"),
                }
            }
            busy |= card.tint.step(card.target as f64, OMEGA_TINT, dt.min(1.0 / 30.0), 0.004);
            if let (Some(texture), Some(on_screen)) = (&blurred, rect.intersection(Rectangle::from_size(self.size))) {
                let look = (material.tint_alpha.to_bits(), theme.dark);
                let same = card.read.is_some_and(|(r, g, l)| {
                    g == self.generation && l == look && (r.size.w - rect.size.w).abs() + (r.size.h - rect.size.h).abs() <= slack && (r.loc.x - rect.loc.x).abs() + (r.loc.y - rect.loc.y).abs() <= slack
                });
                if !same {
                    card.read = Some((rect, self.generation, look));
                    match probe_rect(renderer, texture, self.size, on_screen) {
                        Ok(mapping) => {
                            card.reading = Some(mapping);
                            busy = true;
                        }
                        Err(e) => tracing::debug!("glass probe: {e}"),
                    }
                }
            }
            floors.push(card.tint.x as f32);
            cards.push(card);
        }
        all.insert(key.clone(), cards);
        (floors, busy)
    }

    /// Forgets the panes of surfaces that are gone.
    pub fn retain_panes(&self, alive: impl Fn(&ObjectId) -> bool) {
        self.ids.borrow_mut().retain(|k, _| alive(&k.0));
        self.plain.borrow_mut().retain(|k, _| alive(&k.0));
        self.shadows.borrow_mut().retain(|k, _| alive(&k.0));
        self.cards.borrow_mut().retain(|k, _| alive(k));
    }

    /// Forgets the panels of `key` that have left the screen.
    pub fn retain_indices(&self, key: &ObjectId, alive: &[usize]) {
        let gone = |k: &ObjectId, i: usize| k == key && !alive.contains(&(i & !OLD_PANE));
        self.ids.borrow_mut().retain(|k, _| !gone(&k.0, k.1));
        self.plain.borrow_mut().retain(|k, _| !gone(&k.0, k.1));
        self.shadows.borrow_mut().retain(|k, _| !gone(&k.0, k.1));
    }

    /// Saves the wallpaper texture and each thickness's blur as PNGs in
    /// `dir`, to see what the panes are drawn from.
    pub fn dump(&self, renderer: &mut GlesRenderer, dir: &std::path::Path) -> Result<(), Box<dyn std::error::Error>> {
        std::fs::create_dir_all(dir)?;
        let mut textures: Vec<(&str, GlesTexture)> = Vec::new();
        if let Some((bg, _, _)) = &self.background {
            textures.push(("background", bg.clone()));
        }
        if let Some(b) = &self.blur {
            for (name, t) in ["thin", "regular", "thick"].into_iter().zip(&b.result) {
                textures.extend(t.clone().map(|t| (name, t)));
            }
        }
        for (name, tex) in textures {
            let size = tex.size();
            let mapping = renderer.copy_texture(&tex, Rectangle::from_size((size.w, size.h).into()), Fourcc::Abgr8888)?;
            let bytes = renderer.map_texture(&mapping)?.to_vec();
            crate::capture::save_png(bytes, size.w as u32, size.h as u32, &dir.join(format!("{name}.png")))?;
        }
        Ok(())
    }

    /// The element for a pane behind (or, for Part::Rim, over) the surface
    /// `key`; `index` tells a surface's pieces apart.
    ///
    /// Front first; two while the wallpaper fades (the new blur at its share
    /// over the old one).
    pub fn pane(&self, renderer: &mut GlesRenderer, key: &ObjectId, index: usize, pane: Pane, theme: &Theme) -> Vec<ForgeElement> {
        if pane.rect.size.w <= 0 || pane.rect.size.h <= 0 || self.size.w <= 0 {
            return Vec::new();
        }
        let material = pane.thickness.material(theme);
        let half = pane.rect.size.w.min(pane.rect.size.h) as f32 / 2.0;
        let pane = Pane { radii: pane.radii.map(|r| r.clamp(0.0, half)), ..pane };
        let which = index_of(pane.thickness);
        if self.look == Look::Plain {
            return self.plain(renderer, key, index, pane, &material).into_iter().collect();
        }
        if pane.live && self.blur_on && self.look == Look::Liquid {
            let live = self.live.borrow().result[which].clone();
            if let (Some(program), Some(texture)) = (&self.pane, live) {
                return vec![self.liquid(renderer, key, index, pane, &material, program.clone(), texture, true, self.live_generation.get())];
            }
        }
        let backdrop = if self.blur_on { self.blur.as_ref().and_then(|b| b.result[which].clone()) } else { None };
        let shaded = match self.shader() {
            Some(program) if !self.blur_on => self.blank.clone().map(|t| (program.clone(), t, false)),
            Some(program) => backdrop.map(|t| (program.clone(), t, true)),
            None => None,
        };
        match shaded {
            Some((program, texture, samples)) => {
                // A rim alone samples nothing: nothing to mix.
                let old = self.from.as_ref().filter(|_| samples && pane.part != Part::Rim);
                match old.and_then(|(t, generation)| Some((t[which].clone()?, *generation))) {
                    Some((from, generation)) => {
                        let new = Pane { alpha: pane.alpha * self.mix, ..pane };
                        vec![
                            self.liquid(renderer, key, index, new, &material, program.clone(), texture, samples, self.generation),
                            self.liquid(renderer, key, index | OLD_PANE, pane, &material, program, from, samples, generation),
                        ]
                    }
                    None => vec![self.liquid(renderer, key, index, pane, &material, program, texture, samples, self.generation)],
                }
            }
            None => self.plain(renderer, key, index, pane, &material).into_iter().collect(),
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn liquid(&self, renderer: &mut GlesRenderer, key: &ObjectId, index: usize, pane: Pane, m: &Material, program: GlesTexProgram, texture: GlesTexture, samples: bool, blurred: u64) -> ForgeElement {
        let scale = self.scale as f32;
        let rect = pane.rect;
        let (ow, oh) = (self.size.w as f64, self.size.h as f64);
        let at = rect.loc + self.shift.get();
        let uv = [(at.x as f64 / ow) as f32, (at.y as f64 / oh) as f32, (rect.size.w as f64 / ow) as f32, (rect.size.h as f64 / oh) as f32];
        let tsize = texture.size();
        let src: Rectangle<f64, Logical> = Rectangle::new(
            (at.x as f64 / ow * tsize.w as f64, at.y as f64 / oh * tsize.h as f64).into(),
            (rect.size.w as f64 / ow * tsize.w as f64, rect.size.h as f64 / oh * tsize.h as f64).into(),
        );
        let glow = pane.thickness.glow();
        // Without the blur the tint has to carry the text by itself.
        let tint_alpha = match (samples, self.look) {
            (false, _) => solid_alpha(m.tint_alpha),
            (true, Look::Frosted) => frosted_alpha(m.tint_alpha, pane.live),
            (true, _) => m.tint_alpha,
        }
        .max(pane.floor);
        let tint = if self.look == Look::Frosted && pane.live { solid_base(m.tint, m.darkness) } else { m.tint };
        let sheen = material::gradient_dir(material::SHEEN_ANGLE);
        let rim = material::gradient_dir(material::RIM_ANGLE);
        let strength = m.rim * pane.rim * if pane.focused { 1.0 } else { material::UNFOCUSED_RIM };
        let uniforms: Vec<(&str, [f32; 4])> = vec![
            ("uv_rect", uv),
            ("radius", pane.radii),
            ("tint", [tint[0], tint[1], tint[2], tint_alpha]),
            ("lens", [m.band * scale, m.bend * scale, scale, m.saturation]),
            ("glow", [glow.y * scale, glow.blur / 2.0 * scale, glow.spread * scale, glow.alpha]),
            ("sheen", [sheen.0, sheen.1, material::SHEEN[0].1, material::SHEEN[1].1]),
            ("rim_dir", [rim.0, rim.1, material::RIM_WIDTH * scale, strength]),
            ("rim_a", material::RIM.map(|s| s.1)),
            ("stops", [material::RIM[1].0, material::RIM[2].0, material::SHEEN[1].0, m.grain]),
            ("parts", [(pane.part != Part::Rim) as u8 as f32, (pane.part != Part::Body) as u8 as f32, samples as u8 as f32, m.darkness]),
        ];
        // A rim alone samples nothing, so a new blur doesn't change it.
        let generation = if samples && pane.part != Part::Rim { blurred } else { 0 };
        let id = self.id_for(key, index, pane.part, look(generation, &uniforms));
        if self.dump_to.is_some() && pane.part != Part::Rim {
            // For tools/glass-ref.py: where the panes are, when one moves.
            if self.dumped.borrow_mut().insert((key.clone(), index), rect) != Some(rect) {
                tracing::debug!("pane {:?} {} {} {} {} {}", pane.thickness, rect.loc.x, rect.loc.y, rect.size.w, rect.size.h, pane.radii[2]);
            }
        }
        let inner = TextureRenderElement::from_static_texture(
            id,
            renderer.context_id(),
            rect.loc.to_f64(),
            texture,
            1,
            Transform::Normal,
            Some(pane.alpha),
            Some(src),
            // Logical: the renderer scales it up again.
            Some(rect.size.to_f64().to_logical(self.scale).to_i32_round()),
            None,
            Kind::Unspecified,
        );
        let mut all: Vec<Uniform<'static>> = uniforms.into_iter().map(|(n, v)| Uniform::new(n, v)).collect();
        all.push(Uniform::new("size", [rect.size.w as f32, rect.size.h as f32]));
        all.push(Uniform::new("edge", [0.5 / tsize.w as f32, 0.5 / tsize.h as f32]));
        ForgeElement::Glass(Liquid { id: inner.id().clone(), inner: TextureShaderElement::new(inner, program, all) })
    }

    /// The id for a pane that looks like this.
    fn id_for(&self, key: &ObjectId, index: usize, part: Part, hash: u64) -> Id {
        let mut ids = self.ids.borrow_mut();
        let entry = ids.entry((key.clone(), index, part)).or_insert_with(|| (hash, Id::new()));
        if entry.0 != hash {
            *entry = (hash, Id::new());
        }
        entry.1.clone()
    }

    /// The plain pane: tinted, rounded, a faint rim; drawn on the CPU, so it
    /// needs no shader and no texture but its own.
    fn plain(&self, renderer: &mut GlesRenderer, key: &ObjectId, index: usize, pane: Pane, m: &Material) -> Option<ForgeElement> {
        if pane.part == Part::Rim {
            return None;
        }
        let (w, h) = (pane.rect.size.w, pane.rect.size.h);
        let opaque = self.look == Look::Plain;
        let alpha = if opaque { 1.0 } else { solid_alpha(m.tint_alpha).max(pane.floor) };
        let base = if opaque { solid_base(m.tint, m.darkness) } else { m.tint };
        let tint = Rgba(base[0], base[1], base[2], alpha);
        // Opaque light colour needs a dark edge to have one.
        let edge = if opaque && m.darkness < 0.5 { Rgba(0.08, 0.14, 0.20, (0.20 * pane.rim).min(1.0)) } else { Rgba(1.0, 1.0, 1.0, (0.22 * pane.rim).min(1.0)) };
        let mut hasher = DefaultHasher::new();
        (w, h, pane.radii.map(f32::to_bits), pane.rim.to_bits()).hash(&mut hasher);
        [tint.0, tint.1, tint.2, tint.3, edge.0, edge.3].map(f32::to_bits).hash(&mut hasher);
        let hash = hasher.finish();
        let mut plain = self.plain.borrow_mut();
        let entry = plain.entry((key.clone(), index, pane.part));
        let buffer = match entry {
            std::collections::hash_map::Entry::Occupied(e) if e.get().0 == hash => e.into_mut(),
            std::collections::hash_map::Entry::Occupied(mut e) => {
                e.insert((hash, plain_image(w, h, pane.radii, tint, edge)?));
                e.into_mut()
            }
            std::collections::hash_map::Entry::Vacant(e) => e.insert((hash, plain_image(w, h, pane.radii, tint, edge)?)),
        };
        let logical = pane.rect.size.to_f64().to_logical(self.scale).to_i32_round();
        MemoryRenderBufferRenderElement::from_buffer(renderer, pane.rect.loc.to_f64(), &buffer.1, Some(pane.alpha), None, Some(logical), Kind::Unspecified)
            .ok()
            .map(ForgeElement::Bar)
    }

    /// A window surface element with its corners rounded off; only the
    /// bottom ones when `top` is false.
    pub fn clip<E>(&self, inner: E, rect: Rectangle<i32, Physical>, radius: f32, top: bool, fb_height: i32) -> Result<Rounded<E>, E> {
        match &self.clip {
            Some(program) => Ok(Rounded { inner, program: program.clone(), rect, radius, top, fb_height }),
            None => Err(inner),
        }
    }

    pub fn can_clip(&self) -> bool {
        self.clip.is_some()
    }
}

fn index_of(t: Thickness) -> usize {
    match t {
        Thickness::Thin => 0,
        Thickness::Regular => 1,
        Thickness::Thick => 2,
    }
}

/// Marks the element ids of the panes showing the old blur.
const OLD_PANE: usize = 1 << 16;

/// `over` drawn onto `under` at `alpha` (two textures of one size).
fn draw_over(renderer: &mut GlesRenderer, under: &mut GlesTexture, over: &GlesTexture, alpha: f32) -> Result<(), GlesError> {
    let size = under.size();
    let whole: Rectangle<i32, Physical> = Rectangle::from_size((size.w, size.h).into());
    let src_size = over.size();
    let mut target = renderer.bind(under)?;
    let mut frame = renderer.render(&mut target, (size.w, size.h).into(), Transform::Normal)?;
    frame.render_texture_from_to(over, Rectangle::<f64, Buffer>::from_size((src_size.w as f64, src_size.h as f64).into()), whole, &[whole], &[], Transform::Normal, alpha, None, &[])?;
    let _sync = frame.finish()?;
    Ok(())
}

/// A new texture of `size`: `under` with `over` at `alpha` on it, both scaled
/// to cover. The wallpaper as it looks part of the way through a fade.
pub fn composite(renderer: &mut GlesRenderer, size: (i32, i32), under: &GlesTexture, over: &GlesTexture, alpha: f32) -> Result<GlesTexture, GlesError> {
    let mut dst: GlesTexture = renderer.create_buffer(Fourcc::Abgr8888, size.into())?;
    clamp_edges(renderer, &dst)?;
    let whole: Rectangle<i32, Physical> = Rectangle::from_size(size.into());
    let mut target = renderer.bind(&mut dst)?;
    let mut frame = renderer.render(&mut target, size.into(), Transform::Normal)?;
    for (tex, alpha) in [(under, 1.0), (over, alpha)] {
        let t = tex.size();
        let part = crate::wallpaper::cover((t.w, t.h), size);
        let src = Rectangle::<f64, Buffer>::new((part.loc.x, part.loc.y).into(), (part.size.w, part.size.h).into());
        frame.render_texture_from_to(tex, src, whole, &[whole], &[], Transform::Normal, alpha, None, &[])?;
    }
    let _sync = frame.finish()?;
    drop(target);
    Ok(dst)
}

/// The tint's opacity with no blur behind it.
fn solid_alpha(a: f32) -> f32 {
    (a + 0.45).min(0.94)
}

fn look(generation: u64, uniforms: &[(&str, [f32; 4])]) -> u64 {
    let mut h = DefaultHasher::new();
    generation.hash(&mut h);
    // Not uv_rect: where a pane is, the damage tracker sees for itself.
    for (name, v) in uniforms {
        if *name != "uv_rect" {
            v.map(f32::to_bits).hash(&mut h);
        }
    }
    h.finish()
}

fn plain_image(w: i32, h: i32, r: [f32; 4], tint: Rgba, edge: Rgba) -> Option<MemoryRenderBuffer> {
    let mut pixmap = Pixmap::new(w as u32, h as u32)?;
    let path = |inset: f32| {
        let (x0, y0, x1, y1) = (inset, inset, w as f32 - inset, h as f32 - inset);
        let [tl, tr, br, bl] = r.map(|v| (v - inset).max(0.0));
        let mut pb = PathBuilder::new();
        pb.move_to(x0 + tl, y0);
        pb.line_to(x1 - tr, y0);
        pb.quad_to(x1, y0, x1, y0 + tr);
        pb.line_to(x1, y1 - br);
        pb.quad_to(x1, y1, x1 - br, y1);
        pb.line_to(x0 + bl, y1);
        pb.quad_to(x0, y1, x0, y1 - bl);
        pb.line_to(x0, y0 + tl);
        pb.quad_to(x0, y0, x0 + tl, y0);
        pb.close();
        pb.finish()
    };
    pixmap.fill_path(&path(0.0)?, &crate::deco::paint(tint), FillRule::Winding, Tf::identity(), None);
    if edge.3 > 0.0 && w > 2 && h > 2 {
        pixmap.stroke_path(&path(0.65)?, &crate::deco::paint(edge), &Stroke { width: 1.3, ..Stroke::default() }, Tf::identity(), None);
    }
    Some(MemoryRenderBuffer::from_slice(pixmap.data(), Fourcc::Abgr8888, (w, h), 1, Transform::Normal, None))
}

fn clamp_edges(renderer: &mut GlesRenderer, tex: &GlesTexture) -> Result<(), GlesError> {
    let id = tex.tex_id();
    renderer.with_context(|gl| unsafe {
        gl.BindTexture(ffi::TEXTURE_2D, id);
        gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_WRAP_S, ffi::CLAMP_TO_EDGE as i32);
        gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_WRAP_T, ffi::CLAMP_TO_EDGE as i32);
        gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_MIN_FILTER, ffi::LINEAR as i32);
        gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_MAG_FILTER, ffi::LINEAR as i32);
        gl.BindTexture(ffi::TEXTURE_2D, 0);
    })
}

/// A texture to blur into: ten bits a channel where the GPU can (a wide
/// blur of a calm sky bands in eight), else eight.
fn target(renderer: &mut GlesRenderer, size: Size<i32, Physical>) -> Result<GlesTexture, GlesError> {
    let size = (size.w, size.h).into();
    let ten: Option<GlesTexture> = renderer.create_buffer(Fourcc::Abgr2101010, size).ok().and_then(|mut t: GlesTexture| {
        let drawable = renderer.bind(&mut t).is_ok();
        drawable.then_some(t)
    });
    let mut tex: GlesTexture = match ten {
        Some(t) => t,
        None => renderer.create_buffer(Fourcc::Abgr8888, size)?,
    };
    clamp_edges(renderer, &tex)?;
    // Fails here, not in the middle of a blur, if it can't be drawn into.
    renderer.bind(&mut tex)?;
    Ok(tex)
}

/// One pass: `src` drawn scaled to all of `dst`, through `program` if any,
/// only inside `rects` (of `dst`); the rest of `dst` is left as it was.
fn pass(renderer: &mut GlesRenderer, src: &GlesTexture, dst: &GlesTexture, program: Option<&GlesTexProgram>, uniforms: &[Uniform<'_>], rects: &[Rectangle<i32, Physical>]) -> Result<(), GlesError> {
    let mut dst = dst.clone();
    let size = dst.size();
    let src_size = src.size();
    let (kx, ky) = (src_size.w as f64 / size.w as f64, src_size.h as f64 / size.h as f64);
    let mut target = renderer.bind(&mut dst)?;
    let mut frame = renderer.render(&mut target, (size.w, size.h).into(), Transform::Normal)?;
    for rect in rects {
        // Damage and opaque regions are relative to the destination.
        let all = [Rectangle::from_size(rect.size)];
        frame.render_texture_from_to(
            src,
            Rectangle::<f64, Buffer>::new((rect.loc.x as f64 * kx, rect.loc.y as f64 * ky).into(), (rect.size.w as f64 * kx, rect.size.h as f64 * ky).into()),
            *rect,
            &all,
            // Opaque: nothing of what was there is blended back in.
            &all,
            Transform::Normal,
            1.0,
            program,
            uniforms,
        )?;
    }
    let _sync = frame.finish()?;
    Ok(())
}

/// A liquid pane. `TextureShaderElement` makes itself a new id every time,
/// which the damage tracker takes for a new element: every pane repainted
/// every frame, and the live blur under an open popup never at rest. This
/// keeps the pane's own id (`id_for`).
#[derive(Debug)]
pub struct Liquid {
    id: Id,
    inner: TextureShaderElement,
}

impl Element for Liquid {
    fn id(&self) -> &Id {
        &self.id
    }
    fn current_commit(&self) -> CommitCounter {
        self.inner.current_commit()
    }
    fn src(&self) -> Rectangle<f64, Buffer> {
        self.inner.src()
    }
    fn geometry(&self, scale: Scale<f64>) -> Rectangle<i32, Physical> {
        self.inner.geometry(scale)
    }
    fn location(&self, scale: Scale<f64>) -> Point<i32, Physical> {
        self.inner.location(scale)
    }
    fn transform(&self) -> Transform {
        self.inner.transform()
    }
    fn damage_since(&self, scale: Scale<f64>, commit: Option<CommitCounter>) -> DamageSet<i32, Physical> {
        self.inner.damage_since(scale, commit)
    }
    fn opaque_regions(&self, scale: Scale<f64>) -> OpaqueRegions<i32, Physical> {
        self.inner.opaque_regions(scale)
    }
    fn alpha(&self) -> f32 {
        self.inner.alpha()
    }
    fn kind(&self) -> Kind {
        self.inner.kind()
    }
}

impl RenderElement<GlesRenderer> for Liquid {
    fn draw(
        &self,
        frame: &mut GlesFrame<'_, '_>,
        src: Rectangle<f64, Buffer>,
        dst: Rectangle<i32, Physical>,
        damage: &[Rectangle<i32, Physical>],
        opaque_regions: &[Rectangle<i32, Physical>],
    ) -> Result<(), GlesError> {
        RenderElement::<GlesRenderer>::draw(&self.inner, frame, src, dst, damage, opaque_regions)
    }
}

/// A window's surface drawn through the corner-rounding shader.
#[derive(Debug)]
pub struct Rounded<E> {
    inner: E,
    program: GlesTexProgram,
    rect: Rectangle<i32, Physical>,
    radius: f32,
    top: bool,
    fb_height: i32,
}

impl<E: Element> Element for Rounded<E> {
    fn id(&self) -> &Id {
        self.inner.id()
    }
    fn current_commit(&self) -> CommitCounter {
        self.inner.current_commit()
    }
    fn src(&self) -> Rectangle<f64, Buffer> {
        self.inner.src()
    }
    fn geometry(&self, scale: Scale<f64>) -> Rectangle<i32, Physical> {
        self.inner.geometry(scale)
    }
    fn location(&self, scale: Scale<f64>) -> Point<i32, Physical> {
        self.inner.location(scale)
    }
    fn transform(&self) -> Transform {
        self.inner.transform()
    }
    fn damage_since(&self, scale: Scale<f64>, commit: Option<CommitCounter>) -> DamageSet<i32, Physical> {
        self.inner.damage_since(scale, commit)
    }
    /// Nothing is opaque any more: the corners are cut away.
    fn opaque_regions(&self, _scale: Scale<f64>) -> OpaqueRegions<i32, Physical> {
        OpaqueRegions::default()
    }
    fn alpha(&self) -> f32 {
        self.inner.alpha()
    }
    fn kind(&self) -> Kind {
        self.inner.kind()
    }
}

impl<E: RenderElement<GlesRenderer>> RenderElement<GlesRenderer> for Rounded<E> {
    fn draw(
        &self,
        frame: &mut GlesFrame<'_, '_>,
        src: Rectangle<f64, Buffer>,
        dst: Rectangle<i32, Physical>,
        damage: &[Rectangle<i32, Physical>],
        opaque_regions: &[Rectangle<i32, Physical>],
    ) -> Result<(), GlesError> {
        // The nested window's rows run bottom-up; textures' don't.
        let flip = frame.transformation() == Transform::Flipped180;
        frame.override_default_tex_program(
            self.program.clone(),
            vec![
                Uniform::new("rect", [self.rect.loc.x as f32, self.rect.loc.y as f32, self.rect.size.w as f32, self.rect.size.h as f32]),
                Uniform::new("radius", self.radius),
                Uniform::new("top", if self.top { 1.0f32 } else { 0.0 }),
                Uniform::new("fb_height", self.fb_height as f32),
                Uniform::new("flip", if flip { 1.0f32 } else { 0.0 }),
            ],
        );
        let result = self.inner.draw(frame, src, dst, damage, opaque_regions);
        frame.clear_tex_program_override();
        result
    }

    fn underlying_storage(&self, _renderer: &mut GlesRenderer) -> Option<UnderlyingStorage<'_>> {
        // Never handed to the display hardware as-is: it needs the shader.
        None
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_card_keeps_its_state_while_it_moves() {
        let r = |x, y| Rectangle::<i32, Physical>::new((x, y).into(), (200, 100).into());
        let old = [r(0, 0), r(400, 0)];
        assert_eq!(super::same_card(&old, r(390, 20)), Some(1));
        assert_eq!(super::same_card(&old, r(0, 0)), Some(0));
        assert_eq!(super::same_card(&old, r(900, 600)), None);
    }

    use super::*;

    fn r(x: i32, y: i32, w: i32, h: i32) -> Rectangle<i32, Physical> {
        Rectangle::new((x, y).into(), (w, h).into())
    }

    #[test]
    fn the_person_beats_the_tier_and_the_safe_start_beats_both() {
        let tier = Tier::parse(r#"{"tier":2,"chosen_by":"setup","look":"frosted"}"#);
        assert_eq!(chosen_look("", tier, false), Look::Frosted);
        assert_eq!(chosen_look("liquid", tier, false), Look::Liquid);
        assert_eq!(chosen_look("plain", tier, false), Look::Plain);
        assert_eq!(chosen_look("liquid", tier, true), Look::Plain);
        assert_eq!(chosen_look("nonsense", Tier::default(), false), Look::Liquid);
    }

    #[test]
    fn an_updated_computer_keeps_its_look_and_motion() {
        for text in [r#"{"tier":1,"chosen_by":"update","look":"frosted"}"#, "", "{", r#"{"tier":1}"#] {
            assert_eq!(Tier::parse(text), Tier::default(), "{text}");
        }
        assert!(Tier::parse(r#"{"tier":1,"chosen_by":"person","look":"frosted"}"#).short_motion);
    }

    /// Frosted and plain glass give text at least liquid glass's contrast,
    /// over whatever is behind.
    #[test]
    fn text_reads_as_well_without_liquid_glass() {
        for dark in [true, false] {
            let theme = Theme { dark, ..Theme::default() };
            // The worst backdrop: white under light text, black under dark.
            let worst = [if dark { 1.0 } else { 0.0 }; 3];
            for t in THICKNESSES {
                let m = t.material(&theme);
                for behind in [worst, [0.5; 3], [0.0, 0.4, 0.8], [0.9, 0.7, 0.3], [0.05, 0.08, 0.2]] {
                    let at = |a: f32| contrast::primary(behind, &m, a, dark);
                    let liquid = at(m.tint_alpha);
                    // Frosted is denser; that only helps where the backdrop
                    // is the trouble, so compare on those.
                    let frosted = at(frosted_alpha(m.tint_alpha, false));
                    assert!(frosted >= liquid.min(contrast::WANTED), "{t:?} {dark} {behind:?}: {frosted} < {liquid}");
                    assert!(at(1.0) >= contrast::WANTED, "{t:?} {dark}: plain {}", at(1.0));
                }
                // Popups over windows have no measured floor: they must do
                // on their own.
                let shaded = Material { tint: solid_base(m.tint, m.darkness), ..m };
                let popup = contrast::primary(worst, &shaded, frosted_alpha(m.tint_alpha, true), dark);
                assert!(popup >= contrast::WANTED, "{t:?} {dark}: popup {popup}");
            }
        }
    }

    #[test]
    fn reblur_only_for_what_touches_a_pane() {
        let pane = [r(600, 250, 680, 340)];
        // Never blurred, and unchanged since.
        assert!(reblur_needed(&[], &pane, &[], 60));
        assert!(!reblur_needed(&pane, &pane, &[], 60));
        // A caret or a clock elsewhere costs nothing.
        assert!(!reblur_needed(&pane, &pane, &[r(20, 20, 100, 40)], 60));
        // A change under it, or close enough to bleed in, does.
        assert!(reblur_needed(&pane, &pane, &[r(700, 300, 2, 2)], 60));
        assert!(reblur_needed(&pane, &pane, &[r(560, 300, 2, 2)], 60));
        // Grown past what was blurred: again. Shrunk: kept.
        assert!(reblur_needed(&pane, &[r(600, 250, 680, 400)], &[], 60));
        assert!(!reblur_needed(&pane, &[r(600, 250, 680, 90)], &[], 60));
        // Two panes, each covered by its own rect.
        let two = [r(0, 0, 100, 100), r(900, 900, 100, 100)];
        assert!(!reblur_needed(&two, &two, &[r(500, 500, 10, 10)], 60));
        assert!(reblur_needed(&two[..1], &two, &[], 60));
    }

    #[test]
    fn level_rects_stay_inside() {
        assert_eq!(at_level(r(5, 7, 10, 10), 2, (480, 270)), r(1, 1, 3, 4));
        assert_eq!(at_level(r(-100, -100, 5000, 5000), 2, (480, 270)), r(0, 0, 480, 270));
        assert_eq!(at_level(r(5000, 5000, 1, 1), 0, (1920, 1080)).loc, (1919, 1079).into());
    }
}
