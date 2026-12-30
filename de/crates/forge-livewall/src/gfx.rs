//! EGL (loaded at run time) and GL ES 3 through glow: one context for every
//! screen, a window surface per screen, and the shader program.
//!
//! A shader is GLSL ES 3.00 with `void mainImage(out vec4 c, in vec2 p)`
//! (as on Shadertoy) and these uniforms: `iTime` (seconds), `iResolution`
//! (pixels), `uAccent` (the theme's accent, 0-1) and `uDark` (1 in dark mode).
//! Shaders that follow the day also have `uHour`, `uSun` and `uMoon` (see
//! sky.rs and the README). A line `// forge: fps=20 scale=1.0` among the
//! first ten overrides the settings for that shader.
//! It draws into a texture at `scale` of the screen (0.1-2), which is scaled
//! to the screen with linear filtering: at 0.5 soft shaders look the same at
//! a quarter of the pixels, at 2 every screen pixel is the average of four.
//! canvas.rs has the sizes and the layer of slow parts.

use std::ffi::c_void;
use std::time::{Duration, Instant};

use glow::HasContext;
use khronos_egl as egl;

use crate::canvas::{self, Hints};
use crate::sky;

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
uniform float uHour;
uniform vec2 uSun;
uniform vec3 uMoon;
uniform sampler2D uLayerA;
uniform sampler2D uLayerB;
uniform float uLayerMix;
out vec4 forgeColour;
";

const FOOTER: &str = "
void main() {
    vec4 c = vec4(0.0);
    mainImage(c, gl_FragCoord.xy);
    forgeColour = FORGE_LAYER == 1 ? c : vec4(c.rgb, 1.0);
}";

/// A compiled shader and where its uniforms are (looked up once).
pub struct Program {
    id: glow::Program,
    time: Option<glow::UniformLocation>,
    resolution: Option<glow::UniformLocation>,
    accent: Option<glow::UniformLocation>,
    dark: Option<glow::UniformLocation>,
    hour: Option<glow::UniformLocation>,
    sun: Option<glow::UniformLocation>,
    moon: Option<glow::UniformLocation>,
    mix: Option<glow::UniformLocation>,
}

impl Program {
    /// Does it look at the time of day?
    pub fn uses_sky(&self) -> bool {
        self.hour.is_some() || self.sun.is_some() || self.moon.is_some()
    }
}

/// What a frame is drawn from.
#[derive(Debug, Clone, Copy)]
pub struct Inputs {
    pub time: f32,
    pub accent: [f32; 3],
    pub dark: bool,
    pub sky: sky::Uniforms,
}

/// A shader file, compiled.
pub struct Shader {
    pub frame: Program,
    pub layer: Option<Slow>,
    pub hints: Hints,
}

/// The pass that paints the layer (`FORGE_LAYER` 1).
pub struct Slow {
    pub program: Program,
    pub frames: u32,
    pub height: f32,
}

impl Shader {
    /// Does it look at the time of day?
    pub fn uses_sky(&self) -> bool {
        self.frame.uses_sky() || self.layer.as_ref().is_some_and(|l| l.program.uses_sky())
    }
}

/// A texture and the framebuffer that draws into it.
pub struct Target {
    pub fb: glow::Framebuffer,
    tex: glow::Texture,
    pub w: i32,
    pub h: i32,
}

impl Gfx {
    /// On the compositor's display, drawing to its windows.
    pub fn new(display_ptr: *mut c_void) -> Result<Gfx, String> {
        let egl = load()?;
        let display = unsafe { egl.get_display(display_ptr) }.ok_or("no EGL display")?;
        Self::on(egl, display, egl::WINDOW_BIT).map(|(g, _)| g)
    }

