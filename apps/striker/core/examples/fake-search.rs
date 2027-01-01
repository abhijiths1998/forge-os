//! A stand-in for the SearXNG that Striker starts (tests/search.rs): it takes
//! the socket file from SEARXNG_BIND_ADDRESS as the real one does. How it
//! behaves is in the file `mode` beside it.

use std::{
    io::{BufRead, BufReader, Write},
    os::unix::net::UnixListener,
    time::Duration,
};

use serde_json::{Value, json};

fn result(i: usize, title: &str, text: &str) -> Value {
    json!({"title": title, "url": format!("https://news.example.org/{i}"), "content": text, "engines": ["google cse", "wikipedia"]})
}

/// What the program can see from where it runs.
fn probe() -> Vec<Value> {
    let home = std::env::var("REAL_HOME").unwrap_or_default();
    let here = std::env::current_exe().unwrap();
    let entries = |p: &str| std::fs::read_dir(p).map(|d| d.count()).unwrap_or(0);
    let mut names: Vec<String> = std::env::vars().map(|v| v.0).collect();
    names.sort();
    // The real home, as the test wrote it down beside the program.
    let real = std::fs::read_to_string(here.with_file_name("home")).unwrap_or(home);
    let writable = |p: &str| std::fs::write(format!("{p}/striker-probe"), "x").is_ok();
    let limits = std::fs::read_to_string("/proc/self/limits").unwrap_or_default();
    let limit = |name: &str| limits.lines().find_map(|l| l.strip_prefix(name)?.split_whitespace().next().map(String::from)).unwrap_or_default();
    let secret = std::env::var("SEARXNG_SECRET").unwrap_or_default();
    let on_a_line = std::fs::read_dir("/proc").into_iter().flatten().flatten().any(|e| std::fs::read(e.path().join("cmdline")).is_ok_and(|c| String::from_utf8_lossy(&c).contains(&secret)));
    let facts = [
        ("env", names.join(",")),
        ("home_entries", entries(&real).to_string()),
        ("run_user", entries("/run/user").to_string()),
        ("usr_writable", writable("/usr").to_string()),
        ("own_writable", writable(here.parent().unwrap().to_str().unwrap()).to_string()),
        ("passwd", std::path::Path::new("/etc/passwd").exists().to_string()),
        ("limits", format!("{} {}", limit("Max data size"), limit("Max processes"))),
        ("secret_on_a_command_line", on_a_line.to_string()),
    ];
    facts.iter().enumerate().map(|(i, (k, v))| result(i, k, v)).collect()
}

fn main() {
    let here = std::env::current_exe().unwrap();
    let mode = std::fs::read_to_string(here.with_file_name("mode")).unwrap_or_else(|_| "ok".into());
    let mode = mode.trim();
    match mode {
        "crash" => {
            eprintln!("Traceback (most recent call last):\nModuleNotFoundError: No module named 'flask'");
            std::process::exit(1);
        }
        "never" => std::thread::sleep(Duration::from_secs(600)),
        "slow" => std::thread::sleep(Duration::from_millis(1500)),
        _ => {}
    }
    let address = std::env::var("SEARXNG_BIND_ADDRESS").expect("no address");
    let secret = std::env::var("SEARXNG_SECRET").expect("no secret");
    let listener = UnixListener::bind(address.strip_prefix("unix://").expect("not a socket file")).unwrap();
    for connection in listener.incoming().flatten() {
        let mut reader = BufReader::new(connection.try_clone().unwrap());
        let (mut first, mut line) = (String::new(), String::new());
        reader.read_line(&mut first).unwrap();
        while reader.read_line(&mut line).unwrap_or(0) > 0 && line != "\r\n" {
            line.clear();
        }
        // As the real one does, on its error output.
        eprintln!("{first}");
        let path = first.split_whitespace().nth(1).unwrap_or("");
        let body = if path == "/healthz" {
            "OK".to_string()
        } else if mode == "dies" {
            std::process::exit(1);
        } else if mode == "refused" {
            json!({"results": [], "unresponsive_engines": [["brave", "too many requests"], ["duckduckgo", "CAPTCHA"]]}).to_string()
        } else {
            let results = match mode {
                "probe" => probe(),
                // Which start this is: a new secret each time.
                _ => vec![result(1, &format!("start {}", &secret[..12]), path)],
            };
            json!({"results": results, "unresponsive_engines": []}).to_string()
        };
        let mut out = connection;
        let _ = write!(out, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
    }
}
