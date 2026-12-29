//! [forge-os] as pacman sees it: utils/release.sh publishing through a
//! stand-in for gh, the script that adds the repository, and real pacman
//! checking the signatures. Keys are made for the run.

mod common;
use common::*;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

/// Releases are folders: <tag>/assets, <tag>/draft; `latest` links to one.
const GH: &str = r#"#!/bin/bash
set -eu
echo "$*" >>$GH/log
shift
what=$1 tag=$2
shift 2
files=() json="" dir="" patterns=() draft=0 latest=1
while (($#)); do
    case $1 in
        --repo | --title | --notes-file | --notes | --target | --jq) shift ;;
        --json) json=$2; shift ;;
        --dir) dir=$2; shift ;;
        --pattern) patterns+=("$2"); shift ;;
        --draft) draft=1 ;;
        --draft=false | --clobber | --yes | --latest) ;;
        --latest=false) latest=0 ;;
        *) files+=("$1") ;;
    esac
    shift
done
r=$GH/$tag
case $what in
    view)
        [[ -d $r ]] || exit 1
        if [[ $json == isDraft ]]; then
            [[ -e $r/draft ]] && echo true || echo false
        elif [[ $json == assets ]]; then
            for f in $r/assets/*; do
                [[ -e $f ]] || continue
                echo "${f##*/} $(stat -c %s $f) sha256:$(sha256sum $f | cut -d' ' -f1)"
            done
        fi ;;
    create)
        [[ ! -d $r ]] || exit 1
        mkdir -p $r/assets
        ((!draft)) || touch $r/draft ;;
    upload)
        for f in "${files[@]}"; do
            [[ ! -f $GH/fail || ${f##*/} != $(cat $GH/fail) ]] || exit 1
            cp "$f" $r/assets/
            echo "uploaded $tag ${f##*/}" >>$GH/log
        done ;;
    delete-asset) rm $r/assets/${files[0]} ;;
    edit)
        rm -f $r/draft
        ((!latest)) || ln -sfn $tag/assets $GH/latest ;;
    download) for p in "${patterns[@]}"; do cp $r/assets/$p $dir/; done ;;
esac
"#;

struct Shop {
    dir: PathBuf,
    gpg: Gpg,
}

