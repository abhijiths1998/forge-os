//! `org.forgeos.Forged` on the session bus: the Python forged's D-Bus API
//! (State, Set, Do, Media, Changed) with the same JSON, served from the
//! daemon's own state.

use std::{collections::HashSet, sync::Arc};

use forge_ipc::{DaemonState, Event, MediaAction, Reply, Request};
use serde_json::{Value as Json, json};
use zbus::interface;

use crate::state::Ctx;

pub const NAME: &str = "org.forgeos.Forged";
pub const PATH: &str = "/org/forgeos/Forged";

/// The state in forged's JSON shape. `tiling` is the compositor's answer
/// (None: no compositor).
pub fn forged_json(s: &DaemonState, wifi_busy: Option<&str>, bt_busy: &HashSet<String>, tiling: Option<bool>) -> Json {
    let n = &s.network;
    let wifi = if n.available || n.wifi_enabled {
        json!({
            "available": n.available, "enabled": n.wifi_enabled,
            "ssid": n.ssid, "signal": n.ssid.as_ref().map(|_| n.signal),
            "wired": n.wired, "busy": wifi_busy,
            "networks": n.networks,
        })
    } else {
        json!({"available": false})
    };
    let b = &s.bluetooth;
    let bluetooth = if b.available {
        let devices: Vec<Json> = b
            .devices
            .iter()
            .filter(|d| d.paired || d.connected)
            .map(|d| json!({"name": d.name, "address": d.address, "connected": d.connected, "icon": d.icon, "battery": d.battery, "busy": bt_busy.contains(&d.address)}))
            .collect();
        let connected: Vec<&str> = b.devices.iter().filter(|d| d.connected).map(|d| d.name.as_str()).collect();
        json!({"available": true, "enabled": b.enabled, "devices": devices, "connected": connected})
    } else {
        json!({"available": false})
    };
    let a = &s.audio;
    let volume = if a.available {
        json!({
            "available": true, "level": a.volume, "muted": a.muted,
            "device": a.sinks.iter().find(|d| d.default).map(|d| d.label.clone()),
            "outputs": a.sinks,
        })
    } else {
        json!({"available": false})
    };
    let br = &s.brightness;
    let brightness = if br.available { json!({"available": true, "level": br.percent, "display": br.device}) } else { json!({"available": false}) };
    let p = &s.power;
    let power = if p.available { json!({"available": true, "profile": p.active, "profiles": p.profiles}) } else { json!({"available": false}) };
    let bat = &s.battery;
    let battery = if bat.available {
        json!({"available": true, "percent": bat.percent, "charging": bat.plugged, "minutes_left": bat.minutes_left})
    } else {
        json!({"available": false})
    };
    let t = &s.thermal;
    let thermal = if t.available {
        json!({"available": true, "profile": t.profile, "profiles": t.profiles, "cpu_temp": t.cpu_temp.map(|x| x.round() as i64)})
    } else {
        json!({"available": false})
    };
    let media = match &s.media {
        Some(m) => json!({
            "available": true, "player": m.player, "playing": m.playing, "title": m.title, "artist": m.artist,
            "art": (!m.art_url.is_empty()).then_some(&m.art_url), "can_next": m.can_next, "can_previous": m.can_previous,
        }),
        None => json!({"available": false}),
    };
    json!({
        "wifi": wifi, "bluetooth": bluetooth, "volume": volume, "brightness": brightness, "power": power,
        "battery": battery, "thermal": thermal,
        "dark": {"available": true, "enabled": s.dark},
        "tiling": match tiling { Some(on) => json!({"available": true, "enabled": on}), None => json!({"available": false}) },
        "dnd": {"available": true, "enabled": s.dnd, "ours": false},
        "media": media,
    })
}

/// The active workspace's tiling flag from the compositor.
async fn comp_tiling() -> Option<bool> {
    tokio::task::spawn_blocking(|| {
        let mut c = forge_ipc::Client::connect(&forge_ipc::comp_socket(), "hearth-daemon").ok()?;
        match c.request(Request::CompState).ok()? {
            Reply::Comp(cs) => cs.workspaces.iter().find(|w| w.active).map(|w| w.tiling),
            _ => None,
        }
    })
    .await
    .ok()
    .flatten()
}

impl Ctx {
    async fn forged_state(&self, tiling: Option<bool>) -> String {
        let busy = self.hub.wifi_busy.lock().unwrap().clone();
        let bt = self.hub.bt_busy.lock().unwrap().clone();
        let state = self.hub.snapshot();
        forged_json(&state, busy.as_deref(), &bt, tiling).to_string()
    }

