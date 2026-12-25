//! forge-livewall: Forge's live wallpaper. A GLSL shader or a looping video
//! on the background layer of every screen (wlr-layer-shell, so ForgeDE and
//! the Hyprland session alike), behind the windows and over the still
//! wallpaper.
//!
//!   forge-livewall               what wallpapers.toml [live] says (systemd runs this)
//!   forge-livewall <source>      a shader's name, a .frag file or a video, now
//!   forge-livewall --list        the shaders
//!   forge-livewall --still       the still wallpaper only (still.rs)
//!
//! At 30 frames a second by default (`fps`), shaders at half the screen's
//! size (`scale`), stretched smoothly. Paused (no drawing, the last frame
//! kept) while pause.rs says so. Its first frame is saved as a "poster" and
//! made the still wallpaper: the accent (colour from wallpaper) and the
//! compositor's glass blur come from it, so they stay steady while it moves.
//! Turning it off (`forgectl wallpaper live off`) puts the earlier still
//! picture back.

mod gfx;
mod mpv;
mod pause;
mod still;

use std::time::{Duration, Instant};

use smithay_client_toolkit::{
    compositor::{CompositorHandler, CompositorState},
    delegate_compositor, delegate_layer, delegate_output, delegate_registry,
    output::{OutputHandler, OutputState},
    reexports::calloop::{EventLoop, timer::{TimeoutAction, Timer}},
    reexports::calloop_wayland_source::WaylandSource,
    registry::{ProvidesRegistryState, RegistryState},
    registry_handlers,
    shell::{
        WaylandSurface,
        wlr_layer::{Anchor, KeyboardInteractivity, Layer, LayerShell, LayerShellHandler, LayerSurface, LayerSurfaceConfigure},
    },
};
use wayland_client::{Connection, Proxy, QueueHandle, globals::registry_queue_init, protocol::{wl_output, wl_surface}};

use forge_wallpaper::live::Kind;
use gfx::Gfx;

/// One screen's surface.
struct Wall {
    output: wl_output::WlOutput,
    layer: LayerSurface,
    size: (i32, i32),
    window: Option<(wayland_egl::WlEglSurface, khronos_egl::Surface)>,
    /// The small framebuffer a shader draws into, and its size.
    target: Option<(glow::Framebuffer, glow::Texture, i32, i32)>,
    /// A frame is on its way to the screen: wait for its callback.
    waiting: bool,
}

enum Picture {
    Shader(glow::Program),
    Video(mpv::Mpv),
}

struct App {
    registry: RegistryState,
    outputs: OutputState,
    compositor: CompositorState,
    layers: LayerShell,
    walls: Vec<Wall>,
    gfx: Gfx,
    picture: Picture,
    scale: f32,
    start: Instant,
    accent: [f32; 3],
    dark: bool,
    poster_saved: bool,
    paused: pause::Paused,
}

impl App {
    fn add(&mut self, qh: &QueueHandle<Self>, output: wl_output::WlOutput) {
        let surface = self.compositor.create_surface(qh);
        let layer = self.layers.create_layer_surface(qh, surface, Layer::Background, Some("forge-livewall"), Some(&output));
        layer.set_anchor(Anchor::TOP | Anchor::BOTTOM | Anchor::LEFT | Anchor::RIGHT);
        layer.set_exclusive_zone(-1);
        layer.set_keyboard_interactivity(KeyboardInteractivity::None);
        layer.set_size(0, 0);
        layer.commit();
        self.walls.push(Wall { output, layer, size: (0, 0), window: None, target: None, waiting: false });
    }

