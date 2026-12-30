//! Drawing window motion (motion.rs has the numbers). A window in motion is
//! one texture of itself with its glass, drawn as a mesh in a single draw
//! call: its pieces are only triangles of that texture. The real geometry,
//! input and clients never change.
//!
//! If the mesh shader or a texture fails, the window moves as Still Water
//! always has (anim.rs).

use std::{path::PathBuf, rc::Rc, time::Instant};

use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{
            Bind, Offscreen, Renderer,
            damage::OutputDamageTracker,
            element::{Element, Id, RenderElement},
            gles::{GlesError, GlesFrame, GlesRenderer, GlesTexture, ffi},
            utils::{CommitCounter, DamageSet},
        },
    },
    desktop::Window,
    output::Output,
    utils::{Buffer, Logical, Physical, Point, Rectangle, Size, Transform},
};

use crate::{
    anim::{self, Body, Ghost, Look, Subject},
    glass::Glass,
    material::{self, Thickness},
    motion::{self, Box4, Choice, Clock, Effect, Lean, Picker, Piece, Rng, Scene, Shape, Spring},
    render,
    state::{Forge, win_data},
};

/// The glass pane of a window drawn into its texture is numbered apart from
/// the one on screen.
const CAPTURE: usize = 1 << 17;
/// The dock's icons are drawn this much smaller than their place (as the
/// page: 38 of 48).
const ICON_INSET: f64 = 5.0 / 48.0;
/// Without a shadow the texture only needs room for the pieces' bleed.
const BARE_MARGIN: i32 = 4;

/// FORGE_MOTION_FAIL=shader or texture: act as if that failed, to see the
/// fallback (tools/shot.sh).
fn forced_failure(what: &str) -> bool {
    std::env::var("FORGE_MOTION_FAIL").is_ok_and(|v| v.split(',').any(|w| w == what))
}

// --- The mesh ------------------------------------------------------------------------

const VERTEX: &str = r#"#version 100
uniform mat3 matrix;
attribute vec3 position;
attribute vec2 uv;
attribute vec2 look;
varying vec2 v_uv;
varying vec2 v_look;
void main() {
    // Homogeneous: the GPU divides, so a turned window's picture stays true.
    vec3 p = matrix * position;
    gl_Position = vec4(p.xy, 0.0, position.z);
    v_uv = uv;
    v_look = look;
}
"#;

const FRAGMENT: &str = r#"#version 100
#ifdef GL_FRAGMENT_PRECISION_HIGH
precision highp float;
#else
precision mediump float;
#endif
uniform sampler2D tex;
varying vec2 v_uv;
varying vec2 v_look;
void main() {
    vec4 c = texture2D(tex, v_uv);
    // The white of a screen switching off, on the window, not its shadow.
    c.rgb = mix(c.rgb, vec3(c.a), v_look.y * smoothstep(0.4, 0.8, c.a));
    gl_FragColor = c * v_look.x;
}
"#;

/// X, Y, W, u, v, alpha, glow.
const STRIDE: usize = 7;

#[derive(Debug)]
pub struct Program {
    id: u32,
    matrix: i32,
    tex: i32,
    position: u32,
    uv: u32,
    look: u32,
    instancing: bool,
}

fn compile(renderer: &mut GlesRenderer) -> Option<Program> {
    let instancing = renderer.capabilities().contains(&smithay::backend::renderer::gles::Capability::Instancing);
    let fragment = if forced_failure("shader") { "#version 100\nthis does not compile\n" } else { FRAGMENT };
    let built = renderer.with_context(|gl| unsafe {
        let program = gl.CreateProgram();
        let mut good = true;
        for (kind, source) in [(ffi::VERTEX_SHADER, VERTEX), (ffi::FRAGMENT_SHADER, fragment)] {
            let shader = gl.CreateShader(kind);
            let (text, len) = (source.as_ptr() as *const _, source.len() as i32);
            gl.ShaderSource(shader, 1, &text, &len);
            gl.CompileShader(shader);
            let mut status = 0;
            gl.GetShaderiv(shader, ffi::COMPILE_STATUS, &mut status);
            good &= status == ffi::TRUE as i32;
            gl.AttachShader(program, shader);
            gl.DeleteShader(shader);
        }
        gl.LinkProgram(program);
        let mut status = 0;
        gl.GetProgramiv(program, ffi::LINK_STATUS, &mut status);
        if !good || status != ffi::TRUE as i32 {
            gl.DeleteProgram(program);
            return None;
        }
        let attrib = |name: &std::ffi::CStr| gl.GetAttribLocation(program, name.as_ptr()) as u32;
        Some(Program {
            id: program,
            matrix: gl.GetUniformLocation(program, c"matrix".as_ptr()),
            tex: gl.GetUniformLocation(program, c"tex".as_ptr()),
            position: attrib(c"position"),
            uv: attrib(c"uv"),
            look: attrib(c"look"),
            instancing,
        })
    });
    built.ok().flatten()
}

