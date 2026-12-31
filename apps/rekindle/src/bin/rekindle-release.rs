//! The maintainer's tool behind utils/release.sh: makes the key, finds what
//! changed, writes and signs release.json and the channel file, and checks them
//! the way a computer will. Never installed on a computer.
//!
//!   rekindle-release keygen SECRET-KEY-FILE PUBLIC-KEY-FILE
//!   rekindle-release sources REPO NAME
//!   rekindle-release plan-build REPO PREVIOUS|- NAME...
//!   rekindle-release libraries DIR
//!   rekindle-release manifest DIR KEY=VALUE...
//!   rekindle-release channel DIR NAME SERIAL DAYS TAG RELEASE-JSON BAD-FILE URGENT [PREVIOUS-CHANNEL]
//!     ("-" for BAD-FILE or URGENT keeps what PREVIOUS-CHANNEL says)
//!   rekindle-release sign SECRET-KEY-FILE FILE...
//!   rekindle-release check-previous DIR NAME PUBLIC-KEY-FILE...
//!   rekindle-release verify PUBLIC-KEY-FILE DIR NAME INSTALLED-VERSION

use minisign::{KeyPair, SecretKeyBox};
use rekindle::feed::{self, Bad, Channel, File, Note, Package, REPO, Release};
use rekindle::sys::output;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Component, Path, PathBuf};
use std::process::Command;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let result = match args.as_slice() {
        ["keygen", secret, public] => keygen(Path::new(secret), Path::new(public)),
        ["sources", repo, name] => sources(Path::new(repo), name),
        ["plan-build", repo, previous, names @ ..] => plan_build(Path::new(repo), previous, names),
        ["libraries", dir] => libraries(Path::new(dir)),
        ["manifest", dir, rest @ ..] => manifest(Path::new(dir), rest),
        ["channel", dir, name, serial, days, tag, release, bad, urgent, previous @ ..] => {
            channel(Path::new(dir), name, serial, days, tag, Path::new(release), Path::new(bad), urgent, previous.first())
        }
        ["sign", key, files @ ..] if !files.is_empty() => sign(Path::new(key), files),
        ["check-previous", dir, name, keys @ ..] if !keys.is_empty() => check_previous(Path::new(dir), name, keys),
        ["verify", key, dir, name, installed] => verify(Path::new(key), Path::new(dir), name, installed),
        _ => Err("usage: keygen | sources | plan-build | libraries | manifest | channel | sign | verify".into()),
    };
    if let Err(e) = result {
        eprintln!("rekindle-release: {e}");
        std::process::exit(1);
    }
}

type Res = Result<(), String>;
fn s(e: impl std::fmt::Display) -> String {
    e.to_string()
}

/// From REKINDLE_KEY_PASSWORD (for the tests), else asked on the terminal.
fn password(ask: &str) -> Result<String, String> {
    match std::env::var("REKINDLE_KEY_PASSWORD") {
        Ok(p) => Ok(p),
        Err(_) => rpassword::prompt_password(ask).map_err(s),
    }
}

/// The tests' keys have no password: unlocking one takes seconds on purpose.
/// Never in a build that can release anything.
fn plain(password: &str) -> bool {
    cfg!(feature = "test-hooks") && password.is_empty()
}

