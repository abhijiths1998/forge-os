//! What is llama.cpp's own: which files it may see, its command line, and what
//! its log says about memory and about why it died. [`crate::strong`] starts,
//! watches and stops it.
//!
//! The log wording matched here is from llama.cpp 1.2.0 as installed: lines it
//! printed when made to fail, and strings in its libraries.

use std::{
    collections::{BTreeMap, HashSet},
    ffi::OsString,
    io::Read,
    path::{Path, PathBuf},
};

use crate::{
    settings::{AJAX, Llama, Place},
    strong::Setup,
    system::MB,
};

const GB: u64 = 1024 * MB;
/// Kept free on the card for the desktop, in MiB.
pub const FIT_TARGET: u64 = 1024;

/// How far to draft ahead. Longer drafts without a limit made ordinary text
/// slower: most of their words were thrown away (docs/AJAX-SPEED.md).
const DRAFT: &[&str] = &["--spec-draft-n-max", "2", "--spec-draft-p-min", "0.7"];

/// Why a model didn't start, or stopped.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    CardMemory,
    Ram,
    Adapter,
    BadFile,
    NoEngine,
    NoCard,
    EngineTooOld,
    Unknown,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::CardMemory => "card-memory",
            Kind::Ram => "ram",
            Kind::Adapter => "adapter",
            Kind::BadFile => "bad-file",
            Kind::NoEngine => "no-engine",
            Kind::NoCard => "no-card",
            Kind::EngineTooOld => "engine-too-old",
            Kind::Unknown => "unknown",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        [Kind::CardMemory, Kind::Ram, Kind::Adapter, Kind::BadFile, Kind::NoEngine, Kind::NoCard, Kind::EngineTooOld, Kind::Unknown].into_iter().find(|k| k.name() == s)
    }

    pub fn sentence(self) -> &'static str {
        match self {
            Kind::CardMemory => "The graphics card ran out of memory while loading the model.",
            Kind::Ram => "The computer ran out of memory while loading the model.",
            Kind::Adapter => "The model's adapter file is missing or doesn't fit the model. Get the model again in Mettle.",
            Kind::BadFile => "The model's file is missing or damaged. Get the model again in Mettle.",
            Kind::NoEngine => "The engine that runs models (llama.cpp) isn't installed or can't start.",
            Kind::NoCard => "The graphics card couldn't be used.",
            Kind::EngineTooOld => "This model needs a newer llama.cpp than the one installed.",
            Kind::Unknown => "The model couldn't start.",
        }
    }

    /// Which of two lines says more about the cause: a bad adapter also
    /// looks like a bad file, and a good one that found no room on the card
    /// (--fit doesn't count it) like a bad adapter.
    fn weight(self) -> u8 {
        match self {
            Kind::CardMemory => 8,
            Kind::Adapter => 7,
            Kind::EngineTooOld => 6,
            Kind::NoEngine => 5,
            Kind::Ram => 3,
            Kind::NoCard => 2,
            Kind::BadFile => 1,
            Kind::Unknown => 0,
        }
    }
}

/// What one log line says went wrong, if it says.
pub fn classify(line: &str) -> Option<Kind> {
    let l = line.to_lowercase();
    let has = |words: &[&str]| words.iter().any(|w| l.contains(w));
    // "unable to allocate Vulkan0 buffer", "failed to allocate CPU buffer of size N".
    let buffer = ["unable to allocate ", "failed to allocate "].iter().find_map(|lead| l.split_once(lead).and_then(|(_, rest)| rest.split_once(" buffer")).map(|(name, _)| name.to_string()));
    let on_host = |n: &str| n.starts_with("cpu") || n.starts_with("host") || n.ends_with("_host");
    let on_card = |n: &str| ["vulkan", "cuda", "rocm", "sycl"].iter().any(|p| n.starts_with(p)) && !on_host(n);
    if has(&["failed to load lora adapter", "lora arch mismatch", "to be 'adapter', but got", "adapter.type to be 'lora'", "lora tensor '", "lora_a tensor is not transposed"]) {
        Some(Kind::Adapter)
    } else if has(&["unknown model architecture", "unsupported model architecture", "unknown pre-tokenizer type", "error: invalid argument:"]) {
        Some(Kind::EngineTooOld)
    } else if has(&["error while loading shared libraries", "relay: no such file"]) {
        Some(Kind::NoEngine)
    } else if has(&["erroroutofdevicememory"]) || buffer.as_deref().is_some_and(on_card) {
        Some(Kind::CardMemory)
    } else if has(&["std::bad_alloc", "cannot allocate memory"]) || buffer.as_deref().is_some_and(on_host) {
        Some(Kind::Ram)
    } else if has(&["ggml_vulkan: no devices found", "invalid device:", "errorinitializationfailed", "errordevicelost"]) {
        Some(Kind::NoCard)
    } else if has(&["invalid magic characters", "failed to read header", "failed to read magic", "data is not within the file bounds", "wrong number of tensors", "missing tensor", "failed to open gguf file", "error loading model hyperparameters", "error loading model vocabulary"])
        || (l.contains("tensor '") && l.contains("' not found"))
    {
        Some(Kind::BadFile)
    } else {
        None
    }
}