/// A window in motion, as one element.
#[derive(Debug)]
pub struct Mesh {
    id: Id,
    commit: CommitCounter,
    texture: GlesTexture,
    program: Rc<Program>,
    /// Triangles, output pixels.
    vertices: Rc<Vec<f32>>,
    area: Rectangle<i32, Physical>,
}

impl Element for Mesh {
    fn id(&self) -> &Id {
        &self.id
    }
    fn current_commit(&self) -> CommitCounter {
        self.commit
    }
    fn src(&self) -> Rectangle<f64, Buffer> {
        Rectangle::from_size((self.area.size.w as f64, self.area.size.h as f64).into())
    }
    fn geometry(&self, _scale: smithay::utils::Scale<f64>) -> Rectangle<i32, Physical> {
        self.area
    }
}

impl RenderElement<GlesRenderer> for Mesh {
    fn draw(
        &self,
        frame: &mut GlesFrame<'_, '_>,
        _src: Rectangle<f64, Buffer>,
        dst: Rectangle<i32, Physical>,
        damage: &[Rectangle<i32, Physical>],
        _opaque: &[Rectangle<i32, Physical>],
    ) -> Result<(), GlesError> {
        let matrix = *frame.projection();
        let (program, vertices) = (&self.program, &self.vertices);
        let texture = self.texture.tex_id();
        let count = (vertices.len() / STRIDE) as i32;
        frame.with_context(|gl| unsafe {
            let (mut view, mut scissor) = ([0i32; 4], [0i32; 4]);
            gl.GetIntegerv(ffi::VIEWPORT, view.as_mut_ptr());
            gl.GetIntegerv(ffi::SCISSOR_BOX, scissor.as_mut_ptr());
            gl.UseProgram(program.id);
            gl.UniformMatrix3fv(program.matrix, 1, ffi::FALSE, matrix.as_ptr());
            gl.ActiveTexture(ffi::TEXTURE0);
            gl.BindTexture(ffi::TEXTURE_2D, texture);
            gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_MIN_FILTER, ffi::LINEAR as i32);
            gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_MAG_FILTER, ffi::LINEAR as i32);
            gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_WRAP_S, ffi::CLAMP_TO_EDGE as i32);
            gl.TexParameteri(ffi::TEXTURE_2D, ffi::TEXTURE_WRAP_T, ffi::CLAMP_TO_EDGE as i32);
            gl.Uniform1i(program.tex, 0);
            gl.Enable(ffi::BLEND);
            gl.BlendFunc(ffi::ONE, ffi::ONE_MINUS_SRC_ALPHA);
            gl.BindBuffer(ffi::ARRAY_BUFFER, 0);
            let stride = (STRIDE * size_of::<f32>()) as i32;
            for (at, size, offset) in [(program.position, 3, 0), (program.uv, 2, 3), (program.look, 2, 5)] {
                gl.EnableVertexAttribArray(at);
                gl.VertexAttribPointer(at, size, ffi::FLOAT, ffi::FALSE, stride, vertices[offset..].as_ptr() as *const _);
                // Smithay leaves a divisor behind on some locations.
                if program.instancing {
                    gl.VertexAttribDivisor(at, 0);
                }
            }
            // Only what is damaged: the mesh is see-through in places and
            // must not be blended twice.
            for rect in damage {
                let (x0, y0) = ((dst.loc.x + rect.loc.x) as f32, (dst.loc.y + rect.loc.y) as f32);
                let (x1, y1) = (x0 + rect.size.w as f32, y0 + rect.size.h as f32);
                let at = |x: f32, y: f32| {
                    let ndc = (matrix[0] * x + matrix[3] * y + matrix[6], matrix[1] * x + matrix[4] * y + matrix[7]);
                    ((ndc.0 + 1.0) / 2.0 * view[2] as f32 + view[0] as f32, (ndc.1 + 1.0) / 2.0 * view[3] as f32 + view[1] as f32)
                };
                let (a, b) = (at(x0, y0), at(x1, y1));
                let (left, bottom) = (a.0.min(b.0).round() as i32, a.1.min(b.1).round() as i32);
                let (right, top) = (a.0.max(b.0).round() as i32, a.1.max(b.1).round() as i32);
                gl.Scissor(left, bottom, right - left, top - bottom);
                gl.DrawArrays(ffi::TRIANGLES, 0, count);
            }
            gl.Scissor(scissor[0], scissor[1], scissor[2], scissor[3]);
            for at in [program.position, program.uv, program.look] {
                gl.DisableVertexAttribArray(at);
            }
            gl.BindTexture(ffi::TEXTURE_2D, 0);
            gl.UseProgram(0);
        })
    }
}