    /// With no window system at all (`--shot`): a GPU as an EGL device, else
    /// Mesa's surfaceless platform, else whatever the default display is.
    pub fn headless() -> Result<Gfx, String> {
        type QueryDevices = unsafe extern "system" fn(i32, *mut *mut c_void, *mut i32) -> u32;
        type PlatformDisplay = unsafe extern "system" fn(u32, *mut c_void, *const i32) -> *mut c_void;
        const DEVICE: u32 = 0x313F;
        const SURFACELESS: u32 = 0x31DD;

        let egl = load()?;
        let mut platforms: Vec<(u32, *mut c_void)> = Vec::new();
        let query = egl.get_proc_address("eglQueryDevicesEXT");
        if let Some(query) = query {
            let query: QueryDevices = unsafe { std::mem::transmute(query) };
            let mut devices = [std::ptr::null_mut(); 8];
            let mut n = 0;
            if unsafe { query(devices.len() as i32, devices.as_mut_ptr(), &mut n) } != 0 {
                platforms.extend(devices[..n.clamp(0, 8) as usize].iter().map(|d| (DEVICE, *d)));
            }
        }
        platforms.push((SURFACELESS, std::ptr::null_mut()));
        let get = egl.get_proc_address("eglGetPlatformDisplayEXT");
        let mut displays: Vec<egl::Display> = Vec::new();
        if let Some(get) = get {
            let get: PlatformDisplay = unsafe { std::mem::transmute(get) };
            for (platform, native) in platforms {
                let d = unsafe { get(platform, native, std::ptr::null()) };
                if !d.is_null() {
                    displays.push(unsafe { egl::Display::from_ptr(d) });
                }
            }
        }
        displays.extend(unsafe { egl.get_display(egl::DEFAULT_DISPLAY) });

        let mut why = String::from("no EGL display without a window system");
        let mut egl = egl;
        for display in displays {
            match Self::on(egl, display, egl::PBUFFER_BIT) {
                Ok((g, config)) => {
                    let surface = g
                        .egl
                        .create_pbuffer_surface(g.display, config, &[egl::WIDTH, 1, egl::HEIGHT, 1, egl::NONE])
                        .map_err(|e| format!("EGL pbuffer: {e}"))?;
                    g.egl.make_current(g.display, Some(surface), Some(surface), Some(g.context)).map_err(|e| e.to_string())?;
                    return Ok(g);
                }
                Err(e) => why = e,
            }
            egl = load()?;
        }
        Err(why)
    }

