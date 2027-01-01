//! Behaves as llama.cpp's `llama-server` does, for the tests of the box and the
//! engine host. What it does is written in the model file, after "GGUF". The
//! log lines are llama.cpp 1.2.0's.

use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    path::Path,
    time::Duration,
};

use serde_json::{Value, json};

fn fail(lines: &[&str]) -> ! {
    for l in lines {
        eprintln!("{l}");
    }
    eprintln!("0.00.281.041 E srv  server_run_i: exiting due to model loading error");
    std::process::exit(1);
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let after = |name: &str| args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned().unwrap_or_default();
    let model = after("-m");
    let text = std::fs::read_to_string(&model).unwrap_or_default();
    let mode = serde_json::from_str::<Value>(text.strip_prefix("GGUF").unwrap_or("")).ok().and_then(|v| v["mode"].as_str().map(str::to_string)).unwrap_or_default();
    let key = std::env::var("LLAMA_API_KEY").expect("no key");
    let alone = args.iter().any(|a| a == "none");
    eprintln!("0.00.367.045 I srv    load_model: loading model '{model}'");
    let oom: &[&str] = &["ggml_vulkan: vk::Device::allocateMemory: ErrorOutOfDeviceMemory", "0.00.280.768 E llama_model_load: error loading model: unable to allocate Vulkan0 buffer"];
    match mode.as_str() {
        "card-oom" if !alone => fail(oom),
        // As the real one: it opens the card unless its driver is hidden.
        "card-failed" if !alone || std::env::var("VK_DRIVER_FILES").as_deref() != Ok("/dev/null") => {
            fail(&["terminate called after throwing an instance of 'vk::InitializationFailedError'", "  what():  vk::PhysicalDevice::createDevice: ErrorInitializationFailed"])
        }
        "card-oom-once" if after("--fit-target") == "1024" => fail(oom),
        "card-oom-always" => fail(oom),
        "ram" => fail(&["llama_model_load: error loading model: unable to allocate CPU_Mapped buffer"]),
        "adapter" => fail(&["0.00.280.823 E cmn  common_init_: failed to load lora adapter '/m/a.gguf'"]),
        "bad-file" => fail(&["0.00.283.571 E gguf_init_from_reader: failed to read header"]),
        "old" => fail(&["error loading model: error loading model architecture: unknown model architecture: 'qwen9'"]),
        "no-card" => fail(&["ggml_vulkan: No devices found."]),
        "odd" => fail(&["something nobody has seen before"]),
        "killed" => {
            // As the system does to a program that runs the memory out.
            let _ = std::process::Command::new("sh").args(["-c", "kill -9 $PPID"]).status();
        }
        "slow" => std::thread::sleep(Duration::from_secs(3)),
        "forever" => std::thread::sleep(Duration::from_secs(600)),
        _ => {}
    }
    if alone {
        eprintln!("load_tensors: offloaded 0/33 layers to GPU");
        eprintln!("load_tensors:   CPU_Mapped model buffer size =  5000.00 MiB");
    } else {
        eprintln!("load_tensors: offloaded 20/33 layers to GPU");
        eprintln!("load_tensors:   CPU_Mapped model buffer size =  2000.00 MiB");
        eprintln!("load_tensors:      Vulkan0 model buffer size =  3000.00 MiB");
    }
    let listener = TcpListener::bind(("127.0.0.1", after("--port").parse::<u16>().unwrap())).unwrap();
    eprintln!("0.15.153.528 I srv  server_on_li: listening");
    for c in listener.incoming().flatten() {
        let (key, mode, args) = (key.clone(), mode.clone(), args.clone());
        std::thread::spawn(move || answer(c, &key, &mode, &args));
    }
}

