//! forge_bridge: what the Flutter shell and settings use to talk to
//! hearth-comp and hearth-daemon (generated Dart bindings via
//! flutter_rust_bridge v2; the types are forge-ipc's own).

pub mod api;
mod admin;
mod ask;
mod frb_generated;
mod prompter;
