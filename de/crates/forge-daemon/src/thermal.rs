//! Forge Thermal: profile and limits through the `forge-thermal` tool,
//! temperatures from hwmon, GPU numbers from NVML (only while the GPU is awake).

use std::path::{Path, PathBuf};

use forge_ipc::{OsdKind, Thermal};

use crate::{
    state::Ctx,
    util::{read_trim, run_tool, runtime_forge_dir},
};

const CONF: &str = "/etc/forge-thermal";
const DEFAULT_PROFILE: &str = "balanced";

pub fn valid_name(s: &str) -> bool {
    let mut c = s.chars();
    s.len() <= 32 && c.next().is_some_and(|f| f.is_ascii_lowercase() || f.is_ascii_digit()) && c.all(|x| x.is_ascii_lowercase() || x.is_ascii_digit() || x == '-')
}

/// The saved profile (`/etc/forge-thermal/current`), as forge-thermal sees it.
pub fn current_profile() -> String {
    match read_trim(format!("{CONF}/current")) {
        Some(p) if valid_name(&p) && Path::new(&format!("{CONF}/profiles/{p}.conf")).exists() => p,
        _ => DEFAULT_PROFILE.into(),
    }
}

pub fn held_by_game() -> bool {
    runtime_forge_dir().join("thermal-held-by-game").exists()
}

fn firmware_limits() -> bool {
    std::fs::read_dir("/sys/class/firmware-attributes")
        .map(|d| d.flatten().any(|e| e.file_name().to_string_lossy().starts_with("lenovo-wmi-other-") && e.path().join("attributes").is_dir()))
        .unwrap_or(false)
}

/// Profile names from `forge-thermal list` (those needing firmware limits
/// only where the firmware takes them).
pub async fn load_profiles(tool: &Path) -> Vec<String> {
    let fw = firmware_limits();
    let out = run_tool(tool, &["list"]).await.unwrap_or_default();
    out.lines()
        .filter(|l| !l.trim().is_empty())
        .filter_map(|l| {
            let f: Vec<&str> = l.split('\t').collect();
            let needs_fw = f.get(5).is_some_and(|x| x.contains("_LIMIT=") || x.contains("_W="));
            (fw || !needs_fw).then(|| f[0].to_string())
        })
        .collect()
}

/// Sensor files found once at start-up.
pub struct Sensors {
    cpu: Option<PathBuf>,
    amd_gpu: Option<PathBuf>,
    fans: Vec<PathBuf>,
}

impl Sensors {
    pub fn discover() -> Sensors {
        let mut cpu: Option<(u8, PathBuf)> = None;
        let mut amd_gpu = None;
        let mut fans = Vec::new();
        let mut hw: Vec<PathBuf> = std::fs::read_dir("/sys/class/hwmon").map(|d| d.flatten().map(|e| e.path()).collect()).unwrap_or_default();
        hw.sort();
        for h in hw {
            let name = read_trim(h.join("name")).unwrap_or_default();
            // Prefer the CPU package sensor; ACPI thermal zone is the fallback.
            let pick = |prefer: &[&str]| -> PathBuf {
                (1..=16)
                    .filter_map(|i| {
                        let label = read_trim(h.join(format!("temp{i}_label")))?;
                        prefer.contains(&label.as_str()).then(|| h.join(format!("temp{i}_input")))
                    })
                    .next()
                    .unwrap_or_else(|| h.join("temp1_input"))
            };
            let rank = match name.as_str() {
                "k10temp" | "zenpower" => Some((0, pick(&["Tctl", "Tdie"]))),
                "coretemp" => Some((0, pick(&["Package id 0"]))),
                "acpitz" => Some((1, h.join("temp1_input"))),
                _ => None,
            };
            if let Some((r, p)) = rank
                && p.exists()
                && cpu.as_ref().is_none_or(|(cr, _)| r < *cr)
            {
                cpu = Some((r, p));
            }
            if name == "amdgpu" && h.join("temp1_input").exists() {
                amd_gpu = Some(h.join("temp1_input"));
            }
            for i in 1..=8 {
                let f = h.join(format!("fan{i}_input"));
                if f.exists() {
                    fans.push(f);
                }
            }
        }
        Sensors { cpu: cpu.map(|c| c.1), amd_gpu, fans }
    }

    pub fn cpu_temp(&self) -> Option<f64> {
        read_milli(self.cpu.as_deref()?)
    }

