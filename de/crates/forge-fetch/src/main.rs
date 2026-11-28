//! forge-fetch: Forge's fetch screen (fastfetch, with Forge's presets, logo
//! and theme colours).
//!
//!   forge-fetch                     the default preset (fetch.toml; glass)
//!   forge-fetch --preset NAME       glass, minimal, ascii, or a preset of yours
//!   forge-fetch --list              the presets, the default marked
//!   forge-fetch --default NAME      make NAME the default (fetch.toml)
//!   forge-fetch --timing            how long it took, on stderr
//!   forge-fetch --protocol P        chafa, kitty, sixel or ascii instead of detecting
//!   forge-fetch --columns N         the terminal's width (else $COLUMNS or the tty's)
//!   forge-fetch --print-config      the fastfetch config it would run, then stop
//!
//! Presets are fastfetch JSONC files, forge-<name>.jsonc, in
//! ~/.local/share/forge/fastfetch (yours) and /usr/share/forge/fastfetch.
//! forge-fetch fills their @placeholders@ (Forge OS's version, the session,
//! theme, terminal, thermal profile), takes the colours forge-theme-sync
//! writes, prepares the logo for the terminal and closes the boxes' right
//! edges, which fastfetch can't draw. Forge Terminal runs it in new tabs
//! (terminal.json fetchOnStart).

mod boxes;
mod info;
mod jsonc;
mod logo;
mod settings;

use std::io::Write;
use std::process::{Command, Stdio};
use std::time::Instant;

use serde_json::Value;

/// Below this many columns the glass preset's boxes don't fit; minimal is
/// used instead.
const GLASS_MIN_COLUMNS: usize = 78;

#[derive(Default)]
struct Opts {
    preset: Option<String>,
    list: bool,
    default: Option<String>,
    timing: bool,
    protocol: Option<logo::Protocol>,
    columns: Option<usize>,
    print_config: bool,
}

fn main() {
    match run() {
        Ok(()) => {}
        Err(e) => {
            eprintln!("forge-fetch: {e}");
            std::process::exit(1);
        }
    }
}

fn parse_args(args: &[String]) -> Result<Opts, String> {
    let mut o = Opts::default();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        let mut value = |what: &str| it.next().cloned().ok_or_else(|| format!("{a} needs {what}"));
        match a.as_str() {
            "--preset" | "-p" => o.preset = Some(value("a preset name")?),
            "--list" | "-l" => o.list = true,
            "--default" => o.default = Some(value("a preset name")?),
            "--timing" => o.timing = true,
            "--protocol" => {
                let v = value("chafa, kitty, sixel or ascii")?;
                o.protocol = Some(logo::Protocol::parse(&v).ok_or(format!("unknown protocol {v}"))?);
            }
            "--columns" => o.columns = Some(value("a number")?.parse().map_err(|_| "--columns needs a number")?),
            "--print-config" => o.print_config = true,
            // An empty error: print the help.
            "--help" | "-h" => return Err(String::new()),
            other => return Err(format!("unknown option {other} (forge-fetch --help)")),
        }
    }
    Ok(o)
}

fn help() -> String {
    include_str!("main.rs").lines().skip(2).take_while(|l| l.starts_with("//!")).map(|l| l.trim_start_matches("//!").trim_start_matches(' ')).collect::<Vec<_>>().join("\n")
}

