//! Drivers built on this computer (dkms, such as a held NVIDIA one). A new
//! kernel they don't build for is not installed: they are built for it once,
//! aside, before anything is restarted, and looked for again afterwards.

use crate::sys::{Sys, output};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::Command;

/// Kernel package name to the drivers built for its installed kernel.
pub type Built = BTreeMap<String, Vec<(String, String)>>;

pub fn built(sys: &Sys) -> Built {
    let status = sys.run("dkms", &["status"]).unwrap_or_default();
    let mut out = Built::new();
    for e in std::fs::read_dir(sys.path("usr/lib/modules")).into_iter().flatten().flatten() {
        let Ok(base) = std::fs::read_to_string(e.path().join("pkgbase")) else { continue };
        let kernel = e.file_name().to_string_lossy().into_owned();
        let mut names: Vec<(String, String)> = status
            .lines()
            .filter_map(|l| {
                let (what, how) = l.rsplit_once(": ")?;
                let mut w = what.split(", ");
                let (name, version) = w.next()?.split_once('/')?;
                (w.next()? == kernel && how.starts_with("installed")).then(|| (name.to_string(), version.to_string()))
            })
            .collect();
        names.sort();
        out.insert(base.trim().to_string(), names);
    }
    out
}

/// Drivers a kernel had before and has no longer.
pub fn lost(before: &Built, after: &Built) -> Vec<String> {
    let mut lost: Vec<String> = before
        .iter()
        .filter_map(|(kernel, had)| Some((had, after.get(kernel)?)))
        .flat_map(|(had, has)| had.iter().filter(|(n, _)| !has.iter().any(|(m, _)| m == n)).map(|(n, _)| n.clone()))
        .collect();
    lost.sort();
    lost.dedup();
    lost
}

/// Whether a graphics card here is running on NVIDIA's driver.
fn uses_nvidia(sys: &Sys) -> bool {
    std::fs::read_dir(sys.path("sys/bus/pci/devices")).into_iter().flatten().flatten().any(|d| {
        let is = |f: &str, start: &str| std::fs::read_to_string(d.path().join(f)).is_ok_and(|t| t.starts_with(start));
        is("vendor", "0x10de")
            && is("class", "0x03")
            && std::fs::read_link(d.path().join("driver")).is_ok_and(|l| l.file_name().is_some_and(|n| n == "nvidia"))
    })
}

fn contents(package: &Path) -> Vec<String> {
    let mut c = Command::new("/usr/bin/bsdtar");
    c.env("LC_ALL", "C.UTF-8").arg("-tf").arg(package);
    output(&mut c).unwrap_or_default().lines().map(str::to_string).collect()
}

/// Sees that each changing kernel will have its drivers: a driver built on this
/// computer is built against the new kernel's headers, in a tree of its own, so
/// that nothing of the system is touched; and where the card runs on NVIDIA's
/// driver, the new kernel must get one, built or ready-made. `packages` are the
/// files about to be installed. An error names what would be missing.
pub fn trial(sys: &Sys, packages: &[(String, PathBuf)], scratch: &Path) -> Result<(), String> {
    let nvidia = uses_nvidia(sys);
    for (base, drivers) in &built(sys) {
        let Some((_, kernel)) = packages.iter().find(|(n, _)| n == base) else { continue };
        let kernel = contents(kernel)
            .iter()
            .find_map(|l| l.strip_prefix("usr/lib/modules/")?.strip_suffix("/pkgbase").map(str::to_string))
            .ok_or("The new kernel's package is not as expected.")?;
        let ready_made = nvidia && {
            let modules = format!("usr/lib/modules/{kernel}/");
            packages.iter().any(|(_, p)| contents(p).iter().any(|l| l.starts_with(&modules) && l.contains("/nvidia.ko")))
        };
        // A driver nothing is running on is not worth holding the kernel for.
        let wanted: Vec<_> =
            drivers.iter().filter(|(n, _)| !n.starts_with("nvidia") || (nvidia && !ready_made)).collect();
        if nvidia && !ready_made && !wanted.iter().any(|(n, _)| n.starts_with("nvidia")) {
            return Err(format!(
                "Your graphics card runs on the NVIDIA driver, and there would be none for the new kernel {kernel}."
            ));
        }
        if wanted.is_empty() {
            continue;
        }
        let headers = format!("{base}-headers");
        let Some((_, headers)) = packages.iter().find(|(n, _)| *n == headers) else {
            return Err(format!("The drivers could not be tried: the headers of the new kernel {kernel} are not coming with it."));
        };
        let fail = |e: std::io::Error| format!("The drivers could not be tried: {e}");
        let _ = std::fs::remove_dir_all(scratch);
        let (root, src, tree) = (scratch.join("root"), scratch.join("src"), scratch.join("tree"));
        for d in [&root, &src, &tree] {
            std::fs::create_dir_all(d).map_err(fail)?;
        }
        unpack(headers, &root, &["usr/lib/modules"])?;
        let build = root.join("usr/lib/modules").join(&kernel).join("build");
        if !build.is_dir() {
            return Err("The new kernel's headers are not as expected.".into());
        }
        for (name, version) in wanted {
            let version = source(sys, packages, name, version, &src)?;
            let mut c = sys.command("dkms");
            c.arg("--dkmstree").arg(&tree).arg("--sourcetree").arg(&src).arg("--kernelsourcedir").arg(&build);
            c.args(["build", &format!("{name}/{version}"), "-k", &kernel]);
            output(&mut c).map_err(|_| format!("The driver {name} {version} does not build for the new kernel {kernel}."))?;
        }
    }
    let _ = std::fs::remove_dir_all(scratch);
    Ok(())
}

/// Puts the driver's source into `src`: the new one if the update brings it,
/// else the installed one. Gives its version.
fn source(sys: &Sys, packages: &[(String, PathBuf)], name: &str, installed: &str, src: &Path) -> Result<String, String> {
    let start = format!("usr/src/{name}-");
    for (_, path) in packages {
        let list = output(Command::new("/usr/bin/bsdtar").env("LC_ALL", "C.UTF-8").arg("-tf").arg(path)).unwrap_or_default();
        let Some(dir) = list.lines().find_map(|l| l.strip_prefix(&start)?.strip_suffix("/dkms.conf")) else { continue };
        if dir.contains('/') {
            continue;
        }
        let out = src.with_extension("new");
        std::fs::create_dir_all(&out).map_err(|e| e.to_string())?;
        unpack(path, &out, &[&format!("{start}{dir}")])?;
        std::os::unix::fs::symlink(out.join(format!("{start}{dir}")), src.join(format!("{name}-{dir}")))
            .map_err(|e| e.to_string())?;
        return Ok(dir.to_string());
    }
    std::os::unix::fs::symlink(sys.path(&format!("{start}{installed}")), src.join(format!("{name}-{installed}")))
        .map_err(|e| e.to_string())?;
    Ok(installed.to_string())
}

fn unpack(package: &Path, into: &Path, members: &[&str]) -> Result<(), String> {
    let mut c = Command::new("/usr/bin/bsdtar");
    c.env("LC_ALL", "C.UTF-8").arg("-xf").arg(package).arg("-C").arg(into).arg("--").args(members);
    output(&mut c).map(|_| ())
}
