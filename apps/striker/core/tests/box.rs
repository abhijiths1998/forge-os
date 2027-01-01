//! The real box, relay, host and commands, around a stand-in engine.

use std::{
    path::{Path, PathBuf},
    process::Command,
    time::{Duration, Instant},
};

use forge_engine::{
    chat::{Backend, Delta},
    http::Cancel,
    strong::{Setup, State, Strong},
};
use serde_json::{Value, json};

fn striker() -> PathBuf {
    env!("CARGO_BIN_EXE_striker").into()
}

fn fake() -> PathBuf {
    striker().parent().unwrap().join("examples/fake-colibri")
}

struct Dir(PathBuf);

impl Dir {
    fn new(name: &str, mode: &str) -> Self {
        let p = std::env::temp_dir().join(format!("striker-box-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(p.join("model")).unwrap();
        std::fs::write(p.join("model/config.json"), "{}").unwrap();
        std::fs::write(p.join("model/fake.json"), json!({ "mode": mode }).to_string()).unwrap();
        std::fs::write(p.join("model/home"), std::env::var("HOME").unwrap()).unwrap();
        Dir(p.canonicalize().unwrap())
    }

    fn strong(&self) -> Strong {
        Strong::new(Setup {
            colibri: Some(fake()),
            colibri_home: None,
            setup_home: None,
            llama: None,
            state: self.0.join("state"),
            run: self.0.join("run"),
            relay: striker(),
            game: || false,
            memory_free: || 16 << 30,
            card_free: || None,
        })
    }

    fn model(&self) -> PathBuf {
        self.0.join("model")
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

const LONG: Duration = Duration::from_secs(600);

fn start(s: &Strong, model: &Path) -> Result<Backend, String> {
    s.start(Some(model), LONG, &Cancel::default())?;
    s.wait_ready(&Cancel::default(), |_, _| {})
}

fn ask(b: &Backend, text: &str) -> Result<String, String> {
    let mut streamed = String::new();
    let turn = b.chat(&[json!({"role": "user", "content": text})], &[], &Cancel::default(), &mut |d| {
        if let Delta::Text(t) = d {
            streamed.push_str(t);
        }
    })?;
    assert_eq!(turn.text, streamed);
    Ok(turn.text)
}

#[test]
fn the_box_has_no_home_no_network_and_no_bus() {
    let d = Dir::new("probe", "ok");
    let s = d.strong();
    let b = start(&s, &d.model()).unwrap();
    assert_eq!(s.state(), State::Ready);
    let seen: Value = serde_json::from_str(&ask(&b, "probe").unwrap()).unwrap();
    println!("inside the box: {seen}");
    // Home holds only the way down to the few things bound in it.
    assert!(seen["home_entries"].as_u64().unwrap() <= 1, "{seen}");
    for (what, want) in [("run_user", json!(0)), ("etc_passwd", json!(false)), ("bus", json!(false)), ("network", json!(false)), ("interfaces", json!(0)), ("model_writable", json!(false)), ("usr_writable", json!(false)), ("key_on_a_command_line", json!(false))] {
        assert_eq!(seen[what], want, "{what}: {seen}");
    }
    // Nor, from outside, on any command line.
    let Backend::Colibri { key, .. } = &b else { panic!() };
    let outside = std::fs::read_dir("/proc").unwrap().flatten().filter_map(|e| std::fs::read(e.path().join("cmdline")).ok());
    assert!(!outside.into_iter().any(|c| String::from_utf8_lossy(&c).contains(key.as_str())));
    assert!(s.memory() > 0);
    s.stop();
    assert_eq!(s.state(), State::Off);
    assert!(ask(&b, "hi").is_err());
    assert_eq!(std::fs::read_dir(d.0.join("run")).unwrap().count(), 0);
}

#[test]
fn slow_crashing_garbled_and_dying_engines_are_said_plainly() {
    let d = Dir::new("slow", "slow");
    let s = d.strong();
    s.start(Some(&d.model()), LONG, &Cancel::default()).unwrap();
    let mut reports = Vec::new();
    s.wait_ready(&Cancel::default(), |secs, said| reports.push((secs, said.to_string()))).unwrap();
    assert!(reports.len() >= 3 && reports.last().unwrap().1.contains("reading the weights"), "{reports:?}");

    let d = Dir::new("crash", "crash");
    let e = start(&d.strong(), &d.model()).unwrap_err();
    assert!(e.contains("out of memory while loading"), "{e}");

    let d = Dir::new("garbage", "garbage");
    assert!(ask(&start(&d.strong(), &d.model()).unwrap(), "hi").unwrap_err().contains("something else"));

    let d = Dir::new("die", "die");
    let s = d.strong();
    let b = start(&s, &d.model()).unwrap();
    assert!(ask(&b, "hi").is_err());
    let began = Instant::now();
    let why = loop {
        if let Some(why) = s.tick() {
            break why;
        }
        assert!(began.elapsed() < Duration::from_secs(10));
        std::thread::sleep(Duration::from_millis(50));
    };
    assert!(why.contains("stopped by itself"), "{why}");
    assert_eq!(s.state(), State::Off);
}

#[test]
fn stopped_while_loading_when_idle_and_for_a_game() {
    let d = Dir::new("forever", "forever");
    let s = d.strong();
    let cancel = Cancel::default();
    s.start(Some(&d.model()), LONG, &cancel).unwrap();
    let e = s.wait_ready(&cancel, |_, _| cancel.cancel()).unwrap_err();
    assert_eq!((e.as_str(), s.state()), ("stopped", State::Off));

    let d = Dir::new("idle", "ok");
    let s = d.strong();
    s.start(Some(&d.model()), Duration::ZERO, &Cancel::default()).unwrap();
    s.wait_ready(&Cancel::default(), |_, _| {}).unwrap();
    {
        let _busy = s.busy();
        assert_eq!(s.tick(), None);
    }
    assert!(s.tick().unwrap().contains("idle"));

    let mut s = d.strong();
    start(&s, &d.model()).unwrap();
    s.setup.game = || true;
    let _busy = s.busy();
    assert!(s.tick().unwrap().contains("game"));
}

#[test]
fn the_commands_share_one_engine() {
    let d = Dir::new("cli", "ok");
    std::fs::create_dir_all(d.0.join("config/forge")).unwrap();
    // A folder of GGUF, so it is imported (in the box) first.
    std::fs::create_dir_all(d.0.join("weights")).unwrap();
    std::fs::write(d.0.join("weights/tiny.gguf"), "x").unwrap();
    std::fs::write(d.0.join("config/forge/mind.conf"), format!("assistant=medium\nmedium_model={}\nlarge_model={}\n", d.0.join("weights").display(), d.model().display())).unwrap();
    let run = |args: &[&str]| {
        let out = Command::new(striker())
            .args(args)
            .env("HOME", &d.0)
            .env("XDG_CONFIG_HOME", d.0.join("config"))
            .env("XDG_DATA_HOME", d.0.join("data"))
            .env("XDG_RUNTIME_DIR", d.0.join("run"))
            .env("FORGE_COLIBRI", fake())
            .output()
            .unwrap();
        let lines: Vec<Value> = String::from_utf8_lossy(&out.stdout).lines().map(|l| serde_json::from_str(l).unwrap_or_else(|_| panic!("not JSON: {l}"))).collect();
        println!("{args:?} -> {lines:?}");
        (out.status.success(), lines.last().cloned().unwrap_or_default())
    };
    let (ok, v) = run(&["engine", "status"]);
    assert!(ok && v["state"] == "off" && v["installed"] == json!(["medium", "large"]), "{v}");
    assert!(!d.0.join("run/striker/engine.ctl").exists(), "status started something");
    let (ok, v) = run(&["engine", "start", "medium"]);
    assert!(ok && v["state"] == "ready", "{v}");
    std::thread::sleep(Duration::from_millis(300));
    let (_, v) = run(&["engine", "status"]);
    assert!(v["state"] == "ready" && v["model"] == "medium" && v["engine_memory_bytes"].as_u64() > Some(0) && v["idle_left_seconds"].as_u64() > Some(500), "{v}");
    let (ok, v) = run(&["engine", "speed", "medium"]);
    assert!(ok && v["state"] == "done" && v["tokens"] == 12 && v["load_seconds"] == 0.0, "{v}");
    // The other one takes its place.
    let (ok, v) = run(&["engine", "speed", "large"]);
    assert!(ok && v["model"] == "large", "{v}");
    assert_eq!(run(&["engine", "status"]).1["model"], "large");
    let (ok, v) = run(&["engine", "stop"]);
    assert!(ok && v["state"] == "off");
    assert_eq!(run(&["engine", "status"]).1["state"], "off");
}

/// The window's line, end to end: the panel's hand-over arrives, and with no
/// model a question gets its one line.
#[test]
fn the_chat_line_takes_the_panels_conversation() {
    use std::io::{BufRead, BufReader, Write};
    let d = Dir::new("chat", "ok");
    std::fs::create_dir_all(d.0.join("config/forge")).unwrap();
    std::fs::create_dir_all(d.0.join("run/striker")).unwrap();
    std::fs::write(d.0.join("config/forge/mind.conf"), "assistant=none\n").unwrap();
    std::fs::write(d.0.join("run/striker/handoff.json"), r#"[{"role":"user","text":"make it quieter"},{"role":"assistant","text":"Volume: 40% → 30%"}]"#).unwrap();
    let mut child = Command::new(striker())
        .arg("chat")
        .env("HOME", &d.0)
        .env("XDG_CONFIG_HOME", d.0.join("config"))
        .env("XDG_DATA_HOME", d.0.join("data"))
        .env("XDG_RUNTIME_DIR", d.0.join("run"))
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    let mut out = BufReader::new(child.stdout.take().unwrap()).lines().map(|l| serde_json::from_str::<Value>(&l.unwrap()).unwrap());
    let handed = out.find(|v| v["type"] == "chat" && v["title"] == "make it quieter").expect("no hand-over");
    assert_eq!(handed["items"].as_array().unwrap().len(), 2);
    assert!(!d.0.join("run/striker/handoff.json").exists());
    let mut input = child.stdin.take().unwrap();
    writeln!(input, r#"{{"type":"send","text":"why is the sky blue"}}"#).unwrap();
    let said = out.find(|v| v["entry"]["note"] == "setup").expect("no line about setting up");
    assert!(said["entry"]["text"].as_str().unwrap().contains("Mettle"));
    out.find(|v| v["type"] == "done").expect("never done");
    drop(input);
    assert!(child.wait().unwrap().success());
}
