// SPDX-License-Identifier: AGPL-3.0-or-later
//! Made-up computers: their files in /proc and /sys, and a nvidia-smi.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use forge_models::catalog::Catalog;
use forge_models::fit::{Fit, Run};
use forge_models::hardware::{Computer, Sources};
use forge_models::kv_cache::CacheType;
use forge_models::library::Library;
use forge_models::{ModelReport, Report, report};

const LIST: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../../packages/forge-groups/models.json"
);

fn write(path: PathBuf, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

fn smi(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/smi")
        .join(name)
}

/// A computer with this much RAM (GB, all and free) and no card.
fn made_up(name: &str, ram: f64, free: f64) -> (PathBuf, Sources) {
    let root = Path::new(env!("CARGO_TARGET_TMPDIR")).join(name);
    let _ = std::fs::remove_dir_all(&root);
    let kb = |gb: f64| (gb * 1_048_576.0) as u64;
    write(
        root.join("proc/meminfo"),
        &format!(
            "MemTotal: {} kB\nMemFree: 1 kB\nMemAvailable: {} kB\n",
            kb(ram),
            kb(free)
        ),
    );
    write(
        root.join("proc/cpuinfo"),
        "processor\t: 0\nmodel name\t: Made Up 8\nprocessor\t: 1\n",
    );
    std::fs::create_dir_all(root.join("sys/class/drm")).unwrap();
    let sources = Sources {
        proc: root.join("proc"),
        meminfo: root.join("proc/meminfo"),
        sysfs: root.join("sys"),
        nvidia_smi: root.join("no-such-program"),
        timeout: Duration::from_millis(500),
    };
    (root, sources)
}

fn drm(root: &Path, card: &str, files: &[(&str, &str)]) {
    for (file, text) in files {
        write(
            root.join("sys/class/drm").join(card).join(file),
            &format!("{text}\n"),
        );
    }
}

fn run(sources: &Sources, use_card: bool) -> Report {
    let catalog = Catalog::parse(&std::fs::read_to_string(LIST).unwrap()).unwrap();
    report(
        &catalog,
        &Library::default(),
        Computer::probe(sources).unwrap(),
        use_card,
    )
}

fn model<'a>(r: &'a Report, id: &str) -> &'a ModelReport {
    r.models.iter().find(|m| m.id == id).unwrap()
}

#[test]
fn ajax_context_memory() {
    let catalog = Catalog::parse(&std::fs::read_to_string(LIST).unwrap()).unwrap();
    let ajax = catalog
        .models
        .iter()
        .find(|m| m.id == "ajax-9b")
        .unwrap()
        .model();
    // 9 of 33 layers keep a cache: 9 layers x 4 KV heads x (256 key + 256
    // value) = 18432 values a token, 36864 bytes at f16. The others keep a
    // fixed 50 MB.
    assert_eq!(9 * 4 * (256 + 256), 18_432);
    let state = 50.0 / 1024.0;
    // 8192 x 36864 = 301,989,888 bytes; 32768 and 65536 are 4 and 8 times that.
    for (context, gib) in [(8192, 0.281_25), (32_768, 1.125), (65_536, 2.25)] {
        assert_eq!(context as f64 * 36_864.0 / 1_073_741_824.0, gib);
        assert!((ajax.context_gb(context, CacheType::F16) - gib - state).abs() < 1e-9);
    }
}

#[test]
fn laptop_with_6_gb_nvidia() {
    let (_, mut from) = made_up("laptop", 23.2, 16.0);
    from.nvidia_smi = smi("laptop");
    let r = run(&from, true);
    assert_eq!(
        (r.computer.cpu.as_str(), r.computer.threads),
        ("Made Up 8", 2)
    );
    assert_eq!((r.computer.ram_gb, r.computer.ram_free_gb), (23.2, 16.0));
    assert_eq!(
        r.card.as_deref(),
        Some("NVIDIA GeForce RTX 3050 6GB Laptop GPU")
    );
    assert_eq!(r.default, "minicpm5-15b");
    let ajax = &model(&r, "ajax-9b").now;
    assert_eq!(ajax.run, Some(Run::Shared));
    // 4.5 GB free, 1 GB of it left to the desktop.
    assert_eq!(ajax.card_gb, 3.5);
    assert!((ajax.card_gb + ajax.ram_gb - ajax.needed_gb).abs() < 0.15);
    // The download's real size (5.7 GB) with context and 0.5 GB on top.
    assert_eq!(ajax.needed_gb, 6.5);
    assert_eq!(ajax.speed_is, "estimate");
    let contexts: Vec<u64> = model(&r, "ajax-9b")
        .profiles
        .iter()
        .map(|p| p.context)
        .collect();
    assert_eq!(contexts, [65_536, 32_768, 8192]);
    let on_ram: Vec<u32> = model(&r, "ajax-9b")
        .profiles
        .iter()
        .map(|p| p.layers_in_ram)
        .collect();
    assert!(on_ram[0] > on_ram[1] && on_ram[1] > on_ram[2], "{on_ram:?}");
    assert_eq!(model(&r, "ajax-9b").profiles_from, "now");

    let without = run(&from, false);
    assert_eq!(without.card, None);
    assert!(
        without
            .models
            .iter()
            .all(|m| m.now.run == Some(Run::Processor) && m.now.card_gb == 0.0)
    );
    assert!(without.models.iter().all(|m| !m.profiles.is_empty()));
}