/// What the log has told so far.
#[derive(Debug, Default)]
pub struct Facts {
    pub kind: Option<Kind>,
    /// MiB by (where, what for), as llama.cpp reports its buffers.
    buffers: BTreeMap<(String, String), f64>,
    /// Layers on the card, of all.
    pub layers: Option<(u32, u32)>,
}

impl Facts {
    pub fn read(&mut self, line: &str) {
        if let Some(k) = classify(line)
            && self.kind.is_none_or(|old| k.weight() > old.weight())
        {
            self.kind = Some(k);
        }
        // "load_tensors: offloaded 20/33 layers to GPU"
        if let Some((_, rest)) = line.split_once("offloaded ")
            && let Some((a, b)) = rest.split_once(" layers").and_then(|p| p.0.split_once('/'))
            && let (Ok(a), Ok(b)) = (a.parse(), b.parse())
        {
            self.layers = Some((a, b));
        }
        // "load_tensors:      Vulkan0 model buffer size =  3000.00 MiB"
        if let Some((head, tail)) = line.split_once(" buffer size =")
            && let Some(mib) = tail.split_whitespace().next().and_then(|n| n.parse::<f64>().ok())
            && tail.contains("MiB")
        {
            let words: Vec<&str> = head.split_whitespace().collect();
            let place = |w: &&str| ["Vulkan", "CUDA", "ROCm", "SYCL", "CPU", "Host"].iter().any(|p| w.starts_with(p));
            if let Some(at) = words.iter().rposition(place) {
                self.buffers.insert((words[at].into(), words[at + 1..].join(" ")), mib);
            }
        }
    }

    /// Bytes on the card and in ordinary memory; None until it has said.
    pub fn memory(&self) -> Option<(u64, u64)> {
        if self.buffers.is_empty() {
            return None;
        }
        let (mut card, mut ram) = (0.0, 0.0);
        for ((place, _), mib) in &self.buffers {
            if place.starts_with("CPU") || place.starts_with("Host") || place.ends_with("_Host") {
                ram += mib;
            } else {
                card += mib;
            }
        }
        Some(((card * MB as f64) as u64, (ram * MB as f64) as u64))
    }

    /// "card", "shared" or "processor"; None until it has said.
    pub fn runs_on(&self) -> Option<&'static str> {
        let card = self.memory().map(|m| m.0);
        Some(match self.layers {
            Some((0, _)) => "processor",
            Some((a, b)) if a >= b => "card",
            Some(_) => "shared",
            None if card == Some(0) => "processor",
            None => return None,
        })
    }
}

/// A log line without its time and level.
pub fn said(line: &str) -> &str {
    let mut parts = line.splitn(3, ' ');
    match (parts.next(), parts.next(), parts.next()) {
        (Some(time), Some("I" | "W" | "E" | "D" | "T"), Some(rest)) if time.bytes().all(|b| b.is_ascii_digit() || b == b'.') => rest.trim_start(),
        _ => line,
    }
}

/// The files of one start.
#[derive(Debug, Clone, PartialEq)]
pub struct Files {
    pub model: PathBuf,
    pub adapter: Option<PathBuf>,
    /// What the box sees, read-only: (the real file, where it is inside).
    pub binds: Vec<(PathBuf, PathBuf)>,
    pub bytes: u64,
}

