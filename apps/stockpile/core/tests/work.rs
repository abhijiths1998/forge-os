//! Committing, pushing, junk, Steam and the trash.
mod common;

use std::fs;
use std::os::unix::fs::symlink;
use std::path::Path;

use common::{Sandbox, sandbox};
use stockpile_core::git;
use stockpile_core::scan::{Scan, children, scan};

fn run_scan(s: &Sandbox, root: &str) -> Scan {
    scan(&s.env, &[s.path(root)], 30, &[], &Default::default(), &mut |_, _| {}).unwrap()
}

#[test]
fn secrets_and_large_files_start_unticked_and_only_ticked_files_are_committed() {
    let s = sandbox();
    let repo = s.repo("app");
    s.write("app/.env", "PASSWORD=hunter2");
    s.write("app/deploy.pem", "x");
    s.write("app/code.rs", "const K: &str = \"AKIAABCDEFGHIJKLMNOP\";");
    s.write("app/big.bin", vec![0u8; 21 << 20]);
    s.write("app/.env.example", "PASSWORD=");
    s.write("app/odd name -- é*.txt", "fine");
    s.write("app/a.txt", "changed");
    s.write("app/staged.txt", "staged but unticked");
    s.git("app", &["add", "staged.txt"]);
    let p = git::commit_preview(&s.env, &repo).unwrap();
    let warned: Vec<&str> = p.files.iter().filter(|f| f.warning.is_some()).map(|f| f.change.path.as_str()).collect();
    for w in [".env", "deploy.pem", "code.rs", "big.bin"] {
        assert!(warned.contains(&w), "{w} in {warned:?}");
    }
    assert!(!warned.contains(&".env.example") && !warned.contains(&"a.txt"));
    let tick = vec!["a.txt".to_owned(), "odd name -- é*.txt".to_owned(), ".env.example".to_owned()];
    git::commit(&s.env, &repo, &tick, "my message\n\nsecond", false).unwrap();
    let mut got: Vec<String> = s.git("app", &["show", "--name-only", "--format=", "-z", "HEAD"]).split('\0').filter(|x| !x.is_empty()).map(str::to_owned).collect();
    got.sort();
    let mut want = tick.clone();
    want.sort();
    assert_eq!(got, want);
    assert!(s.git("app", &["status", "--porcelain"]).contains("A  staged.txt"));
}

#[test]
fn what_happened_to_a_file_is_read_from_git_not_from_its_name() {
    let s = sandbox();
    let repo = s.repo("app");
    s.commit("app", "README.md", "one");
    s.commit("app", "DEPLOY.pem", "one");
    s.commit("app", "GONE", "one");
    s.write("app/README.md", "two");
    s.write("app/DEPLOY.pem", "two");
    fs::remove_file(s.path("app/GONE")).unwrap();
    let p = git::commit_preview(&s.env, &repo).unwrap();
    let of = |n: &str| p.files.iter().find(|f| f.change.path == n).unwrap();
    assert_eq!((of("README.md").change.state, of("GONE").change.state), ("changed", "deleted"));
    assert_eq!(of("DEPLOY.pem").change.state, "changed");
    assert!(of("DEPLOY.pem").warning.is_some(), "a changed key is still warned about");
}

fn names(v: &[git::PushBranch]) -> Vec<(&str, usize)> {
    v.iter().map(|b| (b.name.as_str(), b.ahead)).collect()
}

fn remote_refs(s: &common::Sandbox, repo: &str) -> Vec<String> {
    s.git(&format!("remotes/{repo}.git"), &["for-each-ref", "--format=%(refname)"]).lines().map(str::to_owned).collect()
}

/// What the window's default ticks would send.
fn defaults(p: &git::PushPreview) -> Vec<String> {
    p.shared.iter().map(|b| b.name.clone()).collect()
}