#[test]
fn amd_with_8_gb() {
    let (root, from) = made_up("amd", 15.5, 11.0);
    drm(
        &root,
        "card1",
        &[
            ("device/vendor", "0x1002"),
            ("device/product_name", "AMD Radeon RX 6600"),
            ("device/mem_info_vram_total", "8589934592"),
            ("device/mem_info_vis_vram_total", "8589934592"),
            ("device/mem_info_vram_used", "1073741824"),
            ("device/mem_info_gtt_total", "17179869184"),
        ],
    );
    // Connectors are not cards.
    drm(&root, "card1-DP-1", &[("status", "connected")]);
    let r = run(&from, true);
    assert_eq!(r.computer.cards.len(), 1);
    assert_eq!(
        (r.computer.cards[0].total_gb, r.computer.cards[0].free_gb),
        (Some(8.0), Some(7.0))
    );
    assert!(r.computer.notes.is_empty(), "{:?}", r.computer.notes);
    let spark = &model(&r, "spark-x2.6-4b").now;
    assert_eq!((spark.run, spark.fit), (Some(Run::Card), Fit::RunsFast));
}

#[test]
fn no_card_and_8_gb() {
    let (_, from) = made_up("small", 7.7, 7.5);
    let r = run(&from, true);
    assert!(r.computer.cards.is_empty() && r.computer.notes.is_empty());
    let big = model(&r, "minicpm5-15b");
    assert_eq!(
        (big.at_best.fit, big.now.fit, big.profiles_from),
        (Fit::TooBig, Fit::TooBig, "at_best")
    );
    assert!(big.profiles.iter().all(|p| !p.fits));
    // 5.7 GB is too little for a 5.7 GB file and its context.
    assert_eq!(model(&r, "ajax-9b").at_best.fit, Fit::TooBig);
    let spark = model(&r, "spark-x2.6-4b");
    assert_eq!(spark.now.run, Some(Run::Processor));
    assert_eq!(
        spark.profiles.iter().map(|p| p.key).collect::<Vec<_>>(),
        ["quality", "balanced", "speed"]
    );
    assert!(
        spark
            .profiles
            .iter()
            .all(|p| p.fits && p.card_gb == 0.0 && p.ram_gb <= 5.5),
        "{:?}",
        spark.profiles
    );
}

#[test]
fn fits_the_computer_but_not_right_now() {
    let (_, from) = made_up("full", 15.5, 5.0);
    let r = run(&from, true);
    let ajax = model(&r, "ajax-9b");
    assert_eq!(
        (ajax.at_best.run, ajax.now.fit),
        (Some(Run::Processor), Fit::TooBig)
    );
}

#[test]
fn card_with_24_gb() {
    let (_, mut from) = made_up("big", 62.7, 50.0);
    from.nvidia_smi = smi("big");
    let r = run(&from, true);
    for m in &r.models {
        assert_eq!(
            (m.now.fit, m.now.run, m.now.ram_gb),
            (Fit::RunsFast, Some(Run::Card), 0.0),
            "{}",
            m.id
        );
        assert!(
            m.profiles.iter().all(|p| p.fits),
            "{}: {:?}",
            m.id,
            m.profiles
        );
    }
}

#[test]
fn a_card_others_are_holding() {
    let (root, from) = made_up("held", 23.2, 16.0);
    drm(
        &root,
        "card0",
        &[
            ("device/vendor", "0x1002"),
            ("device/mem_info_vram_total", "8589934592"),
            ("device/mem_info_vram_used", "8000000000"),
        ],
    );
    let m = run(&from, true);
    let spark = model(&m, "spark-x2.6-4b");
    assert_eq!(
        (spark.at_best.run, spark.now.run),
        (Some(Run::Card), Some(Run::Processor))
    );
}

fn card_left_out(name: &str, program: &str, why: &str) {
    let (root, mut from) = made_up(name, 23.2, 16.0);
    drm(&root, "card1", &[("device/vendor", "0x10de")]);
    if !program.is_empty() {
        from.nvidia_smi = smi(program);
    }
    let started = Instant::now();
    let r = run(&from, true);
    assert!(
        started.elapsed() < Duration::from_millis(2500),
        "{:?}",
        started.elapsed()
    );
    assert_eq!(r.card, None);
    assert!(
        r.computer.notes.iter().any(|n| n.contains(why)),
        "{:?}",
        r.computer.notes
    );
    assert_eq!(model(&r, "ajax-9b").now.run, Some(Run::Processor));
}

#[test]
fn nvidia_smi_missing() {
    card_left_out("missing", "", "not installed");
}

#[test]
fn nvidia_smi_failing() {
    card_left_out("failing", "broken", "failed");
}

