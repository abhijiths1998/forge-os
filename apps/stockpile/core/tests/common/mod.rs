//! Throw-away homes and repositories under the build folder. Nothing here
//! reads or writes anything of the user's.
#![allow(dead_code)]
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU32, Ordering};

use stockpile_core::env::Env;

pub struct Sandbox {
    pub dir: PathBuf,
    pub env: Env,
}

impl Drop for Sandbox {
    fn drop(&mut self) {
        if !std::thread::panicking() {
            let _ = fs::remove_dir_all(&self.dir);
        }
    }
}

static N: AtomicU32 = AtomicU32::new(0);

pub fn sandbox() -> Sandbox {
    let dir = Path::new(env!("CARGO_TARGET_TMPDIR"))
        .join(format!("t{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
    let _ = fs::remove_dir_all(&dir);
    let home = dir.join("home");
    fs::create_dir_all(&home).unwrap();
    let dir = fs::canonicalize(&dir).unwrap();
    let home = dir.join("home");
    fs::write(
        home.join(".gitconfig"),
        "[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n[protocol \"file\"]\n\tallow = always\n",
    )
    .unwrap();
    let s = |p: PathBuf| p.to_string_lossy().into_owned();
    let env = Env {
        data_home: home.join(".local/share"),
        state_home: home.join(".local/state"),
        config_home: home.join(".config"),
        proc_root: "/proc".into(),
        git_env: vec![
            ("HOME".into(), s(home.clone())),
            ("GIT_CONFIG_GLOBAL".into(), s(home.join(".gitconfig"))),
            ("GIT_CONFIG_NOSYSTEM".into(), "1".into()),
            ("XDG_CONFIG_HOME".into(), s(home.join(".config"))),
        ],
        net_timeout_secs: 30,
        home,
    };
    Sandbox { dir, env }
}

impl Sandbox {
    pub fn path(&self, p: &str) -> PathBuf {
        self.dir.join(p)
    }

    pub fn write(&self, p: &str, data: impl AsRef<[u8]>) -> PathBuf {
        let p = self.path(p);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(&p, data).unwrap();
        p
    }

    /// git in `dir` (a path in the sandbox), as the test's own user would.
    pub fn git(&self, dir: &str, args: &[&str]) -> String {
        let out = Command::new("git")
            .current_dir(self.path(dir))
            .args(args)
            .envs(self.env.git_env.iter().map(|(k, v)| (k, v)))
            .output()
            .unwrap();
        assert!(out.status.success(), "git {args:?} in {dir}: {}", String::from_utf8_lossy(&out.stderr));
        String::from_utf8_lossy(&out.stdout).trim().to_owned()
    }

    pub fn commit(&self, repo: &str, file: &str, text: &str) {
        self.write(&format!("{repo}/{file}"), text);
        self.git(repo, &["add", "-A"]);
        self.git(repo, &["commit", "-qm", file]);
    }

    /// A repository at `name` with one commit, pushed to `remotes/name.git`.
    pub fn repo(&self, name: &str) -> PathBuf {
        fs::create_dir_all(self.path("remotes")).unwrap();
        fs::create_dir_all(self.path(name)).unwrap();
        let bare = format!("remotes/{}.git", name.replace('/', "-"));
        self.git(".", &["init", "-q", "--bare", &bare]);
        self.git(name, &["init", "-q"]);
        self.commit(name, "a.txt", "one");
        let url = self.path(&bare);
        self.git(name, &["remote", "add", "origin", url.to_str().unwrap()]);
        self.git(name, &["push", "-q", "-u", "origin", "main"]);
        self.path(name)
    }
}

pub fn random(len: usize, seed: u64) -> Vec<u8> {
    let mut s = seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1;
    (0..len)
        .map(|_| {
            s ^= s << 13;
            s ^= s >> 7;
            s ^= s << 17;
            (s >> 24) as u8
        })
        .collect()
}

/// Text that compresses, and differs with the seed.
pub fn prose(len: usize, seed: u64) -> Vec<u8> {
    let words = ["backup", "drive", "forge", "still", "water", "commit", "branch", "steam", "folder", "restore", "hash", "file"];
    let r = random(len / 4, seed);
    let mut out = Vec::with_capacity(len + 16);
    let mut i = 0;
    while out.len() < len {
        out.extend_from_slice(words[r[i % r.len()] as usize % words.len()].as_bytes());
        out.push(if r[(i * 7 + 3) % r.len()] % 11 == 0 { b'\n' } else { b' ' });
        i += 1;
    }
    out.truncate(len);
    out
}
