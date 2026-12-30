//! The drawing test: a 1280x720 picture nobody sees, filled a few times by a
//! shader that reads a texture sixteen times a pixel (what a pane of glass
//! costs, roughly), on the GPU the desktop draws on. EGL and GLES are loaded
//! when the test runs, so the program starts without them.

use std::{
    ffi::{CStr, c_char, c_void},
    fs::OpenOptions,
    os::fd::AsRawFd,
    ptr::{null, null_mut},
    time::{Duration, Instant},
};

use libloading::{Library, Symbol};

use crate::Draw;

const WIDTH: i32 = 1280;
const HEIGHT: i32 = 720;

type Ptr = *mut c_void;

const VERTEX: &[u8] = b"attribute vec2 at; varying vec2 v; void main() { v = at * 0.5 + 0.5; gl_Position = vec4(at, 0.0, 1.0); }\0";
const FRAGMENT: &[u8] = b"precision mediump float; uniform sampler2D tex; uniform float shift; varying vec2 v;
void main() {
  vec3 sum = vec3(0.0);
  for (int i = 0; i < 16; i++) {
    float f = float(i);
    sum += texture2D(tex, v + vec2(f * 0.003 + shift, f * 0.002)).rgb;
  }
  gl_FragColor = vec4(sum / 16.0, 1.0);
}\0";

/// A function from a library, by its C name.
///
/// # Safety
/// `T` must be the function's type.
unsafe fn f<'a, T>(lib: &'a Library, name: &str) -> Result<Symbol<'a, T>, String> {
    unsafe { lib.get(name.as_bytes()) }.map_err(|e| format!("{name}: {e}"))
}

/// The display the desktop would draw on: GBM on the boot GPU's render node,
/// else Mesa's surfaceless one.
unsafe fn display(egl: &Library, node: Option<&str>) -> Result<Ptr, String> {
    unsafe {
        let get: Symbol<unsafe extern "C" fn(u32, Ptr, *const isize) -> Ptr> = f(egl, "eglGetPlatformDisplay")?;
        let init: Symbol<unsafe extern "C" fn(Ptr, *mut i32, *mut i32) -> u32> = f(egl, "eglInitialize")?;
        if let Some(node) = node {
            if let Ok(file) = OpenOptions::new().read(true).write(true).open(node) {
                if let Ok(gbm) = Library::new("libgbm.so.1") {
                    let create: Symbol<unsafe extern "C" fn(i32) -> Ptr> = f(&gbm, "gbm_create_device")?;
                    let device = create(file.as_raw_fd());
                    // Kept open until the process ends.
                    std::mem::forget(file);
                    std::mem::forget(gbm);
                    if !device.is_null() {
                        let display = get(0x31D7, device, null());
                        if !display.is_null() && init(display, null_mut(), null_mut()) != 0 {
                            return Ok(display);
                        }
                    }
                }
            }
        }
        let display = get(0x31DD, null_mut(), null());
        if !display.is_null() && init(display, null_mut(), null_mut()) != 0 {
            return Ok(display);
        }
        Err("no EGL display".into())
    }
}

/// The render node of the GPU the firmware lit.
fn boot_node() -> Option<String> {
    let mut nodes: Vec<_> = std::fs::read_dir("/sys/class/drm").ok()?.filter_map(|e| e.ok()?.file_name().into_string().ok()).filter(|n| n.starts_with("renderD")).collect();
    nodes.sort();
    let boot = nodes.iter().find(|n| std::fs::read_to_string(format!("/sys/class/drm/{n}/device/boot_vga")).is_ok_and(|v| v.trim() == "1"));
    boot.or(nodes.first()).map(|n| format!("/dev/dri/{n}"))
}