/// The pieces as triangles in output pixels, and what they cover.
fn triangles(pieces: &[Piece], margin: f64, scale: f64, tex: Size<i32, Physical>, screen: Size<i32, Physical>) -> (Vec<f32>, Rectangle<i32, Physical>) {
    let mut vertices = Vec::new();
    let (mut low, mut high) = ((f64::MAX, f64::MAX), (f64::MIN, f64::MIN));
    let mut behind = false;
    for piece in pieces {
        for i in 1..piece.src.len().saturating_sub(1) {
            for j in [0, i, i + 1] {
                let (s, d) = (piece.src[j], piece.dst[j]);
                let (x, y, w) = (d[0] * scale, d[1] * scale, d[2]);
                if w > 0.01 {
                    low = (low.0.min(x / w), low.1.min(y / w));
                    high = (high.0.max(x / w), high.1.max(y / w));
                } else {
                    behind = true;
                }
                let uv = [((s[0] + margin) * scale / tex.w as f64) as f32, ((s[1] + margin) * scale / tex.h as f64) as f32];
                vertices.extend([x as f32, y as f32, w as f32, uv[0], uv[1], piece.alpha, piece.glow]);
            }
        }
    }
    let area = if behind {
        Rectangle::from_size(screen)
    } else if low.0 > high.0 {
        Rectangle::default()
    } else {
        // Far-flung pieces are kept in reason.
        let (w, h) = (screen.w as f64, screen.h as f64);
        let low = (low.0.clamp(-w, 2.0 * w).floor(), low.1.clamp(-h, 2.0 * h).floor());
        let high = (high.0.clamp(-w, 2.0 * w).ceil(), high.1.clamp(-h, 2.0 * h).ceil());
        Rectangle::new((low.0 as i32, low.1 as i32).into(), ((high.0 - low.0) as i32, (high.1 - low.1) as i32).into())
    };
    (vertices, area)
}

// --- Spring, lean, throw ----------------------------------------------------------------

/// What a window keeps for the page's spring and its drag.
#[derive(Debug, Default)]
pub struct Glide {
    spring: Option<Spring>,
    /// Where it is going, while its app has yet to take that size; None:
    /// wherever it really is.
    to: Option<Rectangle<i32, Logical>>,
    /// Where it is drawn this frame, when not where it is.
    pub drawn: Option<anim::RectF>,
    lean: Lean,
    drag: Drag,
}

impl Glide {
    pub fn forget_drag(&mut self) {
        self.drag = Drag::default();
    }

    /// The window is being resized by hand: nothing springs.
    pub fn stop(&mut self) {
        (self.spring, self.to, self.drawn) = (None, None, None);
    }
}

#[derive(Clone, Copy, Debug, Default)]
struct Drag {
    /// The pointer's last place and time (ms), and its speed.
    at: (f64, f64),
    time: u32,
    speed: (f64, f64),
    moved: Option<Instant>,
    /// Where across the window it was taken hold of, 0..1.
    fx: f64,
}

impl Drag {
    /// Still for 60-70 ms: not moving.
    fn speed(&self, within: f64) -> (f64, f64) {
        match self.moved {
            Some(t) if t.elapsed().as_secs_f64() < within => self.speed,
            _ => (0.0, 0.0),
        }
    }
}

fn rect4(r: Rectangle<i32, Logical>) -> [f64; 4] {
    [r.loc.x as f64, r.loc.y as f64, r.size.w as f64, r.size.h as f64]
}

impl Forge {
    /// The spring, the lean and the throw are on (theme.json has `bounce`).
    pub fn springy(&self) -> Option<f64> {
        self.theme.theme.motion.bounce.filter(|_| self.motion_pace() > 0.0)
    }

    /// The window was given a new place and size (`to`): it springs there
    /// from where it is drawn. False: it moves as it always has.
    pub fn spring_to(&mut self, window: &Window, before: Rectangle<i32, Logical>, to: Rectangle<i32, Logical>) -> bool {
        if self.springy().is_none() {
            return false;
        }
        win_data(window, |d| {
            d.anim = None;
            d.motion.spring.get_or_insert_with(|| Spring::new(rect4(before)));
            d.motion.to = Some(to);
            d.motion.drawn = d.motion.spring.map(|s| area4(s.at));
        });
        true
    }

    /// A move by the pointer began, at `pointer`.
    pub fn drag_start(&mut self, window: &Window, pointer: Point<f64, Logical>, time: u32) {
        let Some(frame) = self.frame(window) else { return };
        win_data(window, |d| {
            // A window just unsnapped is already placed for its new width.
            let w = d.motion.to.map_or(frame.size.w, |to| to.size.w).max(1) as f64;
            let fx = ((pointer.x - frame.loc.x as f64) / w).clamp(0.0, 1.0);
            d.motion.drag = Drag { at: (pointer.x, pointer.y), time, fx, ..Drag::default() };
        });
    }

