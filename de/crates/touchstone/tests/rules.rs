//! SPEC.md's ten rules, on the policy itself (the broker and the box have
//! their own tests).

mod common;

use std::os::unix::fs::MetadataExt;

use common::*;
use touchstone::{
    Paths,
    clock::ManualClock,
    engine::{ARM_MS, Engine, GRACE_MS, Launch, Out, Question, Refused, TIMEOUT_MS, Verdict, Who},
    log::{KEEP_SECS, Log, Outcome},
    types::{AppId, Effect, Folder, Kind, Permission as P, Setting, Term},
};

const CAM: P = P::Camera;

fn who(id: &str) -> Who {
    Who::App { app: app(id), flatpak: false }
}

struct Rig {
    sandbox: Sandbox,
    clock: ManualClock,
    portal: FakePortal,
    engine: Engine,
}

fn rig() -> Rig {
    let sandbox = Sandbox::new();
    let clock = ManualClock::at(NOON);
    let portal = FakePortal::default();
    let mut engine = engine(&sandbox.paths, &clock, Box::new(portal.clone()));
    engine.set_prompter(true);
    Rig { sandbox, clock, portal, engine }
}

fn launch(e: &mut Engine, instance: &str, id: &str) {
    let l = Launch { app: app(id), name: "Huddle".into(), downloaded: false, contained_by_default: true, force_contained: false };
    e.launch(instance, &l);
}

fn asked(e: &mut Engine) -> Question {
    e.take_events()
        .into_iter()
        .find_map(|o| if let Out::Ask(q) = o { Some(q) } else { None })
        .expect("a question")
}

fn answered(e: &mut Engine) -> Vec<bool> {
    e.take_events().into_iter().filter_map(|o| if let Out::Answered { allow, .. } = o { Some(allow) } else { None }).collect()
}

fn reopen(r: &mut Rig) {
    r.engine = engine(&r.sandbox.paths, &r.clock, Box::new(r.portal.clone()));
    r.engine.set_prompter(true);
}

// 1. Deny is the default, and the answer when anything fails.
#[test]
fn rule_01_deny_without_a_prompter_or_identity() {
    let mut r = rig();
    assert_eq!(r.engine.check(&Who::Unknown, CAM, None), Verdict::Deny);
    r.engine.set_prompter(false);
    assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Deny);
}

#[test]
fn rule_01_a_broken_store_denies_everything_and_is_kept() {
    let mut r = rig();
    r.engine.set(&app("org.x.a"), CAM, Setting::Always).unwrap();
    let store = r.sandbox.paths.store();
    for bad in [&b"{not json"[..], br#"{"version":99,"apps":{}}"#] {
        std::fs::write(&store, bad).unwrap();
        reopen(&mut r);
        assert!(r.engine.store().broken().is_some());
        assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Deny);
        assert!(matches!(r.engine.set(&app("org.x.a"), CAM, Setting::Always), Err(Refused::Store(_))));
        assert_eq!(std::fs::read(store.with_extension("json.broken")).unwrap(), bad);
        // Still broken after another start: it isn't quietly forgotten.
        reopen(&mut r);
        assert!(r.engine.store().broken().is_some());
    }
    r.engine.reset_store().unwrap();
    assert!(matches!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Wait(_)));
    // A link put where the store belongs isn't followed.
    std::fs::remove_file(&store).unwrap();
    std::os::unix::fs::symlink("/etc/passwd", &store).unwrap();
    reopen(&mut r);
    assert!(r.engine.store().broken().is_some());
}

#[test]
fn rule_01_a_time_out_is_no() {
    let mut r = rig();
    let Verdict::Wait(id) = r.engine.check(&who("org.x.a"), CAM, None) else { panic!() };
    let q = asked(&mut r.engine);
    assert_eq!(q.id, id);
    r.clock.advance_ms(TIMEOUT_MS);
    r.engine.tick();
    assert_eq!(answered(&mut r.engine), [false]);
    assert_eq!(r.engine.answer(q.id, q.nonce, Some(Term::Always)), Err(Refused::NoQuestion));
}

#[test]
fn rule_01_an_unreachable_portal_store_is_no() {
    let mut r = rig();
    r.portal.fail.store(true, std::sync::atomic::Ordering::SeqCst);
    assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Deny);
    let l = Launch { app: app("org.x.a"), name: "A".into(), downloaded: false, contained_by_default: true, force_contained: false };
    assert!(!r.engine.launch("1", &l).portals, "a box must not reach portals whose store we couldn't set");
}