/// Run by `forge-tier draw-test`, in a process of its own.
pub fn run() -> Result<Draw, String> {
    // SAFETY: the types below are those of EGL 1.5 and GLES 2; the library
    // handles outlive every call, and the process ends right after.
    unsafe {
        let egl = Library::new("libEGL.so.1").map_err(|e| e.to_string())?;
        let gl = Library::new("libGLESv2.so.2").map_err(|e| e.to_string())?;
        let display = display(&egl, boot_node().as_deref())?;

        let bind_api: Symbol<unsafe extern "C" fn(u32) -> u32> = f(&egl, "eglBindAPI")?;
        let choose: Symbol<unsafe extern "C" fn(Ptr, *const i32, *mut Ptr, i32, *mut i32) -> u32> = f(&egl, "eglChooseConfig")?;
        let create: Symbol<unsafe extern "C" fn(Ptr, Ptr, Ptr, *const i32) -> Ptr> = f(&egl, "eglCreateContext")?;
        let current: Symbol<unsafe extern "C" fn(Ptr, Ptr, Ptr, Ptr) -> u32> = f(&egl, "eglMakeCurrent")?;
        bind_api(0x30A0);
        // Any config for GLES 2; no surface is made (surfaceless context).
        let wanted = [0x3040, 0x0004, 0x3033, 0, 0x3038];
        let (mut config, mut count) = (null_mut(), 0);
        if choose(display, wanted.as_ptr(), &mut config, 1, &mut count) == 0 || count == 0 {
            return Err("no EGL config".into());
        }
        let version = [0x3098, 2, 0x3038];
        let context = create(display, config, null_mut(), version.as_ptr());
        if context.is_null() || current(display, null_mut(), null_mut(), context) == 0 {
            return Err("no GLES context".into());
        }

        let string: Symbol<unsafe extern "C" fn(u32) -> *const c_char> = f(&gl, "glGetString")?;
        let renderer = string(0x1F01);
        if renderer.is_null() {
            return Err("no renderer".into());
        }
        let renderer = CStr::from_ptr(renderer).to_string_lossy().into_owned();

        let gen_textures: Symbol<unsafe extern "C" fn(i32, *mut u32)> = f(&gl, "glGenTextures")?;
        let bind_texture: Symbol<unsafe extern "C" fn(u32, u32)> = f(&gl, "glBindTexture")?;
        let image: Symbol<unsafe extern "C" fn(u32, i32, i32, i32, i32, i32, u32, u32, *const c_void)> = f(&gl, "glTexImage2D")?;
        let parameter: Symbol<unsafe extern "C" fn(u32, u32, i32)> = f(&gl, "glTexParameteri")?;
        let gen_fbo: Symbol<unsafe extern "C" fn(i32, *mut u32)> = f(&gl, "glGenFramebuffers")?;
        let bind_fbo: Symbol<unsafe extern "C" fn(u32, u32)> = f(&gl, "glBindFramebuffer")?;
        let attach: Symbol<unsafe extern "C" fn(u32, u32, u32, u32, i32)> = f(&gl, "glFramebufferTexture2D")?;
        let status: Symbol<unsafe extern "C" fn(u32) -> u32> = f(&gl, "glCheckFramebufferStatus")?;
        let texture = |w: i32, h: i32, pixels: *const c_void| {
            let mut id = 0;
            gen_textures(1, &mut id);
            bind_texture(0x0DE1, id);
            image(0x0DE1, 0, 0x1908, w, h, 0, 0x1908, 0x1401, pixels);
            // Linear, clamped.
            for (name, value) in [(0x2801, 0x2601), (0x2800, 0x2601), (0x2802, 0x812F), (0x2803, 0x812F)] {
                parameter(0x0DE1, name, value);
            }
            id
        };
        let target = texture(WIDTH, HEIGHT, null());
        let mut fbo = 0;
        gen_fbo(1, &mut fbo);
        bind_fbo(0x8D40, fbo);
        attach(0x8D40, 0x8CE0, 0x0DE1, target, 0);
        if status(0x8D40) != 0x8CD5 {
            return Err("no framebuffer".into());
        }
        let noise: Vec<u8> = (0..256 * 256 * 4u32).map(|i| (i.wrapping_mul(2654435761) >> 24) as u8).collect();
        texture(256, 256, noise.as_ptr().cast());

        let shader: Symbol<unsafe extern "C" fn(u32) -> u32> = f(&gl, "glCreateShader")?;
        let source: Symbol<unsafe extern "C" fn(u32, i32, *const *const u8, *const i32)> = f(&gl, "glShaderSource")?;
        let compile: Symbol<unsafe extern "C" fn(u32)> = f(&gl, "glCompileShader")?;
        let program: Symbol<unsafe extern "C" fn() -> u32> = f(&gl, "glCreateProgram")?;
        let attach_shader: Symbol<unsafe extern "C" fn(u32, u32)> = f(&gl, "glAttachShader")?;
        let location: Symbol<unsafe extern "C" fn(u32, u32, *const u8)> = f(&gl, "glBindAttribLocation")?;
        let link: Symbol<unsafe extern "C" fn(u32)> = f(&gl, "glLinkProgram")?;
        let linked: Symbol<unsafe extern "C" fn(u32, u32, *mut i32)> = f(&gl, "glGetProgramiv")?;
        let use_program: Symbol<unsafe extern "C" fn(u32)> = f(&gl, "glUseProgram")?;
        let id = program();
        for (kind, text) in [(0x8B31, VERTEX), (0x8B30, FRAGMENT)] {
            let s = shader(kind);
            source(s, 1, &text.as_ptr(), null());
            compile(s);
            attach_shader(id, s);
        }
        location(id, 0, b"at\0".as_ptr());
        link(id);
        let mut ok = 0;
        linked(id, 0x8B82, &mut ok);
        if ok == 0 {
            return Err("the shader did not build".into());
        }
        use_program(id);

        let uniform: Symbol<unsafe extern "C" fn(u32, *const u8) -> i32> = f(&gl, "glGetUniformLocation")?;
        let set: Symbol<unsafe extern "C" fn(i32, f32)> = f(&gl, "glUniform1f")?;
        let pointer: Symbol<unsafe extern "C" fn(u32, i32, u32, u8, i32, *const c_void)> = f(&gl, "glVertexAttribPointer")?;
        let enable: Symbol<unsafe extern "C" fn(u32)> = f(&gl, "glEnableVertexAttribArray")?;
        let viewport: Symbol<unsafe extern "C" fn(i32, i32, i32, i32)> = f(&gl, "glViewport")?;
        let draw: Symbol<unsafe extern "C" fn(u32, i32, i32)> = f(&gl, "glDrawArrays")?;
        let read: Symbol<unsafe extern "C" fn(i32, i32, i32, i32, u32, u32, *mut c_void)> = f(&gl, "glReadPixels")?;
        let corners: [f32; 8] = [-1.0, -1.0, 1.0, -1.0, -1.0, 1.0, 1.0, 1.0];
        pointer(0, 2, 0x1406, 0, 0, corners.as_ptr().cast());
        enable(0);
        viewport(0, 0, WIDTH, HEIGHT);
        let shift = uniform(id, b"shift\0".as_ptr());
        // Reading one pixel back waits for the drawing to be done.
        let mut pixel = [0u8; 4];
        let mut pass = |i: u32| {
            set(shift, i as f32 * 0.001);
            draw(0x0005, 0, 4);
            read(0, 0, 1, 1, 0x1908, 0x1401, pixel.as_mut_ptr().cast());
        };
        // The first pays for building the shader.
        pass(0);
        let mut times = Vec::new();
        let all = Instant::now();
        for i in 1..=30 {
            let start = Instant::now();
            pass(i);
            times.push(start.elapsed().as_secs_f32() * 1000.0);
            if all.elapsed() > Duration::from_millis(600) && times.len() >= 3 {
                break;
            }
        }
        times.sort_by(f32::total_cmp);
        Ok(Draw { software: software(&renderer), ms: times[times.len() / 2], renderer })
    }
}

/// Renderers that are the processor under another name.
pub fn software(renderer: &str) -> bool {
    let r = renderer.to_ascii_lowercase();
    ["llvmpipe", "softpipe", "swrast", "swiftshader", "software"].iter().any(|n| r.contains(n))
}