fn keygen(secret: &Path, public: &Path) -> Res {
    use std::os::unix::fs::OpenOptionsExt;
    if secret.exists() || public.exists() {
        return Err("a key file is already there; nothing was touched".into());
    }
    let first = password("Password for the new key: ")?;
    if first != password("Again: ")? {
        return Err("the two passwords differ".into());
    }
    if first.len() < 8 && std::env::var_os("REKINDLE_KEY_PASSWORD").is_none() {
        return Err("use at least 8 characters".into());
    }
    let pair = if plain(&first) { KeyPair::generate_unencrypted_keypair() } else { KeyPair::generate_encrypted_keypair(Some(first)) }.map_err(s)?;
    let secret_box = pair.sk.to_box(Some("Forge release key: keep it secret, keep a copy")).map_err(s)?;
    for p in [secret, public] {
        if let Some(d) = p.parent() {
            std::fs::create_dir_all(d).map_err(s)?;
        }
    }
    let mut f = std::fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(secret).map_err(s)?;
    std::io::Write::write_all(&mut f, secret_box.to_string().as_bytes()).map_err(s)?;
    std::fs::write(public, pair.pk.to_box().map_err(s)?.to_string()).map_err(s)?;
    println!("secret key: {}\npublic key: {}", secret.display(), public.display());
    Ok(())
}

fn sign(key: &Path, files: &[&str]) -> Res {
    let text = std::fs::read_to_string(key).map_err(|e| format!("{}: {e}", key.display()))?;
    let boxed = SecretKeyBox::from_string(&text).map_err(s)?;
    let word = password("Password of the release key: ")?;
    let sk = if plain(&word) { boxed.into_unencrypted_secret_key() } else { boxed.into_secret_key(Some(word)) }.map_err(s)?;
    for f in files {
        let data = std::fs::File::open(f).map_err(|e| format!("{f}: {e}"))?;
        let sig = minisign::sign(None, &sk, data, None, None).map_err(s)?;
        std::fs::write(format!("{f}.minisig"), sig.to_string()).map_err(s)?;
    }
    Ok(())
}

/// Each FILE against the signature beside it.
/// What was fetched of the release computers are on: both lists signed by one
/// of `keys`, the channel's naming this channel and exactly this description,
/// and the database the one the description lists.
fn check_previous(dir: &Path, name: &str, keys: &[&str]) -> Res {
    let keys = keys.iter().map(|k| std::fs::read_to_string(k).map_err(|e| format!("{k}: {e}"))).collect::<Result<Vec<_>, _>>()?;
    let signed = |file: &str| -> Result<Vec<u8>, String> {
        let read = |n: &str| std::fs::read(dir.join(n)).map_err(|e| format!("{n}: {e}"));
        let data = read(file)?;
        let sig = String::from_utf8_lossy(&read(&format!("{file}.minisig"))?).into_owned();
        feed::signed(&keys, &data, &sig).map_err(|e| format!("{file}: {e}"))?;
        Ok(data)
    };
    let list: Channel = serde_json::from_slice(&signed(&format!("channel-{name}.json"))?).map_err(s)?;
    if list.channel != name {
        return Err(format!("the list is for {}, not for {name}", list.channel));
    }
    let data = signed("release.json")?;
    if feed::sha256(&data) != list.release_sha256 {
        return Err("release.json is not the one the list names".into());
    }
    let release: Release = serde_json::from_slice(&data).map_err(s)?;
    let db = format!("{REPO}.db");
    let listed = release.files.iter().find(|f| f.name == db).ok_or_else(|| format!("{db} is not listed"))?;
    let file = std::fs::File::open(dir.join(&db)).map_err(|e| format!("{db}: {e}"))?;
    if file.metadata().map_err(s)?.len() != listed.size || feed::sha256_of(file).map_err(s)? != listed.sha256 {
        return Err(format!("{db} is not as release.json lists it"));
    }
    Ok(())
}

// What a package is built from.

/// The committed files: path to content id.
fn tracked(repo: &Path) -> Result<BTreeMap<String, String>, String> {
    let out = output(Command::new("/usr/bin/git").arg("-C").arg(repo).args(["ls-tree", "-r", "-z", "HEAD"]))?;
    Ok(out
        .split('\0')
        .filter_map(|l| {
            let (info, path) = l.split_once('\t')?;
            Some((path.to_string(), info.to_string()))
        })
        .collect())
}

