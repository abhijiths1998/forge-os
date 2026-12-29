//! How far an update is: one list of steps with weights, used by the user's
//! side while the update is made ready and by root at the restart, so that the
//! page and the restart screen say the same. Nothing here may fail an update:
//! what cannot be read counts as nothing.

use crate::sys::{Sys, write_atomic};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// What root keeps of earlier builds: driver name to compiled files.
pub const BUILDS: &str = "var/lib/rekindle/builds.json";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Step {
    Download,
    Check,
    Trial,
    Prepare,
    Install,
    Build,
    Images,
    Finish,
}

impl Step {
    /// About how long it takes beside the others.
    fn weight(self) -> f64 {
        match self {
            Step::Download => 20.0,
            Step::Check => 5.0,
            Step::Trial => 25.0,
            Step::Prepare => 5.0,
            Step::Install => 20.0,
            Step::Build => 15.0,
            Step::Images => 7.0,
            Step::Finish => 3.0,
        }
    }

    /// `graphics`: the driver being built is the graphics card's.
    pub fn sentence(self, graphics: bool) -> &'static str {
        match self {
            Step::Download => "Downloading the update",
            Step::Check => "Checking the download",
            Step::Trial if graphics => "Trying the graphics driver with the new kernel",
            Step::Trial => "Trying the drivers with the new kernel",
            Step::Prepare => "Getting ready to install",
            Step::Install => "Installing the new version",
            Step::Build if graphics => "Building the graphics driver for the new kernel",
            Step::Build => "Building drivers for the new kernel",
            Step::Images => "Making the start-up images",
            Step::Finish => "Finishing",
        }
    }

    pub fn long(self) -> bool {
        matches!(self, Step::Trial | Step::Install | Step::Build | Step::Images)
    }
}

/// Where a step stands in the whole.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct At {
    /// 0 to 99; 100 only from [`Model::done`].
    pub percent: u8,
    pub step: u8,
    pub of: u8,
}

#[derive(Clone, Debug, PartialEq, Default)]
pub struct Model {
    /// Applications alone are installed without a restart.
    restart: bool,
    /// Drivers are built on this computer.
    drivers: bool,
    reached: f64,
    step: u8,
}

impl Model {
    pub fn new(restart: bool, drivers: bool) -> Model {
        Model { restart, drivers, reached: 0.0, step: 0 }
    }

    fn steps(&self) -> Vec<Step> {
        use Step::*;
        if !self.restart {
            return vec![Download, Check, Install, Finish];
        }
        [Download, Check, Trial, Prepare, Install, Build, Images, Finish]
            .into_iter()
            .filter(|s| self.drivers || !matches!(s, Trial | Build))
            .collect()
    }

    /// `fraction` of `step` is done. Neither the number nor the step goes back:
    /// pacman's hooks do not come in the order of the list.
    pub fn at(&mut self, step: Step, fraction: f64) -> At {
        let steps = self.steps();
        let total: f64 = steps.iter().map(|s| s.weight()).sum();
        if let Some(i) = steps.iter().position(|s| *s == step) {
            let before: f64 = steps[..i].iter().map(|s| s.weight()).sum();
            let fraction = if fraction.is_finite() { fraction.clamp(0.0, 1.0) } else { 0.0 };
            self.reached = self.reached.max((before + step.weight() * fraction) / total);
            self.step = self.step.max(i as u8 + 1);
        }
        At { percent: (self.reached * 100.0).min(99.0) as u8, step: self.step, of: steps.len() as u8 }
    }

    pub fn done(&mut self) -> At {
        self.reached = 1.0;
        let of = self.steps().len() as u8;
        self.step = of;
        At { percent: 100, step: of, of }
    }
}

/// The share of a build that is done when `done` files of an expected
/// `expected` are compiled. Past nine tenths it slows down and never arrives:
/// only the end of the build says that it is over.
pub fn part(done: u64, expected: u64) -> f64 {
    let x = done as f64 / expected.max(1) as f64;
    if x <= 0.9 { x } else { 0.9 + 0.09 * (1.0 - (-(x - 0.9) / 0.3).exp()) }
}

/// Whether dkms builds anything on this computer.
pub fn has_drivers(sys: &Sys) -> bool {
    std::fs::read_dir(sys.path("var/lib/dkms")).into_iter().flatten().flatten().any(|e| e.path().is_dir())
}

fn stored(sys: &Sys) -> BTreeMap<String, u64> {
    std::fs::read(sys.path(BUILDS)).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

/// How many files a build of this driver compiles: as last time, else a guess.
pub fn expected(sys: &Sys, driver: &str) -> u64 {
    match stored(sys).get(driver) {
        Some(n) if *n >= 10 => *n,
        _ if driver.starts_with("nvidia") => 1500,
        _ => 100,
    }
}

/// The compile and link steps in what make has said.
fn compiled(log: &Path) -> Option<(u64, String)> {
    use std::io::Read;
    let mut data = Vec::new();
    std::fs::File::open(log).ok()?.take(8 << 20).read_to_end(&mut data).ok()?;
    let text = String::from_utf8_lossy(&data);
    let count = text.lines().filter(|l| l.split_whitespace().any(|w| matches!(w, "CC" | "LD" | "AR"))).count();
    let head = text.lines().next().unwrap_or_default().to_string();
    Some((count as u64, head))
}

fn folders(dir: &Path) -> Vec<PathBuf> {
    std::fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.is_dir() && !p.is_symlink()).collect()
}

