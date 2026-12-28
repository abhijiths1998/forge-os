//! forge-ipc: the one vocabulary Hearth's programs speak.
//!
//! hearth-comp (the compositor) and hearth-daemon (system services) each
//! listen on a Unix socket; hearth-shell, temper and hearthctl connect
//! to both. Every message is a frame: a 4-byte little-endian length, then
//! that many bytes of MessagePack (serde, struct fields by name).
//!
//! A client says [`ClientMsg::Hello`], may [`ClientMsg::Subscribe`] to
//! events, and sends [`ClientMsg::Request`]s; each request gets exactly one
//! [`ServerMsg::Reply`] with the same id. Events ([`ServerMsg::Event`]) are
//! pushed whenever state changes: nothing polls.

pub mod apps;
pub mod codec;
pub mod config;
pub mod config_io;
pub mod focus;
pub mod legacy;
pub mod msg;
mod save;
pub mod wallpapers;

pub use codec::{Client, FrameDecoder, IpcError, decode, encode, read_frame, write_frame};
pub use config::Config;
pub use config_io::Binding;
pub use msg::*;

/// Bumped when a message changes incompatibly.
pub const PROTOCOL_VERSION: u32 = 1;

fn runtime_dir() -> std::path::PathBuf {
    std::env::var_os("XDG_RUNTIME_DIR")
        .map(Into::into)
        .unwrap_or_else(std::env::temp_dir)
}

/// The compositor's socket: `$FORGE_SOCK`, else `$XDG_RUNTIME_DIR/forge.sock`.
/// A nested compositor (for development) uses `forge-<wayland display>.sock`
/// and exports `FORGE_SOCK` to what it starts.
pub fn comp_socket() -> std::path::PathBuf {
    std::env::var_os("FORGE_SOCK")
        .map(Into::into)
        .unwrap_or_else(|| runtime_dir().join("forge.sock"))
}

/// The daemon's socket: `$FORGE_DAEMON_SOCK`, else
/// `$XDG_RUNTIME_DIR/forge-daemon.sock`.
pub fn daemon_socket() -> std::path::PathBuf {
    std::env::var_os("FORGE_DAEMON_SOCK")
        .map(Into::into)
        .unwrap_or_else(|| runtime_dir().join("forge-daemon.sock"))
}
