//! Capturing the screen: Forge's own wlr-screencopy (what grim, Hallmark,
//! OBS and xdg-desktop-portal-wlr's screen sharing use), and the IPC
//! screenshot. Both draw the output again into an offscreen texture and
//! read it back, so they never disturb what's on screen.
//!
//! Copies go into the client's shm buffer as XRGB8888, which every
//! client takes. A copy is done at the output's next frame.

use smithay::{
    backend::{
        allocator::Fourcc,
        renderer::{Bind, ExportMem, Offscreen, TextureMapping, damage::OutputDamageTracker, element::RenderElement, gles::{GlesRenderer, GlesTexture}},
    },
    output::Output,
    reexports::{
        wayland_protocols_wlr::screencopy::v1::server::{
            zwlr_screencopy_frame_v1::{self, Flags, ZwlrScreencopyFrameV1},
            zwlr_screencopy_manager_v1::{self, ZwlrScreencopyManagerV1},
        },
        wayland_server::{
            Client, DataInit, Dispatch, DisplayHandle, GlobalDispatch, New, Resource,
            backend::ClientId,
            protocol::{wl_buffer::WlBuffer, wl_shm},
        },
    },
    utils::{Physical, Rectangle, Size, Transform},
    wayland::shm::with_buffer_contents_mut,
};

use crate::{glass::Glass, render, state::Forge};

/// Draws `output` offscreen and returns `region` of it as RGBA rows, top
/// row first.
pub fn capture(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>, region: Rectangle<i32, Physical>) -> Result<Vec<u8>, Box<dyn std::error::Error>> {
    let size = output.current_mode().map(|m| m.size).ok_or("no mode")?;
    let elements = render::elements(state, renderer, output, glass);
    let scale = output.current_scale().fractional_scale();
    let clear = if state.theme.theme.dark { [0.10, 0.11, 0.20, 1.0] } else { [0.90, 0.91, 0.96, 1.0] };
    let all = offscreen(renderer, size, scale, &elements, clear)?;
    let r = region.intersection(Rectangle::from_size(size)).ok_or("region off screen")?;
    let mut out = Vec::with_capacity(r.size.w as usize * r.size.h as usize * 4);
    for y in r.loc.y as usize..(r.loc.y + r.size.h) as usize {
        let start = (y * size.w as usize + r.loc.x as usize) * 4;
        out.extend_from_slice(&all[start..start + r.size.w as usize * 4]);
    }
    Ok(out)
}

/// Draws `elements` into a texture of `size` and reads it back as opaque
/// RGBA rows, top row first.
pub fn offscreen<E: RenderElement<GlesRenderer>>(renderer: &mut GlesRenderer, size: Size<i32, Physical>, scale: f64, elements: &[E], clear: [f32; 4]) -> Result<Vec<u8>, Box<dyn std::error::Error>> {
    let mut texture: GlesTexture = renderer.create_buffer(Fourcc::Abgr8888, (size.w, size.h).into())?;
    let mut tracker = OutputDamageTracker::new(size, scale, Transform::Normal);
    let mut target = renderer.bind(&mut texture)?;
    tracker.render_output(renderer, &mut target, 0, elements, clear).map_err(|e| format!("{e:?}"))?;
    let (w, h) = (size.w as usize, size.h as usize);
    let mapping = renderer.copy_framebuffer(&target, Rectangle::from_size((size.w, size.h).into()), Fourcc::Abgr8888)?;
    let flipped = mapping.flipped();
    let bytes = renderer.map_texture(&mapping)?;
    let mut out = Vec::with_capacity(w * h * 4);
    for y in 0..h {
        // A texture we drew into reads back the other way up from a window
        // surface's convention.
        let row = if flipped { y } else { h - 1 - y };
        out.extend_from_slice(&bytes[row * w * 4..(row + 1) * w * 4]);
    }
    for px in out.chunks_mut(4) {
        px[3] = 255;
    }
    Ok(out)
}

