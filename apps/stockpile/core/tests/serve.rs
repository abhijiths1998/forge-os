//! The protocol the window speaks, through the real program.
mod common;

use std::io::{BufRead, BufReader, Write};
use std::process::{ChildStdin, ChildStdout, Command, Stdio};

use common::{Sandbox, sandbox};
use serde_json::{Value, json};

struct Core {
    to: ChildStdin,
    from: BufReader<ChildStdout>,
    id: u64,
    child: std::process::Child,
}

impl Core {
    fn start(s: &Sandbox) -> Core {
        let mut child = Command::new(env!("CARGO_BIN_EXE_stockpile-core"))
            .env_clear()
            .env("PATH", std::env::var_os("PATH").unwrap())
            .envs(s.env.git_env.iter().map(|(k, v)| (k, v)))
            .env("XDG_DATA_HOME", &s.env.data_home)
            .env("XDG_STATE_HOME", &s.env.state_home)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        Core { to: child.stdin.take().unwrap(), from: BufReader::new(child.stdout.take().unwrap()), id: 0, child }
    }

    fn ask(&mut self, mut v: Value) -> Result<Value, String> {
        self.id += 1;
        v["id"] = json!(self.id);
        writeln!(self.to, "{v}").unwrap();
        loop {
            let mut line = String::new();
            assert!(self.from.read_line(&mut line).unwrap() > 0, "the core went away");
            let r: Value = serde_json::from_str(&line).unwrap();
            if r["id"] != json!(self.id) || r.get("progress").is_some() {
                continue;
            }
            return match r.get("err") {
                Some(e) => Err(e.as_str().unwrap_or("").to_owned()),
                None => Ok(r["ok"].clone()),
            };
        }
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[test]
fn scan_remove_undo_delete_back_up_and_restore() {
    let s = sandbox();
    s.repo("src/app");
    s.write("src/web/package.json", "{}");
    s.write("src/web/node_modules/m/i.js", "x");
    s.write("src/docs/a.txt", "words");
    std::fs::create_dir_all(s.path("drive")).unwrap();
    let mut core = Core::start(&s);
    let src = s.path("src").to_string_lossy().into_owned();
    let drive = s.path("drive").to_string_lossy().into_owned();

    let places = core.ask(json!({"cmd": "places", "sources": [src], "dest": drive, "name": "pc"})).unwrap();
    assert!(places["free"].as_u64().unwrap() > 0);
    let scan = core.ask(json!({"cmd": "scan", "sources": [src], "dest": drive, "days": 0})).unwrap();
    assert_eq!(scan["repos"].as_array().unwrap().len(), 1);
    let junk = scan["junk"][0]["path"].as_str().unwrap().to_owned();
    assert_eq!(scan["junk"][0]["suggested"], json!(true));
    let tree = core.ask(json!({"cmd": "children", "path": src})).unwrap();
    assert_eq!(tree.as_array().unwrap().len(), 3);

    // Only what the scan called junk can be removed.
    let r = core.ask(json!({"cmd": "junk_remove", "paths": [junk, s.path("src/docs")]})).unwrap();
    assert_eq!(r["removed"].as_array().unwrap().len(), 1);
    assert_eq!(r["failed"].as_array().unwrap().len(), 1);
    assert!(!s.path("src/web/node_modules").exists() && s.path("src/docs").exists());
    core.ask(json!({"cmd": "undo", "undo": r["undo"]})).unwrap();
    assert!(s.path("src/web/node_modules/m/i.js").exists());

    let report = core
        .ask(json!({"cmd": "backup", "sources": [src], "dest": drive, "name": "pc", "excludes": [junk]}))
        .unwrap();
    assert!(report["version"].is_string(), "{report}");
    let sets = core.ask(json!({"cmd": "sets", "dest": drive})).unwrap();
    let set = sets[0]["path"].clone();
    let version = sets[0]["versions"][0]["id"].clone();
    let top = core.ask(json!({"cmd": "browse", "set": set, "version": version})).unwrap();
    assert_eq!(top.as_array().unwrap().len(), 1);
    assert!(core.ask(json!({"cmd": "check", "set": set})).unwrap()["ok"].as_bool().unwrap());
    let out = s.path("out").to_string_lossy().into_owned();
    let r = core.ask(json!({"cmd": "restore", "set": set, "version": version, "target": out})).unwrap();
    assert_eq!(r["failed"], json!([]));
    assert!(s.path("out/src/docs/a.txt").exists() && !s.path("out/src/web/node_modules").exists());

    let repo = scan["repos"][0]["path"].clone();
    // The window reads these fields off the reply itself.
    let p = core.ask(json!({"cmd": "push_preview", "repo": repo})).unwrap();
    assert!(p["shared"].is_array() && p["unshared"].is_array() && p["tags"].is_array() && p["url"].is_string(), "{p}");
    let r = core.ask(json!({"cmd": "push", "repo": repo, "branches": [], "tags": []})).unwrap();
    assert!(r["pushed"]["done"].as_array().unwrap().is_empty(), "{r}");
    let c = core.ask(json!({"cmd": "delete_check", "repo": repo})).unwrap();
    assert_eq!(c["blockers"], json!([]), "{c}");
    assert!(core.ask(json!({"cmd": "delete", "repo": repo, "token": "wrong"})).is_err());
    let d = core.ask(json!({"cmd": "delete", "repo": repo, "token": c["token"]})).unwrap();
    assert!(!s.path("src/app").exists());
    core.ask(json!({"cmd": "undo", "undo": d["undo"]})).unwrap();
    assert!(s.path("src/app/a.txt").exists());
}

#[test]
fn damaged_app_settings_are_kept_aside_and_never_written_over() {
    let s = sandbox();
    let state = s.env.state_dir();
    std::fs::create_dir_all(&state).unwrap();
    std::fs::write(state.join("settings.json"), "{\"dest\": \"/drive\"").unwrap();
    let mut core = Core::start(&s);
    let h = core.ask(json!({"cmd": "hello"})).unwrap();
    assert!(h["settings"].is_null());
    core.ask(json!({"cmd": "save_settings", "settings": {"dest": ""}})).unwrap();
    let kept = std::fs::read_to_string(state.join("settings.damaged-1")).expect("kept aside");
    assert!(kept.contains("/drive"));
}
