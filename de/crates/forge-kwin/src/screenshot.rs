//! PNG screenshots through KWin's ScreenShot2 interface. KWin only allows a
//! program whose .desktop file asks for it (session/kwin).

use std::{
    collections::HashMap,
    os::fd::{FromRawFd, OwnedFd},
    path::Path,
};

use forge_ipc::Rect;
use tokio::{io::AsyncReadExt, net::unix::pipe};
use zbus::{Connection, zvariant};

pub enum What {
    Screen(String),
    Area(Rect),
    Window(String),
}

type Results = HashMap<String, zvariant::OwnedValue>;

pub async fn take(conn: &Connection, what: What, path: &Path) -> Result<(), String> {
    let mut fds = [0i32; 2];
    // SAFETY: pipe2 fills two new descriptors that we then own.
    let (read, write) = unsafe {
        if libc::pipe2(fds.as_mut_ptr(), libc::O_CLOEXEC) != 0 {
            return Err(std::io::Error::last_os_error().to_string());
        }
        (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1]))
    };
    let mut pipe = pipe::Receiver::from_owned_fd(read).map_err(|e| e.to_string())?;
    let options: HashMap<&str, zvariant::Value> =
        [("include-decoration", true.into()), ("include-shadow", false.into()), ("native-resolution", true.into())].into();

    let call = async {
        let fd = zvariant::Fd::from(write);
        let (dest, obj, iface) = (Some("org.kde.KWin"), "/org/kde/KWin/ScreenShot2", Some("org.kde.KWin.ScreenShot2"));
        let reply = match &what {
            What::Screen(name) => conn.call_method(dest, obj, iface, "CaptureScreen", &(name, &options, fd)).await,
            What::Area(r) => {
                let (w, h) = (r.w.max(1) as u32, r.h.max(1) as u32);
                conn.call_method(dest, obj, iface, "CaptureArea", &(r.x, r.y, w, h, &options, fd)).await
            }
            What::Window(uuid) => conn.call_method(dest, obj, iface, "CaptureWindow", &(uuid, &options, fd)).await,
        };
        // Our copy of the write end is gone with the message, so the read ends.
        reply.and_then(|m| m.body().deserialize::<Results>()).map_err(|e| e.to_string())
    };
    let mut data = Vec::new();
    let read = async { pipe.read_to_end(&mut data).await.map_err(|e| e.to_string()) };
    let (results, _) = tokio::time::timeout(std::time::Duration::from_secs(5), async { tokio::try_join!(call, read) })
        .await
        .map_err(|_| "KWin didn't deliver the screenshot".to_string())??;

    let num = |k: &str| results.get(k).and_then(|v| u32::try_from(v).ok()).ok_or_else(|| format!("screenshot without {k}"));
    let (w, h, stride, format) = (num("width")?, num("height")?, num("stride")?, num("format")?);
    let rgba = to_rgba(&data, w as usize, h as usize, stride as usize, format)?;
    let path = path.to_path_buf();
    drop(data);
    let saved = tokio::task::spawn_blocking(move || save(&path, w, h, &rgba)).await.map_err(|e| e.to_string())?;
    // Screen-sized buffers: give them back, or glibc keeps them for good.
    // SAFETY: malloc_trim only releases free memory.
    unsafe { libc::malloc_trim(0) };
    saved
}

/// QImage formats: 4-6 are BGRA in memory, 16-18 RGBA.
fn to_rgba(data: &[u8], w: usize, h: usize, stride: usize, format: u32) -> Result<Vec<u8>, String> {
    let bgr = match format {
        4..=6 => true,
        16..=18 => false,
        other => return Err(format!("unknown image format {other}")),
    };
    if data.len() < stride * h || stride < w * 4 {
        return Err("short screenshot".into());
    }
    let mut out = Vec::with_capacity(w * h * 4);
    for row in data.chunks(stride).take(h) {
        for p in row[..w * 4].as_chunks::<4>().0 {
            out.extend_from_slice(&if bgr { [p[2], p[1], p[0], 255] } else { [p[0], p[1], p[2], 255] });
        }
    }
    Ok(out)
}

fn save(path: &Path, w: u32, h: u32, rgba: &[u8]) -> Result<(), String> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    let file = std::io::BufWriter::new(std::fs::File::create(path).map_err(|e| e.to_string())?);
    let mut png = png::Encoder::new(file, w, h);
    png.set_color(png::ColorType::Rgba);
    png.set_compression(png::Compression::Fast);
    png.write_header().and_then(|mut wr| wr.write_image_data(rgba)).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    #[test]
    fn bgra_with_padding() {
        let data = [3, 2, 1, 0, 9, 9, 9, 9];
        assert_eq!(super::to_rgba(&data, 1, 1, 8, 6).unwrap(), [1, 2, 3, 255]);
        assert!(super::to_rgba(&data, 4, 1, 8, 6).is_err());
    }
}