fn answer(c: TcpStream, key: &str, mode: &str, args: &[String]) {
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
    // Its health is open to all, as llama.cpp's is.
    if first.starts_with("GET /health") {
        let _ = out.write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{\"status\":\"ok\"}\n");
        return;
    }
    if !authed {
        let _ = out.write_all(b"HTTP/1.1 401 Unauthorized\r\n\r\n{\"error\":{\"message\":\"Invalid API Key\"}}\n");
        return;
    }
    let _ = out.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n");
    let mut say = |v: Value| {
        let _ = out.write_all(format!("data: {v}\n\n").as_bytes());
    };
    let delta = |d: Value, finish: Value| json!({"choices": [{"delta": d, "finish_reason": finish}]});
    let asked = body["messages"].as_array().and_then(|m| m.last()).and_then(|m| m["content"].as_str()).unwrap_or("").to_string();
    if mode == "die" {
        say(delta(json!({"content": "Half an"}), Value::Null));
        std::process::exit(9);
    }
    let think = &body["chat_template_kwargs"]["enable_thinking"];
    if think == true {
        say(delta(json!({"reasoning_content": "Let me think."}), Value::Null));
    }
    if asked.contains("calendar") && body["tools"].is_array() {
        say(delta(json!({"tool_calls": [{"index": 0, "id": "c1", "function": {"name": "calendar", "arguments": "{\"days\""}}]}), Value::Null));
        say(delta(json!({"tool_calls": [{"index": 0, "function": {"arguments": ":7}"}}]}), Value::Null));
        say(delta(json!({}), json!("tool_calls")));
    } else {
        let text = if asked.contains("probe") { probe(key, args) } else { format!("thinking={think} cache={} Hello from the fake.", body["cache_prompt"]) };
        say(delta(json!({"content": text}), Value::Null));
        say(delta(json!({}), json!("stop")));
    }
    say(json!({"choices": [], "usage": {"completion_tokens": 12}, "timings": {"predicted_n": 12, "predicted_per_second": 9.54}}));
    let _ = out.write_all(b"data: [DONE]\n\n");
}

/// What can be seen and done from inside the box.
fn probe(key: &str, args: &[String]) -> String {
    let after = |name: &str| args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned().unwrap_or_default();
    let list = |p: &Path| -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(p).into_iter().flatten().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
        names.sort();
        names
    };
    let model = std::path::PathBuf::from(after("-m"));
    let folder = model.parent().unwrap();
    // The test writes the real home beside the model's name, in the model.
    let text = std::fs::read_to_string(&model).unwrap_or_default();
    let real_home = serde_json::from_str::<Value>(text.strip_prefix("GGUF").unwrap_or("")).ok().and_then(|v| v["home"].as_str().map(str::to_string)).unwrap_or_default();
    let cache = std::env::var("XDG_CACHE_HOME").unwrap_or_default();
    let cmdlines: Vec<String> = std::fs::read_dir("/proc").unwrap().flatten().filter_map(|e| std::fs::read_to_string(e.path().join("cmdline")).ok()).collect();
    json!({
        "args": args,
        "model_folder": list(folder),
        "home_entries": list(Path::new(&real_home)).len(),
        "run_user": list(Path::new("/run/user")).len(),
        "etc_passwd": Path::new("/etc/passwd").exists(),
        "bus": std::env::var("DBUS_SESSION_BUS_ADDRESS").is_ok() || std::env::var("WAYLAND_DISPLAY").is_ok(),
        "network": TcpStream::connect_timeout(&"1.1.1.1:443".parse().unwrap(), Duration::from_secs(2)).is_ok(),
        "interfaces": std::fs::read_to_string("/proc/net/dev").unwrap_or_default().lines().skip(2).filter_map(|l| l.split(':').next()).map(str::trim).filter(|n| *n != "lo").count(),
        "model_writable": std::fs::OpenOptions::new().append(true).open(&model).is_ok(),
        "usr_writable": std::fs::write("/usr/forge-probe", "x").is_ok(),
        "cache_writable": std::fs::write(Path::new(&cache).join("shader"), "x").is_ok(),
        "cache": cache,
        "key_on_a_command_line": cmdlines.iter().any(|c| c.contains(key)),
    })
    .to_string()
}
