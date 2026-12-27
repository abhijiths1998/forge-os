//! A tiny hearth-daemon client: prints the state, toggles mute and waits for
//! the resulting state event, then restores the mute.
//!
//!   FORGE_DAEMON_SOCK=/path/to.sock cargo run -p hearth-daemon --example client

use forge_ipc::{Client, DaemonState, Event, Reply, Request};

fn summary(s: &DaemonState) -> String {
    format!(
        "wifi={:?}/{}% enabled={} bt={}/{} audio vol={} muted={} sinks={} bat={}% plugged={} brightness={}% power={} thermal={} cpu_temp={:?} gpu_temp={:?} cpu={:.1}% mem={}/{}MB uptime={}s notifications={} dnd={} dark={} media={}",
        s.network.ssid, s.network.signal, s.network.wifi_enabled, s.bluetooth.available, s.bluetooth.enabled, s.audio.volume, s.audio.muted,
        s.audio.sinks.len(), s.battery.percent, s.battery.plugged, s.brightness.percent, s.power.active, s.thermal.profile, s.thermal.cpu_temp,
        s.thermal.gpu_temp, s.system.cpu_percent, s.system.mem_used_mb, s.system.mem_total_mb, s.system.uptime_secs, s.notifications.len(),
        s.dnd, s.dark, s.media.as_ref().map(|m| m.title.as_str()).unwrap_or("-"),
    )
}

fn main() {
    if std::env::args().nth(1).as_deref() == Some("watch") {
        let mut c = Client::connect(&forge_ipc::daemon_socket(), "example-watch").expect("connect");
        c.subscribe().unwrap();
        for _ in 0..6 {
            if let Event::Daemon { state } = c.next_event().unwrap() {
                println!("{}\n  gpu: {:?}% {:?}MB {:?}W cores={}", summary(&state), state.system.gpu_percent, state.system.gpu_mem_used_mb, state.system.gpu_power_w, state.system.per_core.len());
            }
        }
        return;
    }
    let mut c = Client::connect(&forge_ipc::daemon_socket(), "example-client").expect("connect");
    println!("connected (Welcome received)");
    c.subscribe().unwrap();
    let first = c.next_event().unwrap();
    let Event::Daemon { state } = first else { panic!("expected Daemon event, got {first:?}") };
    println!("subscribe -> {}", summary(&state));
    let orig = state.audio.muted;
    if let Reply::Daemon(s) = c.request(Request::DaemonState).unwrap() {
        println!("request  -> thermal profiles {:?}, sinks {:?}", s.thermal.profiles, s.audio.sinks.iter().map(|d| &d.label).collect::<Vec<_>>());
    }
    c.request(Request::SetMuted { muted: !orig }).unwrap();
    for _ in 0..20 {
        match c.next_event().unwrap() {
            Event::Daemon { state } if state.audio.muted == !orig => {
                println!("event after SetMuted({}) -> muted={}", !orig, state.audio.muted);
                break;
            }
            ev @ Event::Osd { .. } => println!("event {ev:?}"),
            _ => {}
        }
    }
    c.request(Request::SetMuted { muted: orig }).unwrap();
    for _ in 0..20 {
        if let Event::Daemon { state } = c.next_event().unwrap() && state.audio.muted == orig {
            println!("restored muted={orig}");
            break;
        }
    }
    if let Err(e) = c.request(Request::CompState) {
        println!("compositor request -> {e}");
    }
}
