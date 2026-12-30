//! Finding the [`Facts`] out: /proc, /sys, a short measure of the processor
//! and the drawing test. Nothing is sent anywhere. All of it is done within
//! five seconds.

use std::{
    fs,
    hint::black_box,
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};

use crate::{Draw, Facts, Gpu, GpuKind, NVIDIA};

pub fn facts() -> Facts {
    let mut gpus = gpus(Path::new("/sys/bus/pci/devices"));
    nvidia_memory(&mut gpus);
    Facts {
        mem_mib: mem_mib(&fs::read_to_string("/proc/meminfo").unwrap_or_default()),
        threads: std::thread::available_parallelism().map_or(1, |n| n.get() as u32),
        cpu_score: cpu_score(),
        gpus,
        draw: draw_test(Duration::from_secs(3)),
    }
}

pub fn mem_mib(meminfo: &str) -> u64 {
    meminfo
        .lines()
        .find_map(|l| l.strip_prefix("MemTotal:"))
        .and_then(|v| v.split_whitespace().next()?.parse::<u64>().ok())
        .map_or(0, |kb| kb / 1024)
}

/// Rounds of the measure's loop in a millisecond, on one thread.
fn rounds_per_ms() -> f64 {
    let mut data = [0f32; 1024];
    let mut hash = 0x9e37_79b9u32;
    let start = Instant::now();
    let mut rounds = 0u32;
    while start.elapsed() < Duration::from_millis(25) {
        for (i, v) in data.iter_mut().enumerate() {
            hash = (hash ^ i as u32).wrapping_mul(0x0100_0193);
            *v = (*v * 0.999 + (hash >> 16) as f32 * 1e-4).sqrt() + 1.0 / (1.0 + *v);
        }
        black_box(&mut data);
        rounds += 1;
    }
    black_box(hash);
    f64::from(rounds) / (start.elapsed().as_secs_f64() * 1000.0)
}

/// The processor's speed on one thread (limits::MIN_CPU says the scale):
/// the best of five short runs, so a busy moment counts for little.
pub fn cpu_score() -> Option<f32> {
    let best = (0..5).map(|_| rounds_per_ms()).fold(0.0, f64::max);
    (best > 0.0).then_some((best * SCORE_PER_ROUND) as f32)
}

/// Makes the scale: about 1000 on a 2024 laptop core (measured on a Ryzen 5
/// 7235HS).
const SCORE_PER_ROUND: f64 = 2.2;

fn hex(path: &Path) -> Option<u64> {
    u64::from_str_radix(fs::read_to_string(path).ok()?.trim().trim_start_matches("0x"), 16).ok()
}

/// The display controllers on the PCI bus. A computer with none (some
/// virtual machines) has an empty list.
pub fn gpus(pci: &Path) -> Vec<Gpu> {
    let Ok(dir) = fs::read_dir(pci) else { return Vec::new() };
    let mut names: Vec<String> = dir.filter_map(|e| e.ok()?.file_name().into_string().ok()).collect();
    names.sort();
    let mut out = Vec::new();
    for name in &names {
        let at = pci.join(name);
        // 0x03....: display controllers.
        if hex(&at.join("class")).is_none_or(|c| c >> 16 != 3) {
            continue;
        }
        let vendor = hex(&at.join("vendor")).unwrap_or(0) as u16;
        let device = hex(&at.join("device")).unwrap_or(0) as u16;
        let driver = fs::read_link(at.join("driver")).ok().and_then(|l| l.file_name()?.to_str().map(str::to_string)).unwrap_or_default();
        let vram = fs::read_to_string(at.join("mem_info_vram_total")).ok().and_then(|v| v.trim().parse::<u64>().ok()).map(|b| b >> 20);
        // An AMD processor's own graphics share its bus with the rest of
        // the processor (vendor 0x1022); a card has only itself there.
        let beside_cpu = name.rsplit_once('.').is_some_and(|(slot, _)| {
            let bus = slot.rsplit_once(':').map_or(slot, |(b, _)| b);
            names.iter().any(|n| n.starts_with(bus) && hex(&pci.join(n).join("vendor")) == Some(0x1022))
        });
        let kind = kind(vendor, name, beside_cpu);
        out.push(Gpu {
            vendor,
            device,
            kind,
            driver,
            // An integrated chip's "video memory" is a share of the RAM.
            vram_mib: vram.filter(|_| kind == GpuKind::Discrete),
            boot: fs::read_to_string(at.join("boot_vga")).is_ok_and(|v| v.trim() == "1"),
        });
    }
    // Some firmware marks none: then the first is the one.
    if !out.iter().any(|g| g.boot) {
        if let Some(g) = out.first_mut() {
            g.boot = true;
        }
    }
    out
}

