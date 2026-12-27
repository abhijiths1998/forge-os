//! Streams of events and one-shot requests, to both sockets. Each stream
//! runs on its own thread and reconnects (every second) if the compositor
//! or daemon restarts, so the shell never needs restarting itself.

use std::{thread, time::Duration};

use flutter_rust_bridge::frb;
use forge_ipc::{Client, Config, Event, Reply, Request, comp_socket, daemon_socket};

use crate::frb_generated::StreamSink;

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

fn pump(path: std::path::PathBuf, name: &'static str, sink: StreamSink<Event>) {
    thread::spawn(move || {
        loop {
            if let Ok(mut c) = Client::connect(&path, name) {
                if c.subscribe().is_ok() {
                    while let Ok(ev) = c.next_event() {
                        if sink.add(ev).is_err() {
                            return; // The Dart side went away.
                        }
                    }
                }
            }
            thread::sleep(Duration::from_secs(1));
        }
    });
}

/// Every compositor event (windows, workspaces, outputs, shell actions, lock).
pub fn comp_events(sink: StreamSink<Event>) {
    pump(comp_socket(), "hearth-shell", sink);
}

/// Every daemon event (system state, notifications, OSD).
pub fn daemon_events(sink: StreamSink<Event>) {
    pump(daemon_socket(), "hearth-shell", sink);
}

pub fn comp_request(req: Request) -> Result<Reply, String> {
    Client::connect(&comp_socket(), "hearth-shell").and_then(|mut c| c.request(req)).map_err(|e| e.to_string())
}

pub fn daemon_request(req: Request) -> Result<Reply, String> {
    Client::connect(&daemon_socket(), "hearth-shell").and_then(|mut c| c.request(req)).map_err(|e| e.to_string())
}

// ---- forge.toml ----

pub fn load_config() -> Config {
    Config::load().0
}

/// The parse error, if forge.toml is broken (settings shows it).
pub fn config_error() -> Option<String> {
    Config::load().1
}

pub fn default_config() -> Config {
    Config::default()
}

/// Saves forge.toml; the compositor and daemon pick it up at once.
pub fn save_config(config: Config) -> Result<(), String> {
    config.save().map_err(|e| e.to_string())
}

#[frb(sync)]
pub fn config_path() -> String {
    Config::path().to_string_lossy().into_owned()
}