fn run() -> Result<(), String> {
    let start = Instant::now();
    let args: Vec<String> = std::env::args().skip(1).collect();
    // Started by a fetch in the background (info.rs); not for people.
    if args.first().map(String::as_str) == Some("--refresh-thermal") {
        info::refresh_thermal();
        return Ok(());
    }
    let opts = match parse_args(&args) {
        Ok(o) => o,
        Err(e) if e.is_empty() => {
            println!("{}", help());
            return Ok(());
        }
        Err(e) => return Err(e),
    };
    let mut config = settings::FetchConfig::load();

    if let Some(name) = opts.default {
        settings::find_preset(&name).ok_or(format!("no preset called {name} (forge-fetch --list)"))?;
        config.preset = name;
        config.save()?;
        println!("forge-fetch: {} is the default", config.preset);
        return Ok(());
    }
    if opts.list {
        for (name, path) in settings::presets() {
            let mark = if name == config.preset { "*" } else { " " };
            println!("{mark} {name:<10} {}", path.display());
        }
        return Ok(());
    }

    let columns = opts.columns.or_else(|| std::env::var("COLUMNS").ok()?.parse().ok()).or_else(tty_columns).unwrap_or(100);
    let protocol = opts.protocol.unwrap_or_else(|| logo::detect(|k| std::env::var(k).ok(), logo::have("chafa")));
    let mut preset = opts.preset.unwrap_or(config.preset);
    if preset == "glass" && columns < GLASS_MIN_COLUMNS {
        preset = "minimal".into();
    }

    // The logo first: if there's no way to show a picture, it's the ASCII
    // preset whatever was asked.
    let template = load_preset(&preset)?;
    let (lw, lh) = logo_size(&template);
    let picture = match (protocol, logo::pick()) {
        (logo::Protocol::Ascii, _) | (_, None) => None,
        (p, Some(path)) => logo::prepare(p, &path, lw, lh),
    };
    let template = if picture.is_none() && !uses_text_logo(&template) { load_preset("ascii")? } else { template };

    let info = info::gather();
    let colours = settings::colours();
    let config_json = fill(template, &info, &colours);
    let text = serde_json::to_string_pretty(&config_json).map_err(|e| e.to_string())?;
    if opts.print_config {
        println!("{text}");
        return Ok(());
    }
    let prepared = start.elapsed();

    let path = std::env::temp_dir().join(format!("forge-fetch-{}.jsonc", std::process::id()));
    std::fs::write(&path, &text).map_err(|e| format!("{}: {e}", path.display()))?;
    let mut cmd = Command::new("fastfetch");
    cmd.arg("-c").arg(&path).args(["--pipe", "false"]);
    if let Some(l) = &picture {
        cmd.args(["--logo-type", l.kind]).arg("--logo").arg(&l.source);
        if let Some((w, h)) = l.size {
            cmd.args(["--logo-width", &w.to_string(), "--logo-height", &h.to_string()]);
        }
    }
    // Sixel needs the terminal itself (fastfetch asks it for its cell
    // size), so the boxes stay open on that side there.
    let ff = Instant::now();
    let result = if picture.as_ref().is_some_and(|l| l.kind == "sixel") {
        cmd.status().map(|s| (s.success(), String::new()))
    } else {
        cmd.stderr(Stdio::inherit()).output().map(|o| (o.status.success(), String::from_utf8_lossy(&o.stdout).into_owned()))
    };
    let _ = std::fs::remove_file(&path);
    let (ok, output) = result.map_err(|e| format!("couldn't run fastfetch: {e}"))?;
    let fastfetch_time = ff.elapsed();
    if !output.is_empty() {
        let closed = boxes::close(output.trim_end_matches('\n'), columns, &colours.accent, &colours.dim);
        let mut stdout = std::io::stdout().lock();
        let _ = writeln!(stdout, "{closed}");
    }
    if opts.timing {
        eprintln!(
            "forge-fetch: {} ms ({} ms preparing, {} ms in fastfetch); preset {preset}, {} logo ({})",
            start.elapsed().as_millis(),
            prepared.as_millis(),
            fastfetch_time.as_millis(),
            protocol.name(),
            picture.as_ref().map(|l| l.kind).unwrap_or("text"),
        );
    }
    if ok { Ok(()) } else { Err("fastfetch failed".into()) }
}

fn tty_columns() -> Option<usize> {
    // `stty size` reads the terminal on stdin; quick, and no unsafe ioctl here.
    let out = Command::new("stty").arg("size").stdin(Stdio::inherit()).stderr(Stdio::null()).output().ok()?;
    String::from_utf8_lossy(&out.stdout).split_whitespace().nth(1)?.parse().ok()
}

fn load_preset(name: &str) -> Result<Value, String> {
    let path = settings::find_preset(name).ok_or(format!("no preset called {name} (forge-fetch --list)"))?;
    let text = std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    serde_json::from_str(&jsonc::strip(&text)).map_err(|e| format!("{}: {e}", path.display()))
}

/// The picture's size in cells, from the preset's logo.width/height.
fn logo_size(preset: &Value) -> (u32, u32) {
    let get = |k: &str, d: u32| preset.pointer(&format!("/logo/{k}")).and_then(Value::as_u64).map(|v| v as u32).unwrap_or(d);
    (get("width", 30), get("height", 15))
}

/// A preset whose logo is its own text (the ASCII one) needs no picture.
fn uses_text_logo(preset: &Value) -> bool {
    matches!(preset.pointer("/logo/type").and_then(Value::as_str), Some("data" | "data-raw" | "builtin" | "small"))
}

