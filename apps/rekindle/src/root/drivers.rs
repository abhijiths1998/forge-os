//! Drivers built on this computer (dkms, such as a held NVIDIA one). A new
//! kernel they don't build for is not installed: they are built for it once,
//! aside, before anything is restarted, and looked for again afterwards.

use crate::progress::Builds;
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

/// Whether a graphics card here is NVIDIA's to drive: running on its driver,
/// or, with that driver installed, on none (booted into a kernel without it).
pub(crate) fn uses_nvidia(sys: &Sys) -> bool {
    std::fs::read_dir(sys.path("sys/bus/pci/devices")).into_iter().flatten().flatten().any(|d| {
        let is = |f: &str, start: &str| std::fs::read_to_string(d.path().join(f)).is_ok_and(|t| t.starts_with(start));
        is("vendor", "0x10de")
            && is("class", "0x03")
            && match std::fs::read_link(d.path().join("driver")) {
                Ok(l) => l.file_name().is_some_and(|n| n == "nvidia"),
                Err(_) => is_installed(sys, "nvidia-utils"),
            }
    })
}

fn contents(package: &Path) -> Vec<String> {
    let mut c = Command::new("/usr/bin/bsdtar");
    c.env("LC_ALL", "C.UTF-8").arg("-tf").arg(package);
    output(&mut c).unwrap_or_default().lines().map(str::to_string).collect()
}

/// Kernel release to package name, for the installed kernels.
pub fn kernels(sys: &Sys) -> BTreeMap<String, String> {
    std::fs::read_dir(sys.path("usr/lib/modules"))
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let base = std::fs::read_to_string(e.path().join("pkgbase")).ok()?;
            Some((e.file_name().to_string_lossy().into_owned(), base.trim().to_string()))
        })
        .collect()
}

/// An NVIDIA module lies among the files of an installed kernel.
pub(super) fn has_module(dir: &Path) -> bool {
    std::fs::read_dir(dir).into_iter().flatten().flatten().any(|e| {
        e.file_name().to_string_lossy().starts_with("nvidia.ko")
            || e.file_type().is_ok_and(|t| t.is_dir()) && has_module(&e.path())
    })
}

pub(super) fn is_installed(sys: &Sys, package: &str) -> bool {
    std::fs::read_dir(sys.path("var/lib/pacman/local")).into_iter().flatten().flatten().any(|e| {
        // name-version-release
        e.file_name().to_string_lossy().rsplitn(3, '-').nth(2) == Some(package)
    })
}

fn release_of(files: &[String]) -> Option<String> {
    files.iter().find_map(|l| l.strip_prefix("usr/lib/modules/")?.strip_suffix("/pkgbase").map(str::to_string))
}

/// Sees that each changing kernel will keep its drivers: a driver built on this
/// computer is built against the new kernel's headers, in a tree of its own, so
/// that nothing of the system is touched. Where the card runs on NVIDIA's
/// driver, the kernel the computer was started with (`running`) and a kernel
/// that is new must get one, built or ready-made; another kernel only if it has
/// one now. `packages` are the files about to be installed. An error names what
/// would be missing.
pub fn trial(
    sys: &Sys,
    packages: &[(String, PathBuf)],
    scratch: &Path,
    running: &str,
    progress: &mut dyn FnMut(f64, &str),
) -> Result<(), String> {
    let nvidia = uses_nvidia(sys);
    let built = built(sys);
    let installed = kernels(sys);
    let ready: Vec<String> = packages.iter().filter(|(n, _)| n.contains("nvidia")).flat_map(|(_, p)| contents(p)).collect();
    let mut jobs = Vec::new();
    for (base, package) in packages {
        let known = built.get(base);
        // Only kernels: the installed ones, and whatever new one is coming.
        let new = known.is_none() && base.starts_with("linux") && !is_installed(sys, base);
        if known.is_none() && !new {
            continue;
        }
        let Some(kernel) = release_of(&contents(package)) else {
            if new {
                continue;
            }
            return Err("The new kernel's package is not as expected.".into());
        };
        let drivers = known.map(Vec::as_slice).unwrap_or_default();
        let is_nvidia = |d: &&(String, String)| d.0.starts_with("nvidia");
        let had = drivers.iter().any(|d| is_nvidia(&d))
            || installed.iter().any(|(release, b)| b == base && has_module(&sys.path("usr/lib/modules").join(release)));
        // Not knowing which kernel starts, every one may be it.
        let needed = nvidia && (had || new || running.is_empty() || base == running);
        let ready_made = nvidia && {
            let modules = format!("usr/lib/modules/{kernel}/");
            ready.iter().any(|l| l.starts_with(&modules) && l.contains("/nvidia.ko"))
        };
        // A driver nothing is running on is not worth holding the kernel for.
        let mut wanted: Vec<_> = drivers.iter().filter(|d| !is_nvidia(d) || (nvidia && !ready_made)).collect();
        if needed && !ready_made && !wanted.iter().any(is_nvidia) {
            // The dkms hook builds it for every kernel that changes.
            let other = built.values().flatten().find(is_nvidia);
            let Some(other) = other else {
                return Err(format!(
                    "Your graphics card runs on the NVIDIA driver, and there would be none for the new kernel {kernel}."
                ));
            };
            wanted.push(other);
        }
        if wanted.is_empty() {
            continue;
        }
        jobs.push((base, kernel, wanted));
    }
    let builds: usize = jobs.iter().map(|j| j.2.len()).sum();
    let mut built_so_far = 0;
    for (base, kernel, wanted) in jobs {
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
            // NVIDIA's Makefile does not go by dkms's --kernelsourcedir: left
            // alone it builds against /usr/lib/modules, where the new kernel is
            // not yet.
            c.env("SYSSRC", &build).env("SYSOUT", &build);
            c.arg("--dkmstree").arg(&tree).arg("--sourcetree").arg(&src).arg("--kernelsourcedir").arg(&build);
            c.args(["build", &format!("{name}/{version}"), "-k", &kernel]);
            let mut watch = Builds::new(tree.clone());
            let before = built_so_far as f64;
            let of_all = |share: f64| (before + share) / builds.max(1) as f64;
            progress(of_all(0.0), name);
            let done = std::thread::scope(|s| {
                let build = s.spawn(move || output(&mut c));
                let mut waited = 0u32;
                while !build.is_finished() {
                    std::thread::sleep(std::time::Duration::from_millis(100));
                    waited += 1;
                    // make.log is long: once a second is enough.
                    if waited.is_multiple_of(10) && let (_, Some((_, share))) = watch.look(sys) {
                        progress(of_all(share), name);
                    }
                }
                build.join().unwrap_or_else(|_| Err("dkms".into()))
            });
            done.map_err(|_| format!("The driver {name} {version} does not build for the new kernel {kernel}."))?;
            watch.learn(sys);
            built_so_far += 1;
            progress(of_all(0.0), name);
        }
    }
    let _ = std::fs::remove_dir_all(scratch);
    Ok(())
}

