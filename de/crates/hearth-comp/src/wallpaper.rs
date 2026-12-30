//! The desktop wallpaper, drawn by the compositor (cheaper than a
//! full-screen shell surface, and the glass blurs it directly). The picture
//! is decoded and scaled to each screen's size on a thread, uploaded once,
//! and the decoded pixels dropped. A new picture crossfades in over the old
//! one, which stays until the new one is on the GPU (fade.rs has the rules).
//!
//! Which picture: forge.toml's appearance.wallpaper, else the one Forge
//! Wallpapers / `forge-wallpaper set` saved (~/.local/state/forge/wallpaper),
//! else Still Water for the time of day, else Forge's old default. Of a
//! light and dark pair it is the one for the theme's mode. Live
//! wallpapers (video, shaders) are background layer surfaces from Forge
//! Wallpapers and draw over this.

use std::{
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

use chrono::Timelike;
use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{
            ImportMem, Renderer,
            element::{Id, Kind, texture::TextureRenderElement},
            gles::{GlesRenderer, GlesTexture},
        },
    },
    reexports::calloop::channel::{Event as ChannelEvent, channel},
    utils::{Logical, Physical, Rectangle, Size, Transform},
};

use crate::{
    backdrop::Grid,
    fade::{self, Job, Outcome, Pictures, Source, Stamp},
    state::Forge,
};

pub type Key = (i32, i32);

/// A picture on the GPU, with the id the damage tracker follows it by.
#[derive(Clone)]
pub struct Picture {
    id: Id,
    pub tex: GlesTexture,
    grid: Arc<Grid>,
    /// No pixel lets anything through: it can be copied rather than blended,
    /// and nothing under it needs drawing.
    opaque: bool,
}

#[derive(Default)]
pub struct Wallpaper {
    pub pictures: Pictures<Key, Vec<u8>, Picture>,
    /// forge.toml's setting.
    configured: String,
    /// The theme's mode, which picks a light and dark pair's picture.
    dark: bool,
    /// Uploaded last frame, shown in this one: the upload and the new blur
    /// don't land on the same frame.
    staged: Option<(Job<Key>, Picture)>,
    /// When the file asked for was last looked at.
    checked: Option<Instant>,
    /// What the IPC subscribers were last told of the backdrop.
    pub told: Vec<forge_ipc::ScreenBackdrop>,
}

/// Writes the state file (atomically), as forge-wallpaper does.
pub fn remember(path: &str) {
    let file = state_file();
    if let Some(dir) = file.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let tmp = file.with_extension(format!("tmp{}", std::process::id()));
    if std::fs::write(&tmp, format!("{path}\n")).is_ok() {
        let _ = std::fs::rename(&tmp, &file);
    }
}

fn state_file() -> PathBuf {
    let base = std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/state"));
    base.join("forge/wallpaper")
}

fn stamp(path: &Path) -> Option<Stamp> {
    let meta = std::fs::metadata(path).ok()?;
    meta.is_file().then(|| Stamp { modified: meta.modified().ok(), len: meta.len() })
}

/// The pictures that would do, best first, given forge.toml's setting and
/// the theme's mode.
pub(crate) fn candidates(configured: &str, dark: bool) -> Vec<Source> {
    use forge_ipc::wallpapers as wp;
    let expand = |p: &str| -> PathBuf {
        match p.strip_prefix("~/") {
            Some(rest) => PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(rest),
            None => PathBuf::from(p),
        }
    };
    let paths = [
        (!configured.is_empty()).then(|| expand(configured)),
        std::fs::read_to_string(state_file()).ok().map(|s| expand(s.trim())),
        wp::dynamic_picture(&wp::system_dir().join(wp::DEFAULT_DYNAMIC), chrono::Local::now().hour()),
        Some(PathBuf::from("/usr/share/backgrounds/forge-os/wallpaper.png")),
    ];
    let mut out: Vec<Source> = Vec::new();
    for path in paths.into_iter().flatten().map(|p| wp::for_mode(&p, dark)) {
        if let Some(stamp) = stamp(&path).filter(|_| out.iter().all(|s| s.path != path)) {
            out.push(Source { path, stamp });
        }
    }
    out
}

impl Wallpaper {
    pub fn new(configured: &str) -> Self {
        let mut wp = Wallpaper { configured: configured.to_string(), dark: true, ..Default::default() };
        wp.pictures.set(candidates(configured, true));
        wp
    }

