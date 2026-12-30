//! Made-up computers.

use super::*;

const INTEL: u16 = 0x8086;
const AMD: u16 = 0x1002;

fn gpu(vendor: u16, device: u16, kind: GpuKind, driver: &str, vram: Option<u64>, boot: bool) -> Gpu {
    Gpu { vendor, device, kind, driver: driver.into(), vram_mib: vram, boot }
}
fn igpu() -> Gpu {
    gpu(INTEL, 0x1916, GpuKind::Integrated, "i915", None, true)
}
fn drawn(ms: f32) -> Option<Draw> {
    Some(Draw { renderer: "test".into(), software: false, ms })
}
fn soft(ms: f32) -> Option<Draw> {
    Some(Draw { renderer: "llvmpipe".into(), software: true, ms })
}
fn pc(mem_gb: u64, threads: u32, cpu: f32, gpus: Vec<Gpu>, draw: Option<Draw>) -> Facts {
    // A little is taken by the firmware and the graphics.
    Facts { mem_mib: mem_gb * 950, threads, cpu_score: Some(cpu), gpus, draw }
}
#[track_caller]
fn is(f: Facts, tier: u8, look: Look) -> Decision {
    let d = decide(&f);
    assert_eq!((d.tier, d.look), (tier, look), "{:?}", d.reasons);
    assert!(!d.reasons.is_empty());
    d
}