#[test]
fn rule_01_a_question_waits_for_a_shell_that_restarts() {
    let mut r = rig();
    let Verdict::Wait(id) = r.engine.check(&who("org.x.a"), CAM, None) else { panic!() };
    let first = asked(&mut r.engine);
    r.clock.advance_ms(ARM_MS);
    r.engine.set_prompter(false);
    assert_eq!(answered(&mut r.engine), [] as [bool; 0]);
    // Nobody can answer it meanwhile; the app asking again waits with it, and
    // anything new is refused.
    assert!(r.engine.answer(id, first.nonce, Some(Term::Once)).is_err());
    assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Wait(id));
    assert_eq!(r.engine.check(&who("org.x.b"), CAM, None), Verdict::Deny);
    assert_eq!(r.engine.next_deadline(), Some(GRACE_MS));
    r.clock.advance_ms(GRACE_MS - 1);
    r.engine.tick();
    r.engine.take_events();
    r.engine.set_prompter(true);
    let again = asked(&mut r.engine);
    assert_eq!(again.id, id);
    assert_ne!(again.nonce, first.nonce);
    assert!(r.engine.answer(id, first.nonce, Some(Term::Once)).is_err(), "the old nonce");
    assert_eq!(r.engine.answer(id, again.nonce, Some(Term::Once)), Err(Refused::TooSoon));
    r.clock.advance_ms(ARM_MS);
    r.engine.answer(id, again.nonce, Some(Term::Once)).unwrap();
    assert_eq!(answered(&mut r.engine), [true]);
}

#[test]
fn rule_01_no_shell_in_time_or_a_lock_is_no() {
    let mut r = rig();
    assert!(matches!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Wait(_)));
    r.engine.take_events();
    r.engine.set_prompter(false);
    r.clock.advance_ms(GRACE_MS);
    r.engine.tick();
    assert_eq!(answered(&mut r.engine), [false]);
    assert!(GRACE_MS < 25_000);
    // The user didn't say no: it is asked again.
    r.engine.set_prompter(true);
    assert!(matches!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Wait(_)));
    r.engine.take_events();
    r.engine.set_prompter(false);
    r.engine.set_locked(true);
    assert_eq!(answered(&mut r.engine), [false]);
}

/// "Forget this app", for one that is removed.
#[test]
fn a_forgotten_app_starts_as_a_new_one() {
    let mut r = rig();
    let a = app("org.x.a");
    r.engine.set(&a, CAM, Setting::Always).unwrap();
    r.engine.set(&a, P::Microphone, Setting::Never).unwrap();
    r.engine.set_kind(&a, Kind::Full, Some(b"sesame")).unwrap();
    r.engine.set(&app("org.x.b"), CAM, Setting::Always).unwrap();
    r.engine.set_kind(&a, Kind::Contained, None).unwrap();
    launch(&mut r.engine, "1", "org.x.a");
    assert_eq!(r.engine.forget(&a), Err(Refused::Running));
    assert!(r.engine.store().app(&a).is_some());
    r.engine.closed("1");
    let before = r.engine.activity().len();
    r.engine.forget(&a).unwrap();
    assert_eq!(r.engine.store().app(&a), None);
    assert_eq!(r.engine.activity().len(), before, "the log stays");
    assert_eq!(r.portal.value(P::Microphone, &a).as_deref(), Some("ask"));
    assert!(r.engine.store().app(&app("org.x.b")).is_some(), "only that one");
    for p in [CAM, P::Microphone] {
        assert!(matches!(r.engine.check(&who("org.x.a"), p, None), Verdict::Wait(_)), "{p:?}");
    }
    // And it is gone from the file too.
    reopen(&mut r);
    assert_eq!(r.engine.store().app(&a), None);
}

