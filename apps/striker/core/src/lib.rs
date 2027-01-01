//! Striker: does things on the desktop when asked in plain words, shows what
//! it changed, and can put every change back.
//!
//! A request goes to the instant rules first ([`rules`]); only what they
//! can't place goes to the model on this computer ([`model`]). Both can only
//! name actions from one fixed list ([`action`]), which [`engine`] carries out
//! through the desktop's IPC ([`desktop`]).

pub mod access;
pub mod action;
pub mod assistant;
pub mod chat;
pub mod chats;
pub mod desktop;
pub mod engine;
pub mod facts;
pub mod harness;
pub mod model;
pub mod models;
pub mod odysseus;
pub mod ollama;
pub mod paths;
pub mod rules;
pub mod session;
pub mod setting;
pub mod testing;
pub mod tools;
pub mod web;

/// What is never read: the same filter as the launcher's Ask.
#[path = "../../../../de/crates/forge-bridge/src/ask/private.rs"]
pub mod private;
// Its tests' made-up homes.
#[cfg(test)]
#[path = "../../../../de/crates/forge-bridge/src/ask/testing.rs"]
#[allow(dead_code)]
mod ask_testing;
#[cfg(test)]
mod ask {
    pub(crate) use crate::ask_testing as testing;
}
