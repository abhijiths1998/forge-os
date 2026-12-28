//! The `anvil` command against a pretend pacman and a HOME of its own.

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde_json::Value;

/// `repo`: "name MiB deps,…"; `installed`: "name reason". No root, no real
/// database.
const PACMAN: &str = r#"#!/bin/sh
d=$FAKE
op=$1; shift
names() { for a in "$@"; do case $a in -*|%n) ;; *) echo "$a";; esac; done; }
has() { grep -q "^$1 " "$d/installed"; }
row() { grep "^$1 " "$d/repo"; }
deps() { row "$1" | awk '{print $3}' | tr ',' ' '; }
closure() { for n in "$@"; do for x in $(deps "$n"); do [ "$x" = - ] || { has "$x" || closure "$x"; }; done; has "$n" || echo "$n"; done; }
case $op in
-Qq) awk '{print $1}' "$d/installed" ;;
-Si) r=0; for n in $(names "$@"); do if row "$n" >/dev/null; then
       printf 'Repository      : extra\nName            : %s\nVersion         : 1.0-1\nDownload Size   : 1.00 MiB\nInstalled Size  : %s MiB\n\n' "$n" "$(row "$n" | awk '{print $2}')"
     else echo "error: package '$n' was not found" >&2; r=1; fi; done; exit $r ;;
-Sp) closure $(names "$@") | sort -u ;;
-S) echo "$*" >>"$d/log"
    [ -e "$d/fail" ] && { [ -e "$d/partial" ] && echo "$(cat "$d/partial") dependency" >>"$d/installed"; echo "error: failed to commit transaction" >&2; exit 1; }
    for n in $(names "$@"); do for p in $(closure "$n" | sort -u); do has "$p" && continue
      if [ "$p" = "$n" ]; then echo "$p explicit" >>"$d/installed"; else echo "$p dependency" >>"$d/installed"; fi; done; done ;;
-R) echo "-R $*" >>"$d/log"; for n in $(names "$@"); do grep -v "^$n " "$d/installed" >"$d/i2"; mv "$d/i2" "$d/installed"; done ;;
-Qi) for n in $(names "$@"); do
      by=$(for p in $(awk '{print $1}' "$d/installed"); do for x in $(deps "$p"); do [ "$x" = "$n" ] && printf '%s  ' "$p"; done; done)
      if grep -q "^$n explicit" "$d/installed"; then why="Explicitly installed"; else why="Installed as a dependency for another package"; fi
      printf 'Name            : %s\nRequired By     : %s\nOptional For    : None\nInstall Reason  : %s\nInstalled Size  : %s MiB\n\n' "$n" "${by:-None}" "$why" "$(row "$n" | awk '{print $2}')"
    done ;;
esac
"#;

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