#[test]
fn an_unshared_branch_or_tag_stays_home_unless_named() {
    let s = sandbox();
    let repo = s.repo("app");
    // A branch on another remote, one that was never anywhere, a tag.
    s.git(".", &["init", "-q", "--bare", "remotes/private.git"]);
    let private = s.path("remotes/private.git");
    s.git("app", &["remote", "add", "private", private.to_str().unwrap()]);
    s.git("app", &["checkout", "-qb", "secret"]);
    s.commit("app", "s", "1");
    s.git("app", &["push", "-q", "-u", "private", "secret"]);
    s.commit("app", "s2", "2");
    s.git("app", &["checkout", "-qb", "scratch", "main"]);
    s.commit("app", "x", "1");
    s.git("app", &["checkout", "-q", "main"]);
    s.commit("app", "b", "2");
    s.git("app", &["tag", "v1"]);

    let info = git::inspect(&s.env, git::detect(&repo).unwrap(), 0);
    assert_eq!(info.unpushed, 1, "only what would be sent");
    assert_eq!(info.untracked_branches, ["scratch", "secret"]);

    let p = git::push_preview(&s.env, &repo).unwrap();
    assert_eq!(names(&p.shared), [("main", 1)]);
    assert_eq!(names(&p.unshared), [("scratch", 1), ("secret", 2)]);
    assert_eq!(p.tags, ["v1"]);
    assert_eq!(remote_refs(&s, "app"), ["refs/heads/main"], "looking sends nothing");

    let r = git::push(&s.env, &repo, false, &[], &[]).unwrap();
    assert!(r.done.is_empty() && r.failed.is_empty());
    let r = git::push(&s.env, &repo, false, &defaults(&p), &[]).unwrap();
    assert_eq!((r.done, r.failed), (vec!["main".to_owned()], vec![]));
    assert_eq!(remote_refs(&s, "app"), ["refs/heads/main"]);

    // Ticked ones go, and only those.
    let r = git::push(&s.env, &repo, false, &["scratch".into()], &["v1".into()]).unwrap();
    assert_eq!(r.failed, Vec::<String>::new());
    assert_eq!(remote_refs(&s, "app"), ["refs/heads/main", "refs/heads/scratch", "refs/tags/v1"]);
    assert_eq!(s.git("app", &["rev-parse", "--abbrev-ref", "scratch@{upstream}"]), "origin/scratch");
    // A ticked branch that follows another remote keeps following it.
    git::push(&s.env, &repo, false, &["secret".into()], &[]).unwrap();
    assert_eq!(s.git("app", &["rev-parse", "--abbrev-ref", "secret@{upstream}"]), "private/secret");
}

#[test]
fn a_branch_that_moved_since_the_preview_sends_only_the_named_ref_and_never_forces() {
    let s = sandbox();
    let repo = s.repo("app");
    s.commit("app", "b", "2");
    let p = git::push_preview(&s.env, &repo).unwrap();
    s.commit("app", "c", "3");
    s.git("app", &["branch", "late"]);
    s.git("app", &["tag", "late"]);
    git::push(&s.env, &repo, false, &defaults(&p), &[]).unwrap();
    assert_eq!(remote_refs(&s, "app"), ["refs/heads/main"]);
    assert_eq!(s.git("remotes/app.git", &["rev-parse", "main"]), s.git("app", &["rev-parse", "main"]));

    // The remote moves; our rewritten branch is refused.
    let url = s.path("remotes/app.git");
    s.git(".", &["clone", "-q", url.to_str().unwrap(), "other"]);
    s.commit("other", "d", "theirs");
    s.git("other", &["push", "-q"]);
    s.commit("app", "e", "mine");
    s.git("app", &["config", "remote.origin.push", "+refs/heads/*:refs/heads/*"]);
    let theirs = s.git("remotes/app.git", &["rev-parse", "main"]);
    let r = git::push(&s.env, &repo, false, &["main".into(), "no-such".into()], &[]).unwrap();
    assert_eq!(r.failed.len(), 2, "{:?}", r.failed);
    assert_eq!(s.git("remotes/app.git", &["rev-parse", "main"]), theirs);
}

#[test]
fn a_branch_started_from_the_remotes_main_never_lands_on_main() {
    let s = sandbox();
    let repo = s.repo("app");
    s.git("app", &["switch", "-qc", "feature", "origin/main"]);
    s.commit("app", "f", "1");
    // Git's own settings do not move where Stockpile sends it.
    s.git("app", &["config", "push.default", "upstream"]);
    let main = s.git("remotes/app.git", &["rev-parse", "main"]);
    let p = git::push_preview(&s.env, &repo).unwrap();
    assert!(defaults(&p).is_empty(), "nothing is ticked: {:?}", defaults(&p));
    let r = git::push(&s.env, &repo, false, &["feature".into()], &[]).unwrap();
    assert_eq!(r.failed, Vec::<String>::new());
    assert_eq!(s.git("remotes/app.git", &["rev-parse", "main"]), main, "main is untouched");
    assert_eq!(s.git("remotes/app.git", &["rev-parse", "feature"]), s.git("app", &["rev-parse", "feature"]));
}