fn kind(vendor: u16, address: &str, beside_cpu: bool) -> GpuKind {
    match vendor {
        // Intel's own graphics sit on the first bus; its cards behind it.
        0x8086 if address.starts_with("0000:00:") => GpuKind::Integrated,
        0x1002 if beside_cpu => GpuKind::Integrated,
        NVIDIA | 0x8086 | 0x1002 => GpuKind::Discrete,
        // virtio, VMware, VirtualBox, QEMU, QXL, Cirrus, Hyper-V.
        0x1af4 | 0x15ad | 0x80ee | 0x1234 | 0x1b36 | 0x1013 | 0x1414 => GpuKind::Virtual,
        _ => GpuKind::Integrated,
    }
}

/// A command's output, or nothing if it takes longer than `limit`.
fn output_within(mut cmd: Command, limit: Duration) -> Option<String> {
    let mut child = cmd.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
    let start = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(status)) if status.success() => break,
            Ok(None) if start.elapsed() < limit => std::thread::sleep(Duration::from_millis(10)),
            // Killed, not waited for: one stuck in a driver can't be.
            _ => {
                let _ = child.kill();
                let _ = child.try_wait();
                return None;
            }
        }
    }
    let mut out = String::new();
    std::io::Read::read_to_string(&mut child.stdout.take()?, &mut out).ok()?;
    Some(out)
}

/// NVIDIA's driver doesn't say video memory in /sys.
fn nvidia_memory(gpus: &mut [Gpu]) {
    if !gpus.iter().any(|g| g.driver == "nvidia") {
        return;
    }
    let mut cmd = Command::new("nvidia-smi");
    cmd.args(["--query-gpu=pci.device_id,memory.total", "--format=csv,noheader,nounits"]);
    if let Some(out) = output_within(cmd, Duration::from_millis(1200)) {
        for (device, mib) in nvidia_lines(&out) {
            gpus.iter_mut().filter(|g| g.vendor == NVIDIA && g.device == device).for_each(|g| g.vram_mib = Some(mib));
        }
    }
}

/// "0x25A210DE, 4096" → (0x25a2, 4096).
pub fn nvidia_lines(out: &str) -> Vec<(u16, u64)> {
    out.lines()
        .filter_map(|l| {
            let (id, mib) = l.split_once(',')?;
            let id = u32::from_str_radix(id.trim().trim_start_matches("0x"), 16).ok()?;
            Some(((id >> 16) as u16, mib.trim().parse().ok()?))
        })
        .collect()
}

/// The drawing test in a process of its own, so that a driver that crashes
/// or hangs only loses the test.
pub fn draw_test(limit: Duration) -> Option<Draw> {
    let mut cmd = Command::new(std::env::current_exe().ok()?);
    cmd.arg("draw-test");
    serde_json::from_str(&output_within(cmd, limit)?).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn memory_from_meminfo() {
        assert_eq!(mem_mib("MemTotal:        3896420 kB\nMemFree: 1 kB\n"), 3805);
        assert_eq!(mem_mib(""), 0);
    }

    #[test]
    fn nvidia_smi_lines() {
        assert_eq!(nvidia_lines("0x25A210DE, 4096\nrubbish\n"), [(0x25a2, 4096)]);
    }

    #[test]
    fn graphics_from_a_made_up_bus() {
        let dir = std::env::temp_dir().join(format!("forge-tier-pci-{}", std::process::id()));
        let dev = |name: &str, class: &str, vendor: &str, boot: &str| {
            let at = dir.join(name);
            fs::create_dir_all(&at).unwrap();
            fs::write(at.join("class"), class).unwrap();
            fs::write(at.join("vendor"), vendor).unwrap();
            fs::write(at.join("device"), "0x1234").unwrap();
            fs::write(at.join("boot_vga"), boot).unwrap();
        };
        // An AMD processor's graphics beside its other parts, and a card.
        dev("0000:05:00.0", "0x030000", "0x1002", "1");
        dev("0000:05:00.2", "0x108000", "0x1022", "0");
        dev("0000:01:00.0", "0x030200", "0x1002", "0");
        dev("0000:00:02.0", "0x030000", "0x8086", "0");
        let found = gpus(&dir);
        fs::remove_dir_all(&dir).unwrap();
        let kinds: Vec<_> = found.iter().map(|g| (g.vendor, g.kind, g.boot)).collect();
        assert_eq!(kinds, [(0x8086, GpuKind::Integrated, false), (0x1002, GpuKind::Discrete, false), (0x1002, GpuKind::Integrated, true)]);
    }
}