impl Rig {
    fn new(name: &str) -> Rig {
        let dir = std::env::temp_dir().join(format!("anvil-test-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("home")).unwrap();
        script(&dir.join("pacman"), PACMAN);
        // As the real one: 126 when no password is given.
        script(&dir.join("pkexec"), "#!/bin/sh\n[ -e \"$FAKE/nopassword\" ] && exit 126\nexec \"$@\"\n");
        let rig = Rig { dir };
        rig.write("repo", "go 200 glibc\nglibc 40 -\ngopls 30 glibc\ndelve 15 glibc\ngo-tools 70 -\ngolangci-lint 50 -\ngit 30 perl\nperl 60 -\n");
        rig.write("installed", "glibc dependency\n");
        rig
    }

    fn write(&self, name: &str, text: &str) {
        std::fs::write(self.dir.join(name), text).unwrap();
    }

    fn read(&self, name: &str) -> String {
        std::fs::read_to_string(self.dir.join(name)).unwrap_or_default()
    }

    fn installed(&self) -> Vec<String> {
        let mut v: Vec<String> = self.read("installed").lines().map(|l| l.split(' ').next().unwrap().into()).collect();
        v.sort();
        v
    }

    fn run(&self, args: &[&str]) -> (bool, Value, String) {
        let out = Command::new(env!("CARGO_BIN_EXE_anvil"))
            .args(args)
            .env_clear()
            .env("HOME", self.dir.join("home"))
            .env("PATH", format!("{}:/usr/bin", self.dir.join("bin").display()))
            .env("FAKE", &self.dir)
            .env("ANVIL_PACMAN", self.dir.join("pacman"))
            .env("ANVIL_PKEXEC", self.dir.join("pkexec"))
            .env("ANVIL_DATA", concat!(env!("CARGO_MANIFEST_DIR"), "/../data"))
            .current_dir(&self.dir)
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&out.stdout).into_owned();
        let json = serde_json::from_str(text.trim()).unwrap_or(Value::Null);
        (out.status.success(), json, text + &String::from_utf8_lossy(&out.stderr))
    }
}

fn go_set(l: &Value) -> Value {
    l["sets"].as_array().unwrap().iter().find(|s| s["id"] == "go").unwrap().clone()
}

#[test]
fn the_shipped_sets_all_load() {
    let rig = Rig::new("sets");
    let (ok, l, text) = rig.run(&["list", "--json"]);
    assert!(ok, "{text}");
    assert_eq!(l["errors"], serde_json::json!([]));
    assert_eq!(l["sets"].as_array().unwrap().len(), 10);
}

#[test]
fn plan_lists_dependencies_and_changes_nothing() {
    let rig = Rig::new("plan");
    let (ok, p, text) = rig.run(&["add", "go", "--dry-run", "--json"]);
    assert!(ok, "{text}");
    let names: Vec<&str> = p["install"].as_array().unwrap().iter().map(|i| i["name"].as_str().unwrap()).collect();
    assert_eq!(names, ["delve", "git", "go", "go-tools", "golangci-lint", "gopls", "perl"]);
    assert_eq!(p["installed_size"], 455u64 * 1048576);
    assert_eq!(rig.read("log"), "");
    assert_eq!(rig.installed(), ["glibc"]);
}

#[test]
fn a_repository_that_is_not_archs_is_named() {
    let rig = Rig::new("foreign");
    rig.write("pacman", &PACMAN.replace("Repository      : extra", "Repository      : chaotic-aur"));
    let (ok, p, text) = rig.run(&["add", "--packages", "go", "--dry-run", "--json"]);
    assert!(ok, "{text}");
    assert_eq!(p["install"][0]["foreign"], "chaotic-aur");
}

#[test]
fn nothing_installs_without_a_yes() {
    let rig = Rig::new("noyes");
    let (ok, _, text) = rig.run(&["add", "go"]);
    assert!(!ok, "{text}");
    assert_eq!(rig.read("log"), "");
}

#[test]
fn add_then_remove_leaves_what_was_there_and_what_is_needed() {
    let rig = Rig::new("remove");
    let (ok, _, text) = rig.run(&["add", "go", "--yes"]);
    assert!(ok, "{text}");
    assert!(rig.read("log").starts_with("--noconfirm -- delve git go go-tools golangci-lint gopls\n"), "{}", rig.read("log"));
    // Something installed by hand since needs perl.
    rig.write("repo", &(rig.read("repo") + "mytool 1 perl\n"));
    rig.write("installed", &(rig.read("installed") + "mytool explicit\n"));
    let (ok, r, text) = rig.run(&["remove", "go", "--yes", "--json"]);
    assert!(ok, "{text}");
    // git stays in the database's answer only if needed: it isn't.
    assert_eq!(r["keep"], serde_json::json!([["perl", "mytool needs it"]]));
    assert_eq!(rig.installed(), ["glibc", "mytool", "perl"]);
}

#[test]
fn what_two_sets_added_stays_until_the_last() {
    let rig = Rig::new("shared");
    assert!(rig.run(&["add", "go", "--parts", "go", "--yes"]).0);
    assert!(rig.run(&["add", "--packages", "gopls", "--yes"]).0);
    // Recorded under two names: removing one leaves the other's.
    assert!(rig.run(&["remove", "go", "--yes"]).0);
    assert_eq!(rig.installed(), ["glibc", "gopls"]);
    assert!(rig.run(&["remove", "extras", "--yes"]).0);
    assert_eq!(rig.installed(), ["glibc"]);
}

#[test]
fn a_cancelled_password_changes_nothing() {
    let rig = Rig::new("cancel");
    rig.write("nopassword", "");
    let (ok, v, text) = rig.run(&["add", "go", "--yes", "--json"]);
    assert!(!ok);
    assert_eq!(v["error"], "Cancelled: no password was given.", "{text}");
    assert!(!rig.dir.join("home/.local/state/anvil/added.json").exists());
}

#[test]
fn a_failure_half_way_is_still_recorded_and_undone() {
    let rig = Rig::new("partial");
    rig.write("fail", "");
    rig.write("partial", "perl");
    let (ok, _, text) = rig.run(&["add", "go", "--yes"]);
    assert!(!ok && text.contains("failed to commit"), "{text}");
    assert!(rig.read("home/.local/state/anvil/added.json").contains("perl"));
    std::fs::remove_file(rig.dir.join("fail")).unwrap();
    assert!(rig.run(&["remove", "go", "--yes"]).0);
    assert_eq!(rig.installed(), ["glibc"]);
}

#[test]
fn a_package_that_is_gone_is_said_and_left_out() {
    let rig = Rig::new("gone");
    rig.write("repo", &rig.read("repo").replace("delve 15 glibc\n", ""));
    let (_, l, _) = rig.run(&["list", "--json"]);
    let debug = go_set(&l)["parts"].as_array().unwrap().iter().find(|p| p["id"] == "debug").unwrap().clone();
    assert_eq!(debug["unavailable"], serde_json::json!(["delve"]));
    let (ok, p, text) = rig.run(&["add", "go", "--dry-run", "--json"]);
    assert!(ok, "{text}");
    assert_eq!(p["unavailable"], serde_json::json!(["delve"]));
    assert!(rig.run(&["add", "go", "--yes"]).0);
    assert!(!rig.installed().contains(&"delve".to_string()));
}

#[test]
fn a_users_set_is_added_and_a_hostile_one_refused() {
    let rig = Rig::new("userset");
    let dir = rig.dir.join("home/.config/anvil/sets");
    std::fs::create_dir_all(&dir).unwrap();
    let set = |id: &str, pkg: &str| format!("id = \"{id}\"\nname = \"Mine\"\nsummary = \"x\"\n[[part]]\nid = \"a\"\nname = \"a\"\nrole = \"r\"\npackages = [\"{pkg}\"]\n");
    std::fs::write(dir.join("mine.toml"), set("mine", "go")).unwrap();
    std::fs::write(dir.join("evil.toml"), set("evil", "--root=/tmp")).unwrap();
    let (_, l, _) = rig.run(&["list", "--json"]);
    assert_eq!(l["sets"].as_array().unwrap().len(), 11);
    assert!(l["errors"][0].as_str().unwrap().contains("bad package name"));
    let (ok, _, _) = rig.run(&["add", "--packages", "--overwrite=*", "--yes"]);
    assert!(!ok);
    assert_eq!(rig.read("log"), "");
}

#[test]
fn a_project_says_what_is_missing_without_running_it() {
    let rig = Rig::new("open");
    let p = rig.dir.join("proj");
    std::fs::create_dir_all(&p).unwrap();
    std::fs::write(p.join("go.mod"), "module x\n\ngo 1.99\n").unwrap();
    script(&p.join("go"), "#!/bin/sh\ntouch RAN\n");
    script(&rig.dir.join("bin/go"), "#!/bin/sh\necho 'go version go1.24.3 linux/amd64'\n");
    let (ok, o, text) = rig.run(&["open", "proj", "--json"]);
    assert!(ok, "{text}");
    let need = |c: &str| o["needs"].as_array().unwrap().iter().find(|n| n["command"] == c).unwrap().clone();
    assert_eq!(need("go")["status"], "old");
    assert_eq!(need("go")["found"], "1.24.3");
    assert!(!p.join("RAN").exists() && !rig.dir.join("RAN").exists());
}

#[test]
fn doctor_names_what_is_wrong_in_path() {
    let rig = Rig::new("doctor");
    script(&rig.dir.join("bin/go"), "#!/bin/sh\necho 'error while loading shared libraries' >&2\nexit 127\n");
    let out = Command::new(env!("CARGO_BIN_EXE_anvil"))
        .args(["doctor", "--json"])
        .env_clear()
        .env("HOME", rig.dir.join("home"))
        .env("PATH", format!("{0}/bin:{0}/bin:{0}/nothing:.", rig.dir.display()))
        .env("ANVIL_DATA", concat!(env!("CARGO_MANIFEST_DIR"), "/../data"))
        .output()
        .unwrap();
    let v: Value = serde_json::from_slice(&out.stdout).unwrap();
    let text = v["problems"].to_string();
    for want in ["relative entry", "does not exist", "2 times", "go does not run"] {
        assert!(text.contains(want), "{want}: {text}");
    }
}

#[test]
fn every_template_makes_a_project_and_refuses_bad_names() {
    let rig = Rig::new("templates");
    let (_, all, _) = rig.run(&["templates", "--json"]);
    let ids: Vec<String> = all.as_array().unwrap().iter().map(|t| t["id"].as_str().unwrap().into()).collect();
    assert_eq!(ids.len(), 9);
    for id in &ids {
        let (ok, _, text) = rig.run(&["new", id, &format!("my-{id}"), "."]);
        assert!(ok, "{id}: {text}");
        let dir = rig.dir.join(format!("my-{id}"));
        assert!(dir.join(".editorconfig").is_file());
        assert!(dir.join(".git").is_dir(), "{id}");
    }
    assert!(rig.dir.join("my-python/src/my_python/__init__.py").is_file());
    for bad in ["../x", "a/b", "", "-x", "a b"] {
        assert!(!rig.run(&["new", "go", bad, "."]).0, "{bad:?}");
    }
    assert!(!rig.run(&["new", "go", "my-go", "."]).0, "not over what is there");
}

#[test]
fn only_the_plan_that_was_shown_is_installed() {
    let rig = Rig::new("expect");
    let shown = "delve=1.0-1,git=1.0-1,go=1.0-1,go-tools=1.0-1,golangci-lint=1.0-1,gopls=1.0-1,perl=1.0-1";
    // A dependency more, one fewer, or another version: nothing happens.
    for other in [shown.replace(",perl=1.0-1", ""), format!("{shown},extra=1-1"), shown.replace("perl=1.0-1", "perl=0.9-1"), String::new()] {
        let (ok, v, text) = rig.run(&["add", "go", "--yes", "--json", "--expect", &other]);
        assert!(!ok && v["error"].as_str().unwrap_or("").contains("plan has changed"), "{other}: {text}");
        assert_eq!(rig.read("log"), "");
    }
    let (ok, _, text) = rig.run(&["add", "go", "--yes", "--json", "--expect", shown]);
    assert!(ok, "{text}");
    assert!(rig.read("log").starts_with("--noconfirm -- delve git go go-tools golangci-lint gopls\n"));
}
