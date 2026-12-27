//! Striker: does things on the desktop when asked in plain words, shows what
//! it changed, and can put every change back.
//!
//! A request goes to the instant rules first ([`rules`]); only what they
//! can't place goes to the model on this computer ([`model`]). Both can only
//! name actions from one fixed list ([`action`]), which [`engine`] carries out
//! through the desktop's IPC ([`desktop`]).

pub mod action;
pub mod desktop;
pub mod engine;
pub mod model;
pub mod ollama;
pub mod paths;
pub mod rules;
pub mod session;
pub mod setting;
pub mod testing;
