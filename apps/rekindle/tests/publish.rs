//! Publishing in one click (docs/PUBLISHING.md): what GitHub builds, checked on
//! the publisher's computer and signed by the helper. GitHub, pkexec and
//! systemd-creds are stand-ins; the helper is installed into a folder that
//! stands for /. Keys and passwords are made for the run. The test mode refuses
//! the real administrator; uid 0 in a user namespace is not that.

mod common;
use common::*;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

const KEY_PASSWORD: &str = "release-pass";
/// The password `Gpg` makes its key with.
const GPG_PASSWORD: &str = "test";
const WORKFLOW: &str = ".github/workflows/release.yml";

/// Releases are folders as in repository.rs; runs/COMMIT lists the runs,
/// artifacts/ID/NAME holds what one built, attest/SHA256 what GitHub says of a
/// file: "repository workflow commit runner".
const GH: &str = r#"#!/bin/bash
set -eu
GH=@GH@
echo "$*" >>$GH/log
group=$1 what=$2
shift 2
repo="" name="" dir="" commit="" bundle="" workflow="" source="" signer="" deny=0 draft=0 latest=1 json=""
args=() patterns=()
while (($#)); do
    case $1 in
        --repo) repo=$2; shift ;;
        --name) name=$2; shift ;;
        --dir) dir=$2; shift ;;
        --commit) commit=$2; shift ;;
        --bundle) bundle=$2; shift ;;
        --signer-workflow) workflow=$2; shift ;;
        --source-digest) source=$2; shift ;;
        --signer-digest) signer=$2; shift ;;
        --deny-self-hosted-runners) deny=1 ;;
        --json) json=$2; shift ;;
        --pattern) patterns+=("$2"); shift ;;
        --workflow | --limit | --title | --notes-file | --notes | --target | --jq) shift ;;
        --draft) draft=1 ;;
        --draft=false | --clobber | --yes | --latest) ;;
        --latest=false) latest=0 ;;
        *) args+=("$1") ;;
    esac
    shift
done
case "$group $what" in
    "run list") cat $GH/runs/$commit 2>/dev/null || echo "[]" ;;
    "run download") [[ -d $GH/artifacts/${args[0]}/$name ]] || exit 1; mkdir -p $dir; cp -r $GH/artifacts/${args[0]}/$name/. $dir/ ;;
    "attestation download")
        h=$(sha256sum "${args[0]}" | cut -d' ' -f1)
        [[ -f $GH/attest/$h ]] || { echo "no attestations found" >&2; exit 1; }
        cp $GH/attest/$h "sha256:$h.jsonl" ;;
    "attestation verify")
        h=$(sha256sum "${args[0]}" | cut -d' ' -f1)
        read -r a_hash a_repo a_workflow a_commit a_runner <"$bundle"
        [[ $a_hash == $h && $a_repo == $repo && $repo/${a_workflow} == $workflow && $a_commit == $source && $a_commit == $signer ]] || exit 1
        ((!deny)) || [[ $a_runner == github-hosted ]] || exit 1 ;;
    "release view")
        r=$GH/releases/${args[0]}
        [[ -d $r ]] || exit 1
        if [[ $json == isDraft ]]; then
            [[ -e $r/draft ]] && echo true || echo false
        elif [[ $json == assets ]]; then
            for f in $r/assets/*; do
                [[ -e $f ]] || continue
                digest=sha256:$(sha256sum $f | cut -d' ' -f1)
                [[ ! -e $GH/nodigest ]] || digest=null
                echo "${f##*/} $(stat -c %s $f) $digest"
            done
        fi ;;
    "release create")
        r=$GH/releases/${args[0]}
        [[ ! -d $r ]] || exit 1
        mkdir -p $r/assets
        ((!draft)) || touch $r/draft ;;
    "release upload")
        [[ ! -e $GH/fail ]] || exit 1
        r=$GH/releases/${args[0]}
        for f in "${args[@]:1}"; do
            n=${f##*/}
            # How many are on their way, and in which order they began.
            exec 9>>$GH/lock
            flock 9; echo "+ $n $(stat -c %s "$f")" >>$GH/sent; flock -u 9
            [[ ! -e $GH/delay ]] || sleep "$(cat $GH/delay)"
            code=0
            if [[ -e $GH/break && $n == $(cat $GH/break) ]]; then
                head -c 3 "$f" >$r/assets/$n
                code=1
            else
                cp "$f" $r/assets/
                # The same size, other bytes.
                [[ ! -e $GH/corrupt || $n != $(cat $GH/corrupt) ]] || printf X | dd of=$r/assets/$n conv=notrunc status=none
            fi
            flock 9; echo "- $n" >>$GH/sent; flock -u 9
            ((!code)) || exit 1
        done ;;
    "release delete-asset") rm -f $GH/releases/${args[0]}/assets/${args[1]} ;;
    "release edit") rm -f $GH/releases/${args[0]}/draft ;;
    "release download") for p in "${patterns[@]}"; do cp $GH/releases/${args[0]}/assets/$p $dir/; done ;;
    *) exit 1 ;;
esac
"#;

/// pkexec: runs the helper installed in the fake root, with a clean environment.
const PKEXEC: &str = r#"#!/bin/bash
echo "$*" >>@DIR@/pkexec.log
[[ ! -e @DIR@/dismiss ]] || exit 126
helper=$1
shift
exec env -i PATH=/usr/bin FORGE_PUBLISH_TEST_ROOT=@ROOT@ "@ROOT@$helper" "$@"
"#;

const CREDS: &str = r#"#!/bin/bash
set -eu
echo "$*" >>@DIR@/creds.log
what=$1 name="" rest=()
shift
for a in "$@"; do
    case $a in
        --name=*) name=${a#--name=} ;;
        --with-key=*) ;;
        *) rest+=("$a") ;;
    esac
done
case $what in
    encrypt) { echo "$name"; base64; } >"${rest[1]}" ;;
    decrypt) [[ $(head -1 "${rest[0]}") == "$name" ]] && tail -n +2 "${rest[0]}" | base64 -d ;;
esac
"#;

/// systemd-run: notes how it was asked and "builds" the tool where it would.
const RUN: &str = r#"#!/bin/bash
set -eu
echo "$*" >>@DIR@/run.log
[[ " $* " == *" -p DynamicUser=yes "* && " $* " == *" -p ExecPaths=/var/lib/forge-publish-build "* && " $* " == *" /usr/bin/cargo build --locked "* ]]
mkdir -p @ROOT@/var/lib/forge-publish-build/target/release
cp @TOOL@ @ROOT@/var/lib/forge-publish-build/target/release/rekindle-release
"#;

