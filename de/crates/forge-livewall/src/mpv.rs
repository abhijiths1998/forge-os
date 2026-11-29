//! Video through libmpv's render API, loaded when a video is asked for (so
//! forge-livewall needs mpv only for videos). Muted, looping, no on-screen
//! display, hardware decoding where the GPU has it (NVDEC, VA-API).

use std::ffi::{CString, c_char, c_int, c_void};

use libloading::Library;

#[repr(C)]
struct Param {
    kind: c_int,
    data: *mut c_void,
}

#[repr(C)]
struct GlInit {
    get_proc_address: extern "C" fn(*mut c_void, *const c_char) -> *mut c_void,
    ctx: *mut c_void,
}

#[repr(C)]
struct GlFbo {
    fbo: c_int,
    w: c_int,
    h: c_int,
    internal_format: c_int,
}

const API_TYPE: c_int = 1;
const OPENGL_INIT_PARAMS: c_int = 2;
const OPENGL_FBO: c_int = 3;
const FLIP_Y: c_int = 4;

type Create = unsafe extern "C" fn() -> *mut c_void;
type SetOption = unsafe extern "C" fn(*mut c_void, *const c_char, *const c_char) -> c_int;
type Initialize = unsafe extern "C" fn(*mut c_void) -> c_int;
type Command = unsafe extern "C" fn(*mut c_void, *mut *const c_char) -> c_int;
type RenderCreate = unsafe extern "C" fn(*mut *mut c_void, *mut c_void, *mut Param) -> c_int;
type Render = unsafe extern "C" fn(*mut c_void, *mut Param) -> c_int;

pub struct Mpv {
    _lib: Library,
    render: Render,
    ctx: *mut c_void,
}

/// The GL loader mpv calls: `ctx` is the EGL instance.
extern "C" fn proc_address(ctx: *mut c_void, name: *const c_char) -> *mut c_void {
    let egl = unsafe { &*(ctx as *const crate::gfx::Egl) };
    let name = unsafe { std::ffi::CStr::from_ptr(name) }.to_str().unwrap_or("");
    egl.get_proc_address(name).map(|f| f as *mut c_void).unwrap_or(std::ptr::null_mut())
}

impl Mpv {
    /// Starts playing `file` (the GL context must be current). `egl` must
    /// outlive this.
    pub fn new(file: &str, egl: &crate::gfx::Egl) -> Result<Mpv, String> {
        let lib = unsafe { Library::new("libmpv.so.2") }.map_err(|_| "videos need mpv (libmpv.so.2): sudo pacman -S mpv".to_string())?;
        unsafe {
            let sym = |n: &[u8]| lib.get::<*const c_void>(n).map(|s| *s).map_err(|e| e.to_string());
            let create: Create = std::mem::transmute(sym(b"mpv_create\0")?);
            let set: SetOption = std::mem::transmute(sym(b"mpv_set_option_string\0")?);
            let init: Initialize = std::mem::transmute(sym(b"mpv_initialize\0")?);
            let command: Command = std::mem::transmute(sym(b"mpv_command\0")?);
            let render_create: RenderCreate = std::mem::transmute(sym(b"mpv_render_context_create\0")?);
            let render: Render = std::mem::transmute(sym(b"mpv_render_context_render\0")?);

            let mpv = create();
            if mpv.is_null() {
                return Err("mpv_create failed".into());
            }
            for (k, v) in [("vo", "libmpv"), ("hwdec", "auto-safe"), ("mute", "yes"), ("loop-file", "inf"), ("osd-level", "0"), ("terminal", "no"), ("input-default-bindings", "no")] {
                let (k, v) = (CString::new(k).unwrap(), CString::new(v).unwrap());
                set(mpv, k.as_ptr(), v.as_ptr());
            }
            if init(mpv) < 0 {
                return Err("mpv_initialize failed".into());
            }
            let api = CString::new("opengl").unwrap();
            let mut gl_init = GlInit { get_proc_address: proc_address, ctx: egl as *const _ as *mut c_void };
            let mut params = [
                Param { kind: API_TYPE, data: api.as_ptr() as *mut c_void },
                Param { kind: OPENGL_INIT_PARAMS, data: &mut gl_init as *mut _ as *mut c_void },
                Param { kind: 0, data: std::ptr::null_mut() },
            ];
            let mut ctx = std::ptr::null_mut();
            if render_create(&mut ctx, mpv, params.as_mut_ptr()) < 0 {
                return Err("mpv render context failed".into());
            }
            let (load, f) = (CString::new("loadfile").unwrap(), CString::new(file).map_err(|e| e.to_string())?);
            let mut args = [load.as_ptr(), f.as_ptr(), std::ptr::null()];
            command(mpv, args.as_mut_ptr());
            Ok(Mpv { _lib: lib, render, ctx })
        }
    }

    /// Draws the current frame into the window's framebuffer (w × h).
    pub fn draw(&self, w: i32, h: i32) {
        let mut fbo = GlFbo { fbo: 0, w, h, internal_format: 0 };
        let mut flip: c_int = 1;
        let mut params = [
            Param { kind: OPENGL_FBO, data: &mut fbo as *mut _ as *mut c_void },
            Param { kind: FLIP_Y, data: &mut flip as *mut _ as *mut c_void },
            Param { kind: 0, data: std::ptr::null_mut() },
        ];
        unsafe { (self.render)(self.ctx, params.as_mut_ptr()) };
    }
}