#[test]
fn a_2012_dual_core_with_4_gb() {
    is(pc(4, 4, 420.0, vec![gpu(INTEL, 0x0166, GpuKind::Integrated, "i915", None, true)], drawn(9.0)), 1, Look::Frosted);
}
#[test]
fn a_2016_i5_with_intel_graphics() {
    let d = is(pc(8, 4, 650.0, vec![igpu()], drawn(3.5)), 2, Look::Frosted);
    assert!(d.can_liquid);
}
#[test]
fn a_ryzen_apu_laptop() {
    let apu = gpu(AMD, 0x1638, GpuKind::Integrated, "amdgpu", Some(512), true);
    assert!(is(pc(16, 12, 850.0, vec![apu], drawn(1.8)), 2, Look::Frosted).can_liquid);
}
#[test]
fn a_virtual_machine() {
    let v = gpu(0x1af4, 0x1050, GpuKind::Virtual, "virtio-pci", None, true);
    let d = is(pc(8, 4, 800.0, vec![v], soft(40.0)), 2, Look::Frosted);
    assert!(!d.can_liquid);
}
#[test]
fn a_very_slow_virtual_machine() {
    let v = gpu(0x1234, 0x1111, GpuKind::Virtual, "bochs-drm", None, true);
    is(pc(4, 2, 300.0, vec![v], soft(400.0)), 1, Look::Plain);
}
#[test]
fn no_driver_at_all() {
    let none = gpu(INTEL, 0x46a6, GpuKind::Integrated, "", None, true);
    is(pc(16, 12, 900.0, vec![none], soft(30.0)), 2, Look::Frosted);
}
#[test]
fn nvidia_before_its_driver_runs() {
    // Setup medium: nouveau or nothing, and a test that says nothing good.
    for (driver, draw) in [("nouveau", soft(60.0)), ("", None)] {
        let card = gpu(NVIDIA, 0x2504, GpuKind::Discrete, driver, None, true);
        is(pc(16, 12, 900.0, vec![card], draw), 3, Look::Liquid);
    }
}
#[test]
fn an_old_nvidia_card() {
    let card = gpu(NVIDIA, 0x13c2, GpuKind::Discrete, "nouveau", None, true);
    is(pc(16, 8, 700.0, vec![card], drawn(20.0)), 2, Look::Frosted);
}
#[test]
fn a_hybrid_laptop() {
    let card = gpu(NVIDIA, 0x28e0, GpuKind::Discrete, "nvidia", Some(8188), false);
    is(pc(16, 16, 1000.0, vec![igpu(), card], drawn(2.5)), 3, Look::Liquid);
}
#[test]
fn a_hybrid_laptop_whose_drawing_chip_is_slow() {
    let card = gpu(NVIDIA, 0x1f95, GpuKind::Discrete, "nvidia", Some(4096), false);
    is(pc(16, 8, 700.0, vec![igpu(), card], drawn(8.0)), 3, Look::Frosted);
}
#[test]
fn a_big_desktop() {
    let card = gpu(NVIDIA, 0x2684, GpuKind::Discrete, "nvidia", Some(24564), true);
    is(pc(64, 32, 1300.0, vec![card], drawn(0.2)), 4, Look::Liquid);
}
#[test]
fn a_big_amd_desktop() {
    let card = gpu(AMD, 0x73df, GpuKind::Discrete, "amdgpu", Some(12272), true);
    is(pc(32, 16, 1100.0, vec![card], drawn(0.4)), 4, Look::Liquid);
}
#[test]
fn much_memory_but_no_card() {
    is(pc(64, 32, 1100.0, vec![igpu()], drawn(2.0)), 2, Look::Frosted);
}
#[test]
fn a_gaming_laptop() {
    let card = gpu(NVIDIA, 0x25a2, GpuKind::Discrete, "nvidia", Some(4096), true);
    is(pc(16, 8, 950.0, vec![card], drawn(0.5)), 3, Look::Liquid);
}
#[test]
fn an_arc_card() {
    let card = gpu(INTEL, 0x56a0, GpuKind::Discrete, "i915", None, true);
    is(pc(16, 12, 900.0, vec![card], drawn(0.8)), 3, Look::Liquid);
}
#[test]
fn a_small_card() {
    let card = gpu(AMD, 0x699f, GpuKind::Discrete, "amdgpu", Some(2048), true);
    is(pc(16, 8, 700.0, vec![card], drawn(2.0)), 2, Look::Frosted);
}
#[test]
fn six_gb_and_four_threads_are_enough() {
    is(pc(6, 4, 500.0, vec![igpu()], drawn(6.0)), 2, Look::Frosted);
}
#[test]
fn enough_memory_but_two_threads() {
    is(pc(8, 2, 600.0, vec![igpu()], drawn(4.0)), 1, Look::Frosted);
}
#[test]
fn a_slow_processor() {
    is(pc(8, 4, 220.0, vec![igpu()], drawn(6.0)), 1, Look::Frosted);
}
#[test]
fn a_processor_that_could_not_be_measured() {
    let mut f = pc(16, 8, 0.0, vec![igpu()], drawn(2.0));
    f.cpu_score = None;
    is(f, 1, Look::Frosted);
}
#[test]
fn a_drawing_test_that_failed_gives_the_lower_tier() {
    let card = gpu(NVIDIA, 0x2504, GpuKind::Discrete, "nvidia", Some(12288), true);
    is(pc(64, 32, 1200.0, vec![card.clone()], None), 2, Look::Frosted);
    is(pc(16, 12, 900.0, vec![card], None), 2, Look::Frosted);
    is(pc(16, 12, 900.0, vec![igpu()], None), 1, Look::Frosted);
}
#[test]
fn nothing_known_at_all() {
    is(Facts::default(), 1, Look::Frosted);
}

