use forge_ipc::{Config, Notification, config::FocusProfile};

use super::*;

fn note(id: u32, app: &str, title: &str, urgency: u32) -> Notification {
    Notification { id, app_name: app.into(), app_icon: "".into(), summary: title.into(), body: "".into(), actions: vec![], urgency, time_ms: id as i64, timeout_ms: -1, image: None }
}

/// Wall, boot and awake clocks moved together.
fn later(now: &Now, ms: i64) -> Now {
    Now { wall: now.wall + ms, boot: now.boot + ms, mono: now.mono + ms, boot_id: now.boot_id.clone() }
}

fn start_at() -> Now {
    Now { wall: 1_800_000_000_000, boot: 1_000_000, mono: 900_000, boot_id: "a".into() }
}

fn config() -> Config {
    let mut c = Config::default();
    c.focus_profiles = vec![
        FocusProfile { name: "Deep work".into(), minutes: 45, ..Default::default() },
        FocusProfile { name: "Study".into(), work_minutes: 25, break_minutes: 5, ..Default::default() },
    ];
    c
}

fn temp(name: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("hearth-focus-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    d
}

fn mode(hub: &Hub) -> Option<forge_ipc::FocusMode> {
    hub.read(|s| s.focus.clone())
}

fn shown(hub: &Hub) -> Vec<String> {
    hub.read(|s| s.notifications.iter().map(|n| n.summary.clone()).collect())
}

#[test]
fn what_comes_through() {
    let p = FocusProfile {
        allow_urgent: false,
        allow_apps: vec!["org.telegram.desktop".into(), "org.x.Mail".into()],
        allow_people: vec!["Sam".into()],
        ..Default::default()
    };
    let names = |id: &str| if id == "org.x.Mail" { "Postbox".to_string() } else { id.to_string() };
    let plain = Origin::default();
    let through = |n: &Notification, o: &Origin| passes(&p, n, o, &names);
    assert!(!through(&note(1, "Chat", "hello", 1), &plain));
    assert!(!through(&note(1, "Chat", "hello", 2), &plain));
    assert!(passes(&FocusProfile::default(), &note(1, "Chat", "hello", 2), &plain, &names));
    // Allowed apps: by name, by entry and by the shown name of the id.
    assert!(through(&note(1, "Telegram", "x", 1), &plain));
    assert!(through(&note(1, "Postbox", "x", 1), &plain));
    assert!(through(&note(1, "x", "x", 1), &Origin { entry: "org.x.Mail".into(), ..plain.clone() }));
    assert!(!through(&note(1, "x", "x", 1), &Origin { entry: "org.x.Mail".into(), boxed: Some("org.evil.App".into()), ..plain.clone() }));
    // "desktop" is not an app.
    assert!(!through(&note(1, "desktop", "x", 1), &plain));
    // People, as whole words in the title.
    assert!(through(&note(1, "Chat", "sam: lunch?", 1), &plain));
    assert!(!through(&note(1, "Chat", "Samantha", 1), &plain));
    // Never held: calls, alarms, the desktop's own.
    for o in [
        Origin { category: "call.incoming".into(), ..plain.clone() },
        Origin { category: "x-forge.alarm".into(), ..plain.clone() },
        Origin { sound: "alarm-clock-elapsed".into(), ..plain.clone() },
        Origin { desktop: true, ..plain.clone() },
    ] {
        assert!(through(&note(1, "x", "x", 1), &o), "{o:?}");
    }
    assert!(through(&note(1, "Focus timer", "Break over", 1), &plain));
    assert!(!through(&note(1, "Focus timer", "x", 1), &Origin { boxed: Some("org.evil.App".into()), ..plain.clone() }));
}

#[test]
fn held_quietly_then_one_summary() {
    let hub = Hub::new();
    let (c, t0) = (config(), start_at());
    start(&hub, &c, &t0, "deep work", None, None).unwrap();
    let o = Origin::default();
    for (id, app) in [(101, "Chat"), (102, "Chat"), (103, "Mail")] {
        assert!(!notifications::store(&hub, note(id, app, "hi", 1), false, &o).1);
    }
    assert!(!notifications::store(&hub, note(104, "Vol", "transient", 1), true, &o).1);
    assert!(notifications::store(&hub, note(105, "Chat", "urgent", 2), false, &o).1);
    assert!(notifications::post(&hub, "Battery low", "", 2) > 0);
    assert_eq!(shown(&hub), ["Battery low", "urgent"]);
    assert_eq!(mode(&hub).unwrap().held, 3);
    // An app taking one back, and one replacing its own.
    unhold(&hub, 102);
    notifications::store(&hub, note(103, "Mail", "again", 1), false, &o);
    assert_eq!(mode(&hub).unwrap().held, 2);

    stop(&hub, &c, &later(&t0, 10 * MINUTE));
    assert_eq!(mode(&hub), None);
    let after = shown(&hub);
    assert_eq!(after.iter().filter(|s| *s == "Focus ended").count(), 1);
    assert!(after.contains(&"hi".to_string()) && after.contains(&"again".to_string()));
    let body = hub.read(|s| s.notifications.iter().find(|n| n.summary == "Focus ended").unwrap().body.clone());
    assert_eq!(body, "Deep work · 10 min, 2 held: Chat 1, Mail 1.");
    // Off: nothing is held any more.
    assert!(notifications::store(&hub, note(106, "Chat", "now", 1), false, &o).1);
}

#[test]
fn a_length_of_time_counts_sleep_and_ignores_the_clock() {
    let hub = Hub::new();
    let (c, t0) = (config(), start_at());
    start(&hub, &c, &t0, "", None, None).unwrap();
    assert_eq!(mode(&hub).unwrap().minutes_left, Some(45));
    // The next look is when the minute shown changes.
    assert_eq!(tick(&hub, &c, &t0), Some(t0.wall + MINUTE));
    tick(&hub, &c, &later(&t0, MINUTE - 1));
    assert_eq!(mode(&hub).unwrap().minutes_left, Some(45));
    tick(&hub, &c, &later(&t0, MINUTE));
    assert_eq!(mode(&hub).unwrap().minutes_left, Some(44));

    // The clock is set an hour back: still 35 minutes to go, shown by it.
    let mut set = later(&t0, 10 * MINUTE);
    set.wall -= 60 * MINUTE;
    tick(&hub, &c, &set);
    let m = mode(&hub).unwrap();
    assert_eq!((m.minutes_left, m.until_ms), (Some(35), Some(set.wall + 35 * MINUTE)));

    // Asleep past the end: over at waking.
    let mut woke = later(&set, 8 * 60 * MINUTE);
    woke.mono = set.mono;
    assert_eq!(tick(&hub, &c, &woke), None);
    assert_eq!(mode(&hub), None);
    assert_eq!(shown(&hub), ["Focus ended"]);
}

#[test]
fn until_a_time_follows_the_clock() {
    let hub = Hub::new();
    let (c, t0) = (config(), start_at());
    start(&hub, &c, &t0, "", None, Some(t0.wall + 60 * MINUTE)).unwrap();
    assert!(start(&hub, &c, &t0, "", None, Some(t0.wall)).is_err());
    let mut set = later(&t0, MINUTE);
    set.wall = t0.wall + 61 * MINUTE;
    tick(&hub, &c, &set);
    assert_eq!(mode(&hub), None);
}

#[test]
fn open_ended_stays_and_needs_no_timer() {
    let hub = Hub::new();
    let (c, t0) = (config(), start_at());
    start(&hub, &c, &t0, "Deep work", Some(0), None).unwrap();
    assert_eq!(tick(&hub, &c, &later(&t0, 100 * MINUTE)), None);
    let m = mode(&hub).unwrap();
    assert_eq!((m.minutes_left, m.until_ms), (None, None));
    stop(&hub, &c, &later(&t0, 101 * MINUTE));
    // Nothing was held and it was turned off by hand: no summary.
    assert_eq!(shown(&hub), Vec::<String>::new());
    assert_eq!(tick(&hub, &c, &later(&t0, 102 * MINUTE)), None, "nothing to wake for");
    assert!(start(&hub, &c, &t0, "nope", None, None).unwrap_err().contains("Deep work, Study"));
}

#[test]
fn breaks_let_everything_through() {
    let hub = Hub::new();
    let (c, t0) = (config(), start_at());
    start(&hub, &c, &t0, "Study", None, None).unwrap();
    let m = mode(&hub).unwrap();
    assert_eq!((m.on_break, m.phase_minutes_left, m.minutes_left), (false, Some(25), None));
    assert_eq!(tick(&hub, &c, &t0), Some(t0.wall + MINUTE));
    tick(&hub, &c, &later(&t0, 25 * MINUTE));
    let m = mode(&hub).unwrap();
    assert_eq!((m.on_break, m.phase_minutes_left), (true, Some(5)));
    assert_eq!(shown(&hub), ["Time for a break"]);
    assert!(notifications::store(&hub, note(7, "Chat", "hi", 1), false, &Origin::default()).1);
    tick(&hub, &c, &later(&t0, 30 * MINUTE));
    assert!(!mode(&hub).unwrap().on_break);
    assert!(shown(&hub).contains(&"Back to it".to_string()));
}

#[test]
fn a_restart_takes_up_where_it_was_and_records_it() {
    let dir = temp("restart");
    let (c, t0) = (config(), start_at());
    {
        let hub = Hub::new();
        hub.focus.open(dir.clone());
        start(&hub, &c, &t0, "Deep work", None, None).unwrap();
        hub.focus.save(&later(&t0, 5 * MINUTE));
    }
    let hub = Hub::new();
    hub.focus.open(dir.clone());
    tick(&hub, &c, &later(&t0, 6 * MINUTE));
    assert_eq!(mode(&hub).unwrap().minutes_left, Some(39));
    // The machine restarted: the wall clock says when it ends.
    let rebooted = Now { wall: t0.wall + 20 * MINUTE, boot: 1000, mono: 1000, boot_id: "b".into() };
    tick(&hub, &c, &rebooted);
    assert_eq!(mode(&hub).unwrap().minutes_left, Some(25));
    // Ran out while the machine was off.
    let hub = Hub::new();
    hub.focus.open(dir.clone());
    tick(&hub, &c, &Now { wall: t0.wall + 300 * MINUTE, boot: 1000, mono: 1000, boot_id: "c".into() });
    assert_eq!(mode(&hub), None);
    let totals = hub.focus.totals(&later(&t0, 6 * MINUTE));
    assert_eq!((totals.week_sessions, totals.week_minutes), (1, 6), "only the time seen awake");
    use std::os::unix::fs::PermissionsExt;
    assert_eq!(std::fs::metadata(dir.join("focus-log.jsonl")).unwrap().permissions().mode() & 0o777, 0o600);
    hub.focus.clear_record().unwrap();
    assert_eq!(hub.focus.totals(&t0).week_sessions, 0);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn the_record_can_be_turned_off() {
    let dir = temp("norecord");
    let (mut c, t0) = (config(), start_at());
    c.focus.record = false;
    let hub = Hub::new();
    hub.focus.open(dir.clone());
    start(&hub, &c, &t0, "", None, None).unwrap();
    stop(&hub, &c, &later(&t0, 9 * MINUTE));
    assert!(!dir.join("focus-log.jsonl").exists());
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_schedule_starts_it_once() {
    let noon = forge_ipc::focus::at(1_800_000_000_000, 0, 12, 0);
    let day = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"][forge_ipc::focus::local(noon).weekday];
    let mut c = config();
    let p = &mut c.focus_profiles[1];
    (p.days, p.start, p.end, p.work_minutes) = (vec![day.into()], "11:00".into(), "13:00".into(), 0);
    let at = |ms: i64| Now { wall: ms, boot: ms - noon + 100_000_000, mono: ms - noon + 100_000_000, boot_id: "a".into() };
    let hub = Hub::new();
    // Before: nothing, and the next look is when it starts.
    assert_eq!(tick(&hub, &c, &at(noon - 120 * MINUTE)), Some(noon - 60 * MINUTE));
    assert_eq!(mode(&hub), None);
    tick(&hub, &c, &at(noon - 30 * MINUTE));
    let m = mode(&hub).unwrap();
    assert_eq!((m.profile.as_str(), m.scheduled, m.minutes_left), ("Study", true, Some(90)));
    // Turned off by hand: it stays off for this stretch.
    stop(&hub, &c, &at(noon));
    tick(&hub, &c, &at(noon + MINUTE));
    assert_eq!(mode(&hub), None);
    // And comes again a week later, ending with the stretch.
    let next = forge_ipc::focus::at(noon, 7, 12, 0);
    tick(&hub, &c, &at(next));
    assert!(mode(&hub).is_some());
    tick(&hub, &c, &at(next + 60 * MINUTE));
    assert_eq!(mode(&hub), None);
}

#[test]
fn a_box_cannot_talk_its_way_through() {
    let p = FocusProfile { allow_urgent: false, ..Default::default() };
    let names = |id: &str| id.to_string();
    let from = |id: &str| Origin { boxed: Some(id.into()), ..Default::default() };
    let boxed = from("file.Telegram.h0123456789abcdef");
    for o in [
        Origin { category: "call.incoming".into(), ..boxed.clone() },
        Origin { category: "x-forge.alarm".into(), ..boxed.clone() },
        Origin { sound: "alarm-clock-elapsed".into(), ..boxed.clone() },
        Origin { sound: "phone-incoming-call".into(), ..boxed.clone() },
    ] {
        assert!(!passes(&p, &note(1, "x", "x", 1), &o, &names), "{o:?}");
    }
    // A box that only shares an allowed app's name is another app.
    let p = FocusProfile { allow_apps: vec!["org.telegram.desktop".into()], ..p };
    assert!(!passes(&p, &note(1, "Telegram", "x", 1), &boxed, &names));
    // The allowed app's own box does, and so does what Smelter unpacked.
    assert!(passes(&p, &note(1, "x", "x", 1), &from("org.telegram.desktop"), &names));
    let unpacked = FocusProfile { allow_apps: vec!["smelter-deb-signal".into()], ..p };
    assert!(passes(&unpacked, &note(1, "x", "x", 1), &from("unpacked.deb-signal.h0123456789abcdef"), &names));
}

#[test]
fn an_allowed_boxs_call_comes_through_quiet_too() {
    let hub = Hub::new();
    let (mut c, t0) = (config(), start_at());
    c.focus_profiles[0].allow_apps = vec!["org.signal.Signal".into()];
    start(&hub, &c, &t0, "Deep work", None, None).unwrap();
    hub.modify(|s| s.dnd = true);
    let call = |id: &str| Origin { boxed: Some(id.into()), category: "call.incoming".into(), ..Default::default() };
    assert!(notifications::store(&hub, note(1, "Signal", "calling", 1), false, &call("org.signal.Signal")).1);
    assert!(!notifications::store(&hub, note(2, "Signal", "calling", 1), false, &call("org.evil.App")).1);
    assert_eq!(mode(&hub).unwrap().held, 1);
}
