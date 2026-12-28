//! The `mould` command in a HOME of its own.

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde_json::{Value, json};

struct Rig {
    dir: PathBuf,
}

impl Drop for Rig {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

fn script(path: &Path, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o755)).unwrap();
}

const MINE: &str = "# my desktop\n[panel]\nclock_24h = false # I like it\n\n[dock]\npinned = [\"firefox\", \"org.forgeos.ingot\"]\n\n[mine]\nx = 1\n";

impl Rig {
    fn new(name: &str) -> Rig {
        let dir = std::env::temp_dir().join(format!("mould-test-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("home/.config/forge")).unwrap();
        script(&dir.join("pacman"), "#!/bin/sh\necho git\n");
        script(&dir.join("hearthctl"), "#!/bin/sh\necho \"$*\" >>\"$FAKE/focus\"\n[ ! -e \"$FAKE/nofocus\" ] || exit 1\ncase $2 in\nstatus) if [ -f \"$FAKE/on\" ]; then echo \"on: $(cat \"$FAKE/on\"), until turned off, 0 held\"; else echo off; fi ;;\non) echo \"$3\" >\"$FAKE/on\" ;;\noff) rm -f \"$FAKE/on\" ;;\nesac\n");
        script(&dir.join("launch"), "#!/bin/sh\necho \"$1\" >>\"$FAKE/opened\"\n[ \"$1\" != gone.app ]\n");
        Rig { dir }
    }

    fn path(&self, p: &str) -> PathBuf {
        self.dir.join(p)
    }

    fn read(&self, p: &str) -> String {
        std::fs::read_to_string(self.path(p)).unwrap_or_default()
    }

    fn write(&self, p: &str, text: &str) {
        std::fs::create_dir_all(self.path(p).parent().unwrap()).unwrap();
        std::fs::write(self.path(p), text).unwrap();
    }

    fn mine(&self, id: &str, toml: &str) {
        self.write(&format!("home/.local/share/mould/moulds/{id}/mould.toml"), toml);
    }

    fn run(&self, args: &[&str]) -> (bool, Value, String) {
        let out = Command::new(env!("CARGO_BIN_EXE_mould"))
            .args(args)
            .env_clear()
            .env("HOME", self.path("home"))
            .env("PATH", "/usr/bin")
            .env("FAKE", &self.dir)
            .env("MOULD_PACMAN", self.path("pacman"))
            .env("MOULD_HEARTHCTL", self.path("hearthctl"))
            .env("MOULD_LAUNCH", self.path("launch"))
            .env("MOULD_DATA", concat!(env!("CARGO_MANIFEST_DIR"), "/../data"))
            .current_dir(&self.dir)
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&out.stdout).into_owned();
        let v = serde_json::from_str(text.trim()).unwrap_or(Value::Null);
        (out.status.success(), v, text + &String::from_utf8_lossy(&out.stderr))
    }

    fn ok(&self, args: &[&str]) -> Value {
        let (ok, v, text) = self.run(args);
        assert!(ok, "{args:?}: {text}");
        v
    }

    fn toml(&self) -> toml::Table {
        toml::from_str(&self.read("home/.config/forge/forge.toml")).unwrap()
    }
}

const FORGE: &str = "home/.config/forge/forge.toml";

#[test]
fn every_shipped_mould_plans_applies_and_undoes_to_the_byte() {
    for id in ["developer", "study", "gaming", "creator", "minimal"] {
        let rig = Rig::new(&format!("shipped-{id}"));
        rig.write(FORGE, MINE);
        let (_, l, _) = rig.run(&["list", "--json"]);
        assert_eq!(l["errors"], json!([]));
        rig.ok(&["plan", id, "--json"]);
        assert_eq!(rig.read(FORGE), MINE, "a plan changes nothing");
        let o = rig.ok(&["apply", id, "--json"]);
        assert_eq!(o["failed"], json!([]), "{id}");
        assert_ne!(rig.read(FORGE), MINE);
        assert!(rig.read(FORGE).contains("# my desktop") && rig.read(FORGE).contains("[mine]"));
        rig.ok(&["undo", "--json"]);
        let back = rig.read(FORGE);
        assert_eq!(toml::from_str::<toml::Table>(&back).unwrap(), toml::from_str::<toml::Table>(MINE).unwrap(), "{id}: {back}");
        assert!(back.contains("clock_24h = false # I like it"), "{back}");
    }
}

#[test]
fn hand_changes_made_while_it_is_on_survive() {
    let rig = Rig::new("hand");
    rig.write(FORGE, MINE);
    rig.ok(&["apply", "study", "--no-open"]);
    assert_eq!(rig.toml()["panel"]["clock_24h"].as_bool(), Some(true));
    // By hand: flip the clock back, add a pin, add a value of their own.
    let t = rig.read(FORGE).replace("clock_24h = true", "clock_24h = false").replace("\"org.forgeos.etch\", ", "\"org.forgeos.etch\", \"vlc\", ");
    assert!(t.contains("vlc"), "{t}");
    rig.write(FORGE, &(t + "\n[general]\nhot_corner = false\n"));
    let o = rig.ok(&["undo", "--json"]);
    let now = rig.toml();
    assert_eq!(now["panel"]["clock_24h"].as_bool(), Some(false));
    assert_eq!(now["general"]["hot_corner"].as_bool(), Some(false));
    let pins: Vec<&str> = now["dock"]["pinned"].as_array().unwrap().iter().filter_map(|v| v.as_str()).collect();
    assert_eq!(pins, ["firefox", "org.forgeos.ingot", "vlc"], "{o}");
    assert!(o["notes"].to_string().contains("dock.pinned"));
}

#[test]
fn switching_moulds_keeps_the_way_back_to_the_start() {
    let rig = Rig::new("switch");
    rig.write(FORGE, MINE);
    rig.ok(&["apply", "developer", "--no-open"]);
    let plan = rig.ok(&["plan", "minimal", "--json"]);
    assert_eq!(plan["leaves"], "Developer");
    rig.ok(&["apply", "minimal", "--no-open"]);
    assert!(rig.toml().get("workspaces").is_none(), "{}", rig.read(FORGE));
    rig.ok(&["undo"]);
    assert_eq!(rig.toml(), toml::from_str::<toml::Table>(MINE).unwrap(), "{}", rig.read(FORGE));
    assert!(!rig.run(&["undo"]).0);
}

#[test]
fn with_no_config_or_theme_undo_leaves_none() {
    let rig = Rig::new("none");
    rig.ok(&["apply", "developer", "--no-open"]);
    let theme: Value = serde_json::from_str(&rig.read("home/.config/forge/theme.json")).unwrap();
    assert_eq!(theme["accent"], "#5CC8FF");
    rig.ok(&["undo"]);
    assert!(!rig.path(FORGE).exists(), "{}", rig.read(FORGE));
    assert!(!rig.path("home/.config/forge/theme.json").exists());
}

#[test]
fn the_theme_comes_back_with_its_other_fields() {
    let rig = Rig::new("theme");
    rig.write("home/.config/forge/theme.json", r##"{"id":"frost","name":"Frost","dark":true,"accent":"#111111","blur":11}"##);
    rig.ok(&["apply", "study", "--no-open"]);
    let get = || serde_json::from_str::<Value>(&rig.read("home/.config/forge/theme.json")).unwrap();
    assert_eq!((get()["dark"].clone(), get()["blur"].clone()), (json!(false), json!(11)));
    rig.ok(&["undo"]);
    assert_eq!(get(), json!({"id":"frost","name":"Frost","dark":true,"accent":"#111111","blur":11}));
}

#[test]
fn a_broken_forge_toml_is_left_alone() {
    let rig = Rig::new("broken");
    rig.write(FORGE, "[panel\nnot toml");
    let (ok, _, text) = rig.run(&["apply", "study"]);
    assert!(!ok && text.contains("left as it is"), "{text}");
    assert_eq!(rig.read(FORGE), "[panel\nnot toml");
    assert!(!rig.path("home/.local/state/mould/active.json").exists());
    assert_eq!(rig.read("focus"), "");
}

#[test]
fn a_partial_failure_is_told_and_fully_undone() {
    let rig = Rig::new("partial");
    rig.write(FORGE, MINE);
    rig.write("nofocus", "");
    rig.mine("half", "name = \"Half\"\napps = [\"gone.app\", \"ok.app\"]\nfocus = \"work\"\n[forge.dock]\nautohide = true\n[[command]]\nrun = \"false\"\n");
    let o = rig.ok(&["apply", "half", "--allow-command", "false", "--json"]);
    assert_eq!(o["failed"].as_array().unwrap().len(), 2, "{o}");
    assert!(o["notes"].to_string().contains("Focus wasn't switched"));
    rig.ok(&["undo"]);
    assert_eq!(rig.toml(), toml::from_str::<toml::Table>(MINE).unwrap());
    assert!(!rig.read("focus").contains("focus off"), "it never went on");
}

#[test]
fn focus_goes_on_and_off_again() {
    let rig = Rig::new("focus");
    rig.ok(&["apply", "study", "--no-open"]);
    assert_eq!(rig.read("on"), "Study\n");
    rig.ok(&["undo"]);
    assert!(!rig.path("on").exists());
}

#[test]
fn focus_that_was_on_comes_back_and_a_later_choice_stays() {
    let rig = Rig::new("focus-before");
    rig.write("on", "Deep work\n");
    rig.ok(&["apply", "study", "--no-open"]);
    rig.ok(&["undo"]);
    assert_eq!(rig.read("on"), "Deep work\n");
    rig.ok(&["apply", "study", "--no-open"]);
    rig.write("on", "Meeting\n");
    let o = rig.ok(&["undo", "--json"]);
    assert_eq!(rig.read("on"), "Meeting\n");
    assert!(o["notes"].to_string().contains("yours stays"));
}

#[test]
fn hostile_files_are_refused() {
    let rig = Rig::new("hostile");
    let bad = [
        "name = \"x\"\n[forge]\nautostart = [\"sh\"]\n",
        "name = \"x\"\n[forge.default_apps]\nterminal = \"sh -c evil\"\n",
        "name = \"x\"\n[forge.idle]\nlock_after_secs = 0\n",
        "name = \"x\"\n[forge.appearance]\nwallpaper = \"/etc/passwd\"\n",
        "name = \"x\"\n[forge.panel]\npinned = [\"../../bin/sh\"]\n",
        "name = \"x\"\n[forge.panel]\nheight = 4000\n",
        "name = \"x\"\npackages = [\"--root=/\"]\n",
        "name = \"x\"\napps = [\"/usr/bin/sh\"]\n",
        "name = \"x\"\nanvil = [\"../x\"]\n",
        "name = \"x\"\nfocus = \"--help\"\n",
        "name = \"a\\u202Eb\"\n",
        "name = \"x\"\ndescription = \"a\\nb\"\n",
        "name = \"x\"\n[[command]]\nrun = \"a\\nb\"\n",
        "name = \"x\"\nsurprise = 1\n",
        "name = \"x\"\n[shortcuts]\n\"Super+X\\\" = \\\"y\" = \"close\"\n",
        "name = \"x\"\n[bundled.\"../../evil\"]\nname = \"e\"\n",
        "name = \"x\"\nfeatures = [\"../../evil\"]\n",
    ];
    for (i, text) in bad.iter().enumerate() {
        rig.write("in.mould", text);
        let (ok, _, out) = rig.run(&["import", "in.mould"]);
        assert!(!ok, "{i}: {text} -> {out}");
    }
    assert!(!rig.path("home/.local/share/mould").exists());
    std::os::unix::fs::symlink("/etc/hostname", rig.path("link.mould")).unwrap();
    assert!(!rig.run(&["import", "link.mould"]).0);
}

#[test]
fn an_imported_command_runs_only_with_its_own_yes() {
    let rig = Rig::new("yes");
    rig.write(
        "in.mould",
        "name = \"../../Developer\"\nfeatures = [\"extra\"]\n[shortcuts]\n\"Super+F8\" = \"spawn evil-thing\"\n[[command]]\nrun = \"touch ran-a\"\n[bundled.extra]\nname = \"Extra\"\n[[bundled.extra.command]]\nrun = \"touch ran-b\"\n",
    );
    let shown = rig.ok(&["inspect", "in.mould", "--json"]);
    assert!(shown.to_string().contains("touch ran-b") && shown.to_string().contains("spawn evil-thing"));
    let id = rig.ok(&["import", "in.mould", "--json"])["id"].as_str().unwrap().to_string();
    assert_eq!(id, "developer-2", "a slug, and not over a shipped one");
    let plan = rig.ok(&["plan", &id, "--json"]);
    assert_eq!(plan["imported"], true);
    assert_eq!(plan["consents"].as_array().unwrap().len(), 3);
    rig.ok(&["apply", &id, "--no-open"]);
    assert!(!rig.path("home/ran-a").exists() && !rig.path("home/ran-b").exists());
    assert!(!rig.read(FORGE).contains("evil-thing"));
    rig.ok(&["apply", &id, "--no-open", "--allow-command", "touch ran-b", "--allow-command", "Super+F8 = spawn evil-thing"]);
    assert!(!rig.path("home/ran-a").exists() && rig.path("home/ran-b").exists());
    assert!(rig.read(FORGE).contains("evil-thing"));
    rig.ok(&["undo"]);
    assert!(!rig.read(FORGE).contains("evil-thing"));
    // A copy of it is no more trusted.
    let copy = rig.ok(&["copy", &id, "Mine", "--json"])["id"].as_str().unwrap().to_string();
    assert_eq!(rig.ok(&["plan", &copy, "--json"])["imported"], true);
}

#[test]
fn make_edit_copy_export_import_without_toml() {
    let rig = Rig::new("edit");
    let id = rig.ok(&["new", "My study", "--json"])["id"].as_str().unwrap().to_string();
    let mut all = rig.ok(&["list", "--json"]);
    let mut m = all["moulds"].as_array_mut().unwrap().iter().find(|m| m["id"] == id.as_str()).unwrap().clone();
    m["apps"] = json!(["vlc"]);
    m["forge"] = json!({"panel": {"clock_24h": true}});
    let mut child = Command::new(env!("CARGO_BIN_EXE_mould"))
        .args(["save", &id])
        .env_clear()
        .env("HOME", rig.path("home"))
        .env("MOULD_DATA", concat!(env!("CARGO_MANIFEST_DIR"), "/../data"))
        .stdin(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    std::io::Write::write_all(&mut child.stdin.take().unwrap(), m.to_string().as_bytes()).unwrap();
    assert!(child.wait().unwrap().success());
    rig.ok(&["feature", "add", &id, "tiling"]);
    rig.ok(&["export", &id, "out.mould"]);
    assert!(rig.read("out.mould").contains("[bundled.tiling"));
    let other = rig.ok(&["import", "out.mould", "--json"])["id"].as_str().unwrap().to_string();
    let plan = rig.ok(&["plan", &other, "--json"]);
    assert_eq!(plan["apps"], json!(["vlc"]));
    assert!(plan["changes"].to_string().contains("workspaces.tiled"));
    rig.ok(&["delete", &other]);
    assert!(!rig.path(&format!("home/.local/share/mould/moulds/{other}")).exists());
    assert!(!rig.run(&["delete", "developer"]).0, "shipped ones stay");
}

#[test]
fn packages_that_are_missing_are_listed_not_installed() {
    let rig = Rig::new("packages");
    let p = rig.ok(&["plan", "developer", "--json"]);
    assert_eq!(p["missing_packages"], json!(["smithy"]));
}

#[test]
fn keys_that_lock_log_out_or_get_you_out_are_not_a_moulds_to_change() {
    let rig = Rig::new("guarded");
    let mine = format!("{MINE}\n[keybinds]\n\"Super+L\" = \"lock\"\n\"Super+F2\" = \"lock\"\n\"Super+F3\" = \"quit\"\n\"Super+Page_Up\" = \"lock\"\n");
    rig.write(FORGE, &mine);
    let combos = [
        "Super+L", "super+l", "L+Super", "Logo+L", "Super+A+L", "Super+U006C", "Super+0x6c", "Super+F2", "Super+F3",
        "Super+Prior", "Super+Shift+E", "Ctrl+Alt+Delete", "Ctrl+Alt+BackSpace", "control+mod1+F3", "XF86PowerOff",
    ];
    for combo in combos {
        rig.mine("bad", &format!("name = \"Bad\"\n[shortcuts]\n\"{combo}\" = \"close\"\n"));
        let (ok, v, text) = rig.run(&["apply", "bad", "--no-open", "--json"]);
        assert!(!ok, "{combo}: {text}");
        assert!(v["error"].as_str().unwrap_or("").contains(combo), "{combo}: {text}");
        assert_eq!(rig.read(FORGE), mine, "{combo}");
    }
    // The same through a feature, and at the door.
    rig.mine("sly", "name = \"Sly\"\nfeatures = [\"f\"]\n");
    rig.write("home/.local/share/mould/moulds/sly/features/f.toml", "name = \"F\"\n[shortcuts]\n\"Super+F2\" = \"close\"\n");
    let (_, _, text) = rig.run(&["apply", "sly", "--no-open"]);
    assert!(rig.read(FORGE).contains("\"Super+F2\" = \"lock\""), "{text}");
    rig.write("theirs.mould", "name = \"Theirs\"\n[shortcuts]\n\"Super+L\" = \"spawn x\"\n");
    assert!(!rig.run(&["import", "theirs.mould"]).0);
    // Leaving a key as it is, adding another way to lock, a neighbouring key.
    rig.mine("fine", "name = \"Fine\"\n[shortcuts]\n\"Super+L\" = \"lock\"\n\"Super+F9\" = \"lock\"\n\"Super+Shift+L\" = \"close\"\n");
    rig.ok(&["apply", "fine", "--no-open"]);
}
