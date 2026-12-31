//! UPower (battery), power-profiles-daemon, and logind (power actions,
//! lock before suspend).

use std::{sync::Arc, time::Duration};

use forge_ipc::{Battery, OsdKind, PowerAction, PowerProfiles, Request};
use futures_util::StreamExt;
use zbus::{
    Connection,
    zvariant::{OwnedFd, Value},
};

use crate::{
    state::Ctx,
    util::{Props, get_all, pget, set_prop, signals_from, watch},
};

const UPOWER: &str = "org.freedesktop.UPower";
const DISPLAY_DEVICE: &str = "/org/freedesktop/UPower/devices/DisplayDevice";
const PPD: &str = "net.hadess.PowerProfiles";
const PPD_PATH: &str = "/net/hadess/PowerProfiles";
const LOGIND: &str = "org.freedesktop.login1";
const MANAGER: &str = "org.freedesktop.login1.Manager";
const MANAGER_PATH: &str = "/org/freedesktop/login1";
pub const SESSION_PATH: &str = "/org/freedesktop/login1/session/auto";
const SESSION: &str = "org.freedesktop.login1.Session";

pub async fn read_battery(c: &Connection) -> Battery {
    let Ok(p) = get_all(c, UPOWER, DISPLAY_DEVICE, "org.freedesktop.UPower.Device").await else { return Battery::default() };
    if !pget::<bool>(&p, "IsPresent").unwrap_or(false) {
        return Battery::default();
    }
    // UPower states: 1 charging, 2 discharging, 3 empty, 4 fully charged, 5 pending charge.
    let state = pget::<u32>(&p, "State").unwrap_or(0);
    let secs = pget::<i64>(&p, "TimeToEmpty").unwrap_or(0);
    Battery {
        available: true,
        percent: pget::<f64>(&p, "Percentage").unwrap_or(0.0).round() as u32,
        charging: state == 1,
        plugged: matches!(state, 1 | 4 | 5),
        minutes_left: (state == 2 && secs >= 60).then_some((secs / 60) as u32),
    }
}

pub async fn read_profiles(c: &Connection) -> PowerProfiles {
    let Ok(p) = get_all(c, PPD, PPD_PATH, PPD).await else { return PowerProfiles::default() };
    let list: Vec<Props> = pget(&p, "Profiles").unwrap_or_default();
    PowerProfiles {
        available: true,
        active: pget::<String>(&p, "ActiveProfile").unwrap_or_default(),
        profiles: list.iter().filter_map(|m| pget::<String>(m, "Profile")).collect(),
    }
}

async fn refresh_battery(ctx: &Ctx) {
    if let Some(sys) = &ctx.system {
        ctx.hub.set(|s| &mut s.battery, read_battery(sys).await);
    }
}

async fn refresh_profiles(ctx: &Ctx) {
    let Some(sys) = &ctx.system else { return };
    let now = read_profiles(sys).await;
    let before = ctx.hub.read(|s| s.power.active.clone());
    let osd = !before.is_empty() && before != now.active && now.available;
    let active = now.active.clone();
    ctx.hub.set(|s| &mut s.power, now);
    if osd {
        ctx.hub.osd(OsdKind::PowerProfile, 0, false, active);
    }
}

pub async fn run_battery(ctx: Arc<Ctx>) {
    let Some(sys) = ctx.system.clone() else { return };
    refresh_battery(&ctx).await;
    let Ok(stream) = signals_from(&sys, UPOWER).await else { return };
    let c = ctx.clone();
    watch(stream, Duration::from_millis(200), move || {
        let c = c.clone();
        async move { refresh_battery(&c).await }
    })
    .await;
}

pub async fn run_profiles(ctx: Arc<Ctx>) {
    let Some(sys) = ctx.system.clone() else { return };
    refresh_profiles(&ctx).await;
    let Ok(stream) = signals_from(&sys, PPD).await else { return };
    let c = ctx.clone();
    watch(stream, Duration::from_millis(100), move || {
        let c = c.clone();
        async move { refresh_profiles(&c).await }
    })
    .await;
}

