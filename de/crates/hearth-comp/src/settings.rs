//! forge.toml and the Forge theme, followed live: inotify on
//! ~/.config/forge wakes us only when a file there is written, so a change
//! made in temper (or by hand) applies at once with no polling.

use std::os::fd::AsFd;

use inotify::{Inotify, WatchMask};
use smithay::reexports::calloop::{Interest, Mode, PostAction, generic::Generic};

use crate::{
    glass::{self, Look, Tier},
    state::Forge,
};

thread_local! {
    /// tier.json as last read (with the theme), not for every frame.
    static TIER: std::cell::Cell<Tier> = Default::default();
}

/// Wraps Inotify so calloop can poll its fd.
struct Watch(Inotify);

impl AsFd for Watch {
    fn as_fd(&self) -> std::os::fd::BorrowedFd<'_> {
        self.0.as_fd()
    }
}

impl Forge {
    pub fn start_config_watch(&mut self) {
        let path = forge_ipc::Config::path();
        let Some(dir) = path.parent().map(|p| p.to_path_buf()) else { return };
        let _ = std::fs::create_dir_all(&dir);
        let inotify = match Inotify::init() {
            Ok(i) => i,
            Err(e) => {
                tracing::warn!("no inotify, config changes need a restart: {e}");
                return;
            }
        };
        if let Err(e) = inotify.watches().add(&dir, WatchMask::CLOSE_WRITE | WatchMask::MOVED_TO | WatchMask::CREATE) {
            tracing::warn!("can't watch {}: {e}", dir.display());
            return;
        }
        let config_name = path.file_name().map(|n| n.to_os_string());
        let source = Generic::new(Watch(inotify), Interest::READ, Mode::Level);
        let inserted = self.loop_handle.insert_source(source, move |_, watch, state| {
            let mut buf = [0u8; 4096];
            let mut config = false;
            let mut theme = false;
            // Safety: the inotify instance isn't replaced while it's read.
            let inotify = unsafe { &mut watch.get_mut().0 };
            if let Ok(events) = inotify.read_events(&mut buf) {
                for ev in events {
                    match ev.name {
                        Some(n) if Some(n.to_os_string()) == config_name => config = true,
                        Some(n) if n == "theme.json" => theme = true,
                        _ => {}
                    }
                }
            }
            if config {
                state.reload_config();
            } else if theme && state.theme.reload() {
                tracing::info!("theme changed");
                state.apply_theme_overrides();
                state.request_redraw_all();
            }
            Ok(PostAction::Continue)
        });
        if let Err(e) = inserted {
            tracing::warn!("config watch not added: {e}");
        }
    }

    pub fn reload_config(&mut self) {
        let text = std::fs::read_to_string(forge_ipc::Config::path()).unwrap_or_default();
        let config = match forge_ipc::Config::parse(&text) {
            Ok(c) => c,
            Err(e) => {
                // A half-edited file keeps the last good config.
                tracing::warn!("forge.toml: {e} (keeping the previous settings)");
                return;
            }
        };
        // The notification's button took the safe-mode override away.
        let restored = self.safe_effects && !crate::crash::still_safe();
        self.safe_effects &= !restored;
        if config == self.config && !restored {
            return;
        }
        tracing::info!("config reloaded");
        let old = std::mem::replace(&mut self.config, config);
        self.rebuild_keybinds();
        if old.input != self.config.input {
            self.apply_input_config();
        }
        if old.appearance.wallpaper != self.config.appearance.wallpaper {
            let wp = self.config.appearance.wallpaper.clone();
            self.wallpaper.set_path(&wp);
            self.request_redraw_all();
        }
        if old.workspaces.tiled != self.config.workspaces.tiled {
            self.tiled_workspaces = self.config.workspaces.tiled.iter().copied().collect();
        }
        // Fewer workspaces: windows on removed ones move to the last.
        if self.config.workspaces.count < old.workspaces.count {
            let count = self.config.workspaces.count.clamp(1, 9);
            for w in self.all_windows().cloned().collect::<Vec<_>>() {
                if crate::state::win_data(&w, |d| d.workspace) > count {
                    self.move_to_workspace(&w, count);
                }
            }
            if self.active_workspace > count {
                self.switch_workspace(count);
            }
        }
        if old.outputs != self.config.outputs {
            self.apply_output_configs();
            // Switched on or off: at once.
            self.scan_screens();
        }
        self.theme.reload();
        self.apply_theme_overrides();
        self.relayout();
        self.ipc_changed();
        self.ipc_event(forge_ipc::Event::ConfigReloaded);
    }

    /// Changes one thing in forge.toml (the wallpaper from IPC), keeping the
    /// rest of the file as the user has it.
    pub fn persist_config_change(&mut self, f: impl FnOnce(&mut forge_ipc::Config)) {
        let (mut on_disk, err) = forge_ipc::Config::load();
        if err.is_some() {
            on_disk = self.config.clone();
        }
        f(&mut on_disk);
        if let Err(e) = on_disk.save() {
            tracing::warn!("couldn't save forge.toml: {e}");
        }
    }

