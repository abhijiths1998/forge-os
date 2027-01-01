// SPDX-License-Identifier: AGPL-3.0-or-later
// Translated to Rust and changed from Odysseus
// (https://github.com/odysseus-dev/odysseus), services/hwfit/hardware.py at
// commit 2594a672: _detect_nvidia, _detect_amd, _get_ram_gb,
// _get_available_ram_gb and _get_cpu_name, for this Linux computer only. 2027.

//! This computer: processor, memory and graphics cards, with what is free now.
//!
//! Added to theirs: each card's free memory, Intel cards, and a time limit on
//! nvidia-smi. A card's GTT pool is not counted: it is RAM, counted there.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::fit::{Backend, tenth};
use crate::kv_cache::GB;

const MIB_PER_GIB: f64 = 1024.0;
const KIB_PER_GIB: f64 = 1_048_576.0;

/// Where to look. Tests point these at made-up files.
#[derive(Debug, Clone)]
pub struct Sources {
    pub proc: PathBuf,
    pub meminfo: PathBuf,
    pub sysfs: PathBuf,
    pub nvidia_smi: PathBuf,
    pub timeout: Duration,
}

impl Sources {
    /// FORGE_PROCFS, FORGE_MEMINFO, FORGE_SYSFS and FORGE_NVIDIA_SMI override
    /// the real places.
    pub fn from_env() -> Sources {
        let var = |name: &str| {
            std::env::var_os(name)
                .filter(|v| !v.is_empty())
                .map(PathBuf::from)
        };
        let proc = var("FORGE_PROCFS").unwrap_or_else(|| "/proc".into());
        Sources {
            meminfo: var("FORGE_MEMINFO").unwrap_or_else(|| proc.join("meminfo")),
            proc,
            sysfs: var("FORGE_SYSFS").unwrap_or_else(|| "/sys".into()),
            nvidia_smi: var("FORGE_NVIDIA_SMI").unwrap_or_else(|| "nvidia-smi".into()),
            timeout: Duration::from_secs(5),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct Card {
    pub name: String,
    #[serde(skip)]
    pub backend: Backend,
    /// None: the driver does not say, and the card is not counted.
    pub total_gb: Option<f64>,
    pub free_gb: Option<f64>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Computer {
    pub cpu: String,
    pub threads: usize,
    pub ram_gb: f64,
    pub ram_free_gb: f64,
    pub cards: Vec<Card>,
    /// What could not be read, in plain words.
    pub notes: Vec<String>,
}

impl Computer {
    /// The card a model goes on: the one with the most memory. Several cards
    /// are not added up.
    pub fn card(&self) -> Option<&Card> {
        self.cards
            .iter()
            .filter(|c| c.total_gb.is_some_and(|gb| gb > 0.0))
            .max_by(|a, b| {
                a.total_gb
                    .unwrap_or(0.0)
                    .total_cmp(&b.total_gb.unwrap_or(0.0))
            })
    }

    pub fn probe(from: &Sources) -> Result<Computer, String> {
        let meminfo = std::fs::read_to_string(&from.meminfo)
            .map_err(|e| format!("{}: {e}", from.meminfo.display()))?;
        let kib = |key: &str| {
            meminfo
                .lines()
                .find_map(|l| l.strip_prefix(key)?.strip_prefix(':'))
                .and_then(|v| v.split_whitespace().next()?.parse::<f64>().ok())
        };
        let total = kib("MemTotal")
            .filter(|&v| v > 0.0)
            .ok_or_else(|| format!("{}: no MemTotal", from.meminfo.display()))?;
        let free = kib("MemAvailable").unwrap_or(total * 0.7);

        let cpuinfo = std::fs::read_to_string(from.proc.join("cpuinfo")).unwrap_or_default();
        let cpu = cpuinfo
            .lines()
            .find(|l| l.starts_with("model name"))
            .and_then(|l| l.split_once(':'))
            .map_or_else(
                || "unknown".to_string(),
                |(_, name)| name.trim().to_string(),
            );
        let mut threads = cpuinfo
            .lines()
            .filter(|l| l.starts_with("processor"))
            .count();
        if threads == 0 {
            threads = std::thread::available_parallelism().map_or(1, |n| n.get());
        }

        let mut notes = Vec::new();
        let (mut cards, nvidia_error) = nvidia_cards(from);
        let (others, nvidia_in_sysfs) = sysfs_cards(&from.sysfs, &mut notes);
        if cards.is_empty() {
            match nvidia_error {
                // No program and no NVIDIA card: nothing to say.
                Some(NvidiaError::Missing) if !nvidia_in_sysfs => {}
                Some(e) => notes.push(format!("The NVIDIA card is not counted: {}.", e.words())),
                None if nvidia_in_sysfs => {
                    notes.push("The NVIDIA card is not counted: nvidia-smi lists none.".into())
                }
                None => {}
            }
        }
        cards.extend(others);

        Ok(Computer {
            cpu,
            threads,
            ram_gb: tenth(total / KIB_PER_GIB),
            ram_free_gb: tenth(free / KIB_PER_GIB),
            cards,
            notes,
        })
    }
}

enum NvidiaError {
    Missing,
    Failed,
    TimedOut,
}

impl NvidiaError {
    fn words(&self) -> &'static str {
        match self {
            NvidiaError::Missing => "nvidia-smi is not installed",
            NvidiaError::Failed => {
                "nvidia-smi failed, as it does after a driver update without a restart"
            }
            NvidiaError::TimedOut => "nvidia-smi did not answer in time",
        }
    }
}

fn run_nvidia_smi(from: &Sources) -> Result<String, NvidiaError> {
    let mut child = Command::new(&from.nvidia_smi)
        .args([
            "--query-gpu=name,memory.total,memory.free",
            "--format=csv,noheader,nounits",
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| {
            if e.kind() == std::io::ErrorKind::NotFound {
                NvidiaError::Missing
            } else {
                NvidiaError::Failed
            }
        })?;
    let deadline = Instant::now() + from.timeout;
    // Read on the side: a program stuck in the driver may keep the pipe open
    // even after it is killed, and that must not hold us.
    let mut pipe = child.stdout.take().ok_or(NvidiaError::Failed)?;
    let (send, receive) = mpsc::channel();
    std::thread::spawn(move || {
        let mut text = String::new();
        let read = pipe.read_to_string(&mut text);
        let _ = send.send(read.map(|_| text));
    });
    let text = receive.recv_timeout(from.timeout);
    loop {
        match child.try_wait() {
            Ok(Some(status)) if status.success() => {
                return match text {
                    Ok(Ok(text)) => Ok(text),
                    Ok(Err(_)) => Err(NvidiaError::Failed),
                    Err(_) => Err(NvidiaError::TimedOut),
                };
            }
            Ok(Some(_)) | Err(_) => return Err(NvidiaError::Failed),
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(10)),
            Ok(None) => {
                let _ = child.kill();
                let _ = child.try_wait();
                return Err(NvidiaError::TimedOut);
            }
        }
    }
}

fn nvidia_cards(from: &Sources) -> (Vec<Card>, Option<NvidiaError>) {
    let text = match run_nvidia_smi(from) {
        Ok(text) => text,
        Err(e) => return (Vec::new(), Some(e)),
    };
    let cards = text
        .lines()
        .filter_map(|line| {
            // Name, total MiB, free MiB; "[N/A]" for a card without its own.
            let mut parts = line.rsplitn(3, ',').map(str::trim);
            let free = parts.next()?.parse::<f64>().ok();
            let total = parts.next()?.parse::<f64>().ok()?;
            let name = parts.next()?.to_string();
            Some(Card {
                name,
                backend: Backend::Nvidia,
                total_gb: Some(total / MIB_PER_GIB),
                free_gb: free.map(|f| f / MIB_PER_GIB),
            })
        })
        .collect();
    (cards, None)
}

/// AMD and Intel cards, and whether there is an NVIDIA one.
fn sysfs_cards(sysfs: &Path, notes: &mut Vec<String>) -> (Vec<Card>, bool) {
    let drm = sysfs.join("class/drm");
    let mut numbers: Vec<u32> = std::fs::read_dir(&drm)
        .map(|dir| {
            dir.filter_map(|e| {
                e.ok()?
                    .file_name()
                    .to_str()?
                    .strip_prefix("card")?
                    .parse()
                    .ok()
            })
            .collect()
        })
        .unwrap_or_default();
    numbers.sort_unstable();

    let text = |path: PathBuf| {
        std::fs::read_to_string(path)
            .ok()
            .map(|s| s.trim().to_string())
    };
    let bytes = |path: PathBuf| {
        text(path)
            .and_then(|s| s.parse::<u64>().ok())
            .filter(|&b| b > 0)
    };
    let mut cards = Vec::new();
    let mut nvidia = false;
    for n in numbers {
        let card = drm.join(format!("card{n}"));
        let device = card.join("device");
        match text(device.join("vendor")).as_deref() {
            Some("0x10de") => nvidia = true,
            Some("0x1002") => {
                let vram = bytes(device.join("mem_info_vram_total"));
                let visible = bytes(device.join("mem_info_vis_vram_total"));
                let Some(total) = vram.max(visible) else {
                    continue;
                };
                let used = bytes(device.join("mem_info_vram_used")).unwrap_or(0);
                cards.push(Card {
                    name: text(device.join("product_name"))
                        .filter(|s| !s.is_empty())
                        .unwrap_or_else(|| format!("AMD GPU (card{n})")),
                    backend: Backend::Amd,
                    total_gb: Some(total as f64 / GB),
                    free_gb: Some(total.saturating_sub(used) as f64 / GB),
                });
            }
            Some("0x8086") => {
                // Only a card with memory of its own says how much; an Intel
                // chip inside the processor shares the RAM.
                let total = bytes(card.join("lmem_total_bytes"));
                let free = total.and_then(|_| bytes(card.join("lmem_avail_bytes")));
                if total.is_none() {
                    notes.push(format!(
                        "Intel graphics (card{n}) gives no memory of its own and is not counted."
                    ));
                }
                cards.push(Card {
                    name: format!("Intel GPU (card{n})"),
                    backend: Backend::Other,
                    total_gb: total.map(|b| b as f64 / GB),
                    free_gb: free.map(|b| b as f64 / GB),
                });
            }
            _ => {}
        }
    }
    (cards, nvidia)
}
