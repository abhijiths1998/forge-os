//! One test per way in which deleting a repository could lose a commit or a
//! file, plus the ways it is allowed to.
mod common;

use std::fs;

use common::{Sandbox, sandbox};
use stockpile_core::delete::{Around, Check, check, delete};
use stockpile_core::trash;

fn look(s: &Sandbox, repo: &str) -> Check {
    check(&s.env, &s.path(repo), &Around::default())
}

/// The check refuses, giving a reason that says `why`, and delete does too.
fn kept(s: &Sandbox, repo: &str, why: &str) {
    let c = look(s, repo);
    assert!(c.blockers.iter().any(|b| b.contains(why)), "expected a blocker with {why:?}, got {:?}", c.blockers);
    assert!(delete(&s.env, &s.path(repo), &c.token, true, &Around::default()).is_err());
    assert!(s.path(repo).exists());
}

fn fine(s: &Sandbox, repo: &str) -> Check {
    let c = look(s, repo);
    assert_eq!(c.blockers, Vec::<String>::new());
    c
}

#[test]
fn everything_pushed_goes_to_the_trash_and_comes_back() {
    let s = sandbox();
    s.repo("work/app");
    let c = fine(&s, "work/app");
    let d = delete(&s.env, &s.path("work/app"), &c.token, false, &Around::default()).unwrap();
    assert!(!s.path("work/app").exists());
    let t = d.trashed.unwrap();
    trash::restore(&t).unwrap();
    assert_eq!(fs::read_to_string(s.path("work/app/a.txt")).unwrap(), "one");
}

#[test]
fn permanent_delete() {
    let s = sandbox();
    s.repo("app");
    let c = fine(&s, "app");
    assert!(delete(&s.env, &s.path("app"), &c.token, true, &Around::default()).unwrap().trashed.is_none());
    assert!(!s.path("app").exists());
}

#[test]
fn modified_file() {
    let s = sandbox();
    s.repo("app");
    s.write("app/a.txt", "two");
    kept(&s, "app", "not committed");
}

#[test]
fn same_size_and_time_modification() {
    let s = sandbox();
    s.repo("app");
    let t = fs::metadata(s.path("app/a.txt")).unwrap().modified().unwrap();
    s.write("app/a.txt", "eno");
    fs::File::options().write(true).open(s.path("app/a.txt")).unwrap().set_modified(t).unwrap();
    s.git("app", &["config", "core.trustctime", "false"]);
    s.git("app", &["config", "core.checkStat", "minimal"]);
    kept(&s, "app", "not committed");
}

#[test]
fn modification_hidden_by_assume_unchanged() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["update-index", "--assume-unchanged", "a.txt"]);
    s.write("app/a.txt", "secretly different");
    assert_eq!(s.git("app", &["status", "--porcelain"]), "");
    kept(&s, "app", "not committed");
}

#[test]
fn modification_hidden_by_skip_worktree() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["update-index", "--skip-worktree", "a.txt"]);
    s.write("app/a.txt", "secretly different");
    kept(&s, "app", "not committed");
}

#[test]
fn staged_change_that_the_work_tree_no_longer_shows() {
    let s = sandbox();
    s.repo("app");
    s.write("app/a.txt", "staged");
    s.git("app", &["add", "a.txt"]);
    s.write("app/a.txt", "one");
    kept(&s, "app", "staged");
}

#[test]
fn untracked_file_even_when_status_hides_it() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["config", "status.showUntrackedFiles", "no"]);
    s.write("app/new.txt", "x");
    kept(&s, "app", "not in git");
}

#[test]
fn stash() {
    let s = sandbox();
    s.repo("app");
    s.write("app/a.txt", "stashed away");
    s.git("app", &["stash"]);
    kept(&s, "app", "stash");
}

#[test]
fn unpushed_commit() {
    let s = sandbox();
    s.repo("app");
    s.commit("app", "b.txt", "two");
    kept(&s, "app", "not on any remote: branch main");
}

#[test]
fn branch_that_was_never_pushed() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["checkout", "-qb", "side"]);
    s.commit("app", "b.txt", "two");
    s.git("app", &["checkout", "-q", "main"]);
    kept(&s, "app", "branch side");
}