    pub fn drag_motion(&mut self, window: &Window, pointer: Point<f64, Logical>, time: u32) {
        win_data(window, |d| {
            let drag = &mut d.motion.drag;
            let dt = time.wrapping_sub(drag.time).max(1) as f64 / 1000.0;
            drag.speed = (motion::smoothed(drag.speed.0, pointer.x - drag.at.0, dt), motion::smoothed(drag.speed.1, pointer.y - drag.at.1, dt));
            (drag.at, drag.time, drag.moved) = ((pointer.x, pointer.y), time, Some(Instant::now()));
        });
    }

    /// Let go: a window still on the move carries on a little (its real place
    /// moves at once; only the drawing takes its time).
    pub fn drag_throw(&mut self, window: &Window) {
        let drag = win_data(window, |d| std::mem::take(&mut d.motion.drag));
        if self.springy().is_none() {
            return;
        }
        let (vx, vy) = drag.speed(0.06);
        if vx == 0.0 && vy == 0.0 {
            return;
        }
        let (Some(frame), Some(loc)) = (self.frame(window), self.space.element_location(window)) else { return };
        let Some(out) = self.space.outputs().filter_map(|o| self.space.output_geometry(o)).find(|g| g.to_f64().contains((drag.at.0, drag.at.1))) else { return };
        let at = ((frame.loc.x - out.loc.x) as f64, (frame.loc.y - out.loc.y) as f64);
        let (x, y) = motion::throw(at, (vx, vy), frame.size.w as f64, (out.size.w as f64, out.size.h as f64));
        // The title bar stays below the top bar.
        let top = self.usable_area().loc.y;
        let to: Point<i32, Logical> = ((x.round() as i32) + out.loc.x, ((y.round() as i32) + out.loc.y).max(top)).into();
        let by = to - frame.loc;
        if by.x == 0 && by.y == 0 {
            return;
        }
        win_data(window, |d| {
            let spring = d.motion.spring.get_or_insert_with(|| Spring::new(rect4(frame)));
            (spring.vel[0], spring.vel[1]) = (vx.clamp(-2600.0, 2600.0), vy.clamp(-2600.0, 2600.0));
            d.motion.to = None;
        });
        self.move_window(window, loc + by, true);
    }
}

fn area4(v: [f64; 4]) -> anim::RectF {
    Rectangle::new((v[0], v[1]).into(), (v[2].max(1.0), v[3].max(1.0)).into())
}

/// Moves every window's spring and lean on by `dt` seconds. True while any of
/// them needs more frames.
pub fn glide(state: &mut Forge, dt: f64) -> bool {
    let bounce = state.springy();
    let dt = dt.min(0.034) * state.motion_pace();
    let windows: Vec<Window> = state.space.elements().cloned().collect();
    let mut busy = false;
    for window in windows {
        let frame = state.frame(&window);
        let lean = win_data(&window, |d| {
            let g = &mut d.motion;
            let (Some(bounce), Some(real), false) = (bounce, frame, d.fullscreen) else {
                (g.spring, g.to, g.drawn, g.lean) = (None, None, None, Lean::default());
                return 0.0;
            };
            let mut vx = if d.moving { g.drag.speed(0.07).0 } else { 0.0 };
            if let Some(spring) = &mut g.spring {
                let mut to = rect4(g.to.unwrap_or(real));
                if d.moving {
                    // Under the pointer at once; only its size springs.
                    spring.at[0] = real.loc.x as f64 + (to[2] - spring.at[2]) * g.drag.fx;
                    spring.at[1] = real.loc.y as f64;
                    (spring.vel[0], spring.vel[1]) = (0.0, 0.0);
                    (to[0], to[1]) = (spring.at[0], spring.at[1]);
                }
                let moving = spring.step(to, dt, bounce);
                busy |= moving;
                if moving || d.moving {
                    g.drawn = Some(area4(spring.at));
                    if !d.moving {
                        vx = spring.vel[0];
                    }
                } else {
                    (g.spring, g.to, g.drawn) = (None, None, None);
                }
            }
            busy |= g.lean.step(vx, dt, bounce);
            g.lean.k
        });
        state.stage.lean(&window, lean);
    }
    busy
}

// --- One window in motion -------------------------------------------------------------

#[derive(Clone, Copy, Debug, PartialEq)]
enum Role {
    /// Opening or closing.
    Appear,
    /// To the dock or back.
    Minimise,
    /// Dragged or thrown, leaning: no clock.
    Lean,
}

struct Show {
    role: Role,
    /// None once it is gone: what it last showed is all there is.
    window: Option<Window>,
    /// What to draw; taken from the window while it is on screen.
    sub: Option<Subject>,
    clock: Clock,
    cuts: Vec<Shape>,
    cut_for: Option<(Effect, i64, i64)>,
    seed: u64,
    texture: Option<(GlesTexture, Size<i32, Physical>, i32)>,
    vertices: Rc<Vec<f32>>,
    id: Id,
    commit: CommitCounter,
    shadow: Option<crate::shadow::Slot>,
    /// Not drawn yet: its clock starts with the first frame.
    fresh: bool,
}

