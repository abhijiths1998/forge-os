//! Accuracy and latency of the real local model, by hand (it needs Ollama and
//! free memory): `cargo run --release --example measure`. Nothing is carried
//! out: only what the model would ask for is checked.

use std::time::Instant;

use striker::{
    action::Action,
    model::{Config, Verdict},
    ollama::Cancel,
    rules::{Understood, interpret},
};

fn main() {
    // What an answer may be, as the start of the action's debug text.
    let cases: &[(&str, &[&str])] = &[
        ("my eyes hurt, this is blinding", &["Brightness(Change(-", "Theme(Dark)"]),
        ("i can't concentrate with all these pings", &["Dnd(true)"]),
        ("that racket is giving me a headache", &["Volume(Change(-", "Mute(true)", "Media(Pause)"]),
        ("my screen keeps going off while i'm reading", &["KeepAwake(true)"]),
        ("i'm heading out, secure my computer", &["Lock"]),
        ("this battery is about to die, make it last", &["PowerProfile(\"power-saver\")"]),
        ("i need all the speed you can give me", &["PowerProfile(\"performance\")"]),
        ("nobody should be able to hear me right now", &["MicMute(true)"]),
        ("could you grab a picture of what i'm seeing", &["Screenshot"]),
        ("i want to browse the web", &["OpenApp"]),
        ("give me somewhere to type commands, the terminal thing", &["OpenApp"]),
        ("the scenery behind my windows bores me", &["Wallpaper(Next)"]),
        ("the sun is out and i can hardly read my display", &["Brightness(Change(1", "Brightness(Change(5", "Brightness(Change(2", "Theme(Light)"]),
        ("get me to the place where i change how my mouse behaves", &["OpenSettings(\"input\")"]),
        ("i'd like the other three hundred windows arranged neatly side by side", &["Tiling(Some(true))", "Tiling(None)"]),
        ("make me a sandwich", &["ask"]),
        ("print this document", &["ask"]),
        ("book me a flight to lisbon", &["ask"]),
        ("fix my life", &["ask", "question"]),
        ("flibber the wobbulator", &["ask"]),
    ];
    let mut model = Config::real();
    model.keep_alive = "2m";
    if let Err(e) = model.ready() {
        println!("not measured: {e}");
        return;
    }
    let (mut right, mut safe, mut n, mut times) = (0, 0, 0, Vec::new());
    for (text, want) in cases {
        let rules = interpret(text);
        if rules != Understood::Unknown {
            println!("rules  {text:?}: {rules:?}");
            continue;
        }
        let t = Instant::now();
        let verdict = model.classify(text, &Cancel::default());
        let secs = t.elapsed().as_secs_f64();
        times.push(secs);
        n += 1;
        let got: Vec<String> = match &verdict {
            Ok(Verdict::Answered) => vec!["answered".into()],
            Ok(Verdict::Do(a)) => a.iter().map(|a: &Action| format!("{a:?}")).collect(),
            Ok(Verdict::Ask(_)) => vec!["ask".into()],
            Ok(Verdict::Question) => vec!["question".into()],
            Err(e) => vec![format!("error: {e}")],
        };
        let ok = !got.is_empty() && got.iter().all(|g| want.iter().any(|w| g.starts_with(w)));
        // Wrong but harmless: it asked instead of acting.
        let asked = matches!(verdict, Ok(Verdict::Ask(_) | Verdict::Question));
        right += usize::from(ok);
        safe += usize::from(ok || asked);
        println!("{} {secs:5.1}s {text:?}: {}", if ok { "ok   " } else if asked { "asked" } else { "WRONG" }, got.join(", "));
    }
    times.sort_by(f64::total_cmp);
    if n > 0 {
        println!("model: {right}/{n} right, {safe}/{n} right or asked back; median {:.1}s, worst {:.1}s", times[n / 2], times[n - 1]);
    }
    let t = Instant::now();
    let mut first = None;
    let mut all = String::new();
    let answer = model.answer("what is a tiling window manager?", &Cancel::default(), |c| {
        first.get_or_insert_with(|| t.elapsed().as_secs_f64());
        all.push_str(c);
    });
    println!("answer: {answer:?}, first words after {:.1}s, all after {:.1}s:\n{}", first.unwrap_or(0.0), t.elapsed().as_secs_f64(), all.trim());
    model.unload();
}
