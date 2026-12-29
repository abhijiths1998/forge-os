//! utils/release.sh, --dry-run on a scratch repository with ready-made
//! packages: what it takes from the release before must be what was signed.

mod common;
use common::*;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct Repo {
    dir: PathBuf,
    gpg: Gpg,
}

fn run(c: &mut Command) -> Output {
    c.env("REKINDLE_KEY_PASSWORD", "").output().unwrap()
}

impl Repo {
    fn new(name: &str) -> Repo {
        let dir = PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join(format!("release-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let repo = dir.join("repo");
        let from = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../utils");
        for f in ["release.sh", "build-forge-2.sh"] {
            write(repo.join("utils").join(f), read(from.join(f)));
        }
        write(repo.join("apps/etch/PKGBUILD"), "pkgname=etch\npkgver=1.0\npkgrel=1\n");
        write(repo.join("apps/rekindle/PKGBUILD"), "pkgname=rekindle\npkgver=2.0\npkgrel=1\n");
        let r = Repo { dir, gpg: Gpg::new(name) };
        r.gpg.make_key(&repo);
        r.keys("key");
        write(repo.join("apps/rekindle/data/keys/forge.pub"), read(r.dir.join("key.pub")));
        for n in ["etch", "rekindle"] {
            package(&r.dir.join("built"), n, "1.0-1", &[(&format!("usr/bin/{n}"), b"one")], &[]);
        }
        r.git(&["init", "-q", "."]);
        r.commit();
        r
    }

    fn keys(&self, name: &str) {
        let out = run(Command::new(RELEASE).arg("keygen").arg(self.dir.join(name)).arg(self.dir.join(format!("{name}.pub"))));
        assert!(out.status.success(), "{}", text(&out));
    }

    fn git(&self, args: &[&str]) {
        let out = run(Command::new("git").arg("-C").arg(self.dir.join("repo")).args(["-c", "user.name=t", "-c", "user.email=t@t"]).args(args));
        assert!(out.status.success(), "{}", text(&out));
    }

    fn commit(&self) {
        self.git(&["add", "-A"]);
        self.git(&["commit", "-qm", "x", "--allow-empty"]);
    }

    fn release(&self, key: &str, args: &[&str]) -> Output {
        run(Command::new("bash")
            .arg(self.dir.join("repo/utils/release.sh"))
            .args(args)
            .arg("--dry-run")
            .arg("--key").arg(self.dir.join(key))
            .arg("--public").arg(self.dir.join(format!("{key}.pub")))
            .arg("--gpg-home").arg(self.gpg.home())
            .env("PATH", self.gpg.path())
            .env("FORGE_RELEASE_OUT", self.dir.join("out"))
            .env("FORGE_RELEASE_PACKAGES", "etch rekindle")
            .env("FORGE_RELEASE_PREBUILT", self.dir.join("built"))
            .env("FORGE_RELEASE_TOOL", RELEASE))
    }

    /// Releases 2.0 and keeps its files as the release before the next one.
    fn first(&self, args: &[&str]) -> PathBuf {
        let out = self.release("key", &[&["2.0"], args].concat());
        assert!(out.status.success(), "{}", text(&out));
        let kept = self.dir.join("first");
        std::fs::create_dir_all(&kept).unwrap();
        for f in ["release.json", "release.json.minisig", "forge-os.db", "channel-stable.json", "channel-stable.json.minisig"] {
            std::fs::copy(self.dir.join("out/2.0").join(f), kept.join(f)).unwrap();
        }
        // Something to release next.
        write(self.dir.join("repo/apps/etch/PKGBUILD"), "pkgname=etch\npkgver=1.0\npkgrel=1\n# two\n");
        self.commit();
        std::fs::remove_file(self.dir.join("built/etch-1.0-1-any.pkg.tar.zst")).unwrap();
        std::fs::remove_file(self.dir.join("built/rekindle-1.0-1-any.pkg.tar.zst")).unwrap();
        for n in ["etch", "rekindle"] {
            package(&self.dir.join("built"), n, "1.0-2", &[(&format!("usr/bin/{n}"), b"two")], &[]);
        }
        kept
    }

    fn channel(&self) -> serde_json::Value {
        serde_json::from_str(&read(self.dir.join("out/refresh/channel-stable.json"))).unwrap()
    }
}

#[test]
fn a_database_that_was_edited_is_not_signed_into_the_next_release() {
    let r = Repo::new("db");
    let first = r.first(&[]);
    // The holder of the GitHub login, no key: cinder would now replace libfoo.
    let (db, work) = (first.join("forge-os.db"), r.dir.join("db"));
    std::fs::create_dir_all(&work).unwrap();
    assert!(run(Command::new("bsdtar").arg("-xf").arg(&db).arg("-C").arg(&work)).status.success());
    let desc = work.join("etch-1.0-1/desc");
    write(&desc, format!("{}%REPLACES%\nlibfoo\n\n", read(&desc)));
    assert!(run(Command::new("bsdtar").args(["--zstd", "-cf"]).arg(&db).arg("-C").arg(&work).args(["etch-1.0-1", "rekindle-1.0-1"])).status.success());
    let out = r.release("key", &["2.1", "--previous", first.to_str().unwrap()]);
    assert!(!out.status.success() && text(&out).contains("forge-os.db is not as"), "{}", text(&out));
}

#[test]
fn a_refresh_signs_only_the_release_its_list_names_and_keeps_its_warnings() {
    let r = Repo::new("refresh");
    write(r.dir.join("bad"), "linux 9.9-1 does not start\n");
    let first = r.first(&["--bad", r.dir.join("bad").to_str().unwrap(), "--urgent", "Do it now"]);
    let out = r.release("key", &["--refresh", "--previous", first.to_str().unwrap()]);
    assert!(out.status.success(), "{}", text(&out));
    let list = r.channel();
    assert_eq!(list["urgent"], "Do it now", "{list}");
    assert_eq!(list["bad"][0]["name"], "linux", "{list}");
    // Another signed release in the place of the one the list names.
    let out = r.release("key", &["2.1", "--previous", first.to_str().unwrap()]);
    assert!(out.status.success(), "{}", text(&out));
    for f in ["release.json", "release.json.minisig", "forge-os.db"] {
        std::fs::copy(r.dir.join("out/2.1").join(f), first.join(f)).unwrap();
    }
    let out = r.release("key", &["--refresh", "--previous", first.to_str().unwrap()]);
    assert!(!out.status.success() && text(&out).contains("not the one the list names"), "{}", text(&out));
}

#[test]
fn the_release_before_may_be_signed_with_any_committed_key() {
    let r = Repo::new("rotate");
    let first = r.first(&[]);
    r.keys("new");
    write(r.dir.join("repo/apps/rekindle/data/keys/new.pub"), read(r.dir.join("new.pub")));
    r.commit();
    let out = r.release("new", &["2.1", "--previous", first.to_str().unwrap()]);
    assert!(out.status.success(), "{}", text(&out));
    // A key that is not committed still counts for nothing.
    r.keys("other");
    std::fs::remove_file(r.dir.join("repo/apps/rekindle/data/keys/forge.pub")).unwrap();
    let out = r.release("other", &["2.2", "--previous", first.to_str().unwrap()]);
    assert!(!out.status.success(), "{}", text(&out));
}

#[test]
fn a_release_is_not_made_with_a_library_this_computer_lacks() {
    let r = Repo::new("soname");
    std::fs::remove_file(r.dir.join("built/etch-1.0-1-any.pkg.tar.zst")).unwrap();
    package(&r.dir.join("built"), "etch", "1.0-1", &[("usr/bin/etch", &loads(&r.dir, "libnotthere.so.9"))], &[]);
    let out = r.release("key", &["2.0"]);
    assert!(!out.status.success() && text(&out).contains("etch needs libnotthere.so.9"), "{}", text(&out));
    let out = r.release("key", &["2.0", "--without-library-check"]);
    assert!(out.status.success(), "{}", text(&out));
    let release = read(r.dir.join("out/2.0/release.json"));
    assert!(release.contains("libnotthere.so.9"), "{release}");
}

#[test]
fn a_list_older_than_the_last_one_published_from_here_is_not_built_on() {
    let r = Repo::new("replay");
    let first = r.first(&[]);
    let record = r.dir.join("signed-stable");
    let refresh = || {
        run(Command::new("bash")
            .arg(r.dir.join("repo/utils/release.sh"))
            .args(["--refresh", "--dry-run", "--previous"])
            .arg(&first)
            .arg("--key").arg(r.dir.join("key"))
            .arg("--public").arg(r.dir.join("key.pub"))
            .env("FORGE_RELEASE_OUT", r.dir.join("out"))
            .env("FORGE_RELEASE_REMEMBER", "1")
            .env("FORGE_RELEASE_TOOL", RELEASE))
    };
    // A computer with no record goes on, and keeps one.
    let out = refresh();
    assert!(out.status.success() && text(&out).contains("nothing was published"), "{}", text(&out));
    assert!(read(&record).ends_with("v2.0\n"), "{}", read(&record));
    // Something newer was published since: the list in `first` is an old one.
    write(&record, "99999999999 v2.5\n");
    let out = refresh();
    assert!(!out.status.success() && text(&out).contains("is older than the last one"), "{}", text(&out));
    let out = r.release("key", &["2.1", "--previous", first.to_str().unwrap()]);
    assert!(!out.status.success(), "{}", text(&out));
}

#[test]
fn a_new_release_keeps_the_list_of_bad_versions() {
    let r = Repo::new("carry");
    write(r.dir.join("bad"), "linux 9.9-1 does not start\n");
    let first = r.first(&["--bad", r.dir.join("bad").to_str().unwrap(), "--urgent", "Do it now"]);
    let next = |extra: &[&str]| {
        let out = r.release("key", &[&["2.1", "--previous", first.to_str().unwrap()], extra].concat());
        assert!(out.status.success(), "{}", text(&out));
        serde_json::from_str::<serde_json::Value>(&read(r.dir.join("out/2.1/channel-stable.json"))).unwrap()
    };
    let list = next(&[]);
    assert!(list["bad"][0]["name"] == "linux" && list["urgent"] == "", "{list}");
    write(r.dir.join("none"), "");
    let list = next(&["--bad", r.dir.join("none").to_str().unwrap()]);
    assert_eq!(list["bad"], serde_json::json!([]), "{list}");
}
