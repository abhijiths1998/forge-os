//! The real box, relay, host and commands, around a stand-in llama-server.

use std::{
    path::{Path, PathBuf},
    process::Command,
    time::Duration,
};

use forge_engine::{
    chat::{Backend, Delta},
    http::Cancel,
    llama::Kind,
    settings::{Llama, Place},
    strong::{Setup, State, Strong},
};
use serde_json::{Value, json};

fn striker() -> PathBuf {
    env!("CARGO_BIN_EXE_striker").into()
}

fn fake() -> PathBuf {
    striker().parent().unwrap().join("examples/fake-llama")
}

struct Dir(PathBuf);

impl Dir {
    fn new(name: &str, mode: &str) -> Self {
        let p = std::env::temp_dir().join(format!("striker-llama-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(p.join("model")).unwrap();
        let text = format!("GGUF{}", json!({"mode": mode, "home": std::env::var("HOME").unwrap()}));
        std::fs::write(p.join("model/base.gguf"), text).unwrap();
        std::fs::write(p.join("model/adapter.gguf"), "GGUFa").unwrap();
        std::fs::write(p.join("model/secret.txt"), "not for the engine").unwrap();
        Dir(p.canonicalize().unwrap())
    }

    fn strong(&self) -> Strong {
        Strong::new(Setup {
            colibri: None,
            colibri_home: None,
            setup_home: None,
            llama: Some(fake()),
            state: self.0.join("state"),
            run: self.0.join("run"),
            relay: striker(),
            game: || false,
            memory_free: || 16 << 30,
            card_free: || Some(5 << 30),
        })
    }

    fn model(&self) -> Llama {
        Llama { id: "ajax-9b".into(), name: "Ajax 9B".into(), file: Some(self.0.join("model/base.gguf")), adapter: Some(self.0.join("model/adapter.gguf")), ..Llama::default() }
    }

    fn log(&self) -> String {
        std::fs::read_to_string(self.0.join("state.log")).unwrap_or_default()
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

const LONG: Duration = Duration::from_secs(600);

fn start(s: &Strong, model: &Llama) -> Result<Backend, String> {
    s.start_llama(model, LONG)?;
    s.wait_ready(&Cancel::default(), |_, _| {})
}

fn ask(b: &Backend, text: &str) -> Result<String, String> {
    let turn = b.chat(&[json!({"role": "user", "content": text})], &[], &Cancel::default(), &mut |_| {})?;
    Ok(turn.text)
}

fn probed(b: &Backend) -> Value {
    serde_json::from_str(&ask(b, "probe").unwrap()).unwrap()
}

#[test]
fn the_box_sees_the_named_files_and_nothing_else() {
    let d = Dir::new("probe", "ok");
    let s = d.strong();
    let b = start(&s, &d.model()).unwrap();
    assert_eq!(s.state(), State::Ready);
    let seen = probed(&b);
    println!("inside the box: {seen}");
    assert_eq!(seen["model_folder"], json!(["adapter.gguf", "base.gguf"]), "{seen}");
    assert!(seen["home_entries"].as_u64().unwrap() <= 1, "{seen}");
    for (what, want) in [("run_user", json!(0)), ("etc_passwd", json!(false)), ("bus", json!(false)), ("network", json!(false)), ("interfaces", json!(0)), ("model_writable", json!(false)), ("usr_writable", json!(false)), ("cache_writable", json!(true)), ("key_on_a_command_line", json!(false))] {
        assert_eq!(seen[what], want, "{what}: {seen}");
    }
    assert_eq!(seen["cache"], json!(d.0.join("state/cache")));
    // Nor, from outside, on any command line, nor in the log.
    let Backend::Llama { key, .. } = &b else { panic!() };
    let outside = std::fs::read_dir("/proc").unwrap().flatten().filter_map(|e| std::fs::read(e.path().join("cmdline")).ok());
    assert!(!outside.into_iter().any(|c| String::from_utf8_lossy(&c).contains(key.as_str())));
    assert!(d.log().contains("offloaded 20/33") && !d.log().contains(key.as_str()), "{}", d.log());
    let args: Vec<&str> = seen["args"].as_array().unwrap().iter().filter_map(Value::as_str).collect();
    let line = args.join(" ");
    assert!(line.contains("--lora") && line.contains("--fit on --fit-target 1024") && line.contains("--alias forge") && !line.contains("-ngl"), "{line}");
    let r = s.report().unwrap();
    assert_eq!((r.runs_on, r.card_bytes, r.ram_bytes, r.fell_back, r.context), (Some("shared"), Some(3000 << 20), Some(2000 << 20), None, 16384));
    s.stop();
    assert_eq!(s.state(), State::Off);
    assert!(ask(&b, "hi").is_err());
    assert_eq!(std::fs::read_dir(d.0.join("run")).unwrap().count(), 0);
}

#[test]
fn it_chats_with_tools_and_thinks_only_when_asked() {
    let d = Dir::new("chat", "ok");
    let s = d.strong();
    let mut b = start(&s, &d.model()).unwrap();
    assert_eq!(ask(&b, "hi").unwrap(), "thinking=false cache=true Hello from the fake.");
    let tools = [json!({"type": "function", "function": {"name": "calendar", "parameters": {"type": "object"}}})];
    let turn = b.chat(&[json!({"role": "user", "content": "my calendar?"})], &tools, &Cancel::default(), &mut |_| {}).unwrap();
    assert_eq!((turn.calls.len(), turn.calls[0].name.as_str(), turn.calls[0].arguments.as_str(), turn.tokens_per_second), (1, "calendar", r#"{"days":7}"#, Some(9.54)));
    b.set_think(true);
    let mut thought = String::new();
    let turn = b.chat(&[json!({"role": "user", "content": "hi"})], &[], &Cancel::default(), &mut |d| {
        if let Delta::Thinking(t) = d {
            thought.push_str(t);
        }
    })
    .unwrap();
    assert!(turn.text.starts_with("thinking=true") && thought == "Let me think.", "{} {thought}", turn.text);
}

#[test]
fn stopped_while_loading_when_idle_and_after_dying() {
    let d = Dir::new("slow", "slow");
    let s = d.strong();
    s.start_llama(&d.model(), LONG).unwrap();
    let mut reports = Vec::new();
    s.wait_ready(&Cancel::default(), |secs, said| reports.push((secs, said.to_string()))).unwrap();
    assert!(reports.len() >= 2 && reports.iter().any(|(_, said)| said.contains("loading model")), "{reports:?}");

    let d = Dir::new("forever", "forever");
    let s = d.strong();
    let cancel = Cancel::default();
    s.start_llama(&d.model(), LONG).unwrap();
    assert!(matches!(s.state(), State::Loading(_)));
    let e = s.wait_ready(&cancel, |_, _| cancel.cancel()).unwrap_err();
    assert_eq!((e.as_str(), s.state(), s.failure()), ("stopped", State::Off, None));

    let d = Dir::new("idle", "ok");
    let s = d.strong();
    s.start_llama(&d.model(), Duration::ZERO).unwrap();
    s.wait_ready(&Cancel::default(), |_, _| {}).unwrap();
    {
        let _busy = s.busy();
        assert_eq!(s.tick(), None);
    }
    assert!(s.tick().unwrap().contains("idle"));

    let d = Dir::new("die", "die");
    let s = d.strong();
    let b = start(&s, &d.model()).unwrap();
    assert!(ask(&b, "hi").is_err());
    let why = (0..200).find_map(|_| {
        std::thread::sleep(Duration::from_millis(50));
        s.tick()
    });
    assert!(why.unwrap().contains("stopped by itself"));
    assert_eq!(s.state(), State::Off);
}

#[test]
fn each_failure_has_its_kind_and_a_sentence() {
    for (mode, kind) in [
        ("ram", Kind::Ram),
        ("killed", Kind::Ram),
        ("adapter", Kind::Adapter),
        ("bad-file", Kind::BadFile),
        ("old", Kind::EngineTooOld),
        ("no-card", Kind::NoCard),
        ("odd", Kind::Unknown),
        ("card-oom-always", Kind::CardMemory),
    ] {
        let d = Dir::new(mode, mode);
        let s = d.strong();
        let e = start(&s, &d.model()).unwrap_err();
        assert_eq!(s.failure(), Some((kind, e.clone())), "{mode}: {e}");
        assert!(e.starts_with(kind.sentence()), "{mode}: {e}");
        assert_eq!(s.state(), State::Off);
        // Only lack of card memory is tried again: twice, no more.
        let tries = d.log().matches("load_model: loading model").count();
        assert_eq!(tries, match mode { "card-oom-always" => 3, "no-card" => 2, _ => 1 }, "{mode}: {}", d.log());
    }
    // What is seen before anything starts.
    let d = Dir::new("refused", "ok");
    let mut s = d.strong();
    let mut m = d.model();
    m.file = Some("model/base.gguf".into());
    assert!(s.start_llama(&m, LONG).unwrap_err().contains("isn't a GGUF file"));
    assert_eq!(s.failure().unwrap().0, Kind::BadFile);
    m = d.model();
    m.adapter = Some(d.0.join("model/gone.gguf"));
    assert!(s.start_llama(&m, LONG).is_err());
    assert_eq!(s.failure().unwrap().0, Kind::Adapter);
    s.setup.memory_free = || 100;
    assert!(s.start_llama(&d.model(), LONG).is_err());
    assert_eq!(s.failure().unwrap().0, Kind::Ram);
    s.setup.llama = None;
    assert!(s.start_llama(&d.model(), LONG).is_err());
    assert_eq!(s.failure().unwrap().0, Kind::NoEngine);
    assert_eq!(s.state(), State::Off);
    assert!(!d.0.join("state.log").exists(), "something was started");
}

#[test]
fn short_of_card_memory_it_leaves_more_free_then_does_without() {
    for (mode, fell_back, runs_on, says) in [("card-oom-once", "less-on-card", "shared", "--fit-target 2560"), ("card-oom", "processor", "processor", "--device none -ngl 0"), ("card-failed", "processor", "processor", "--device none -ngl 0")] {
        let d = Dir::new(mode, mode);
        let s = d.strong();
        let b = start(&s, &d.model()).unwrap();
        let seen = probed(&b);
        let line: Vec<&str> = seen["args"].as_array().unwrap().iter().filter_map(Value::as_str).collect();
        assert!(line.join(" ").contains(says), "{line:?}");
        let r = s.report().unwrap();
        assert_eq!((r.fell_back, r.runs_on), (Some(fell_back), Some(runs_on)), "{mode}");
        assert_eq!(s.failure(), None);
    }
    // Asked for the processor, there is nothing to try again.
    let d = Dir::new("processor", "card-oom");
    let s = d.strong();
    start(&s, &Llama { place: Place::Processor, ..d.model() }).unwrap();
    let r = s.report().unwrap();
    assert_eq!((r.fell_back, r.runs_on, r.card_bytes), (None, Some("processor"), Some(0)));
}

#[test]
fn the_commands_run_the_llama_model() {
    let d = Dir::new("cli", "ok");
    std::fs::create_dir_all(d.0.join("config/forge")).unwrap();
    let conf = d.0.join("config/forge/mind.conf");
    let write = |adapter: &str| {
        let text = format!("assistant=model\nmodel_id=ajax-9b\nmodel_name=Ajax 9B\nmodel_file={}\nmodel_adapter={adapter}\n", d.0.join("model/base.gguf").display());
        std::fs::write(&conf, text).unwrap();
    };
    write(&d.0.join("model/adapter.gguf").display().to_string());
    let run = |args: &[&str]| {
        let out = Command::new(striker())
            .args(args)
            .env("HOME", &d.0)
            .env("XDG_CONFIG_HOME", d.0.join("config"))
            .env("XDG_DATA_HOME", d.0.join("data"))
            .env("XDG_RUNTIME_DIR", d.0.join("run"))
            .env("FORGE_LLAMA", fake())
            .output()
            .unwrap();
        let lines: Vec<Value> = String::from_utf8_lossy(&out.stdout).lines().map(|l| serde_json::from_str(l).unwrap_or_else(|_| panic!("not JSON: {l}"))).collect();
        println!("{args:?} -> {lines:?}");
        (out.status.success(), lines.last().cloned().unwrap_or_default())
    };
    let (ok, v) = run(&["engine", "status"]);
    assert!(ok && v["state"] == "off" && v["installed"] == json!(["model"]) && v["model_id"] == "ajax-9b" && v["card_bytes"].is_null() && v["kind"].is_null(), "{v}");
    assert!(!d.0.join("run/striker/engine.ctl").exists(), "status started something");
    let (ok, v) = run(&["engine", "start", "model"]);
    assert!(ok && v["state"] == "ready", "{v}");
    let (ok, v) = run(&["engine", "speed", "model"]);
    assert!(ok && v["state"] == "done" && v["tokens"] == 12, "{v}");
    std::thread::sleep(Duration::from_millis(300));
    let (_, v) = run(&["engine", "status"]);
    for (key, want) in [("state", json!("ready")), ("model", json!("model")), ("model_name", json!("Ajax 9B")), ("place", json!("shared")), ("card_bytes", json!(3000u64 << 20)), ("ram_bytes", json!(2000u64 << 20)), ("context", json!(16384)), ("tokens_per_second", json!(9.5))] {
        assert_eq!(v[key], want, "{key}: {v}");
    }
    let (ok, v) = run(&["engine", "stop"]);
    assert!(ok && v["state"] == "off");
    write("");
    let (ok, v) = run(&["engine", "start", "model"]);
    assert!(!ok && v["error"].as_str().unwrap().contains("adapter"), "{v}");
    let (_, v) = run(&["engine", "status"]);
    assert!(v["state"] == "off" && v["kind"] == "adapter" && v["why"].as_str().unwrap().contains("adapter"), "{v}");
    run(&["engine", "stop"]);
    assert!(Path::new(&conf).exists());
}