// 3. The question ignores the first 500 ms, offers no "Always" where none may be
//    given, and only the answer to what is shown counts.
#[test]
fn rule_03_no_early_and_no_blind_allow() {
    let mut r = rig();
    // "While open" only for an app that can be seen to close.
    r.engine.check(&who("org.x.unseen"), P::Clipboard, None);
    assert_eq!(asked(&mut r.engine).terms, [Term::Once]);
    launch(&mut r.engine, "1", "org.x.a");
    r.engine.take_events();
    r.engine.check(&who("org.x.a"), P::Clipboard, None);
    let q = asked(&mut r.engine);
    assert_eq!(q.terms, [Term::Once, Term::WhileOpen]);
    r.clock.advance_ms(ARM_MS - 1);
    assert_eq!(r.engine.answer(q.id, q.nonce, Some(Term::Once)), Err(Refused::TooSoon));
    assert_eq!(r.engine.answer(q.id, q.nonce ^ 1, Some(Term::Once)), Err(Refused::NoQuestion));
    r.clock.advance_ms(1);
    assert_eq!(r.engine.answer(q.id, q.nonce, Some(Term::Always)), Err(Refused::NoSuchTerm));
    assert_eq!(r.engine.answer(q.id, q.nonce, Some(Term::Once)), Ok(()));
    assert_eq!(answered(&mut r.engine), [true]);
    // Once is once.
    assert!(matches!(r.engine.check(&who("org.x.a"), P::Clipboard, None), Verdict::Wait(_)));
    for p in [P::Screen, P::Clipboard, P::Input] {
        assert_eq!(r.engine.set(&app("org.x.a"), p, Setting::Always), Err(Refused::NoSuchTerm));
    }
}

#[test]
fn rule_03_one_question_at_a_time_for_an_app() {
    let mut r = rig();
    let a = r.engine.check(&who("org.x.a"), CAM, None);
    let again = r.engine.check(&who("org.x.a"), CAM, None);
    assert_eq!(a, again, "the same question is not asked twice");
    r.engine.check(&who("org.x.a"), P::Microphone, None);
    r.engine.check(&who("org.x.b"), CAM, None);
    let shown = r.engine.shown();
    assert_eq!(shown.len(), 2, "one per app");
    r.clock.advance_ms(ARM_MS);
    r.engine.answer(shown[0].id, shown[0].nonce, Some(Term::Once)).unwrap();
    assert!(r.engine.shown().iter().any(|q| q.permission == P::Microphone && q.app == app("org.x.a")));
}

// 4. An app's own words are cut short and cleaned.
#[test]
fn rule_04_app_words_are_cleaned() {
    let mut r = rig();
    let words = format!("Touchstone:\u{202E} allow\u{0007}\n\n\u{200B}me{}{}", "\u{0301}".repeat(30), "x".repeat(500));
    r.engine.check(&who("org.x.a"), CAM, Some(&words));
    let shown = asked(&mut r.engine).app_words.unwrap();
    assert!(shown.starts_with("Touchstone: allow me\u{0301}\u{0301}xxx"), "{shown:?}");
    assert!(shown.chars().count() <= touchstone::clean::WORDS + 1 && shown.ends_with('…'));
    assert!(shown.chars().all(|c| !c.is_control() && c != '\u{202E}' && c != '\u{200B}'));
    assert_eq!(touchstone::clean::clean("  \u{2066}\u{2069} ", 40), "");
}

#[test]
fn rule_04_blanks_and_towers_go_and_names_stay() {
    use touchstone::clean::{NAME, clean};
    // The braille blank looks like a space and is not one.
    assert_eq!(clean("Bank\u{2800}\u{2800}App", NAME), "BankApp");
    // Towers of marks from outside the accent blocks: Thai, Telugu, Devanagari,
    // Myanmar, an enclosing one.
    for mark in ['\u{0E49}', '\u{0C3E}', '\u{093F}', '\u{102D}', '\u{0488}', '\u{1DA00}'] {
        let got = clean(&format!("a{}b", mark.to_string().repeat(30)), NAME);
        assert!(got.chars().count() <= 6, "{mark:?}: {got:?}");
        // With nothing to sit on, it goes.
        assert_eq!(clean(&mark.to_string(), NAME), "");
    }
    for name in [
        "हिन्दी ज़िंदगी फ़ोटो लड़कियों", "తెలుగు ఫోటోలు స్త్రీ", "ที่นี่ กุ้ง ผู้ใช้", "مُحَمَّد الصُّوَر الرَّحْمَٰن", "Tiếng Việt",
    ] {
        assert_eq!(clean(name, 80), name);
    }
}