fn package_dir(files: &BTreeMap<String, String>, name: &str) -> Result<String, String> {
    ["apps", "packages"]
        .iter()
        .map(|top| format!("{top}/{name}"))
        .find(|d| files.contains_key(&format!("{d}/PKGBUILD")))
        .ok_or_else(|| format!("no package {name}"))
}

/// utils/build-forge-2.sh puts packages/<name> beside apps/ and de/; a path
/// reference in a manifest means the same place there.
fn to_build(path: &str) -> String {
    path.strip_prefix("packages/").unwrap_or(path).to_string()
}

fn from_build(path: &str) -> String {
    match path.split('/').next() {
        Some("apps" | "de" | "games" | "docs" | "profile" | "packages") | None => path.to_string(),
        Some(_) => format!("packages/{path}"),
    }
}

fn normal(p: &Path) -> Option<String> {
    let mut out: Vec<String> = Vec::new();
    for c in p.components() {
        match c {
            Component::Normal(n) => out.push(n.to_string_lossy().into_owned()),
            Component::ParentDir => {
                out.pop()?;
            }
            _ => {}
        }
    }
    Some(out.join("/"))
}

fn counts(path: &str) -> bool {
    !(path.ends_with(".md") || path.contains("/test/") || path.contains("/tests/"))
}

/// The package's folder and everything its manifests point at with "../",
/// followed as far as it goes.
fn closure(repo: &Path, files: &BTreeMap<String, String>, name: &str) -> Result<BTreeSet<String>, String> {
    let under = |dir: &str| -> Vec<String> {
        let start = format!("{dir}/");
        files.keys().filter(|p| **p == dir || p.starts_with(&start)).cloned().collect()
    };
    let mut roots = vec![package_dir(files, name)?];
    let mut seen = HashSet::new();
    let mut all = BTreeSet::new();
    while let Some(root) = roots.pop() {
        if !seen.insert(root.clone()) {
            continue;
        }
        for path in under(&root) {
            if !counts(&path) {
                continue;
            }
            all.insert(path.clone());
            let file = path.rsplit('/').next().unwrap_or("");
            if !matches!(file, "pubspec.yaml" | "Cargo.toml" | "PKGBUILD" | "CMakeLists.txt") {
                continue;
            }
            let text = std::fs::read_to_string(repo.join(&path)).unwrap_or_default();
            // A crate that takes versions from its workspace is built from the
            // workspace's manifest too.
            if file == "Cargo.toml" && text.contains("workspace = true") {
                let above = Path::new(&path).ancestors().skip(2).map(|d| d.join("Cargo.toml").to_string_lossy().into_owned());
                all.extend(above.filter(|p| files.contains_key(p)).take(1));
            }
            let here = to_build(&path);
            let here = Path::new(&here).parent().unwrap_or(Path::new(""));
            // A path in a comment is not a reference: "next to ../../de" in one
            // made a package depend on all of de/.
            let used = text.lines().filter(|l| !l.trim_start().starts_with('#'));
            for word in used.flat_map(|l| l.split(|c: char| c.is_whitespace() || "\"'=:(){}[],;".contains(c))) {
                let Some(at) = word.find("../") else { continue };
                // "${startdir}/../de" starts at the manifest's own folder.
                let Some(target) = normal(&here.join(&word[at..])) else { continue };
                let target = from_build(&target);
                // A reference to a whole top folder says nothing about use.
                if target.contains('/') || target == "de" || target == "games" {
                    roots.push(target);
                }
            }
        }
    }
    // Hearth ships the theme sync it runs.
    if all.iter().any(|p| p.starts_with("de/")) && name == "hearth" {
        all.extend(under("profile/airootfs/usr/local/bin/forge-theme-sync"));
    }
    Ok(all)
}

fn hash_of(files: &BTreeMap<String, String>, set: &BTreeSet<String>) -> String {
    let list: String = set.iter().map(|p| format!("{p} {}\n", files.get(p).map_or("", String::as_str))).collect();
    feed::sha256(list.as_bytes())
}

