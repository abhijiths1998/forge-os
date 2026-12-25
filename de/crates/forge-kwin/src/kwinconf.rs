//! forge.toml as KWin's own config files, written into a folder that only
//! KWin reads (its XDG_CONFIG_HOME), never the user's ~/.config/kwinrc.

use std::path::Path;

use forge_ipc::Config;

const KWINRC: &str = include_str!("../../../session/kwin/kwinrc");

/// The effects ForgeDE manages; the rest stay as the defaults file has them.
pub const EFFECTS: [&str; 5] = ["blur", "scale", "fade", "slide", "maximize"];

pub fn effect_enabled(config: &Config, effect: &str) -> bool {
    match effect {
        "blur" => config.effects.blur,
        _ => config.effects.animations,
    }
}

/// An INI file as ordered groups ("[A][B]" kept as one header).
#[derive(Default, Debug)]
pub struct Ini(Vec<(String, Vec<(String, String)>)>);

impl Ini {
    pub fn parse(text: &str) -> Ini {
        let mut ini = Ini::default();
        let mut group = String::new();
        for line in text.lines().map(str::trim) {
            if line.starts_with('[') && line.ends_with(']') {
                group = line.to_string();
            } else if let Some((k, v)) = line.split_once('=')
                && !line.starts_with('#')
            {
                ini.set(&group, k.trim(), v.trim());
            }
        }
        ini
    }

    pub fn set(&mut self, group: &str, key: &str, value: impl ToString) {
        let i = self.0.iter().position(|(g, _)| g == group).unwrap_or_else(|| {
            self.0.push((group.to_string(), Vec::new()));
            self.0.len() - 1
        });
        let keys = &mut self.0[i].1;
        match keys.iter_mut().find(|(k, _)| k == key) {
            Some(kv) => kv.1 = value.to_string(),
            None => keys.push((key.to_string(), value.to_string())),
        }
    }

    fn overlay(&mut self, other: Ini) {
        for (g, keys) in other.0 {
            for (k, v) in keys {
                self.set(&g, &k, v);
            }
        }
    }

    pub fn text(&self) -> String {
        let mut out = String::new();
        for (g, keys) in &self.0 {
            if !g.is_empty() {
                out.push_str(g);
                out.push('\n');
            }
            for (k, v) in keys {
                out.push_str(&format!("{k}={v}\n"));
            }
            out.push('\n');
        }
        out
    }
}

pub fn workspace_names(config: &Config) -> Vec<String> {
    (1..=config.workspaces.count.clamp(1, 20)).map(|i| config.workspace_name(i)).collect()
}

const DECORATION: &str = "org.forgeos.decoration";

/// Forge's title bars if the plugin is there, else Breeze's.
fn decoration_library() -> &'static str {
    let extra = std::env::var_os("FORGE_QT_PLUGIN_DIRS");
    let found = extra
        .iter()
        .flat_map(std::env::split_paths)
        .chain(["/usr/lib/qt6/plugins".into()])
        .any(|d| d.join("org.kde.kdecoration3").join(format!("{DECORATION}.so")).is_file());
    if found { DECORATION } else { "org.kde.breeze" }
}

/// What the decoration plugin reads: forge.toml's side of the look, and where
/// theme.json is (KWin's own XDG_CONFIG_HOME isn't the user's).
fn decoration(c: &Config) -> Ini {
    let a = &c.appearance;
    let mut d = Ini::default();
    d.set("[General]", "ThemeFile", Config::path().with_file_name("theme.json").display());
    d.set("[General]", "FollowTheme", a.follow_forge_theme);
    d.set("[General]", "Dark", a.dark);
    d.set("[General]", "Accent", a.accent.trim_start_matches('#'));
    d.set("[General]", "CornerRadius", a.corner_radius);
    d.set("[General]", "TitleHeight", a.titlebar_height);
    d.set("[General]", "RoundedCorners", c.effects.rounded_corners);
    d.set("[General]", "Shadows", c.effects.shadows);
    d
}

/// Forge's lock screen (session/kwin/lockscreen).
const LOCK_THEME: &str = "org.forgeos.lockscreen";

