//! SPEC.md's ten rules, on the policy itself (the broker and the box have
//! their own tests).

mod common;

use std::os::unix::fs::MetadataExt;

use common::*;
use touchstone::{
    Paths,
    clock::ManualClock,
    engine::{ARM_MS, Engine, Launch, Out, Question, Refused, TIMEOUT_MS, Verdict, Who},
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
fn rule_01_a_prompter_that_goes_takes_its_questions_with_it() {
    let mut r = rig();
    assert!(matches!(r.engine.check(&who("org.x.a"), CAM, None), Verdict::Wait(_)));
    r.engine.take_events();
    r.engine.set_prompter(false);
    assert_eq!(answered(&mut r.engine), [false]);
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