pub fn save_png(rgba: Vec<u8>, w: u32, h: u32, path: &std::path::Path) -> Result<(), Box<dyn std::error::Error>> {
    let size = tiny_skia::IntSize::from_wh(w, h).ok_or("empty")?;
    tiny_skia::Pixmap::from_vec(rgba, size).ok_or("bad image")?.save_png(path)?;
    Ok(())
}

// --- wlr-screencopy ---------------------------------------------------------------

pub struct ScreencopyState;

impl ScreencopyState {
    pub fn new(dh: &DisplayHandle) -> Self {
        dh.create_global::<Forge, ZwlrScreencopyManagerV1, ()>(3, ());
        ScreencopyState
    }
}

/// A frame waiting for its output's next draw.
pub struct PendingCopy {
    frame: ZwlrScreencopyFrameV1,
    output: Output,
    region: Rectangle<i32, Physical>,
    buffer: WlBuffer,
    with_damage: bool,
}

impl PendingCopy {
    pub fn client(&self) -> Option<ClientId> {
        self.frame.client().map(|c| c.id())
    }
}

/// What a frame object knows before the client hands it a buffer.
pub struct FrameData {
    output: Output,
    region: Rectangle<i32, Physical>,
}

impl GlobalDispatch<ZwlrScreencopyManagerV1, ()> for Forge {
    fn bind(_state: &mut Self, _dh: &DisplayHandle, _client: &Client, resource: New<ZwlrScreencopyManagerV1>, _data: &(), init: &mut DataInit<'_, Self>) {
        init.init(resource, ());
    }

    // A sandboxed app asks the portal, which asks the user.
    fn can_view(client: Client, _data: &()) -> bool {
        crate::vkeyboard::trusted(&client)
    }
}

impl Dispatch<ZwlrScreencopyManagerV1, ()> for Forge {
    fn request(state: &mut Self, _client: &Client, _manager: &ZwlrScreencopyManagerV1, request: zwlr_screencopy_manager_v1::Request, _data: &(), _dh: &DisplayHandle, init: &mut DataInit<'_, Self>) {
        let (frame, output, asked) = match request {
            zwlr_screencopy_manager_v1::Request::CaptureOutput { frame, output, .. } => {
                let Some(output) = Output::from_resource(&output) else { return };
                let size = output.current_mode().map(|m| m.size).unwrap_or_default();
                (frame, output, Rectangle::from_size(size))
            }
            zwlr_screencopy_manager_v1::Request::CaptureOutputRegion { frame, output, x, y, width, height, .. } => {
                let Some(output) = Output::from_resource(&output) else { return };
                let scale = output.current_scale().fractional_scale();
                let r = Rectangle::<i32, smithay::utils::Logical>::new((x, y).into(), (width.max(0), height.max(0)).into()).to_physical_precise_round(scale);
                (frame, output, r)
            }
            zwlr_screencopy_manager_v1::Request::Destroy => return,
            _ => return,
        };
        let _ = state;
        let size = output.current_mode().map(|m| m.size).unwrap_or_default();
        let region = clip(asked, size);
        let frame = init.init(frame, FrameData { output, region: region.unwrap_or_default() });
        let Some(region) = region else {
            frame.failed();
            return;
        };
        let (w, h) = (region.size.w as u32, region.size.h as u32);
        frame.buffer(wl_shm::Format::Xrgb8888, w, h, w * 4);
        if frame.version() >= 3 {
            frame.buffer_done();
        }
    }
}

impl Dispatch<ZwlrScreencopyFrameV1, FrameData> for Forge {
    fn request(state: &mut Self, client: &Client, frame: &ZwlrScreencopyFrameV1, request: zwlr_screencopy_frame_v1::Request, data: &FrameData, _dh: &DisplayHandle, _init: &mut DataInit<'_, Self>) {
        let (buffer, with_damage) = match request {
            zwlr_screencopy_frame_v1::Request::Copy { buffer } => (buffer, false),
            zwlr_screencopy_frame_v1::Request::CopyWithDamage { buffer } => (buffer, true),
            _ => return,
        };
        if !state.screen_captured(client) {
            frame.failed();
            return;
        }
        state.screencopies.push(PendingCopy { frame: frame.clone(), output: data.output.clone(), region: data.region, buffer, with_damage });
        // A plain copy is wanted now, and an idle screen draws nothing by
        // itself. (With damage, it waits for some.)
        if !with_damage {
            state.request_redraw_all();
        }
    }
}

