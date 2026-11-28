//! NetworkManager over D-Bus: Wi-Fi state, scan results, join and switch.

use std::{collections::HashMap, sync::Arc, time::Duration};

use forge_ipc::{Network, WifiNetwork};
use zbus::{
    Connection,
    zvariant::{OwnedObjectPath, OwnedValue, Value},
};

use crate::{
    state::Ctx,
    util::{get_all, pget, set_prop, signals_from, watch},
};

const NM: &str = "org.freedesktop.NetworkManager";
const NM_PATH: &str = "/org/freedesktop/NetworkManager";
const SETTINGS_PATH: &str = "/org/freedesktop/NetworkManager/Settings";
const DEVICE: &str = "org.freedesktop.NetworkManager.Device";
const WIRELESS: &str = "org.freedesktop.NetworkManager.Device.Wireless";
const AP: &str = "org.freedesktop.NetworkManager.AccessPoint";

type Settings = HashMap<String, HashMap<String, OwnedValue>>;

async fn call<T>(c: &Connection, path: &str, iface: &str, method: &str, body: &(impl serde::Serialize + zbus::zvariant::DynamicType)) -> zbus::Result<T>
where
    T: for<'d> serde::Deserialize<'d> + zbus::zvariant::Type,
{
    c.call_method(Some(NM), path, Some(iface), method, body).await?.body().deserialize()
}

async fn wifi_device(c: &Connection) -> Option<String> {
    let devs: Vec<OwnedObjectPath> = call(c, NM_PATH, NM, "GetDevices", &()).await.ok()?;
    for d in devs {
        let p = get_all(c, NM, d.as_str(), DEVICE).await.ok()?;
        if pget::<u32>(&p, "DeviceType") == Some(2) {
            return Some(d.to_string());
        }
    }
    None
}

/// Saved Wi-Fi profiles: (ssid, connection path).
async fn known_wifi(c: &Connection) -> Vec<(String, String)> {
    let paths: Vec<OwnedObjectPath> = call(c, SETTINGS_PATH, "org.freedesktop.NetworkManager.Settings", "ListConnections", &()).await.unwrap_or_default();
    let mut out = Vec::new();
    for p in paths {
        let s: zbus::Result<Settings> = call(c, p.as_str(), "org.freedesktop.NetworkManager.Settings.Connection", "GetSettings", &()).await;
        let Ok(s) = s else { continue };
        let ty = s.get("connection").and_then(|m| pget::<String>(m, "type"));
        if ty.as_deref() != Some("802-11-wireless") {
            continue;
        }
        let ssid = s
            .get("802-11-wireless")
            .and_then(|m| pget::<Vec<u8>>(m, "ssid"))
            .map(|b| String::from_utf8_lossy(&b).into_owned())
            .or_else(|| s.get("connection").and_then(|m| pget::<String>(m, "id")));
        if let Some(ssid) = ssid {
            out.push((ssid, p.to_string()));
        }
    }
    out
}

struct Ap {
    path: String,
    ssid: String,
    signal: u32,
    secure: bool,
    sae_only: bool,
    active: bool,
}

async fn access_points(c: &Connection, dev: &str) -> Vec<Ap> {
    let Ok(wp) = get_all(c, NM, dev, WIRELESS).await else { return vec![] };
    let active = pget::<OwnedObjectPath>(&wp, "ActiveAccessPoint").map(|p| p.to_string()).unwrap_or_default();
    let list: Vec<OwnedObjectPath> = pget(&wp, "AccessPoints").unwrap_or_default();
    let mut out = Vec::new();
    for p in list {
        let Ok(a) = get_all(c, NM, p.as_str(), AP).await else { continue };
        let ssid = pget::<Vec<u8>>(&a, "Ssid").map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_default();
        if ssid.is_empty() {
            continue;
        }
        let (flags, wpa, rsn) = (pget::<u32>(&a, "Flags").unwrap_or(0), pget::<u32>(&a, "WpaFlags").unwrap_or(0), pget::<u32>(&a, "RsnFlags").unwrap_or(0));
        out.push(Ap {
            active: p.as_str() == active && active != "/",
            path: p.to_string(),
            ssid,
            signal: pget::<u8>(&a, "Strength").unwrap_or(0) as u32,
            secure: flags & 1 != 0 || wpa != 0 || rsn != 0,
            // KEY_MGMT_SAE = 0x400, KEY_MGMT_PSK = 0x100
            sae_only: rsn & 0x400 != 0 && rsn & 0x100 == 0,
        });
    }
    out
}

