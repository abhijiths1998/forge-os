//! The laptop's power policy (forge.toml `[power]`):
//! - the lid and the power key: logind leaves them to us while we hold a
//!   "block" inhibitor. The fd closes when the daemon exits, so a crashed
//!   daemon gives logind back its own handling (suspend on lid close).
//!   The compositor decides what the lid does; it knows the screens.
//! - plugged in / unplugged: tells the compositor (idle timers), switches
//!   the power profile and dims the screen, and puts both back after.
//! - low battery: a warning, then the critical action.
//! - battery care: stop charging at about 80%.

use std::{path::PathBuf, sync::Arc, time::Duration};

use forge_ipc::{Config, PowerAction, Request, config::PowerChoice};
use futures_util::StreamExt;
use tokio::sync::Mutex;
use zbus::{
    Connection,
    zvariant::{OwnedFd, OwnedValue},
};

use crate::{
    notifications,
    power::comp_request,
    state::Ctx,
    util::{signals_from, watch},
};

const LOGIND: &str = "org.freedesktop.login1";
const MANAGER: &str = "org.freedesktop.login1.Manager";
const MANAGER_PATH: &str = "/org/freedesktop/login1";
const UPOWER: &str = "org.freedesktop.UPower";
const UPOWER_PATH: &str = "/org/freedesktop/UPower";

async fn get_prop(c: &Connection, dest: &str, path: &str, iface: &str, name: &str) -> Option<OwnedValue> {
    let reply = c.call_method(Some(dest), path, Some("org.freedesktop.DBus.Properties"), "Get", &(iface, name)).await.ok()?;
    reply.body().deserialize::<OwnedValue>().ok()
}

async fn get_bool(c: &Connection, dest: &str, path: &str, iface: &str, name: &str) -> Option<bool> {
    bool::try_from(get_prop(c, dest, path, iface, name).await?).ok()
}

pub async fn run(ctx: Arc<Ctx>) {
    let Some(sys) = ctx.system.clone() else { return };
    apply_battery_care();
    let inhibitor: Option<OwnedFd> = match sys
        .call_method(
            Some(LOGIND),
            MANAGER_PATH,
            Some(MANAGER),
            "Inhibit",
            &("handle-lid-switch:handle-power-key", "Forge", "Hearth handles the lid and the power button", "block"),
        )
        .await
    {
        Ok(m) => m.body().deserialize().ok(),
        Err(e) => {
            tracing::warn!("lid and power key stay with logind: {e}");
            None
        }
    };
    tokio::join!(run_lid(ctx.clone(), sys.clone(), inhibitor.is_some()), run_battery(ctx, sys));
    drop(inhibitor);
}

/// LidClosed changes → the compositor. If it can't be reached, sleep the
/// way logind would have, so a closed laptop never cooks in a bag.
async fn run_lid(ctx: Arc<Ctx>, sys: Connection, ours: bool) {
    if !ours {
        return;
    }
    let Ok(mut stream) = signals_from(&sys, LOGIND).await else { return };
    let mut last = get_bool(&sys, LOGIND, MANAGER_PATH, MANAGER, "LidClosed").await.unwrap_or(false);
    while let Some(Ok(msg)) = stream.next().await {
        let h = msg.header();
        if h.member().map(|m| m.as_str()) != Some("PropertiesChanged") || h.path().map(|p| p.as_str()) != Some(MANAGER_PATH) {
            continue;
        }
        let Some(closed) = get_bool(&sys, LOGIND, MANAGER_PATH, MANAGER, "LidClosed").await else { continue };
        if closed == last {
            continue;
        }
        last = closed;
        if let Err(e) = comp_request(Request::Lid { closed }).await {
            tracing::warn!("lid: compositor unreachable ({e})");
            if closed {
                let _ = ctx.power(PowerAction::Suspend).await;
            }
        }
    }
}

#[derive(Default)]
struct BatteryMemory {
    on_battery: Option<bool>,
    /// The profile before unplugging, to restore when plugged in again.
    profile_before: Option<String>,
    /// (brightness before, brightness we set) when dimmed on unplugging.
    brightness_before: Option<(u32, u32)>,
    warned: bool,
    critical: bool,
    /// Bumped whenever the critical state ends; a pending critical action
    /// from before then is called off.
    critical_gen: u64,
}

async fn run_battery(ctx: Arc<Ctx>, sys: Connection) {
    let mem = Arc::new(Mutex::new(BatteryMemory::default()));
    battery_changed(&ctx, &sys, &mem).await;
    let Ok(stream) = signals_from(&sys, UPOWER).await else { return };
    watch(stream, Duration::from_millis(300), || {
        let (ctx, sys, mem) = (ctx.clone(), sys.clone(), mem.clone());
        async move { battery_changed(&ctx, &sys, &mem).await }
    })
    .await;
}

async fn battery_changed(ctx: &Arc<Ctx>, sys: &Connection, mem: &Arc<Mutex<BatteryMemory>>) {
    let Some(on_battery) = get_bool(sys, UPOWER, UPOWER_PATH, UPOWER, "OnBattery").await else { return };
    let battery = crate::power::read_battery(sys).await;
    // No reading (UPower restarting, just resumed) is not an empty battery.
    if !battery.available {
        return;
    }
    let percent = battery.percent;
    let cfg = Config::load().0.power;
    let mut m = mem.lock().await;
    let before = m.on_battery.replace(on_battery);
    if before != Some(on_battery) {
        let _ = comp_request(Request::OnBattery { on_battery }).await;
    }
    // Only a real change acts; the daemon starting up doesn't.
    if before.is_some_and(|b| b != on_battery) {
        if on_battery {
            unplugged(ctx, &cfg, &mut m).await;
        } else {
            ctx.hub.sound("charger");
            plugged_in(ctx, &cfg, &mut m).await;
        }
    }
    if !on_battery || percent > cfg.low_battery_percent + 3 {
        m.warned = false;
    }
    if m.critical && (!on_battery || percent > cfg.critical_battery_percent + 1) {
        m.critical = false;
        m.critical_gen += 1;
    }
    if !on_battery {
        return;
    }
    if cfg.critical_battery_percent > 0 && percent <= cfg.critical_battery_percent && !m.critical {
        m.critical = true;
        m.warned = true;
        critical(ctx, &cfg, percent, mem.clone(), m.critical_gen);
    } else if cfg.low_battery_percent > 0 && percent <= cfg.low_battery_percent && !m.warned {
        m.warned = true;
        notifications::post_sound(&ctx.hub, "Battery low", &format!("{percent}% left. Plug in soon."), 2, "battery-low");
    }
}