impl Forge {
    /// That client was told to stop: its waiting copies fail.
    pub fn fail_copies_of(&mut self, client: &ClientId) {
        self.screencopies.retain(|c| {
            let theirs = c.client().as_ref() == Some(client);
            if theirs && c.frame.is_alive() {
                c.frame.failed();
            }
            !theirs
        });
    }

    /// `output` is gone: its waiting copies will never be drawn.
    pub fn fail_screencopies(&mut self, output: &Output) {
        self.screen_capture_gone(output);
        self.screencopies.retain(|c| {
            let gone = &c.output == output;
            if gone && c.frame.is_alive() {
                c.frame.failed();
            }
            !gone
        });
    }

    /// Answers the copies waiting on `output`. Called by the backends after
    /// a frame, with the renderer free.
    pub fn fulfil_screencopies(&mut self, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>) {
        let (mine, rest): (Vec<_>, Vec<_>) = std::mem::take(&mut self.screencopies).into_iter().partition(|c| &c.output == output);
        self.screencopies = rest;
        for copy in mine {
            if !copy.frame.is_alive() {
                continue;
            }
            let pixels = match capture(self, renderer, output, glass, copy.region) {
                Ok(p) => p,
                Err(e) => {
                    tracing::warn!("screencopy: {e}");
                    copy.frame.failed();
                    continue;
                }
            };
            let (w, h) = (copy.region.size.w as usize, copy.region.size.h as usize);
            // Clients apply the output's transform to what they get; the
            // nested window's output is vertically flipped, so send it that way.
            let flip = output.current_transform() == Transform::Flipped180;
            // The screen may have shrunk since the region was agreed.
            if pixels.len() != w * h * 4 {
                copy.frame.failed();
                continue;
            }
            if !write_shm(&copy.buffer, &pixels, w, h, flip) {
                copy.frame.failed();
                continue;
            }
            copy.frame.flags(Flags::empty());
            if copy.with_damage {
                copy.frame.damage(0, 0, w as u32, h as u32);
            }
            let now = now();
            copy.frame.ready((now.0 >> 32) as u32, now.0 as u32, now.1);
        }
    }
}

/// Writes top-row-first RGBA into a client's shm buffer as XRGB8888,
/// upside down with `flip`. False if the buffer isn't what was agreed.
pub fn write_shm(buffer: &WlBuffer, pixels: &[u8], w: usize, h: usize, flip: bool) -> bool {
    let written = with_buffer_contents_mut(buffer, |ptr, len, d| {
        if d.width as usize != w || d.height as usize != h || !matches!(d.format, wl_shm::Format::Xrgb8888 | wl_shm::Format::Argb8888) || !fits(len, d.offset, d.stride, w, h) {
            return false;
        }
        let dst = unsafe { std::slice::from_raw_parts_mut(ptr.add(d.offset as usize), len - d.offset as usize) };
        for y in 0..h {
            let sy = if flip { h - 1 - y } else { y };
            for x in 0..w {
                let s = (sy * w + x) * 4;
                let o = y * d.stride as usize + x * 4;
                // RGBA to XRGB8888 (B, G, R, X in memory).
                dst[o] = pixels[s + 2];
                dst[o + 1] = pixels[s + 1];
                dst[o + 2] = pixels[s];
                dst[o + 3] = 255;
            }
        }
        true
    });
    matches!(written, Ok(true))
}