#[test]
fn an_old_radeon_with_2_gb() {
    let card = gpu(AMD, 0x683f, GpuKind::Discrete, "amdgpu", Some(2048), true);
    let d = is(pc(8, 4, 600.0, vec![card], drawn(4.0)), 2, Look::Frosted);
    assert!(d.reasons.iter().any(|r| r.contains("too old or small")), "{:?}", d.reasons);
}
#[test]
fn a_radeon_on_the_old_driver_does_not_count_as_strong() {
    // HD 5000 and 6000 cards: the driver tells no memory size.
    let card = gpu(AMD, 0x68f9, GpuKind::Discrete, "radeon", None, true);
    is(pc(16, 8, 700.0, vec![card], drawn(4.0)), 2, Look::Frosted);
}
#[test]
fn a_radeon_card_of_4_gb_or_more_gets_everything() {
    let card = gpu(AMD, 0x67df, GpuKind::Discrete, "amdgpu", Some(8192), true);
    is(pc(16, 8, 700.0, vec![card], drawn(0.9)), 3, Look::Liquid);
}
#[test]
fn a_small_intel_card() {
    // Arc A310: the video memory is not read for Intel, so it is not held
    // against the card; the drawing test still picks the glass.
    let card = gpu(INTEL, 0x56a6, GpuKind::Discrete, "i915", None, true);
    is(pc(16, 8, 700.0, vec![card.clone()], drawn(1.5)), 3, Look::Liquid);
    is(pc(16, 8, 700.0, vec![card], drawn(9.0)), 3, Look::Frosted);
}
#[test]
fn a_hybrid_laptop_with_a_radeon_where_the_integrated_gpu_draws() {
    let card = gpu(AMD, 0x73ff, GpuKind::Discrete, "amdgpu", Some(8176), false);
    is(pc(16, 12, 900.0, vec![igpu(), card.clone()], drawn(3.0)), 3, Look::Liquid);
    is(pc(16, 12, 900.0, vec![igpu(), card], drawn(12.0)), 3, Look::Frosted);
}
#[test]
fn a_hybrid_laptop_with_a_small_radeon() {
    let card = gpu(AMD, 0x6901, GpuKind::Discrete, "amdgpu", Some(2048), false);
    assert!(is(pc(8, 4, 600.0, vec![igpu(), card], drawn(3.0)), 2, Look::Frosted).can_liquid);
}
#[test]
fn a_strong_amd_card_whose_drawing_test_fails() {
    let card = gpu(AMD, 0x744c, GpuKind::Discrete, "amdgpu", Some(20480), true);
    let d = is(pc(64, 32, 1300.0, vec![card.clone()], None), 2, Look::Frosted);
    assert!(!d.can_liquid);
    assert!(d.reasons.iter().any(|r| r.contains("could not run")));
    is(pc(16, 12, 900.0, vec![card], None), 2, Look::Frosted);
}

#[test]
fn no_tier_leaves_out_what_a_computer_needs() {
    let image = include_str!("../../../profile/packages.x86_64");
    let lists: apply::Lists = serde_json::from_str(include_str!("../../../packages/forge-groups/tiers.json")).unwrap();
    for name in ["prospector", "rekindle", "bloomery", "networkmanager", "pipewire", "cups", "polkit", "linux-firmware", "hearth"] {
        for tier in 1..=4 {
            assert!(!lists.left_out(tier).contains(&name), "tier {tier} would remove {name}");
        }
    }
    // The browser a light computer keeps is in the image.
    assert!(image.lines().any(|l| l.trim() == "prospector"));
}

#[test]
fn the_installer_is_built_with_the_module_the_tier_page_needs() {
    // The AUR build skips packagechooser; Calamares then refuses to start.
    let settings = include_str!("../../../profile/airootfs/etc/calamares/settings.conf");
    assert!(settings.contains("module: packagechooser"));
    let build = include_str!("../../../build/Containerfile");
    assert!(build.contains("/^ *packagechooser$/d"));
}

#[test]
fn monster_mode_is_not_in_a_circle_at_start_up() {
    // power-profiles-daemon starts after multi-user.target: a unit that
    // target wants and that waits for the daemon is dropped by systemd.
    let unit = include_str!("../data/forge-tier-monster.service");
    assert!(unit.contains("After=power-profiles-daemon.service"));
    assert!(unit.contains("\nWantedBy=graphical.target"));
    assert!(!unit.contains("WantedBy=multi-user.target"));
}