/// One row per SSID (its strongest access point), best first, at most 15.
fn rank(aps: &[Ap], known: &[(String, String)]) -> Vec<WifiNetwork> {
    let mut by: HashMap<&str, WifiNetwork> = HashMap::new();
    for a in aps {
        let e = by.entry(&a.ssid).or_insert_with(|| WifiNetwork {
            ssid: a.ssid.clone(),
            signal: 0,
            secure: a.secure,
            known: known.iter().any(|(s, _)| *s == a.ssid),
            active: false,
        });
        e.signal = e.signal.max(a.signal);
        e.active |= a.active;
    }
    let mut v: Vec<_> = by.into_values().collect();
    v.sort_by(|a, b| (!a.active, !a.known, std::cmp::Reverse(a.signal), &a.ssid).cmp(&(!b.active, !b.known, std::cmp::Reverse(b.signal), &b.ssid)));
    v.truncate(15);
    v
}

pub async fn read(c: &Connection, busy: bool) -> Network {
    let Ok(nm) = get_all(c, NM, NM_PATH, NM).await else { return Network::default() };
    let mut n = Network {
        available: pget::<bool>(&nm, "WirelessHardwareEnabled").unwrap_or(false),
        wifi_enabled: pget::<bool>(&nm, "WirelessEnabled").unwrap_or(false),
        wired: pget::<String>(&nm, "PrimaryConnectionType").as_deref() == Some("802-3-ethernet"),
        busy: busy.then(|| "connecting".to_string()),
        ..Default::default()
    };
    if let Some(dev) = wifi_device(c).await {
        let aps = access_points(c, &dev).await;
        let known = known_wifi(c).await;
        n.networks = rank(&aps, &known);
        if let Some(cur) = n.networks.iter().find(|w| w.active) {
            n.ssid = Some(cur.ssid.clone());
            n.signal = cur.signal;
        }
    }
    n
}

pub async fn refresh(ctx: &Ctx) {
    let Some(sys) = &ctx.system else { return };
    let busy = ctx.hub.wifi_busy.lock().unwrap().is_some();
    ctx.hub.set(|s| &mut s.network, read(sys, busy).await);
}

pub async fn run(ctx: Arc<Ctx>) {
    let Some(sys) = ctx.system.clone() else { return };
    refresh(&ctx).await;
    let Ok(stream) = signals_from(&sys, NM).await else { return };
    let c = ctx.clone();
    watch(stream, Duration::from_millis(250), move || {
        let c = c.clone();
        async move { refresh(&c).await }
    })
    .await;
}

impl Ctx {
    fn sys(&self) -> Result<&Connection, String> {
        self.system.as_ref().ok_or_else(|| "no system bus".to_string())
    }

    pub async fn set_wifi(&self, enabled: bool) -> Result<(), String> {
        let c = self.sys()?;
        set_prop(c, NM, NM_PATH, NM, "WirelessEnabled", Value::from(enabled)).await.map_err(|e| e.to_string())
    }

    pub async fn wifi_scan(&self) -> Result<(), String> {
        let c = self.sys()?;
        let dev = wifi_device(c).await.ok_or("no Wi-Fi device")?;
        let opts: HashMap<String, Value<'_>> = HashMap::new();
        c.call_method(Some(NM), dev.as_str(), Some(WIRELESS), "RequestScan", &(opts,)).await.map_err(|e| e.to_string())?;
        Ok(())
    }

    pub async fn wifi_disconnect(&self) -> Result<(), String> {
        let c = self.sys()?;
        let dev = wifi_device(c).await.ok_or("no Wi-Fi device")?;
        c.call_method(Some(NM), dev.as_str(), Some(DEVICE), "Disconnect", &()).await.map_err(|e| e.to_string())?;
        Ok(())
    }

