//! Global shortcuts through org.kde.kglobalaccel, which KWin hosts itself.
//! Registered by name (the combo), so bindings can be added and removed
//! without touching the script.

use std::collections::{BTreeMap, HashSet};

use zbus::{Connection, Proxy};

pub const COMPONENT: &str = "forge";
/// SetPresent | NoAutoloading: these keys, whatever was saved before.
const FLAGS: u32 = 2 | 4;

type Keys = Vec<(Vec<i32>,)>;
/// KGlobalShortcutInfo: action, action name, component, component name, …
type Info = (String, String, String, String, String, String, Vec<i32>, Vec<i32>);

fn seq(key: i32) -> (Vec<i32>,) {
    (vec![key, 0, 0, 0],)
}

fn action_id(name: &str) -> [&str; 4] {
    [COMPONENT, name, "ForgeDE", name]
}

pub async fn proxy(conn: &Connection) -> zbus::Result<Proxy<'static>> {
    Proxy::new(conn, "org.kde.kglobalaccel", "/kglobalaccel", "org.kde.KGlobalAccel").await
}

/// Takes `key` away from whoever else (KWin's own actions) holds it.
async fn free(accel: &Proxy<'_>, key: i32) -> zbus::Result<()> {
    let owners: Vec<Info> = accel.call("globalShortcutsByKey", &(seq(key), (0i32,))).await?;
    for (action, action_name, component, component_name, ..) in owners {
        if component == COMPONENT {
            continue;
        }
        let id = [component.as_str(), action.as_str(), component_name.as_str(), action_name.as_str()];
        let mut keys: Keys = accel.call("shortcutKeys", &(&id[..],)).await?;
        keys.retain(|(k,)| k.first() != Some(&key));
        accel.call::<_, _, ()>("setForeignShortcutKeys", &(&id[..], keys)).await?;
        tracing::debug!("took a key from {component}/{action}");
    }
    Ok(())
}

/// Makes KWin's set of Forge shortcuts exactly `wanted` (name → keys).
pub async fn apply(conn: &Connection, wanted: &BTreeMap<String, Vec<i32>>) -> zbus::Result<()> {
    let accel = proxy(conn).await?;
    // Ones left by an earlier run or a removed binding.
    let registered: Vec<Vec<String>> = accel.call("allActionsForComponent", &(&action_id("")[..],)).await?;
    let old: HashSet<String> = registered.into_iter().filter_map(|a| a.into_iter().nth(1)).collect();
    for name in old.iter().filter(|n| !wanted.contains_key(*n)) {
        let _: bool = accel.call("unregister", &(COMPONENT, name)).await?;
    }
    for (name, keys) in wanted {
        for key in keys {
            free(&accel, *key).await?;
        }
        let id = action_id(name);
        accel.call::<_, _, ()>("doRegister", &(&id[..],)).await?;
        let keys: Keys = keys.iter().map(|k| seq(*k)).collect();
        let got: Keys = accel.call("setShortcutKeys", &(&id[..], &keys, FLAGS)).await?;
        if got.is_empty() {
            tracing::warn!("KWin refused the shortcut {name}");
        }
    }
    Ok(())
}
