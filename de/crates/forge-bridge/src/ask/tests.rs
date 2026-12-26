//! Questions from end to end, with a stand-in for Ollama. One test at a time:
//! they share the one question that may be running.

use std::{sync::Mutex, time::Duration};

use super::{testing::*, *};

static ONE: Mutex<()> = Mutex::new(());
static SEQ: AtomicU64 = AtomicU64::new(1000);

fn tags(models: &[&str]) -> Answer {
    let m: Vec<Value> = models.iter().map(|m| json!({"name": m, "size": 2_600_000_000u64})).collect();
    (200, vec![json!({"models": m}).to_string()], Duration::ZERO)
}

fn says(words: &[&str], pause: u64) -> Answer {
    let mut lines: Vec<String> = words.iter().map(|w| json!({"message": {"content": w}, "done": false}).to_string()).collect();
    lines.push(json!({"message": {"content": ""}, "done": true}).to_string());
    (200, lines, Duration::from_millis(pause))
}

fn server(chat: fn() -> Answer) -> Fake {
    fake(move |path| match path {
        "/api/tags" => tags(&["qwen3:4b"]),
        "/api/ps" => tags(&[]),
        "/api/chat" => chat(),
        _ => (404, vec![r#"{"error":"not here"}"#.into()], Duration::ZERO),
    })
}

fn env(home: &Home, host: &str) -> Env {
    Env {
        home: home.path().to_path_buf(),
        hosts: vec![host.to_string()],
        model: "qwen3:4b".into(),
        forge_mind: "/nonexistent/forge-mind".into(),
        game: || false,
        card_free: || None,
    }
}

fn question(text: &str) -> Question {
    Question { seq: SEQ.fetch_add(1, Ordering::SeqCst), text: text.into(), history: Vec::new(), previous: Vec::new(), model: String::new(), skip: Vec::new(), processor: false }
}

fn run(env: &Env, q: &Question) -> Vec<Step> {
    let mut out = Vec::new();
    ask(env, q, &mut |e| out.push(e));
    out
}

fn answer_of(events: &[Step]) -> String {
    events.iter().filter_map(|e| if let Step::Chunk(c) = e { Some(c.as_str()) } else { None }).collect()
}

#[test]
fn a_general_question_streams_and_reads_no_files() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("general");
    home.write("sky.txt", "the sky is green, says this file\n");
    let fake = server(|| says(&["<think>hm", "</think>", "\n\nBecause ", "of scattering."], 1));
    let events = run(&env(&home, &fake.host), &question("why is the sky blue"));
    assert_eq!(answer_of(&events), "Because of scattering.");
    assert_eq!(events.first(), Some(&Step::Loading));
    assert_eq!(events.last(), Some(&Step::Done { from_files: false }));
    let seen = fake.seen.lock().unwrap();
    let chat = seen.iter().find(|s| s.starts_with("POST /api/chat")).unwrap();
    assert!(!chat.contains("green"), "no file was read");
    assert!(chat.contains(r#""think":false"#) && chat.contains(r#""keep_alive":"2m""#) && !chat.contains("tools") && !chat.contains("num_gpu"));
}

#[test]
fn a_question_about_files_sends_passages_and_names_its_sources() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("files");
    home.write("Documents/lease.md", "# Flat\n\nThe deposit is 1200 euros.\nNotice: two months.\n");
    home.write("Documents/.env", "deposit=secret-value\n");
    home.write("passwords.txt", "deposit account password hunter2\n");
    for i in 0..12 {
        home.write(&format!("notes/n{i}.txt"), "a deposit was mentioned\n");
    }
    let fake = server(|| says(&["1200 euros."], 1));
    let events = run(&env(&home, &fake.host), &question("what is my deposit for the flat?"));
    assert_eq!(events[0], Step::Searching);
    let Step::Sources(sources) = &events[1] else { panic!("{events:?}") };
    assert_eq!(sources[0], ("Documents/lease.md".into(), 1, "# Flat".into()), "{sources:?}");
    assert!(sources.len() <= PASSAGES);
    assert_eq!(events.last(), Some(&Step::Done { from_files: true }));
    let seen = fake.seen.lock().unwrap();
    let chat = seen.iter().find(|s| s.starts_with("POST /api/chat")).unwrap();
    assert!(chat.contains("1200 euros") && !chat.contains("secret-value") && !chat.contains("hunter2"));
    assert!(chat.matches("<<<PASSAGE ").count() <= PASSAGES);
}

#[test]
fn nothing_found_asks_the_model_nothing() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("nothing");
    home.write("a.txt", "unrelated\n");
    let fake = server(|| says(&["made up"], 1));
    let events = run(&env(&home, &fake.host), &question("what did i write about zebras"));
    assert_eq!(events, [Step::Searching, Step::NothingFound]);
    assert!(!fake.seen.lock().unwrap().iter().any(|s| s.contains("/api/chat")));
}

#[test]
fn what_is_missing_is_said() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("missing");
    // Not this computer: nothing is sent anywhere.
    let events = run(&env(&home, "192.168.1.20:11434"), &question("hello there"));
    assert_eq!(events, [Step::NotLocal("192.168.1.20:11434".into())]);
    let mut two = env(&home, "127.0.0.1:1");
    two.hosts.push("example.com".into());
    assert_eq!(run(&two, &question("hello there")), [Step::NotLocal("example.com".into())]);
    // Nothing listening.
    assert!(matches!(run(&env(&home, "127.0.0.1:1"), &question("hello there"))[..], [Step::NoOllama { .. }]));
    // The model is not there; asking downloads nothing.
    let none = fake(|_| tags(&["other:1b"]));
    let events = run(&env(&home, &none.host), &question("hello there"));
    assert_eq!(events, [Step::NoModel { model: "qwen3:4b".into(), size: "about 2.5 GB".into() }]);
    assert_eq!(none.seen.lock().unwrap().len(), 1);
}