fn sources(repo: &Path, name: &str) -> Res {
    let files = tracked(repo)?;
    for p in closure(repo, &files, name)? {
        println!("{p}");
    }
    Ok(())
}

fn read_release(path: &str) -> Result<Option<Release>, String> {
    if path == "-" {
        return Ok(None);
    }
    let data = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    serde_json::from_slice(&data).map(Some).map_err(|e| format!("{path}: {e}"))
}

/// Versioned libraries the installed system provides.
fn provided_libraries() -> Result<HashMap<String, String>, String> {
    // soname -> "libfoo.so=N-64"
    let mut provided = HashMap::new();
    let all = output(Command::new("/usr/bin/pacman").env("LC_ALL", "C").arg("-Qi"))?;
    let mut in_provides = false;
    for line in all.lines() {
        if !line.starts_with(' ')
            && let Some((k, _)) = line.split_once(':')
        {
            in_provides = k.trim() == "Provides";
        }
        if !in_provides {
            continue;
        }
        for word in line.split_whitespace() {
            if let Some((lib, version)) = word.split_once(".so=") {
                let major = version.rsplit_once('-').map_or(version, |x| x.0);
                provided.insert(format!("{lib}.so.{major}"), word.to_string());
            }
        }
    }
    Ok(provided)
}

/// One value from a PKGBUILD.
fn setting(text: &str, key: &str) -> Option<String> {
    text.lines()
        .find_map(|l| l.strip_prefix(key)?.strip_prefix('='))
        .map(|v| v.split('#').next().unwrap_or("").trim().trim_matches(['"', '\'']).to_string())
}

/// "NAME keep" or "NAME build PKGREL" for each, and why on standard error.
fn plan_build(repo: &Path, previous: &str, names: &[&str]) -> Res {
    let previous = read_release(previous)?;
    let files = tracked(repo)?;
    let provided: HashSet<String> = provided_libraries()?.into_values().collect();
    for name in names {
        let hash = hash_of(&files, &closure(repo, &files, name)?);
        let old = previous.as_ref().and_then(|r| r.packages.iter().find(|p| p.name == *name));
        let pkgbuild = repo.join(package_dir(&files, name)?).join("PKGBUILD");
        let text = std::fs::read_to_string(&pkgbuild).map_err(s)?;
        let pkgver = setting(&text, "pkgver").ok_or_else(|| format!("{name}: no pkgver"))?;
        let mut pkgrel: u32 = setting(&text, "pkgrel").and_then(|v| v.parse().ok()).unwrap_or(1);
        if let Some(old) = old {
            let mut why: Vec<String> = old.libs.iter().filter(|l| !provided.contains(*l)).map(|l| format!("library {l} missing")).collect();
            why.extend(old.needs.iter().filter(|so| !here(so)).map(|so| format!("library {so} missing")));
            if old.source != hash {
                why.insert(0, "sources changed".into());
            }
            if why.is_empty() {
                println!("{name} keep {hash}");
                continue;
            }
            eprintln!("{name}: rebuilt: {}", why.join(", "));
            // pacman takes it only if the version is higher than the last one.
            let (old_ver, old_rel) = old.version.rsplit_once('-').ok_or_else(|| format!("{name}: odd version"))?;
            match feed::compare(&pkgver, old_ver) {
                std::cmp::Ordering::Less => return Err(format!("{name}: pkgver {pkgver} is below the released {old_ver}")),
                std::cmp::Ordering::Equal => pkgrel = pkgrel.max(old_rel.parse::<u32>().map_err(s)? + 1),
                std::cmp::Ordering::Greater => {}
            }
        }
        if old.is_none() {
            eprintln!("{name}: built: new in this release");
        }
        println!("{name} build {pkgrel} {hash}");
    }
    Ok(())
}

// The files of a release.