/// KWin's screen locker: Forge's theme, and no idle timer of its own
/// (forge.toml's are the bridge's to run).
fn locker(c: &Config) -> [(&'static str, Ini); 2] {
    let mut l = Ini::default();
    l.set("[Daemon]", "Autolock", false);
    l.set("[Daemon]", "Timeout", 0);
    l.set("[Daemon]", "LockGrace", 0);
    l.set("[Daemon]", "RequirePassword", true);
    l.set("[Daemon]", "LockOnResume", c.idle.lock_on_suspend);
    let state = std::env::var_os("XDG_STATE_HOME")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| std::path::PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/state"));
    // The greeter runs with KWin's XDG_CONFIG_HOME: say where the user's is.
    l.set("[Greeter][LnF][General]", "ThemeFile", Config::path().with_file_name("theme.json").display());
    l.set("[Greeter][LnF][General]", "WallpaperFile", state.join("forge/wallpaper").display());
    let mut shell = Ini::default();
    shell.set("[Shell]", "ShellPackage", LOCK_THEME);
    [("kscreenlockerrc", l), ("plasmashellrc", shell)]
}

/// (file, what ForgeDE wants in it).
fn wanted(c: &Config) -> Vec<(&'static str, Ini)> {
    let mut kwin = Ini::parse(KWINRC);
    for e in EFFECTS {
        kwin.set("[Plugins]", &format!("{e}Enabled"), effect_enabled(c, e));
    }
    let library = decoration_library();
    kwin.set("[org.kde.kdecoration2]", "library", library);
    let names = workspace_names(c);
    kwin.set("[Desktops]", "Number", names.len());
    kwin.set("[Desktops]", "Rows", 1);
    for (i, n) in names.iter().enumerate() {
        kwin.set("[Desktops]", &format!("Name_{}", i + 1), n);
    }
    let focus = if c.general.focus_follows_mouse { "FocusFollowsMouse" } else { "ClickToFocus" };
    kwin.set("[Windows]", "FocusPolicy", focus);
    kwin.set("[Windows]", "ElectricBorderTiling", c.general.snap_to_edges);
    kwin.set("[Windows]", "ElectricBorderMaximize", c.general.snap_to_edges);

    let mut globals = Ini::default();
    globals.set("[KDE]", "AnimationDurationFactor", if c.effects.animations { c.effects.animation_speed } else { 0.0 });

    let i = &c.input;
    let mut xkb = Ini::default();
    xkb.set("[Layout]", "Use", true);
    xkb.set("[Layout]", "LayoutList", &i.keyboard_layout);
    xkb.set("[Layout]", "VariantList", &i.keyboard_variant);
    xkb.set("[Layout]", "Options", &i.keyboard_options);
    xkb.set("[Layout]", "ResetOldOptions", true);

    let mut input = Ini::default();
    input.set("[Keyboard]", "RepeatRate", i.repeat_rate);
    input.set("[Keyboard]", "RepeatDelay", i.repeat_delay);
    input.set("[Keyboard]", "NumLock", if i.numlock { 0 } else { 1 });
    input.set("[Mouse]", "cursorTheme", &c.appearance.cursor_theme);
    input.set("[Mouse]", "cursorSize", c.appearance.cursor_size);

    let mut files = vec![("kwinrc", kwin), ("kdeglobals", globals), ("kxkbrc", xkb), ("kcminputrc", input), ("forgedecorationrc", decoration(c))];
    files.extend(locker(c));
    files
}

/// Writes the files, keeping whatever else KWin has put in them.
pub const LOCK_MARKER: &str = "forge-kwin.locked";

/// The session puts this folder first on the wrapper's PATH, so a KWin started
/// again after a crash comes up already locked if the last one was. A first
/// start (no restart count) never does, whatever files are lying about.
pub fn write_launcher(dir: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    let bin = dir.join("bin");
    std::fs::create_dir_all(&bin)?;
    let script = format!(
        r#"#!/bin/sh
# Written by forge-kwin --write-config.
PATH=${{PATH#"${{0%/*}}:"}}
export PATH
if [ "${{KWIN_RESTART_COUNT:-0}}" -gt 0 ] && [ -e "${{XDG_RUNTIME_DIR}}/{LOCK_MARKER}" ]; then
    set -- --lockscreen "$@"
fi
exec kwin_wayland "$@"
"#
    );
    let tmp = bin.join("kwin_wayland.forge-tmp");
    std::fs::write(&tmp, script)?;
    std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o755))?;
    std::fs::rename(tmp, bin.join("kwin_wayland"))
}

pub fn write(dir: &Path, config: &Config) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    for (name, ours) in wanted(config) {
        let path = dir.join(name);
        let mut ini = Ini::parse(&std::fs::read_to_string(&path).unwrap_or_default());
        ini.overlay(ours);
        let tmp = dir.join(format!("{name}.forge-tmp"));
        std::fs::write(&tmp, ini.text())?;
        std::fs::rename(tmp, path)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_restarted_kwin_starts_locked() {
        use std::{os::unix::fs::PermissionsExt, process::Command};
        let dir = std::env::temp_dir().join(format!("forge-launcher-{}", std::process::id()));
        let real = dir.join("real");
        std::fs::create_dir_all(&real).unwrap();
        write_launcher(&dir).unwrap();
        std::fs::write(real.join("kwin_wayland"), "#!/bin/sh\necho \"$* $PATH\"\n").unwrap();
        std::fs::set_permissions(real.join("kwin_wayland"), std::fs::Permissions::from_mode(0o755)).unwrap();
        let path = format!("{}:{}", dir.join("bin").display(), real.display());
        // Another test starting a program right now may still hold the scripts
        // open for writing ("text file busy"): ask again.
        let args = |restarts: &str| {
            for _ in 0..200 {
                let out = Command::new(dir.join("bin/kwin_wayland"))
                    .arg("--xwayland")
                    .env("PATH", &path)
                    .env("XDG_RUNTIME_DIR", &dir)
                    .env("KWIN_RESTART_COUNT", restarts)
                    .output();
                match out {
                    Ok(out) if !out.stdout.is_empty() => return String::from_utf8(out.stdout).unwrap(),
                    _ => std::thread::sleep(std::time::Duration::from_millis(10)),
                }
            }
            panic!("the launcher never ran");
        };
        // Its own folder is off the PATH KWin's programs inherit.
        let plain = format!("--xwayland {}\n", real.display());
        assert_eq!(args("1"), plain);
        std::fs::write(dir.join(LOCK_MARKER), "").unwrap();
        // A first start never locks, whatever file is lying about.
        assert_eq!(args(""), plain);
        assert_eq!(args("0"), plain);
        assert_eq!(args("1"), format!("--lockscreen {plain}"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn merge_keeps_other_keys() {
        let dir = std::env::temp_dir().join(format!("forge-kwinconf-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("kwinrc"), "[Tiling][x]\ntiles=1\n[Desktops]\nId_1=abc\nNumber=9\n").unwrap();
        let mut c = Config::default();
        c.effects.animations = false;
        c.workspaces.names = vec!["web".into()];
        write(&dir, &c).unwrap();
        let text = std::fs::read_to_string(dir.join("kwinrc")).unwrap();
        for want in ["[Tiling][x]\ntiles=1", "Id_1=abc", "Number=4", "Name_1=web", "scaleEnabled=false", "blurEnabled=true", "zoomEnabled=false"] {
            assert!(text.contains(want), "{want} missing in {text}");
        }
        let deco = std::fs::read_to_string(dir.join("forgedecorationrc")).unwrap();
        assert!(deco.contains("TitleHeight=34") && deco.contains("theme.json"), "{deco}");
        let lock = std::fs::read_to_string(dir.join("kscreenlockerrc")).unwrap();
        assert!(lock.contains("Autolock=false") && lock.contains("theme.json"), "{lock}");
        for f in ["kwinrc", "kdeglobals", "kxkbrc", "kcminputrc", "forgedecorationrc", "kscreenlockerrc", "plasmashellrc"] {
            std::fs::remove_file(dir.join(f)).unwrap();
        }
        std::fs::remove_dir(dir).unwrap();
    }
}