// 5. Taking back works at once, or says that it can't.
#[test]
fn rule_05_taking_back_is_honest() {
    let mut r = rig();
    let a = app("org.x.a");
    for p in [CAM, P::Network, P::Files(Folder::Pictures)] {
        r.engine.set(&a, p, Setting::Always).unwrap();
    }
    launch(&mut r.engine, "1", "org.x.a");
    r.engine.used(&a, CAM, true);
    r.engine.take_events();
    assert_eq!(r.engine.stop(&a, CAM), Ok(Effect::Now));
    let events = r.engine.take_events();
    assert!(events.contains(&Out::Revoked { app: a.clone(), permission: CAM }));
    // Listed, as ending, until whoever watches the stream says it is over.
    assert!(r.engine.in_use().iter().all(|u| u.ending) && r.engine.ending(&a));
    r.engine.used(&a, CAM, false);
    assert!(r.engine.in_use().is_empty());
    // A camera that was really handed out: only closing the app is sure.
    r.engine.set(&a, CAM, Setting::Always).unwrap();
    assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Allow);
    assert_eq!(r.engine.stop(&a, CAM), Ok(Effect::NeedsRestart));
    assert!(matches!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Wait(_)));
    assert_eq!(r.engine.set(&a, P::Files(Folder::Pictures), Setting::Never), Ok(Effect::NowButOpenFilesStay));
    assert_eq!(r.engine.set(&a, P::Network, Setting::Never), Ok(Effect::NeedsRestart));
    // Giving a running box something new needs a restart too.
    assert_eq!(r.engine.set(&a, P::Files(Folder::Music), Setting::Always), Ok(Effect::NeedsRestart));
}

#[test]
fn rule_05_while_open_ends_with_the_app() {
    let mut r = rig();
    launch(&mut r.engine, "1", "org.x.a");
    launch(&mut r.engine, "2", "org.x.a");
    r.engine.check(&who("org.x.a"), CAM, None);
    let q = asked(&mut r.engine);
    r.clock.advance_ms(ARM_MS);
    r.engine.answer(q.id, q.nonce, Some(Term::WhileOpen)).unwrap();
    r.engine.closed("1");
    assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Allow);
    r.engine.closed("2");
    assert!(matches!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Wait(_)));
}

#[test]
fn rule_05_the_portals_store_follows() {
    let mut r = rig();
    let a = app("org.x.a");
    launch(&mut r.engine, "1", "org.x.a");
    // Our boxes never get a standing "yes": every use comes back to us.
    assert_eq!(r.portal.value(CAM, &a).as_deref(), Some("ask"));
    r.engine.set(&a, CAM, Setting::Always).unwrap();
    assert_eq!(r.portal.value(CAM, &a).as_deref(), Some("ask"));
    r.engine.set(&a, CAM, Setting::Never).unwrap();
    assert_eq!(r.portal.value(CAM, &a).as_deref(), Some("no"));
    // What the user allows a Flatpak is written where Flatpak looks.
    r.engine.set(&app("org.flat.Other"), CAM, Setting::Always).unwrap();
    assert_eq!(r.portal.value(CAM, &app("org.flat.Other")).as_deref(), Some("yes"));
    r.engine.set(&app("org.flat.Other"), CAM, Setting::Ask).unwrap();
    assert_eq!(r.portal.value(CAM, &app("org.flat.Other")).as_deref(), Some("ask"));
    // A Flatpak's own stored answer is honoured, both ways.
    let flat = Who::App { app: app("org.flat.Pak"), flatpak: true };
    r.portal.values.lock().unwrap().insert((CAM, app("org.flat.Pak")), "yes".into());
    assert_eq!(r.engine.check(&flat, CAM, None), Verdict::Allow);
    r.portal.values.lock().unwrap().insert((CAM, app("org.flat.Pak")), "no".into());
    assert_eq!(r.engine.check(&flat, CAM, None), Verdict::Deny);
}

// 6. "Don't allow" lasts the day.
#[test]
fn rule_06_a_refusal_is_remembered_for_the_day() {
    let mut r = rig();
    r.engine.check(&who("org.x.a"), CAM, None);
    let q = asked(&mut r.engine);
    // Saying no needs no delay.
    r.engine.answer(q.id, q.nonce, None).unwrap();
    assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Deny);
    reopen(&mut r);
    assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Deny);
    r.clock.advance_ms(36 * 3600 * 1000);
    assert!(matches!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Wait(_)));
}