impl Show {
    fn new(role: Role, window: Option<Window>, sub: Option<Subject>, clock: Clock, seed: u64) -> Self {
        Show {
            role,
            window,
            sub,
            clock,
            cuts: Vec::new(),
            cut_for: None,
            seed,
            texture: None,
            vertices: Rc::default(),
            id: Id::new(),
            commit: CommitCounter::default(),
            shadow: None,
            fresh: true,
        }
    }
}

/// Every window in motion.
pub struct Stage {
    shows: Vec<Show>,
    picker: Picker,
    program: Option<Option<Rc<Program>>>,
    made: u64,
    /// Late frames in a row.
    late: u8,
    last: Instant,
    /// FORGE_MOTION_HOLD (test rig only): a file holding the progress every
    /// effect is held at, for pictures.
    hold: Option<PathBuf>,
}

impl Stage {
    pub fn new() -> Self {
        let seed = std::time::UNIX_EPOCH.elapsed().map_or(1, |d| d.as_nanos() as u64);
        let test = std::env::var_os("FORGE_TEST_INPUT").is_some();
        Stage {
            shows: Vec::new(),
            picker: Picker::new(seed),
            program: None,
            made: seed,
            late: 0,
            last: Instant::now(),
            hold: std::env::var_os("FORGE_MOTION_HOLD").filter(|_| test).map(Into::into),
        }
    }

    /// Whether anything is drawn with this glass key.
    pub fn has(&self, key: &smithay::reexports::wayland_server::backend::ObjectId) -> bool {
        self.shows.iter().any(|s| s.sub.as_ref().is_some_and(|sub| &sub.key == key))
    }

    /// The mesh can be drawn. Before the first frame it isn't known: no.
    fn ready(&self) -> bool {
        matches!(self.program, Some(Some(_)))
    }

    fn find(&self, window: &Window) -> Option<usize> {
        self.shows.iter().position(|s| s.window.as_ref() == Some(window))
    }

    fn seed(&mut self) -> u64 {
        self.made = self.made.wrapping_add(1);
        self.made
    }

    /// A window leans (or no longer does): a lean needs the mesh. An effect
    /// on its way has the window to itself.
    fn lean(&mut self, window: &Window, degrees: f64) {
        match self.find(window) {
            Some(i) if self.shows[i].role == Role::Lean && degrees == 0.0 => {
                self.shows.remove(i);
            }
            None if degrees != 0.0 && self.ready() => {
                let seed = self.seed();
                // Its clock is never read.
                let clock = Clock { effect: Effect::Pop, p: 0.0, to: 0.0, into: false };
                self.add(Show::new(Role::Lean, Some(window.clone()), None, clock, seed));
            }
            _ => {}
        }
    }

    fn add(&mut self, show: Show) {
        self.shows.push(show);
    }

    /// Everything stops where it would end (the screen locks).
    pub fn clear(&mut self) {
        self.shows.clear();
    }
}

/// Dialogs and small windows always pop.
fn small(state: &Forge, window: &Window) -> bool {
    let dialog = window.toplevel().is_some_and(|t| t.parent().is_some()) || window.x11_surface().is_some_and(|x| x.is_transient_for().is_some());
    dialog || state.frame(window).is_some_and(|f| f.size.w < 420 || f.size.h < 320)
}

impl Forge {
    /// How fast window motion runs: Settings' switch and speed first, then
    /// theme.json `motion.speed`. 0: nothing moves.
    pub fn motion_pace(&self) -> f64 {
        self.theme.theme.animations as f64 * self.theme.theme.motion.speed
    }

    /// The effect for `window` if theme.json asks for one and it can be drawn.
    fn effect_for(&mut self, window: &Window, choice: Option<Choice>, of: &[Effect]) -> Option<Effect> {
        let choice = choice?;
        let (fullscreen, menu) = (win_data(window, |d| d.fullscreen), crate::win::is_override_redirect(window));
        if fullscreen || menu || self.motion_pace() <= 0.0 || !self.stage.ready() {
            return None;
        }
        let choice = if of == motion::SHOW && small(self, window) { Choice::One(Effect::Pop) } else { choice };
        Some(self.stage.picker.pick(choice, of))
    }

    /// A new window. False: it moves as usual.
    pub fn show_open(&mut self, window: &Window) -> bool {
        self.stage.lean(window, 0.0);
        if let Some(i) = self.stage.find(window) {
            // Back before it had gone.
            self.stage.shows[i].clock.to = 0.0;
            return true;
        }
        let choice = self.theme.theme.motion.open;
        let Some(effect) = self.effect_for(window, choice, &motion::SHOW) else { return false };
        let seed = self.stage.seed();
        self.stage.add(Show::new(Role::Appear, Some(window.clone()), None, Clock::coming(effect), seed));
        true
    }

