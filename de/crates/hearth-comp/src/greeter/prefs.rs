//! A person's look on the login screen: the wallpaper, theme, keyboard and
//! screen scales their own session copies to
//! /var/lib/forge-login/users/<uid>/ (`hearth-comp --publish-login`).
//!
//! The greeter treats all of it as hostile: nothing is followed through a
//! link, a file must be the person's own and small, a picture is a JPEG
//! within limits, every value is checked. Anything wrong means the default.

use crate::glass::Look;
use std::{
    ffi::CString,
    fs::File,
    io::{Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::{ffi::OsStrExt, fs::MetadataExt, fs::OpenOptionsExt, fs::PermissionsExt},
    },
    path::{Path, PathBuf},
};

use image::{ImageDecoder, RgbImage, codecs::jpeg::JpegEncoder};
use serde_json::{Value, json};

pub const STATE: &str = "var/lib/forge-login";
const PREFS: &str = "prefs.json";
const PICTURE: &str = "wallpaper.jpg";
const MAX_PREFS: u64 = 64 << 10;
const MAX_PICTURE: u64 = 8 << 20;
/// No screen needs more; the decoder is told to refuse beyond it.
const MAX_SIDE: u32 = 4096;

#[derive(Default)]
pub struct Prefs {
    /// theme.json's object (Theme::from_json keeps it in range).
    pub theme: Value,
    pub layout: Option<String>,
    pub variant: String,
    pub options: String,
    /// (output name, scale)
    pub scales: Vec<(String, f64)>,
    /// forge.toml's effects.look ("" for the computer's tier).
    pub look: String,
    pub clock24: bool,
    pub picture: Option<RgbImage>,
}

fn open_at(dir: Option<&File>, name: &std::ffi::OsStr, flags: i32) -> Option<File> {
    let name = CString::new(name.as_bytes()).ok()?;
    let at = dir.map_or(libc::AT_FDCWD, |d| d.as_raw_fd());
    // SAFETY: a C string and flags that create nothing.
    let fd = unsafe { libc::openat(at, name.as_ptr(), flags | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK) };
    // SAFETY: a new descriptor, ours alone.
    (fd >= 0).then(|| unsafe { File::from_raw_fd(fd) })
}

/// A regular file of `owner`'s in `dir`, whole, if it is no bigger than `max`.
fn read_owned(dir: &File, name: &str, owner: u32, max: u64) -> Option<Vec<u8>> {
    let file = open_at(Some(dir), name.as_ref(), libc::O_RDONLY)?;
    let meta = file.metadata().ok()?;
    if !meta.is_file() || meta.uid() != owner || meta.len() > max {
        return None;
    }
    let mut out = Vec::with_capacity(meta.len() as usize + 1);
    file.take(max + 1).read_to_end(&mut out).ok()?;
    (out.len() as u64 <= max).then_some(out)
}

fn xkb_name(text: &Value, extra: &str, max: usize) -> Option<String> {
    let s = text.as_str()?;
    (s.len() <= max && s.chars().all(|c| c.is_ascii_alphanumeric() || extra.contains(c))).then(|| s.to_string())
}

fn picture(bytes: &[u8]) -> Option<RgbImage> {
    std::panic::catch_unwind(|| {
        let mut decoder = image::codecs::jpeg::JpegDecoder::new(std::io::Cursor::new(bytes)).ok()?;
        let (w, h) = decoder.dimensions();
        if w == 0 || h == 0 || w > MAX_SIDE || h > MAX_SIDE {
            return None;
        }
        let mut limits = image::Limits::default();
        limits.max_image_width = Some(MAX_SIDE);
        limits.max_image_height = Some(MAX_SIDE);
        limits.max_alloc = Some(128 << 20);
        decoder.set_limits(limits).ok()?;
        Some(image::DynamicImage::from_decoder(decoder).ok()?.into_rgb8())
    })
    .ok()
    .flatten()
}