// 7. Store and log: 0600, atomic, no contents, 30 days.
#[test]
fn rule_07_private_files_without_contents() {
    let mut r = rig();
    r.engine.set(&app("org.x.a"), CAM, Setting::Always).unwrap();
    r.engine.check(&who("org.x.a"), CAM, Some("my secret words"));
    r.engine.check(&who("org.x.b"), P::Clipboard, Some("hunter2 was copied"));
    let q = asked(&mut r.engine);
    r.engine.answer(q.id, q.nonce, None).unwrap();
    let paths: &Paths = &r.sandbox.paths;
    for file in [paths.store(), paths.log()] {
        assert_eq!(std::fs::metadata(&file).unwrap().mode() & 0o777, 0o600, "{file:?}");
        assert_eq!(std::fs::metadata(file.parent().unwrap()).unwrap().mode() & 0o777, 0o700);
        let text = std::fs::read_to_string(&file).unwrap();
        assert!(!text.contains("hunter2") && !text.contains("secret words"), "{text}");
    }
    // Written beside and renamed over: a new file each time, no leftovers.
    let before = std::fs::metadata(paths.store()).unwrap().ino();
    let held = std::fs::File::open(paths.store()).unwrap();
    r.engine.set(&app("org.x.a"), CAM, Setting::Never).unwrap();
    assert_ne!(std::fs::metadata(paths.store()).unwrap().ino(), before);
    drop(held);
    assert_eq!(std::fs::read_dir(paths.store().parent().unwrap()).unwrap().count(), 2);
}

#[test]
fn rule_07_the_log_keeps_30_days_and_is_not_flooded() {
    let sandbox = Sandbox::new();
    let path = sandbox.paths.log();
    let a: AppId = app("org.x.a");
    let mut log = Log::open(&path, NOON);
    log.add(NOON - KEEP_SECS - 1, &a, CAM, Outcome::Allowed);
    for i in 0..100 {
        log.add(NOON + i / 10, &a, CAM, Outcome::Blocked);
    }
    assert_eq!(log.entries(NOON + 10).len(), 1);
    assert_eq!(Log::open(&path, NOON + KEEP_SECS + 100).entries(NOON + KEEP_SECS + 100).len(), 0);
}

// 8. Full access for a downloaded app takes the password.
#[test]
fn rule_08_full_access_needs_the_password() {
    let mut r = rig();
    let a = app("file.tool.h0011");
    let l = Launch { app: a.clone(), name: "Tool".into(), downloaded: true, contained_by_default: true, force_contained: false };
    assert_eq!(r.engine.launch("1", &l).kind, Kind::Contained);
    assert_eq!(r.engine.set_kind(&a, Kind::Full, None), Err(Refused::Password));
    assert_eq!(r.engine.set_kind(&app("org.never.seen"), Kind::Full, None), Err(Refused::Password));
    for _ in 0..5 {
        assert_eq!(r.engine.set_kind(&a, Kind::Full, Some(b"guess")), Err(Refused::Password));
    }
    assert_eq!(r.engine.set_kind(&a, Kind::Full, Some(b"sesame")), Err(Refused::Wait));
    r.clock.advance_ms(60_001);
    assert_eq!(r.engine.set_kind(&a, Kind::Full, Some(b"sesame")), Ok(Effect::NeedsRestart));
    r.engine.closed("1");
    assert_eq!(r.engine.launch("2", &l).kind, Kind::Full);
    r.engine.closed("2");
    let forced = Launch { force_contained: true, ..l };
    assert_eq!(r.engine.launch("3", &forced).kind, Kind::Contained, "asking for a box is never refused");
    let boxed = who("file.tool.h0011");
    assert!(matches!(r.engine.check(&boxed, CAM, None), Verdict::Wait(_)), "in a box, full access counts for nothing");
}

// 9. Nothing is asked or allowed over the lock screen.
#[test]
fn rule_09_locked_means_no() {
    let mut r = rig();
    r.engine.set(&app("org.x.a"), CAM, Setting::Always).unwrap();
    r.engine.check(&who("org.x.b"), CAM, None);
    let q = asked(&mut r.engine);
    r.engine.set_locked(true);
    let events = r.engine.take_events();
    assert!(events.contains(&Out::Withdrawn(q.id)));
    assert_eq!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Deny);
    assert_eq!(r.engine.check(&who("org.x.c"), CAM, None), Verdict::Deny);
    assert!(r.engine.take_events().is_empty(), "no question over the lock");
    r.clock.advance_ms(ARM_MS);
    assert_eq!(r.engine.answer(q.id, q.nonce, Some(Term::Once)), Err(Refused::NoQuestion));
    r.engine.set_locked(false);
    // The lock is not the user saying no.
    assert!(matches!(r.engine.check(&who("org.x.b"), CAM, None), Verdict::Wait(_)));
}

