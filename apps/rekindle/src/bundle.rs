//! How the user's side hands files to the root part: one stream on standard
//! input, so that no path of anyone's choosing is ever given to root, and root
//! checks its own copy, which nobody else can change.

use std::io::{self, Read, Write};

pub const MAGIC: &[u8] = b"RKDL1\n";

pub fn start(w: &mut impl Write) -> io::Result<()> {
    w.write_all(MAGIC)
}

pub fn entry(w: &mut impl Write, name: &str, size: u64, data: &mut impl Read) -> io::Result<()> {
    w.write_all(&(name.len() as u16).to_le_bytes())?;
    w.write_all(name.as_bytes())?;
    w.write_all(&size.to_le_bytes())?;
    if io::copy(&mut data.take(size), w)? != size {
        return Err(io::Error::other(format!("{name} got shorter while it was read")));
    }
    Ok(())
}

pub fn end(w: &mut impl Write) -> io::Result<()> {
    w.write_all(&0u16.to_le_bytes())?;
    w.flush()
}

pub fn expect_start(r: &mut impl Read) -> io::Result<()> {
    let mut m = [0; 6];
    r.read_exact(&mut m)?;
    if m != MAGIC {
        return Err(io::Error::other("not an update"));
    }
    Ok(())
}

/// The next entry's name and size; None at the end. The caller reads exactly
/// that many bytes.
pub fn next(r: &mut impl Read) -> io::Result<Option<(String, u64)>> {
    let mut n = [0; 2];
    r.read_exact(&mut n)?;
    let n = u16::from_le_bytes(n) as usize;
    if n == 0 {
        return Ok(None);
    }
    if n > 256 {
        return Err(io::Error::other("a name is too long"));
    }
    let mut name = vec![0; n];
    r.read_exact(&mut name)?;
    let mut size = [0; 8];
    r.read_exact(&mut size)?;
    let name = String::from_utf8(name).map_err(|_| io::Error::other("a name is not text"))?;
    Ok(Some((name, u64::from_le_bytes(size))))
}