fn pkginfo(path: &Path) -> Result<HashMap<String, Vec<String>>, String> {
    let info = output(Command::new("/usr/bin/bsdtar").arg("-xOqf").arg(path).arg(".PKGINFO"))?;
    let mut out: HashMap<String, Vec<String>> = HashMap::new();
    for (k, v) in info.lines().filter_map(|l| l.split_once(" = ")) {
        out.entry(k.into()).or_default().push(v.into());
    }
    Ok(out)
}

fn one(info: &HashMap<String, Vec<String>>, k: &str, p: &Path) -> Result<String, String> {
    info.get(k).and_then(|v| v.first()).cloned().ok_or_else(|| format!("{}: no {k}", p.display()))
}

fn packages_in(dir: &Path) -> Result<Vec<PathBuf>, String> {
    let mut all: Vec<PathBuf> = std::fs::read_dir(dir)
        .map_err(s)?
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.to_string_lossy().ends_with(".pkg.tar.zst"))
        .collect();
    all.sort();
    Ok(all)
}

/// Lists a release. DIR holds the packages built now and the database. Given as
/// KEY=VALUE: version, min-from, tag, notes (a file of "Title: text" lines),
/// optional and live (names), previous (release.json or -), and keep (a file of
/// "name hash" for unchanged packages) and built (the same for the new ones).
fn manifest(dir: &Path, rest: &[&str]) -> Res {
    let args: HashMap<&str, &str> = rest.iter().filter_map(|a| a.split_once('=')).collect();
    let get = |k: &str| args.get(k).copied().ok_or_else(|| format!("manifest: {k}= is missing"));
    let words = |k: &str| -> Result<Vec<&str>, String> { Ok(get(k)?.split_whitespace().collect()) };
    let (version, tag) = (get("version")?, get("tag")?);
    let (optional, live) = (words("optional")?, words("live")?);
    let hashes = |k: &str| -> Result<BTreeMap<String, String>, String> {
        Ok(std::fs::read_to_string(get(k)?)
            .map_err(s)?
            .lines()
            .filter_map(|l| l.split_once(' '))
            .map(|(a, b)| (a.to_string(), b.to_string()))
            .collect())
    };
    let (built, keep) = (hashes("built")?, hashes("keep")?);
    let previous = read_release(get("previous")?)?;

    let mut files = Vec::new();
    let mut packages = Vec::new();
    let mut add = |path: PathBuf, tag: &str| -> Result<String, String> {
        let name = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
        // GitHub renames assets with other characters in their names.
        if !feed::good_file_name(&name) || name.contains([':', '@']) {
            return Err(format!("{name}: a release asset can't be named that"));
        }
        let f = std::fs::File::open(&path).map_err(|e| format!("{name}: {e}"))?;
        let size = f.metadata().map_err(s)?.len();
        files.push(File { name: name.clone(), size, sha256: feed::sha256_of(f).map_err(s)?, tag: tag.into() });
        Ok(name)
    };
    add(dir.join(format!("{REPO}.db")), tag)?;
    for path in packages_in(dir)? {
        let info = pkginfo(&path)?;
        let name = one(&info, "pkgname", &path)?;
        let hash = built.get(&name).ok_or_else(|| format!("{name} was not asked for"))?;
        let old = previous.as_ref().and_then(|r| r.packages.iter().find(|p| p.name == name).map(|p| (r, p)));
        let since = match old {
            Some((r, p)) if p.source == *hash && p.since.is_empty() => r.version.clone(),
            Some((_, p)) if p.source == *hash => p.since.clone(),
            _ => version.to_string(),
        };
        let libs = info.get("depend").into_iter().flatten().filter(|d| d.contains(".so=")).cloned().collect();
        let needs = needs(&path, &dir.join(".libraries"))?;
        packages.push(Package {
            version: one(&info, "pkgver", &path)?,
            file: add(path, tag)?,
            optional: optional.contains(&name.as_str()),
            live: live.contains(&name.as_str()),
            source: hash.clone(),
            since,
            libs,
            needs,
            name,
        });
    }
    if let Some(missing) = built.keys().find(|n| !packages.iter().any(|p| &p.name == *n)) {
        return Err(format!("{missing} was to be built and is not there"));
    }
    for name in keep.keys() {
        let old = previous.as_ref().ok_or("nothing to keep without a previous release")?;
        let p = old.packages.iter().find(|p| &p.name == name).ok_or_else(|| format!("{name} is not in the previous release"))?;
        let f = old.files.iter().find(|f| f.name == p.file).ok_or_else(|| format!("{name} has no file"))?;
        files.push(f.clone());
        let mut p = p.clone();
        p.optional = optional.contains(&name.as_str());
        p.live = live.contains(&name.as_str());
        packages.push(p);
    }
    let notes = std::fs::read_to_string(get("notes")?)
        .map_err(s)?
        .lines()
        .filter(|l| !l.trim().is_empty() && !l.starts_with('#'))
        .map(|l| {
            let (title, text) = l.split_once(':').unwrap_or((l, ""));
            Note { title: title.trim().into(), text: text.trim().into() }
        })
        .collect();
    packages.sort_by(|a, b| a.name.cmp(&b.name));
    let release = Release { format: 1, version: version.into(), min_from: get("min-from")?.into(), notes, files, packages };
    std::fs::write(dir.join("release.json"), serde_json::to_vec_pretty(&release).map_err(s)?).map_err(s)
}