/// Written since `since`: what a build that failed earlier left is not counted.
fn new_since(file: &Path, since: SystemTime) -> bool {
    // File times come from a coarser clock than `SystemTime::now`.
    let since = since - std::time::Duration::from_secs(1);
    file.metadata().and_then(|m| m.modified()).is_ok_and(|t| t >= since)
}

/// Follows dkms's builds in one of its trees. make's output does not come
/// through dkms: it goes to `<tree>/<driver>/<version>/build/make.log`.
pub struct Builds {
    tree: PathBuf,
    since: SystemTime,
    /// The build going on: what names it, its driver, its count.
    now: Option<(String, String, u64)>,
    finished: u32,
}

impl Builds {
    pub fn new(tree: PathBuf) -> Builds {
        Builds { tree, since: SystemTime::now(), now: None, finished: 0 }
    }

    /// Looks again. Gives the builds that have ended since the start, and the
    /// one going on: its driver and how far it is.
    pub fn look(&mut self, sys: &Sys) -> (u32, Option<(String, f64)>) {
        let mut found = None;
        for module in folders(&self.tree) {
            for version in folders(&module) {
                let log = version.join("build/make.log");
                if !new_since(&log, self.since) {
                    continue;
                }
                let Some((count, head)) = compiled(&log) else { continue };
                let driver = module.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                found = Some((format!("{} {head}", version.display()), driver, count));
            }
        }
        if let Some((key, ..)) = &self.now
            && found.as_ref().is_none_or(|(k, ..)| k != key)
        {
            self.finished += 1;
        }
        self.now = found;
        let current = self.now.as_ref().map(|(_, driver, count)| (driver.clone(), part(*count, expected(sys, driver))));
        (self.finished, current)
    }

    /// Keeps the counts of the builds that succeeded, for the next time.
    pub fn learn(&self, sys: &Sys) {
        let mut counts = BTreeMap::new();
        for module in folders(&self.tree) {
            let driver = module.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            for log in folders(&module).into_iter().flat_map(|v| folders(&v)).flat_map(|k| folders(&k)).map(|a| a.join("log/make.log")) {
                if new_since(&log, self.since)
                    && let Some((count, _)) = compiled(&log)
                    && count >= 10
                {
                    let most = counts.entry(driver.clone()).or_insert(0);
                    *most = count.max(*most);
                }
            }
        }
        if counts.is_empty() {
            return;
        }
        let mut all = stored(sys);
        all.extend(counts);
        if let Ok(data) = serde_json::to_vec(&all) {
            let _ = write_atomic(&sys.path(BUILDS), &data);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_number_never_goes_down_and_is_100_only_at_the_end() {
        let mut m = Model::new(true, true);
        let mut last = 0;
        let order = [Step::Download, Step::Check, Step::Trial, Step::Prepare, Step::Install, Step::Images, Step::Build, Step::Finish];
        for step in order {
            for f in [0.0, 0.5, 0.2, 1.0, 7.0, f64::NAN] {
                let at = m.at(step, f);
                assert!(at.percent >= last && at.percent < 100 && at.of == 8, "{step:?} {f}: {at:?} after {last}");
                last = at.percent;
            }
        }
        assert_eq!(m.at(Step::Finish, 1.0).percent, 99);
        assert_eq!(m.done(), At { percent: 100, step: 8, of: 8 });
    }

    #[test]
    fn both_sides_agree_and_steps_that_do_not_happen_are_not_counted() {
        for (restart, drivers, of) in [(true, true, 8), (true, false, 6), (false, true, 4)] {
            let at = Model::new(restart, drivers).at(Step::Finish, 0.0);
            assert_eq!(at.of, of);
        }
        // Root starts its own model at the restart: from where the other ended.
        let ready = Model::new(true, true).at(Step::Prepare, 1.0).percent;
        assert_eq!(Model::new(true, true).at(Step::Install, 0.0).percent, ready);
        assert_eq!(ready, 55);
    }

    #[test]
    fn a_wrong_estimate_neither_stops_nor_finishes() {
        // Too low: on and on, ever slower.
        let mut last = 0.0;
        for done in (0..=1000).step_by(10) {
            let x = part(done, 100);
            assert!(x >= last && x < 1.0, "{done}: {x}");
            last = x;
        }
        assert!(part(100, 100) > 0.9 && part(110, 100) > part(100, 100));
        // Too high: the share is what was done; the step's end fills the rest.
        assert_eq!(part(50, 1000), 0.05);
        // None: a guess, never nothing to divide by.
        assert!(part(5, 0) < 1.0);
    }
}