    /// Join `ssid`: a saved profile when there is one and no password was
    /// given, otherwise a new profile. Answers when the connection is up or
    /// has failed; `needs-password` when a secured network was refused.
    pub async fn wifi_connect(&self, ssid: &str, password: Option<&str>) -> Result<(), String> {
        let c = self.sys()?;
        let password = password.filter(|p| !p.is_empty());
        let dev = wifi_device(c).await.ok_or("no Wi-Fi device")?;
        let known = known_wifi(c).await;
        let aps = access_points(c, &dev).await;
        let ap = aps.iter().filter(|a| a.ssid == ssid).max_by_key(|a| a.signal);
        *self.hub.wifi_busy.lock().unwrap() = Some(ssid.to_string());
        self.hub.touch();
        refresh(self).await;
        let result = self.wifi_connect_inner(c, &dev, ssid, password, &known, ap).await;
        *self.hub.wifi_busy.lock().unwrap() = None;
        refresh(self).await;
        result
    }

    async fn wifi_connect_inner(&self, c: &Connection, dev: &str, ssid: &str, password: Option<&str>, known: &[(String, String)], ap: Option<&Ap>) -> Result<(), String> {
        let secure = ap.is_some_and(|a| a.secure);
        let active: OwnedObjectPath = match (known.iter().find(|(s, _)| s == ssid), password) {
            (Some((_, conn)), None) => {
                let conn = OwnedObjectPath::try_from(conn.as_str()).map_err(|e| e.to_string())?;
                let dev = OwnedObjectPath::try_from(dev).map_err(|e| e.to_string())?;
                call(c, NM_PATH, NM, "ActivateConnection", &(conn, dev, OwnedObjectPath::try_from("/").unwrap())).await.map_err(|e| e.to_string())?
            }
            _ => {
                let ap = ap.ok_or_else(|| format!("{ssid} is not in range"))?;
                let mut settings: HashMap<&str, HashMap<&str, Value<'_>>> = HashMap::new();
                settings.insert("connection", HashMap::from([("id", Value::from(ssid.to_string())), ("type", Value::from("802-11-wireless"))]));
                settings.insert("802-11-wireless", HashMap::from([("ssid", Value::from(ssid.as_bytes().to_vec()))]));
                if let Some(pw) = password {
                    let km = if ap.sae_only { "sae" } else { "wpa-psk" };
                    settings.insert("802-11-wireless-security", HashMap::from([("key-mgmt", Value::from(km)), ("psk", Value::from(pw.to_string()))]));
                } else if secure {
                    return Err("needs-password".into());
                }
                let dev = OwnedObjectPath::try_from(dev).map_err(|e| e.to_string())?;
                let app = OwnedObjectPath::try_from(ap.path.as_str()).map_err(|e| e.to_string())?;
                let (_conn, active): (OwnedObjectPath, OwnedObjectPath) =
                    call(c, NM_PATH, NM, "AddAndActivateConnection", &(settings, dev, app)).await.map_err(|e| e.to_string())?;
                active
            }
        };
        // Wait (by signal, with a ceiling) for the activation to settle.
        let proxy = zbus::Proxy::new(c, NM, active.as_str(), "org.freedesktop.NetworkManager.Connection.Active").await.map_err(|e| e.to_string())?;
        use futures_util::StreamExt;
        let mut changes = proxy.receive_property_changed::<u32>("State").await;
        let deadline = tokio::time::sleep(Duration::from_secs(30));
        tokio::pin!(deadline);
        loop {
            let state: u32 = proxy.get_property("State").await.unwrap_or(0);
            match state {
                2 => return Ok(()),
                3 | 4 => return Err(if password.is_none() && secure { "needs-password".into() } else { format!("couldn't join {ssid}") }),
                _ => {}
            }
            tokio::select! {
                _ = &mut deadline => return Err(format!("timed out joining {ssid}")),
                m = changes.next() => if m.is_none() { return Err(format!("couldn't join {ssid}")) },
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ap(ssid: &str, signal: u32, active: bool) -> Ap {
        Ap { path: String::new(), ssid: ssid.into(), signal, secure: true, sae_only: false, active }
    }

    #[test]
    fn ranks_active_then_known_then_signal() {
        let aps = vec![ap("a", 90, false), ap("b", 40, false), ap("b", 60, false), ap("c", 20, true)];
        let known = vec![("b".to_string(), "/x".to_string())];
        let r = rank(&aps, &known);
        let names: Vec<_> = r.iter().map(|n| n.ssid.as_str()).collect();
        assert_eq!(names, ["c", "b", "a"]);
        assert_eq!(r[1].signal, 60);
    }
}