async fn unplugged(ctx: &Ctx, cfg: &forge_ipc::config::Power, m: &mut BatteryMemory) {
    let power = ctx.hub.read(|s| s.power.clone());
    if cfg.auto_profile && power.available && power.active != cfg.battery_profile && power.profiles.contains(&cfg.battery_profile) {
        if ctx.set_power_profile(&cfg.battery_profile).await.is_ok() {
            m.profile_before = Some(power.active);
        }
    }
    let now = ctx.hub.read(|s| s.brightness.clone());
    let target = cfg.battery_brightness.clamp(5, 100);
    if cfg.dim_on_battery && now.available && now.percent > target && ctx.set_brightness(target).await.is_ok() {
        m.brightness_before = Some((now.percent, target));
    }
}

async fn plugged_in(ctx: &Ctx, cfg: &forge_ipc::config::Power, m: &mut BatteryMemory) {
    // Put back only what we changed and the user hasn't changed since.
    if let Some(p) = m.profile_before.take() {
        if ctx.hub.read(|s| s.power.active.clone()) == cfg.battery_profile {
            let _ = ctx.set_power_profile(&p).await;
        }
    }
    if let Some((before, set)) = m.brightness_before.take() {
        if ctx.hub.read(|s| s.brightness.percent).abs_diff(set) <= 1 {
            let _ = ctx.set_brightness(before).await;
        }
    }
}

/// Warn, give a minute to plug in, then sleep or shut down.
fn critical(ctx: &Arc<Ctx>, cfg: &forge_ipc::config::Power, percent: u32, mem: Arc<Mutex<BatteryMemory>>, generation: u64) {
    let action = match cfg.critical_action {
        PowerChoice::Suspend => PowerAction::Suspend,
        PowerChoice::Shutdown => PowerAction::Shutdown,
        _ => {
            notifications::post_sound(&ctx.hub, "Battery critical", &format!("{percent}% left. Plug in now."), 2, "battery-low");
            return;
        }
    };
    let what = if action == PowerAction::Suspend { "go to sleep" } else { "shut down" };
    notifications::post_sound(&ctx.hub, "Battery critical", &format!("{percent}% left. The laptop will {what} in 60 seconds unless you plug in."), 2, "battery-low");
    let ctx = ctx.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(60)).await;
        // Plugged in (even briefly) or charged back up since: called off.
        if mem.lock().await.critical_gen != generation {
            return;
        }
        let Some(sys) = ctx.system.clone() else { return };
        let level = crate::power::read_battery(&sys).await;
        let limit = Config::load().0.power.critical_battery_percent;
        if get_bool(&sys, UPOWER, UPOWER_PATH, UPOWER, "OnBattery").await == Some(true) && level.available && level.percent <= limit + 1 {
            tracing::warn!("battery critical: {what}");
            let _ = ctx.power(action).await;
        }
    });
}

/// Where this laptop takes "stop at ~80%": the kernel's generic charge
/// type, else Lenovo's conservation mode. (file, on value, off value)
fn battery_care_file() -> Option<(PathBuf, &'static str, &'static str)> {
    for e in std::fs::read_dir("/sys/class/power_supply").ok()?.flatten() {
        let f = e.path().join("charge_types");
        if std::fs::read_to_string(&f).is_ok_and(|s| s.contains("Long_Life")) {
            return Some((f, "Long_Life", "Standard"));
        }
    }
    for e in std::fs::read_dir("/sys/bus/platform/drivers/ideapad_acpi").ok()?.flatten() {
        let f = e.path().join("conservation_mode");
        if f.exists() {
            return Some((f, "1", "0"));
        }
    }
    None
}

/// The file's current choice: charge_types marks it as `[Standard]`.
fn battery_care_on(text: &str, on: &str) -> bool {
    let t = text.trim();
    t == on || t.contains(&format!("[{on}]"))
}

/// Make the battery's charging match forge.toml. Called at start and when
/// forge.toml changes; writes only on a difference.
pub fn apply_battery_care() {
    let want = Config::load().0.power.battery_care;
    let Some((file, on, off)) = battery_care_file() else { return };
    let now = std::fs::read_to_string(&file).map(|t| battery_care_on(&t, on)).unwrap_or(false);
    if now == want {
        return;
    }
    match std::fs::write(&file, if want { on } else { off }) {
        Ok(()) => tracing::info!("battery care {}", if want { "on" } else { "off" }),
        Err(e) => tracing::warn!("battery care: can't write {} ({e}); install Hearth's udev rule", file.display()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_marked_charge_type() {
        assert!(battery_care_on("Standard [Long_Life]\n", "Long_Life"));
        assert!(!battery_care_on("[Standard] Long_Life\n", "Long_Life"));
        assert!(battery_care_on("1\n", "1"));
        assert!(!battery_care_on("0\n", "1"));
    }
}
