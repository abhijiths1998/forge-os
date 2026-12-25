//! System load for the panel, sampled every 2 s only while a client is
//! subscribed; one 30 s housekeeping tick otherwise.

use std::{
    sync::Arc,
    time::{Duration, Instant},
};

use forge_ipc::SystemStats;

use crate::{
    state::Ctx,
    thermal::{GpuReading, ThermalReader, current_profile},
    util::read_trim,
};

const TICK: Duration = Duration::from_secs(2);
const IDLE_TICK: Duration = Duration::from_secs(30);
/// How long nobody must watch before the GPU is let go.
const RELEASE_AFTER: Duration = Duration::from_secs(60);

#[derive(Clone, Default, PartialEq, Debug)]
pub struct CpuTimes {
    pub total: u64,
    pub idle: u64,
}

/// `cpu` and `cpuN` lines of /proc/stat: (total, per-core).
pub fn parse_stat(text: &str) -> Option<(CpuTimes, Vec<CpuTimes>)> {
    let mut total = None;
    let mut cores = Vec::new();
    for line in text.lines() {
        let mut it = line.split_whitespace();
        let Some(name) = it.next() else { continue };
        if !name.starts_with("cpu") {
            continue;
        }
        let v: Vec<u64> = it.filter_map(|x| x.parse().ok()).collect();
        if v.len() < 5 {
            continue;
        }
        // user nice system idle iowait irq softirq steal
        let t = CpuTimes { total: v.iter().take(8).sum(), idle: v[3] + v[4] };
        if name == "cpu" {
            total = Some(t);
        } else {
            cores.push(t);
        }
    }
    Some((total?, cores))
}

fn pct(a: &CpuTimes, b: &CpuTimes) -> f64 {
    let dt = b.total.saturating_sub(a.total);
    if dt == 0 {
        return 0.0;
    }
    let busy = dt.saturating_sub(b.idle.saturating_sub(a.idle));
    ((busy as f64 / dt as f64) * 1000.0).round() / 10.0
}

/// (used MB, total MB, swap used MB)
pub fn parse_meminfo(text: &str) -> (u32, u32, u32) {
    let kb = |key: &str| -> u64 {
        text.lines().find_map(|l| l.strip_prefix(key)?.trim_start_matches(':').split_whitespace().next()?.parse().ok()).unwrap_or(0)
    };
    let total = kb("MemTotal");
    let avail = kb("MemAvailable");
    let swap = kb("SwapTotal").saturating_sub(kb("SwapFree"));
    ((total.saturating_sub(avail) / 1024) as u32, (total / 1024) as u32, (swap / 1024) as u32)
}

fn cpu_mhz() -> u32 {
    let mut sum = 0u64;
    let mut n = 0u64;
    if let Ok(d) = std::fs::read_dir("/sys/devices/system/cpu/cpufreq") {
        for e in d.flatten().filter(|e| e.file_name().to_string_lossy().starts_with("policy")) {
            if let Some(khz) = read_trim(e.path().join("scaling_cur_freq")).and_then(|s| s.parse::<u64>().ok()) {
                sum += khz / 1000;
                n += 1;
            }
        }
    }
    if n == 0
        && let Ok(t) = std::fs::read_to_string("/proc/cpuinfo")
    {
        for mhz in t.lines().filter_map(|l| l.strip_prefix("cpu MHz")?.split(':').nth(1)?.trim().parse::<f64>().ok()) {
            sum += mhz as u64;
            n += 1;
        }
    }
    sum.checked_div(n).unwrap_or(0) as u32
}

fn read_stat() -> Option<(CpuTimes, Vec<CpuTimes>)> {
    parse_stat(&std::fs::read_to_string("/proc/stat").ok()?)
}

/// Everything but the CPU load needs one read; the load needs two samples.
type Sample = (CpuTimes, Vec<CpuTimes>);

