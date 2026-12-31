//! Pictures other programs hand us, by name or as pixels. The shell only ever
//! reads copies written here: a path it was given could be a device that never
//! ends, a pipe nobody writes to, or a file made to exhaust a decoder.

use std::{
    fs::{self, File, OpenOptions},
    io::{self, Cursor, Read},
    os::{
        fd::AsRawFd,
        unix::fs::OpenOptionsExt,
    },
    path::{Path, PathBuf},
};

use image::{DynamicImage, ImageReader, Limits, RgbImage, RgbaImage};

use crate::app_tiles::drawn_svg;

/// The largest picture file that is read.
const MAX_FILE: u64 = 8 << 20;
/// The largest side and memory a picture may decode to.
const MAX_SIDE: u32 = 4096;
const MAX_ALLOC: u64 = 64 << 20;
/// The same for pixels sent over the bus.
const MAX_RAW_SIDE: usize = 2048;
const MAX_RAW_BYTES: usize = 16 << 20;

/// The local file a path or `file:` URL names. Anything else, the web
/// included, is nothing: nothing is ever fetched.
pub fn local(value: &str) -> Option<PathBuf> {
    let Some(url) = value.strip_prefix("file://") else {
        return value.starts_with('/').then(|| value.into());
    };
    let url = url.strip_prefix("localhost").unwrap_or(url).as_bytes();
    if url.first() != Some(&b'/') {
        return None;
    }
    let (mut out, mut i) = (Vec::with_capacity(url.len()), 0);
    while i < url.len() {
        let coded = (url[i] == b'%')
            .then(|| url.get(i + 1..i + 3))
            .flatten()
            .and_then(|h| std::str::from_utf8(h).ok())
            .and_then(|h| u8::from_str_radix(h, 16).ok());
        out.push(coded.unwrap_or(url[i]));
        i += if coded.is_some() { 3 } else { 1 };
    }
    Some(PathBuf::from(<std::ffi::OsString as std::os::unix::ffi::OsStringExt>::from_vec(out)))
}

/// A regular file's bytes, if it is no larger than allowed. What else the name
/// may lead to is looked at without being opened.
pub fn read(path: &Path) -> Option<Vec<u8>> {
    let held = OpenOptions::new().read(true).custom_flags(libc::O_PATH).open(path).ok()?;
    let meta = held.metadata().ok()?;
    if !meta.is_file() || meta.len() > MAX_FILE {
        return None;
    }
    let file: File = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOCTTY)
        .open(format!("/proc/self/fd/{}", held.as_raw_fd()))
        .ok()?;
    let mut bytes = Vec::new();
    // Read with a limit: a file may grow, or not say how long it is.
    file.take(MAX_FILE + 1).read_to_end(&mut bytes).ok()?;
    (bytes.len() as u64 <= MAX_FILE).then_some(bytes)
}

fn png(picture: DynamicImage, side: u32) -> Option<Vec<u8>> {
    let picture = if picture.width() > side || picture.height() > side { picture.thumbnail(side, side) } else { picture };
    let mut out = Cursor::new(Vec::new());
    DynamicImage::ImageRgba8(picture.into_rgba8()).write_to(&mut out, image::ImageFormat::Png).ok()?;
    Some(out.into_inner())
}

/// The picture in a file, decoded and made into our own PNG no larger than
/// `side`; `None` for anything that isn't a reasonable picture.
pub fn from_file(path: &Path, side: u32) -> Option<Vec<u8>> {
    let bytes = read(path)?;
    if bytes.trim_ascii_start().starts_with(b"<") {
        return drawn_svg(&bytes);
    }
    let mut reader = ImageReader::new(Cursor::new(bytes)).with_guessed_format().ok()?;
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_SIDE);
    limits.max_image_height = Some(MAX_SIDE);
    limits.max_alloc = Some(MAX_ALLOC);
    reader.limits(limits);
    png(reader.decode().ok()?, side)
}

/// The `(iiibiiay)` of a notification's image data, checked before anything is
/// sized by it.
pub fn from_pixels(width: i32, height: i32, rowstride: i32, bits: i32, channels: i32, data: &[u8], side: u32) -> Option<Vec<u8>> {
    let (w, h, stride) = (usize::try_from(width).ok()?, usize::try_from(height).ok()?, usize::try_from(rowstride).ok()?);
    if bits != 8 || !(3..=4).contains(&channels) || !(1..=MAX_RAW_SIDE).contains(&w) || !(1..=MAX_RAW_SIDE).contains(&h) {
        return None;
    }
    let row = w.checked_mul(channels as usize)?;
    let needed = stride.checked_mul(h - 1)?.checked_add(row)?;
    if stride < row || needed > data.len() || data.len() > MAX_RAW_BYTES {
        return None;
    }
    let mut pixels = Vec::with_capacity(row * h);
    for y in 0..h {
        pixels.extend_from_slice(&data[y * stride..y * stride + row]);
    }
    let picture = if channels == 4 {
        DynamicImage::ImageRgba8(RgbaImage::from_raw(w as u32, h as u32, pixels)?)
    } else {
        DynamicImage::ImageRgb8(RgbImage::from_raw(w as u32, h as u32, pixels)?)
    };
    png(picture, side)
}