    /// A window closing, `sub` what it last showed. Given back if it is to
    /// leave as usual.
    pub fn show_close(&mut self, window: &Window, sub: Subject) -> Result<(), Subject> {
        self.stage.lean(window, 0.0);
        if self.motion_pace() <= 0.0 {
            return Err(sub);
        }
        if let Some(i) = self.stage.find(window) {
            // It turns round from where it got to, the same effect.
            let show = &mut self.stage.shows[i];
            if show.role == Role::Appear {
                show.clock.to = 1.0;
                show.window = None;
                show.sub = Some(sub);
                return Ok(());
            }
            self.stage.shows.remove(i);
        }
        let choice = self.theme.theme.motion.close;
        let Some(effect) = self.effect_for(window, choice, &motion::SHOW) else { return Err(sub) };
        let seed = self.stage.seed();
        self.stage.add(Show::new(Role::Appear, None, Some(sub), Clock::going(effect), seed));
        Ok(())
    }

    /// The window is gone while it was on its way somewhere: what it last
    /// showed goes on.
    pub fn show_orphan(&mut self, window: &Window) {
        if let Some(i) = self.stage.find(window) {
            self.stage.shows[i].window = None;
        }
    }

    /// Going to the dock. Given back if it is to go as usual.
    pub fn show_minimise(&mut self, window: &Window, sub: Subject) -> Result<(), Subject> {
        self.stage.lean(window, 0.0);
        if self.motion_pace() <= 0.0 {
            return Err(sub);
        }
        if let Some(i) = self.stage.find(window) {
            let show = &mut self.stage.shows[i];
            if show.role == Role::Minimise {
                show.clock.to = 1.0;
                show.sub = Some(sub);
                return Ok(());
            }
            self.stage.shows.remove(i);
        }
        let choice = self.theme.theme.motion.minimise;
        let Some(effect) = self.effect_for(window, choice, &motion::HIDE) else { return Err(sub) };
        let seed = self.stage.seed();
        self.stage.add(Show::new(Role::Minimise, Some(window.clone()), Some(sub), Clock::going(effect), seed));
        Ok(())
    }

    /// Back from the dock (call when it is on screen again).
    pub fn show_restore(&mut self, window: &Window) -> bool {
        self.stage.lean(window, 0.0);
        if let Some(i) = self.stage.find(window) {
            let show = &mut self.stage.shows[i];
            if show.role == Role::Minimise {
                show.clock.to = 0.0;
                return true;
            }
            self.stage.shows.remove(i);
        }
        // From the dock: the effect theme.json has now (Random: a new one).
        let choice = self.theme.theme.motion.minimise;
        let Some(effect) = self.effect_for(window, choice, &motion::HIDE) else { return false };
        let seed = self.stage.seed();
        let clock = Clock { effect, p: 1.0, to: 0.0, into: false };
        self.stage.add(Show::new(Role::Minimise, Some(window.clone()), None, clock, seed));
        true
    }
}

/// The window as it is now, for its texture.
fn subject_of(state: &mut Forge, window: &Window, output: &Output) -> Option<Subject> {
    let frame = state.frame(window)?;
    let loc = state.space.element_location(window)?;
    let surface = crate::win::surface(window)?;
    let geo = window.geometry();
    let (fullscreen, maximized, ssd) = win_data(window, |d| (d.fullscreen, d.restore.is_some() && d.snapped.is_none(), d.ssd));
    let focused = state.focused_window().as_ref() == Some(window);
    let bar = state.has_bar(window).then(|| render::bar_buffer(state, window, frame.size.w, output.current_scale().integer_scale(), focused)).flatten();
    Some(Subject {
        body: Body::Live(window.clone()),
        frame,
        content: Rectangle::new(loc, geo.size),
        origin: loc - geo.loc,
        bar,
        key: smithay::reexports::wayland_server::Resource::id(&surface),
        radius: if fullscreen || (maximized && state.edge_to_edge()) { 0.0 } else { state.theme.theme.corner_radius },
        glass: (!fullscreen).then_some(Thickness::Regular),
        own: !ssd && render::is_forge_app(window),
        focused,
    })
}

/// Floating, so it has a shadow.
fn shadowed(state: &Forge, window: Option<&Window>, sub: &Subject) -> bool {
    let Some(window) = window else { return sub.radius > 0.0 };
    let (fullscreen, maximized, floating) = win_data(window, |d| (d.fullscreen, d.restore.is_some() && d.snapped.is_none(), d.floating));
    let tiled = state.tiled_workspaces.contains(&state.active_workspace) && !floating;
    !fullscreen && !(maximized && state.edge_to_edge()) && !tiled
}

