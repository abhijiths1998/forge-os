//! BlueZ over D-Bus: adapter power and paired/connected devices.

use std::{collections::HashMap, sync::Arc, time::Duration};

use forge_ipc::{Bluetooth, BtDevice};
use zbus::{
    Connection,
    zvariant::{OwnedObjectPath, Value},
};

use crate::{
    state::Ctx,
    util::{Props, find_tool, pget, run_tool, set_prop, signals_from, watch},
};

const BLUEZ: &str = "org.bluez";

type Managed = HashMap<OwnedObjectPath, HashMap<String, Props>>;

async fn managed(c: &Connection) -> Option<Managed> {
    let r = c.call_method(Some(BLUEZ), "/", Some("org.freedesktop.DBus.ObjectManager"), "GetManagedObjects", &()).await.ok()?;
    r.body().deserialize().ok()
}

pub async fn read(c: &Connection) -> Bluetooth {
    let Some(objs) = managed(c).await else { return Bluetooth::default() };
    let Some(powered) = objs.values().find_map(|i| i.get("org.bluez.Adapter1")).map(|a| pget::<bool>(a, "Powered").unwrap_or(false)) else {
        return Bluetooth::default();
    };
    let mut devices: Vec<BtDevice> = objs
        .values()
        .filter_map(|i| {
            let d = i.get("org.bluez.Device1")?;
            let (paired, connected) = (pget::<bool>(d, "Paired").unwrap_or(false), pget::<bool>(d, "Connected").unwrap_or(false));
            if !paired && !connected {
                return None;
            }
            let address = pget::<String>(d, "Address").unwrap_or_default();
            Some(BtDevice {
                name: pget::<String>(d, "Alias").or_else(|| pget::<String>(d, "Name")).unwrap_or_else(|| address.clone()),
                icon: pget::<String>(d, "Icon").unwrap_or_default(),
                battery: i.get("org.bluez.Battery1").and_then(|b| pget::<u8>(b, "Percentage")).map(u32::from),
                address,
                paired,
                connected,
            })
        })
        .collect();
    devices.sort_by_key(|d| (!d.connected, d.name.to_lowercase()));
    Bluetooth { available: true, enabled: powered, devices }
}

pub async fn refresh(ctx: &Ctx) {
    let Some(sys) = &ctx.system else { return };
    ctx.hub.set(|s| &mut s.bluetooth, read(sys).await);
}

pub async fn run(ctx: Arc<Ctx>) {
    let Some(sys) = ctx.system.clone() else { return };
    refresh(&ctx).await;
    let Ok(stream) = signals_from(&sys, BLUEZ).await else { return };
    let c = ctx.clone();
    watch(stream, Duration::from_millis(150), move || {
        let c = c.clone();
        async move { refresh(&c).await }
    })
    .await;
}

impl Ctx {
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
