use forge_ipc::{Event, FocusMode, config::SoundSettings};

use super::{fake::*, *};
use crate::notifications::{self, Ring};

fn note(app: &str, urgency: u32) -> Notification {
    Notification { id: 1, app_name: app.into(), app_icon: String::new(), summary: "s".into(), body: String::new(), actions: vec![], urgency, time_ms: 1, timeout_ms: -1, image: None }
}

fn on() -> SoundSettings {
    SoundSettings { off: vec![], ..Default::default() }
}

/// Whatever is shipped is named for a sound, decodes and is short.
#[test]
fn what_ships_can_be_played() {
    let shipped = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../session/sounds");
    for e in std::fs::read_dir(shipped).unwrap().flatten() {
        let name = e.file_name().into_string().unwrap();
        let Some((id, "oga" | "wav")) = name.rsplit_once('.') else { continue };
        assert!(IDS.contains(&id), "{name}");
        let p = sndfile::read(&e.path()).unwrap_or_else(|| panic!("{name} can't be read"));
        assert!(p.length() <= Duration::from_millis(4500), "{name}");
    }
}

#[test]
fn oga_and_wav_are_read_and_oga_comes_first() {
    let dir = std::env::temp_dir().join(format!("hearth-kinds-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    assert_eq!(load(&dir, "start"), None);
    std::fs::write(dir.join("start.wav"), tick()).unwrap();
    assert_eq!(load(&dir, "start").map(|p| (p.rate, p.channels, p.data.len())), Some((8000, 1, 1600)));
    std::fs::copy(Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/data/tick.oga"), dir.join("start.oga")).unwrap();
    let oga = load(&dir, "start").unwrap();
    assert_eq!((oga.rate, oga.channels), (44100, 2));
    assert!((95..=105).contains(&oga.length().as_millis()));
    std::fs::write(dir.join("lock.oga"), "not a sound").unwrap();
    assert_eq!(load(&dir, "lock"), None);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_sound_without_a_file_is_silent_and_holds_nothing_up() {
    let hub = Hub::new();
    let heard = Heard::default();
    hub.sounds.connect(Box::new(heard.clone()), "/nonexistent".into(), on, || false);
    for id in IDS {
        assert!(hub.sound(id).is_none(), "{id}");
        hub.preview(id).unwrap();
    }
    assert!(heard.take().is_empty());
}

#[test]
fn defaults_leave_lock_and_unlock_out_and_unknown_names_are_nothing() {
    let hub = Hub::new();
    let heard = listen(&hub, SoundSettings { off: vec!["lock".into(), "unlock".into(), "gone".into()], ..Default::default() }, false);
    for id in ["lock", "unlock", "nothing", "../start", "start"] {
        hub.sound(id);
    }
    assert_eq!(heard.take(), ["start"]);
}

#[test]
fn the_switch_the_volume_and_a_muted_output() {
    for cfg in [SoundSettings { enabled: false, ..on() }, SoundSettings { volume: 0, ..on() }] {
        let hub = Hub::new();
        let heard = listen(&hub, cfg, false);
        assert!(hub.sound("alarm").is_none());
        assert_eq!(heard.take(), [] as [&str; 0]);
        // Settings' play button still plays.
        hub.preview("alarm").unwrap();
        assert_eq!(heard.take(), ["alarm"]);
    }
    let hub = Hub::new();
    let heard = listen(&hub, on(), false);
    hub.modify(|s| s.audio.muted = true);
    hub.sound("notification");
    hub.sound("alarm");
    assert!(heard.take().is_empty());
}

#[test]
fn do_not_disturb_and_focus_leave_only_alarm_and_battery() {
    for focus in [false, true] {
        let hub = Hub::new();
        let heard = listen(&hub, on(), false);
        hub.modify(|s| {
            s.dnd = !focus;
            s.focus = focus.then(FocusMode::default);
        });
        for id in IDS {
            hub.sound(id);
        }
        assert_eq!(heard.take(), ["alarm", "battery-low"]);
    }
    // A break is not Focus.
    let hub = Hub::new();
    let heard = listen(&hub, on(), false);
    hub.modify(|s| s.focus = Some(FocusMode { on_break: true, ..Default::default() }));
    hub.sound("notification");
    assert_eq!(heard.take(), ["notification"]);
}

#[test]
fn a_shared_screen_hears_no_messages() {
    let hub = Hub::new();
    let heard = listen(&hub, on(), true);
    for id in ["notification", "urgent", "finished", "alarm", "battery-low", "volume"] {
        hub.sound(id);
    }
    assert_eq!(heard.take(), ["alarm", "battery-low", "volume"]);
}

#[test]
fn a_held_volume_key_does_not_pile_up() {
    let hub = Hub::new();
    let heard = listen(&hub, on(), false);
    let start = Instant::now();
    while start.elapsed() < Duration::from_millis(900) {
        hub.sound("volume");
        std::thread::sleep(Duration::from_millis(30));
    }
    // One every 400 ms at most: 0, 400, 800.
    assert!((2..=3).contains(&heard.take().len()));
}

#[test]
fn sleep_and_the_moments_after_it_are_silent() {
    let hub = Hub::new();
    let heard = listen(&hub, on(), false);
    hub.sounds.sleeping(true);
    for id in ["device-in", "charger", "lock"] {
        hub.sound(id);
    }
    hub.sounds.sleeping(false);
    for id in ["device-out", "device-in", "charger", "unlock"] {
        hub.sound(id);
    }
    assert_eq!(heard.take(), ["unlock"]);
}

#[test]
fn sign_in_once_a_session() {
    let dir = std::env::temp_dir().join(format!("hearth-signin-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (sock, marker) = (dir.join("forge.sock"), dir.join("forge/signed-in"));
    assert!(!first_of_session(&sock, &marker), "no compositor, no session");
    std::fs::write(&sock, "").unwrap();
    assert!(first_of_session(&sock, &marker));
    assert!(!first_of_session(&sock, &marker), "a restarted daemon is quiet");
    // The next login's compositor makes its socket anew.
    std::thread::sleep(Duration::from_millis(20));
    std::fs::write(dir.join("new"), "").unwrap();
    std::fs::rename(dir.join("new"), &sock).unwrap();
    assert!(first_of_session(&sock, &marker));
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn which_sound_a_notification_makes() {
    let own = Origin::default();
    let said = |sound: &str| Origin { sound: sound.into(), ..Default::default() };
    let boxed = Origin { boxed: Some("org.x.App".into()), category: "x-forge.alarm".into(), ..Default::default() };
    assert_eq!(for_notification(&note("a", 1), &own, false), "notification");
    assert_eq!(for_notification(&note("a", 2), &own, false), "urgent");
    assert_eq!(for_notification(&note("Focus timer", 1), &own, false), "alarm");
    assert_eq!(for_notification(&note("a", 1), &said("alarm-clock-elapsed"), false), "alarm");
    assert_eq!(for_notification(&note("a", 1), &said("complete"), false), "finished");
    assert_eq!(for_notification(&note("a", 2), &said("battery-low"), false), "urgent", "only the desktop's");
    assert_eq!(for_notification(&note("a", 2), &Origin { desktop: true, ..said("battery-low") }, false), "battery-low");
    assert_eq!(for_notification(&note("Focus timer", 1), &boxed, false), "notification", "a box cannot ring through");
    assert_eq!(for_notification(&note("a", 1), &boxed, true), "alarm");
}

#[test]
fn notifications_ring_once_and_suppress_sound_is_honoured() {
    let hub = Hub::new();
    let heard = listen(&hub, on(), false);
    let mut events = hub.events.subscribe();
    notifications::deliver(&hub, note("a", 1), false, &Origin::default(), Ring { quiet: true, file: None });
    assert!(heard.take().is_empty(), "suppress-sound");
    assert!(matches!(events.try_recv(), Ok(Event::Notification { .. })), "shown all the same");
    notifications::deliver(&hub, note("a", 1), false, &Origin::default(), Ring::default());
    notifications::deliver(&hub, note("b", 1), false, &Origin::default(), Ring::default());
    assert_eq!(heard.take(), ["notification"], "a burst is one sound");
    notifications::post_sound(&hub, "Battery low", "", 2, "battery-low");
    assert_eq!(heard.take(), ["battery-low"]);
    // Do Not Disturb: nothing pops up, but a timer still rings.
    hub.modify(|s| s.dnd = true);
    std::thread::sleep(Duration::from_millis(850));
    notifications::deliver(&hub, note("a", 1), false, &Origin::default(), Ring::default());
    notifications::deliver(&hub, note("Focus timer", 1), false, &Origin::default(), Ring::default());
    assert_eq!(heard.take(), ["alarm"]);
}

#[test]
fn only_a_small_plain_wav_is_a_sound_file() {
    let dir = std::env::temp_dir().join(format!("hearth-wav-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let good = tick();
    std::fs::write(dir.join("a b.wav"), &good).unwrap();
    assert!(hint_file(dir.join("a b.wav").to_str().unwrap()).is_some());
    assert!(hint_file(&format!("file://{}/a%20b.wav", dir.display())).is_some());
    let mut long = good.clone();
    long.truncate(44);
    long[4..8].copy_from_slice(&(36 + 1_200_000u32).to_le_bytes());
    long[24..28].copy_from_slice(&8000u32.to_le_bytes());
    long[40..44].copy_from_slice(&1_200_000u32.to_le_bytes());
    long.resize(44 + 1_200_000, 0);
    std::fs::write(dir.join("long.wav"), long).unwrap();
    std::fs::write(dir.join("not.wav"), "OggS....").unwrap();
    std::fs::write(dir.join("cut.wav"), &good[..30]).unwrap();
    for bad in ["long.wav", "not.wav", "cut.wav", "gone.wav", ""] {
        assert_eq!(hint_file(dir.join(bad).to_str().unwrap()), None, "{bad}");
    }
    for bad in ["/dev/zero", "http://x/a.wav", "a.wav"] {
        assert_eq!(hint_file(bad), None, "{bad}");
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn quieter_on_the_slider() {
    let p = Pcm { rate: 48000, channels: 1, data: 10000i16.to_le_bytes().to_vec() };
    assert_eq!(p.scaled(50).data, 2500i16.to_le_bytes());
}