#[test]
fn a_branch_set_to_go_elsewhere_is_not_ticked() {
    let s = sandbox();
    let repo = s.repo("app");
    s.commit("app", "b", "2");
    for (key, value) in [("branch.main.pushRemote", "fork"), ("remote.pushDefault", "fork"), ("remote.origin.push", "main:review")] {
        s.git("app", &["config", key, value]);
        let p = git::push_preview(&s.env, &repo).unwrap();
        assert!(defaults(&p).is_empty(), "{key}: {:?}", defaults(&p));
        s.git("app", &["config", "--unset", key]);
    }
    assert_eq!(defaults(&git::push_preview(&s.env, &repo).unwrap()), ["main"]);
}

#[test]
fn the_preview_says_where_each_branch_goes() {
    let s = sandbox();
    let repo = s.repo("app");
    s.git("app", &["switch", "-qc", "feature", "origin/main"]);
    let p = git::push_preview(&s.env, &repo).unwrap();
    let f = &p.unshared[0];
    assert_eq!((p.remote.as_str(), f.to.as_str(), f.new), ("origin", "feature", true));
    assert_eq!(f.note.as_deref(), Some("feature is set to follow main"));
    let info = git::inspect(&s.env, git::detect(&repo).unwrap(), 0);
    assert_eq!(info.untracked_branches, ["feature"]);
}

#[test]
fn the_address_shown_is_the_one_pushed_to() {
    let s = sandbox();
    let repo = s.repo("app");
    s.commit("app", "b", "2");
    s.git(".", &["clone", "-q", "--bare", "remotes/app.git", "remotes/real.git"]);
    let (old, real) = (s.path("remotes/app.git"), s.path("remotes/real.git"));
    let key = format!("url.{}.pushInsteadOf", real.display());
    s.git("app", &["config", &key, old.to_str().unwrap()]);
    let p = git::push_preview(&s.env, &repo).unwrap();
    assert_eq!(p.url, real.to_str().unwrap());
    git::push(&s.env, &repo, false, &defaults(&p), &[]).unwrap();
    assert_eq!(s.git("remotes/real.git", &["rev-parse", "main"]), s.git("app", &["rev-parse", "main"]));
    assert_ne!(s.git("remotes/app.git", &["rev-parse", "main"]), s.git("app", &["rev-parse", "main"]));
}

#[test]
fn a_remote_that_cannot_be_asked_gets_nothing() {
    let s = sandbox();
    let repo = s.repo("app");
    s.git("app", &["remote", "set-url", "origin", s.path("nowhere.git").to_str().unwrap()]);
    let e = git::push_preview(&s.env, &repo).unwrap_err();
    assert!(e.contains("nothing is pushed"), "{e}");
}

fn age(dir: &Path, days: i64) {
    let t = std::time::SystemTime::now() - std::time::Duration::from_secs(days as u64 * 86_400);
    let times = fs::FileTimes::new().set_accessed(t).set_modified(t);
    let mut all = vec![];
    stockpile_core::fsx::walk(dir, &mut |p, m| {
        if m.is_file() {
            all.push(p.to_path_buf());
        }
        true
    });
    for f in all {
        fs::File::options().write(true).open(f).unwrap().set_times(times).unwrap();
    }
}

#[test]
fn junk_needs_proof_and_no_users() {
    let s = sandbox();
    s.write("w/js/package.json", "{}");
    s.write("w/js/package-lock.json", "{}");
    s.write("w/js/node_modules/left/index.js", "x");
    s.write("w/photos/node_modules/holiday.jpg", "no manifest: not junk");
    s.write("w/notes/target/list.txt", "a folder named target, not Cargo's");
    s.write("w/rust/Cargo.toml", "[package]");
    s.write("w/rust/target/CACHEDIR.TAG", "Signature: 8a477f597d28d172789f06886806bc55\n");
    s.write("w/rust/target/debug/x", "bin");
    s.write("w/py/requirements.txt", "requests");
    s.write("w/py/.venv/pyvenv.cfg", "home = /usr/bin");
    s.write("w/py/.venv/bin/tool", "#!");
    s.write("w/pyc/m.py", "1");
    s.write("w/pyc/__pycache__/m.cpython-314.pyc", "c");
    s.write("w/orphan/__pycache__/gone.cpython-314.pyc", "no source: not junk");
    s.write("w/lib/package.json", "{}");
    s.write("w/lib/node_modules/y", "y");
    s.write("w/user/package.json", "{\"dependencies\":{\"y\":\"file:../lib/node_modules/y\"}}");
    fs::create_dir_all(s.path("home/.local/bin")).unwrap();
    symlink(s.path("w/py/.venv/bin/tool"), s.path("home/.local/bin/tool")).unwrap();
    age(&s.path("w"), 200);
    let found = run_scan(&s, "w");
    let get = |p: &str| found.junk.iter().find(|j| j.path.ends_with(p));
    assert!(get("js/node_modules").is_some());
    assert!(get("rust/target").is_some());
    assert!(get("pyc/__pycache__").is_some());
    for no in ["photos/node_modules", "notes/target", "orphan/__pycache__"] {
        assert!(get(no).is_none(), "{no}");
    }
    assert!(!get("py/.venv").unwrap().used_by.is_empty() && !get("py/.venv").unwrap().suggested);
    assert!(!get("lib/node_modules").unwrap().used_by.is_empty() && !get("lib/node_modules").unwrap().suggested);
    // ctime cannot be set back, so age is judged against a short limit too.
    let fresh = get("js/node_modules").unwrap();
    assert!(!fresh.suggested, "{fresh:?}");
    // A program that another test starts holds our open folders for a moment,
    // and counts as a user of them: look again then.
    let look = || {
        let all = scan(&s.env, &[s.path("w")], 0, &[], &Default::default(), &mut |_, _| {}).unwrap();
        all.junk.into_iter().find(|j| j.path.ends_with("js/node_modules")).unwrap()
    };
    let mut old = look();
    for _ in 0..50 {
        if !old.used_by.iter().any(|u| u.contains("has a file open in it")) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
        old = look();
    }
    assert!(old.suggested, "{old:?}");
}