/// The preset made ready to run: colours set, @placeholders@ filled, and the
/// rows whose value isn't known left out.
fn fill(mut preset: Value, info: &info::Info, colours: &settings::Colours) -> Value {
    // A text logo (the ASCII preset): $1 is the accent, $2 the dim colour.
    if uses_text_logo(&preset) {
        if let Some(logo) = preset.get_mut("logo").and_then(Value::as_object_mut) {
            logo.insert("color".into(), serde_json::json!({"1": colours.accent.spec(), "2": colours.dim.spec()}));
        }
    }
    if let Some(obj) = preset.as_object_mut() {
        let display = obj.entry("display").or_insert_with(|| Value::Object(Default::default()));
        if let Some(d) = display.as_object_mut() {
            let color = d.entry("color").or_insert_with(|| Value::Object(Default::default()));
            if let Some(c) = color.as_object_mut() {
                c.insert("keys".into(), Value::String(colours.dim.spec()));
                c.insert("title".into(), Value::String(colours.accent.spec()));
            }
        }
    }
    if let Some(modules) = preset.get_mut("modules").and_then(Value::as_array_mut) {
        modules.retain_mut(|m| {
            let Some(obj) = m.as_object_mut() else { return true };
            for field in ["format", "key", "text"] {
                if let Some(Value::String(s)) = obj.get(field) {
                    match substitute(s, info) {
                        Some(done) => {
                            obj.insert(field.into(), Value::String(done));
                        }
                        None => return false,
                    }
                }
            }
            true
        });
    }
    preset
}

/// `s` with each @name@ replaced; None if one of them isn't known.
fn substitute(s: &str, info: &info::Info) -> Option<String> {
    let mut out = String::new();
    let mut rest = s;
    while let Some(i) = rest.find('@') {
        out.push_str(&rest[..i]);
        let after = &rest[i + 1..];
        match after.find('@') {
            Some(j) if j > 0 && after[..j].chars().all(|c| c.is_ascii_lowercase()) => {
                out.push_str(info.get(&after[..j])?);
                rest = &after[j + 1..];
            }
            _ => {
                out.push('@');
                rest = after;
            }
        }
    }
    out.push_str(rest);
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn info() -> info::Info {
        info::Info { os: Some("Forge OS 3.0".into()), accent: Some("#7F8EF5".into()), ..Default::default() }
    }

    #[test]
    fn placeholders() {
        assert_eq!(substitute("OS @os@", &info()).as_deref(), Some("OS Forge OS 3.0"));
        assert_eq!(substitute("mail me@example.com", &info()).as_deref(), Some("mail me@example.com"));
        assert_eq!(substitute("@thermal@", &info()), None);
    }

    #[test]
    fn unknown_rows_go_and_colours_are_set() {
        let preset: Value = serde_json::from_str(
            r#"{"modules": [{"type": "custom", "format": "@os@"}, {"type": "custom", "format": "@thermal@"}, "kernel"]}"#,
        )
        .unwrap();
        let colours = settings::Colours { accent: settings::Colour::Rgb(1, 2, 3), dim: settings::Colour::Sgr("90".into()) };
        let out = fill(preset, &info(), &colours);
        let modules = out["modules"].as_array().unwrap();
        assert_eq!(modules.len(), 2);
        assert_eq!(modules[0]["format"], "Forge OS 3.0");
        assert_eq!(out["display"]["color"]["title"], "#010203");
        assert_eq!(out["display"]["color"]["keys"], "90");
    }

    #[test]
    fn every_shipped_preset_parses() {
        let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("data/fastfetch");
        let mut n = 0;
        for e in std::fs::read_dir(dir).unwrap().flatten() {
            let text = std::fs::read_to_string(e.path()).unwrap();
            let v: Value = serde_json::from_str(&jsonc::strip(&text)).unwrap_or_else(|err| panic!("{:?}: {err}", e.path()));
            assert!(v["modules"].is_array(), "{:?}", e.path());
            assert!(text.contains("\"$schema\""), "{:?}", e.path());
            n += 1;
        }
        assert!(n >= 3);
    }

    #[test]
    fn args() {
        let a = |s: &[&str]| parse_args(&s.iter().map(|x| x.to_string()).collect::<Vec<_>>());
        assert_eq!(a(&["--preset", "minimal"]).unwrap().preset.as_deref(), Some("minimal"));
        assert!(a(&["--preset"]).is_err());
        assert!(a(&["--bogus"]).is_err());
        assert_eq!(a(&["--protocol", "kitty"]).unwrap().protocol, Some(logo::Protocol::Kitty));
    }
}