/// `uid`'s published look, under `root` (/ but in tests).
pub fn load(root: &Path, uid: u32, user: &str) -> Prefs {
    let mut out = Prefs::default();
    // forge-login names whose each folder is: one left by a deleted account
    // is not shown for the next account with its number.
    let owners = root.join(STATE).join("owners");
    if owners.is_dir() && std::fs::read_to_string(owners.join(uid.to_string())).map_or(true, |who| who.trim() != user) {
        return out;
    }
    // Root's own folders up to `users`; from there on nothing is taken on trust.
    let Some(users) = open_at(None, root.join(STATE).join("users").as_os_str(), libc::O_RDONLY | libc::O_DIRECTORY) else { return out };
    let Some(dir) = open_at(Some(&users), uid.to_string().as_ref(), libc::O_RDONLY | libc::O_DIRECTORY) else { return out };
    if dir.metadata().map(|m| m.uid()).ok() != Some(uid) {
        return out;
    }
    if let Some(json) = read_owned(&dir, PREFS, uid, MAX_PREFS).and_then(|b| serde_json::from_slice::<Value>(&b).ok()) {
        out.theme = if json["theme"].is_object() { json["theme"].clone() } else { Value::Null };
        out.layout = xkb_name(&json["layout"], "_-,", 40).filter(|l| !l.is_empty());
        out.variant = xkb_name(&json["variant"], "_-,()", 64).unwrap_or_default();
        out.options = xkb_name(&json["options"], "_-,():", 128).unwrap_or_default();
        out.look = json["look"].as_str().filter(|l| Look::named(l).is_some()).unwrap_or_default().to_string();
        out.clock24 = json["clock24"].as_bool().unwrap_or(false);
        for (name, scale) in json["scales"].as_object().into_iter().flatten().take(8) {
            if let Some(scale) = scale.as_f64().filter(|_| name.len() <= 32) {
                out.scales.push((name.clone(), scale.clamp(1.0, 3.0)));
            }
        }
    }
    out.picture = read_owned(&dir, PICTURE, uid, MAX_PICTURE).and_then(|b| picture(&b));
    out
}

fn replace(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    let _ = std::fs::remove_file(&tmp);
    // The folder is setgid greeter: group-readable is for the greeter alone.
    let mut file = std::fs::OpenOptions::new().write(true).create_new(true).mode(0o640).open(&tmp)?;
    // Whatever the umask took away.
    file.set_permissions(std::fs::Permissions::from_mode(0o640))?;
    file.write_all(bytes)?;
    std::fs::rename(&tmp, path)
}

fn folder(root: &Path, uid: u32) -> PathBuf {
    root.join(STATE).join("users").join(uid.to_string())
}

/// A picture file as the greeter takes it: a JPEG no bigger than a screen.
fn smaller(path: &Path) -> Option<Vec<u8>> {
    let mut reader = image::ImageReader::open(path).ok()?.with_guessed_format().ok()?;
    let mut limits = image::Limits::default();
    limits.max_alloc = Some(512 << 20);
    reader.limits(limits);
    let mut img = reader.decode().ok()?;
    if img.width() > 3840 || img.height() > 2160 {
        img = img.resize(3840, 2160, image::imageops::FilterType::Triangle);
    }
    for quality in [90, 75] {
        let mut out = Vec::new();
        JpegEncoder::new_with_quality(&mut out, quality).encode_image(&img.to_rgb8()).ok()?;
        if out.len() as u64 <= MAX_PICTURE {
            return Some(out);
        }
    }
    None
}

