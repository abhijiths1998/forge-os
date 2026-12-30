//! Which of the four tiers a computer is (docs/FORGE-2.1.md, "Four tiers of
//! computer"). [`decide`] is a pure function of the [`Facts`]; `probe` finds
//! them out, `draw` times the graphics, `apply` acts on a choice.

pub mod apply;
pub mod draw;
pub mod installer;
pub mod probe;

use serde::{Deserialize, Serialize};

/// The thresholds, all of them.
pub mod limits {
    /// Under this much memory: tier 1. A 4 GB computer reports about 3700
    /// MiB, a 6 GB one about 5700.
    pub const MIN_MEM_MIB: u64 = 5500;
    /// Under this many threads: tier 1 (the old dual cores without them).
    pub const MIN_THREADS: u32 = 4;
    /// Under this one-thread speed (`probe::cpu_score`): tier 1. A 2024
    /// laptop core scores about 1000, a 2012 mobile dual core about 400,
    /// an Atom under 250.
    pub const MIN_CPU: f32 = 350.0;
    /// Memory for tier 3 (8 GB reports about 7600).
    pub const FULL_MEM_MIB: u64 = 7000;
    /// A graphics card with less memory than this isn't tier 3. Unknown
    /// memory is not held against it.
    pub const FULL_VRAM_MIB: u64 = 3500;
    /// NVIDIA device ids from here on are Turing or newer: the cards the
    /// shipped driver (nvidia-open) runs. Older ones draw on nouveau.
    pub const NVIDIA_MODERN_ID: u16 = 0x1e00;
    /// Tier 4: all of these.
    pub const MONSTER_MEM_MIB: u64 = 30_000;
    pub const MONSTER_THREADS: u32 = 16;
    pub const MONSTER_CPU: f32 = 800.0;
    pub const MONSTER_VRAM_MIB: u64 = 10_000;
    /// The drawing test's time for one 1280x720 pass (`draw`): up to this,
    /// liquid glass is comfortable.
    pub const LIQUID_DRAW_MS: f32 = 5.0;
    /// Slower than this even the frosted look is too much: plain colour.
    pub const PLAIN_DRAW_MS: f32 = 250.0;
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum GpuKind {
    Integrated,
    Discrete,
    Virtual,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Gpu {
    /// PCI ids.
    pub vendor: u16,
    pub device: u16,
    pub kind: GpuKind,
    /// The kernel driver bound now; empty: none.
    pub driver: String,
    pub vram_mib: Option<u64>,
    /// The one the firmware lit, which the desktop draws on.
    pub boot: bool,
}

pub const NVIDIA: u16 = 0x10de;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Draw {
    pub renderer: String,
    /// llvmpipe and friends: the processor does the drawing.
    pub software: bool,
    /// One 1280x720 pass of the test shader.
    pub ms: f32,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Facts {
    pub mem_mib: u64,
    pub threads: u32,
    /// None: the measure failed.
    pub cpu_score: Option<f32>,
    pub gpus: Vec<Gpu>,
    /// None: the test crashed, hung or could not run.
    pub draw: Option<Draw>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Look {
    Liquid,
    Frosted,
    Plain,
}

impl Look {
    pub fn name(self) -> &'static str {
        match self {
            Look::Liquid => "liquid",
            Look::Frosted => "frosted",
            Look::Plain => "plain",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Decision {
    pub tier: u8,
    pub look: Look,
    /// Liquid glass would draw comfortably, so it may be offered with a
    /// frosted tier.
    pub can_liquid: bool,
    /// In plain words, for the person.
    pub reasons: Vec<String>,
}

/// A card judged by what it is, not by today's driver: on the setup medium
/// its driver may not be the final one.
fn strong_card(g: &Gpu) -> bool {
    g.kind == GpuKind::Discrete
        // The old `radeon` driver is left to cards from before 2012, and it
        // doesn't say how much memory they have.
        && g.driver != "radeon"
        && g.vram_mib.is_none_or(|v| v >= limits::FULL_VRAM_MIB)
        && (g.vendor != NVIDIA || g.device >= limits::NVIDIA_MODERN_ID)
}

pub fn decide(f: &Facts) -> Decision {
    use limits::*;
    let mut why = Vec::new();
    let gib = (f.mem_mib as f32 / 1024.0).round() as u64;
    why.push(format!("{gib} GB of memory, {} processor threads.", f.threads));

    // The drawing test says nothing about a card whose own driver isn't
    // running: judge that one by the card.
    let driverless = f.gpus.iter().any(|g| g.vendor == NVIDIA && g.boot && g.driver != "nvidia" && strong_card(g));
    let draw = f.draw.as_ref().filter(|_| !driverless);

    let mut weak = false;
    if f.mem_mib < MIN_MEM_MIB {
        weak = true;
        why.push("That is little memory.".into());
    }
    if f.threads < MIN_THREADS {
        weak = true;
        why.push("The processor has few cores.".into());
    }
    match f.cpu_score {
        None => {
            weak = true;
            why.push("The processor's speed could not be measured, so the lighter choice is proposed.".into());
        }
        Some(s) if s < MIN_CPU => {
            weak = true;
            why.push("The processor is slow by today's measure.".into());
        }
        Some(_) => {}
    }

    let card = f.gpus.iter().find(|g| strong_card(g));
    let mut tier: u8 = if weak {
        1
    } else if card.is_some() && f.mem_mib >= FULL_MEM_MIB {
        let c = card.unwrap();
        let monster = f.mem_mib >= MONSTER_MEM_MIB
            && f.threads >= MONSTER_THREADS
            && f.cpu_score.is_some_and(|s| s >= MONSTER_CPU)
            && c.vram_mib.is_some_and(|v| v >= MONSTER_VRAM_MIB);
        why.push("It has a graphics card of its own.".into());
        if monster {
            why.push("Memory, processor and graphics card are far above what the desktop needs.".into());
            4
        } else {
            3
        }
    } else {
        why.push(match card {
            Some(_) => "It has a graphics card, but not the memory to go with it.",
            None if f.gpus.iter().any(|g| g.kind == GpuKind::Discrete) => "Its graphics card is too old or small for the driver this system ships.",
            None if f.gpus.iter().any(|g| g.kind == GpuKind::Virtual) => "This is a virtual machine.",
            None => "It has no graphics card of its own.",
        }
        .into());
        2
    };

    // What the drawing test says about the GPU that draws the desktop.
    let comfortable = draw.is_some_and(|d| !d.software && d.ms <= LIQUID_DRAW_MS);
    let mut look = if tier >= 3 { Look::Liquid } else { Look::Frosted };
    match draw {
        None if !driverless => {
            tier = tier.saturating_sub(if tier == 4 { 2 } else { 1 }).max(1);
            look = Look::Frosted;
            why.push("The drawing test could not run, so the lighter choice is proposed.".into());
        }
        None => why.push("The graphics card's driver is not running yet, so it is judged by the card.".into()),
        Some(d) => {
            if d.software {
                why.push("The graphics have no working driver: the processor does the drawing.".into());
            }
            if d.ms > PLAIN_DRAW_MS {
                look = Look::Plain;
                why.push("Drawing is very slow, so plain colours are proposed.".into());
            } else if look == Look::Liquid && !comfortable {
                look = Look::Frosted;
                why.push("The graphics that draw the screen are too slow for liquid glass.".into());
            }
        }
    }
    let can_liquid = comfortable;
    if can_liquid && look == Look::Frosted {
        why.push("Its graphics could draw liquid glass if you prefer it.".into());
    }
    Decision { tier, look, can_liquid, reasons: why }
}

#[cfg(test)]
mod tests;
