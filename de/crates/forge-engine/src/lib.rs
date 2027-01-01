//! The model on this computer, for every Forge app.
//!
//! * [`settings`]: which engine, from mind.conf;
//! * [`http`]: a small client for a server on this computer, and nowhere else;
//! * [`chat`]: one conversation turn, with tools, on either engine;
//! * [`llama`]: llama.cpp's command line and log;
//! * [`strong`]: colibri or llama.cpp, in a box, started on demand and stopped
//!   when idle;
//! * [`host`]: the one process that holds the model for everyone.

pub mod chat;
pub mod host;
pub mod http;
pub mod llama;
pub mod settings;
pub mod strong;
pub mod system;