    pub fn set_path(&mut self, configured: &str) {
        self.configured = configured.to_string();
        self.pictures.set(candidates(configured, self.dark));
    }

    /// The theme's mode changed: a pair's other picture fades in (nothing
    /// happens for any other wallpaper, as the candidates are the same).
    pub fn set_mode(&mut self, dark: bool) {
        if dark != self.dark {
            self.dark = dark;
            self.pictures.set(candidates(&self.configured, dark));
        }
    }

    /// How light the picture shown (or faded to) on a screen of `key` is.
    pub fn grid(&self, key: Key, now: Instant) -> Option<Arc<Grid>> {
        self.pictures.view(key, now).map(|(_, v)| v.to.grid.clone())
    }

    /// Looks, at most once a second and only while frames are drawn, whether
    /// the file asked for was written again.
    fn check_file(&mut self, now: Instant) {
        if self.checked.is_some_and(|t| now.saturating_duration_since(t) < Duration::from_secs(1)) {
            return;
        }
        self.checked = Some(now);
        let changed = self.pictures.asked().is_some_and(|s| stamp(&s.path).is_some_and(|new| new != s.stamp));
        if changed {
            self.pictures.set(candidates(&self.configured, self.dark));
        }
    }
}

/// The part of a `tex`-sized picture that covers `size`, and no more.
pub fn cover(tex: (i32, i32), size: (i32, i32)) -> Rectangle<f64, Logical> {
    let (tw, th, w, h) = (tex.0 as f64, tex.1 as f64, size.0.max(1) as f64, size.1.max(1) as f64);
    let s = (w / tw).max(h / th);
    let (cw, ch) = (w / s, h / s);
    Rectangle::new(((tw - cw) / 2.0, (th - ch) / 2.0).into(), (cw, ch).into())
}

fn element(renderer: &GlesRenderer, picture: &Picture, size: Size<i32, Physical>, scale: f64, alpha: Option<f32>) -> TextureRenderElement<GlesTexture> {
    use smithay::backend::renderer::Texture;
    let t = picture.tex.size();
    // The element's size is logical: the renderer scales it up again.
    let logical: Size<i32, Logical> = size.to_f64().to_logical(scale).to_i32_round();
    let regions = (picture.opaque && alpha.is_none_or(|a| a >= 1.0)).then(|| vec![Rectangle::from_size((t.w, t.h).into())]);
    TextureRenderElement::from_static_texture(
        picture.id.clone(),
        renderer.context_id(),
        (0.0, 0.0),
        picture.tex.clone(),
        1,
        Transform::Normal,
        alpha,
        Some(cover((t.w, t.h), (size.w, size.h))),
        Some(logical),
        regions,
        Kind::Unspecified,
    )
}

impl Forge {
    /// The sizes the screens are now.
    fn wallpaper_sizes(&self) -> Vec<Key> {
        self.space.outputs().filter_map(|o| o.current_mode()).map(|m| (m.size.w, m.size.h)).collect()
    }

    /// Once a frame, before anything is drawn: uploads a decoded picture,
    /// starts the next decode, and moves the fade and the colours on.
    pub fn wallpaper_prepare(&mut self, renderer: &mut GlesRenderer) {
        let now = Instant::now();
        self.frame_now = now;
        let keys = self.wallpaper_sizes();
        let speed = self.theme.theme.animations;
        self.wallpaper.check_file(now);
        if let Some((job, picture)) = self.wallpaper.staged.take() {
            self.show_wallpaper(renderer, job, picture, &keys, now, fade::duration(speed));
        } else if let Some((job, rgba)) = self.wallpaper.pictures.take_ready() {
            self.upload(renderer, job, rgba);
        }
        if let Some(job) = self.wallpaper.pictures.next_job(&keys) {
            self.decode(job);
        }
        if self.wallpaper.pictures.tick(now) {
            self.animating_now = true;
        }
        let pending = self.wallpaper.pictures.pending(&keys);
        let left = self.wallpaper.pictures.left(now);
        if self.theme.step(now, pending, left, fade::duration(speed)) {
            self.animating_now = true;
        }
        self.backdrop_update();
    }