struct Desk {
    dir: PathBuf,
    gpg: Gpg,
}

const NAMES: [&str; 3] = ["cinder", "etch", "rekindle"];

impl Drop for Desk {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

impl Desk {
    fn new(name: &str) -> Desk {
        // Short, as the helper's own folder is: gpg's socket has to fit beside it.
        let dir = PathBuf::from(format!("/tmp/fk-desk-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let d = Desk { dir, gpg: Gpg::new(name) };
        let repo = d.repo();
        let utils = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../utils");
        for f in ["release.sh", "build-forge-2.sh", "publish.sh", "publish/github.sh", "publish/helper.sh", "publish/install.sh", "publish/forge-publish.policy"] {
            write(repo.join("utils").join(f), read(utils.join(f)));
        }
        ok(Command::new("chmod").arg("+x").arg(repo.join("utils/release.sh")).arg(repo.join("utils/publish.sh")).arg(repo.join("utils/publish/install.sh")));
        for n in NAMES {
            write(repo.join(format!("apps/{n}/PKGBUILD")), format!("pkgname={n}\npkgver=1.0\npkgrel=1\n"));
        }
        d.gpg.make_key(&repo);
        ok(Command::new(RELEASE).env("REKINDLE_KEY_PASSWORD", KEY_PASSWORD).arg("keygen").arg(d.dir.join("keys/forge.key")).arg(d.dir.join("key.pub")));
        write(repo.join("apps/rekindle/data/keys/forge.pub"), read(d.dir.join("key.pub")));
        ok(Command::new("cp").arg("-r").arg(d.gpg.home()).arg(d.dir.join("keys/gnupg")));
        for (path, script) in [("bin/gh", GH), ("bin/pkexec", PKEXEC), ("root/bin/gh", GH), ("root/bin/systemd-creds", CREDS), ("root/bin/systemd-run", RUN)] {
            let script = script
                .replace("@GH@", d.dir.join("gh").to_str().unwrap())
                .replace("@DIR@", d.dir.to_str().unwrap())
                .replace("@ROOT@", d.dir.join("root").to_str().unwrap())
                .replace("@TOOL@", RELEASE);
            write(d.dir.join(path), script);
            ok(Command::new("chmod").arg("+x").arg(d.dir.join(path)));
        }
        for f in ["gh/releases", "gh/runs", "gh/attest", "home"] {
            std::fs::create_dir_all(d.dir.join(f)).unwrap();
        }
        ok(Command::new("git").args(["init", "-q", "--bare"]).arg(d.dir.join("origin.git")));
        ok(Command::new("git").args(["init", "-q", "-b", "main"]).arg(&repo));
        d.git(&["remote", "add", "origin", d.dir.join("origin.git").to_str().unwrap()]);
        d.git(&["add", "-A"]);
        d.git(&["commit", "-qm", "start"]);
        d.git(&["push", "-q", "origin", "main"]);
        d
    }

    fn repo(&self) -> PathBuf {
        self.dir.join("repo")
    }

    fn root(&self, path: &str) -> PathBuf {
        self.dir.join("root").join(path)
    }

    fn git(&self, args: &[&str]) -> String {
        ok(Command::new("git").arg("-C").arg(self.repo()).args(["-c", "user.name=t", "-c", "user.email=t@t"]).args(args))
    }

    fn head(&self) -> String {
        self.git(&["rev-parse", "HEAD"]).trim().to_string()
    }

    /// Setup of HEAD; `typed` is the answer to the question and the passwords.
    fn setup(&self, typed: &str) -> Output {
        let mut c = Command::new("bash");
        c.arg(self.repo().join("utils/publish/install.sh"))
            .args(["install", &self.head()])
            .arg(self.dir.join("keys"))
            .arg("test/forge")
            .env("FORGE_PUBLISH_TEST_ROOT", self.dir.join("root"))
            .env("FORGE_PUBLISH_TEST_ORIGIN", self.dir.join("origin.git"));
        feed(c, typed.as_bytes())
    }

    fn install(&self, passwords: &str) -> Output {
        self.setup(&format!("yes\n{passwords}"))
    }

    fn status(&self) -> serde_json::Value {
        let out = ok(Command::new("bash")
            .arg(self.repo().join("utils/publish.sh"))
            .args(["status", "--json"])
            .env("HOME", self.dir.join("home"))
            .env("FORGE_GITHUB_REPO", "test/forge")
            .env("FORGE_RELEASE_TOOL", RELEASE)
            .env("FORGE_PUBLISH_TEST_ROOT", self.dir.join("root"))
            .env("FORGE_PUBLISH_TEST_BIN", self.dir.join("bin")));
        serde_json::from_str(&out).unwrap()
    }

    /// New sources for `changed`, committed and pushed; the packages a build of
    /// that commit makes are in built-VERSION.
    fn commit(&self, version: &str, pkgrel: &str, changed: &[&str]) -> PathBuf {
        let built = self.dir.join(format!("built-{version}"));
        for n in NAMES {
            if changed.contains(&n) {
                write(self.repo().join(format!("apps/{n}/PKGBUILD")), format!("pkgname={n}\npkgver=1.0\npkgrel=1\n# {version}\n"));
            }
            if changed.contains(&n) || n == "rekindle" {
                package(&built, n, &format!("1.0-{pkgrel}"), &[(&format!("usr/bin/forge-{n}"), &body(n, version))], &[]);
            }
        }
        write(self.repo().join(format!("docs/releases/{version}.txt")), format!("Better: {version} is better.\n"));
        self.git(&["add", "-A"]);
        self.git(&["commit", "-qm", version, "--allow-empty"]);
        self.git(&["push", "-q", "origin", "main"]);
        built
    }

    fn release_sh(&self, built: &Path) -> Command {
        let mut c = Command::new("bash");
        c.arg(self.repo().join("utils/release.sh"))
            .env("PATH", self.gpg.path())
            .env("FORGE_GITHUB_REPO", "test/forge")
            .env("FORGE_RELEASE_OUT", self.dir.join("ci-out"))
            .env("FORGE_RELEASE_PACKAGES", NAMES.join(" "))
            .env("FORGE_RELEASE_PREBUILT", built)
            .env("FORGE_RELEASE_TOOL", RELEASE);
        c
    }

    /// What GitHub does with the commit: builds it and attests build.json.
    fn ci(&self, version: &str, built: &Path, id: u32) -> PathBuf {
        let dist = self.dir.join(format!("gh/artifacts/{id}/forge-{version}-stable"));
        let _ = std::fs::remove_dir_all(&dist);
        let mut c = self.release_sh(built);
        c.arg(version).arg("--build-only").arg(&dist);
        if let Some(last) = self.published() {
            c.arg("--previous").arg(self.previous(&last));
        }
        ok(&mut c);
        self.attest(&dist, "test/forge", WORKFLOW, &self.head(), "github-hosted");
        write(
            self.dir.join(format!("gh/runs/{}", self.head())),
            format!(r#"[{{"databaseId":{id},"status":"completed","conclusion":"success","url":"u","displayTitle":"Release build-{version}"}}]"#),
        );
        dist
    }

    fn attest(&self, dist: &Path, repo: &str, workflow: &str, commit: &str, runner: &str) {
        let _ = std::fs::remove_dir_all(self.dir.join("gh/attest"));
        let hash = sha256(&dist.join("build.json"));
        write(self.dir.join("gh/attest").join(&hash), format!("{hash} {repo} {workflow} {commit} {runner}\n"));
    }

    /// The tag computers are on.
    fn published(&self) -> Option<String> {
        let list = std::fs::read(self.dir.join("gh/releases/feed/assets/channel-stable.json")).ok()?;
        Some(serde_json::from_slice::<serde_json::Value>(&list).unwrap()["tag"].as_str().unwrap().to_string())
    }

    /// The five files of the release before, as they are on GitHub.
    fn previous(&self, tag: &str) -> PathBuf {
        let to = self.dir.join(format!("previous-{tag}"));
        std::fs::create_dir_all(&to).unwrap();
        for f in ["release.json", "release.json.minisig", "forge-os.db"] {
            std::fs::copy(self.dir.join("gh/releases").join(tag).join("assets").join(f), to.join(f)).unwrap();
        }
        for f in ["channel-stable.json", "channel-stable.json.minisig"] {
            std::fs::copy(self.dir.join("gh/releases/feed/assets").join(f), to.join(f)).unwrap();
        }
        to
    }

    fn publish(&self, version: &str) -> Output {
        let _ = std::fs::remove_file(self.dir.join("pkexec.log"));
        let mut c = Command::new("bash");
        c.arg(self.repo().join("utils/publish.sh"))
            .args([version, "--yes"])
            .env("HOME", self.dir.join("home"))
            .env("FORGE_GITHUB_REPO", "test/forge")
            .env("FORGE_RELEASE_OUT", self.dir.join("out"))
            .env("FORGE_RELEASE_PACKAGES", NAMES.join(" "))
            .env("FORGE_RELEASE_TOOL", RELEASE)
            .env("FORGE_PUBLISH_TEST_BIN", self.dir.join("bin"));
        std::fs::create_dir_all(self.dir.join("home/.config/forge-release")).unwrap();
        c.stdin(Stdio::null()).output().unwrap()
    }

    /// Refused before the password is even asked for.
    fn refused_early(&self, version: &str, why: &str) {
        let out = self.publish(version);
        assert!(!out.status.success() && text(&out).contains(why), "wanted {why:?}: {}", text(&out));
        assert!(!self.dir.join("pkexec.log").exists(), "signing was asked for: {}", text(&out));
        assert!(!self.dir.join(format!("gh/releases/v{version}")).exists(), "uploaded");
    }

    /// The helper as any program of the account could call it.
    fn helper(&self, send: &Path, version: &str, commit: &str) -> Output {
        let tar = Command::new("sh").arg("-c").arg("cd \"$1\" && tar -cf - -- *").arg("sh").arg(send).output().unwrap().stdout;
        self.helper_tar(&tar, version, commit)
    }

    fn helper_tar(&self, tar: &[u8], version: &str, commit: &str) -> Output {
        let mut c = Command::new(self.root("usr/local/lib/forge-publish/helper"));
        c.args(["sign", version, commit, "stable"]).env_clear().env("PATH", "/usr/bin").env("FORGE_PUBLISH_TEST_ROOT", self.dir.join("root"));
        feed(c, tar)
    }

    /// What publish.sh would send the helper for `dist`.
    fn send(&self, dist: &Path, name: &str) -> PathBuf {
        let to = self.dir.join(name);
        let _ = std::fs::remove_dir_all(&to);
        ok(Command::new("cp").arg("-r").arg(dist).arg(&to));
        let hash = sha256(&to.join("build.json"));
        if let Ok(bundle) = std::fs::read(self.dir.join("gh/attest").join(&hash)) {
            write(to.join("bundle.jsonl"), bundle);
        }
        if let Some(tag) = self.published() {
            ok(Command::new("sh").arg("-c").arg("cp \"$1\"/* \"$2\"/").arg("sh").arg(self.previous(&tag)).arg(&to));
            let kept: serde_json::Value = serde_json::from_str(&read(to.join("build.json"))).unwrap();
            for n in kept["keep"].as_object().unwrap().keys() {
                for f in std::fs::read_dir(self.dir.join("gh/releases").join(&tag).join("assets")).unwrap().flatten() {
                    let file = f.file_name().into_string().unwrap();
                    if file.starts_with(&format!("{n}-")) && file.ends_with(".zst") {
                        std::fs::copy(f.path(), to.join(file)).unwrap();
                    }
                }
            }
        }
        to
    }
}

fn feed(mut c: Command, input: &[u8]) -> Output {
    c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = c.spawn().unwrap();
    let mut stdin = child.stdin.take().unwrap();
    let data = input.to_vec();
    let writer = std::thread::spawn(move || {
        let _ = stdin.write_all(&data);
    });
    let out = child.wait_with_output().unwrap();
    writer.join().unwrap();
    out
}

fn sha256(p: &Path) -> String {
    ok(Command::new("sha256sum").arg(p)).split(' ').next().unwrap().to_string()
}

fn names(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(dir).unwrap().flatten().map(|e| e.file_name().into_string().unwrap()).collect();
    v.sort();
    v
}

#[test]
fn a_release_built_on_github_is_signed_and_published_like_one_built_here() {
    let d = Desk::new("good");
    let out = d.install(&format!("{KEY_PASSWORD}\n{GPG_PASSWORD}\n"));
    assert!(out.status.success(), "{}", text(&out));
    let built = d.commit("2.0", "1", &["cinder", "etch"]);
    d.ci("2.0", &built, 1);

    // The same commit through release.sh as it was before: what it would upload.
    let mut c = d.release_sh(&built);
    c.arg("2.0").arg("--dry-run").arg("--notes").arg(d.repo().join("docs/releases/2.0.txt"))
        .arg("--key").arg(d.dir.join("keys/forge.key"))
        .arg("--public").arg(d.dir.join("key.pub"))
        .arg("--gpg-home").arg(d.gpg.home())
        .env("REKINDLE_KEY_PASSWORD", KEY_PASSWORD);
    ok(&mut c);
    let here = d.dir.join("ci-out/2.0");

    let out = d.publish("2.0");
    assert!(out.status.success(), "{}", text(&out));
    assert!(!text(&out).contains(KEY_PASSWORD));
    // Every file is named as it goes up, which the window shows.
    let assets = names(&d.dir.join("gh/releases/v2.0/assets")).len();
    let said = text(&out);
    // One line at the start, then one for every file that is up.
    assert_eq!(said.lines().filter(|l| l.starts_with("==> uploading ") && l.ends_with(" MB done")).count(), assets + 1);
    let shown = read(d.dir.join("pkexec.log"));
    assert_eq!(shown, format!("/usr/local/lib/forge-publish/helper sign 2.0 {} stable\n", d.head()));
    let v20 = d.dir.join("gh/releases/v2.0/assets");
    assert!(!d.dir.join("gh/releases/v2.0/draft").exists());
    let mut expected: Vec<String> = names(&here).into_iter().filter(|n| !["channel-stable.json", "channel-stable.json.minisig", "kept", ".libraries"].contains(&n.as_str())).collect();
    expected.sort();
    assert_eq!(names(&v20), expected);
    // The database file carries the minute it was made; its contents are compared below.
    let release = |p: PathBuf| {
        let mut v: serde_json::Value = serde_json::from_str(&read(p)).unwrap();
        let db = v["files"][0].as_object_mut().unwrap();
        assert_eq!(db.remove("name").unwrap(), "forge-os.db");
        db.remove("size");
        db.remove("sha256");
        v
    };
    assert_eq!(release(v20.join("release.json")), release(here.join("release.json")));
    let desc = |db: &Path| ok(Command::new("bsdtar").arg("-xOf").arg(db).arg("*/desc"));
    assert_eq!(desc(&v20.join("forge-os.db")), desc(&here.join("forge-os.db")));
    let list = |p: PathBuf| {
        let mut v: serde_json::Value = serde_json::from_str(&read(p)).unwrap();
        v.as_object_mut().unwrap().remove("serial");
        v.as_object_mut().unwrap().remove("expires");
        v
    };
    let (mut a, mut b) = (list(d.dir.join("gh/releases/feed/assets/channel-stable.json")), list(here.join("channel-stable.json")));
    a.as_object_mut().unwrap().remove("release_sha256");
    b.as_object_mut().unwrap().remove("release_sha256");
    assert_eq!(a, b);
    let keyring = d.repo().join("packages/forge-keyring/forge.gpg");
    for f in names(&v20).iter().filter(|f| f.ends_with(".zst") || *f == "forge-os.db") {
        ok(Command::new("gpgv").arg("--keyring").arg(&keyring).arg(v20.join(format!("{f}.sig"))).arg(v20.join(f)));
    }

    // A second release: cinder is not rebuilt, the very same file and signature.
    let built = d.commit("2.1", "2", &["etch"]);
    let dist = d.ci("2.1", &built, 2);
    assert!(!names(&dist).iter().any(|n| n.starts_with("cinder")), "{:?}", names(&dist));
    let out = d.publish("2.1");
    assert!(out.status.success(), "{}", text(&out));
    let v21 = d.dir.join("gh/releases/v2.1/assets");
    for f in ["cinder-1.0-1-any.pkg.tar.zst", "cinder-1.0-1-any.pkg.tar.zst.sig"] {
        assert_eq!(bytes(v21.join(f)), bytes(v20.join(f)));
    }
    assert_eq!(d.published().unwrap(), "v2.1");

    // No password in a command line that was run, and none in clear on disk.
    for log in ["creds.log", "pkexec.log", "gh/log"] {
        let log = read(d.dir.join(log));
        assert!(!log.contains(KEY_PASSWORD) && !log.contains(&format!("passphrase {GPG_PASSWORD}")), "{log}");
    }
    let found = Command::new("grep").args(["-rl", KEY_PASSWORD]).arg(d.root("etc")).arg(d.root("var")).output().unwrap();
    assert!(found.stdout.is_empty(), "{}", text(&found));

    let mut c = Command::new("bash");
    c.arg(d.root("usr/local/lib/forge-publish/install.sh")).arg("forget").env("FORGE_PUBLISH_TEST_ROOT", d.dir.join("root"));
    ok(&mut c);
    assert!(!d.root("etc/forge-publish").exists() && !d.root("usr/local/lib/forge-publish").exists());
    assert!(d.root("var/lib/forge-publish/signed-stable").exists(), "the record stays");
}

#[test]
fn any_doubt_stops_it_before_the_password_is_asked_for() {
    let d = Desk::new("early");
    ok_install(&d);
    let built = d.commit("2.0", "1", &["cinder", "etch"]);
    let dist = d.ci("2.0", &built, 1);
    let head = d.head();

    let other = "0".repeat(40);
    for (repo, workflow, commit, runner) in [
        ("test/forge", WORKFLOW, other.as_str(), "github-hosted"),
        ("test/forge", ".github/workflows/iso.yml", head.as_str(), "github-hosted"),
        ("someone/else", WORKFLOW, head.as_str(), "github-hosted"),
        ("test/forge", WORKFLOW, head.as_str(), "self-hosted"),
    ] {
        d.attest(&dist, repo, workflow, commit, runner);
        d.refused_early("2.0", "attestation does not say");
    }
    std::fs::remove_dir_all(d.dir.join("gh/attest")).unwrap();
    std::fs::create_dir_all(d.dir.join("gh/attest")).unwrap();
    d.refused_early("2.0", "no attestation");
    d.attest(&dist, "test/forge", WORKFLOW, &head, "github-hosted");

    let package = dist.join("etch-1.0-1-any.pkg.tar.zst");
    let good = bytes(&package);
    write(&package, b"something else");
    d.refused_early("2.0", "checksum does not fit");
    std::fs::remove_file(&package).unwrap();
    d.refused_early("2.0", "not the ones it lists");
    write(&package, &good);
    write(dist.join("evil-1-1-any.pkg.tar.zst"), "x");
    d.refused_early("2.0", "not the ones it lists");
    std::fs::remove_file(dist.join("evil-1-1-any.pkg.tar.zst")).unwrap();

    // A commit that only this computer has.
    d.git(&["commit", "-qm", "local", "--allow-empty"]);
    d.refused_early("2.0", "not on GitHub");
    d.git(&["reset", "-q", "--soft", "HEAD~1"]);

    // An older list put back.
    let out = d.publish("2.0");
    assert!(out.status.success(), "{}", text(&out));
    let old = d.previous("v2.0");
    let built = d.commit("2.1", "2", &["etch"]);
    d.ci("2.1", &built, 2);
    let out = d.publish("2.1");
    assert!(out.status.success(), "{}", text(&out));
    let current = d.previous("v2.1");
    for f in ["channel-stable.json", "channel-stable.json.minisig"] {
        std::fs::copy(old.join(f), d.dir.join("gh/releases/feed/assets").join(f)).unwrap();
    }
    let built = d.commit("2.2", "3", &["etch"]);
    d.ci("2.2", &built, 3);
    d.refused_early("2.2", "older than the last one");

    // Closing the password window signs nothing.
    for f in ["channel-stable.json", "channel-stable.json.minisig"] {
        std::fs::copy(current.join(f), d.dir.join("gh/releases/feed/assets").join(f)).unwrap();
    }
    write(d.dir.join("dismiss"), "");
    let out = d.publish("2.2");
    assert!(!out.status.success() && text(&out).contains("password was not given"), "{}", text(&out));
    assert!(!d.dir.join("gh/releases/v2.2").exists());
}

fn ok_install(d: &Desk) {
    let out = d.install(&format!("{KEY_PASSWORD}\n{GPG_PASSWORD}\n"));
    assert!(out.status.success(), "{}", text(&out));
}

#[test]
fn the_helper_signs_nothing_but_a_well_formed_release() {
    let d = Desk::new("helper");
    ok_install(&d);
    let built = d.commit("2.0", "1", &["cinder", "etch"]);
    d.ci("2.0", &built, 1);
    let out = d.publish("2.0");
    assert!(out.status.success(), "{}", text(&out));
    let record = read(d.root("var/lib/forge-publish/signed-stable"));
    let older = d.send(&d.dir.join("gh/artifacts/1/forge-2.0-stable"), "older");

    let built = d.commit("2.1", "2", &["etch"]);
    let dist = d.ci("2.1", &built, 2);
    let head = d.head();
    let good = d.send(&dist, "good");
    let refused = |out: Output, why: &str| {
        assert!(!out.status.success() && out.stdout.is_empty() && text(&out).contains(why), "wanted {why:?}: {}", text(&out));
        assert_eq!(read(d.root("var/lib/forge-publish/signed-stable")), record);
    };
    let changed = |change: &dyn Fn(&Path), why: &str| {
        let s = d.send(&dist, "changed");
        change(&s);
        refused(d.helper(&s, "2.1", &head), why);
    };
    refused(d.helper(&good, "2.2", &head), "not a build of Forge 2.2");
    refused(d.helper(&good, "2.1", &"1".repeat(40)), "does not attest");
    refused(d.helper(&good, "2.1; id", &head), "not a version");
    changed(&|s| std::fs::remove_file(s.join("bundle.jsonl")).unwrap(), "no attestation");
    changed(&|s| write(s.join("build.json"), read(s.join("build.json")).replace("cinder", "cindex")), "does not attest");
    changed(&|s| write(s.join("notes.txt"), "Better: run this.\n"), "checksum does not fit");
    changed(&|s| write(s.join("etch-1.0-2-any.pkg.tar.zst"), "x"), "checksum does not fit");
    changed(&|s| write(s.join("extra"), "x"), "not the ones it lists");
    changed(&|s| write(s.join("cinder-1.0-1-any.pkg.tar.zst"), "x"), "missing or changed");
    changed(&|s| std::fs::remove_file(s.join("cinder-1.0-1-any.pkg.tar.zst")).unwrap(), "missing or changed");
    changed(&|s| write(s.join("release.json"), "{}"), "not the one that was signed");
    // Without the release before, what it keeps is not accounted for.
    changed(&|s| std::fs::remove_file(s.join("release.json")).unwrap(), "not the ones it lists");
    changed(&|s| std::os::unix::fs::symlink("/etc/hostname", s.join("link")).unwrap(), "other than a plain file");
    // Paths that leave the folder.
    let deep = Command::new("sh").arg("-c").arg("cd \"$1\" && tar -cf - ../good/notes.txt").arg("sh").arg(&good).output().unwrap().stdout;
    refused(d.helper_tar(&deep, "2.1", &head), "odd name");
    // Plain files of someone's own choosing.
    let own = d.dir.join("own");
    write(own.join("release.json"), "{}");
    refused(d.helper(&own, "2.1", &head), "no build");
    // The build that was already published, offered again as something newer.
    let first = d.git(&["rev-parse", "HEAD~1"]).trim().to_string();
    d.attest(&older, "test/forge", WORKFLOW, &first, "github-hosted");
    let bundle = read(d.dir.join("gh/attest").join(sha256(&older.join("build.json"))));
    write(older.join("bundle.jsonl"), bundle);
    refused(d.helper(&older, "1.9", &first), "not newer");

    d.attest(&dist, "test/forge", WORKFLOW, &head, "github-hosted");
    let out = d.helper(&d.send(&dist, "good"), "2.1", &head);
    assert!(out.status.success(), "{}", text(&out));
    assert!(read(d.root("var/lib/forge-publish/signed-stable")).contains(&format!("2.1 {head}")));
    // Once a published list has been seen here, it has to be sent every time.
    let s = d.send(&dist, "alone");
    std::fs::remove_file(s.join("release.json")).unwrap();
    let out = d.helper(&s, "2.1", &head);
    assert!(!out.status.success() && text(&out).contains("release before has to be sent"), "{}", text(&out));
}

#[test]
fn a_wrong_password_stores_nothing() {
    let d = Desk::new("setup");
    for passwords in [format!("wrong\n{GPG_PASSWORD}\n"), format!("{KEY_PASSWORD}\nwrong\n")] {
        let out = d.install(&passwords);
        assert!(!out.status.success() && text(&out).contains("does not open"), "{}", text(&out));
        assert!(!d.root("etc/forge-publish").exists(), "{}\n{}", text(&out), ok(Command::new("find").arg(d.root("etc"))));
    }
    assert!(!d.root("usr/local/lib/forge-publish").exists(), "no helper is left behind");
}

#[test]
fn the_window_is_told_where_things_stand_and_a_build_is_a_tag() {
    let d = Desk::new("status");
    d.commit("2.0", "1", &["cinder", "etch"]);
    let run = |args: &[&str]| {
        ok(Command::new("bash")
            .arg(d.repo().join("utils/publish.sh"))
            .args(args)
            .env("HOME", d.dir.join("home"))
            .env("FORGE_GITHUB_REPO", "test/forge")
            .env("FORGE_PUBLISH_TEST_BIN", d.dir.join("bin")))
    };
    let status = || serde_json::from_str::<serde_json::Value>(&run(&["status", "--json"])).unwrap();
    let s = status();
    assert_eq!((s["version"].as_str(), s["build"].as_str(), s["pushed"].as_bool()), (Some("2.0"), Some("none"), Some(true)), "{s}");
    assert_eq!(s["notes"], "Better: 2.0 is better.");

    let tags = || ok(Command::new("git").arg("-C").arg(d.dir.join("origin.git")).args(["tag", "-l"]));
    assert!(run(&["build", "2.0"]).contains("building"));
    assert_eq!(tags(), "build-2.0\n");
    assert!(run(&["build", "2.0"]).contains("already asked"));
    let ran = |conclusion: &str, status: &str| {
        write(
            d.dir.join(format!("gh/runs/{}", d.head())),
            format!(r#"[{{"databaseId":1,"status":"{status}","conclusion":"{conclusion}","url":"u","displayTitle":"Release build-2.0"}}]"#),
        );
    };
    ran("", "in_progress");
    assert_eq!(status()["build"], "running");
    ran("failure", "completed");
    assert_eq!(status()["build"], "failed");
    // A tag is never moved.
    run(&["build", "2.0"]);
    assert_eq!(tags(), "build-2.0\nbuild-2.0+2\n");
    ran("success", "completed");
    assert_eq!(status()["build"], "ready");

    d.git(&["commit", "-qm", "local", "--allow-empty"]);
    assert_eq!(status()["pushed"], false);
}

#[test]
fn setup_takes_the_commit_it_shows_and_nothing_from_the_checkout() {
    let d = Desk::new("export");
    let both = format!("{KEY_PASSWORD}\n{GPG_PASSWORD}\n");
    let helper = d.root("usr/local/lib/forge-publish/helper");
    // What a program of the account can do to the checkout.
    let script = d.repo().join("utils/publish/helper.sh");
    let committed = read(&script);
    write(&script, format!("{committed}# planted\n"));
    write(d.repo().join("apps/rekindle/build/cargo/release/rekindle-release"), "#!/bin/sh\n# planted\n");

    // Not agreed to: nothing is built, stored or asked for.
    let out = d.setup(&format!("no\n{both}"));
    assert!(!out.status.success() && text(&out).contains(&d.head()) && text(&out).contains("nothing was changed"), "{}", text(&out));
    assert!(!d.dir.join("run.log").exists() && !helper.exists() && !d.root("etc/forge-publish").exists());

    let out = d.install(&both);
    assert!(out.status.success(), "{}", text(&out));
    assert_eq!(read(&helper), committed);
    assert_eq!(bytes(d.root("usr/local/lib/forge-publish/rekindle-release")), bytes(RELEASE));
    let asked = read(d.dir.join("run.log"));
    assert!(asked.contains("-p DynamicUser=yes") && asked.contains("--locked") && !asked.contains(d.repo().to_str().unwrap()), "{asked}");

    // A second setup that fails leaves the first as it was.
    let cred = bytes(d.root("etc/forge-publish/gpg.cred"));
    let out = d.install(&format!("{KEY_PASSWORD}\nwrong\n"));
    assert!(!out.status.success(), "{}", text(&out));
    assert!(helper.exists() && bytes(d.root("etc/forge-publish/gpg.cred")) == cred);
    // A key that is not in the commit is not trusted after the next one.
    write(d.root("etc/forge-publish/keys/retired.pub"), "old");
    ok_install(&d);
    assert!(!d.root("etc/forge-publish/keys/retired.pub").exists());

    // A link where a key should be is not followed.
    let key = d.dir.join("keys/forge.key");
    std::fs::rename(&key, d.dir.join("away")).unwrap();
    std::os::unix::fs::symlink("/etc/hostname", &key).unwrap();
    let out = d.install(&both);
    assert!(!out.status.success() && text(&out).contains("not a plain file"), "{}", text(&out));
    std::fs::remove_file(&key).unwrap();
    std::fs::rename(d.dir.join("away"), &key).unwrap();

    // Nor one in the commit.
    write(&script, &committed);
    std::os::unix::fs::symlink("/etc/hostname", d.repo().join("utils/link")).unwrap();
    d.git(&["add", "utils/link"]);
    d.git(&["commit", "-qm", "link"]);
    d.git(&["push", "-q", "origin", "main"]);
    let out = d.install(&both);
    assert!(!out.status.success() && text(&out).contains("symbolic link"), "{}", text(&out));

    // One that GitHub hands out by number but no branch has, as with a fork's.
    d.git(&["rm", "-q", "utils/link"]);
    d.git(&["commit", "-qm", "not on a branch"]);
    d.git(&["push", "-q", "origin", "HEAD:refs/pull/1/head"]);
    let out = d.install(&both);
    assert!(!out.status.success() && text(&out).contains("on no branch"), "{}", text(&out));
    d.git(&["reset", "-q", "--hard", "HEAD~1"]);

    // A commit GitHub does not have.
    d.git(&["commit", "-qm", "mine only", "--allow-empty"]);
    let out = d.install(&both);
    assert!(!out.status.success() && text(&out).contains("push it first"), "{}", text(&out));
}

#[test]
fn a_release_signed_but_never_uploaded_does_not_block_the_next() {
    let d = Desk::new("unsent");
    ok_install(&d);
    let fail = |yes: bool| {
        if yes {
            write(d.dir.join("gh/fail"), "");
        } else {
            std::fs::remove_file(d.dir.join("gh/fail")).unwrap();
        }
    };
    let good = |out: Output| assert!(out.status.success(), "{}", text(&out));
    let publish = |version: &str, pkgrel: &str, id: u32| {
        let built = d.commit(version, pkgrel, &["cinder", "etch"]);
        d.ci(version, &built, id);
        d.publish(version)
    };
    // The very first one, then again from a newer commit.
    fail(true);
    assert!(!publish("2.0", "1", 1).status.success());
    fail(false);
    good(publish("2.0", "1", 2));
    // Signed, not uploaded: the same version again, and a higher one.
    fail(true);
    assert!(!publish("2.1", "2", 3).status.success());
    assert!(!publish("2.2", "2", 4).status.success());
    fail(false);
    // Never a lower one, though.
    let out = publish("2.1", "2", 5);
    assert!(!out.status.success() && text(&out).contains("not newer than 2.2"), "{}", text(&out));
    good(publish("2.3", "3", 6));
    // An older published list, sent to the helper itself, stays refused.
    let old = d.previous("v2.3");
    good(publish("2.4", "4", 7));
    good(publish("2.5", "5", 8));
    let dist = d.dir.join("gh/artifacts/8/forge-2.5-stable");
    d.attest(&dist, "test/forge", WORKFLOW, &d.head(), "github-hosted");
    let send = d.send(&dist, "back");
    for f in names(&old) {
        std::fs::copy(old.join(&f), send.join(&f)).unwrap();
    }
    let out = d.helper(&send, "2.5", &d.head());
    assert!(!out.status.success() && text(&out).contains("older than the last one seen here"), "{}", text(&out));
}

#[test]
fn the_commits_to_read_start_where_this_computer_signed_last() {
    let d = Desk::new("since");
    ok_install(&d);
    d.commit("2.0", "1", &["cinder", "etch"]);
    let s = d.status();
    assert_eq!((s["since"].as_str(), s["changes"].as_str()), (Some(""), Some("")), "{s}");
    d.ci("2.0", &d.dir.join("built-2.0"), 1);
    let out = d.publish("2.0");
    assert!(out.status.success(), "{}", text(&out));
    d.git(&["commit", "-qm", "pushed by someone", "--allow-empty"]);
    d.git(&["push", "-q", "origin", "main"]);
    // Whatever GitHub calls newest, or where a tag is, counts for nothing.
    d.git(&["tag", "v2.0"]);
    let s = d.status();
    assert!(s["since"].as_str().unwrap().contains("2.0, last signed here"), "{s}");
    assert!(s["changes"].as_str().unwrap().ends_with("t: pushed by someone"), "{s}");

    std::fs::remove_file(d.root("var/lib/forge-publish/signed-stable")).unwrap();
    let s = d.status();
    assert!(s["since"].as_str().unwrap().contains("signed update list"), "{s}");
    assert!(s["changes"].as_str().unwrap().contains("pushed by someone"), "{s}");
}

#[test]
fn what_is_sent_to_the_helper_is_a_plain_tar_of_plain_files() {
    let d = Desk::new("tar");
    ok_install(&d);
    let send = d.dir.join("send");
    // A link first and a long listing after it: all of it is looked at.
    std::fs::create_dir_all(&send).unwrap();
    std::os::unix::fs::symlink("/etc/hostname", send.join("a")).unwrap();
    for i in 0..3000 {
        write(send.join(format!("b{i:05}-and-a-long-name-to-fill-the-pipe")), "");
    }
    let refused = |tar: &[u8], why: &str| {
        let out = d.helper_tar(tar, "2.0", &d.head());
        assert!(!out.status.success() && out.stdout.is_empty() && text(&out).contains(why), "wanted {why:?}: {}", text(&out));
    };
    let tar = |script: &str| Command::new("sh").arg("-c").arg(script).arg("sh").arg(&send).output().unwrap().stdout;
    refused(&tar("cd \"$1\" && tar -cf - -- *"), "other than a plain file");
    write(send.join("zeros"), vec![0; 1 << 20]);
    refused(&tar("cd \"$1\" && tar -czf - zeros"), "not readable");
    refused(&tar("cd \"$1\" && truncate -s 100M holes && tar --sparse -cf - holes"), "more than was sent");
    // An owner's name with a space in it does not hide the size.
    refused(&tar("cd \"$1\" && tar --owner='a b:0' --sparse -cf - holes"), "more than was sent");
}

/// Only the newest release is listed: a computer below its min-from has no way up.
#[test]
fn the_next_release_keeps_who_may_update_to_it() {
    let d = Desk::new("minfrom");
    ok_install(&d);
    let min_from = |dist: &Path| serde_json::from_str::<serde_json::Value>(&read(dist.join("build.json"))).unwrap()["min_from"].clone();
    let built = d.commit("2.0", "1", &["cinder", "etch"]);
    // The first one as it was made, by hand.
    let dist = d.dir.join("gh/artifacts/1/forge-2.0-stable");
    let mut c = d.release_sh(&built);
    ok(c.args(["2.0", "--min-from", "1.9", "--build-only"]).arg(&dist));
    d.attest(&dist, "test/forge", WORKFLOW, &d.head(), "github-hosted");
    write(
        d.dir.join(format!("gh/runs/{}", d.head())),
        r#"[{"databaseId":1,"status":"completed","conclusion":"success","url":"u","displayTitle":"Release build-2.0"}]"#,
    );
    let out = d.publish("2.0");
    assert!(out.status.success(), "{}", text(&out));
    let built = d.commit("2.1", "2", &["etch"]);
    assert_eq!(min_from(&d.ci("2.1", &built, 2)), "1.9");
}

/// The attestation speaks for the runner of the job that made it, so the job
/// that builds has to be the one that attests.
#[test]
fn the_workflow_attests_in_the_job_that_builds() {
    let text = read(Path::new(env!("CARGO_MANIFEST_DIR")).join("../../.github/workflows/release.yml"));
    assert_eq!(text.matches("runs-on:").count(), 1);
    assert!(text.find("ci-build.sh").unwrap() < text.find("actions/attest-build-provenance@").unwrap());
}

/// A path in a comment made a package depend on all of de/, so it was rebuilt
/// (and downloaded) whenever anything in there changed.
#[test]
fn a_path_in_a_comment_is_not_a_source() {
    let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join(format!("comment-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    write(dir.join("apps/etch/PKGBUILD"), "pkgname=etch\n# next to ../forge_ui and ../../de, by the build\nsource=\"../common\"\n");
    write(dir.join("apps/common/a"), "a");
    write(dir.join("de/shell/a"), "a");
    write(dir.join("de/Cargo.toml"), "[workspace]\n");
    write(dir.join("de/crates/ipc/Cargo.toml"), "[package]\nversion.workspace = true\n");
    write(dir.join("apps/etch/core/Cargo.toml"), "ipc = { path = \"../../../de/crates/ipc\" }\n");
    let git = |args: &[&str]| ok(Command::new("git").arg("-C").arg(&dir).args(["-c", "user.name=t", "-c", "user.email=t@t"]).args(args));
    git(&["init", "-q"]);
    git(&["add", "-A"]);
    git(&["commit", "-qm", "x"]);
    let sources = ok(Command::new(RELEASE).arg("sources").arg(&dir).arg("etch"));
    let wanted = ["apps/common/a", "apps/etch/PKGBUILD", "apps/etch/core/Cargo.toml", "de/Cargo.toml", "de/crates/ipc/Cargo.toml"];
    assert_eq!(sources.lines().collect::<Vec<_>>(), wanted);
    std::fs::remove_dir_all(&dir).unwrap();
}

/// What the fake saw of the uploads: the names in the order they began, their
/// sizes, and the most that were on their way at once.
fn sent(d: &Desk) -> (Vec<(String, u64)>, usize) {
    let (mut began, mut now, mut most) = (vec![], 0usize, 0);
    for line in std::fs::read_to_string(d.dir.join("gh/sent")).unwrap_or_default().lines() {
        let mut words = line.split(' ');
        if words.next() == Some("+") {
            now += 1;
            most = most.max(now);
            let name = words.next().unwrap().to_string();
            began.push((name, words.next().unwrap().parse().unwrap()));
        } else {
            now -= 1;
        }
    }
    let _ = std::fs::remove_file(d.dir.join("gh/sent"));
    (began, most)
}

fn built_and_ready(name: &str) -> Desk {
    let d = Desk::new(name);
    ok_install(&d);
    let built = d.commit("2.0", "1", &["cinder", "etch"]);
    d.ci("2.0", &built, 1);
    d
}

fn still_a_draft(d: &Desk, out: &Output, why: &str) {
    assert!(!out.status.success() && text(out).contains(why), "wanted {why:?}: {}", text(out));
    assert!(d.dir.join("gh/releases/v2.0/draft").exists(), "published: {}", text(out));
    assert_eq!(d.published(), None, "the list points at it");
}

/// The package files a second try sends: what is up and identical stays.
fn packages_of(began: &[(String, u64)]) -> Vec<&str> {
    began.iter().map(|(n, _)| n.as_str()).filter(|n| n.contains(".pkg.tar.zst")).collect()
}

#[test]
fn several_files_go_up_at_once_the_largest_first() {
    let d = built_and_ready("atonce");
    write(d.dir.join("gh/delay"), "0.4");
    let out = d.publish("2.0");
    assert!(out.status.success(), "{}", text(&out));
    let (began, most) = sent(&d);
    let assets = &began[..began.len() - 2]; // the two files of the list come after
    assert_eq!(most, 4);
    // The four that begin together may be noted in any order.
    let mut largest: Vec<u64> = assets.iter().map(|(_, s)| *s).collect();
    largest.sort_by(|a, b| b.cmp(a));
    let mut first: Vec<u64> = assets[..4].iter().map(|(_, s)| *s).collect();
    first.sort_by(|a, b| b.cmp(a));
    assert_eq!(first, largest[..4], "{assets:?}");
    let said = text(&out);
    let last = said.lines().rfind(|l| l.starts_with("==> uploading ")).unwrap();
    assert!(last.contains(" MB/s: ") && last.ends_with(" MB done"), "{last}");
    assert!(last.contains(&format!("{n} of {n} files", n = assets.len())), "{last}");
}

#[test]
fn an_upload_that_fails_halfway_is_finished_by_the_next_try() {
    let d = built_and_ready("halfway");
    let broken = "etch-1.0-1-any.pkg.tar.zst";
    write(d.dir.join("gh/break"), broken);
    write(d.dir.join("gh/delay"), "0.2");
    still_a_draft(&d, &d.publish("2.0"), "the upload of etch-1.0-1-any.pkg.tar.zst stopped");
    let (first, _) = sent(&d);
    let up = d.dir.join("gh/releases/v2.0/assets");
    assert!(first.len() > 1 && names(&up).len() > 1);
    std::fs::remove_file(d.dir.join("gh/break")).unwrap();
    let whole: Vec<String> = packages_of(&first)
        .into_iter()
        .filter(|n| *n != broken && !n.ends_with(".sig") && up.join(n).exists())
        .map(str::to_string)
        .collect();
    let out = d.publish("2.0");
    assert!(out.status.success(), "{}", text(&out));
    let (second, _) = sent(&d);
    assert!(packages_of(&second).contains(&broken));
    for n in whole {
        assert!(!packages_of(&second).contains(&n.as_str()), "{n} was sent again");
    }
    assert!(!d.dir.join("gh/releases/v2.0/draft").exists());
}

#[test]
fn a_file_that_arrives_wrong_stops_it_with_or_without_github_checksums() {
    let d = built_and_ready("corrupt");
    let bad = "cinder-1.0-1-any.pkg.tar.zst";
    write(d.dir.join("gh/corrupt"), bad);
    still_a_draft(&d, &d.publish("2.0"), "cinder-1.0-1-any.pkg.tar.zst is not right on GitHub");
    // No checksum from GitHub: the file is fetched back and compared.
    write(d.dir.join("gh/nodigest"), "");
    still_a_draft(&d, &d.publish("2.0"), "cinder-1.0-1-any.pkg.tar.zst is not right on GitHub");
    std::fs::remove_file(d.dir.join("gh/corrupt")).unwrap();
    let out = d.publish("2.0");
    assert!(out.status.success(), "{}", text(&out));
    assert_eq!(bytes(d.dir.join("gh/releases/v2.0/assets").join(bad)), bytes(d.dir.join("built-2.0").join(bad)));
}