/// The window, its glass and (with `margin` for it) its shadow, drawn into
/// `show.texture`. Its pane samples what is behind where the window is.
#[allow(clippy::too_many_arguments)]
fn capture(state: &mut Forge, renderer: &mut GlesRenderer, glass: Option<&Glass>, show: &mut Show, shadow: bool, scale: f64) -> Result<(), GlesError> {
    let sub = show.sub.as_ref().ok_or(GlesError::FramebufferBindingError)?;
    if forced_failure("texture") {
        return Err(GlesError::FramebufferBindingError);
    }
    let margin = if shadow {
        let (side, top, bottom) = material::shadow_margins(&Thickness::Regular.shadows());
        side.max(top).max(bottom)
    } else {
        BARE_MARGIN
    };
    let origin: Point<i32, Logical> = (sub.frame.loc.x - margin, sub.frame.loc.y - margin).into();
    let size: Size<i32, Physical> = Size::<i32, Logical>::from((sub.frame.size.w + 2 * margin, sub.frame.size.h + 2 * margin)).to_f64().to_physical(scale).to_i32_round();
    let mut texture = match &show.texture {
        Some((t, s, _)) if *s == size => t.clone(),
        _ => renderer.create_buffer(Fourcc::Abgr8888, (size.w, size.h).into())?,
    };
    // Where the screen is, for the backdrop behind the glass.
    let screen = state.output.as_ref().and_then(|o| state.space.output_geometry(o)).map(|g| g.loc).unwrap_or_default();
    if let Some(g) = glass {
        g.shift.set((origin - screen).to_f64().to_physical(scale).to_i32_round());
    }
    let theme = state.theme.theme.clone();
    let look = Look { rect: sub.frame.to_f64(), alpha: 1.0 };
    let mut elements = render::subject_elements(renderer, sub, look, CAPTURE, glass, &theme, scale, origin, size.h);
    if shadow {
        if let Some(shader) = render::shadow_program(state, renderer) {
            let at = Rectangle::new((margin, margin).into(), sub.frame.size);
            let e = crate::shadow::element(&mut show.shadow, &shader, at, sub.radius, state.glass_look().shadow(Thickness::Regular), sub.focused, 1.0);
            elements.push(render::ForgeElement::Shadow(e));
        }
    }
    let drawn = renderer.bind(&mut texture).and_then(|mut target| {
        OutputDamageTracker::new(size, scale, Transform::Normal)
            .render_output(renderer, &mut target, 0, &elements, [0.0; 4])
            .map(|_| ())
            .map_err(|e| match e {
                smithay::backend::renderer::damage::Error::Rendering(e) => e,
                _ => GlesError::FramebufferBindingError,
            })
    });
    if let Some(g) = glass {
        g.shift.set(Point::default());
    }
    drawn?;
    show.texture = Some((texture, size, margin));
    Ok(())
}

/// The mesh couldn't be drawn: the window moves as it always has.
fn fall_back(state: &mut Forge, show: Show) {
    let speed = state.theme.theme.animations as f64;
    match (show.role, show.clock.to == 1.0, show.window, show.sub) {
        (_, false, Some(window), _) => {
            let ms = if show.role == Role::Appear { anim::OPEN_MS } else { anim::RESTORE_MS };
            state.animate(&window, anim::Kind::Open, ms);
        }
        (role, true, _, Some(sub)) => {
            let minimizing = role == Role::Minimise;
            let ms = if minimizing { anim::MINIMIZE_MS } else { anim::CLOSE_MS };
            let Some(a) = anim::Anim::new(anim::Kind::Open, ms, speed) else { return };
            let rect = sub.frame.to_f64();
            let to = if minimizing {
                anim::shrunk_at(rect, (rect.loc.x + rect.size.w / 2.0, rect.loc.y + rect.size.h).into())
            } else {
                anim::scale_about_centre(rect, anim::WINDOW_SCALE)
            };
            state.ghosts.push(Ghost { sub, from: Look { rect, alpha: 1.0 }, to, anim: a, minimizing });
        }
        _ => {}
    }
}

/// Where a window's icon is in the dock, output-local, as the page insets it.
fn icon_box(state: &Forge, id: u32, fallback: Rectangle<i32, Logical>, out_loc: Point<i32, Logical>) -> Box4 {
    let at = state.dock_point(id, fallback) - out_loc.to_f64();
    let size = state.dock_targets.get(&id).map_or(48.0, |r| r.w as f64);
    let size = size * (1.0 - 2.0 * ICON_INSET);
    Box4 { x: at.x - size / 2.0, y: at.y - size / 2.0, w: size, h: size }
}