    pub fn amd_gpu_temp(&self) -> Option<f64> {
        read_milli(self.amd_gpu.as_deref()?)
    }

    pub fn fans_rpm(&self) -> Vec<u32> {
        self.fans.iter().filter_map(|f| read_trim(f)?.parse().ok()).collect()
    }
}

fn read_milli(p: &Path) -> Option<f64> {
    Some(read_trim(p)?.parse::<f64>().ok()? / 1000.0)
}

/// Reads the NVIDIA GPU through NVML, but never wakes a sleeping GPU:
/// on a hybrid laptop that would cost battery for a panel readout.
pub struct Gpu {
    pci: Option<PathBuf>,
    nvml: Option<nvml_wrapper::Nvml>,
    failed: bool,
}

#[derive(Default, Clone, Copy)]
pub struct GpuReading {
    pub temp: Option<f64>,
    pub percent: Option<u32>,
    pub mem_used_mb: Option<u32>,
    pub power_w: Option<f64>,
}

impl Gpu {
    pub fn new() -> Gpu {
        let pci = std::fs::read_dir("/sys/bus/pci/devices").ok().and_then(|d| {
            d.flatten().map(|e| e.path()).find(|p| read_trim(p.join("vendor")).as_deref() == Some("0x10de") && read_trim(p.join("class")).is_some_and(|c| c.starts_with("0x03")))
        });
        Gpu { pci, nvml: None, failed: false }
    }

    fn awake(&self) -> bool {
        self.pci.as_ref().is_some_and(|p| read_trim(p.join("power/runtime_status")).as_deref() != Some("suspended"))
    }

    pub fn read(&mut self) -> GpuReading {
        if self.failed || !self.awake() {
            return GpuReading::default();
        }
        if self.nvml.is_none() {
            match nvml_wrapper::Nvml::init() {
                Ok(n) => self.nvml = Some(n),
                Err(e) => {
                    tracing::info!("NVML unavailable: {e}");
                    self.failed = true;
                    return GpuReading::default();
                }
            }
        }
        let Some(dev) = self.nvml.as_ref().and_then(|n| n.device_by_index(0).ok()) else { return GpuReading::default() };
        GpuReading {
            temp: dev.temperature(nvml_wrapper::enum_wrappers::device::TemperatureSensor::Gpu).ok().map(f64::from),
            percent: dev.utilization_rates().ok().map(|u| u.gpu),
            mem_used_mb: dev.memory_info().ok().map(|m| (m.used / 1024 / 1024) as u32),
            power_w: dev.power_usage().ok().map(|mw| mw as f64 / 1000.0),
        }
    }

    /// Drop the NVML handle (and its memory) when nobody is watching.
    pub fn release(&mut self) {
        self.nvml = None;
    }
}

pub struct ThermalReader {
    pub sensors: Sensors,
    pub gpu: Gpu,
    pub profiles: Vec<String>,
}

impl ThermalReader {
    pub fn build(&self, profile: String, gpu: &GpuReading) -> Thermal {
        Thermal {
            available: !self.profiles.is_empty(),
            profile,
            profiles: self.profiles.clone(),
            cpu_temp: self.sensors.cpu_temp(),
            gpu_temp: gpu.temp.or_else(|| self.sensors.amd_gpu_temp()),
            fans_rpm: self.sensors.fans_rpm(),
            held_by_game: held_by_game(),
        }
    }
}

impl Ctx {
    pub async fn set_thermal_profile(&self, profile: &str) -> Result<(), String> {
        let tool = self.thermal_tool.clone().ok_or("forge-thermal is not installed")?;
        let known = self.hub.read(|s| s.thermal.profiles.clone());
        if !known.iter().any(|p| p == profile) {
            return Err(format!("thermal is {}", known.join(", ")));
        }
        let pkexec = crate::util::find_tool("pkexec").ok_or("pkexec is missing")?;
        run_tool(&pkexec, &[tool.to_str().unwrap_or("forge-thermal"), "apply", profile]).await?;
        self.hub.modify(|s| s.thermal.profile = profile.to_string());
        self.hub.osd(OsdKind::Thermal, 0, false, profile);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        assert!(valid_name("balanced"));
        assert!(valid_name("a-b-1"));
        assert!(!valid_name("-x"));
        assert!(!valid_name("Up"));
        assert!(!valid_name(""));
    }
}