    fn upload(&mut self, renderer: &mut GlesRenderer, job: Job<Key>, rgba: Vec<u8>) {
        let (w, h) = job.key;
        let start = Instant::now();
        match renderer.import_memory(&rgba, Fourcc::Abgr8888, (w, h).into(), false) {
            Ok(tex) => {
                tracing::info!("wallpaper {w}x{h} uploaded in {:.1} ms: {}", start.elapsed().as_secs_f64() * 1000.0, job.source.path.display());
                let grid = Arc::new(Grid::of(&rgba, w as usize, h as usize));
                let opaque = rgba.chunks_exact(4).all(|p| p[3] == 255);
                self.wallpaper.staged = Some((job, Picture { id: Id::new(), tex, grid, opaque }));
                // Another frame, to show it.
                self.animating_now = true;
            }
            Err(e) => {
                tracing::warn!("wallpaper upload failed, keeping the old picture: {e}");
                self.wallpaper.pictures.failed(job.source);
            }
        }
    }

    fn show_wallpaper(&mut self, renderer: &mut GlesRenderer, job: Job<Key>, picture: Picture, keys: &[Key], now: Instant, dur: Duration) {
        self.wallpaper.pictures.show(job, picture, keys, now, dur, |from, to, t| {
            use smithay::backend::renderer::Texture;
            let size = to.tex.size();
            crate::glass::composite(renderer, (size.w, size.h), &from.tex, &to.tex, t)
                .inspect_err(|e| tracing::warn!("wallpaper mix: {e}"))
                .ok()
                .map(|tex| Picture { id: Id::new(), tex, grid: to.grid.clone(), opaque: from.opaque && to.opaque })
        });
        // The colours start with it.
        self.animating_now = true;
    }

    fn decode(&mut self, job: Job<Key>) {
        let (w, h) = job.key;
        let path = job.source.path.clone();
        let (tx, rx) = channel::<Option<Vec<u8>>>();
        let watched = path.clone();
        let mut answered = false;
        let source = self.loop_handle.insert_source(rx, move |event, _, state| {
            let decoded = match event {
                ChannelEvent::Msg(d) => d,
                // The thread went without a word.
                ChannelEvent::Closed if !answered => None,
                ChannelEvent::Closed => return,
            };
            answered = true;
            state.wallpaper_decoded(decoded, stamp(&watched));
        });
        let spawned = source.is_ok()
            && std::thread::Builder::new()
                .name("wallpaper".into())
                .spawn(move || {
                    let out = std::panic::catch_unwind(|| decode_either(&path, w as u32, h as u32)).unwrap_or_else(|_| Err("the decoder panicked".into()));
                    if let Err(e) = &out {
                        tracing::warn!("couldn't load wallpaper {}: {e}", path.display());
                    }
                    let _ = tx.send(out.ok());
                })
                .inspect_err(|e| tracing::warn!("no thread to load the wallpaper: {e}"))
                .is_ok();
        if !spawned {
            let now = stamp(&job.source.path);
            self.wallpaper_decoded(None, now);
        }
    }

    fn wallpaper_decoded(&mut self, decoded: Option<Vec<u8>>, now: Option<Stamp>) {
        if let Outcome::Failed(path) = self.wallpaper.pictures.finished(decoded, now) {
            tracing::warn!("keeping the previous wallpaper: {} can't be shown (tried again when it changes)", path.display());
        }
        self.request_redraw_all();
    }

    /// The wallpaper for a screen of `size` pixels, front first: the new
    /// picture at its share of the fade over the old one. Empty only before
    /// the first picture is decoded (the clear colour shows).
    pub fn wallpaper_elements(&mut self, renderer: &mut GlesRenderer, size: Size<i32, Physical>, scale: f64, alpha: f32) -> Vec<TextureRenderElement<GlesTexture>> {
        let Some((_, view)) = self.wallpaper.pictures.view((size.w, size.h), self.frame_now) else { return Vec::new() };
        match view.from {
            Some(from) => vec![element(renderer, view.to, size, scale, Some(view.t * alpha)), element(renderer, from, size, scale, Some(alpha))],
            None => vec![element(renderer, view.to, size, scale, Some(alpha))],
        }
    }

    /// For the glass: the picture being shown or faded to, whole, and where
    /// the fade is (which one, how far).
    pub fn wallpaper_target(&mut self, renderer: &mut GlesRenderer, size: Size<i32, Physical>, scale: f64) -> (Option<TextureRenderElement<GlesTexture>>, Option<(u64, f32)>) {
        match self.wallpaper.pictures.view((size.w, size.h), self.frame_now) {
            Some((_, view)) => (Some(element(renderer, view.to, size, scale, None)), view.from.map(|_| (view.serial, view.t))),
            None => (None, None),
        }
    }
}

