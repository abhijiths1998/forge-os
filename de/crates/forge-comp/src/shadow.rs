//! Window shadows: a soft rounded-rectangle shadow drawn by a small pixel
//! shader behind each floating window (none for maximised, fullscreen or
//! tiled ones). One element per window, kept and only resized, so a still
//! window's shadow causes no damage. Off with effects.shadows = false.

use smithay::{
    backend::renderer::{
        element::Kind,
        gles::{GlesPixelProgram, GlesRenderer, Uniform, UniformName, UniformType, element::PixelShaderElement},
    },
    utils::{Logical, Rectangle},
};

const SHADER: &str = r#"
precision mediump float;
uniform float alpha;
uniform vec2 size;
varying vec2 v_coords;
uniform float radius;
uniform float spread;
uniform vec4 shadow;

float rbox(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

void main() {
    vec2 p = v_coords * size - size * 0.5;
    vec2 half_box = size * 0.5 - spread;
    float d = rbox(p, half_box, radius);
    float a = 1.0 - smoothstep(-spread * 0.35, spread, d);
    gl_FragColor = shadow * (a * a) * alpha;
}
"#;

/// How far the shadow reaches past the frame, and how far down it sits.
pub const SPREAD: i32 = 26;
pub const DROP: i32 = 8;

pub fn compile(renderer: &mut GlesRenderer) -> Option<GlesPixelProgram> {
    renderer
        .compile_custom_pixel_shader(
            SHADER,
            &[
                UniformName::new("radius", UniformType::_1f),
                UniformName::new("spread", UniformType::_1f),
                UniformName::new("shadow", UniformType::_4f),
            ],
        )
        .inspect_err(|e| tracing::warn!("no shadows (shader): {e}"))
        .ok()
}

/// The shadow for a frame (logical, output-local), reusing `slot`.
pub fn element(
    slot: &mut Option<PixelShaderElement>,
    shader: &GlesPixelProgram,
    frame: Rectangle<i32, Logical>,
    radius: f32,
    scale: f64,
    focused: bool,
    alpha: f32,
) -> PixelShaderElement {
    let area = Rectangle::new((frame.loc.x - SPREAD, frame.loc.y - SPREAD + DROP).into(), (frame.size.w + 2 * SPREAD, frame.size.h + 2 * SPREAD).into());
    let strength = if focused { 0.42 } else { 0.26 };
    let uniforms = vec![
        Uniform::new("radius", (radius as f64 * scale) as f32),
        Uniform::new("spread", (SPREAD as f64 * scale) as f32),
        Uniform::new("shadow", (0.0f32, 0.0f32, 0.0f32, strength)),
    ];
    match slot {
        Some(e) => {
            e.resize(area, None);
            e.update_uniforms(uniforms);
            let mut e = e.clone();
            if (alpha - 1.0).abs() > f32::EPSILON {
                e = PixelShaderElement::new(shader.clone(), area, None, alpha, e_uniforms(focused, radius, scale), Kind::Unspecified);
            }
            e
        }
        None => {
            let e = PixelShaderElement::new(shader.clone(), area, None, alpha, uniforms, Kind::Unspecified);
            *slot = Some(e.clone());
            e
        }
    }
}

fn e_uniforms(focused: bool, radius: f32, scale: f64) -> Vec<Uniform<'static>> {
    let strength = if focused { 0.42 } else { 0.26 };
    vec![
        Uniform::new("radius", (radius as f64 * scale) as f32),
        Uniform::new("spread", (SPREAD as f64 * scale) as f32),
        Uniform::new("shadow", (0.0f32, 0.0f32, 0.0f32, strength)),
    ]
}