/// Ask the compositor something (blocking socket, so on a blocking thread).
pub async fn comp_request(req: Request) -> Result<(), String> {
    tokio::task::spawn_blocking(move || {
        let mut c = forge_ipc::Client::connect(&forge_ipc::comp_socket(), "hearth-daemon").map_err(|e| e.to_string())?;
        c.request(req).map(|_| ()).map_err(|e| e.to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Lock the screen before the machine sleeps, and when logind says so.
pub async fn run_logind(ctx: Arc<Ctx>) {
    let Some(sys) = ctx.system.clone() else { return };
    let Ok(mut stream) = signals_from(&sys, LOGIND).await else { return };
    let mut inhibitor = take_inhibitor(&sys).await;
    while let Some(Ok(msg)) = stream.next().await {
        let (member, path) = {
            let h = msg.header();
            (h.member().map(|m| m.to_string()).unwrap_or_default(), h.path().map(|p| p.to_string()).unwrap_or_default())
        };
        match member.as_str() {
            "PrepareForSleep" => {
                let going: bool = msg.body().deserialize().unwrap_or(false);
                ctx.hub.sounds.sleeping(going);
                if going {
                    if forge_ipc::Config::load().0.idle.lock_on_suspend
                        && let Err(e) = comp_request(Request::Lock).await
                    {
                        tracing::warn!("lock before suspend: {e}");
                    }
                    inhibitor = None; // let the suspend go on
                } else if inhibitor.is_none() {
                    inhibitor = take_inhibitor(&sys).await;
                }
            }
            "Lock" if path.starts_with("/org/freedesktop/login1/session/") => {
                if let Err(e) = comp_request(Request::Lock).await {
                    tracing::warn!("lock: {e}");
                }
            }
            _ => {}
        }
    }
    drop(inhibitor);
}

async fn take_inhibitor(c: &Connection) -> Option<OwnedFd> {
    let r = c
        .call_method(Some(LOGIND), MANAGER_PATH, Some(MANAGER), "Inhibit", &("sleep", "Forge", "Lock the screen before sleeping", "delay"))
        .await
        .ok()?;
    r.body().deserialize::<OwnedFd>().ok()
}

impl Ctx {
    pub async fn set_power_profile(&self, profile: &str) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let known = self.hub.read(|s| s.power.profiles.clone());
        if !known.iter().any(|p| p == profile) {
            return Err(format!("power is {}", known.join(", ")));
        }
        set_prop(c, PPD, PPD_PATH, PPD, "ActiveProfile", Value::from(profile.to_string())).await.map_err(|e| e.to_string())
    }

    pub async fn power(&self, action: PowerAction) -> Result<(), String> {
        let c = self.system.as_ref().ok_or("no system bus")?;
        let manager = |m: &'static str| async move {
            c.call_method(Some(LOGIND), MANAGER_PATH, Some(MANAGER), m, &(true,)).await.map(|_| ()).map_err(|e| e.to_string())
        };
        let session = |m: &'static str| async move {
            c.call_method(Some(LOGIND), SESSION_PATH, Some(SESSION), m, &()).await.map(|_| ()).map_err(|e| e.to_string())
        };
        // Heard before the session ends; no sound holds it up for long, and
        // one that can't be played not at all.
        if matches!(action, PowerAction::Logout | PowerAction::Reboot | PowerAction::Shutdown)
            && let Some(done) = self.hub.sound("shut-down")
        {
            let _ = tokio::time::timeout(Duration::from_millis(2000), done).await;
        }
        match action {
            PowerAction::Suspend => manager("Suspend").await,
            PowerAction::Hibernate => manager("Hibernate").await,
            PowerAction::Reboot => manager("Reboot").await,
            PowerAction::Shutdown => manager("PowerOff").await,
            PowerAction::Logout => match comp_request(Request::Quit).await {
                Ok(()) => Ok(()),
                Err(e) => {
                    tracing::warn!("compositor quit failed ({e}); terminating the session");
                    session("Terminate").await
                }
            },
            PowerAction::Lock => match comp_request(Request::Lock).await {
                Ok(()) => Ok(()),
                Err(e) => {
                    tracing::warn!("compositor lock failed ({e}); asking logind");
                    session("Lock").await
                }
            },
        }
    }
}