/// What this frame draws of the windows in motion: each with the window it
/// stands for if that is on screen (drawn in its place), else to go on top.
/// A window on screen with no mesh is wholly gone for now (the start of its
/// opening): nothing of it is drawn.
pub fn meshes(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>) -> Vec<(Option<Window>, Option<Mesh>)> {
    if state.stage.program.is_none() {
        let program = compile(renderer);
        if program.is_none() {
            tracing::warn!("no window motion effects (mesh shader); the plain ones instead");
        }
        state.stage.program = Some(program.map(Rc::new));
    }
    let now = Instant::now();
    let since = now.saturating_duration_since(state.stage.last).as_secs_f64();
    state.stage.last = now;
    if state.stage.shows.is_empty() {
        state.stage.late = 0;
        return Vec::new();
    }
    let Some(Some(program)) = state.stage.program.clone() else { return Vec::new() };
    let pace = state.motion_pace();
    if pace <= 0.0 {
        state.stage.clear();
        return Vec::new();
    }
    let shows = std::mem::take(&mut state.stage.shows);
    // Frames running late: the effects end early instead of stuttering.
    let hurried = shows.iter().all(|s| !s.fresh) && since > 0.045;
    state.stage.late = if hurried { state.stage.late.saturating_add(1) } else { 0 };
    let rushed = state.stage.late >= 3;
    let hold = state.stage.hold.as_ref().and_then(|f| std::fs::read_to_string(f).ok()?.trim().parse::<f64>().ok());

    let scale = output.current_scale().fractional_scale();
    let out_geo = state.space.output_geometry(output).unwrap_or_default();
    let screen = output.current_mode().map(|m| m.size).unwrap_or_default();
    let bounce = state.theme.theme.motion.bounce.unwrap_or(motion::BOUNCE);
    let mut out = Vec::new();
    for mut show in shows {
        let mapped = show.window.as_ref().is_some_and(|w| state.space.element_location(w).is_some());
        if let Some(window) = show.window.clone() {
            let going = show.role == Role::Minimise && show.clock.to == 1.0;
            // Switched away, or taken off the screen some other way.
            if mapped == going || (going && !state.minimized.contains(&window)) {
                continue;
            }
            if mapped {
                match subject_of(state, &window, output) {
                    Some(sub) => show.sub = Some(sub),
                    None => continue,
                }
            }
        }
        let lean = show.role == Role::Lean;
        if !show.fresh && !lean {
            show.clock.step(since.min(0.034) * pace);
        }
        if rushed {
            show.clock.p = show.clock.to;
        }
        if let Some(p) = hold.filter(|_| !lean) {
            show.clock.p = p.clamp(0.0, 1.0);
        }
        show.fresh = false;
        let Some(sub) = &show.sub else { continue };
        let frame = sub.frame;
        let id = show.window.as_ref().map_or(0, |w| win_data(w, |d| d.id));
        if !lean && show.clock.done() && hold.is_none() {
            if show.role == Role::Minimise && show.clock.to == 1.0 {
                // The page's dock icon gives for .42 s.
                state.ipc_event(forge_ipc::Event::DockLanded { window: id, ms: (420.0 / pace) as u32 });
            }
            continue;
        }
        // A lean asks for frames itself, while it lasts (glide()).
        state.animating_now |= !lean;

        let shadow = !show.clock.effect.pieces() && shadowed(state, show.window.as_ref(), sub);
        // On screen it follows what the window shows; else it is drawn once.
        let drawn = show.texture.is_none() || mapped;
        if drawn {
            if let Err(e) = capture(state, renderer, glass, &mut show, shadow, scale) {
                tracing::warn!("no window texture ({e}); the plain motion instead");
                fall_back(state, show);
                continue;
            }
        }
        let Some((texture, size, margin)) = show.texture.clone() else { continue };
        let cut_for = (show.clock.effect, frame.size.w as i64, frame.size.h as i64);
        if show.cut_for != Some(cut_for) {
            show.cuts = motion::shapes(show.clock.effect, frame.size.w as f64, frame.size.h as f64, &mut Rng::new(show.seed));
            show.cut_for = Some(cut_for);
        }
        let local = Rectangle::new(frame.loc - out_geo.loc, frame.size);
        let (tilt, drawn_at) = show.window.as_ref().map_or((0.0, None), |w| win_data(w, |d| (d.motion.lean.k, d.motion.drawn)));
        let scene = Scene {
            window: Box4 { x: local.loc.x as f64, y: local.loc.y as f64, w: local.size.w as f64, h: local.size.h as f64 },
            icon: icon_box(state, id, frame, out_geo.loc),
            screen_h: out_geo.size.h as f64,
            bounce,
            lean: tilt,
            margin: margin as f64,
        };
        let pieces = if lean {
            let at = drawn_at.map_or(scene.window, |r| Box4 { x: r.loc.x - out_geo.loc.x as f64, y: r.loc.y - out_geo.loc.y as f64, w: r.size.w, h: r.size.h });
            motion::leaning(&scene, at)
        } else {
            motion::frame(&show.clock, &scene, &show.cuts)
        };
        let (vertices, area) = triangles(&pieces, margin as f64, scale, size, screen);
        if drawn || *show.vertices != vertices {
            show.vertices = Rc::new(vertices);
            show.commit.increment();
        }
        let mesh = (!area.is_empty())
            .then(|| Mesh { id: show.id.clone(), commit: show.commit, texture, program: program.clone(), vertices: show.vertices.clone(), area });
        out.push((show.window.clone().filter(|_| mapped), mesh));
        state.stage.shows.push(show);
    }
    out
}
