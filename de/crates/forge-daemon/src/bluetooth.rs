//! BlueZ over D-Bus: adapter power, discovery, pairing and devices.

use std::{collections::HashMap, sync::{Arc, Mutex}, time::Duration};

use forge_ipc::{Bluetooth, BtDevice};
use zbus::{
    Connection, interface,
    zvariant::{ObjectPath, OwnedObjectPath, Value},
};

use crate::{
    state::Ctx,
    util::{Props, find_tool, get_all, pget, run_tool, set_prop, signals_from, watch},
};

const BLUEZ: &str = "org.bluez";

type Managed = HashMap<OwnedObjectPath, HashMap<String, Props>>;

async fn managed(c: &Connection) -> Option<Managed> {
    let r = c.call_method(Some(BLUEZ), "/", Some("org.freedesktop.DBus.ObjectManager"), "GetManagedObjects", &()).await.ok()?;
    r.body().deserialize().ok()
}

pub async fn read(c: &Connection) -> Bluetooth {
    let Some(objs) = managed(c).await else { return Bluetooth::default() };
    let Some(adapter) = objs.values().find_map(|i| i.get("org.bluez.Adapter1")) else {
        return Bluetooth::default();
    };
    let powered = pget::<bool>(adapter, "Powered").unwrap_or(false);
    let scanning = pget::<bool>(adapter, "Discovering").unwrap_or(false);
    let mut devices: Vec<BtDevice> = objs
        .values()
        .filter_map(|i| {
            let d = i.get("org.bluez.Device1")?;
            let (paired, connected) = (pget::<bool>(d, "Paired").unwrap_or(false), pget::<bool>(d, "Connected").unwrap_or(false));
            let address = pget::<String>(d, "Address").unwrap_or_default();
            let name = pget::<String>(d, "Alias").or_else(|| pget::<String>(d, "Name"));
            if !paired && !connected {
                // BlueZ caches everything it has ever seen; show only what's
                // being heard right now.
                if !scanning || !d.contains_key("RSSI") {
                    return None;
                }
            }
            Some(BtDevice {
                name: name.unwrap_or_else(|| address.clone()),
                icon: pget::<String>(d, "Icon").unwrap_or_default(),
                battery: i.get("org.bluez.Battery1").and_then(|b| pget::<u8>(b, "Percentage")).map(u32::from),
                address,
                paired,
                connected,
                trusted: pget::<bool>(d, "Trusted").unwrap_or(false),
            })
        })
        .collect();
    devices.sort_by_key(|d| (!d.connected, !d.paired, d.name.to_lowercase()));
    Bluetooth {
        available: true,
        enabled: powered,
        scanning,
        discoverable: pget::<bool>(adapter, "Discoverable").unwrap_or(false),
        name: pget::<String>(adapter, "Alias").or_else(|| pget::<String>(adapter, "Name")).unwrap_or_default(),
        devices,
    }
}

pub async fn refresh(ctx: &Ctx) {
    let Some(sys) = &ctx.system else { return };
    ctx.hub.set(|s| &mut s.bluetooth, read(sys).await);
}

pub async fn run(ctx: Arc<Ctx>) {
    let Some(sys) = ctx.system.clone() else { return };
    // The pairing agent; registered with BlueZ only while a pairing runs.
    let _ = sys.object_server().at(AGENT_PATH, Agent).await;
    refresh(&ctx).await;
    let Ok(stream) = signals_from(&sys, BLUEZ).await else { return };
    let c = ctx.clone();
    watch(stream, Duration::from_millis(150), move || {
        let c = c.clone();
        async move { refresh(&c).await }
    })
    .await;
}

const AGENT_PATH: &str = "/org/forgeos/BluezAgent";
const SCAN_SECS: u64 = 60;

/// The running auto-stop timer for discovery.
static SCAN_TIMER: Mutex<Option<tokio::task::JoinHandle<()>>> = Mutex::new(None);

#[derive(zbus::DBusError, Debug)]
#[zbus(prefix = "org.bluez.Error")]
enum AgentError {
    #[zbus(error)]
    ZBus(zbus::Error),
    Rejected(String),
}

/// A BlueZ pairing agent with no input and no display ("Just Works"):
/// confirmations and authorizations are accepted (the user asked to pair this
/// device), legacy PIN requests get "0000" (what headsets and speakers use),
/// and passkey entry, which needs a keyboard, is refused.
struct Agent;

