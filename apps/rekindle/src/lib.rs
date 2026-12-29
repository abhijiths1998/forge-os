//! Rekindle: updates over the air. The download is untrusted until the root
//! part has checked it itself (docs/UPDATES.md).

pub mod bundle;
pub mod client;
pub mod plan;
pub mod progress;
pub mod root;
pub mod session;
pub mod sys;

/// Signatures and the rules of the feed, shared with the setup.
pub use rekindle_feed as feed;