impl Shop {
    fn new(name: &str) -> Shop {
        let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join(format!("shop-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let s = Shop { dir, gpg: Gpg::new(name) };
        let repo = s.dir.join("repo");
        let utils = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../utils");
        for f in ["release.sh", "build-forge-2.sh"] {
            write(repo.join("utils").join(f), read(utils.join(f)));
        }
        for n in NAMES {
            write(repo.join(format!("apps/{n}/PKGBUILD")), format!("pkgname={n}\npkgver=1.0\npkgrel=1\n"));
        }
        s.gpg.make_key(&repo);
        ok(Command::new(RELEASE).env("REKINDLE_KEY_PASSWORD", "").arg("keygen").arg(s.dir.join("key")).arg(s.dir.join("key.pub")));
        write(repo.join("apps/rekindle/data/keys/forge.pub"), read(s.dir.join("key.pub")));
        write(s.dir.join("bin/gh"), GH);
        ok(Command::new("chmod").arg("+x").arg(s.dir.join("bin/gh")));
        std::fs::create_dir_all(s.dir.join("gh")).unwrap();
        ok(Command::new("git").arg("init").arg("-q").arg(&repo));
        s
    }

    /// A release in which `changed` have new sources.
    fn publish(&self, version: &str, pkgrel: &str, changed: &[&str]) -> Output {
        let repo = self.dir.join("repo");
        // As the real build does, a second run for the same commit hands in the
        // same files.
        let built = self.dir.join(format!("built-{version}"));
        let again = built.exists();
        std::fs::create_dir_all(&built).unwrap();
        for n in NAMES {
            if changed.contains(&n) {
                write(repo.join(format!("apps/{n}/PKGBUILD")), format!("pkgname={n}\npkgver=1.0\npkgrel=1\n# {version}\n"));
            }
            // rekindle is built for every release.
            if !again && (changed.contains(&n) || n == "rekindle") {
                let path = format!("usr/bin/forge-{n}");
                package(&built, n, &format!("1.0-{pkgrel}"), &[(&path, &body(n, version))], &[]);
            }
        }
        let git = |args: &[&str]| {
            ok(Command::new("git").arg("-C").arg(&repo).args(["-c", "user.name=t", "-c", "user.email=t@t"]).args(args))
        };
        git(&["add", "-A"]);
        git(&["commit", "-qm", "x", "--allow-empty"]);
        let mut c = Command::new("bash");
        c.arg(repo.join("utils/release.sh"))
            .arg(version)
            .arg("--key").arg(self.dir.join("key"))
            .arg("--public").arg(repo.join("apps/rekindle/data/keys/forge.pub"))
            .arg("--gpg-home").arg(self.gpg.home())
            .env("PATH", format!("{}:{}", self.dir.join("bin").display(), self.gpg.path()))
            .env("GH", self.dir.join("gh"))
            .env("FORGE_GITHUB_REPO", "test/forge")
            .env("REKINDLE_KEY_PASSWORD", "")
            .env("FORGE_RELEASE_OUT", self.dir.join("out"))
            .env("FORGE_RELEASE_PACKAGES", NAMES.join(" "))
            .env("FORGE_RELEASE_PREBUILT", &built)
            .env("FORGE_RELEASE_TOOL", RELEASE)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let mut child = c.spawn().unwrap();
        let _ = writeln!(child.stdin.take().unwrap(), "{version}");
        child.wait_with_output().unwrap()
    }

    fn gh(&self, path: &str) -> PathBuf {
        self.dir.join("gh").join(path)
    }
}

const NAMES: [&str; 3] = ["cinder", "etch", "rekindle"];

/// A computer with a pacman keyring of its own, in a short folder.
struct Root(PathBuf);

const CONF: &str = "[options]\nArchitecture = auto\nLocalFileSigLevel = Optional\nIgnorePkg = held\n#[core]\n\n  # mine\n";

impl Root {
    fn new(name: &str, keyring: &Path) -> Root {
        let r = Root(PathBuf::from(format!("/tmp/fk-root-{name}-{}", std::process::id())));
        let _ = std::fs::remove_dir_all(&r.0);
        for d in ["var/lib/pacman", "var/log", "var/cache", "etc/pacman.d", "usr/share/pacman/keyrings"] {
            std::fs::create_dir_all(r.0.join(d)).unwrap();
        }
        for f in ["forge.gpg", "forge-trusted"] {
            std::fs::copy(keyring.join(f), r.0.join("usr/share/pacman/keyrings").join(f)).unwrap();
        }
        write(r.0.join("usr/share/pacman/keyrings/forge-revoked"), "");
        write(r.conf(), format!("{CONF}[extra]\nServer = file:///nowhere"));
        write(r.0.join("etc/pacman.d/forge-mirrorlist"), "Server = file:///nowhere\n");
        r
    }

    fn conf(&self) -> PathBuf {
        self.0.join("etc/pacman.conf")
    }

    fn init_keyring(&self) {
        ok(Command::new("pacman-key").arg("--gpgdir").arg(self.0.join("etc/pacman.d/gnupg")).arg("--init"));
    }

    fn repo(&self, what: &str) -> Output {
        let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../packages/forge-keyring/repo");
        Command::new("bash").arg(script).arg(what).env("FORGE_ROOT", &self.0).output().unwrap()
    }

    /// pacman with this computer's configuration, its [forge-os] Server
    /// pointed at `server`, and no other repository.
    fn pacman(&self, server: &Path, args: &[&str]) -> Output {
        write(self.0.join("etc/pacman.d/forge-mirrorlist"), format!("Server = file://{}\n", server.display()));
        let conf = read(self.conf())
            .replace("Include = /etc", &format!("Include = {}/etc", self.0.display()))
            .replace("[extra]\nServer = file:///nowhere", "");
        write(self.0.join("test.conf"), conf);
        Command::new("/usr/bin/pacman")
            .args(["--disable-sandbox", "--noconfirm"])
            .arg("--root").arg(&self.0)
            .arg("--dbpath").arg(self.0.join("var/lib/pacman"))
            .arg("--gpgdir").arg(self.0.join("etc/pacman.d/gnupg"))
            .arg("--logfile").arg(self.0.join("var/log/pacman.log"))
            .arg("--cachedir").arg(self.0.join("var/cache"))
            .arg("--config").arg(self.0.join("test.conf"))
            .args(args)
            .output()
            .unwrap()
    }
}

impl Drop for Root {
    fn drop(&mut self) {
        let _ = Command::new("gpgconf").arg("--homedir").arg(self.0.join("etc/pacman.d/gnupg")).args(["--kill", "all"]).status();
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn good(out: Output) -> String {
    assert!(out.status.success(), "{}", text(&out));
    text(&out)
}

fn flat(from: &Path, name: &str) -> PathBuf {
    let to = from.parent().unwrap().join(name);
    let _ = std::fs::remove_dir_all(&to);
    ok(Command::new("cp").arg("-r").arg(from).arg(&to));
    to
}

#[test]
fn pacman_takes_every_package_from_the_newest_release() {
    let s = Shop::new("feed");
    good(s.publish("2.0", "1", &["cinder", "etch"]));
    let first = bytes(s.gh("v2.0/assets/cinder-1.0-1-any.pkg.tar.zst"));

    // The upload of 2.1 breaks off: nothing changes for anyone, and the same
    // command finishes it.
    write(s.gh("fail"), "forge-os.db");
    let out = s.publish("2.1", "2", &["etch"]);
    assert!(!out.status.success() && text(&out).contains("still a draft"), "{}", text(&out));
    assert!(s.gh("v2.1/draft").exists());
    assert_eq!(std::fs::read_link(s.gh("latest")).unwrap(), PathBuf::from("v2.0/assets"));
    std::fs::remove_file(s.gh("fail")).unwrap();
    write(s.gh("v2.1/assets/left-over"), "x");
    write(s.gh("log"), "");
    good(s.publish("2.1", "2", &["etch"]));
    assert!(!s.gh("v2.1/draft").exists() && !s.gh("v2.1/assets/left-over").exists());
    let log = read(s.gh("log"));
    assert!(log.contains("uploaded v2.1 forge-os.db\n"), "{log}");
    assert!(!log.contains("uploaded v2.1 etch-"), "sent again: {log}");
    // Published, then the list.
    assert!(log.find("release edit v2.1").unwrap() < log.find("uploaded feed channel-stable.json").unwrap(), "{log}");
    let out = s.publish("2.1", "2", &["etch"]);
    assert!(!out.status.success() && text(&out).contains("already published"), "{}", text(&out));

    good(s.publish("2.2", "3", &[]));
    // cinder has not changed in two releases: the very same file and signature.
    assert_eq!(bytes(s.gh("latest/cinder-1.0-1-any.pkg.tar.zst")), first);
    assert_eq!(bytes(s.gh("latest/cinder-1.0-1-any.pkg.tar.zst.sig")), bytes(s.gh("v2.0/assets/cinder-1.0-1-any.pkg.tar.zst.sig")));
    let release = read(s.gh("latest/release.json"));
    assert!(release.contains("\"tag\": \"v2.0\""), "Rekindle still takes it from where it was: {release}");

    // A computer on 2.0 that never saw 2.1.
    let pc = Root::new("skip", &s.dir.join("repo/packages/forge-keyring"));
    pc.init_keyring();
    let before = bytes(pc.conf());
    good(pc.repo("add"));
    let added = read(pc.conf());
    assert!(added.find("[forge-os]").unwrap() < added.find("[extra]").unwrap(), "{added}");
    good(pc.pacman(&s.gh("v2.0/assets"), &["-Sy"]));
    good(pc.pacman(&s.gh("v2.0/assets"), &["-S", "etch", "rekindle"]));
    good(pc.pacman(&s.gh("latest"), &["-Syu"]));
    good(pc.pacman(&s.gh("latest"), &["-S", "cinder"]));
    let got = good(pc.pacman(&s.gh("latest"), &["-Q"]));
    assert!(got.contains("cinder 1.0-1") && got.contains("etch 1.0-2") && got.contains("rekindle 1.0-3"), "{got}");
    assert!(good(pc.repo("remove")).is_empty() && bytes(pc.conf()) == before);

    // What is not signed by that key is not taken.
    let pc = Root::new("bad", &s.dir.join("repo/packages/forge-keyring"));
    pc.init_keyring();
    good(pc.repo("add"));
    let refused = |name: &str, change: &dyn Fn(&Path), args: &[&str], why: &str| {
        let server = flat(&s.gh("v2.2/assets"), name);
        change(&server);
        let _ = std::fs::remove_dir_all(pc.0.join("var/lib/pacman/sync"));
        let _ = std::fs::remove_dir_all(pc.0.join("var/cache"));
        std::fs::create_dir_all(pc.0.join("var/cache")).unwrap();
        let mut out = pc.pacman(&server, &["-Sy"]);
        if out.status.success() {
            out = pc.pacman(&server, args);
        }
        assert!(!out.status.success() && text(&out).contains(why), "{name}: {}", text(&out));
    };
    let package = "cinder-1.0-1-any.pkg.tar.zst";
    refused("no-db-sig", &|d| std::fs::remove_file(d.join("forge-os.db.sig")).unwrap(), &["-S", "cinder"], "forge-os");
    refused("wrong-db-sig", &|d| { std::fs::copy(d.join(format!("{package}.sig")), d.join("forge-os.db.sig")).unwrap(); }, &["-S", "cinder"], "forge-os");
    refused("no-sig", &|d| std::fs::remove_file(d.join(format!("{package}.sig"))).unwrap(), &["-S", "cinder"], "pkg.tar.zst.sig");
    refused("wrong-sig", &|d| { std::fs::copy(d.join("forge-os.db.sig"), d.join(format!("{package}.sig"))).unwrap(); }, &["-S", "cinder"], "signature");
}

#[test]
fn the_repository_is_added_only_when_its_key_is_trusted_and_leaves_no_trace() {
    let s = Shop::new("conf");
    let keyring = s.dir.join("repo/packages/forge-keyring");
    let pc = Root::new("conf", &keyring);
    let conf = read(pc.conf());
    // No keyring yet, as while the image is built.
    good(pc.repo("add"));
    assert_eq!(read(pc.conf()), conf);
    pc.init_keyring();
    // A key that is not there to be trusted.
    let trusted = pc.0.join("usr/share/pacman/keyrings/forge-trusted");
    let real = read(&trusted);
    write(&trusted, format!("{}:4:\n", "0".repeat(40)));
    let out = pc.repo("add");
    assert!(!out.status.success(), "{}", text(&out));
    assert_eq!(read(pc.conf()), conf);
    write(&trusted, real);

    good(pc.repo("add"));
    let once = read(pc.conf());
    good(pc.repo("add"));
    assert_eq!(read(pc.conf()), once, "twice");
    let block = "# >>> forge-keyring\n[forge-os]\nSigLevel = Required DatabaseRequired\nInclude = /etc/pacman.d/forge-mirrorlist\n\n# <<< forge-keyring\n";
    assert_eq!(once, conf.replace("[extra]", &format!("{block}[extra]")));
    assert_eq!(read(pc.0.join("etc/pacman.conf.before-forge")), conf);
    good(pc.repo("remove"));
    assert_eq!(read(pc.conf()), conf, "no newline at the end, as before");

    // Someone who commented it out is left alone.
    let off = format!("{conf}\n#[forge-os]\n");
    write(pc.conf(), &off);
    good(pc.repo("add"));
    assert_eq!(read(pc.conf()), off);

    // The key is never replaced.
    let again = Command::new("bash")
        .arg(s.dir.join("repo/utils/make-package-key.sh"))
        .env("FORGE_PACKAGE_KEY_HOME", s.gpg.dir.join("other"))
        .output()
        .unwrap();
    assert!(!again.status.success() && text(&again).contains("not replaced"), "{}", text(&again));
}

#[test]
fn nothing_is_published_without_the_package_key() {
    let s = Shop::new("nokey");
    let keyring = s.dir.join("repo/packages/forge-keyring");
    std::fs::rename(keyring.join("forge.gpg"), s.dir.join("away")).unwrap();
    let out = s.publish("2.0", "1", &["cinder", "etch"]);
    assert!(!out.status.success() && text(&out).contains("make-package-key"), "{}", text(&out));
    std::fs::rename(s.dir.join("away"), keyring.join("forge.gpg")).unwrap();
    std::fs::rename(s.gpg.home(), s.gpg.dir.join("away")).unwrap();
    let out = s.publish("2.0", "1", &["cinder", "etch"]);
    assert!(!out.status.success() && text(&out).contains("secret half"), "{}", text(&out));
    assert!(!s.gh("v2.0").exists());
}

#[test]
fn the_note_is_silent_inside_rekindle() {
    let note = Path::new(env!("CARGO_MANIFEST_DIR")).join("data/pacman-note");
    let said = |env: Option<&str>| {
        let mut c = Command::new("sh");
        c.arg(&note).env_remove("REKINDLE_RUN");
        if let Some(v) = env {
            c.env("REKINDLE_RUN", v);
        }
        text(&c.output().unwrap())
    };
    assert!(said(None).contains("safer way"));
    assert_eq!(said(Some("1")), "");
}