    /// Draws every screen that's ready for a frame.
    fn draw(&mut self, qh: &QueueHandle<Self>) {
        let t = self.start.elapsed().as_secs_f32();
        for i in 0..self.walls.len() {
            let w = &self.walls[i];
            let Some(surface) = w.window.as_ref().map(|(_, s)| *s) else { continue };
            if w.waiting {
                continue;
            }
            let g = &self.gfx;
            if g.egl.make_current(g.display, Some(surface), Some(surface), Some(g.context)).is_err() {
                continue;
            }
            let (sw, sh) = w.size;
            match &self.picture {
                Picture::Shader(program) => {
                    let Some((fb, _, fw, fh)) = w.target else { continue };
                    g.draw(*program, Some(fb), fw, fh, t, self.accent, self.dark);
                    g.blit(fb, fw, fh, sw, sh);
                }
                Picture::Video(v) => v.draw(sw, sh),
            }
            if !self.poster_saved {
                self.poster_saved = true;
                let poster = match &self.picture {
                    // A few seconds in: the first instant of a shader is often plain.
                    Picture::Shader(program) => {
                        let (fb, _, fw, fh) = w.target.unwrap();
                        g.draw(*program, Some(fb), fw, fh, 8.0, self.accent, self.dark);
                        let px = g.read(Some(fb), fw, fh);
                        g.draw(*program, Some(fb), fw, fh, t, self.accent, self.dark);
                        Some((px, fw, fh))
                    }
                    Picture::Video(_) => Some((g.read(None, sw, sh), sw, sh)),
                };
                if let Some((px, pw, ph)) = poster {
                    save_poster(px, pw as u32, ph as u32);
                }
            }
            let wl = w.layer.wl_surface().clone();
            wl.frame(qh, wl.clone());
            let _ = g.egl.swap_buffers(g.display, surface);
            self.walls[i].waiting = true;
        }
    }
}

/// The first frame becomes the still wallpaper (on a thread: it's a PNG).
fn save_poster(px: Vec<u8>, w: u32, h: u32) {
    std::thread::spawn(move || {
        let dir = forge_palette::cache_dir();
        let _ = std::fs::create_dir_all(&dir);
        let file = dir.join(format!("live-poster-{}.png", std::process::id()));
        let Some(img) = image::RgbaImage::from_raw(w, h, px) else { return };
        if img.save(&file).is_ok() {
            if let Err(e) = forge_wallpaper::set(&file.display().to_string()) {
                eprintln!("forge-livewall: poster: {e}");
            }
        }
    });
}

fn theme_colours() -> ([f32; 3], bool) {
    let t = forge_wallpaper::read_theme();
    let dark = t.get("dark").and_then(|v| v.as_bool()).unwrap_or(true);
    let hex = t.get("accent").and_then(|v| v.as_str()).unwrap_or("#7F8EF5").trim_start_matches('#').to_string();
    let c = |i: usize| u8::from_str_radix(hex.get(i..i + 2).unwrap_or("80"), 16).unwrap_or(128) as f32 / 255.0;
    ([c(0), c(2), c(4)], dark)
}

impl CompositorHandler for App {
    fn scale_factor_changed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: i32) {}
    fn transform_changed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: wl_output::Transform) {}
    fn frame(&mut self, _: &Connection, _: &QueueHandle<Self>, surface: &wl_surface::WlSurface, _: u32) {
        for w in &mut self.walls {
            if w.layer.wl_surface() == surface {
                w.waiting = false;
            }
        }
    }
    fn surface_enter(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: &wl_output::WlOutput) {}
    fn surface_leave(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: &wl_output::WlOutput) {}
}

impl OutputHandler for App {
    fn output_state(&mut self) -> &mut OutputState {
        &mut self.outputs
    }
    fn new_output(&mut self, _: &Connection, qh: &QueueHandle<Self>, output: wl_output::WlOutput) {
        self.add(qh, output);
    }
    fn update_output(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_output::WlOutput) {}
    fn output_destroyed(&mut self, _: &Connection, _: &QueueHandle<Self>, output: wl_output::WlOutput) {
        self.walls.retain(|w| w.output != output);
    }
}

impl LayerShellHandler for App {
    fn closed(&mut self, _: &Connection, _: &QueueHandle<Self>, layer: &LayerSurface) {
        self.walls.retain(|w| &w.layer != layer);
    }