#[interface(name = "org.bluez.Agent1")]
impl Agent {
    fn release(&self) {}
    fn request_pin_code(&self, _device: ObjectPath<'_>) -> Result<String, AgentError> {
        Ok("0000".into())
    }
    fn display_pin_code(&self, _device: ObjectPath<'_>, _pincode: String) {}
    fn request_passkey(&self, _device: ObjectPath<'_>) -> Result<u32, AgentError> {
        Err(AgentError::Rejected("this device needs a passkey typed on it or here, which isn't supported yet".into()))
    }
    fn display_passkey(&self, _device: ObjectPath<'_>, _passkey: u32, _entered: u16) {}
    fn request_confirmation(&self, _device: ObjectPath<'_>, _passkey: u32) {}
    fn request_authorization(&self, _device: ObjectPath<'_>) {}
    fn authorize_service(&self, _device: ObjectPath<'_>, _uuid: String) {}
    fn cancel(&self) {}
}

fn err_text(e: &zbus::Error) -> String {
    match e {
        zbus::Error::MethodError(_, Some(msg), _) => msg.clone(),
        other => other.to_string(),
    }
}

async fn adapter_path(c: &Connection) -> Result<String, String> {
    let objs = managed(c).await.unwrap_or_default();
    objs.iter().find(|(_, i)| i.contains_key("org.bluez.Adapter1")).map(|(p, _)| p.to_string()).ok_or_else(|| "no Bluetooth adapter".to_string())
}

async fn device_path(c: &Connection, address: &str) -> Result<String, String> {
    let objs = managed(c).await.unwrap_or_default();
    objs.iter()
        .find(|(_, i)| i.get("org.bluez.Device1").and_then(|d| pget::<String>(d, "Address")).as_deref() == Some(address))
        .map(|(p, _)| p.to_string())
        .ok_or_else(|| "no such device".to_string())
}

impl Ctx {
    pub async fn bluetooth_scan(&self, enabled: bool) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let adapter = adapter_path(c).await?;
        if let Some(t) = SCAN_TIMER.lock().unwrap().take() {
            t.abort();
        }
        let method = if enabled { "StartDiscovery" } else { "StopDiscovery" };
        let r = c.call_method(Some(BLUEZ), adapter.as_str(), Some("org.bluez.Adapter1"), method, &()).await;
        if let Err(e) = r {
            let msg = err_text(&e);
            // Already started / not started is fine.
            if !(msg.contains("Already") || msg.contains("No discovery started") || msg.contains("InProgress")) {
                return Err(msg);
            }
        }
        if enabled {
            let (c, adapter) = (c.clone(), adapter);
            let t = tokio::spawn(async move {
                tokio::time::sleep(Duration::from_secs(SCAN_SECS)).await;
                let _ = c.call_method(Some(BLUEZ), adapter.as_str(), Some("org.bluez.Adapter1"), "StopDiscovery", &()).await;
            });
            *SCAN_TIMER.lock().unwrap() = Some(t);
        }
        Ok(())
    }

    /// Pair, trust, then connect. Pairing is user-initiated, so the agent
    /// accepts Just Works confirmations.
    pub async fn bluetooth_pair(&self, address: &str) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let path = device_path(c, address).await?;
        let _ = self.bluetooth_scan(false).await;
        self.hub.bt_busy.lock().unwrap().insert(address.to_string());
        self.hub.touch();
        let r = self.pair_inner(c, &path).await;
        self.hub.bt_busy.lock().unwrap().remove(address);
        self.hub.touch();
        r
    }

    async fn pair_inner(&self, c: &Connection, path: &str) -> Result<(), String> {
        let agent = ObjectPath::try_from(AGENT_PATH).unwrap();
        let registered = c
            .call_method(Some(BLUEZ), "/org/bluez", Some("org.bluez.AgentManager1"), "RegisterAgent", &(&agent, "NoInputNoOutput"))
            .await
            .is_ok();
        if registered {
            let _ = c.call_method(Some(BLUEZ), "/org/bluez", Some("org.bluez.AgentManager1"), "RequestDefaultAgent", &(&agent,)).await;
        }
        let paired = pget::<bool>(&get_all(c, BLUEZ, path, "org.bluez.Device1").await.unwrap_or_default(), "Paired").unwrap_or(false);
        let result = if paired {
            Ok(())
        } else {
            let call = c.call_method(Some(BLUEZ), path, Some("org.bluez.Device1"), "Pair", &());
            match tokio::time::timeout(Duration::from_secs(60), call).await {
                Ok(Ok(_)) => Ok(()),
                Ok(Err(e)) => Err(err_text(&e)),
                Err(_) => {
                    let _ = c.call_method(Some(BLUEZ), path, Some("org.bluez.Device1"), "CancelPairing", &()).await;
                    Err("pairing timed out; put the device in pairing mode and try again".into())
                }
            }
        };
        if registered {
            let _ = c.call_method(Some(BLUEZ), "/org/bluez", Some("org.bluez.AgentManager1"), "UnregisterAgent", &(&agent,)).await;
        }
        result?;
        let _ = set_prop(c, BLUEZ, path, "org.bluez.Device1", "Trusted", Value::from(true)).await;
        let call = c.call_method(Some(BLUEZ), path, Some("org.bluez.Device1"), "Connect", &());
        match tokio::time::timeout(Duration::from_secs(30), call).await {
            Ok(Ok(_)) => Ok(()),
            Ok(Err(e)) => Err(format!("paired, but couldn't connect: {}", err_text(&e))),
            Err(_) => Err("paired, but connecting timed out".into()),
        }
    }

    pub async fn bluetooth_forget(&self, address: &str) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let path = device_path(c, address).await?;
        let adapter = adapter_path(c).await?;
        let dev = ObjectPath::try_from(path.as_str()).map_err(|e| e.to_string())?;
        c.call_method(Some(BLUEZ), adapter.as_str(), Some("org.bluez.Adapter1"), "RemoveDevice", &(&dev,)).await.map_err(|e| err_text(&e))?;
        Ok(())
    }

    pub async fn bluetooth_trust(&self, address: &str, trusted: bool) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let path = device_path(c, address).await?;
        set_prop(c, BLUEZ, &path, "org.bluez.Device1", "Trusted", Value::from(trusted)).await.map_err(|e| err_text(&e))
    }

    pub async fn bluetooth_discoverable(&self, enabled: bool) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let adapter = adapter_path(c).await?;
        set_prop(c, BLUEZ, &adapter, "org.bluez.Adapter1", "Discoverable", Value::from(enabled)).await.map_err(|e| err_text(&e))
    }