/// The sonames the programs in a package load and it does not bring itself.
fn needs(pkg: &Path, scratch: &Path) -> Result<Vec<String>, String> {
    let _ = std::fs::remove_dir_all(scratch);
    std::fs::create_dir_all(scratch).map_err(s)?;
    output(Command::new("/usr/bin/bsdtar").arg("-xf").arg(pkg).arg("-C").arg(scratch))?;
    let mut left = vec![scratch.to_path_buf()];
    let (mut own, mut needed) = (BTreeSet::new(), BTreeSet::new());
    while let Some(d) = left.pop() {
        for e in std::fs::read_dir(d).map_err(s)?.flatten() {
            let kind = e.file_type().map_err(s)?;
            if kind.is_dir() {
                left.push(e.path());
                continue;
            }
            own.insert(e.file_name().to_string_lossy().into_owned());
            let mut magic = [0; 4];
            let elf = kind.is_file()
                && std::fs::File::open(e.path()).and_then(|mut f| std::io::Read::read_exact(&mut f, &mut magic)).is_ok()
                && magic == *b"\x7fELF";
            if !elf {
                continue;
            }
            let dynamic = output(Command::new("/usr/bin/readelf").env("LC_ALL", "C").arg("-d").arg(e.path()))?;
            let named = |tag: &str| -> Vec<&str> {
                dynamic.lines().filter(|l| l.contains(tag)).filter_map(|l| l.split(['[', ']']).nth(1)).collect()
            };
            // One that comes from another program's own folder, which this one
            // names (LibreOffice's, for Foundry), is that package's affair.
            let folders: Vec<&str> =
                named("(RUNPATH)").iter().flat_map(|p| p.split(':')).filter(|p| p.starts_with('/')).collect();
            for n in named("(NEEDED)") {
                if here(n) || !folders.iter().any(|d| Path::new(d).join(n).exists()) {
                    needed.insert(n.to_string());
                }
            }
        }
    }
    let _ = std::fs::remove_dir_all(scratch);
    Ok(needed.difference(&own).cloned().collect())
}

/// In one of the default library folders of the computer this runs on.
fn here(soname: &str) -> bool {
    ["/usr/lib", "/usr/lib32"].iter().any(|d| Path::new(d).join(soname).exists())
}

