//! A scanned repository must not get to run anything, and nothing may sit at
//! a prompt.
mod common;

use std::fs;
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::time::{Duration, Instant};

use common::{Sandbox, sandbox};
use stockpile_core::delete::{Around, check};
use stockpile_core::git;
use stockpile_core::scan::scan;

/// A repository whose settings run `mark` in every way git offers.
fn hostile(s: &Sandbox) -> std::path::PathBuf {
    s.repo("evil");
    let marks = s.path("marks");
    fs::create_dir_all(&marks).unwrap();
    let script = |name: &str, body: &str| {
        let p = s.write(&format!("tools/{name}"), format!("#!/bin/sh\ntouch {}/{name}\n{body}\n", marks.display()));
        fs::set_permissions(&p, fs::Permissions::from_mode(0o755)).unwrap();
        p.to_string_lossy().into_owned()
    };
    let cfg = |k: &str, v: &str| {
        s.git("evil", &["config", k, v]);
    };
    s.commit("evil", ".gitattributes", "*.txt filter=x diff=x\n");
    s.git("evil", &["push", "-q"]);
    cfg("core.fsmonitor", &script("fsmonitor", ""));
    cfg("core.hooksPath", s.path("tools").to_str().unwrap());
    script("post-index-change", "");
    script("reference-transaction", "");
    script("pre-push", "");
    cfg("filter.x.clean", &script("clean", "cat"));
    cfg("filter.x.smudge", &script("smudge", "cat"));
    cfg("filter.x.process", &script("process", "exit 1"));
    cfg("filter.x.required", "true");
    cfg("diff.x.textconv", &script("textconv", "cat"));
    cfg("diff.external", &script("external", ""));
    cfg("core.sshCommand", &script("ssh", "exit 1"));
    cfg("core.pager", &script("pager", "cat"));
    cfg("core.askPass", &script("askpass", "echo x"));
    cfg("credential.helper", &format!("!{}", script("credential", "")));
    cfg("log.showSignature", "true");
    cfg("gpg.program", &script("gpg", "exit 1"));
    cfg("remote.origin.uploadpack", &script("uploadpack", "exec git-upload-pack \"$@\""));
    cfg("remote.origin.receivepack", &script("receivepack", "exec git-receive-pack \"$@\""));
    // And the same again from a file the settings include.
    s.write("evil/.git/more", format!("[core]\n\tfsmonitor = {}\n[filter \"y\"]\n\tclean = {}\n", script("included", ""), script("included-clean", "cat")));
    cfg("include.path", "more");
    s.write("evil/.git/info/attributes", "*.dat filter=y\n");
    s.write("evil/x.dat", "data");
    s.write("evil/a.txt", "changed, so that status has to read it");
    // What the setting up itself ran does not count.
    fs::remove_dir_all(&marks).unwrap();
    fs::create_dir_all(&marks).unwrap();
    s.path("evil")
}

fn marks(s: &Sandbox) -> Vec<String> {
    fs::read_dir(s.path("marks")).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect()
}

#[test]
fn the_trap_is_real() {
    let s = sandbox();
    hostile(&s);
    let _ = std::process::Command::new("git")
        .current_dir(s.path("evil"))
        .args(["status", "--porcelain"])
        .envs(s.env.git_env.iter().map(|(k, v)| (k, v)))
        .output();
    assert!(!marks(&s).is_empty(), "plain git status should have run something");
}

#[test]
fn looking_runs_nothing() {
    let s = sandbox();
    let repo = hostile(&s);
    let stop = Default::default();
    let found = scan(&s.env, &[s.path("evil")], 30, &[], &stop, &mut |_, _| {}).unwrap();
    assert_eq!(found.repos.len(), 1);
    assert!(found.repos[0].risky.iter().any(|r| r.contains("fsmonitor")), "{:?}", found.repos[0].risky);
    assert!(found.repos[0].changes >= 1);
    let preview = git::commit_preview(&s.env, &repo).unwrap();
    assert!(preview.hooks && preview.needs_trust.is_some());
    let c = check(&s.env, &repo, &Around::default());
    assert!(!c.blockers.is_empty());
    assert_eq!(marks(&s), Vec::<String>::new());
}

#[test]
fn committing_and_pushing_need_a_yes_for_its_programs() {
    let s = sandbox();
    let repo = hostile(&s);
    let refused = git::commit(&s.env, &repo, &["x.dat".into()], "m", false).unwrap_err();
    assert!(refused.contains("allowed"), "{refused}");
    git::push(&s.env, &repo, false, &["main".into()], &[]).unwrap();
    assert_eq!(marks(&s), Vec::<String>::new());
}

#[test]
fn a_remote_that_asks_for_a_password_fails_instead_of_waiting() {
    let s = sandbox();
    s.repo("app");
    let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = server.local_addr().unwrap().port();
    std::thread::spawn(move || {
        for c in server.incoming().take(8) {
            let mut c = c.unwrap();
            let _ = c.read(&mut [0; 4096]);
            let _ = c.write_all(b"HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"x\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        }
    });
    s.git("app", &["remote", "set-url", "origin", &format!("http://127.0.0.1:{port}/app.git")]);
    let t = Instant::now();
    let c = check(&s.env, &s.path("app"), &Around::default());
    assert!(c.blockers.iter().any(|b| b.contains("no remote could be asked")), "{:?}", c.blockers);
    let pushed = git::push(&s.env, &s.path("app"), false, &["main".into()], &[]).unwrap();
    assert!(!pushed.failed.is_empty());
    assert!(t.elapsed() < Duration::from_secs(20), "{:?}", t.elapsed());
}

#[test]
fn a_remote_that_never_answers_is_given_up_on() {
    let s = sandbox();
    s.repo("app");
    let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = server.local_addr().unwrap().port();
    s.git("app", &["remote", "set-url", "origin", &format!("http://127.0.0.1:{port}/app.git")]);
    let mut env = s.env.clone();
    env.net_timeout_secs = 2;
    let t = Instant::now();
    let c = check(&env, &s.path("app"), &Around::default());
    assert!(!c.blockers.is_empty());
    assert!(t.elapsed() < Duration::from_secs(20));
    drop(server);
}

#[test]
fn an_ext_remote_is_not_run() {
    let s = sandbox();
    s.repo("app");
    let mark = s.path("ran");
    s.git("app", &["remote", "set-url", "origin", &format!("ext::sh -c touch% {}", mark.display())]);
    s.git("app", &["config", "protocol.ext.allow", "always"]);
    let _ = check(&s.env, &s.path("app"), &Around::default());
    let _ = git::push(&s.env, &s.path("app"), false, &["main".into()], &[]);
    assert!(!mark.exists());
}
