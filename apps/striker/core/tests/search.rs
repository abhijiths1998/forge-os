//! The built-in search (docs/SEARXNG.md): the real box and the real starting
//! and stopping, around a stand-in for SearXNG (examples/fake-search.rs).
//! Nothing here reaches the internet.

use std::{
    os::unix::fs::{FileTypeExt, PermissionsExt},
    path::PathBuf,
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};

use striker::web::{
    Net, Searched,
    builtin::{Builtin, Setup},
};

struct Dir(PathBuf);

impl Dir {
    fn new(name: &str, mode: &str) -> Self {
        let p = std::env::temp_dir().join(format!("striker-search-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(p.join("program")).unwrap();
        let fake = PathBuf::from(env!("CARGO_BIN_EXE_striker")).parent().unwrap().join("examples/fake-search");
        std::fs::copy(fake, p.join("program/fake-search")).unwrap();
        std::fs::write(p.join("program/home"), std::env::var("HOME").unwrap()).unwrap();
        let d = Dir(p.canonicalize().unwrap());
        d.mode(mode);
        d
    }

    fn mode(&self, mode: &str) {
        std::fs::write(self.0.join("program/mode"), mode).unwrap();
    }

    fn setup(&self) -> Setup {
        Setup { program: self.0.join("program/fake-search"), run: Some(self.0.join("run")), game: || false, idle: Duration::from_secs(600), ready: Duration::from_secs(15) }
    }

    /// Processes of this test's program, the box around it included.
    fn processes(&self) -> usize {
        let program = self.0.join("program/fake-search");
        let mine = program.to_str().unwrap();
        std::fs::read_dir("/proc").unwrap().flatten().filter(|e| std::fs::read(e.path().join("cmdline")).is_ok_and(|c| String::from_utf8_lossy(&c).contains(mine))).count()
    }

    fn folders(&self) -> Vec<PathBuf> {
        std::fs::read_dir(self.0.join("run")).into_iter().flatten().flatten().map(|e| e.path()).collect()
    }

    /// Ends in time, and leaves neither a process nor a socket.
    fn nothing_left(&self) {
        let end = Instant::now() + Duration::from_secs(5);
        while self.processes() > 0 {
            assert!(Instant::now() < end, "still running");
            std::thread::sleep(Duration::from_millis(50));
        }
        assert!(self.folders().is_empty(), "{:?}", self.folders());
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn search(b: &Builtin, words: &str) -> Result<Searched, String> {
    Net::default().builtin(b, words, &|| false)
}

#[test]
fn one_start_serves_two_searches_on_a_socket_only_the_user_reaches() {
    let d = Dir::new("once", "ok");
    let b = Builtin::new(d.setup());
    assert!(!b.running());
    let first = search(&b, "one two").unwrap();
    let second = search(&b, "three").unwrap();
    assert_eq!(first.hits[0].title, second.hits[0].title, "started twice");
    assert_eq!(first.hits[0].text, "/search?q=one%20two&format=json");
    assert_eq!(first.engines, ["google cse", "wikipedia"]);
    assert_eq!(std::fs::metadata(d.0.join("run")).unwrap().permissions().mode() & 0o777, 0o700);
    let folders = d.folders();
    assert_eq!(folders.len(), 1);
    assert_eq!(std::fs::metadata(&folders[0]).unwrap().permissions().mode() & 0o777, 0o700);
    assert!(std::fs::metadata(folders[0].join("s")).unwrap().file_type().is_socket());
    assert!(d.processes() > 0);
    // Striker ends: nothing stays, and nothing starts again.
    b.close();
    assert!(!b.running());
    d.nothing_left();
    assert!(search(&b, "four").is_err());
    d.nothing_left();

    // Dropping it ends it too, and the next start has a new secret.
    let b = Builtin::new(d.setup());
    assert_ne!(search(&b, "five").unwrap().hits[0].title, first.hits[0].title);
    drop(b);
    d.nothing_left();
}

#[test]
fn the_box_has_the_network_but_no_home_and_no_environment() {
    let d = Dir::new("probe", "probe");
    let b = Builtin::new(d.setup());
    let seen = search(&b, "probe").unwrap();
    let fact = |name: &str| seen.hits.iter().find(|h| h.title == name).unwrap_or_else(|| panic!("{name}: {seen:?}")).text.clone();
    for name in fact("env").split(',') {
        assert!(["HOME", "LANG", "PATH", "PWD", "SEARXNG_BIND_ADDRESS", "SEARXNG_SECRET"].contains(&name), "{name}");
    }
    // Only the way down to its own folder, if that lies under home at all.
    assert!(fact("home_entries").parse::<usize>().unwrap() <= 1, "{seen:?}");
    assert_eq!(fact("run_user"), "0");
    assert_eq!(fact("usr_writable"), "false");
    assert_eq!(fact("own_writable"), "false");
    assert_eq!(fact("passwd"), "false");
    assert_eq!(fact("limits"), "1073741824 256");
    assert_eq!(fact("secret_on_a_command_line"), "false");
}

#[test]
fn idle_and_turned_off_stop_it() {
    let d = Dir::new("idle", "ok");
    let b = Builtin::new(Setup { idle: Duration::from_millis(300), ..d.setup() });
    search(&b, "a").unwrap();
    b.tick(true);
    assert!(b.running(), "not idle yet");
    std::thread::sleep(Duration::from_millis(400));
    b.tick(true);
    assert!(!b.running());
    d.nothing_left();
    // Off: at once, idle or not.
    search(&b, "b").unwrap();
    b.tick(false);
    assert!(!b.running());
    d.nothing_left();
}

#[test]
fn stop_ends_a_start_and_one_never_ready_is_given_up() {
    let d = Dir::new("never", "never");
    let b = Builtin::new(d.setup());
    let began = Instant::now();
    let e = Net::default().builtin(&b, "x", &|| began.elapsed() > Duration::from_millis(500)).unwrap_err();
    assert_eq!(e, "Stopped.");
    assert!(began.elapsed() < Duration::from_secs(5) && !b.running());
    d.nothing_left();

    let b = Builtin::new(Setup { ready: Duration::from_secs(1), ..d.setup() });
    assert_eq!(search(&b, "x").unwrap_err(), "The built-in search wasn't ready after 1 seconds.");
    assert!(!b.running());
    d.nothing_left();

    // A slow one is waited for.
    d.mode("slow");
    assert!(search(&Builtin::new(d.setup()), "x").is_ok());
}

#[test]
fn a_crash_is_said_and_the_next_search_starts_again() {
    let d = Dir::new("crash", "crash");
    let b = Builtin::new(d.setup());
    let e = search(&b, "x").unwrap_err();
    assert!(e.contains("stopped while starting") && e.contains("No module named 'flask'"), "{e}");
    d.nothing_left();
    d.mode("dies");
    let e = search(&b, "secret words").unwrap_err();
    // What it printed once it was ready is not repeated.
    assert!(e.contains("built-in search") && !e.contains("secret"), "{e}");
    d.mode("ok");
    // On a busy computer the dead one may take a moment to be gone.
    assert!((0..30).any(|_| search(&b, "x").is_ok() || { std::thread::sleep(Duration::from_millis(100)); false }));
    let e = search(&Builtin::new(Setup { program: "/nonexistent".into(), ..d.setup() }), "x").unwrap_err();
    assert!(e.contains("isn't installed"), "{e}");
}

#[test]
fn a_game_stops_it_and_keeps_it_from_starting() {
    static GAME: AtomicBool = AtomicBool::new(false);
    let d = Dir::new("game", "ok");
    let b = Builtin::new(Setup { game: || GAME.load(Ordering::SeqCst), ..d.setup() });
    search(&b, "x").unwrap();
    GAME.store(true, Ordering::SeqCst);
    b.tick(true);
    assert!(!b.running());
    d.nothing_left();
    let e = search(&b, "x").unwrap_err();
    assert!(e.contains("game is running"), "{e}");
    d.nothing_left();

    // A game that starts while it starts.
    GAME.store(false, Ordering::SeqCst);
    d.mode("never");
    let e = std::thread::scope(|s| {
        s.spawn(|| {
            while !b.running() {
                std::thread::sleep(Duration::from_millis(20));
            }
            GAME.store(true, Ordering::SeqCst);
            b.tick(true);
        });
        search(&b, "x").unwrap_err()
    });
    assert_eq!(e, "The built-in search was stopped: a game started.");
    d.nothing_left();
}