/// Written beside and moved into place, so that it is never read half made.
pub fn save(path: &Path, bytes: &[u8]) -> io::Result<()> {
    fs::create_dir_all(path.parent().ok_or(io::ErrorKind::InvalidInput)?)?;
    let part = path.with_extension("part");
    fs::write(&part, bytes)?;
    fs::rename(part, path)
}

/// Removes the oldest of `dir`'s files named `prefix…` until `keep` are left.
pub fn keep_newest(dir: &Path, prefix: &str, keep: usize) {
    let mut ours: Vec<_> = fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.file_name().to_string_lossy().starts_with(prefix))
        .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
        .collect();
    ours.sort();
    let over = ours.len().saturating_sub(keep);
    for (_, path) in ours.into_iter().take(over) {
        let _ = fs::remove_file(path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    #[test]
    fn only_reasonable_regular_files_are_copied() {
        let dir = std::env::temp_dir().join(format!("hearth-picture-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let good = from_pixels(600, 300, 1800, 8, 3, &[90; 540_000], 4096).unwrap();
        fs::write(dir.join("good.png"), &good).unwrap();
        let copy = from_file(&dir.join("good.png"), 256).unwrap();
        let shape = image::load_from_memory(&copy).unwrap();
        assert_eq!((shape.width(), shape.height()), (256, 128));
        // A link to an endless device, a pipe nobody writes to, a folder, a
        // file too long, and one that says it is enormous.
        symlink("/dev/zero", dir.join("zero.png")).unwrap();
        let pipe = std::ffi::CString::new(dir.join("pipe.png").into_os_string().into_encoded_bytes()).unwrap();
        // SAFETY: a plain mkfifo of a path that outlives the call.
        assert_eq!(unsafe { libc::mkfifo(pipe.as_ptr(), 0o600) }, 0);
        File::create(dir.join("long.png")).unwrap().set_len(MAX_FILE + 1).unwrap();
        let mut bomb = good.clone();
        bomb[16..24].copy_from_slice(&[0, 0, 0x75, 0x30, 0, 0, 0x75, 0x30]);
        fs::write(dir.join("bomb.png"), bomb).unwrap();
        for bad in ["zero.png", "pipe.png", "long.png", "bomb.png", ".", "missing.png"] {
            assert!(from_file(&dir.join(bad), 256).is_none(), "{bad}");
        }
        // An SVG reads nothing but itself.
        let svg = format!("<svg xmlns='http://www.w3.org/2000/svg' width='8' height='8'><image width='8' height='8' href='{}'/></svg>", dir.join("good.png").display());
        fs::write(dir.join("a.svg"), svg).unwrap();
        assert!(from_file(&dir.join("a.svg"), 256).is_none());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn pixels_are_checked_before_they_are_believed() {
        let data = [200u8; 64];
        assert!(from_pixels(2, 2, 8, 8, 4, &data, 256).is_some());
        for (w, h, stride, bits, channels) in [
            (2, 2, 8, 16, 4),
            (0, 2, 8, 8, 4),
            (-2, 2, 8, 8, 4),
            (2, 2, 4, 8, 4),
            (2, 2, -8, 8, 4),
            (i32::MAX, i32::MAX, i32::MAX, 8, 4),
            (3000, 1, 12000, 8, 4),
            (2, 2000, i32::MAX, 8, 4),
            (8, 8, 32, 8, 4),
        ] {
            assert!(from_pixels(w, h, stride, bits, channels, &data, 256).is_none(), "{w}x{h} {stride}");
        }
    }

    #[test]
    fn only_local_files_are_named() {
        assert_eq!(local("/a b"), Some("/a b".into()));
        assert_eq!(local("file:///a%20b"), Some("/a b".into()));
        assert_eq!(local("file://localhost/x"), Some("/x".into()));
        for no in ["http://example.invalid/a.png", "https://x/y", "data:image/png;base64,AA", "file://other/x", "firefox", "a/b"] {
            assert_eq!(local(no), None, "{no}");
        }
    }
}
