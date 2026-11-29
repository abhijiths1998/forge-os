//! EGL (loaded at run time) and GL ES 3 through glow: one context for every
//! screen, a window surface per screen, and the shader program.
//!
//! A shader is GLSL ES 3.00 with `void mainImage(out vec4 c, in vec2 p)`
//! (as on Shadertoy) and these uniforms: `iTime` (seconds), `iResolution`
//! (pixels), `uAccent` (the theme's accent, 0-1) and `uDark` (1 in dark mode).
//! It draws into a texture at `scale` of the screen, which is stretched to
//! the screen with linear filtering: soft shaders look the same at a quarter
//! of the pixels.

use std::ffi::c_void;

use glow::HasContext;
use khronos_egl as egl;

pub type Egl = egl::DynamicInstance<egl::EGL1_4>;

pub struct Gfx {
    pub egl: Egl,
    pub display: egl::Display,
    pub config: egl::Config,
    pub context: egl::Context,
    pub gl: glow::Context,
    vao: glow::VertexArray,
}

const VERTEX: &str = "#version 300 es
void main() {
    vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}";

const HEADER: &str = "#version 300 es
precision highp float;
uniform float iTime;
uniform vec2 iResolution;
uniform vec3 uAccent;
uniform float uDark;
out vec4 forgeColour;
";

const FOOTER: &str = "
void main() {
    vec4 c = vec4(0.0);
    mainImage(c, gl_FragCoord.xy);
    forgeColour = vec4(c.rgb, 1.0);
}";

impl Gfx {
    pub fn new(display_ptr: *mut c_void) -> Result<Gfx, String> {
        let egl = unsafe { Egl::load_required() }.map_err(|e| format!("libEGL: {e}"))?;
        let display = unsafe { egl.get_display(display_ptr) }.ok_or("no EGL display")?;
        egl.initialize(display).map_err(|e| format!("EGL: {e}"))?;
        egl.bind_api(egl::OPENGL_ES_API).map_err(|e| e.to_string())?;
        let attribs = [
            egl::RED_SIZE, 8, egl::GREEN_SIZE, 8, egl::BLUE_SIZE, 8,
            egl::SURFACE_TYPE, egl::WINDOW_BIT, egl::RENDERABLE_TYPE, egl::OPENGL_ES3_BIT, egl::NONE,
        ];
        let config = egl.choose_first_config(display, &attribs).map_err(|e| e.to_string())?.ok_or("no EGL config for GL ES 3")?;
        let context = egl
            .create_context(display, config, None, &[egl::CONTEXT_MAJOR_VERSION, 3, egl::NONE])
            .map_err(|e| format!("GL ES 3 context: {e}"))?;
        egl.make_current(display, None, None, Some(context)).map_err(|e| e.to_string())?;
        let gl = unsafe {
            glow::Context::from_loader_function_cstr(|name| {
                egl.get_proc_address(name.to_str().unwrap_or("")).map(|f| f as *const c_void).unwrap_or(std::ptr::null())
            })
        };
        let vao = unsafe { gl.create_vertex_array() }?;
        Ok(Gfx { egl, display, config, context, gl, vao })
    }

    /// Compiles a shader file's text into a program.
    pub fn program(&self, source: &str) -> Result<glow::Program, String> {
        let gl = &self.gl;
        unsafe {
            let program = gl.create_program()?;
            for (kind, text) in [(glow::VERTEX_SHADER, VERTEX.to_string()), (glow::FRAGMENT_SHADER, format!("{HEADER}{source}{FOOTER}"))] {
                let s = gl.create_shader(kind)?;
                gl.shader_source(s, &text);
                gl.compile_shader(s);
                if !gl.get_shader_compile_status(s) {
                    return Err(format!("shader: {}", gl.get_shader_info_log(s)));
                }
                gl.attach_shader(program, s);
            }
            gl.link_program(program);
            if !gl.get_program_link_status(program) {
                return Err(format!("shader: {}", gl.get_program_info_log(program)));
            }
            Ok(program)
        }
    }

    /// Draws the shader into `target` (w × h): a texture's framebuffer.
    pub fn draw(&self, program: glow::Program, target: Option<glow::Framebuffer>, w: i32, h: i32, time: f32, accent: [f32; 3], dark: bool) {
        let gl = &self.gl;
        unsafe {
            gl.bind_framebuffer(glow::FRAMEBUFFER, target);
            gl.viewport(0, 0, w, h);
            gl.use_program(Some(program));
            let u = |n: &str| gl.get_uniform_location(program, n);
            gl.uniform_1_f32(u("iTime").as_ref(), time);
            gl.uniform_2_f32(u("iResolution").as_ref(), w as f32, h as f32);
            gl.uniform_3_f32(u("uAccent").as_ref(), accent[0], accent[1], accent[2]);
            gl.uniform_1_f32(u("uDark").as_ref(), if dark { 1.0 } else { 0.0 });
            gl.bind_vertex_array(Some(self.vao));
            gl.draw_arrays(glow::TRIANGLES, 0, 3);
        }
    }

    /// A texture-backed framebuffer of w × h.
    pub fn target(&self, w: i32, h: i32) -> Result<(glow::Framebuffer, glow::Texture), String> {
        let gl = &self.gl;
        unsafe {
            let tex = gl.create_texture()?;
            gl.bind_texture(glow::TEXTURE_2D, Some(tex));
            gl.tex_image_2d(glow::TEXTURE_2D, 0, glow::RGBA8 as i32, w, h, 0, glow::RGBA, glow::UNSIGNED_BYTE, glow::PixelUnpackData::Slice(None));
            gl.tex_parameter_i32(glow::TEXTURE_2D, glow::TEXTURE_MIN_FILTER, glow::LINEAR as i32);
            gl.tex_parameter_i32(glow::TEXTURE_2D, glow::TEXTURE_MAG_FILTER, glow::LINEAR as i32);
            let fb = gl.create_framebuffer()?;
            gl.bind_framebuffer(glow::FRAMEBUFFER, Some(fb));
            gl.framebuffer_texture_2d(glow::FRAMEBUFFER, glow::COLOR_ATTACHMENT0, glow::TEXTURE_2D, Some(tex), 0);
            Ok((fb, tex))
        }
    }

    /// Stretches `from` (fw × fh) over the window (w × h), smoothly.
    pub fn blit(&self, from: glow::Framebuffer, fw: i32, fh: i32, w: i32, h: i32) {
        let gl = &self.gl;
        unsafe {
            gl.bind_framebuffer(glow::READ_FRAMEBUFFER, Some(from));
            gl.bind_framebuffer(glow::DRAW_FRAMEBUFFER, None);
            gl.blit_framebuffer(0, 0, fw, fh, 0, 0, w, h, glow::COLOR_BUFFER_BIT, glow::LINEAR);
            gl.bind_framebuffer(glow::FRAMEBUFFER, None);
        }
    }

    /// The pixels of the bound read framebuffer, top row first (RGBA).
    pub fn read(&self, fb: Option<glow::Framebuffer>, w: i32, h: i32) -> Vec<u8> {
        let gl = &self.gl;
        let mut px = vec![0u8; (w * h * 4) as usize];
        unsafe {
            gl.bind_framebuffer(glow::READ_FRAMEBUFFER, fb);
            gl.read_pixels(0, 0, w, h, glow::RGBA, glow::UNSIGNED_BYTE, glow::PixelPackData::Slice(Some(&mut px)));
        }
        let row = (w * 4) as usize;
        let mut flipped = Vec::with_capacity(px.len());
        for r in px.chunks(row).rev() {
            flipped.extend_from_slice(r);
        }
        flipped
    }
}
