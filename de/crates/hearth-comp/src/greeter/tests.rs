//! The whole greeter against a stand-in greetd, driven by keys alone.

use std::{
    io::{Read, Write},
    os::unix::net::{UnixListener, UnixStream},
    path::PathBuf,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use serde_json::{Value, json};
use smithay::{
    input::keyboard::Keysym as K,
    output::{Mode, Output, PhysicalProperties, Subpixel},
    reexports::{calloop::EventLoop, wayland_server::Display},
};

use super::*;

/// A greetd that knows the password "right" (asha, and carol who is not listed) and "ben's" (ben), asks
/// ben for a code too, and remembers what it was told.
fn greetd(listener: UnixListener, heard: Arc<Mutex<Vec<Value>>>) {
    let read = |s: &mut UnixStream| -> Option<Value> {
        let mut len = [0; 4];
        s.read_exact(&mut len).ok()?;
        let mut body = vec![0; u32::from_ne_bytes(len) as usize];
        s.read_exact(&mut body).ok()?;
        serde_json::from_slice(&body).ok()
    };
    let Ok((mut stream, _)) = listener.accept() else { return };
    let mut user = String::new();
    let prompt = |kind: &str, text: &str| json!({"type": "auth_message", "auth_message_type": kind, "auth_message": text});
    let refused = json!({"type": "error", "error_type": "auth_error", "description": "no"});
    let ok = json!({"type": "success"});
    while let Some(request) = read(&mut stream) {
        heard.lock().unwrap().push(request.clone());
        let reply = match request["type"].as_str() {
            Some("create_session") => {
                user = request["username"].as_str().unwrap().into();
                prompt("secret", "Password: ")
            }
            Some("post_auth_message_response") => match (user.as_str(), request["response"].as_str()) {
                ("asha" | "carol", Some("right")) => ok.clone(),
                ("ben", Some("ben's")) => prompt("visible", "One-time code: "),
                ("ben", Some("1234")) => ok.clone(),
                _ => refused.clone(),
            },
            _ => ok.clone(),
        };
        let body = reply.to_string();
        let _ = stream.write_all(&(body.len() as u32).to_ne_bytes());
        let _ = stream.write_all(body.as_bytes());
    }
}

struct Rig {
    event_loop: EventLoop<'static, Forge>,
    state: Forge,
    heard: Arc<Mutex<Vec<Value>>>,
    root: PathBuf,
}

impl Rig {
    fn new(name: &str, listening: bool) -> Rig {
        let root = PathBuf::from(format!("/tmp/fgr-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let put = |path: &str, body: &str| {
            let p = root.join(path);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, body).unwrap();
        };
        put("usr/share/wayland-sessions/hearth.desktop", "[Desktop Entry]\nName=Hearth\nExec=hearth-session\nDesktopNames=Forge\n");
        put("usr/share/wayland-sessions/steam.desktop", "[Desktop Entry]\nName=Steam\nExec=hearth-session\n");
        put("usr/bin/hearth-session", "");
        std::fs::create_dir_all(root.join(prefs::STATE).join("greeter")).unwrap();
        let socket = root.join("greetd.sock");
        let heard = Arc::new(Mutex::new(Vec::new()));
        if listening {
            let listener = UnixListener::bind(&socket).unwrap();
            let heard = heard.clone();
            std::thread::spawn(move || greetd(listener, heard));
        }
        let mut event_loop = EventLoop::try_new().unwrap();
        let display = Display::new().unwrap();
        let mut state = Forge::new_greeter(&mut event_loop, display, true);
        let properties = PhysicalProperties { size: (0, 0).into(), subpixel: Subpixel::Unknown, make: "test".into(), model: "test".into() };
        let output = Output::new("test".into(), properties);
        output.change_current_state(Some(Mode { size: (1920, 1080).into(), refresh: 60_000 }), None, None, Some((0, 0).into()));
        state.space.map_output(&output, (0, 0));
        state.output = Some(output);
        let people = people::from_passwd("asha:x:1000:1000:Asha:/h:/bin/bash\nben:x:1001:1001::/h:/bin/bash\n");
        start(&mut state, root.clone(), socket, people).unwrap();
        Rig { event_loop, state, heard, root }
    }

    fn g(&self) -> &Greeter {
        self.state.greeter.as_ref().unwrap()
    }

    fn key(&mut self, sym: K, ch: Option<char>) {
        self.state.lock_key(sym, ch);
    }

    fn typed(&mut self, text: &str) {
        for c in text.chars() {
            self.key(K::a, Some(c));
        }
    }

    /// Lets replies arrive until greetd has nothing left to do.
    fn settle(&mut self) {
        let from = Instant::now();
        loop {
            self.event_loop.dispatch(Some(Duration::from_millis(5)), &mut self.state).unwrap();
            if self.g().done || (!self.state.lock.entry.checking && !self.g().busy()) {
                return;
            }
            assert!(from.elapsed() < Duration::from_secs(5), "no answer");
        }
    }

    fn enter(&mut self) {
        self.key(K::Return, None);
        self.settle();
    }

    fn line(&self) -> Option<String> {
        line(self.g(), &self.state.lock.entry, false, Instant::now())
    }

    fn heard(&self) -> Vec<Value> {
        self.heard.lock().unwrap().clone()
    }
}

impl Drop for Rig {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.root);
    }
}