    fn configure(&mut self, _: &Connection, _: &QueueHandle<Self>, layer: &LayerSurface, c: LayerSurfaceConfigure, _: u32) {
        let (w, h) = (c.new_size.0.max(1) as i32, c.new_size.1.max(1) as i32);
        let scale = self.scale;
        let Some(wall) = self.walls.iter_mut().find(|x| &x.layer == layer) else { return };
        if wall.size == (w, h) && wall.window.is_some() {
            return;
        }
        wall.size = (w, h);
        let g = &self.gfx;
        match &wall.window {
            Some((egl_window, _)) => egl_window.resize(w, h, 0, 0),
            None => {
                let Ok(egl_window) = wayland_egl::WlEglSurface::new(layer.wl_surface().id(), w, h) else { return };
                let Ok(surface) = (unsafe { g.egl.create_window_surface(g.display, g.config, egl_window.ptr() as _, None) }) else { return };
                let _ = g.egl.make_current(g.display, Some(surface), Some(surface), Some(g.context));
                // We pace frames ourselves; swaps mustn't block.
                let _ = g.egl.swap_interval(g.display, 0);
                wall.window = Some((egl_window, surface));
            }
        }
        let (fw, fh) = (((w as f32) * scale).max(1.0) as i32, ((h as f32) * scale).max(1.0) as i32);
        if let Ok((fb, tex)) = g.target(fw, fh) {
            wall.target = Some((fb, tex, fw, fh));
        }
        wall.waiting = false;
    }
}

impl ProvidesRegistryState for App {
    fn registry(&mut self) -> &mut RegistryState {
        &mut self.registry
    }
    registry_handlers![OutputState];
}

delegate_compositor!(App);
delegate_output!(App);
delegate_layer!(App);
delegate_registry!(App);

fn main() {
    if let Err(e) = run() {
        eprintln!("forge-livewall: {e}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("--list") {
        for (name, path) in forge_wallpaper::live::shaders() {
            println!("{name:<16} {}", path.display());
        }
        return Ok(());
    }
    if args.first().map(String::as_str) == Some("--still") {
        return still::run();
    }
    let settings = forge_wallpaper::Settings::load().live;
    let source = args.first().cloned().unwrap_or(settings.source.clone());
    if source.is_empty() {
        // Nothing to show: done (the unit runs at every login).
        return Ok(());
    }
    let kind = forge_wallpaper::live::resolve(&source)?;

    let conn = Connection::connect_to_env().map_err(|e| format!("Wayland: {e}"))?;
    let (globals, queue) = registry_queue_init::<App>(&conn).map_err(|e| e.to_string())?;
    let qh = queue.handle();
    let gfx = Gfx::new(conn.backend().display_ptr() as *mut _)?;
    let picture = match kind {
        Kind::Shader(p) => Picture::Shader(gfx.program(&std::fs::read_to_string(&p).map_err(|e| format!("{}: {e}", p.display()))?)?),
        Kind::Video(p) => Picture::Video(mpv::Mpv::new(&p.display().to_string(), &gfx.egl)?),
    };
    let (accent, dark) = theme_colours();
    let fps = settings.fps.clamp(1, 60);
    let mut app = App {
        registry: RegistryState::new(&globals),
        outputs: OutputState::new(&globals, &qh),
        compositor: CompositorState::bind(&globals, &qh).map_err(|e| e.to_string())?,
        layers: LayerShell::bind(&globals, &qh).map_err(|_| "the compositor has no layer shell")?,
        walls: Vec::new(),
        gfx,
        picture,
        scale: settings.scale.clamp(0.1, 1.0),
        start: Instant::now(),
        accent,
        dark,
        poster_saved: false,
        paused: pause::watch(),
    };

    let mut lp: EventLoop<App> = EventLoop::try_new().map_err(|e| e.to_string())?;
    WaylandSource::new(conn, queue).insert(lp.handle()).map_err(|e| e.to_string())?;
    let frame = Duration::from_secs_f64(1.0 / fps as f64);
    let mut theme_check = Instant::now();
    lp.handle()
        .insert_source(Timer::from_duration(frame), move |_, _, app: &mut App| {
            if theme_check.elapsed() > Duration::from_secs(2) {
                // The accent and light/dark, for shaders that use them.
                (app.accent, app.dark) = theme_colours();
                theme_check = Instant::now();
            }
            if app.paused.lock().unwrap().is_some() {
                // Paused: the last frame stays; look again in half a second.
                return TimeoutAction::ToDuration(Duration::from_millis(500));
            }
            app.draw(&qh);
            TimeoutAction::ToDuration(frame)
        })
        .map_err(|e| e.to_string())?;
    lp.run(None, &mut app, |_| {}).map_err(|e| e.to_string())
}
