//! The desktop wallpaper, drawn by the compositor (cheaper than a
//! full-screen shell surface, and the glass blurs it directly). The picture
//! is decoded and scaled to each screen's size on a thread, uploaded once,
//! and the decoded pixels dropped.
//!
//! Which picture: forge.toml's appearance.wallpaper, else the one Forge
//! Wallpapers / `forge-wallpaper set` saved (~/.local/state/forge/wallpaper),
//! else Forge's default. Live wallpapers (video, shaders) are background
//! layer surfaces from Forge Wallpapers and draw over this.

use std::{collections::HashMap, path::PathBuf};

use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{
            element::{Kind, texture::{TextureBuffer, TextureRenderElement}},
            gles::{GlesRenderer, GlesTexture},
        },
    },
    reexports::calloop::channel::{Event as ChannelEvent, channel},
    utils::{Physical, Size, Transform},
};

use crate::state::Forge;

type Key = (i32, i32);

#[derive(Default)]
pub struct Wallpaper {
    path: Option<PathBuf>,
    /// Bumped on every change, so late decodes of an old picture are dropped.
    generation: u64,
    pending: HashMap<Key, u64>,
    decoded: HashMap<Key, (u64, Vec<u8>)>,
    textures: HashMap<Key, TextureBuffer<GlesTexture>>,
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

/// The picture to show, given forge.toml's setting.
pub fn resolve(configured: &str) -> Option<PathBuf> {
    let expand = |p: &str| -> PathBuf {
        match p.strip_prefix("~/") {
            Some(rest) => PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(rest),
            None => PathBuf::from(p),
        }
    };
    let candidates = [
        (!configured.is_empty()).then(|| expand(configured)),
        std::fs::read_to_string(state_file()).ok().map(|s| expand(s.trim())),
        Some(PathBuf::from("/usr/share/backgrounds/forge-os/wallpaper.png")),
    ];
    candidates.into_iter().flatten().find(|p| p.is_file())
}

impl Wallpaper {
    pub fn new(configured: &str) -> Self {
        Wallpaper { path: resolve(configured), ..Default::default() }
    }

    pub fn set_path(&mut self, configured: &str) {
        let path = resolve(configured);
        if path != self.path {
            self.path = path;
            self.generation += 1;
            self.pending.clear();
            self.decoded.clear();
            self.textures.clear();
        }
    }
}

impl Forge {
    /// The wallpaper element for an output of `size` pixels; None while it's
    /// still being decoded (the clear colour shows) or with no picture.
    pub fn wallpaper_element(&mut self, renderer: &mut GlesRenderer, size: Size<i32, Physical>) -> Option<TextureRenderElement<GlesTexture>> {
        let key = (size.w, size.h);
        let wp = &mut self.wallpaper;
        let path = wp.path.clone()?;
        if !wp.textures.contains_key(&key) {
            if let Some((generation, rgba)) = wp.decoded.remove(&key) {
                if generation == wp.generation {
                    match TextureBuffer::from_memory(renderer, &rgba, Fourcc::Abgr8888, (size.w, size.h), false, 1, Transform::Normal, None) {
                        Ok(t) => {
                            wp.textures.insert(key, t);
                        }
                        Err(e) => tracing::warn!("wallpaper upload: {e}"),
                    }
                }
            } else if wp.pending.get(&key) != Some(&wp.generation) {
                wp.pending.insert(key, wp.generation);
                let generation = wp.generation;
                let (tx, rx) = channel::<Option<Vec<u8>>>();
                let _ = self.loop_handle.insert_source(rx, move |event, _, state| {
                    if let ChannelEvent::Msg(result) = event {
                        state.wallpaper.pending.remove(&key);
                        if let Some(rgba) = result {
                            state.wallpaper.decoded.insert(key, (generation, rgba));
                            state.request_redraw_all();
                        }
                    }
                });
                std::thread::Builder::new()
                    .name("wallpaper".into())
                    .spawn(move || {
                        let out = decode_cover(&path, key.0 as u32, key.1 as u32);
                        if out.is_none() {
                            tracing::warn!("couldn't load wallpaper {}", path.display());
                        }
                        let _ = tx.send(out);
                    })
                    .ok();
                return None;
            }
        }
        let tex = self.wallpaper.textures.get(&key)?;
        Some(TextureRenderElement::from_texture_buffer((0.0, 0.0), tex, None, None, None, Kind::Unspecified))
    }
}

/// Decodes `path` and scales it to cover w×h (cropping the overflow), as
/// RGBA rows.
fn decode_cover(path: &std::path::Path, w: u32, h: u32) -> Option<Vec<u8>> {
    let img = image::ImageReader::open(path).ok()?.with_guessed_format().ok()?.decode().ok()?;
    let img = img.resize_to_fill(w, h, image::imageops::FilterType::Triangle);
    Some(img.to_rgba8().into_raw())
}
