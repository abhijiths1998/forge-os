//! Synthetic input for automated tests (FORGE_TEST_INPUT=1), through KWin's
//! fake-input protocol. KWin only offers it to trusted programs; test runs
//! turn that check off. A few messages, so spoken by hand.

use std::{
    io::{Read, Write},
    os::unix::net::UnixStream,
    path::PathBuf,
};

const INTERFACE: &str = "org_kde_kwin_fake_input";
const REGISTRY: u32 = 2;
const DEVICE: u32 = 4;

pub struct FakeInput {
    stream: UnixStream,
    next_id: u32,
}

pub(crate) fn string(out: &mut Vec<u8>, s: &str) {
    out.extend_from_slice(&(s.len() as u32 + 1).to_le_bytes());
    out.extend_from_slice(s.as_bytes());
    out.resize(out.len() + 4 - s.len() % 4, 0);
}

pub(crate) fn words(w: &[u32]) -> Vec<u8> {
    w.iter().flat_map(|v| v.to_le_bytes()).collect()
}

impl FakeInput {
    pub fn connect() -> std::io::Result<FakeInput> {
        let name = std::env::var_os("WAYLAND_DISPLAY").unwrap_or_else(|| "wayland-0".into());
        let runtime = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").unwrap_or_default());
        let stream = UnixStream::connect(runtime.join(name))?;
        stream.set_read_timeout(Some(std::time::Duration::from_secs(2)))?;
        // Object ids must be handed out in order: registry 2, first sync 3,
        // the device 4, later syncs from 5.
        let mut me = FakeInput { stream, next_id: 3 };
        me.send(1, 1, &words(&[REGISTRY]))?;
        let mut global = None;
        me.roundtrip(|object, opcode, body| {
            if object == REGISTRY && opcode == 0 && body.len() > 8 {
                let word = |i: usize| u32::from_le_bytes(body[i..i + 4].try_into().unwrap());
                let len = word(4) as usize;
                if body.get(8..8 + len.saturating_sub(1)) == Some(INTERFACE.as_bytes()) {
                    global = Some((word(0), word(body.len() - 4)));
                }
            }
        })?;
        let (name, version) = global.ok_or_else(|| std::io::Error::other("KWin doesn't offer fake input to forge-kwin"))?;
        let mut bind = words(&[name]);
        string(&mut bind, INTERFACE);
        bind.extend(words(&[version.min(4), DEVICE]));
        me.send(REGISTRY, 0, &bind)?;
        let mut auth = Vec::new();
        string(&mut auth, "forge-kwin");
        string(&mut auth, "tests");
        me.send(DEVICE, 0, &auth)?;
        me.next_id = DEVICE + 1;
        me.roundtrip(|_, _, _| {})?;
        Ok(me)
    }

    fn send(&mut self, object: u32, opcode: u16, args: &[u8]) -> std::io::Result<()> {
        let mut msg = words(&[object, ((args.len() as u32 + 8) << 16) | opcode as u32]);
        msg.extend_from_slice(args);
        self.stream.write_all(&msg)
    }

    /// wl_display.sync, then every event up to its answer.
    fn roundtrip(&mut self, mut each: impl FnMut(u32, u16, &[u8])) -> std::io::Result<()> {
        let callback = self.next_id;
        self.next_id += 1;
        self.send(1, 0, &words(&[callback]))?;
        loop {
            let mut head = [0u8; 8];
            self.stream.read_exact(&mut head)?;
            let object = u32::from_le_bytes(head[..4].try_into().unwrap());
            let word = u32::from_le_bytes(head[4..].try_into().unwrap());
            let mut body = vec![0; ((word >> 16) as usize).saturating_sub(8)];
            self.stream.read_exact(&mut body)?;
            if object == callback {
                return Ok(());
            }
            if object == 1 && word as u16 == 0 {
                return Err(std::io::Error::other("Wayland protocol error"));
            }
            each(object, word as u16, &body);
        }
    }

    pub fn key(&mut self, code: u32, pressed: bool) -> std::io::Result<()> {
        self.send(DEVICE, 10, &words(&[code, pressed as u32]))?;
        self.roundtrip(|_, _, _| {})
    }

    pub fn button(&mut self, button: u32, pressed: bool) -> std::io::Result<()> {
        self.send(DEVICE, 2, &words(&[button, pressed as u32]))?;
        self.roundtrip(|_, _, _| {})
    }

    pub fn pointer(&mut self, x: f64, y: f64) -> std::io::Result<()> {
        // wl_fixed: 24.8.
        let fixed = |v: f64| (v * 256.0) as i32 as u32;
        self.send(DEVICE, 9, &words(&[fixed(x), fixed(y)]))?;
        self.roundtrip(|_, _, _| {})
    }
}
