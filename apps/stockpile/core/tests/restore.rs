//! Finding a backup, and putting it back where it belongs: on another
//! computer, under another name, with a drive missing or files in the way.
mod common;

use std::fs;
use std::os::unix::fs::symlink;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use common::{Sandbox, sandbox};
use stockpile_core::backup::{self, Options};
use stockpile_core::env::Env;
use stockpile_core::fsx;
use stockpile_core::record::Removed;
use stockpile_core::restore::{self, Request};

/// Backs up folders of the sandbox to "drive"; returns (set, version).
fn backup(s: &Sandbox, env: &Env, sources: &[PathBuf], removed: Vec<Removed>) -> (String, String) {
    fs::create_dir_all(s.path("drive")).unwrap();
    let o = Options {
        sources: sources.iter().map(|p| fsx::key(p)).collect(),
        dest: fsx::key(&s.path("drive")),
        name: "pc".into(),
        removed,
        ..Options::default()
    };
    let r = backup::run(env, &o, Arc::default(), &mut |_| {}).unwrap();
    assert_eq!((r.stopped, r.failed), (None, vec![]));
    (r.set, r.version.unwrap())
}

/// The same computer as seen by a user with another home.
fn other_user(s: &Sandbox) -> Env {
    let mut env = s.env.clone();
    env.home = s.path("new/bob");
    fs::create_dir_all(&env.home).unwrap();
    env
}

/// A mount table of the test's own: "/" and whatever is given.
fn mounted(s: &Sandbox, env: &mut Env, at: &[PathBuf]) {
    let mut table = String::from("1 0 8:1 / / rw - ext4 /dev/a rw\n");
    for (i, p) in at.iter().enumerate() {
        table += &format!("{} 1 8:{} / {} rw - ext4 /dev/b{i} rw\n", i + 2, i + 2, p.display());
    }
    s.write("proc/self/mountinfo", table);
    env.proc_root = s.path("proc");
}

fn request(set: &str, version: &str) -> Request {
    Request { set: set.into(), version: version.into(), ..Request::default() }
}