    pub async fn bluetooth_rename(&self, alias: &str) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let adapter = adapter_path(c).await?;
        set_prop(c, BLUEZ, &adapter, "org.bluez.Adapter1", "Alias", Value::from(alias.to_string())).await.map_err(|e| err_text(&e))
    }

    pub async fn set_bluetooth(&self, enabled: bool) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let objs = managed(c).await.unwrap_or_default();
        let adapter = objs.iter().find(|(_, i)| i.contains_key("org.bluez.Adapter1")).map(|(p, _)| p.to_string()).ok_or("no Bluetooth adapter")?;
        if enabled && let Some(rfkill) = find_tool("rfkill") {
            let _ = run_tool(&rfkill, &["unblock", "bluetooth"]).await;
        }
        set_prop(c, BLUEZ, &adapter, "org.bluez.Adapter1", "Powered", Value::from(enabled)).await.map_err(|e| e.to_string())
    }

    pub async fn bluetooth_connect(&self, address: &str, connect: bool) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let objs = managed(c).await.unwrap_or_default();
        let path = objs
            .iter()
            .find(|(_, i)| i.get("org.bluez.Device1").and_then(|d| pget::<String>(d, "Address")).as_deref() == Some(address))
            .map(|(p, _)| p.to_string())
            .ok_or("no such device")?;
        self.hub.bt_busy.lock().unwrap().insert(address.to_string());
        self.hub.touch();
        let method = if connect { "Connect" } else { "Disconnect" };
        let call = c.call_method(Some(BLUEZ), path.as_str(), Some("org.bluez.Device1"), method, &());
        let r = tokio::time::timeout(Duration::from_secs(30), call).await;
        self.hub.bt_busy.lock().unwrap().remove(address);
        self.hub.touch();
        match r {
            Ok(Ok(_)) => Ok(()),
            Ok(Err(e)) => Err(match &e {
                zbus::Error::MethodError(_, Some(msg), _) => msg.clone(),
                other => other.to_string(),
            }),
            Err(_) => Err("timed out".into()),
        }
    }
}
