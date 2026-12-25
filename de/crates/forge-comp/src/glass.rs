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
//! When the shader or the textures can't be made, a pane is a plain tinted
//! rounded rectangle drawn on the CPU: never black, never missing.

use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{
            Bind, Frame, ImportMem, Offscreen, Renderer, Texture, TextureFilter,
            damage::OutputDamageTracker,
            element::{
                Element, Id, Kind, RenderElement, UnderlyingStorage,
                memory::{MemoryRenderBuffer, MemoryRenderBufferRenderElement},
                texture::TextureRenderElement,
            },
            gles::{GlesError, GlesFrame, GlesRenderer, GlesTexProgram, GlesTexture, Uniform, UniformName, UniformType, element::TextureShaderElement, ffi},
            utils::{CommitCounter, DamageSet, OpaqueRegions},
        },
    },
    utils::{Buffer, Logical, Physical, Point, Rectangle, Scale, Size, Transform},
};
use tiny_skia::{FillRule, PathBuilder, Pixmap, Stroke, Transform as Tf};

use std::{
    cell::RefCell,
    collections::HashMap,
    hash::{DefaultHasher, Hash, Hasher},
};

use smithay::reexports::wayland_server::backend::ObjectId;

use crate::{
    material::{self, MAX_LEVELS, Material, THICKNESSES, Thickness},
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
uniform vec4 parts;   // body, rim, sample the backdrop, unused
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
    /// theme stay as they are.
    passes: u64,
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
            clip,
            blank,
            background: None,
            blur: None,
            generation: 0,
            from: None,
            fade: 0,
            mix: 1.0,
            passes: 0,
            ids: RefCell::default(),
            plain: RefCell::default(),
            shadows: RefCell::default(),
            size: Size::default(),
            scale: 1.0,
            blur_on: true,
            dump_to: std::env::var_os("FORGE_GLASS_DUMP").map(Into::into),
        }
    }

    pub fn blur_passes(&self) -> u64 {
        self.passes
    }

    /// Whether the glass can be drawn at all (else panes are plain and there
    /// is nothing to blur).
    pub fn wants_backdrop(&self) -> bool {
        self.blur_on && self.pane.is_some() && self.gauss.is_some()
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
        match fading {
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
            _ => {
                let mut levels = Vec::new();
                let mut s: Size<i32, Physical> = self.size;
                for _ in 0..=MAX_LEVELS {
                    levels.push((target(renderer, s)?, target(renderer, s)?));
                    s = (((s.w + 1) / 2).max(1), ((s.h + 1) / 2).max(1)).into();
                }
                Blur { levels, result: [None, None, None], made: sigmas }
            }
        };
        // The picture halved as often as the widest blur needs.
        let plans = sigmas.map(material::blur_plan);
        let deepest = plans.iter().map(|p| p.levels).max().unwrap_or(0);
        let mut small = vec![bg.clone()];
        for level in 1..=deepest {
            let dst = blur.levels[level].0.clone();
            pass(renderer, &small[level - 1], &dst, None, &[])?;
            self.passes += 1;
            small.push(dst);
        }
        for (i, plan) in plans.iter().enumerate() {
            let src = &small[plan.levels];
            let size = src.size();
            let scratch = blur.levels[plan.levels].1.clone();
            let result = match blur.result[i].take().filter(|t| t.size() == size) {
                Some(t) => t,
                None => target(renderer, (size.w, size.h).into())?,
            };
            let edge = [0.5 / size.w as f32, 0.5 / size.h as f32];
            let uniforms = |dir: [f32; 2]| [Uniform::new("dir", dir), Uniform::new("edge", edge), Uniform::new("sigma", plan.low_sigma)];
            pass(renderer, src, &scratch, Some(&program), &uniforms([1.0 / size.w as f32, 0.0]))?;
            pass(renderer, &scratch, &result, Some(&program), &uniforms([0.0, 1.0 / size.h as f32]))?;
            self.passes += 2;
            blur.result[i] = Some(result);
        }
        blur.made = sigmas;
        tracing::debug!("glass blurred: sigmas {sigmas:?} px, {} passes so far", self.passes);
        self.blur = Some(blur);
        Ok(())
    }

    /// Forgets the panes of surfaces that are gone.
    pub fn retain_panes(&self, alive: impl Fn(&ObjectId) -> bool) {
        self.ids.borrow_mut().retain(|k, _| alive(&k.0));
        self.plain.borrow_mut().retain(|k, _| alive(&k.0));
        self.shadows.borrow_mut().retain(|k, _| alive(&k.0));
    }

    /// Saves the wallpaper texture and each thickness's blur as PNGs in
    /// `dir`, to see what the panes are drawn from.
    pub fn dump(&self, renderer: &mut GlesRenderer, dir: &std::path::Path) -> Result<(), Box<dyn std::error::Error>> {
        use smithay::backend::renderer::ExportMem;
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
        let which = match pane.thickness {
            Thickness::Thin => 0,
            Thickness::Regular => 1,
            Thickness::Thick => 2,
        };
        let backdrop = if self.blur_on { self.blur.as_ref().and_then(|b| b.result[which].clone()) } else { None };
        let shaded = match &self.pane {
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
        let uv = [(rect.loc.x as f64 / ow) as f32, (rect.loc.y as f64 / oh) as f32, (rect.size.w as f64 / ow) as f32, (rect.size.h as f64 / oh) as f32];
        let tsize = texture.size();
        let src: Rectangle<f64, Logical> = Rectangle::new(
            (rect.loc.x as f64 / ow * tsize.w as f64, rect.loc.y as f64 / oh * tsize.h as f64).into(),
            (rect.size.w as f64 / ow * tsize.w as f64, rect.size.h as f64 / oh * tsize.h as f64).into(),
        );
        let glow = pane.thickness.glow();
        // Without the blur the tint has to carry the text by itself.
        let tint_alpha = if samples { m.tint_alpha } else { solid_alpha(m.tint_alpha) };
        let sheen = material::gradient_dir(material::SHEEN_ANGLE);
        let rim = material::gradient_dir(material::RIM_ANGLE);
        let strength = m.rim * pane.rim * if pane.focused { 1.0 } else { material::UNFOCUSED_RIM };
        let uniforms: Vec<(&str, [f32; 4])> = vec![
            ("uv_rect", uv),
            ("radius", pane.radii),
            ("tint", [m.tint[0], m.tint[1], m.tint[2], tint_alpha]),
            ("lens", [m.band * scale, m.bend * scale, scale, m.saturation]),
            ("glow", [glow.y * scale, glow.blur / 2.0 * scale, glow.spread * scale, glow.alpha]),
            ("sheen", [sheen.0, sheen.1, material::SHEEN[0].1, material::SHEEN[1].1]),
            ("rim_dir", [rim.0, rim.1, material::RIM_WIDTH * scale, strength]),
            ("rim_a", material::RIM.map(|s| s.1)),
            ("stops", [material::RIM[1].0, material::RIM[2].0, material::SHEEN[1].0, m.grain]),
            ("parts", [(pane.part != Part::Rim) as u8 as f32, (pane.part != Part::Body) as u8 as f32, samples as u8 as f32, 0.0]),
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
        ForgeElement::Glass(TextureShaderElement::new(inner, program, all))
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
        let tint = Rgba(m.tint[0], m.tint[1], m.tint[2], solid_alpha(m.tint_alpha));
        let mut hasher = DefaultHasher::new();
        (w, h, pane.radii.map(f32::to_bits), pane.rim.to_bits()).hash(&mut hasher);
        [tint.0, tint.1, tint.2, tint.3].map(f32::to_bits).hash(&mut hasher);
        let hash = hasher.finish();
        let mut plain = self.plain.borrow_mut();
        let entry = plain.entry((key.clone(), index, pane.part));
        let buffer = match entry {
            std::collections::hash_map::Entry::Occupied(e) if e.get().0 == hash => e.into_mut(),
            std::collections::hash_map::Entry::Occupied(mut e) => {
                e.insert((hash, plain_image(w, h, pane.radii, tint, pane.rim)?));
                e.into_mut()
            }
            std::collections::hash_map::Entry::Vacant(e) => e.insert((hash, plain_image(w, h, pane.radii, tint, pane.rim)?)),
        };
        let logical = pane.rect.size.to_f64().to_logical(self.scale).to_i32_round();
        MemoryRenderBufferRenderElement::from_buffer(renderer, pane.rect.loc.to_f64(), &buffer.1, Some(pane.alpha), None, Some(logical), Kind::Unspecified)
            .ok()
            .map(ForgeElement::Bar)
    }

    /// A window surface element with its corners rounded off; only the
    /// bottom ones when `top` is false.
    pub fn clip<E>(&self, inner: E, rect: Rectangle<i32, Physical>, radius: f32, top: bool, fb_height: i32, flip: bool) -> Result<Rounded<E>, E> {
        match &self.clip {
            Some(program) => Ok(Rounded { inner, program: program.clone(), rect, radius, top, fb_height, flip }),
            None => Err(inner),
        }
    }

    pub fn can_clip(&self) -> bool {
        self.clip.is_some()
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

fn plain_image(w: i32, h: i32, r: [f32; 4], tint: Rgba, rim: f32) -> Option<MemoryRenderBuffer> {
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
    if rim > 0.0 && w > 2 && h > 2 {
        let white = Rgba(1.0, 1.0, 1.0, (0.22 * rim).min(1.0));
        pixmap.stroke_path(&path(0.65)?, &crate::deco::paint(white), &Stroke { width: 1.3, ..Stroke::default() }, Tf::identity(), None);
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

/// One pass: `src` drawn into all of `dst`, through `program` if any.
fn pass(renderer: &mut GlesRenderer, src: &GlesTexture, dst: &GlesTexture, program: Option<&GlesTexProgram>, uniforms: &[Uniform<'_>]) -> Result<(), GlesError> {
    let mut dst = dst.clone();
    let size = dst.size();
    let dst_rect: Rectangle<i32, Physical> = Rectangle::from_size((size.w, size.h).into());
    let src_size = src.size();
    let mut target = renderer.bind(&mut dst)?;
    let mut frame = renderer.render(&mut target, (size.w, size.h).into(), Transform::Normal)?;
    frame.render_texture_from_to(
        src,
        Rectangle::<f64, Buffer>::from_size((src_size.w as f64, src_size.h as f64).into()),
        dst_rect,
        &[dst_rect],
        // Opaque: nothing of what was there is blended back in.
        &[dst_rect],
        Transform::Normal,
        1.0,
        program,
        uniforms,
    )?;
    let _sync = frame.finish()?;
    Ok(())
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
    flip: bool,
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
        frame.override_default_tex_program(
            self.program.clone(),
            vec![
                Uniform::new("rect", [self.rect.loc.x as f32, self.rect.loc.y as f32, self.rect.size.w as f32, self.rect.size.h as f32]),
                Uniform::new("radius", self.radius),
                Uniform::new("top", if self.top { 1.0f32 } else { 0.0 }),
                Uniform::new("fb_height", self.fb_height as f32),
                Uniform::new("flip", if self.flip { 1.0f32 } else { 0.0 }),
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