#[test]
fn junk_in_use_by_a_running_program_or_tracked_by_git_is_left() {
    let s = sandbox();
    s.write("w/a/package.json", "{}");
    s.write("w/a/node_modules/m/x", "x");
    s.repo("w/b");
    s.write("w/b/package.json", "{}");
    s.commit("w/b", "node_modules/vendored.js", "committed on purpose");
    let mut child = std::process::Command::new("sleep").arg("30").current_dir(s.path("w/a/node_modules/m")).spawn().unwrap();
    // It carries our name for a moment after it starts.
    let comm = format!("/proc/{}/comm", child.id());
    for _ in 0..500 {
        if fs::read_to_string(&comm).is_ok_and(|c| c.trim() == "sleep") {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    let found = run_scan(&s, "w");
    let _ = child.kill();
    let _ = child.wait();
    assert_eq!(found.junk.len(), 1, "{:?}", found.junk);
    assert!(found.junk[0].used_by.iter().any(|u| u.contains("sleep")), "{:?}", found.junk[0].used_by);
}

#[test]
fn symlinks_are_not_followed_and_the_tree_adds_up() {
    let s = sandbox();
    s.write("outside/huge", vec![1u8; 100_000]);
    s.write("w/docs/a", vec![1u8; 500]);
    symlink(s.path("outside"), s.path("w/docs/link")).unwrap();
    let found = run_scan(&s, "w");
    assert_eq!(found.totals.other, 500);
    let top = children(&found, &fs::canonicalize(s.path("w")).unwrap());
    assert_eq!(top.len(), 1);
    assert_eq!(top[0].size, 500);
}

#[test]
fn a_steam_library_with_its_saves() {
    let s = sandbox();
    let acf = |id: &str, name: &str, dir: &str| format!("\"AppState\"\n{{\n\t\"appid\"\t\t\"{id}\"\n\t\"name\"\t\t\"{name}\"\n\t\"installdir\"\t\t\"{dir}\"\n\t\"SizeOnDisk\"\t\t\"1000\"\n}}\n");
    s.write("drive/steamapps/appmanifest_10.acf", acf("10", "Cloudy", "cloudy"));
    s.write("drive/steamapps/appmanifest_20.acf", acf("20", "Local Only", "local"));
    s.write("drive/steamapps/common/cloudy/game.bin", vec![0; 5000]);
    s.write("drive/steamapps/common/local/Saves/slot1.sav", "progress");
    s.write("drive/steamapps/compatdata/20/pfx/drive_c/users/steamuser/Documents/My Games/x.sav", "progress");
    fs::create_dir_all(s.path("drive/steamapps/compatdata/20/pfx/drive_c/users/steamuser/AppData/Roaming/Microsoft")).unwrap();
    s.write("drive/photos/p.jpg", "not Steam's");
    let found = run_scan(&s, "drive");
    assert_eq!(found.steam.len(), 1);
    let lib = &found.steam[0];
    assert!(!lib.install);
    let local = lib.games.iter().find(|g| g.appid == "20").unwrap();
    assert_eq!(local.saves.len(), 2, "{:?}", local.saves);
    assert!(!local.cloud);
    assert!(lib.games.iter().find(|g| g.appid == "10").unwrap().saves.is_empty());
    assert!(lib.excludes.iter().all(|e| e.ends_with("steamapps")));
    assert!(found.totals.other >= 10, "the photos are not Steam's");
}
