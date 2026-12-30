use super::*;

/// A config folder of the test's own.
struct Dir(PathBuf);

impl Dir {
    fn new(name: &str) -> Dir {
        let dir = std::env::temp_dir().join(format!("forge-save-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        Dir(dir)
    }
    fn file(&self, text: &str) -> PathBuf {
        let path = self.0.join("forge.toml");
        std::fs::write(&path, text).unwrap();
        path
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn read(path: &Path) -> String {
    std::fs::read_to_string(path).unwrap()
}

/// Loads `text`, changes it, saves it, and gives back the new file.
fn edit(name: &str, text: &str, change: impl FnOnce(&mut Config)) -> String {
    let dir = Dir::new(name);
    let path = dir.file(text);
    let base = Config::parse(text).unwrap();
    let mut new = base.clone();
    change(&mut new);
    write_config(&path, &new, Some(&base)).unwrap();
    let out = read(&path);
    assert_eq!(Config::parse(&out).unwrap(), new, "{out}");
    out
}

const COMMENTED: &str = r##"# head of the file

# about general
[general] # on the header
# above hot_corner
hot_corner = true # after hot_corner
snap_threshold = 12

[mine] # not Forge's
x = 1

[effects]
# above blur
blur = true # after blur
sparkle = "yes"

# the end
"##;

#[test]
fn only_the_changed_value_changes() {
    let out = edit("comments", COMMENTED, |c| c.effects.blur = false);
    assert_eq!(out, COMMENTED.replace("blur = true #", "blur = false #"));
}

#[test]
fn a_new_key_and_section_leave_the_rest() {
    let out = edit("new", COMMENTED, |c| {
        c.effects.shadows = false;
        c.power.battery_idle.lock_after_secs = 60;
    });
    for line in COMMENTED.lines() {
        assert!(out.contains(line), "lost {line:?} in {out}");
    }
    assert!(out.contains("shadows = false"));
    assert!(out.contains("[power.battery_idle]\nlock_after_secs = 60\n"), "{out}");
    // Only what changed: the other defaults aren't written out.
    assert!(!out.contains("animations") && !out.contains("[power]"), "{out}");
}

#[test]
fn nothing_changed_writes_nothing() {
    assert_eq!(edit("same", COMMENTED, |_| {}), COMMENTED);
}

#[test]
fn a_default_set_back_keeps_its_line() {
    let out = edit("default", "[general]\nsnap_threshold = 30 # wide\nhot_corner = false\n", |c| c.general.snap_threshold = 12);
    assert_eq!(out, "[general]\nsnap_threshold = 12 # wide\nhot_corner = false\n");
}

const BINDS: &str = "[keybinds]\n# windows\n\"Super+Q\" = \"close\" # quit it\n\"Super+L\" = \"lock\"\n# last\n\"Super+J\" = \"toggle-tiling\"\n";

#[test]
fn a_keybind_removed_and_added_again() {
    let dir = Dir::new("binds");
    let path = dir.file(BINDS);
    let base = Config::parse(BINDS).unwrap();
    let mut without = base.clone();
    without.keybinds.retain(|b| b.combo != "Super+Q" && b.combo != "Super+J");
    write_config(&path, &without, Some(&base)).unwrap();
    let out = read(&path);
    assert_eq!(Config::parse(&out).unwrap().keybinds, without.keybinds, "{out}");
    assert!(out.contains("# windows") && out.contains("# last"), "{out}");

    let mut again = without.clone();
    again.keybinds.push(base.keybinds[0].clone());
    write_config(&path, &again, Some(&without)).unwrap();
    let out = read(&path);
    assert!(out.contains("\"Super+Q\" = \"close\""), "{out}");
    assert_eq!(Config::parse(&out).unwrap().keybinds.len(), 2);
}

#[test]
fn a_first_keybinds_table_is_whole() {
    let out = edit("firstbinds", "[effects]\nblur = false\n", |c| {
        c.keybinds.remove(0);
    });
    assert!(out.contains("[keybinds]") && out.starts_with("[effects]\nblur = false\n"), "{out}");
}

const LISTS: &str = r#"autostart = [
    # the first
    "one", # about one
    "two", # about two
    "three", # about three
]

[workspaces]
tiled = [1, 2] # these

[dock]
pinned = ["a", "b"]
"#;

#[test]
fn arrays_keep_their_comments() {
    let out = edit("arrays", LISTS, |c| {
        c.autostart = vec!["one".into(), "three".into(), "four".into()];
        c.workspaces.tiled = vec![2, 3];
        c.dock.pinned = Some(vec!["b".into()]);
    });
    assert!(out.contains("    # the first\n    \"one\", # about one\n    \"three\", # about three\n    \"four\",\n]"), "{out}");
    assert!(out.contains("tiled = [2, 3] # these"), "{out}");
    assert!(out.contains("pinned = [\"b\"]"), "{out}");
    assert!(!out.contains("about two"), "{out}");

    let out = edit("arrays2", &out, |c| {
        c.autostart.clear();
        c.dock.pinned = None;
    });
    assert!(out.contains("# the first") && !out.contains("pinned"), "{out}");
}

#[test]
fn inline_tables() {
    let text = "effects = { blur = true, mine = 3 } # short\ndock = {autohide = false}\n";
    let out = edit("inline", text, |c| {
        c.effects.blur = false;
        c.effects.shadows = false;
        c.dock.autohide = true;
    });
    assert!(out.starts_with("effects = { blur = false, mine = 3"), "{out}");
    assert!(out.contains("# short") && out.contains("dock = {autohide = true}"), "{out}");
}

const RULES: &str = r#"# screens
[[outputs]]
name = "eDP-1"
scale = 1.5 # sharp
colour = "warm"

[[window_rules]]
# the first rule
app_id = "one"
float = true
note = "keep"

[[window_rules]]
app_id = "two"
"#;

#[test]
fn entries_keep_their_unknown_keys() {
    let out = edit("entries", RULES, |c| {
        c.outputs[0].scale = Some(2.0);
        c.window_rules[0].float = Some(false);
        c.window_rules.remove(1);
        c.window_rules.push(crate::config::WindowRule { app_id: "three".into(), ..Default::default() });
    });
    for kept in ["# screens", "scale = 2.0 # sharp", "colour = \"warm\"", "# the first rule", "note = \"keep\""] {
        assert!(out.contains(kept), "lost {kept:?} in {out}");
    }
    assert!(!out.contains("\"two\""), "{out}");
    let out = edit("entries2", &out, |c| c.window_rules.clear());
    assert!(out.contains("window_rules = []"), "{out}");
    edit("entries3", &out, |c| c.window_rules.push(crate::config::WindowRule { app_id: "x".into(), ..Default::default() }));
}

#[test]
fn crlf_stays_crlf() {
    let out = edit("crlf", &COMMENTED.replace('\n', "\r\n"), |c| {
        c.effects.blur = false;
        c.general.focus_follows_mouse = true;
    });
    assert!(out.contains("blur = false # after blur\r\n"), "{out:?}");
    assert_eq!(out.matches('\n').count(), out.matches("\r\n").count(), "{out:?}");
}

#[test]
fn a_hand_edit_of_another_key_survives() {
    let dir = Dir::new("concurrent");
    let start = "[effects]\nblur = true\nshadows = true\n[[window_rules]]\napp_id = \"one\"\n";
    let path = dir.file(start);
    let base = Config::parse(start).unwrap();
    let mut new = base.clone();
    new.effects.blur = false;
    new.window_rules[0].float = Some(true);
    dir.file("[effects]\nblur = true\nshadows = false # by hand\n[general]\nhot_corner = false\n[[window_rules]]\napp_id = \"one\"\ncenter = true\n[[window_rules]]\napp_id = \"hand\"\n");
    write_config(&path, &new, Some(&base)).unwrap();
    let c = Config::parse(&read(&path)).unwrap();
    assert!(!c.effects.blur && !c.effects.shadows && !c.general.hot_corner);
    assert_eq!(c.window_rules.len(), 2);
    assert_eq!((c.window_rules[0].float, c.window_rules[0].center), (Some(true), Some(true)));
    assert!(read(&path).contains("# by hand"));
}

#[test]
fn a_broken_file_is_left_alone() {
    let dir = Dir::new("broken");
    let path = dir.file("[effects\nblur = ");
    let err = write_config(&path, &Config::default(), None).unwrap_err();
    assert_eq!(err.kind(), io::ErrorKind::InvalidData);
    assert_eq!(read(&path), "[effects\nblur = ");
    // Emptied on request: written afresh.
    dir.file("");
    write_config(&path, &Config::default(), None).unwrap();
    assert_eq!(Config::parse(&read(&path)).unwrap(), Config::default());
}

#[test]
fn a_symlink_and_the_mode_stay() {
    let dir = Dir::new("link");
    let real = dir.0.join("dotfiles");
    std::fs::create_dir(&real).unwrap();
    let real = real.join("forge.toml");
    std::fs::write(&real, "[effects]\nblur = true\n").unwrap();
    std::fs::set_permissions(&real, std::fs::Permissions::from_mode(0o640)).unwrap();
    let link = dir.0.join("forge.toml");
    std::os::unix::fs::symlink("dotfiles/forge.toml", &link).unwrap();
    let mut new = Config::parse(&read(&link)).unwrap();
    new.effects.blur = false;
    write_config(&link, &new, None).unwrap();
    assert_eq!(std::fs::read_link(&link).unwrap(), PathBuf::from("dotfiles/forge.toml"));
    assert_eq!(read(&real), "[effects]\nblur = false\n");
    assert_eq!(std::fs::metadata(&real).unwrap().permissions().mode() & 0o777, 0o640);
    assert_eq!(std::fs::read_dir(&dir.0).unwrap().count(), 2, "temp files left");
}

#[test]
fn save_uses_what_was_loaded() {
    let dir = Dir::new("loaded");
    let path = dir.file("[effects]\nblur = true\n");
    let mut config = Config::parse(&read(&path)).unwrap();
    remember(path.clone(), &config);
    dir.file("[effects]\nblur = true\nshadows = false\n");
    config.effects.blur = false;
    save(path.clone(), &config).unwrap();
    assert_eq!(read(&path), "[effects]\nblur = false\nshadows = false\n");
    // And again, without having read the hand edit.
    config.effects.animations = false;
    save(path.clone(), &config).unwrap();
    assert!(read(&path).contains("shadows = false"));
}

// ---- the hot corner goes off once ----

use crate::config_io::{turn_hot_corner_off, without_hot_corner};

#[test]
fn a_saved_hot_corner_goes_off_and_the_rest_stays() {
    let dir = Dir::new("corner");
    let path = dir.file(COMMENTED);
    turn_hot_corner_off(&path).unwrap();
    assert_eq!(read(&path), COMMENTED.replace("hot_corner = true #", "hot_corner = false #"));
    assert!(dir.0.join("hot-corner-off").exists());
    assert!(!Config::parse(&read(&path)).unwrap().general.hot_corner);
}

#[test]
fn a_hot_corner_turned_on_again_stays_on() {
    let dir = Dir::new("corner-again");
    let path = dir.file("[general]\nhot_corner = true\n");
    turn_hot_corner_off(&path).unwrap();
    dir.file("[general]\nhot_corner = true\n");
    turn_hot_corner_off(&path).unwrap();
    assert!(Config::parse(&read(&path)).unwrap().general.hot_corner);
}

#[test]
fn a_new_install_is_stamped_without_a_file() {
    let dir = Dir::new("corner-new");
    let path = dir.0.join("not-yet").join("forge.toml");
    turn_hot_corner_off(&path).unwrap();
    assert!(!path.exists() && path.with_file_name("hot-corner-off").exists());
    assert!(!Config::default().general.hot_corner);
}

#[test]
fn a_broken_file_waits_to_be_put_right() {
    let dir = Dir::new("corner-broken");
    let path = dir.file("[general\nhot_corner = true\n");
    turn_hot_corner_off(&path).unwrap();
    assert!(!dir.0.join("hot-corner-off").exists());
    dir.file("[general]\nhot_corner = true\n");
    turn_hot_corner_off(&path).unwrap();
    assert_eq!(read(&path), "[general]\nhot_corner = false\n");
}

#[test]
fn only_a_written_true_is_changed() {
    assert_eq!(without_hot_corner("[general]\nhot_corner = false\n"), None);
    assert_eq!(without_hot_corner("[effects]\nblur = true\n"), None);
    let crlf = "[general]\r\nhot_corner = true # mine\r\n";
    assert_eq!(without_hot_corner(crlf).unwrap(), crlf.replace("true", "false"));
    assert_eq!(without_hot_corner("general.hot_corner = true\n").unwrap(), "general.hot_corner = false\n");
}