/// An absolute path to a GGUF file that is there; `binds` gets it, and its
/// other parts if it is split. Returns its size.
fn gguf(path: &Path, binds: &mut Vec<(PathBuf, PathBuf)>) -> Option<u64> {
    let named = |p: &Path| p.extension().is_some_and(|e| e.eq_ignore_ascii_case("gguf"));
    if !path.is_absolute() || !named(path) || path.components().any(|c| c == std::path::Component::ParentDir) {
        return None;
    }
    let mut paths = vec![path.to_path_buf()];
    // "x-00001-of-00003.gguf": the others lie beside it.
    let name = path.file_name()?.to_str()?;
    if let Some((head, total)) = name.strip_suffix(".gguf").and_then(|n| n.split_once("-00001-of-"))
        && let Ok(n) = total.parse::<u32>()
    {
        paths.extend((2..=n.min(999)).map(|i| path.with_file_name(format!("{head}-{i:05}-of-{total}.gguf"))));
    }
    let mut bytes = 0;
    for p in paths {
        let real = p.canonicalize().ok().filter(|r| r.is_file())?;
        // A link that leads to something else is not followed into the box.
        let mut magic = [0; 4];
        std::fs::File::open(&real).and_then(|mut f| f.read_exact(&mut magic)).ok()?;
        if &magic != b"GGUF" {
            return None;
        }
        bytes += real.metadata().ok()?.len();
        binds.push((real, p));
    }
    Some(bytes)
}

fn files(l: &Llama) -> Result<Files, (Kind, String)> {
    let Some(model) = l.file.clone() else {
        return Err((Kind::BadFile, "No model is chosen yet. Choose one in Mettle.".into()));
    };
    let mut binds = Vec::new();
    let mut bytes = gguf(&model, &mut binds).ok_or_else(|| {
        (Kind::BadFile, format!("The model can't be used from {}: it isn't there or isn't a GGUF file. Plug in its drive, or get the model again in Mettle.", model.display()))
    })?;
    if l.adapter.is_none() && l.id == AJAX {
        return Err((Kind::Adapter, Kind::Adapter.sentence().into()));
    }
    if let Some(a) = &l.adapter {
        bytes += gguf(a, &mut binds).ok_or_else(|| (Kind::Adapter, Kind::Adapter.sentence().to_string()))?;
    }
    Ok(Files { model, adapter: l.adapter.clone(), binds, bytes })
}

fn gb(b: u64) -> String {
    format!("{:.1} GB", b as f64 / GB as f64)
}

/// Whether it can start now, from what is free at this moment.
pub fn preflight(setup: &Setup, l: &Llama, processor: bool) -> Result<Files, (Kind, String)> {
    if setup.llama.as_ref().is_none_or(|p| !p.is_file()) {
        return Err((Kind::NoEngine, Kind::NoEngine.sentence().into()));
    }
    let files = files(l)?;
    if (setup.game)() {
        return Err((Kind::Unknown, "A game is running, so the model is left alone.".into()));
    }
    // What the card can take leaves less for ordinary memory to hold.
    let card = if processor || l.place == Place::Processor { 0 } else { (setup.card_free)().unwrap_or(0).saturating_sub(FIT_TARGET * MB) };
    let (need, free) = ((files.bytes + GB).saturating_sub(card).max(GB), (setup.memory_free)());
    if free < need {
        return Err((Kind::Ram, format!("Not enough free memory: it needs about {} and {} is free.", gb(need), gb(free))));
    }
    Ok(files)
}

/// llama.cpp put more in ordinary memory than was free when it started: the
/// weights are then read from the drive again and again, and answers crawl.
/// `ram_part` is what it reports, `free` MemAvailable before the start.
pub fn short_of_memory(ram_part: u64, free: u64) -> bool {
    ram_part > free
}

/// The cores to work with: the real ones, leaving the desktop two to breathe.
pub fn threads() -> usize {
    let logical = std::thread::available_parallelism().map_or(1, |n| n.get());
    let physical: HashSet<(String, String)> = (0..1024)
        .filter_map(|i| {
            let read = |f: &str| std::fs::read_to_string(format!("/sys/devices/system/cpu/cpu{i}/topology/{f}")).ok();
            Some((read("physical_package_id")?, read("core_id")?))
        })
        .collect();
    let physical = if physical.is_empty() { logical } else { physical.len() };
    physical.min(logical.saturating_sub(2)).max(1)
}