#[test]
fn a_game_or_a_full_card_offers_the_processor() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("busy");
    let fake = server(|| says(&["ok"], 1));
    let mut e = env(&home, &fake.host);
    e.game = || true;
    assert_eq!(run(&e, &question("why is water wet")), [Step::Busy("game")]);
    e.game = || false;
    e.card_free = || Some(1 << 30);
    assert_eq!(run(&e, &question("why is water wet")), [Step::Busy("memory")]);
    let mut q = question("why is water wet");
    q.processor = true;
    assert_eq!(run(&e, &q).last(), Some(&Step::Done { from_files: false }));
    assert!(fake.seen.lock().unwrap().iter().any(|s| s.contains(r#""num_gpu":0"#)));
    e.card_free = || Some(6 << 30);
    assert_eq!(run(&e, &question("why is water wet")).last(), Some(&Step::Done { from_files: false }));
}

#[test]
fn model_errors_are_reported() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("errors");
    for chat in [
        (|| (500, vec![r#"{"error":"out of memory"}"#.into()], Duration::ZERO)) as fn() -> Answer,
        || (200, vec![r#"{"message":{"content":"par"}}"#.into(), r#"{"error":"out of memory"}"#.into()], Duration::ZERO),
    ] {
        let fake = server(chat);
        let events = run(&env(&home, &fake.host), &question("why is water wet"));
        assert_eq!(events.last(), Some(&Step::Failed("out of memory".into())), "{events:?}");
    }
    let fake = server(|| (200, vec!["not json".into()], Duration::ZERO));
    assert!(matches!(run(&env(&home, &fake.host), &question("why is water wet")).last(), Some(Step::Failed(_))));
    let fake = server(|| says(&[], 0));
    assert!(matches!(run(&env(&home, &fake.host), &question("why is water wet")).last(), Some(Step::Failed(_))));
}

#[test]
fn stopping_cuts_the_connection() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("stop");
    let fake = server(|| says(&["a "; 200], 20));
    let e = env(&home, &fake.host);
    let q = question("tell me a long story");
    let seq = q.seq;
    let started = Instant::now();
    let mut events = Vec::new();
    ask(&e, &q, &mut |ev| {
        if matches!(ev, Step::Chunk(_)) && !events.iter().any(|x| matches!(x, Step::Chunk(_))) {
            ASK.cancel(seq + 1);
        }
        events.push(ev);
    });
    SEQ.fetch_add(1, Ordering::SeqCst);
    assert_eq!(events.last(), Some(&Step::Stopped));
    assert!(started.elapsed() < Duration::from_secs(2));
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(*fake.cut.lock().unwrap(), 1, "the server saw us go");
}

#[test]
fn a_download_reports_its_progress() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("pull");
    let fake = fake(|_| {
        let lines = vec![
            json!({"status": "pulling manifest"}),
            json!({"status": "pulling a", "digest": "a", "total": 100, "completed": 50}),
            json!({"status": "success"}),
        ];
        (200, lines.iter().map(Value::to_string).collect(), Duration::from_millis(1))
    });
    let mut events = Vec::new();
    pull(&env(&home, &fake.host), SEQ.fetch_add(1, Ordering::SeqCst), "", &mut |e| events.push(e));
    assert_eq!(events, [Step::Pulling { done: 50, total: 100 }, Step::Pulled]);
    assert!(fake.seen.lock().unwrap()[0].contains(r#""model":"qwen3:4b""#));
}

#[test]
fn forge_mind_picks_files_by_name() {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let home = Home::new("mind");
    home.write("Documents/recipes/dal.md", "Lentils, cumin, garlic.\n");
    home.write("Documents/recipes/.env", "x\n");
    let script = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../profile/airootfs/usr/local/bin/forge-mind");
    let data = home.path().join(".data");
    // Its own index, of the made-up home only.
    let wrapper = home.path().join(".bin/mind");
    home.write(".bin/mind", &format!("#!/bin/sh\nXDG_DATA_HOME='{}' XDG_CONFIG_HOME='{}' exec python3 -B '{script}' \"$@\"\n", data.display(), data.display()));
    std::fs::set_permissions(&wrapper, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    assert!(Command::new(&wrapper).arg("index").env("HOME", home.path()).status().unwrap().success());
    let fake = server(|| says(&["Dal."], 1));
    let mut e = env(&home, &fake.host);
    e.forge_mind = wrapper.to_string_lossy().into_owned();
    // No line holds "recipes": the folder's name does.
    let events = run(&e, &question("summarise my recipes"));
    assert!(matches!(&events[1], Step::Sources(s) if s.len() == 1 && s[0].0 == Path::new("Documents/recipes/dal.md")), "{events:?}");
    assert!(fake.seen.lock().unwrap().iter().any(|s| s.contains("cumin")));
}
