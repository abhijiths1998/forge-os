//! The sound files, decoded by libsndfile (libpulse brings it): Ogg Vorbis or
//! WAV, one channel or two. Only for Forge's own files: a program's
//! `sound-file` goes through the plain reader in sounds.rs.

use std::{
    ffi::{CString, c_char, c_int, c_void},
    os::unix::ffi::OsStrExt,
    path::Path,
};

use crate::sounds::Pcm;

#[repr(C)]
#[derive(Default)]
struct Info {
    frames: i64,
    samplerate: c_int,
    channels: c_int,
    format: c_int,
    sections: c_int,
    seekable: c_int,
}

const READ: c_int = 0x10;
/// Samples over full scale are held there, not wrapped round.
const SET_CLIPPING: c_int = 0x10C0;
/// The longest sound of ours that is played.
const LONGEST_SECS: i64 = 8;

#[link(name = "sndfile")]
unsafe extern "C" {
    fn sf_open(path: *const c_char, mode: c_int, info: *mut Info) -> *mut c_void;
    fn sf_command(file: *mut c_void, command: c_int, data: *mut c_void, size: c_int) -> c_int;
    fn sf_readf_short(file: *mut c_void, to: *mut i16, frames: i64) -> i64;
    fn sf_close(file: *mut c_void) -> c_int;
}

pub fn read(path: &Path) -> Option<Pcm> {
    // A regular file only: opening a pipe would wait for its writer.
    if !path.is_file() {
        return None;
    }
    let name = CString::new(path.as_os_str().as_bytes()).ok()?;
    let mut info = Info::default();
    // SAFETY: a C string and a zeroed SF_INFO, as reading asks for.
    let file = unsafe { sf_open(name.as_ptr(), READ, &mut info) };
    if file.is_null() {
        return None;
    }
    let ok = (1..=2).contains(&info.channels) && (8000..=96000).contains(&info.samplerate) && (1..=i64::from(info.samplerate) * LONGEST_SECS).contains(&info.frames);
    let samples = ok.then(|| {
        let mut samples = vec![0i16; (info.frames * i64::from(info.channels)) as usize];
        // SAFETY: room for the frames asked for, of the file's channels; the
        // command takes its flag in `size` and no data.
        let got = unsafe {
            sf_command(file, SET_CLIPPING, std::ptr::null_mut(), 1);
            sf_readf_short(file, samples.as_mut_ptr(), info.frames)
        };
        samples.truncate(got.max(0) as usize * info.channels as usize);
        samples
    });
    // SAFETY: opened above, closed once.
    unsafe { sf_close(file) };
    let data: Vec<u8> = samples?.iter().flat_map(|s| s.to_le_bytes()).collect();
    (!data.is_empty()).then(|| Pcm { rate: info.samplerate as u32, channels: info.channels as u8, data })
}