#[test]
fn nothing_can_connect_and_nothing_is_started() {
    let rig = Rig::new("alone", true);
    assert!(rig.state.socket_name.is_empty(), "no Wayland socket");
    assert!(rig.state.lock.is_locked(), "so no key binding runs and no window gets the keyboard");
    assert!(!rig.state.spawn_child("true"));
    let rig_build = cfg!(feature = "fake-auth") && std::env::var_os("FORGE_TEST_INPUT").is_some();
    assert!(rig_build || rig.state.ipc.path().as_os_str().is_empty(), "no IPC socket");
    let c = &rig.state.config;
    assert_eq!((c.idle.lock_after_secs, c.idle.suspend_after_secs), (0, 0));
}

#[test]
fn the_right_password_logs_in_and_is_remembered() {
    let mut rig = Rig::new("in", true);
    rig.typed("wrong");
    rig.enter();
    assert_eq!(rig.line().as_deref(), Some("Wrong password"));
    assert!(!rig.g().done);
    assert!(!own_state(&rig.root, "logged").exists());
    // Down to the sessions, choose Steam, back to the field.
    rig.key(K::Tab, None);
    rig.key(K::Right, None);
    rig.key(K::Escape, None);
    rig.typed("right");
    rig.enter();
    assert!(rig.g().done);
    let start = rig.heard().pop().unwrap();
    assert_eq!(start["type"], "start_session");
    assert_eq!(start["cmd"].as_array().unwrap()[1..], [json!("--run-session"), json!("steam.desktop")]);
    assert!(start["env"].as_array().unwrap().contains(&json!("XDG_SESSION_TYPE=wayland")));
    let last = std::fs::read_to_string(own_state(&rig.root, "last")).unwrap();
    assert_eq!(last, "asha\nsteam.desktop\n");
}

#[test]
fn two_people_and_two_questions() {
    let mut rig = Rig::new("two", true);
    rig.key(K::ISO_Left_Tab, None);
    assert_eq!(rig.g().focus, Some(Hit::Person(0)));
    rig.typed("half");
    rig.key(K::ISO_Left_Tab, None);
    rig.key(K::Right, None);
    assert_eq!(rig.g().person, 1);
    assert!(rig.state.lock.entry.shapes.is_empty(), "what was typed for one is not sent for another");
    rig.key(K::Return, None);
    assert_eq!(rig.g().focus, None);
    rig.typed("ben's");
    rig.enter();
    assert_eq!(rig.g().prompt, Some(("One-time code".into(), false)));
    assert_eq!(rig.line().as_deref(), Some("One-time code"));
    rig.typed("1234");
    assert_eq!(rig.state.lock.entry.visible(), "1234");
    rig.enter();
    assert!(rig.g().done);
    assert_eq!(rig.heard()[0]["username"], "ben");
}

