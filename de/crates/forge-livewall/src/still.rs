//! `forge-livewall --still`: the still wallpaper on the background layer, for
//! compositors that don't draw one themselves (ForgeDE on KWin). One shared
//! memory buffer per screen, redrawn only when the picture, the screen or (with
//! no picture) the theme changes; inotify wakes it, nothing polls. No GL.
//!
//! The picture: forge.toml's appearance.wallpaper, else the wallpaper engine's
//! current one (SetWallpaper), else a plain wash of the theme's colours.

use std::{ffi::OsString, os::unix::ffi::OsStrExt, path::PathBuf, time::SystemTime};

use inotify::{Inotify, WatchMask};
use smithay_client_toolkit::{
    compositor::{CompositorHandler, CompositorState},
    delegate_compositor, delegate_layer, delegate_output, delegate_registry, delegate_shm,
    output::{OutputHandler, OutputState},
    reexports::calloop::{EventLoop, channel},
    reexports::calloop_wayland_source::WaylandSource,
    registry::{ProvidesRegistryState, RegistryState},
    registry_handlers,
    shell::{
        WaylandSurface,
        wlr_layer::{Anchor, KeyboardInteractivity, Layer, LayerShell, LayerShellHandler, LayerSurface, LayerSurfaceConfigure},
    },
    shm::{Shm, ShmHandler, slot::SlotPool},
};
use wayland_client::{Connection, QueueHandle, globals::registry_queue_init, protocol::{wl_output, wl_shm, wl_surface}};

/// What goes on screen.
#[derive(PartialEq, Clone)]
enum Picture {
    File(PathBuf, Option<SystemTime>),
    Wash([u8; 3], [u8; 3]),
}

fn picture() -> Picture {
    let (config, _) = forge_ipc::Config::load();
    let chosen = config.appearance.wallpaper.trim();
    let chosen = match chosen.strip_prefix("~/") {
        Some(rest) => Some(PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(rest)),
        None => (!chosen.is_empty()).then(|| PathBuf::from(chosen)),
    };
    let path = chosen.filter(|p| p.is_file()).or_else(forge_wallpaper::current);
    if let Some(p) = path {
        let changed = std::fs::metadata(&p).and_then(|m| m.modified()).ok();
        return Picture::File(p, changed);
    }
    let (accent, dark) = super::theme_colours();
    let base: [f32; 3] = if dark { [27.0, 29.0, 43.0] } else { [244.0, 245.0, 251.0] };
    let toward = |amount: f32| std::array::from_fn(|i| (base[i] + (accent[i] * 255.0 - base[i]) * amount) as u8);
    Picture::Wash(toward(0.45), toward(0.08))
}

/// The picture at `w`×`h` as XRGB8888, cropped to fill.
fn render(picture: &Picture, w: u32, h: u32, out: &mut [u8]) {
    let wash = |out: &mut [u8], top: [u8; 3], bottom: [u8; 3]| {
        for (y, row) in out.chunks_exact_mut(w as usize * 4).enumerate() {
            let t = y as f32 / h.max(2) as f32;
            let c: [u8; 3] = std::array::from_fn(|i| (top[i] as f32 + (bottom[i] as f32 - top[i] as f32) * t) as u8);
            for px in row.chunks_exact_mut(4) {
                px.copy_from_slice(&[c[2], c[1], c[0], 255]);
            }
        }
    };
    match picture {
        Picture::Wash(top, bottom) => wash(out, *top, *bottom),
        Picture::File(path, _) => match image::ImageReader::open(path).and_then(|r| r.with_guessed_format()).map_err(image::ImageError::IoError).and_then(|r| r.decode()) {
            Ok(img) => {
                let rgb = img.resize_to_fill(w, h, image::imageops::FilterType::Triangle).into_rgb8();
                for (dst, src) in out.chunks_exact_mut(4).zip(rgb.pixels()) {
                    dst.copy_from_slice(&[src[2], src[1], src[0], 255]);
                }
            }
            Err(e) => {
                eprintln!("forge-livewall: {}: {e}", path.display());
                wash(out, [40, 42, 64], [20, 21, 32]);
            }
        },
    }
}

struct Wall {
    output: wl_output::WlOutput,
    layer: LayerSurface,
    size: (u32, u32),
    scale: i32,
    /// Holds this screen's one buffer.
    pool: Option<SlotPool>,
    drawn: Option<(Picture, u32, u32)>,
}

struct App {
    registry: RegistryState,
    outputs: OutputState,
    compositor: CompositorState,
    layers: LayerShell,
    shm: Shm,
    walls: Vec<Wall>,
    picture: Picture,
}

impl App {
    fn add(&mut self, qh: &QueueHandle<Self>, output: wl_output::WlOutput) {
        let surface = self.compositor.create_surface(qh);
        let layer = self.layers.create_layer_surface(qh, surface, Layer::Background, Some("forge-wallpaper"), Some(&output));
        layer.set_anchor(Anchor::TOP | Anchor::BOTTOM | Anchor::LEFT | Anchor::RIGHT);
        layer.set_exclusive_zone(-1);
        layer.set_keyboard_interactivity(KeyboardInteractivity::None);
        layer.set_size(0, 0);
        let scale = self.outputs.info(&output).map(|i| i.scale_factor).unwrap_or(1);
        layer.commit();
        self.walls.push(Wall { output, layer, size: (0, 0), scale, pool: None, drawn: None });
    }