#[test]
fn another_user_gets_the_files_under_their_own_home() {
    let s = sandbox();
    s.write("home/Documents/a.txt", "a");
    s.write("home/Documents/deep/b.txt", "b");
    let (set, v) = backup(&s, &s.env, &[s.path("home/Documents")], vec![]);
    fs::remove_dir_all(s.path("home/Documents")).unwrap();
    let env = other_user(&s);
    let q = request(&set, &v);
    let p = restore::preview(&env, &q, Arc::default()).unwrap();
    assert_eq!(p.places.len(), 1);
    assert_eq!(p.places[0].state, "mapped");
    assert_eq!(p.places[0].to, fsx::key(&s.path("new/bob/Documents")));
    assert_eq!((p.new, p.same, p.in_way, p.enough), (2, 0, 0, true));
    assert!(!s.path("new/bob/Documents").exists(), "looking writes nothing");
    let r = restore::restore(&env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert_eq!(r.failed, Vec::<String>::new());
    assert_eq!(fs::read_to_string(s.path("new/bob/Documents/deep/b.txt")).unwrap(), "b");
    assert!(!s.path("home/Documents").exists(), "nothing went to the old home");
}

#[test]
fn a_folder_whose_drive_is_not_here_is_not_written_into_the_empty_mount_point() {
    let s = sandbox();
    let mut env = s.env.clone();
    s.write("disk/photos/p.jpg", "p");
    mounted(&s, &mut env, &[s.path("disk")]);
    let (set, v) = backup(&s, &env, &[s.path("disk/photos")], vec![]);
    // The drive goes; its mount point stays behind, empty.
    fs::remove_dir_all(s.path("disk/photos")).unwrap();
    mounted(&s, &mut env, &[]);
    let q = request(&set, &v);
    let p = restore::preview(&env, &q, Arc::default()).unwrap();
    assert_eq!(p.places[0].state, "away", "{p:?}");
    assert!(p.places[0].why.contains("not connected"));
    let r = restore::restore(&env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert!(r.restored == 0 && r.failed.len() == 1, "{r:?}");
    assert_eq!(fs::read_dir(s.path("disk")).unwrap().count(), 0);
    // Asked where, the user picks a place.
    let mut q = q;
    q.map.insert(fsx::key(&s.path("disk/photos")), fsx::key(&s.path("elsewhere")));
    let r = restore::restore(&env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert_eq!(r.restored, 1, "{r:?}");
    assert!(s.path("elsewhere/p.jpg").exists());
    // With the drive back it goes home again.
    q.map.clear();
    mounted(&s, &mut env, &[s.path("disk")]);
    assert_eq!(restore::preview(&env, &q, Arc::default()).unwrap().places[0].state, "ok");
}

#[test]
fn conflicts_are_counted_before_and_nothing_is_overwritten() {
    let s = sandbox();
    for (n, t) in [("same", "1"), ("differs", "backed up"), ("gone", "3")] {
        s.write(&format!("home/Documents/{n}"), t);
    }
    let (set, v) = backup(&s, &s.env, &[s.path("home/Documents")], vec![]);
    s.write("home/Documents/differs", "newer");
    fs::remove_file(s.path("home/Documents/gone")).unwrap();
    let mut q = request(&set, &v);
    let p = restore::preview(&s.env, &q, Arc::default()).unwrap();
    assert_eq!((p.new, p.same, p.in_way), (1, 1, 1));
    assert_eq!(p.places[0].state, "ok");
    let r = restore::restore(&s.env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert_eq!((r.restored, r.already_there, r.renamed, r.trashed), (2, 1, 1, 0), "{r:?}");
    assert_eq!(fs::read_to_string(s.path("home/Documents/differs")).unwrap(), "newer");
    q.replace = true;
    let r = restore::restore(&s.env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert_eq!(r.trashed, 1, "{r:?}");
    assert_eq!(fs::read_to_string(s.path("home/Documents/differs")).unwrap(), "backed up");
}

#[test]
fn a_chosen_place_obeys_the_same_rules() {
    let s = sandbox();
    s.write("home/Documents/sub/a", "a");
    let (set, v) = backup(&s, &s.env, &[s.path("home/Documents")], vec![]);
    let key = fsx::key(&s.path("home/Documents"));
    let mut q = request(&set, &v);
    for bad in [format!("{}/x/../../escape", s.dir.display()), "relative".into()] {
        q.map.insert(key.clone(), bad);
        let r = restore::restore(&s.env, &q, Arc::default(), &mut |_| {}).unwrap();
        assert!(r.restored == 0 && !r.failed.is_empty(), "{r:?}");
    }
    assert!(!s.path("escape").exists() && !s.path("home/relative").exists());
    // A link inside the chosen place is not written through.
    fs::create_dir_all(s.path("target")).unwrap();
    fs::create_dir_all(s.path("victim")).unwrap();
    symlink(s.path("victim"), s.path("target/sub")).unwrap();
    q.map.insert(key, fsx::key(&s.path("target")));
    let r = restore::restore(&s.env, &q, Arc::default(), &mut |_| {}).unwrap();
    assert!(r.failed.iter().any(|f| f.contains("link")), "{r:?}");
    assert_eq!(fs::read_dir(s.path("victim")).unwrap().count(), 0);
}

#[test]
fn backups_are_found_on_drives_without_following_links_or_writing() {
    let s = sandbox();
    s.write("home/Documents/a", "a");
    let (set, _) = backup(&s, &s.env, &[s.path("home/Documents")], vec![]);
    fs::create_dir_all(s.path("empty")).unwrap();
    fs::create_dir_all(s.path("linked")).unwrap();
    symlink(s.path("drive/Stockpile"), s.path("linked/Stockpile")).unwrap();
    // A damaged record is left as it is: finding only reads.
    fs::remove_file(PathBuf::from(&set).join("config")).unwrap();
    let found = restore::detect(
        vec![s.path("empty"), s.path("linked"), s.path("drive"), s.path("nothing")],
        Some(s.path("drive")),
        Duration::from_secs(20),
    );
    assert_eq!(found.sets.len(), 1, "{found:?}");
    let f = &found.sets[0];
    assert_eq!((f.name.as_str(), f.dest.as_str()), ("pc", fsx::key(&s.path("drive")).as_str()));
    assert!(!f.computer.is_empty() || f.error.is_some());
    assert!(!PathBuf::from(&set).join("config").exists());
}

#[test]
fn a_share_that_never_answers_does_not_hang_the_search() {
    assert_eq!(fsx::within_time(Duration::from_millis(100), || std::thread::sleep(Duration::from_secs(30))), None);
}

#[test]
fn removed_projects_are_remembered_and_cloned_back_under_the_new_home() {
    let s = sandbox();
    let app = s.repo("home/Projects/app");
    let remote = s.path("remotes/home-Projects-app.git");
    s.write("home/Projects/notes", "n");
    let gone = Removed { path: fsx::key(&app), remote: fsx::key(&remote), branch: "main".into() };
    backup(&s, &s.env, &[s.path("home/Projects")], vec![gone]);
    fs::remove_dir_all(&app).unwrap();
    // A later version still remembers it.
    s.write("home/Projects/more", "m");
    std::thread::sleep(Duration::from_millis(1100));
    let (set, v) = backup(&s, &s.env, &[s.path("home/Projects")], vec![]);
    let env = other_user(&s);
    let set = PathBuf::from(set);
    let listed = restore::removed(&env, &set, &v, &Default::default()).unwrap();
    assert_eq!(listed.len(), 1, "{listed:?}");
    assert_eq!(listed[0].to, fsx::key(&s.path("new/bob/Projects/app")));
    assert!(!listed[0].there);
    assert!(restore::clone_back(&env, &set, &v, "/etc", &Default::default()).is_err());
    restore::clone_back(&env, &set, &v, &listed[0].path, &Default::default()).unwrap();
    assert_eq!(fs::read_to_string(s.path("new/bob/Projects/app/a.txt")).unwrap(), "one");
    let again = restore::clone_back(&env, &set, &v, &listed[0].path, &Default::default());
    assert!(again.unwrap_err().contains("there already"));
}

#[test]
fn a_record_that_would_run_a_program_or_leave_the_backup_is_refused() {
    let s = sandbox();
    s.write("home/Projects/notes", "n");
    let mark = s.path("ran");
    let evil = Removed {
        path: fsx::key(&s.path("home/Projects/app")),
        remote: format!("ext::sh -c touch% {}", mark.display()),
        branch: "main".into(),
    };
    let outside = Removed { path: fsx::key(&s.path("home/.config/autostart/x")), remote: "https://h/x".into(), branch: String::new() };
    let (set, v) = backup(&s, &s.env, &[s.path("home/Projects")], vec![evil.clone(), outside]);
    let set = PathBuf::from(set);
    let listed = restore::removed(&s.env, &set, &v, &Default::default()).unwrap();
    assert_eq!(listed.len(), 1, "what is outside the backed-up folders is not offered: {listed:?}");
    assert!(restore::clone_back(&s.env, &set, &v, &evil.path, &Default::default()).is_err());
    assert!(!mark.exists());
}