    fn on(egl: Egl, display: egl::Display, surface_bit: egl::Int) -> Result<(Gfx, egl::Config), String> {
        egl.initialize(display).map_err(|e| format!("EGL: {e}"))?;
        egl.bind_api(egl::OPENGL_ES_API).map_err(|e| e.to_string())?;
        let attribs = [
            egl::RED_SIZE, 8, egl::GREEN_SIZE, 8, egl::BLUE_SIZE, 8,
            egl::SURFACE_TYPE, surface_bit, egl::RENDERABLE_TYPE, egl::OPENGL_ES3_BIT, egl::NONE,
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
        Ok((Gfx { egl, display, config, context, gl, vao }, config))
    }

    /// Compiles a shader file: the frame's program, and the layer's if it
    /// asks for one.
    pub fn shader(&self, source: &str) -> Result<Shader, String> {
        let hints = canvas::hints(source);
        let layer = match hints.layer {
            Some(frames) => Some(Slow { program: self.program(source, 1)?, frames, height: hints.height.unwrap_or(1.0) }),
            None => None,
        };
        Ok(Shader { frame: self.program(source, 0)?, layer, hints })
    }

    fn program(&self, source: &str, slow: u8) -> Result<Program, String> {
        let gl = &self.gl;
        unsafe {
            let program = gl.create_program()?;
            for (kind, text) in [(glow::VERTEX_SHADER, VERTEX.to_string()), (glow::FRAGMENT_SHADER, format!("{HEADER}#define FORGE_LAYER {slow}\n{source}{FOOTER}"))] {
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
            let u = |n: &str| gl.get_uniform_location(program, n);
            // The layers are always on the first two texture units.
            gl.use_program(Some(program));
            gl.uniform_1_i32(u("uLayerA").as_ref(), 0);
            gl.uniform_1_i32(u("uLayerB").as_ref(), 1);
            Ok(Program {
                id: program,
                time: u("iTime"),
                resolution: u("iResolution"),
                accent: u("uAccent"),
                dark: u("uDark"),
                hour: u("uHour"),
                sun: u("uSun"),
                moon: u("uMoon"),
                mix: u("uLayerMix"),
            })
        }
    }

    /// Draws a program over the whole of `target`, or only over `rows`
    /// (first and how many). `layers`: A, B and the mix between them.
    pub fn draw(&self, p: &Program, target: &Target, i: &Inputs, layers: Option<(&Target, &Target, f32)>, rows: Option<(i32, i32)>) {
        let gl = &self.gl;
        unsafe {
            gl.bind_framebuffer(glow::FRAMEBUFFER, Some(target.fb));
            gl.viewport(0, 0, target.w, target.h);
            gl.use_program(Some(p.id));
            gl.uniform_1_f32(p.time.as_ref(), i.time);
            gl.uniform_2_f32(p.resolution.as_ref(), target.w as f32, target.h as f32);
            gl.uniform_3_f32(p.accent.as_ref(), i.accent[0], i.accent[1], i.accent[2]);
            gl.uniform_1_f32(p.dark.as_ref(), if i.dark { 1.0 } else { 0.0 });
            gl.uniform_1_f32(p.hour.as_ref(), i.sky.hour);
            gl.uniform_2_f32(p.sun.as_ref(), i.sky.sun[0], i.sky.sun[1]);
            gl.uniform_3_f32(p.moon.as_ref(), i.sky.moon[0], i.sky.moon[1], i.sky.moon[2]);
            gl.uniform_1_f32(p.mix.as_ref(), layers.map_or(0.0, |l| l.2));
            // Nothing bound while a layer is painted: one can't be read and
            // drawn to at once.
            for (unit, tex) in [(glow::TEXTURE1, layers.map(|l| l.1.tex)), (glow::TEXTURE0, layers.map(|l| l.0.tex))] {
                gl.active_texture(unit);
                gl.bind_texture(glow::TEXTURE_2D, tex);
            }
            if let Some((y, h)) = rows {
                gl.enable(glow::SCISSOR_TEST);
                gl.scissor(0, y, target.w, h);
            }
            gl.bind_vertex_array(Some(self.vao));
            gl.draw_arrays(glow::TRIANGLES, 0, 3);
            gl.disable(glow::SCISSOR_TEST);
        }
    }

    /// Sleeps until what has been drawn so far is finished (half a second at
    /// most, for a GPU that has stopped answering).
    pub fn wait_gpu(&self) {
        let gl = &self.gl;
        let began = Instant::now();
        unsafe {
            let Ok(fence) = gl.fence_sync(glow::SYNC_GPU_COMMANDS_COMPLETE, 0) else { return };
            gl.flush();
            while gl.get_sync_status(fence) != glow::SIGNALED && began.elapsed() < Duration::from_millis(500) {
                std::thread::sleep(Duration::from_millis(1));
            }
            gl.delete_sync(fence);
        }
    }

    /// A texture-backed framebuffer of w × h.
    pub fn target(&self, w: i32, h: i32) -> Result<Target, String> {
        let gl = &self.gl;
        unsafe {
            let tex = gl.create_texture()?;
            gl.bind_texture(glow::TEXTURE_2D, Some(tex));
            gl.tex_image_2d(glow::TEXTURE_2D, 0, glow::RGBA8 as i32, w, h, 0, glow::RGBA, glow::UNSIGNED_BYTE, glow::PixelUnpackData::Slice(None));
            gl.tex_parameter_i32(glow::TEXTURE_2D, glow::TEXTURE_MIN_FILTER, glow::LINEAR as i32);
            gl.tex_parameter_i32(glow::TEXTURE_2D, glow::TEXTURE_MAG_FILTER, glow::LINEAR as i32);
            gl.tex_parameter_i32(glow::TEXTURE_2D, glow::TEXTURE_WRAP_S, glow::CLAMP_TO_EDGE as i32);
            gl.tex_parameter_i32(glow::TEXTURE_2D, glow::TEXTURE_WRAP_T, glow::CLAMP_TO_EDGE as i32);
            let fb = gl.create_framebuffer()?;
            gl.bind_framebuffer(glow::FRAMEBUFFER, Some(fb));
            gl.framebuffer_texture_2d(glow::FRAMEBUFFER, glow::COLOR_ATTACHMENT0, glow::TEXTURE_2D, Some(tex), 0);
            if gl.check_framebuffer_status(glow::FRAMEBUFFER) != glow::FRAMEBUFFER_COMPLETE {
                return Err(format!("no {w}x{h} framebuffer"));
            }
            Ok(Target { fb, tex, w, h })
        }
    }

    pub fn free(&self, t: Target) {
        unsafe {
            self.gl.delete_framebuffer(t.fb);
            self.gl.delete_texture(t.tex);
        }
    }

    /// The widest and tallest a texture can be.
    pub fn limit(&self) -> i32 {
        unsafe { self.gl.get_parameter_i32(glow::MAX_TEXTURE_SIZE) }
    }

    /// Scales `from` onto `to` (None: the window) of w × h, smoothly. From
    /// twice the size, each pixel is the average of four.
    pub fn blit(&self, from: &Target, to: Option<glow::Framebuffer>, w: i32, h: i32) {
        let gl = &self.gl;
        unsafe {
            gl.bind_framebuffer(glow::READ_FRAMEBUFFER, Some(from.fb));
            gl.bind_framebuffer(glow::DRAW_FRAMEBUFFER, to);
            gl.blit_framebuffer(0, 0, from.w, from.h, 0, 0, w, h, glow::COLOR_BUFFER_BIT, glow::LINEAR);
            gl.bind_framebuffer(glow::FRAMEBUFFER, None);
        }
    }

    /// `from`'s pixels scaled to w × h, as `read` gives them.
    pub fn read_scaled(&self, from: &Target, w: i32, h: i32) -> Result<Vec<u8>, String> {
        if (w, h) == (from.w, from.h) {
            return Ok(self.read(Some(from.fb), w, h));
        }
        let small = self.target(w, h)?;
        self.blit(from, Some(small.fb), w, h);
        let px = self.read(Some(small.fb), w, h);
        self.free(small);
        Ok(px)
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

fn load() -> Result<Egl, String> {
    unsafe { Egl::load_required() }.map_err(|e| format!("libEGL: {e}"))
}