/// Puts the driver's source into `src`: the new one if the update brings it,
/// else the installed one, with Forge's fixes for newer kernels. Gives its
/// version.
fn source(sys: &Sys, packages: &[(String, PathBuf)], name: &str, installed: &str, src: &Path) -> Result<String, String> {
    let start = format!("usr/src/{name}-");
    for (_, path) in packages {
        let Some(dir) = contents(path).iter().find_map(|l| l.strip_prefix(&start)?.strip_suffix("/dkms.conf").map(str::to_string))
        else {
            continue;
        };
        if dir.contains('/') {
            continue;
        }
        let out = src.with_extension("new");
        std::fs::create_dir_all(&out).map_err(|e| e.to_string())?;
        unpack(path, &out, &[&format!("{start}{dir}")])?;
        let at = out.join(format!("{start}{dir}"));
        std::os::unix::fs::symlink(&at, src.join(format!("{name}-{dir}"))).map_err(|e| e.to_string())?;
        if let Some((conf, patches)) = fixes(sys, packages, name, &dir, src)? {
            fix(&at, &conf, &patches)?;
        }
        return Ok(dir);
    }
    let from = sys.path(&format!("{start}{installed}"));
    let at = src.join(format!("{name}-{installed}"));
    match fixes(sys, packages, name, installed, src)? {
        None => std::os::unix::fs::symlink(from, at).map_err(|e| e.to_string())?,
        // A copy: nothing is written to the system's during a trial.
        Some((conf, patches)) => {
            std::fs::create_dir_all(&at).map_err(|e| e.to_string())?;
            output(Command::new("/usr/bin/cp").arg("-a").arg("--").arg(from.join(".")).arg(&at))?;
            fix(&at, &conf, &patches)?;
        }
    }
    Ok(installed.to_string())
}

/// What `forge-nvidia fixes` will put beside this driver once it is installed:
/// from the forge-groups about to be installed, else the installed one. The
/// configuration's text and the patches.
fn fixes(
    sys: &Sys,
    packages: &[(String, PathBuf)],
    name: &str,
    version: &str,
    src: &Path,
) -> Result<Option<(String, Vec<PathBuf>)>, String> {
    const DIR: &str = "usr/share/forge/nvidia";
    let dir = match packages.iter().find(|(n, _)| n == "forge-groups") {
        Some((_, package)) => {
            if !contents(package).iter().any(|l| l.strip_prefix(DIR).is_some_and(|rest| rest.starts_with('/'))) {
                return Ok(None);
            }
            let out = src.with_extension("fixes");
            std::fs::create_dir_all(&out).map_err(|e| e.to_string())?;
            unpack(package, &out, &[DIR])?;
            out.join(DIR)
        }
        None => sys.path(DIR),
    };
    let Ok(conf) = std::fs::read_to_string(dir.join(format!("{name}-{version}.conf"))) else { return Ok(None) };
    let patches = std::fs::read_dir(&dir)
        .map_err(|e| e.to_string())?
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|x| x == "patch"))
        .collect();
    Ok(Some((conf, patches)))
}

/// dkms reads /etc/dkms after the source's own dkms.conf, and no option moves
/// that: the same lines at the end of a copy's dkms.conf do the same.
fn fix(source: &Path, conf: &str, patches: &[PathBuf]) -> Result<(), String> {
    let fail = |e: std::io::Error| format!("The drivers could not be tried: {e}");
    let to = source.join("patches");
    std::fs::create_dir_all(&to).map_err(fail)?;
    for p in patches {
        let at = to.join(p.file_name().unwrap_or_default());
        // Not written through, should it be a link to somewhere else.
        let _ = std::fs::remove_file(&at);
        std::fs::copy(p, at).map_err(fail)?;
    }
    let own = source.join("dkms.conf");
    let text = std::fs::read_to_string(&own).map_err(fail)?;
    std::fs::remove_file(&own).map_err(fail)?;
    std::fs::write(&own, format!("{text}\n{conf}")).map_err(fail)
}

fn unpack(package: &Path, into: &Path, members: &[&str]) -> Result<(), String> {
    let mut c = Command::new("/usr/bin/bsdtar");
    c.env("LC_ALL", "C.UTF-8").arg("-xf").arg(package).arg("-C").arg(into).arg("--").args(members);
    output(&mut c).map(|_| ())
}