#[test]
fn nvidia_smi_hanging() {
    card_left_out("hanging", "hangs", "in time");
    card_left_out("hanging-child", "hangs-with-child", "in time");
}

#[test]
fn intel_graphics_without_its_own_memory() {
    let (root, from) = made_up("intel", 15.5, 11.0);
    drm(&root, "card0", &[("device/vendor", "0x8086")]);
    let r = run(&from, true);
    assert_eq!(r.card, None);
    assert_eq!(r.computer.cards[0].total_gb, None);
    assert!(r.computer.notes[0].contains("not counted"));
}

#[test]
fn intel_card() {
    let (root, from) = made_up("arc", 15.5, 11.0);
    drm(
        &root,
        "card0",
        &[
            ("device/vendor", "0x8086"),
            ("lmem_total_bytes", "17179869184"),
            ("lmem_avail_bytes", "16106127360"),
        ],
    );
    let r = run(&from, true);
    assert_eq!(
        (r.computer.cards[0].total_gb, r.computer.cards[0].free_gb),
        (Some(16.0), Some(15.0))
    );
    assert_eq!(model(&r, "ajax-9b").now.run, Some(Run::Card));
}

fn command(from: &Sources, args: &[&str]) -> std::process::Output {
    Command::new(env!("CARGO_BIN_EXE_forge-models"))
        .args(args)
        .env_remove("FORGE_MODELS")
        .env("FORGE_PROCFS", &from.proc)
        .env_remove("FORGE_MEMINFO")
        .env("FORGE_SYSFS", &from.sysfs)
        .env("FORGE_NVIDIA_SMI", &from.nvidia_smi)
        .output()
        .unwrap()
}

#[test]
fn the_command() {
    let (_, mut from) = made_up("command", 23.2, 16.0);
    from.nvidia_smi = smi("laptop");

    let out = command(&from, &["fit", "--json", "--list", LIST]);
    assert!(out.status.success() && out.stderr.is_empty());
    let json: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(json["version"], 1);
    assert_eq!(json["models"][0]["now"]["run"], "shared");
    assert_eq!(json["models"][0]["profiles"][0]["cache_type"], "q8_0");

    let out = command(&from, &["fit", "--no-card", "--list", LIST]);
    let table = String::from_utf8(out.stdout).unwrap();
    assert!(
        table.contains("(not used)") && table.contains("processor"),
        "{table}"
    );

    for args in [
        &["fit", "--list", "/no/such/list"][..],
        &["fit", "--list"],
        &["fit", "--loud"],
        &[],
    ] {
        let out = command(&from, args);
        assert!(
            !out.status.success() && out.stdout.is_empty() && !out.stderr.is_empty(),
            "{args:?}"
        );
    }
}

#[test]
fn the_table_of_all_models() {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../packages/forge-groups/library.json"
    );
    let text = std::fs::read_to_string(path).unwrap();
    let library = Library::parse(&text).unwrap();
    // Three hundred rows, as long as the list may get.
    let mut many = Library::default();
    while many.models.len() < 300 {
        many.models
            .extend(Library::parse(&text).unwrap().models);
    }
    let catalog = Catalog::parse(&std::fs::read_to_string(LIST).unwrap()).unwrap();
    let (_, sources) = made_up("library", 16.0, 12.0);
    let computer = Computer::probe(&sources).unwrap();
    let begun = Instant::now();
    let r = report(&catalog, &many, computer, true);
    assert!(begun.elapsed() < Duration::from_millis(300));
    assert!(r.library.len() >= 300);

    let computer = Computer::probe(&sources).unwrap();
    let r = report(&catalog, &library, computer, true);
    assert_eq!(r.library.len(), library.models.len());
    for m in &r.library {
        // Too big is 0 and says nothing of memory used; else a score.
        assert_eq!(m.at_best.fit == Fit::TooBig, m.score == 0.0, "{}", m.id);
        assert!((0.0..=100.0).contains(&m.score), "{}", m.id);
        assert!(m.download_bytes > 0 && !m.license.is_empty(), "{}", m.id);
    }
    assert!(r.models.iter().all(|m| m.params > 0 && m.score > 0.0 || m.at_best.fit == Fit::TooBig));
}

#[test]
fn a_bigger_model_scores_higher_when_all_else_is_the_same() {
    use forge_models::fit::{Backend, Limits, Model, estimate};
    use forge_models::score::score;
    let limits = Limits::shared(Some(("RTX 4090", Backend::Nvidia, 24.0)), 60.0, false);
    let of = |billion: u64| {
        let m = Model {
            params: billion * 1_000_000_000,
            active_params: None,
            context: 32768,
            full_context: false,
            layers: 0,
            kv_values_per_token: None,
            kv_layers: None,
            state_mb: 0,
            file_gb: None,
        };
        score(&m, "Q4_K_M", &estimate(&m, "Q4_K_M", &limits), &limits)
    };
    assert!(of(8) > of(2));
    assert_eq!(of(400), 0.0);
}
