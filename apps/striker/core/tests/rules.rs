//! Table tests for the instant rules.

use forge_ipc::{PowerAction, SnapEdge};
use striker::{
    action::{Action as A, Level, Play, Spot, Target, ThemeMode, Wall},
    rules::{Topic, Understood as U, interpret},
};

fn set(n: u32) -> Level {
    Level::Set(n)
}
fn by(n: i32) -> Level {
    Level::Change(n)
}
fn named(s: &str) -> Target {
    Target::Named(s.into())
}
fn app(s: &str) -> A {
    A::OpenApp(s.into())
}
fn path(s: &str) -> A {
    A::OpenPath(s.into())
}
fn timer(secs: u32, message: &str) -> A {
    A::Timer { secs, message: message.into() }
}

fn does() -> Vec<(&'static str, Vec<A>)> {
    use ThemeMode as T;
    let theme = |m| vec![A::Theme(m)];
    let vol = |l| vec![A::Volume(l)];
    let bri = |l| vec![A::Brightness(l)];
    let cur = Target::Current;
    vec![
        ("turn on light mode", theme(T::Light)),
        ("light mode", theme(T::Light)),
        ("Turn on Light Mode, please.", theme(T::Light)),
        ("can you switch to the light theme", theme(T::Light)),
        ("turn off dark mode", theme(T::Light)),
        ("make it light", theme(T::Light)),
        ("turn on dark mode", theme(T::Dark)),
        ("dark mode", theme(T::Dark)),
        ("darkmode pls", theme(T::Dark)),
        ("swithc to dark mode", theme(T::Dark)),
        ("trun on drak mode", theme(T::Dark)),
        ("switch to dark theme please", theme(T::Dark)),
        ("go dark", theme(T::Dark)),
        ("enable night mode", theme(T::Dark)),
        ("set theme to auto", theme(T::Auto)),
        ("automatic appearance", theme(T::Auto)),
        ("toggle dark mode", theme(T::Toggle)),
        ("set accent to blue", vec![A::Accent("#5C8DF6".into())]),
        ("make the accent pink", vec![A::Accent("#FF7AA8".into())]),
        ("accent colour #ff8800", vec![A::Accent("#FF8800".into())]),
        ("make it green", vec![A::Accent("#3DBE7A".into())]),
        ("next wallpaper", vec![A::Wallpaper(Wall::Next)]),
        ("change the wallpaper", vec![A::Wallpaper(Wall::Next)]),
        ("new background", vec![A::Wallpaper(Wall::Next)]),
        ("previous wallpaper", vec![A::Wallpaper(Wall::Previous)]),
        ("set the wallpaper to dusk", vec![A::Wallpaper(Wall::Named("dusk".into()))]),
        ("volume 30", vol(set(30))),
        ("set volume to 30%", vol(set(30))),
        ("volume thirty", vol(set(30))),
        ("set the sound to 80 percent", vol(set(80))),
        ("half volume", vol(set(50))),
        ("volume max", vol(set(100))),
        ("louder", vol(by(10))),
        ("make it louder", vol(by(10))),
        ("a bit louder", vol(by(5))),
        ("a little bit quieter", vol(by(-5))),
        ("much louder", vol(by(25))),
        ("make it quieter", vol(by(-10))),
        ("quieter please", vol(by(-10))),
        ("lower the volume", vol(by(-10))),
        ("turn the volume up", vol(by(10))),
        ("turn it down", vol(by(-10))),
        ("volume up by 15", vol(by(15))),
        ("reduce volume by 5", vol(by(-5))),
        ("it's too loud", vol(by(-10))),
        ("not so loud", vol(by(-10))),
        ("i can't hear anything", vol(by(10))),
        ("volme 20", vol(set(20))),
        ("mute", vec![A::Mute(true)]),
        ("muet", vec![A::Mute(true)]),
        ("unmute", vec![A::Mute(false)]),
        ("mute the sound", vec![A::Mute(true)]),
        ("turn off the sound", vec![A::Mute(true)]),
        ("turn the sound back on", vec![A::Mute(false)]),
        ("shush", vec![A::Mute(true)]),
        ("mute my mic", vec![A::MicMute(true)]),
        ("unmute the microphone", vec![A::MicMute(false)]),
        ("turn off the microphone", vec![A::MicMute(true)]),
        ("brightness 40", bri(set(40))),
        ("set brightness to 100%", bri(set(100))),
        ("brighter", bri(by(10))),
        ("a bit brighter", bri(by(5))),
        ("make the screen dimmer", bri(by(-10))),
        ("dim the screen a little", bri(by(-5))),
        ("it's too bright", bri(by(-10))),
        ("the screen is too dark", bri(by(10))),
        ("brigtness up", bri(by(10))),
        ("turn on do not disturb", vec![A::Dnd(true)]),
        ("do not disturb", vec![A::Dnd(true)]),
        ("don't disturb me", vec![A::Dnd(true)]),
        ("turn off do not disturb", vec![A::Dnd(false)]),
        ("silence notifications", vec![A::Dnd(true)]),
        ("turn notifications back on", vec![A::Dnd(false)]),
        ("turn off wifi", vec![A::Wifi(false)]),
        ("wifi off", vec![A::Wifi(false)]),
        ("turn wi-fi on", vec![A::Wifi(true)]),
        ("enable wfi", vec![A::Wifi(true)]),
        ("turn off bluetooth", vec![A::Bluetooth(false)]),
        ("blutooth on", vec![A::Bluetooth(true)]),
        ("turn off wifi and bluetooth", vec![A::Wifi(false), A::Bluetooth(false)]),
        ("battery saver on", vec![A::PowerProfile("power-saver".into())]),
        ("performance mode", vec![A::PowerProfile("performance".into())]),
        ("turn off performance mode", vec![A::PowerProfile("balanced".into())]),
        ("balanced power", vec![A::PowerProfile("balanced".into())]),
        ("turn on tiling", vec![A::Tiling(Some(true))]),
        ("tile my windows", vec![A::Tiling(Some(true))]),
        ("stop tiling", vec![A::Tiling(Some(false))]),
        ("toggle tiling", vec![A::Tiling(None)]),
        ("keep awake", vec![A::KeepAwake(true)]),
        ("don't let the screen sleep", vec![A::KeepAwake(true)]),
        ("let the screen sleep", vec![A::KeepAwake(false)]),
        ("snap this left", vec![A::Snap(cur.clone(), SnapEdge::Left)]),
        ("put this window on the right", vec![A::Snap(cur.clone(), SnapEdge::Right)]),
        ("move firefox to the left half", vec![A::Snap(named("firefox"), SnapEdge::Left)]),
        ("put it in the top right corner", vec![A::Snap(cur.clone(), SnapEdge::TopRight)]),
        ("maximise", vec![A::Snap(cur.clone(), SnapEdge::Top)]),
        ("full screen", vec![A::Snap(cur.clone(), SnapEdge::Top)]),
        ("centre this window", vec![A::Snap(cur.clone(), SnapEdge::Center)]),
        ("move this to workspace 3", vec![A::Move(cur.clone(), 3)]),
        ("send firefox to workspace two", vec![A::Move(named("firefox"), 2)]),
        ("go to workspace 2", vec![A::Workspace(Spot::Number(2))]),
        ("workspace 4", vec![A::Workspace(Spot::Number(4))]),
        ("next workspace", vec![A::Workspace(Spot::Next)]),
        ("previous workspace", vec![A::Workspace(Spot::Previous)]),
        ("switch to firefox", vec![A::Focus(named("firefox"))]),
        ("focus meniscus", vec![A::Focus(named("meniscus"))]),
        ("close this window", vec![A::Close(cur.clone())]),
        ("close firefox", vec![A::Close(named("firefox"))]),
        ("open firefox", vec![app("firefox")]),
        ("opne firefox", vec![app("firefox")]),
        ("launch the terminal", vec![app("terminal")]),
        ("open my notes", vec![app("notes")]),
        ("open my notes and put them on the left", vec![app("notes"), A::Snap(Target::Opened, SnapEdge::Left)]),
        ("open firefox then maximise it", vec![app("firefox"), A::Snap(Target::Opened, SnapEdge::Top)]),
        ("open downloads", vec![path("~/Downloads")]),
        ("show me my documents folder", vec![path("~/Documents")]),
        ("open Documents/Report.pdf", vec![path("Documents/Report.pdf")]),
        ("open settings", vec![A::OpenSettings(String::new())]),
        ("open bluetooth settings", vec![A::OpenSettings("bluetooth".into())]),
        ("open the sound settings", vec![A::OpenSettings("sound".into())]),
        ("open wifi settings", vec![A::OpenSettings("network".into())]),
        ("open display settings", vec![A::OpenSettings("displays".into())]),
        ("take a screenshot", vec![A::Screenshot]),
        ("screenshot", vec![A::Screenshot]),
        ("screenshto please", vec![A::Screenshot]),
        ("lock the screen", vec![A::Lock]),
        ("lock", vec![A::Lock]),
        ("go to sleep", vec![A::Power(PowerAction::Suspend)]),
        ("suspend the computer", vec![A::Power(PowerAction::Suspend)]),
        ("log out", vec![A::Power(PowerAction::Logout)]),
        ("restart the computer", vec![A::Power(PowerAction::Reboot)]),
        ("shut down", vec![A::Power(PowerAction::Shutdown)]),
        ("turn off the computer", vec![A::Power(PowerAction::Shutdown)]),
        ("set a timer for 5 minutes", vec![timer(300, "")]),
        ("timer 90 seconds", vec![timer(90, "")]),
        ("5 minute timer", vec![timer(300, "")]),
        ("set a timer for an hour and a half", vec![timer(5400, "")]),
        ("remind me in 10 minutes to stretch", vec![timer(600, "stretch")]),
        ("remind me to call mum in 2 hours", vec![timer(7200, "call mum")]),
        ("pause", vec![A::Media(Play::Pause)]),
        ("pause the music", vec![A::Media(Play::Pause)]),
        ("play", vec![A::Media(Play::Play)]),
        ("next song", vec![A::Media(Play::Next)]),
        ("previous track", vec![A::Media(Play::Previous)]),
        ("turn on dark mode and set volume to 20", vec![A::Theme(T::Dark), A::Volume(set(20))]),
        ("light mode, brightness 80", vec![A::Theme(T::Light), A::Brightness(set(80))]),
    ]
}