/// `path`, or if it can't be read and it is one of a light and dark pair,
/// the other one.
fn decode_either(path: &Path, w: u32, h: u32) -> Result<Vec<u8>, String> {
    decode_cover(path, w, h).or_else(|e| {
        let other = forge_ipc::wallpapers::twin(path).ok_or(e.clone())?;
        tracing::warn!("couldn't load wallpaper {} ({e}): showing {}", path.display(), other.display());
        decode_cover(&other, w, h)
    })
}

/// Decodes `path` and scales the middle of it to cover w×h, as RGBA rows.
/// Cropped first, so an odd shape can't ask for a huge picture on the way,
/// and within limits, so a huge file is refused rather than loaded.
fn decode_cover(path: &Path, w: u32, h: u32) -> Result<Vec<u8>, String> {
    let e = |e: &dyn std::fmt::Display| e.to_string();
    let mut reader = image::ImageReader::open(path).map_err(|x| e(&x))?.with_guessed_format().map_err(|x| e(&x))?;
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(16384);
    limits.max_image_height = Some(16384);
    limits.max_alloc = Some(512 << 20);
    reader.limits(limits);
    let img = reader.decode().map_err(|x| e(&x))?;
    if img.width() == 0 || img.height() == 0 || w == 0 || h == 0 {
        return Err("an empty picture".into());
    }
    let part = cover((img.width() as i32, img.height() as i32), (w as i32, h as i32));
    let (cw, ch) = ((part.size.w.round() as u32).clamp(1, img.width()), (part.size.h.round() as u32).clamp(1, img.height()));
    let cropped = if (cw, ch) == (img.width(), img.height()) { img } else { img.crop_imm((img.width() - cw) / 2, (img.height() - ch) / 2, cw, ch) };
    let sized = if (cw, ch) == (w, h) { cropped } else { cropped.resize_exact(w, h, image::imageops::FilterType::Triangle) };
    Ok(sized.into_rgba8().into_raw())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn covers() {
        let r = cover((3840, 2160), (1920, 1080));
        assert_eq!((r.loc.x, r.loc.y, r.size.w, r.size.h), (0.0, 0.0, 3840.0, 2160.0));
        let r = cover((3840, 2160), (1080, 1080));
        assert_eq!((r.loc.x, r.size.w, r.size.h), (840.0, 2160.0, 2160.0));
    }

    #[test]
    fn a_broken_picture_of_a_pair_shows_the_other() {
        let dir = std::env::temp_dir().join(format!("hearth-comp-pair-{}", std::process::id()));
        let (light, dark) = (dir.join("contents/images/8x8.png"), dir.join("contents/images_dark/8x8.png"));
        std::fs::create_dir_all(light.parent().unwrap()).unwrap();
        std::fs::create_dir_all(dark.parent().unwrap()).unwrap();
        image::RgbImage::from_pixel(8, 8, image::Rgb([200, 100, 50])).save(&light).unwrap();
        std::fs::write(&dark, "junk").unwrap();
        assert_eq!(&decode_either(&dark, 2, 2).unwrap()[..4], &[200, 100, 50, 255]);
        std::fs::write(&light, "junk").unwrap();
        assert!(decode_either(&dark, 2, 2).is_err());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn broken_and_odd_files() {
        let dir = std::env::temp_dir().join(format!("hearth-comp-wp-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = |n: &str, bytes: &[u8]| {
            let p = dir.join(n);
            std::fs::write(&p, bytes).unwrap();
            p
        };
        assert!(decode_cover(&file("empty.png", b""), 64, 36).is_err());
        assert!(decode_cover(&file("junk.jpg", b"not a picture"), 64, 36).is_err());
        assert!(decode_cover(&dir.join("gone.png"), 64, 36).is_err());
        // A PNG header claiming 100000 x 100000: refused, not allocated.
        let mut huge = vec![0x89, b'P', b'N', b'G', 13, 10, 26, 10, 0, 0, 0, 13, b'I', b'H', b'D', b'R'];
        huge.extend([0, 1, 0x86, 0xa0, 0, 1, 0x86, 0xa0, 8, 2, 0, 0, 0, 0, 0, 0, 0]);
        assert!(decode_cover(&file("huge.png", &huge), 64, 36).is_err());
        // A very thin one is cropped before it's scaled.
        let thin = dir.join("thin.png");
        image::RgbImage::new(4000, 1).save(&thin).unwrap();
        assert_eq!(decode_cover(&thin, 64, 36).unwrap().len(), 64 * 36 * 4);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