/// A release is not made from programs that could not start on the computer
/// that makes it.
fn libraries(dir: &Path) -> Res {
    let mut missing = Vec::new();
    for pkg in packages_in(dir)? {
        let name = one(&pkginfo(&pkg)?, "pkgname", &pkg)?;
        for so in needs(&pkg, &dir.join(".libraries"))?.iter().filter(|so| !here(so)) {
            missing.push(format!("{name} needs {so}"));
        }
    }
    if missing.is_empty() {
        Ok(())
    } else {
        Err(format!("this computer does not have these libraries:\n  {}", missing.join("\n  ")))
    }
}

#[allow(clippy::too_many_arguments)]
fn channel(dir: &Path, name: &str, serial: &str, days: &str, tag: &str, release: &Path, bad: &Path, urgent: &str, previous: Option<&&str>) -> Res {
    let previous: Option<Channel> = match previous {
        Some(p) => Some(serde_json::from_slice(&std::fs::read(p).map_err(|e| format!("{p}: {e}"))?).map_err(s)?),
        None => None,
    };
    let carried = bad == Path::new("-");
    let urgent = match urgent {
        "-" => previous.as_ref().map_or("", |p| p.urgent.as_str()),
        given => given,
    };
    let data = std::fs::read(release).map_err(s)?;
    let r: Release = serde_json::from_slice(&data).map_err(s)?;
    let days: u64 = days.parse().map_err(s)?;
    // "name version why it is bad", a line each.
    let bad = std::fs::read_to_string(bad)
        .unwrap_or_default()
        .lines()
        .filter(|l| !l.trim().is_empty() && !l.starts_with('#'))
        .map(|l| {
            let mut w = l.splitn(3, ' ');
            let (name, version) = (w.next().unwrap_or(""), w.next().ok_or_else(|| format!("no version: {l}"))?);
            Ok(Bad { name: name.into(), version: version.into(), why: w.next().unwrap_or("").into() })
        })
        .collect::<Result<_, String>>()?;
    let bad = match &previous {
        Some(p) if carried => p.bad.clone(),
        _ => bad,
    };
    let c = Channel {
        format: 1,
        channel: name.into(),
        serial: serial.parse().map_err(s)?,
        expires: feed::now() + days * 86400,
        version: r.version,
        tag: tag.into(),
        release_sha256: feed::sha256(&data),
        bad,
        urgent: urgent.into(),
    };
    std::fs::write(dir.join(format!("channel-{name}.json")), serde_json::to_vec_pretty(&c).map_err(s)?).map_err(s)
}

/// Believes a finished release exactly as a computer would. Files that stay in
/// earlier releases are checked only if they are here.
fn verify(key: &Path, dir: &Path, name: &str, installed: &str) -> Res {
    let keys = vec![std::fs::read_to_string(key).map_err(s)?];
    let read = |n: String| std::fs::read(dir.join(&n)).map_err(|e| format!("{n}: {e}"));
    let text = |b: Vec<u8>| String::from_utf8_lossy(&b).into_owned();
    let c = feed::channel(
        &keys,
        &read(format!("channel-{name}.json"))?,
        &text(read(format!("channel-{name}.json.minisig"))?),
        name,
        0,
        feed::now(),
    )
    .map_err(s)?;
    let r = feed::release(&keys, &read("release.json".into())?, &text(read("release.json.minisig".into())?), &c, installed)
        .map_err(s)?;
    for f in &r.files {
        if f.tag != c.tag && !dir.join(&f.name).exists() {
            continue;
        }
        let file = std::fs::File::open(dir.join(&f.name)).map_err(|e| format!("{}: {e}", f.name))?;
        if file.metadata().map_err(s)?.len() != f.size || feed::sha256_of(file).map_err(s)? != f.sha256 {
            return Err(format!("{} is not as listed", f.name));
        }
    }
    println!("verified: Forge {} on {name}, serial {}, {} files", r.version, c.serial, r.files.len());
    Ok(())
}