#[test]
fn a_name_that_is_not_listed_can_be_typed() {
    let mut rig = Rig::new("other", true);
    rig.key(K::ISO_Left_Tab, None);
    rig.key(K::Right, None);
    rig.key(K::Right, None);
    assert!(rig.g().naming());
    assert_eq!(rig.g().prompt, Some(("User name".into(), false)));
    rig.key(K::Return, None);
    // Nothing, and what cannot be a name, asks nobody anything.
    rig.enter();
    rig.typed("../x");
    rig.enter();
    assert!(rig.g().naming() && rig.heard().is_empty());
    rig.key(K::Escape, None);
    rig.typed("carol");
    assert_eq!(rig.state.lock.entry.visible(), "carol", "a name is seen as it is typed");
    rig.enter();
    assert!(!rig.g().naming());
    assert_eq!(rig.state.lock.entry.visible(), "");
    // Escape goes back to the name.
    rig.key(K::Escape, None);
    assert!(rig.g().naming());
    rig.typed("carol");
    rig.enter();
    rig.typed("right");
    rig.enter();
    assert!(rig.g().done);
    assert_eq!(rig.heard()[0]["username"], "carol");
    assert!(std::fs::read_to_string(own_state(&rig.root, "last")).unwrap().starts_with("carol\n"));
    assert!(own_state(&rig.root, "logged").exists(), "the watchdog is told of the login");
}

#[test]
fn being_told_to_stop_is_told_to_the_watchdog() {
    let rig = Rig::new("stopped", true);
    assert!(!own_state(&rig.root, "stopped").exists());
    rig.state.greeter_told_to_stop();
    assert!(own_state(&rig.root, "stopped").exists());
}

#[test]
fn a_login_service_that_is_gone_is_said() {
    let mut rig = Rig::new("gone", false);
    assert_eq!(rig.line().as_deref(), Some(GONE));
    rig.typed("right");
    rig.enter();
    assert_eq!(rig.line().as_deref(), Some(GONE));
    assert!(!rig.g().done);
}

#[test]
fn restart_and_shut_down_ask_once() {
    let mut rig = Rig::new("power", true);
    // Tab: password, sessions, power.
    rig.key(K::Tab, None);
    rig.key(K::Tab, None);
    assert_eq!(rig.g().focus, Some(Hit::Power(0)));
    rig.key(K::Right, None);
    rig.key(K::Right, None);
    assert_eq!(rig.g().focus, Some(Hit::Power(2)));
    rig.key(K::Return, None);
    assert_eq!(rig.g().power_labels()[2], "Shut down?");
    assert_eq!(rig.line().as_deref(), Some("Press Shut down again to do it"));
    rig.key(K::Escape, None);
    assert_eq!(rig.g().power_labels()[2], "Shut down");
    // Typing goes to the field from wherever the keyboard was.
    rig.typed("ab");
    assert_eq!((rig.g().focus, rig.state.lock.entry.shapes.len()), (None, 2));
}

#[test]
fn only_a_frame_on_a_screen_counts_as_up() {
    let mut rig = Rig::new("up", true);
    let up = own_state(&rig.root, "up");
    assert!(!up.exists());
    rig.state.greeter_frame_shown();
    assert!(up.exists());
    // Without greetd the screen is no use to anyone.
    let mut deaf = Rig::new("deaf", false);
    deaf.state.greeter_frame_shown();
    assert!(!own_state(&deaf.root, "up").exists());
}

#[test]
fn the_system_keyboard() {
    let x11 = "Section \"InputClass\"\n  Option \"XkbLayout\" \"us,in\"\n  Option \"XkbVariant\" \",eng\"\nEndSection\n";
    assert_eq!(system_keyboard(x11, ""), ("us,in".into(), ",eng".into(), "".into()));
    assert_eq!(system_keyboard("", "KEYMAP=de-latin1\n").0, "de");
    assert_eq!(system_keyboard("", "KEYMAP=uk\n").0, "gb");
    assert_eq!(system_keyboard("", "KEYMAP=us\nXKBLAYOUT=fr\n").0, "fr");
    assert_eq!(system_keyboard("", "").0, "us");
}
