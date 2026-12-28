//! Behaves as colibri's `serve` and `import` do, for the tests of the box and
//! the engine host. What it does is set by fake.json in the model's folder.

use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    time::Duration,
};

use serde_json::{Value, json};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let after = |name: &str| args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned().unwrap_or_default();
    if args.first().is_some_and(|a| a == "import") {
        let out = std::path::PathBuf::from(after("--out"));
        std::fs::write(out.join("config.json"), "{}").unwrap();
        std::fs::write(out.join("gguf.json"), json!({"gguf": args[1]}).to_string()).unwrap();
        return;
    }
    let model = std::path::PathBuf::from(after("--model"));
    let mode = std::fs::read_to_string(model.join("fake.json")).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()).map(|v| v["mode"].as_str().unwrap_or("ok").to_string()).unwrap_or_else(|| "ok".into());
    let key = std::env::var("COLI_API_KEY").expect("no key");
    eprintln!("[load] reading the weights");
    match mode.as_str() {
        "crash" => {
            eprintln!("error: out of memory while loading");
            std::process::exit(3);
        }
        "slow" => std::thread::sleep(Duration::from_secs(4)),
        "forever" => std::thread::sleep(Duration::from_secs(600)),
        _ => {}
    }
    let listener = TcpListener::bind(("127.0.0.1", after("--port").parse::<u16>().unwrap())).unwrap();
    for c in listener.incoming().flatten() {
        let (key, mode, model) = (key.clone(), mode.clone(), model.clone());
        std::thread::spawn(move || answer(c, &key, &mode, &model));
    }
}

fn answer(c: TcpStream, key: &str, mode: &str, model: &std::path::Path) {
    let mut reader = BufReader::new(c.try_clone().unwrap());
    let (mut first, mut length, mut authed) = (String::new(), 0, false);
    let _ = reader.read_line(&mut first);
    loop {
        let mut h = String::new();
        if reader.read_line(&mut h).unwrap_or(0) == 0 || h.trim().is_empty() {
            break;
        }
        if let Some(v) = h.to_lowercase().strip_prefix("content-length:") {
            length = v.trim().parse().unwrap_or(0);
        }
        authed |= h.trim() == format!("Authorization: Bearer {key}");
    }
    let mut body = vec![0; length];
    let _ = reader.read_exact(&mut body);
    let body: Value = serde_json::from_slice(&body).unwrap_or_default();
    let mut out = c;
    if !authed {
        let _ = out.write_all(b"HTTP/1.1 401 Unauthorized\r\n\r\n{\"error\":{\"message\":\"no key\"}}\n");
        return;
    }
    if first.starts_with("GET /health") {
        let _ = out.write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{\"status\":\"ok\"}\n");
        return;
    }
    if body.get("presence_penalty").is_some() {
        let _ = out.write_all(b"HTTP/1.1 400 Bad Request\r\n\r\n{\"error\":{\"message\":\"Token penalties are not supported yet.\"}}\n");
        return;
    }
    let _ = out.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n");
    let mut say = |delta: Value, finish: Value| {
        let _ = out.write_all(format!("data: {}\n\n", json!({"choices": [{"delta": delta, "finish_reason": finish}]})).as_bytes());
    };
    let asked = body["messages"].as_array().and_then(|m| m.last()).and_then(|m| m["content"].as_str()).unwrap_or("").to_string();
    match mode {
        "garbage" => {
            let _ = out.write_all(b"\x00\x01<html>nope</html>\n");
        }
        "die" => {
            say(json!({"content": "Half an"}), Value::Null);
            std::process::exit(9);
        }
        _ => {
            let text = if asked.contains("probe") { probe(model, key) } else { format!("thinking={} Hello from the fake.", body["enable_thinking"]) };
            say(json!({"content": text}), Value::Null);
            say(json!({}), json!("stop"));
            let _ = out.write_all(format!("data: {}\n\ndata: [DONE]\n\n", json!({"choices": [], "usage": {"completion_tokens": 12}})).as_bytes());
        }
    }
}

/// What can be seen and done from inside the box.
fn probe(model: &std::path::Path, key: &str) -> String {
    let list = |p: &str| std::fs::read_dir(p).map(|d| d.flatten().count()).unwrap_or(0);
    let real_home = std::fs::read_to_string(model.join("home")).unwrap_or_default();
    let cmdlines: Vec<String> = std::fs::read_dir("/proc").unwrap().flatten().filter_map(|e| std::fs::read_to_string(e.path().join("cmdline")).ok()).collect();
    json!({
        "home_entries": list(real_home.trim()),
        "run_user": list("/run/user"),
        "etc_passwd": std::path::Path::new("/etc/passwd").exists(),
        "bus": std::env::var("DBUS_SESSION_BUS_ADDRESS").is_ok() || std::env::var("WAYLAND_DISPLAY").is_ok(),
        "network": TcpStream::connect_timeout(&"1.1.1.1:443".parse().unwrap(), Duration::from_secs(2)).is_ok(),
        "interfaces": std::fs::read_to_string("/proc/net/dev").unwrap_or_default().lines().skip(2).filter_map(|l| l.split(':').next()).map(str::trim).filter(|n| *n != "lo").count(),
        "model_writable": std::fs::write(model.join("x"), "x").is_ok(),
        "usr_writable": std::fs::write("/usr/forge-probe", "x").is_ok(),
        "key_on_a_command_line": cmdlines.iter().any(|c| c.contains(key)),
        "processes": cmdlines.len(),
    })
    .to_string()
}