    /// `Set(key, value)`: an error message, or "".
    pub async fn forged_set(self: &Arc<Self>, key: &str, value: &str) -> String {
        let s = self.hub.snapshot();
        let switch = matches!(key, "wifi" | "bluetooth" | "dark" | "tiling" | "dnd");
        let mut on = match value.to_lowercase().as_str() {
            "on" | "true" => Some(true),
            "off" | "false" => Some(false),
            _ => None,
        };
        if switch && value.eq_ignore_ascii_case("toggle") {
            on = Some(match key {
                "wifi" => !s.network.wifi_enabled,
                "bluetooth" => !s.bluetooth.enabled,
                "dark" => !s.dark,
                "dnd" => !s.dnd,
                _ => !comp_tiling().await.unwrap_or(false),
            });
        }
        if switch && on.is_none() {
            return format!("{key} is on, off or toggle");
        }
        let delta = |v: &str| -> Option<i32> { (v.starts_with(['+', '-']) && v[1..].chars().all(|c| c.is_ascii_digit()) && v.len() > 1).then(|| v.parse().ok()).flatten() };
        let num = |v: &str, max: u32| -> Option<u32> { v.parse::<u32>().ok().filter(|n| *n <= max) };
        let req = match key {
            "wifi" => Request::SetWifi { enabled: on.unwrap() },
            "bluetooth" => Request::SetBluetooth { enabled: on.unwrap() },
            "dark" => Request::SetDark { enabled: on.unwrap() },
            "dnd" => Request::SetDnd { enabled: on.unwrap() },
            "tiling" => {
                let want = on.unwrap();
                return match comp_tiling().await {
                    None => "tiling needs the Forge compositor".into(),
                    Some(cur) if cur == want => String::new(),
                    Some(_) => crate::power::comp_request(Request::ToggleTiling { workspace: None }).await.err().unwrap_or_default(),
                };
            }
            "volume" => match value {
                "mute" => Request::SetMuted { muted: true },
                "unmute" => Request::SetMuted { muted: false },
                "toggle" => Request::ToggleMute,
                v => match (delta(v), num(v, 150)) {
                    (Some(d), _) => Request::ChangeVolume { delta: d },
                    (_, Some(n)) => Request::SetVolume { percent: n },
                    _ => return "volume is 0-150, mute or unmute".into(),
                },
            },
            "output" => Request::SetDefaultSink { name: value.into() },
            "brightness" => match (delta(value), num(value, 100)) {
                (Some(d), _) => Request::ChangeBrightness { delta: d },
                (_, Some(n)) => Request::SetBrightness { percent: n.max(1) },
                _ => return "brightness is 0-100, +N or -N".into(),
            },
            "power" => Request::SetPowerProfile { profile: value.into() },
            "thermal" => Request::SetThermalProfile { profile: value.into() },
            _ => return format!("no {key}; try: wifi bluetooth volume output brightness power thermal dark tiling dnd"),
        };
        match self.handle(req).await {
            Ok(_) => String::new(),
            Err(e) => e,
        }
    }

    pub async fn forged_do(self: &Arc<Self>, action: &str, arg: &str, extra: &str) -> String {
        let r = match action {
            "wifi-connect" if arg.is_empty() => Err("which network?".to_string()),
            "wifi-connect" => self.wifi_connect(arg, Some(extra)).await,
            "wifi-disconnect" => self.wifi_disconnect().await,
            "wifi-rescan" => self.wifi_scan().await,
            "bt-connect" => self.bluetooth_connect(arg, true).await,
            "bt-disconnect" => self.bluetooth_connect(arg, false).await,
            _ => Err(format!("no {action}; try: wifi-connect wifi-disconnect wifi-rescan bt-connect bt-disconnect")),
        };
        r.err().unwrap_or_default()
    }
}

pub struct Forged {
    pub ctx: Arc<Ctx>,
}

#[interface(name = "org.forgeos.Forged")]
impl Forged {
    async fn state(&self) -> String {
        let tiling = comp_tiling().await;
        self.ctx.forged_state(tiling).await
    }

    async fn set(&self, key: String, value: String) -> String {
        self.ctx.forged_set(&key, &value).await
    }

    #[zbus(name = "Do")]
    async fn do_action(&self, action: String, arg: String, extra: String) -> String {
        self.ctx.forged_do(&action, &arg, &extra).await
    }

    async fn media(&self, action: String) -> bool {
        let a = match action.as_str() {
            "play-pause" => MediaAction::PlayPause,
            "next" => MediaAction::Next,
            "previous" => MediaAction::Previous,
            _ => return false,
        };
        self.ctx.media(a).await.is_ok()
    }

    #[zbus(signal)]
    async fn changed(emitter: &zbus::object_server::SignalEmitter<'_>, state: &str) -> zbus::Result<()>;
}

/// Emit `Changed` whenever the forged-visible state differs from the last one.
pub async fn emit_changes(ctx: Arc<Ctx>, name: String) {
    let mut rx = ctx.hub.events.subscribe();
    let mut last = String::new();
    loop {
        match rx.recv().await {
            Ok(Event::Daemon { .. }) | Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {}
            Ok(_) => continue,
            Err(_) => return,
        }
        let cur = ctx.forged_state(None).await;
        if cur == last {
            continue;
        }
        last = cur;
        let full = ctx.forged_state(comp_tiling().await).await;
        let _ = ctx.session.emit_signal(None::<&str>, PATH, NAME, "Changed", &(full,)).await;
        let _ = &name;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use forge_ipc::*;

    #[test]
    fn json_shape_matches_forged() {
        let s = DaemonState { network: Network { available: true, wifi_enabled: true, ssid: Some("x".into()), signal: 70, ..Default::default() }, battery: Battery { available: true, percent: 50, plugged: true, charging: false, minutes_left: None }, audio: Audio { available: true, volume: 40, ..Default::default() }, ..Default::default() };
        let j = forged_json(&s, None, &HashSet::new(), None);
        let mut keys: Vec<_> = j.as_object().unwrap().keys().cloned().collect();
        keys.sort();
        assert_eq!(keys, ["battery", "bluetooth", "brightness", "dark", "dnd", "media", "power", "thermal", "tiling", "volume", "wifi"]);
        assert_eq!(j["wifi"]["signal"], 70);
        assert_eq!(j["battery"]["charging"], true);
        assert_eq!(j["volume"]["level"], 40);
        assert_eq!(j["media"]["available"], false);
    }
}