/// A picture no wider or taller than `most`, each pixel the mean of those it
/// stands for.
pub fn shrink(rgba: &[u8], size: Size<i32, Physical>, most: i32) -> (Vec<u8>, Size<i32, Physical>) {
    let (w, h) = (size.w.max(1) as usize, size.h.max(1) as usize);
    let step = w.max(h).div_ceil(most.max(1) as usize).max(1);
    let (tw, th) = ((w / step).max(1), (h / step).max(1));
    let mut out = Vec::with_capacity(tw * th * 4);
    for ty in 0..th {
        for tx in 0..tw {
            let mut sum = [0u32; 4];
            let mut n = 0;
            for y in (ty * step..).take(step).take_while(|y| *y < h) {
                for x in (tx * step..).take(step).take_while(|x| *x < w) {
                    for (s, v) in sum.iter_mut().zip(&rgba[(y * w + x) * 4..]) {
                        *s += *v as u32;
                    }
                    n += 1;
                }
            }
            out.extend(sum.map(|s| (s / n) as u8));
        }
    }
    (out, (tw as i32, th as i32).into())
}

/// The part of `asked` that is on a screen of `size`; None if none is. A
/// client names any numbers it likes.
fn clip(asked: Rectangle<i32, Physical>, size: smithay::utils::Size<i32, Physical>) -> Option<Rectangle<i32, Physical>> {
    let x = asked.loc.x.clamp(0, size.w.max(0));
    let y = asked.loc.y.clamp(0, size.h.max(0));
    let w = asked.loc.x.saturating_add(asked.size.w).clamp(0, size.w.max(0)) - x;
    let h = asked.loc.y.saturating_add(asked.size.h).clamp(0, size.h.max(0)) - y;
    (w > 0 && h > 0).then(|| Rectangle::new((x, y).into(), (w, h).into()))
}

/// Whether `w`×`h` 4-byte pixels fit the client's buffer, checked here as
/// well as by the pool, because what follows writes through a raw pointer.
fn fits(len: usize, offset: i32, stride: i32, w: usize, h: usize) -> bool {
    let (Ok(offset), Ok(stride)) = (usize::try_from(offset), usize::try_from(stride)) else { return false };
    stride >= w * 4 && h.checked_mul(stride).and_then(|n| n.checked_add(offset)).is_some_and(|end| end <= len)
}

pub fn now() -> (u64, u32) {
    let t = smithay::reexports::rustix::time::clock_gettime(smithay::reexports::rustix::time::ClockId::Monotonic);
    (t.tv_sec as u64, t.tv_nsec as u32)
}

/// ~/Pictures/Screenshots/Screenshot_YYYY-MM-DD_HH-MM-SS.png
pub fn default_screenshot_path() -> std::path::PathBuf {
    let home = std::path::PathBuf::from(std::env::var_os("HOME").unwrap_or_default());
    let pictures = std::process::Command::new("xdg-user-dir")
        .arg("PICTURES")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| std::path::PathBuf::from(s.trim()))
        .filter(|p| !p.as_os_str().is_empty() && p != &home)
        .unwrap_or_else(|| home.join("Pictures"));
    pictures.join("Screenshots").join(chrono::Local::now().format("Screenshot_%Y-%m-%d_%H-%M-%S.png").to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn r(x: i32, y: i32, w: i32, h: i32) -> Rectangle<i32, Physical> {
        Rectangle::new((x, y).into(), (w, h).into())
    }

    #[test]
    fn a_copy_stays_on_the_screen() {
        let screen = (800, 600).into();
        assert_eq!(clip(r(0, 0, 800, 600), screen), Some(r(0, 0, 800, 600)));
        assert_eq!(clip(r(-50, 500, 200, 200), screen), Some(r(0, 500, 150, 100)));
        assert_eq!(clip(r(900, 0, 10, 10), screen), None);
        assert_eq!(clip(r(0, 0, 0, 10), screen), None);
        assert_eq!(clip(r(i32::MAX, 0, i32::MAX, 10), screen), None);
    }

    #[test]
    fn a_short_buffer_is_refused() {
        assert!(fits(400, 0, 40, 10, 10));
        assert!(!fits(400, 0, 10, 10, 10), "stride shorter than a row");
        assert!(!fits(399, 0, 40, 10, 10));
        assert!(!fits(400, 4, 40, 10, 10));
        assert!(!fits(400, -4, 40, 10, 10));
    }
}