fn build(cpu: Option<(&Sample, &Sample)>, gpu: &GpuReading) -> SystemStats {
    let mem = parse_meminfo(&std::fs::read_to_string("/proc/meminfo").unwrap_or_default());
    let (cpu_percent, per_core) = match cpu {
        Some((a, b)) => (pct(&a.0, &b.0), a.1.iter().zip(&b.1).map(|(x, y)| pct(x, y)).collect()),
        None => (0.0, vec![]),
    };
    SystemStats {
        cpu_percent,
        per_core,
        cpu_mhz: cpu_mhz(),
        mem_used_mb: mem.0,
        mem_total_mb: mem.1,
        swap_used_mb: mem.2,
        gpu_percent: gpu.percent,
        gpu_mem_used_mb: gpu.mem_used_mb,
        gpu_power_w: gpu.power_w,
        uptime_secs: read_trim("/proc/uptime").and_then(|s| s.split('.').next()?.parse().ok()).unwrap_or(0),
        load_1: read_trim("/proc/loadavg").and_then(|s| s.split_whitespace().next()?.parse().ok()).unwrap_or(0.0),
    }
}

pub async fn run(ctx: Arc<Ctx>) {
    ctx.hub.set(|s| &mut s.system, build(None, &GpuReading::default()));
    let mut reader = ThermalReader { sensors: crate::thermal::Sensors::discover(), gpu: crate::thermal::Gpu::new(), profiles: ctx.hub.read(|s| s.thermal.profiles.clone()) };
    let mut sub = ctx.hub.subscribers.subscribe();
    let mut prev: Option<(CpuTimes, Vec<CpuTimes>)> = None;
    let mut unwatched: Option<Instant> = None;
    loop {
        if *sub.borrow() == 0 {
            prev = None;
            // Not at once: a shell that is only reconnecting must not open
            // NVML anew, as each opening leaks a descriptor in the driver.
            if unwatched.get_or_insert_with(Instant::now).elapsed() >= RELEASE_AFTER {
                reader.gpu.release();
            }
            housekeeping(&ctx, &mut reader, &GpuReading::default());
            tokio::select! {
                _ = tokio::time::sleep(IDLE_TICK) => {}
                _ = sub.changed() => {}
            }
            continue;
        }
        unwatched = None;
        let base = match prev.take() {
            Some(p) => p,
            None => {
                let Some(b) = read_stat() else { tokio::time::sleep(TICK).await; continue };
                tokio::time::sleep(Duration::from_millis(500)).await;
                b
            }
        };
        let Some(now) = read_stat() else { continue };
        reader.profiles = ctx.hub.read(|s| s.thermal.profiles.clone());
        let gpu = reader.gpu.read();
        let stats = build(Some((&base, &now)), &gpu);
        ctx.hub.set(|s| &mut s.system, stats);
        housekeeping(&ctx, &mut reader, &gpu);
        crate::brightness::refresh(&ctx, false);
        prev = Some(now);
        tokio::select! {
            _ = tokio::time::sleep(TICK) => {}
            _ = sub.changed() => { if *sub.borrow() == 0 { prev = None; } }
        }
    }
}

/// Temperatures and the thermal profile, on every tick.
fn housekeeping(ctx: &Ctx, reader: &mut ThermalReader, gpu: &GpuReading) {
    if reader.profiles.is_empty() {
        reader.profiles = ctx.hub.read(|s| s.thermal.profiles.clone());
    }
    let t = reader.build(current_profile(), gpu);
    let t = forge_ipc::Thermal { cpu_temp: t.cpu_temp.map(|x| x.round()), gpu_temp: t.gpu_temp.map(|x| x.round()), ..t };
    ctx.hub.set(|s| &mut s.thermal, t);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stat_and_pct() {
        let a = "cpu  100 0 100 700 100 0 0 0 0 0\ncpu0 50 0 50 350 50 0 0 0 0 0\ncpu1 50 0 50 350 50 0 0 0 0 0\nintr 1\n";
        let b = "cpu  200 0 200 750 150 0 0 0 0 0\ncpu0 100 0 100 375 75 0 0 0 0 0\ncpu1 100 0 100 375 75 0 0 0 0 0\n";
        let (ta, ca) = parse_stat(a).unwrap();
        let (tb, cb) = parse_stat(b).unwrap();
        assert_eq!(ca.len(), 2);
        assert_eq!(pct(&ta, &tb), 66.7);
        assert_eq!(pct(&ca[0], &cb[0]), 66.7);
    }

    #[test]
    fn meminfo() {
        let m = "MemTotal: 16384000 kB\nMemFree: 1 kB\nMemAvailable: 8192000 kB\nSwapTotal: 2048000 kB\nSwapFree: 1024000 kB\n";
        assert_eq!(parse_meminfo(m), (8000, 16000, 1000));
    }
}
