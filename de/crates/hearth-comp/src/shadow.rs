//! The soft navy shadows under glass panes (floating windows, the panel's
//! pills), as CSS box-shadows: a rounded rectangle moved down, shrunk or
//! grown, blurred, and cut away beneath the pane so it never dims the glass.
//! One element per pane, kept and only changed when its numbers do, so a
//! still window's shadow causes no damage. Off with effects.shadows = false.

use smithay::{
    backend::renderer::{
        element::Kind,
        gles::{GlesPixelProgram, GlesRenderer, Uniform, UniformName, UniformType, element::PixelShaderElement},
    },
    utils::{Logical, Rectangle},
};

use crate::material::{self, Shadow, Thickness};

// Everything here is in logical pixels (what `size` is). The blur of the
// rounded box is exact across and four samples down (Evan Wallace's "fast
// rounded rectangle shadows"); the clamps keep a 16-bit path in range.
const SHADER: &str = r#"
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
uniform float alpha;
uniform vec2 size;
varying vec2 v_coords;
uniform float radius;
uniform vec4 pane;   // centre within the element, half size
uniform vec4 first;  // y, sigma, spread, alpha
uniform vec4 second;
uniform vec4 colour; // rgb, unused

vec2 erf2(vec2 x) {
    vec2 s = sign(x);
    vec2 a = min(abs(x), 3.0);
    vec2 t = 1.0 + (0.278393 + (0.230389 + 0.078108 * a * a) * a) * a;
    t *= t;
    return s - s / (t * t);
}

float across(float x, float y, float sigma, float r, vec2 b) {
    float delta = min(b.y - r - abs(y), 0.0);
    float curved = b.x - r + sqrt(max(0.0, r * r - delta * delta));
    vec2 i = 0.5 + 0.5 * erf2((x + vec2(-curved, curved)) * (0.70711 / sigma));
    return i.y - i.x;
}

float blurred(vec2 p, vec2 b, float r, float sigma) {
    float low = p.y - b.y;
    float high = p.y + b.y;
    float from = clamp(-3.0 * sigma, low, high);
    float to = clamp(3.0 * sigma, low, high);
    float step = (to - from) / 4.0;
    float y = from + step * 0.5;
    float sum = 0.0;
    for (int i = 0; i < 4; i++) {
        float u = y / sigma;
        sum += across(p.x, p.y - y, sigma, r, b) * exp(-0.5 * u * u) * (0.39894 / sigma) * step;
        y += step;
    }
    return clamp(sum, 0.0, 1.0);
}

float cast_one(vec2 p, vec4 s) {
    vec2 b = max(pane.zw + s.z, 0.5);
    float r = clamp(radius + s.z, 0.0, min(b.x, b.y));
    return s.w * blurred(p - vec2(0.0, s.x), b, r, max(s.y, 0.5));
}

void main() {
    vec2 p = v_coords * size - pane.xy;
    float r = clamp(radius, 0.0, min(pane.z, pane.w));
    vec2 q = abs(p) - pane.zw + r;
    float d = min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
    float outside = clamp(d + 0.5, 0.0, 1.0);
    float a = 0.0;
    if (outside > 0.0) {
        a = cast_one(p, first);
        if (second.w > 0.0) {
            a += cast_one(p, second) * (1.0 - a);
        }
    }
    gl_FragColor = vec4(colour.rgb, 1.0) * (a * outside * alpha);
}
"#;

pub fn compile(renderer: &mut GlesRenderer) -> Option<GlesPixelProgram> {
    let mut uniforms = vec![UniformName::new("radius", UniformType::_1f)];
    uniforms.extend(["pane", "first", "second", "colour"].map(|n| UniformName::new(n, UniformType::_4f)));
    renderer
        .compile_custom_pixel_shader(SHADER, &uniforms)
        .inspect_err(|e| tracing::warn!("no shadows (shader): {e}"))
        .ok()
}

/// A kept shadow element and the numbers it was made with.
pub struct Slot {
    element: PixelShaderElement,
    radius: f32,
    focused: bool,
    alpha: f32,
    thickness: Thickness,
    size: (i32, i32),
}

/// Where the shadow of a pane at `frame` is drawn.
fn area(frame: Rectangle<i32, Logical>, thickness: Thickness) -> Rectangle<i32, Logical> {
    let (side, top, bottom) = material::shadow_margins(&thickness.shadows());
    Rectangle::new((frame.loc.x - side, frame.loc.y - top).into(), (frame.size.w + 2 * side, frame.size.h + top + bottom).into())
}

/// The shadow of a pane at `frame` (logical, output-local), reusing `slot`.
pub fn element(
    slot: &mut Option<Slot>,
    shader: &GlesPixelProgram,
    frame: Rectangle<i32, Logical>,
    radius: f32,
    thickness: Thickness,
    focused: bool,
    alpha: f32,
) -> PixelShaderElement {
    let area = area(frame, thickness);
    let size = (frame.size.w, frame.size.h);
    let same = slot.as_ref().is_some_and(|s| {
        s.radius == radius && s.focused == focused && s.alpha == alpha && s.thickness == thickness && s.size == size
    });
    if let (true, Some(s)) = (same, slot.as_mut()) {
        // Moving only: resize() damages just when the area changed.
        s.element.resize(area, None);
        return s.element.clone();
    }
    let dim = if focused { 1.0 } else { material::UNFOCUSED_SHADOW };
    let [first, second] = thickness.shadows().map(|s: Shadow| [s.y, s.blur / 2.0, s.spread, s.alpha * dim]);
    let pane = [(frame.loc.x - area.loc.x) as f32 + frame.size.w as f32 / 2.0, (frame.loc.y - area.loc.y) as f32 + frame.size.h as f32 / 2.0, frame.size.w as f32 / 2.0, frame.size.h as f32 / 2.0];
    let c = material::SHADOW_COLOUR;
    let uniforms = vec![
        Uniform::new("radius", radius),
        Uniform::new("pane", pane),
        Uniform::new("first", first),
        Uniform::new("second", second),
        Uniform::new("colour", [c[0], c[1], c[2], 0.0]),
    ];
    let element = PixelShaderElement::new(shader.clone(), area, None, alpha, uniforms, Kind::Unspecified);
    *slot = Some(Slot { element: element.clone(), radius, focused, alpha, thickness, size });
    element
}