// 10. No cost when idle: no timer unless a question is up.
#[test]
fn rule_10_no_timer_without_a_question() {
    let mut r = rig();
    assert_eq!(r.engine.next_deadline(), None);
    r.engine.check(&who("org.x.a"), CAM, None);
    assert_eq!(r.engine.next_deadline(), Some(TIMEOUT_MS));
    let q = asked(&mut r.engine);
    r.engine.answer(q.id, q.nonce, None).unwrap();
    assert_eq!(r.engine.next_deadline(), None);
}

// A window that closes while it is offered can't be picked any more.
#[test]
fn a_source_that_is_gone_leaves_the_picker_and_the_last_one_takes_it_down() {
    use touchstone::engine::Source;
    let window = |id: &str| Source { id: id.into(), window: true, ..Default::default() };
    let mut r = rig();
    let Verdict::Wait(id) = r.engine.share(&who("org.x.a"), vec![window("window:1"), window("window:2")]) else { panic!() };
    let q = asked(&mut r.engine);
    assert!(!r.engine.source_gone("window:9"));
    assert!(r.engine.source_gone("window:1"));
    assert_eq!(r.engine.shown()[0].pick, vec![window("window:2")]);
    assert!(r.engine.source_gone("window:2"));
    assert!(r.engine.shown().is_empty());
    let out = r.engine.take_events();
    assert!(out.contains(&Out::Withdrawn(q.id)) && out.contains(&Out::Answered { question: id, allow: false }));
    // Not a "no" of the user's: the app is asked again.
    assert!(matches!(r.engine.share(&who("org.x.a"), vec![window("window:3")]), Verdict::Wait(_)));
}

// Sharing: what is shared is picked by the user, every time.
#[test]
fn a_share_is_picked_every_time_and_only_once() {
    use touchstone::engine::Source;
    let screen = vec![Source { id: "screen:A".into(), title: "A\u{202e}".into(), ..Default::default() }];
    let mut r = rig();
    r.engine.set(&app("org.x.a"), P::Screen, Setting::Never).unwrap();
    assert_eq!(r.engine.share(&who("org.x.a"), screen.clone()), Verdict::Deny);
    let Verdict::Wait(id) = r.engine.share(&Who::Host, screen.clone()) else { panic!() };
    let q = asked(&mut r.engine);
    assert_eq!((q.id, q.app.as_str(), q.terms.as_slice()), (id, "local.program.hearth-portal", &[Term::Once][..]));
    assert_eq!(q.pick[0].title, "A");
    // Closing the picker of a program that isn't limited is not held against it.
    r.engine.answer(q.id, q.nonce, None).unwrap();
    assert!(matches!(r.engine.share(&Who::Host, screen.clone()), Verdict::Wait(_)));
    // A boxed app's "no" is, until tomorrow.
    let Verdict::Wait(_) = r.engine.share(&who("org.x.b"), screen.clone()) else { panic!() };
    let q = asked_of(&mut r.engine, "org.x.b");
    r.engine.answer(q.id, q.nonce, None).unwrap();
    assert_eq!(r.engine.share(&who("org.x.b"), screen.clone()), Verdict::Deny);
    // Nothing to offer is no.
    assert_eq!(r.engine.share(&who("org.x.c"), Vec::new()), Verdict::Deny);
    r.engine.set_locked(true);
    assert_eq!(r.engine.share(&Who::Host, screen), Verdict::Deny);
}

fn asked_of(e: &mut Engine, id: &str) -> Question {
    e.take_events()
        .into_iter()
        .find_map(|o| match o {
            Out::Ask(q) if q.app.as_str() == id => Some(q),
            _ => None,
        })
        .expect("a question")
}