/// llama-server's arguments. `fit_target` is in MiB; None: the processor only.
pub fn args(l: &Llama, files: &Files, port: &str, fit_target: Option<u64>) -> Vec<OsString> {
    let mut a: Vec<OsString> = Vec::new();
    let mut add = |items: &[&str]| a.extend(items.iter().map(OsString::from));
    let (context, threads) = (l.context.to_string(), threads().to_string());
    add(&["--jinja", "-c", &context, "-ctk", l.cache, "-ctv", l.cache, "-np", "1", "-t", &threads, "-tb", &threads]);
    match fit_target {
        // -ngl is left unset: --fit fills the card and puts the rest in memory.
        Some(mib) => add(&["--fit", "on", "--fit-target", &mib.to_string()]),
        None => add(&["--device", "none", "-ngl", "0"]),
    }
    if l.mtp {
        add(&["--spec-type", "draft-mtp"]);
        add(DRAFT);
    }
    // The prompt cache would otherwise grow to 8 GB of ordinary memory.
    add(&["--cache-ram", "1024"]);
    // -lv 4 is where it says what went to the card and what to memory.
    add(&["--no-mmproj", "--no-ui", "--no-slots", "--offline", "--log-colors", "off", "-lv", "4"]);
    add(&["--alias", crate::strong::MODEL_ID, "--host", "127.0.0.1", "--port", port]);
    let mut out: Vec<OsString> = vec!["-m".into(), files.model.clone().into()];
    if let Some(adapter) = &files.adapter {
        out.extend(["--lora".into(), adapter.clone().into()]);
    }
    out.extend(a);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn little_memory_is_more_in_ram_than_was_free() {
        const GB: u64 = 1 << 30;
        // 16 GB in all would do, but 4 are free and 7 went to ordinary memory.
        assert!(short_of_memory(7 * GB, 4 * GB));
        assert!(!short_of_memory(7 * GB, 12 * GB));
        assert!(!short_of_memory(0, 0));
    }

    #[test]
    fn the_log_says_why_it_died() {
        for (line, kind) in [
            ("0.00.280.715 E gguf_init_from_reader: invalid magic characters: 'not ', expected 'GGUF'", Kind::BadFile),
            ("0.00.283.571 E gguf_init_from_reader: failed to read header", Kind::BadFile),
            ("0.00.268.669 E gguf_init_from_file: failed to open GGUF file '/m.gguf' (No such file or directory)", Kind::BadFile),
            ("E cmn  common_init_: failed to load lora adapter '/m/a.gguf'", Kind::Adapter),
            ("E llama_adapter_lora_init: failed to load lora adapter from file: model arch and LoRA arch mismatch", Kind::Adapter),
            ("ggml_vulkan: vk::Device::allocateMemory: ErrorOutOfDeviceMemory", Kind::CardMemory),
            ("llama_model_load: error loading model: unable to allocate Vulkan0 buffer", Kind::CardMemory),
            ("ggml_gallocr_reserve_n_impl: failed to allocate Vulkan0 buffer of size 123", Kind::CardMemory),
            ("llama_model_load: error loading model: unable to allocate CPU_Mapped buffer", Kind::Ram),
            ("failed to allocate Vulkan_Host buffer of size 5", Kind::Ram),
            ("terminate called after throwing an instance of 'std::bad_alloc'", Kind::Ram),
            ("error loading model: error loading model architecture: unknown model architecture: 'qwen9'", Kind::EngineTooOld),
            ("error: invalid argument: --fit", Kind::EngineTooOld),
            ("llama-server: error while loading shared libraries: libllama.so.1", Kind::NoEngine),
            ("ggml_vulkan: No devices found.", Kind::NoCard),
            ("  what():  vk::PhysicalDevice::createDevice: ErrorInitializationFailed", Kind::NoCard),
            ("  what():  vk::Queue::submit: ErrorDeviceLost", Kind::NoCard),
        ] {
            assert_eq!(classify(line), Some(kind), "{line}");
        }
        assert_eq!(classify("0.15.153.221 I srv  server_run_i: model loaded"), None);
        // Seen with Ajax: the card was full when its adapter came. The adapter
        // is fine, and starting with less on the card helps.
        let mut f = Facts::default();
        for line in [
            "ggml_vulkan: Device memory allocation of size 269893632 failed.",
            "ggml_vulkan: vk::Device::allocateMemory: ErrorOutOfDeviceMemory",
            "0.03.514.706 E ggml_backend_buft_alloc_buffer_n_default: failed to allocate Vulkan0 buffer of size 269893632",
            "0.03.518.295 E llama_adapter_lora_init_from_file_ptr: failed to apply lora adapter: failed to allocate buffer for lora adapter",
            "0.03.518.345 E cmn  common_init_: failed to load lora adapter '/m/ajax-adapter-f32.gguf'",
        ] {
            f.read(line);
        }
        assert_eq!(f.kind, Some(Kind::CardMemory));
        assert_eq!(classify("failed to allocate the layer input device buffer, using host copies"), None);
        assert_eq!(said("0.00.280.715 E gguf: no"), "gguf: no");
        assert_eq!(said("plain words here"), "plain words here");
    }

    #[test]
    fn memory_is_what_llama_cpp_says() {
        let mut f = Facts::default();
        assert_eq!((f.memory(), f.runs_on()), (None, None));
        for line in [
            "load_tensors: offloaded 20/33 layers to GPU",
            "load_tensors:   CPU_Mapped model buffer size =  2000.00 MiB",
            "load_tensors:      Vulkan0 model buffer size =  3000.50 MiB",
            "llama_kv_cache:    Vulkan0 KV buffer size =   100.00 MiB",
            "llama_context:  Vulkan_Host  output buffer size =     1.00 MiB",
            "sched_reserve:    Vulkan0 compute buffer size is 5.0000 MiB, matches expectation of 5.0000 MiB",
        ] {
            f.read(line);
        }
        assert_eq!(f.memory(), Some((3_251_109_888, 2001 * MB)));
        assert_eq!(f.runs_on(), Some("shared"));
        f.read("load_tensors: offloaded 0/33 layers to GPU");
        assert_eq!(f.runs_on(), Some("processor"));
    }

    #[test]
    fn the_command_line_follows_the_settings() {
        let files = Files { model: "/m/a.gguf".into(), adapter: Some("/m/l.gguf".into()), binds: Vec::new(), bytes: 0 };
        let line = |l: &Llama, fit| args(l, &files, "5", fit).join(" ".as_ref()).into_string().unwrap();
        let mut l = Llama { cache: "q8_0", ..Llama::default() };
        let shared = line(&l, Some(FIT_TARGET));
        for part in ["-m /m/a.gguf --lora /m/l.gguf --jinja -c 16384 -ctk q8_0 -ctv q8_0 -np 1", "--fit on --fit-target 1024", "--alias forge --host 127.0.0.1 --port 5", "--no-ui"] {
            assert!(shared.contains(part), "{shared}");
        }
        assert!(!shared.contains("-ngl") && !shared.contains("--device") && !shared.contains("--spec-type"), "{shared}");
        l.mtp = true;
        let alone = line(&l, None);
        assert!(alone.contains("--device none -ngl 0") && alone.contains("--spec-type draft-mtp --spec-draft-n-max 2 --spec-draft-p-min 0.7") && !alone.contains("--fit"), "{alone}");
        let logical = std::thread::available_parallelism().unwrap().get();
        assert!(threads() >= 1 && threads() <= logical.saturating_sub(2).max(1));
    }

    #[test]
    fn only_gguf_files_named_in_full_are_taken() {
        let d = std::env::temp_dir().join(format!("forge-engine-llama-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("dir.gguf")).unwrap();
        for f in ["a.gguf", "l.gguf", "s-00001-of-00002.gguf", "s-00002-of-00002.gguf", "blob"] {
            std::fs::write(d.join(f), "GGUFx").unwrap();
        }
        std::fs::write(d.join("secret"), "private").unwrap();
        std::os::unix::fs::symlink("blob", d.join("linked.gguf")).unwrap();
        std::os::unix::fs::symlink("secret", d.join("sneaky.gguf")).unwrap();
        let mut l = Llama { file: Some(d.join("linked.gguf")), adapter: Some(d.join("l.gguf")), ..Llama::default() };
        let got = files(&l).unwrap();
        // The real file, under the name it was given by.
        assert_eq!(got.binds[0], (d.join("blob").canonicalize().unwrap(), d.join("linked.gguf")));
        assert_eq!((got.binds.len(), got.bytes), (2, 10));
        l.file = Some(d.join("s-00001-of-00002.gguf"));
        assert_eq!(files(&l).unwrap().binds.len(), 3);
        for bad in [PathBuf::from("a.gguf"), d.join("blob"), d.join("dir.gguf"), d.join("gone.gguf"), d.join("sneaky.gguf"), d.join("dir.gguf/../a.gguf")] {
            l.file = Some(bad.clone());
            assert_eq!(files(&l).unwrap_err().0, Kind::BadFile, "{bad:?}");
        }
        l.file = Some(d.join("a.gguf"));
        l.adapter = Some(d.join("gone.gguf"));
        assert_eq!(files(&l).unwrap_err().0, Kind::Adapter);
        (l.adapter, l.id) = (None, AJAX.into());
        assert_eq!(files(&l).unwrap_err().0, Kind::Adapter);
        std::fs::remove_dir_all(d).unwrap();
    }
}