    /// Draws the screens whose picture or size changed.
    fn draw(&mut self) {
        let mut drew = false;
        for wall in &mut self.walls {
            let (w, h) = (wall.size.0 * wall.scale as u32, wall.size.1 * wall.scale as u32);
            let want = Some((self.picture.clone(), w, h));
            if w == 0 || h == 0 || wall.drawn == want {
                continue;
            }
            // A new pool each time, so the old buffer's memory goes back.
            let Ok(mut pool) = SlotPool::new((w * h * 4) as usize, &self.shm) else { continue };
            let Ok((buffer, canvas)) = pool.create_buffer(w as i32, h as i32, w as i32 * 4, wl_shm::Format::Xrgb8888) else { continue };
            render(&self.picture, w, h, canvas);
            let surface = wall.layer.wl_surface();
            surface.set_buffer_scale(wall.scale);
            if buffer.attach_to(surface).is_err() {
                continue;
            }
            surface.damage_buffer(0, 0, w as i32, h as i32);
            surface.commit();
            wall.pool = Some(pool);
            wall.drawn = want;
            drew = true;
        }
        if drew {
            // The decoded picture was large: give the heap back.
            // SAFETY: no preconditions.
            unsafe { libc::malloc_trim(0) };
        }
    }
}

/// Sends a message when one of the files the picture comes from is replaced.
fn watch(tx: channel::Sender<()>) -> Result<(), String> {
    let theme = forge_wallpaper::theme_file();
    let state = forge_wallpaper::state_file();
    let toml = forge_ipc::Config::path();
    let mut inotify = Inotify::init().map_err(|e| e.to_string())?;
    let mut names: Vec<OsString> = Vec::new();
    for file in [&theme, &state, &toml] {
        let (Some(dir), Some(name)) = (file.parent(), file.file_name()) else { continue };
        let _ = std::fs::create_dir_all(dir);
        inotify.watches().add(dir, WatchMask::CLOSE_WRITE | WatchMask::MOVED_TO | WatchMask::DELETE).map_err(|e| format!("{}: {e}", dir.display()))?;
        names.push(name.to_owned());
    }
    std::thread::spawn(move || {
        let mut buffer = [0u8; 4096];
        while let Ok(events) = inotify.read_events_blocking(&mut buffer) {
            let ours = events.into_iter().any(|e| e.name.is_some_and(|n| names.iter().any(|m| m.as_bytes() == n.as_bytes())));
            if ours && tx.send(()).is_err() {
                return;
            }
        }
    });
    Ok(())
}

impl CompositorHandler for App {
    fn scale_factor_changed(&mut self, _: &Connection, _: &QueueHandle<Self>, surface: &wl_surface::WlSurface, scale: i32) {
        for w in &mut self.walls {
            if w.layer.wl_surface() == surface {
                w.scale = scale.max(1);
            }
        }
        self.draw();
    }
    fn transform_changed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: wl_output::Transform) {}
    fn frame(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: u32) {}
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
        if let Some(wall) = self.walls.iter_mut().find(|x| &x.layer == layer) {
            wall.size = c.new_size;
        }
        self.draw();
    }
}

impl ShmHandler for App {
    fn shm_state(&mut self) -> &mut Shm {
        &mut self.shm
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
delegate_shm!(App);
delegate_registry!(App);

pub fn run() -> Result<(), String> {
    let conn = Connection::connect_to_env().map_err(|e| format!("Wayland: {e}"))?;
    let (globals, queue) = registry_queue_init::<App>(&conn).map_err(|e| e.to_string())?;
    let qh = queue.handle();
    let (tx, rx) = channel::channel();
    watch(tx)?;
    let mut app = App {
        registry: RegistryState::new(&globals),
        outputs: OutputState::new(&globals, &qh),
        compositor: CompositorState::bind(&globals, &qh).map_err(|e| e.to_string())?,
        layers: LayerShell::bind(&globals, &qh).map_err(|_| "the compositor has no layer shell")?,
        shm: Shm::bind(&globals, &qh).map_err(|e| e.to_string())?,
        walls: Vec::new(),
        picture: picture(),
    };
    let mut lp: EventLoop<App> = EventLoop::try_new().map_err(|e| e.to_string())?;
    WaylandSource::new(conn, queue).insert(lp.handle()).map_err(|e| e.to_string())?;
    lp.handle()
        .insert_source(rx, |event, _, app: &mut App| {
            if matches!(event, channel::Event::Msg(())) {
                app.picture = picture();
                app.draw();
            }
        })
        .map_err(|e| e.to_string())?;
    lp.run(None, &mut app, |_| {}).map_err(|e| e.to_string())
}