#[test]
fn stale_remote_tracking_ref_is_not_believed() {
    let s = sandbox();
    s.repo("app");
    s.commit("app", "b.txt", "two");
    s.git("app", &["push", "-q"]);
    // Somebody force-pushes the old state: origin/main here still says "two".
    s.git("remotes/app.git", &["update-ref", "refs/heads/main", "HEAD~1"]);
    kept(&s, "app", "branch main");
}

#[test]
fn remote_that_moved_ahead_is_fine() {
    let s = sandbox();
    s.repo("app");
    let url = s.path("remotes/app.git");
    s.git(".", &["clone", "-q", url.to_str().unwrap(), "other"]);
    s.commit("other", "c.txt", "theirs");
    s.git("other", &["push", "-q"]);
    fine(&s, "app");
}

#[test]
fn branch_deleted_on_the_remote() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["checkout", "-qb", "gone"]);
    s.commit("app", "b.txt", "two");
    s.git("app", &["push", "-q", "-u", "origin", "gone"]);
    s.git("app", &["checkout", "-q", "main"]);
    s.git("app", &["branch", "-qD", "gone"]);
    s.git("remotes/app.git", &["update-ref", "-d", "refs/heads/gone"]);
    // Only the remote-tracking ref still holds that commit.
    kept(&s, "app", "origin/gone");
}

#[test]
fn tag_that_was_never_pushed() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["tag", "-a", "v1", "-m", "only here"]);
    kept(&s, "app", "tag v1");
    s.git("app", &["push", "-q", "origin", "v1"]);
    fine(&s, "app");
}

#[test]
fn detached_head_with_its_own_commit() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["checkout", "-q", "--detach"]);
    s.commit("app", "b.txt", "two");
    kept(&s, "app", "checked-out commit");
}

#[test]
fn custom_ref() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["notes", "add", "-m", "a note only here"]);
    kept(&s, "app", "notes/commits");
}

#[test]
fn replace_refs_cannot_fake_history() {
    let s = sandbox();
    s.repo("app");
    s.commit("app", "b.txt", "two");
    s.git("app", &["replace", "HEAD", "HEAD~1"]);
    let c = look(&s, "app");
    assert!(!c.blockers.is_empty(), "{c:?}");
}

#[test]
fn reflog_only_commits_are_warned_about() {
    let s = sandbox();
    s.repo("app");
    s.commit("app", "b.txt", "two");
    s.git("app", &["reset", "-q", "--hard", "HEAD~1"]);
    let c = fine(&s, "app");
    assert!(c.warnings.iter().any(|w| w.contains("reflog")), "{:?}", c.warnings);
}

#[test]
fn no_remote() {
    let s = sandbox();
    fs::create_dir_all(s.path("lonely")).unwrap();
    s.git("lonely", &["init", "-q"]);
    s.commit("lonely", "a", "1");
    kept(&s, "lonely", "no remote");
}

#[test]
fn unreachable_remote() {
    let s = sandbox();
    s.repo("app");
    fs::rename(s.path("remotes/app.git"), s.path("remotes/away.git")).unwrap();
    kept(&s, "app", "no remote could be asked");
}

#[test]
fn remote_inside_the_repository() {
    let s = sandbox();
    s.repo("app");
    s.git("app", &["init", "-q", "--bare", "inner.git"]);
    s.git("app", &["remote", "set-url", "origin", "./inner.git"]);
    kept(&s, "app", "inside");
}

#[test]
fn remote_in_a_folder_that_is_also_being_deleted() {
    let s = sandbox();
    s.repo("app");
    let around = Around { going: vec![s.path("remotes")], ..Around::default() };
    let c = check(&s.env, &s.path("app"), &around);
    assert!(c.blockers.iter().any(|b| b.contains("being deleted")), "{:?}", c.blockers);
}

#[test]
fn remote_that_borrows_this_history() {
    let s = sandbox();
    s.repo("app");
    let app = s.path("app");
    s.git(".", &["clone", "-q", "--bare", "--shared", app.to_str().unwrap(), "remotes/shared.git"]);
    let url = s.path("remotes/shared.git");
    s.git("app", &["remote", "set-url", "origin", url.to_str().unwrap()]);
    kept(&s, "app", "complete history");
}