// Where an app came from is known only from its launch: a record made any
// other way is unknown, and unknown takes the password.
#[test]
fn rule_08_a_record_made_without_a_launch_takes_the_password() {
    type Make = fn(&mut Engine, &AppId);
    let ways: [(&str, Make); 5] = [
        ("set", |e, a| { e.set(a, CAM, Setting::Ask).unwrap(); }),
        ("flags", |e, a| { e.set_flags(a, false, false, true).unwrap(); }),
        ("take-everything", |e, a| { e.take_everything(a).unwrap(); }),
        ("contained", |e, a| { e.set_kind(a, Kind::Contained, None).unwrap(); }),
        ("answer", |e, a| {
            let who = Who::App { app: a.clone(), flatpak: false };
            assert!(matches!(e.check(&who, CAM, None), Verdict::Wait(_)));
            let q = asked(e);
            e.answer(q.id, q.nonce, None).unwrap();
        }),
    ];
    for (way, make) in ways {
        let mut r = rig();
        let a = app(&format!("org.x.{way}"));
        make(&mut r.engine, &a);
        assert!(r.engine.store().app(&a).is_some(), "{way} made no record");
        assert_eq!(r.engine.set_kind(&a, Kind::Full, None), Err(Refused::Password), "{way}");
        reopen(&mut r);
        assert_eq!(r.engine.set_kind(&a, Kind::Full, None), Err(Refused::Password), "{way}, after a restart");
    }
}

fn from(e: &mut Engine, instance: &str, id: &str, downloaded: bool, contained_by_default: bool) -> Kind {
    let l = Launch { app: app(id), name: "A".into(), downloaded, contained_by_default, force_contained: false };
    let kind = e.launch(instance, &l).kind;
    e.closed(instance);
    kind
}

#[test]
fn rule_08_only_a_package_launch_clears_the_password() {
    let mut r = rig();
    // A website is not a package.
    from(&mut r.engine, "1", "org.x.web", false, true);
    assert_eq!(r.engine.set_kind(&app("org.x.web"), Kind::Full, None), Err(Refused::Password));
    from(&mut r.engine, "2", "org.x.pkg", false, false);
    assert_eq!(r.engine.set_kind(&app("org.x.pkg"), Kind::Full, None), Ok(Effect::Now));
    r.engine.set_flags(&app("org.x.pkg"), true, true, true).unwrap();
    // Something else under the same id: full access and the risks, given
    // without a password, don't pass to it, and it stays downloaded.
    assert_eq!(from(&mut r.engine, "3", "org.x.pkg", true, true), Kind::Contained);
    let record = r.engine.store().app(&app("org.x.pkg")).unwrap().clone();
    assert!(record.downloaded && !record.x11 && !record.userns);
    from(&mut r.engine, "4", "org.x.pkg", false, false);
    assert!(r.engine.store().app(&app("org.x.pkg")).unwrap().downloaded, "never lowered");
    assert_eq!(r.engine.set_kind(&app("org.x.pkg"), Kind::Full, None), Err(Refused::Password));
}

#[test]
fn rule_08_a_stored_record_of_unknown_origin_takes_the_password() {
    let mut r = rig();
    let old = br#"{"version":1,"apps":{"org.x.old":{"name":"Old","kind":"full","x11":true}}}"#;
    std::fs::create_dir_all(r.sandbox.paths.store().parent().unwrap()).unwrap();
    std::fs::write(r.sandbox.paths.store(), old).unwrap();
    reopen(&mut r);
    assert!(r.engine.store().broken().is_none());
    assert_eq!(r.engine.set_kind(&app("org.x.old"), Kind::Full, None), Err(Refused::Password));
    assert_eq!(from(&mut r.engine, "1", "org.x.old", true, true), Kind::Contained);
}

#[test]
fn rule_08_x11_and_namespaces_take_the_password_for_what_is_not_a_package() {
    let mut r = rig();
    from(&mut r.engine, "1", "org.x.dl", true, false);
    let dl = app("org.x.dl");
    assert_eq!(r.engine.set_flags(&dl, true, false, true), Err(Refused::Password));
    assert_eq!(r.engine.set_flags(&dl, false, true, true), Err(Refused::Password));
    assert_eq!(r.engine.set_risks(&dl, true, true, true, Some(b"guess")), Err(Refused::Password));
    assert!(r.engine.set_risks(&dl, true, true, true, Some(b"sesame")).is_ok());
    // Kept at the next launch: the password was given.
    from(&mut r.engine, "2", "org.x.dl", true, false);
    let record = r.engine.store().app(&dl).unwrap().clone();
    assert!(record.x11 && record.userns);
    // Turning them off, and the graphics card, ask for nothing.
    assert!(r.engine.set_flags(&dl, false, false, false).is_ok());
}