    /// The look: the Forge theme (Theming Kit) unless forge.toml takes over,
    /// and the effect switches on top of either.
    pub fn apply_theme_overrides(&mut self) {
        let a = &self.config.appearance;
        let fx = &self.config.effects;
        self.theme.theme = self.theme.base.clone();
        let t = &mut self.theme.theme;
        if !a.follow_forge_theme {
            t.dark = a.dark;
            if let Some(c) = crate::theme::Rgba::hex(&a.accent, 1.0) {
                t.accent = c;
            }
            t.corner_radius = a.corner_radius as f32;
        }
        if !fx.rounded_corners {
            t.corner_radius = 0.0;
        }
        t.animations = animation_speed(t.animations, fx.animations && !self.safe_effects, fx.animation_speed);
        // Tier 1: the same movements in half the time, so half the frames.
        TIER.set(Tier::read());
        if TIER.get().short_motion {
            t.animations *= 2.0;
        }
        // Before the colours are blended: they wait for the picture.
        let dark = t.dark;
        self.wallpaper.set_mode(dark);
        self.theme.retarget();
    }

    pub fn blur_enabled(&self) -> bool {
        self.config.effects.blur && !self.safe_effects
    }

    pub fn glass_look(&self) -> Look {
        glass::chosen_look(&self.config.effects.look, TIER.get(), self.safe_effects)
    }
}

impl Forge {
    /// forge.toml's [[outputs]] entry for a screen (by connector name, or
    /// "make model").
    pub fn output_config(&self, output: &smithay::output::Output) -> Option<forge_ipc::config::OutputConfig> {
        let props = output.physical_properties();
        let long = format!("{} {}", props.make, props.model);
        self.config.outputs.iter().find(|o| o.name == output.name() || o.name == long).cloned()
    }

    /// Scale and position from forge.toml (mode is chosen when the screen
    /// connects). Screens without an entry sit side by side.
    pub fn apply_output_configs(&mut self) {
        use smithay::output::Scale;
        let outputs: Vec<_> = self.space.outputs().cloned().collect();
        let mut x = 0;
        for o in outputs {
            let cfg = self.output_config(&o);
            let scale = cfg.as_ref().and_then(|c| c.scale).filter(|s| (0.5..=4.0).contains(s));
            if let Some(s) = scale {
                if (o.current_scale().fractional_scale() - s).abs() > 0.001 {
                    o.change_current_state(None, None, Some(Scale::Fractional(s)), None);
                    tracing::info!("{}: scale {s}", o.name());
                }
            }
            let pos = cfg.as_ref().and_then(|c| c.position).map(|(px, py)| (px, py)).unwrap_or((x, 0));
            if self.space.output_geometry(&o).map(|g| (g.loc.x, g.loc.y)) != Some(pos) {
                o.change_current_state(None, None, None, Some(pos.into()));
                self.space.map_output(&o, pos);
            }
            let w = self.space.output_geometry(&o).map(|g| g.size.w).unwrap_or(0);
            x = x.max(pos.0 + w);
            if cfg.as_ref().and_then(|c| c.primary) == Some(true) {
                self.output = Some(o.clone());
            }
            smithay::desktop::layer_map_for_output(&o).arrange();
        }
        self.relayout();
    }
}

/// theme.json's animation speed with forge.toml's switch and duration factor
/// on it; 0 (off) stays off.
fn animation_speed(theme: f32, enabled: bool, factor: f64) -> f32 {
    if !enabled || theme <= 0.0 {
        0.0
    } else if factor > 0.0 {
        (theme as f64 / factor).clamp(0.1, 4.0) as f32
    } else {
        theme
    }
}

/// "1920x1080@144" (refresh optional) → (w, h, Hz).
pub fn parse_mode(s: &str) -> Option<(u16, u16, Option<u32>)> {
    let (res, hz) = match s.split_once('@') {
        Some((r, h)) => (r, h.trim().trim_end_matches("Hz").parse::<f64>().ok().map(|v| v.round() as u32)),
        None => (s, None),
    };
    let (w, h) = res.trim().split_once('x')?;
    Some((w.parse().ok()?, h.parse().ok()?, hz))
}

#[cfg(test)]
mod tests {
    #[test]
    fn animations_off_stays_off() {
        use super::animation_speed as s;
        assert_eq!((s(0.0, true, 1.0), s(1.0, false, 1.0), s(1.0, true, 2.0), s(2.0, true, 0.0)), (0.0, 0.0, 0.5, 2.0));
    }

    #[test]
    fn modes() {
        assert_eq!(super::parse_mode("1920x1080@144"), Some((1920, 1080, Some(144))));
        assert_eq!(super::parse_mode("2560x1440"), Some((2560, 1440, None)));
        assert_eq!(super::parse_mode("preferred"), None);
    }
}