#[test]
fn another_repository_borrows_its_objects() {
    let s = sandbox();
    s.repo("app");
    let app = s.path("app");
    s.git(".", &["clone", "-q", "--shared", app.to_str().unwrap(), "borrower"]);
    let around = Around { repos: vec![s.path("borrower")], ..Around::default() };
    let c = check(&s.env, &app, &around);
    assert!(c.blockers.iter().any(|b| b.contains("borrows")), "{:?}", c.blockers);
}

#[test]
fn submodule() {
    let s = sandbox();
    s.repo("lib");
    s.repo("app");
    let url = s.path("remotes/lib.git");
    s.git("app", &["submodule", "add", "-q", url.to_str().unwrap(), "lib"]);
    s.git("app", &["commit", "-qm", "add lib"]);
    s.git("app", &["push", "-q"]);
    // An unpushed commit inside the submodule.
    s.commit("app/lib", "inner.txt", "only here");
    kept(&s, "app", "submodules");
    assert!(look(&s, "app/lib").blockers.iter().any(|b| b.contains("kept elsewhere")));
}

#[test]
fn linked_work_tree() {
    let s = sandbox();
    s.repo("app");
    let wt = s.path("wt");
    s.git("app", &["worktree", "add", "-q", "-b", "other", wt.to_str().unwrap()]);
    s.git("app", &["push", "-q", "origin", "other"]);
    s.write("wt/uncommitted", "x");
    kept(&s, "app", "work trees");
    kept(&s, "wt", "kept elsewhere");
}

#[test]
fn bare_repository() {
    let s = sandbox();
    s.repo("app");
    kept(&s, "remotes/app.git", "bare");
}

#[test]
fn lfs_objects() {
    let s = sandbox();
    s.repo("app");
    s.write("app/.git/lfs/objects/ab/cd/abcd", "large");
    kept(&s, "app", "LFS");
}

#[test]
fn repository_inside_an_ignored_folder() {
    let s = sandbox();
    s.repo("app");
    s.commit("app", ".gitignore", "scratch/\n");
    s.git("app", &["push", "-q"]);
    fs::create_dir_all(s.path("app/scratch/inner")).unwrap();
    s.git("app/scratch/inner", &["init", "-q"]);
    s.commit("app/scratch/inner", "x", "only here");
    kept(&s, "app", "other repositories inside");
}

#[test]
fn ignored_files_are_listed_and_a_change_since_is_noticed() {
    let s = sandbox();
    s.repo("app");
    s.commit("app", ".gitignore", "*.local\n");
    s.git("app", &["push", "-q"]);
    s.write("app/notes.local", "kept nowhere else");
    let c = fine(&s, "app");
    assert_eq!(c.ignored.iter().map(|i| i.path.as_str()).collect::<Vec<_>>(), ["notes.local"]);
    s.write("app/more.local", "appeared since");
    let e = delete(&s.env, &s.path("app"), &c.token, false, &Around::default()).unwrap_err();
    assert!(e.contains("changed since"), "{e}");
}

#[test]
fn half_done_merge() {
    let s = sandbox();
    s.repo("app");
    s.write("app/.git/MERGE_HEAD", s.git("app", &["rev-parse", "HEAD"]) + "\n");
    kept(&s, "app", "merge is half done");
}

#[test]
fn work_tree_pointed_elsewhere() {
    let s = sandbox();
    s.repo("app");
    s.write("app/precious", "x");
    let empty = s.path("empty");
    fs::create_dir_all(&empty).unwrap();
    s.git("app", &["config", "core.worktree", empty.to_str().unwrap()]);
    kept(&s, "app", "somewhere else");
}

#[test]
fn never_the_home_folder_or_what_holds_a_backup() {
    let s = sandbox();
    s.repo("app");
    let mut env = s.env.clone();
    env.home = s.path("app/inside");
    let c = check(&env, &s.path("app"), &Around::default());
    assert!(c.blockers.iter().any(|b| b.contains("home")), "{:?}", c.blockers);
    fs::create_dir_all(s.path("app/backups")).unwrap();
    let around = Around { keep: vec![s.path("app/backups")], ..Around::default() };
    let c = check(&s.env, &s.path("app"), &around);
    assert!(c.blockers.iter().any(|b| b.contains("must stay")), "{:?}", c.blockers);
}