/// Copies the running user's look for the greeter. Nothing to do (and no
/// error) where forge-login hasn't made them a folder.
pub fn publish(root: &Path) -> std::io::Result<()> {
    // SAFETY: getuid has no preconditions.
    let dir = folder(root, unsafe { libc::getuid() });
    if !dir.is_dir() {
        return Ok(());
    }
    let (config, _) = forge_ipc::Config::load();
    let config_dir = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config"));
    let mut theme = std::fs::read(config_dir.join("forge/theme.json"))
        .ok()
        .and_then(|b| serde_json::from_slice::<Value>(&b).ok())
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({}));
    // What the desktop shows: forge.toml's own look where it says so.
    let a = &config.appearance;
    if !a.follow_forge_theme {
        theme["dark"] = a.dark.into();
        theme["accent"] = a.accent.clone().into();
        theme["cornerRadius"] = a.corner_radius.into();
    }
    if !config.effects.animations {
        theme["animations"] = 0.into();
    }
    let dark = theme["dark"].as_bool().unwrap_or(true);
    let scales: serde_json::Map<String, Value> =
        config.outputs.iter().filter_map(|o| Some((o.name.clone(), json!(o.scale?)))).collect();
    let prefs = json!({
        "theme": theme,
        "layout": config.input.keyboard_layout,
        "variant": config.input.keyboard_variant,
        "options": config.input.keyboard_options,
        "scales": scales,
        "look": config.effects.look,
        "clock24": config.panel.clock_24h,
    });
    replace(&dir.join(PREFS), prefs.to_string().as_bytes())?;
    match crate::wallpaper::candidates(&config.appearance.wallpaper, dark).first().and_then(|s| smaller(&s.path)) {
        Some(jpeg) => replace(&dir.join(PICTURE), &jpeg),
        // A moving or unreadable wallpaper: the lake, not last week's picture.
        None => {
            let _ = std::fs::remove_file(dir.join(PICTURE));
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn uid() -> u32 {
        // SAFETY: getuid has no preconditions.
        unsafe { libc::getuid() }
    }

    fn rig(name: &str) -> (PathBuf, PathBuf) {
        let root = std::env::temp_dir().join(format!("hearth-prefs-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let dir = folder(&root, uid());
        std::fs::create_dir_all(&dir).unwrap();
        (root, dir)
    }

    fn jpeg(w: u32, h: u32) -> Vec<u8> {
        let mut out = Vec::new();
        JpegEncoder::new_with_quality(&mut out, 80).encode_image(&RgbImage::from_pixel(w, h, image::Rgb([200, 90, 40]))).unwrap();
        out
    }

    #[test]
    fn good_values_come_through_and_bad_ones_do_not() {
        let (root, dir) = rig("values");
        let long = "a".repeat(41);
        std::fs::write(dir.join(PREFS), format!(r#"{{"theme":{{"dark":false}},"layout":"us,in","variant":",eng","options":"grp:alt_shift_toggle","scales":{{"eDP-1":9,"x":"big"}}}}"#)).unwrap();
        std::fs::write(dir.join(PICTURE), jpeg(64, 36)).unwrap();
        let p = load(&root, uid(), "asha");
        assert_eq!(p.theme["dark"], false);
        assert_eq!((p.layout.as_deref(), p.variant.as_str(), p.options.as_str()), (Some("us,in"), ",eng", "grp:alt_shift_toggle"));
        assert_eq!(p.scales, [("eDP-1".to_string(), 3.0)]);
        assert_eq!(p.picture.unwrap().dimensions(), (64, 36));
        std::fs::write(dir.join(PREFS), format!(r#"{{"theme":[1],"layout":"{long}","variant":"a b","options":"$(x)"}}"#)).unwrap();
        let p = load(&root, uid(), "asha");
        assert!(p.theme.is_null() && p.layout.is_none() && p.variant.is_empty() && p.options.is_empty());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn hostile_files_are_left_alone() {
        let (root, dir) = rig("hostile");
        let elsewhere = root.join("secret.jpg");
        std::fs::write(&elsewhere, jpeg(8, 8)).unwrap();
        let picture = dir.join(PICTURE);
        let shown = || load(&root, uid(), "asha").picture.is_some();
        // A link, to a perfectly good picture.
        std::os::unix::fs::symlink(&elsewhere, &picture).unwrap();
        assert!(!shown());
        std::fs::remove_file(&picture).unwrap();
        // A named pipe must not hang the screen.
        let c = CString::new(picture.as_os_str().as_bytes()).unwrap();
        // SAFETY: a C string.
        assert_eq!(unsafe { libc::mkfifo(c.as_ptr(), 0o600) }, 0);
        assert!(!shown());
        std::fs::remove_file(&picture).unwrap();
        std::fs::create_dir(&picture).unwrap();
        assert!(!shown());
        std::fs::remove_dir(&picture).unwrap();
        // Too big a file, too big a picture, not a JPEG, cut short.
        File::create(&picture).unwrap().set_len(MAX_PICTURE + 1).unwrap();
        assert!(!shown());
        std::fs::write(&picture, jpeg(MAX_SIDE + 8, 8)).unwrap();
        assert!(!shown());
        let mut png = Vec::new();
        RgbImage::new(4, 4).write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png).unwrap();
        std::fs::write(&picture, png).unwrap();
        assert!(!shown());
        std::fs::write(&picture, &jpeg(64, 64)[..40]).unwrap();
        assert!(!shown());
        std::fs::write(&picture, "junk").unwrap();
        assert!(!shown());
        // Someone else's files: here, ours read as if for another account.
        std::fs::write(&picture, jpeg(8, 8)).unwrap();
        assert!(shown());
        let other = folder(&root, uid() + 1);
        std::fs::create_dir_all(&other).unwrap();
        std::fs::write(other.join(PICTURE), jpeg(8, 8)).unwrap();
        // A folder that is another account's by name shows nothing.
        std::fs::create_dir_all(root.join(STATE).join("owners")).unwrap();
        std::fs::write(root.join(STATE).join("owners").join(uid().to_string()), "asha\n").unwrap();
        assert!(load(&root, uid(), "asha").picture.is_some());
        assert!(load(&root, uid(), "cyn").picture.is_none());
        assert!(load(&root, uid() + 1, "asha").picture.is_none());
        // The person's folder swapped for a link.
        std::fs::remove_dir_all(&dir).unwrap();
        let real = root.join("real");
        std::fs::create_dir(&real).unwrap();
        std::fs::write(real.join(PICTURE), jpeg(8, 8)).unwrap();
        std::os::unix::fs::symlink(&real, &dir).unwrap();
        assert!(!shown());
        std::fs::remove_dir_all(root).unwrap();
    }
}
