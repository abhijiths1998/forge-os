//! File-backed settings: do-not-disturb (dnd.json), dark mode (the Forge
//! theme), and the inotify watcher that keeps them and Forge Thermal's
//! profile live.

use std::{path::PathBuf, sync::Arc, time::Duration};

use futures_util::StreamExt;
use inotify::{Inotify, WatchMask};

use crate::{
    state::Ctx,
    thermal,
    util::{config_dir, find_tool, run_tool, runtime_forge_dir, state_dir, theme_sync, warn_shadowed},
};

fn dnd_file() -> PathBuf {
    state_dir().join("dnd.json")
}

fn theme_file() -> PathBuf {
    config_dir().join("theme.json")
}

pub fn parse_dnd(text: &str) -> bool {
    serde_json::from_str::<serde_json::Value>(text).ok().and_then(|v| v.get("enabled")?.as_bool()).unwrap_or(false)
}

/// Dark unless the theme says `"dark": false` (as forged reads it).
pub fn parse_dark(text: &str) -> bool {
    serde_json::from_str::<serde_json::Value>(text).ok().and_then(|v| v.get("dark")?.as_bool()).unwrap_or(true)
}

pub fn read_dnd() -> bool {
    std::fs::read_to_string(dnd_file()).map(|t| parse_dnd(&t)).unwrap_or(false)
}

pub fn read_dark() -> bool {
    std::fs::read_to_string(theme_file()).map(|t| parse_dark(&t)).unwrap_or(true)
}

pub fn refresh_files(ctx: &Ctx) {
    ctx.hub.set(|s| &mut s.dnd, read_dnd());
    ctx.hub.set(|s| &mut s.dark, read_dark());
    let profile = thermal::current_profile();
    let held = thermal::held_by_game();
    ctx.hub.modify(|s| {
        s.thermal.profile = profile;
        s.thermal.held_by_game = held;
    });
}

impl Ctx {
    pub async fn set_dnd(&self, enabled: bool) -> Result<(), String> {
        let path = dnd_file();
        std::fs::create_dir_all(path.parent().unwrap()).map_err(|e| e.to_string())?;
        let tmp = path.with_extension("tmp");
        std::fs::write(&tmp, format!("{{\n  \"enabled\": {enabled}\n}}\n")).map_err(|e| e.to_string())?;
        std::fs::rename(&tmp, &path).map_err(|e| e.to_string())?;
        self.hub.set(|s| &mut s.dnd, enabled);
        Ok(())
    }

    pub async fn set_dark(&self, enabled: bool) -> Result<(), String> {
        if !forge_wallpaper::set_pair_mode(enabled)? {
            let forge = find_tool("forge").ok_or("the forge tool is missing")?;
            run_tool(&forge, &["theme", if enabled { "dark" } else { "light" }]).await?;
        }
        self.hub.set(|s| &mut s.dark, read_dark());
        Ok(())
    }
}

pub async fn run(ctx: Arc<Ctx>) {
    refresh_files(&ctx);
    let dirs = [state_dir(), config_dir(), runtime_forge_dir(), PathBuf::from("/etc/forge-thermal")];
    let Ok(inotify) = Inotify::init() else { return };
    let mask = WatchMask::CLOSE_WRITE | WatchMask::MOVED_TO | WatchMask::CREATE | WatchMask::DELETE;
    for d in &dirs {
        let _ = std::fs::create_dir_all(d);
        if let Err(e) = inotify.watches().add(d, mask) {
            tracing::debug!("not watching {}: {e}", d.display());
        }
    }
    let Ok(mut events) = inotify.into_event_stream([0u8; 2048]) else { return };
    let mut sync_at: Option<tokio::time::Instant> = None;
    // Forge's app icons follow the accent: now, and after the theme or the
    // settings change (once they stop changing).
    let mut icons_at = Some(tokio::time::Instant::now());
    let sync_tool = theme_sync();
    if let Some(t) = &sync_tool {
        warn_shadowed(t);
    }
    loop {
        let sync = async {
            match sync_at {
                Some(t) => tokio::time::sleep_until(t).await,
                None => std::future::pending().await,
            }
        };
        let icons = async {
            match icons_at {
                Some(t) => tokio::time::sleep_until(t).await,
                None => std::future::pending().await,
            }
        };
        tokio::select! {
            _ = icons => {
                icons_at = None;
                // Off the one runtime thread, and one at a time.
                if tokio::task::spawn_blocking(crate::icons::refresh).await.unwrap_or(false) {
                    ctx.hub.emit(forge_ipc::Event::IconsChanged);
                }
            }
            ev = events.next() => {
                let Some(Ok(ev)) = ev else { return };
                let name = ev.name.map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                if !matches!(name.as_str(), "dnd.json" | "theme.json" | "current" | "thermal-held-by-game" | "forge.toml") {
                    continue;
                }
                tokio::time::sleep(Duration::from_millis(100)).await;
                if matches!(name.as_str(), "theme.json" | "forge.toml") {
                    icons_at = Some(tokio::time::Instant::now() + Duration::from_millis(700));
                }
                if name == "forge.toml" {
                    tokio::task::spawn_blocking(crate::power_policy::apply_battery_care);
                    continue;
                }
                refresh_files(&ctx);
                if name == "theme.json" {
                    // "Colour from wallpaper" just turned on (or the picture's
                    // colours were never applied): take them now. Writes
                    // theme.json only if something changes, so no loop.
                    tokio::task::spawn_blocking(|| {
                        if let Some(p) = forge_wallpaper::current() {
                            if let Err(e) = forge_wallpaper::follow_wallpaper(&p) {
                                tracing::warn!("colour from wallpaper: {e}");
                            }
                        }
                    });
                }
                if name == "theme.json" && ctx.sync_theme {
                    // The new theme goes everywhere once the writes settle.
                    sync_at = Some(tokio::time::Instant::now() + Duration::from_millis(200));
                }
            }
            _ = sync => {
                sync_at = None;
                if let Some(t) = &sync_tool {
                    if let Err(e) = run_tool(t, &["--no-login"]).await {
                        tracing::warn!("forge-theme-sync: {e}");
                    }
                    // The login screen asks polkit: don't hold the next change up.
                    let t = t.clone();
                    tokio::spawn(async move { run_tool(&t, &["--login-only"]).await });
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse() {
        assert!(parse_dnd(r#"{"enabled": true}"#));
        assert!(!parse_dnd("garbage"));
        assert!(!parse_dark(r#"{"dark": false}"#));
        assert!(parse_dark("{}"));
    }
}