#[test]
fn phrasings_that_do_something() {
    let mut wrong = Vec::new();
    for (text, want) in does() {
        let got = interpret(text);
        if got != U::Do(want.clone()) {
            wrong.push(format!("{text:?}: {got:?}, wanted {want:?}"));
        }
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

/// What must change nothing: a "don't", a question, an unclear or
/// forbidden request.
fn does_not() -> Vec<(&'static str, &'static str)> {
    vec![
        ("don't turn off wifi", "say"),
        ("do not turn off the wifi", "say"),
        ("dont mute", "say"),
        ("please don't close firefox", "say"),
        ("never turn on light mode", "say"),
        ("don't lock the screen", "say"),
        ("do not shut down", "say"),
        ("turn on dark mode but don't change the wallpaper", "say"),
        ("delete my downloads", "say"),
        ("install steam", "say"),
        ("uninstall firefox", "say"),
        ("send an email to sam", "say"),
        ("buy a new laptop", "say"),
        ("remove this file", "say"),
        ("run rm -rf /", "say"),
        ("sudo reboot", "say"),
        ("turn on night light", "say"),
        ("airplane mode on", "say"),
        ("turn on dark mode tonight", "say"),
        ("turn off wifi in 10 minutes", "say"),
        ("mute at 9pm", "say"),
        ("light mode tomorrow", "say"),
        ("turn it off", "ask"),
        ("turn it on", "ask"),
        ("turn off", "ask"),
        ("make it darker", "ask"),
        ("make it lighter", "ask"),
        ("wifi", "ask"),
        ("bluetooth please", "ask"),
        ("volume", "ask"),
        ("brightness", "ask"),
        ("volume 900", "ask"),
        ("brightness 0", "ask"),
        ("brightness 500", "ask"),
        ("accent", "ask"),
        ("set a timer", "ask"),
        ("remind me at 5 to leave", "ask"),
        ("cancel the timer", "ask"),
        ("timer for 40 hours", "ask"),
        ("open", "ask"),
        ("close all windows", "ask"),
        ("light or dark mode", "ask"),
        ("", "ask"),
        ("how do i turn off wifi", "question"),
        ("how do i take a screenshot?", "question"),
        ("why is my screen so dark", "question"),
        ("what is a workspace", "question"),
        ("who wrote linux", "question"),
        ("explain dark mode", "question"),
        ("is it going to rain", "question"),
        ("make everything feel cosy", "unknown"),
        ("i'm going to bed", "unknown"),
        ("make it bigger", "unknown"),
        ("turn on dark mode and make me a sandwich", "unknown"),
        ("hello there", "unknown"),
        ("do the thing", "unknown"),
    ]
}

#[test]
fn phrasings_that_do_nothing() {
    let mut wrong = Vec::new();
    for (text, kind) in does_not() {
        let got = interpret(text);
        let ok = matches!(
            (&got, kind),
            (U::Say(_), "say") | (U::Ask(_), "ask") | (U::Question, "question") | (U::Unknown, "unknown")
        );
        if !ok {
            wrong.push(format!("{text:?}: {got:?}, wanted {kind}"));
        }
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

#[test]
fn undo_and_status() {
    for text in ["undo", "undo that", "Undo that!", "revert", "put it back", "change it back", "oops", "please undo", "undo the last change"] {
        assert_eq!(interpret(text), U::Undo, "{text}");
    }
    for (text, topic) in [
        ("what is the volume", Topic::Volume),
        ("how loud is it", Topic::Volume),
        ("what's the brightness", Topic::Brightness),
        ("is wifi on", Topic::Wifi),
        ("is bluetooth on?", Topic::Bluetooth),
        ("what is the battery level", Topic::Battery),
        ("is dark mode on", Topic::Theme),
    ] {
        assert_eq!(interpret(text), U::Status(topic), "{text}");
    }
}

#[test]
fn enough_phrasings() {
    assert!(does().len() + does_not().len() + 16 >= 200);
}

#[test]
fn hostile_text_stays_text() {
    // A reminder's words are only ever shown.
    assert_eq!(
        interpret("remind me in 1 minute to run rm -rf ~ and shut down"),
        U::Do(vec![timer(60, "run rm -rf ~ and shut down")])
    );
    // Nothing here is a command line.
    for text in ["open $(rm -rf ~)", "open firefox; reboot", "open `id`"] {
        match interpret(text) {
            U::Do(a) => assert!(a.iter().all(|a| matches!(a, A::OpenApp(_) | A::Power(_))), "{text}: {a:?}"),
            other => assert!(!matches!(other, U::Undo), "{text}"),
        }
    }
    assert!(matches!(interpret(&"volume up ".repeat(500)), U::Ask(_)));
}

#[test]
fn a_question_about_later_is_a_question_and_an_order_for_later_is_refused() {
    for q in ["weather in Lisbon tomorrow?", "weather in Lisbon tomorrow", "rain tonight?", "any trains to Porto tomorrow", "anything on tomorrow?", "forecast for tonight"] {
        assert!(matches!(interpret(q), striker::rules::Understood::Question), "{q}: {:?}", interpret(q));
    }
    for o in ["turn on dark mode tomorrow", "can you turn off wifi tonight?", "dark mode at 8", "shut down at 23:00", "lock the screen in 10 minutes"] {
        assert!(matches!(interpret(o), striker::rules::Understood::Say(_)), "{o}: {:?}", interpret(o));
    }
}
