//! The instant rules: common phrasings, typos and follow-ups, with no model.
//! They either place a whole request or leave all of it alone.

use forge_ipc::{PowerAction, SnapEdge};

use crate::action::{Action, COLOURS, Level, Play, Spot, Target, TIMER_MAX, ThemeMode, VOLUME_MAX, Wall, colour};

#[derive(Debug, PartialEq, Clone)]
pub enum Understood {
    Do(Vec<Action>),
    Undo,
    /// Nothing to do, and why (a "don't", or something Striker never does).
    Say(String),
    /// Unclear: ask back.
    Ask(String),
    /// "what is the volume": answered from the desktop itself.
    Status(Topic),
    /// A general question, for the model.
    Question,
    /// Not placed: the model may.
    Unknown,
}

#[derive(Debug, PartialEq, Clone, Copy)]
pub enum Topic {
    Volume,
    Brightness,
    Wifi,
    Bluetooth,
    Theme,
    Battery,
    Power,
    Dnd,
}

/// Words the rules know, so a slip of the keyboard can be put right.
const VOCABULARY: &[&str] = &[
    "volume", "louder", "quieter", "softer", "brightness", "brighter", "dimmer", "bluetooth", "wireless", "wallpaper",
    "background", "screenshot", "microphone", "workspace", "settings", "performance", "balanced", "tiling", "notifications",
    "disturb", "maximise", "maximize", "minute", "minutes", "second", "seconds", "timer", "remind", "accent", "unmute",
    "enable", "disable", "switch", "launch", "increase", "decrease", "theme", "previous", "downloads", "documents",
    "pictures", "little", "battery", "terminal", "browser", "restart", "suspend", "screen", "window", "speakers",
];

/// Real words one letter from a known one: left as they are.
const REAL: &[&str] = &["scream", "screen", "launch", "lunch", "timed", "timers", "them", "there", "these", "windows", "widow", "lower", "blower", "slower", "setting", "witch", "swatch", "disturbs", "minuet", "sound", "remain"];

/// One edit (change, drop, add or swap of neighbours) apart.
fn one_off(a: &str, b: &str) -> bool {
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    let same = a.iter().zip(&b).take_while(|(x, y)| x == y).count();
    let (x, y) = (&a[same..], &b[same..]);
    match x.len() as isize - y.len() as isize {
        0 if x.len() >= 2 && x[0] == y[1] && x[1] == y[0] => x[2..] == y[2..],
        0 => !x.is_empty() && x[1..] == y[1..],
        1 => x[1..] == *y,
        -1 => *x == y[1..],
        _ => false,
    }
}

fn corrected(word: &str) -> String {
    const ALWAYS: &[(&str, &str)] = &[
        ("wifi's", "wifi"), ("wfi", "wifi"), ("wif", "wifi"), ("wiif", "wifi"), ("blutooth", "bluetooth"), ("bluetoth", "bluetooth"),
        ("vol", "volume"), ("volme", "volume"), ("brigtness", "brightness"), ("lite", "light"), ("ligth", "light"), ("dakr", "dark"),
        ("drak", "dark"), ("mdoe", "mode"), ("moed", "mode"), ("trun", "turn"), ("tunr", "turn"), ("opne", "open"), ("oepn", "open"),
        ("muet", "mute"), ("ofp", "off"), ("pls", "please"), ("plz", "please"), ("u", "you"),
    ];
    if let Some(c) = ALWAYS.iter().find(|c| c.0 == word) {
        return c.1.into();
    }
    if word.len() < 5 || VOCABULARY.contains(&word) || REAL.contains(&word) || !word.chars().all(|c| c.is_ascii_alphabetic()) {
        return word.into();
    }
    let mut near = VOCABULARY.iter().filter(|v| one_off(word, v));
    match (near.next(), near.next()) {
        (Some(v), None) => v.to_string(),
        _ => word.into(),
    }
}

/// Lowercase, contractions written out, punctuation gone, typos put right.
pub fn normalise(text: &str) -> String {
    let mut s = text.to_lowercase().replace(['’', '‘'], "'");
    for (short, long) in [
        ("don't", "do not"), ("dont", "do not"), ("can't", "cannot"), ("cant", "cannot"), ("what's", "what is"), ("whats", "what is"),
        ("it's", "it is"), ("isn't", "is not"), ("i'm", "i am"), ("i'd", "i would"), ("let's", "lets"), ("won't", "will not"),
        ("doesn't", "does not"), ("shouldn't", "should not"), ("wi-fi", "wifi"), ("wi fi", "wifi"), ("blue tooth", "bluetooth"),
    ] {
        s = replace_words(&s, short, long);
    }
    let words: Vec<String> = s
        .split(|c: char| c.is_whitespace() || matches!(c, '!' | '?' | '"' | '(' | ')'))
        .flat_map(|w| {
            let trimmed = w.trim_end_matches([',', ';', '.', ':']);
            // A comma is kept as a word: it parts two requests.
            let comma = (w.ends_with([',', ';']) && !trimmed.is_empty()).then(|| ",".to_string());
            let word = if trimmed.contains(['/', '.', '~']) { trimmed.to_string() } else { corrected(trimmed) };
            std::iter::once(word).chain(comma)
        })
        .filter(|w| !w.is_empty())
        .collect();
    words.join(" ")
}

/// Replaces whole words only.
fn replace_words(s: &str, from: &str, to: &str) -> String {
    let edge = |c: Option<char>| c.is_none_or(|c| !c.is_alphanumeric());
    let mut out = String::new();
    let mut rest = s;
    while let Some(at) = rest.find(from) {
        let before = rest[..at].chars().next_back().or_else(|| out.chars().next_back());
        let after = rest[at + from.len()..].chars().next();
        out.push_str(&rest[..at]);
        out.push_str(if edge(before) && edge(after) { to } else { from });
        rest = &rest[at + from.len()..];
    }
    out.push_str(rest);
    out
}

/// Whole words `phrase` somewhere in `s`.
fn has(s: &str, phrase: &str) -> bool {
    format!(" {s} ").contains(&format!(" {phrase} "))
}

fn any(s: &str, phrases: &[&str]) -> bool {
    phrases.iter().any(|p| has(s, p))
}

fn strip_fillers(s: &str) -> String {
    const LEAD: &[&str] = &[
        "hey striker", "ok striker", "striker", "please", "can you", "could you", "would you", "will you", "i want you to",
        "i need you to", "i would like you to", "i would like to", "i would like", "i want to", "i want", "i need to", "lets",
        "just", "go ahead and", "also", "and", "hey", "ok", "okay", ",",
    ];
    const TAIL: &[&str] = &["please", "for me", "now", "right now", "thanks", "thank you", "will you", "would you", ",", "again"];
    let mut s = s.trim().to_string();
    loop {
        let before = s.len();
        for l in LEAD {
            if let Some(rest) = s.strip_prefix(l).filter(|r| r.starts_with(' ')) {
                s = rest.trim_start().to_string();
            }
        }
        for t in TAIL {
            if let Some(rest) = s.strip_suffix(t).filter(|r| r.ends_with(' ')) {
                s = rest.trim_end().to_string();
            }
        }
        if s.len() == before {
            return s;
        }
    }
}

/// Phrases whose "not" asks for something.
fn idioms(s: &str) -> String {
    let mut s = s.to_string();
    for (from, to) in [
        ("turn off do not disturb", "dnd off"),
        ("turn do not disturb off", "dnd off"),
        ("disable do not disturb", "dnd off"),
        ("turn off the do not disturb", "dnd off"),
        ("stop do not disturb", "dnd off"),
        ("do not disturb me", "dnd on"),
        ("do not disturb mode", "dnd"),
        ("do not disturb", "dnd"),
        ("stop disturbing me", "dnd on"),
        ("do not let the screen sleep", "keep awake on"),
        ("do not let the screen turn off", "keep awake on"),
        ("do not let the screen lock", "keep awake on"),
        ("do not let it sleep", "keep awake on"),
        ("do not let the computer sleep", "keep awake on"),
        ("do not fall asleep", "keep awake on"),
        ("it is not loud enough", "louder"),
        ("not loud enough", "louder"),
        ("it is not so loud", "quieter"),
        ("not so loud", "quieter"),
        ("not that loud", "quieter"),
        ("it is not bright enough", "brighter"),
        ("not bright enough", "brighter"),
        ("not so bright", "dimmer"),
        ("i cannot hear anything", "louder"),
        ("i cannot hear it", "louder"),
        ("i cannot hear", "louder"),
        ("i can barely hear it", "louder"),
        ("i can barely hear", "louder"),
    ] {
        s = replace_words(&s, from, to);
    }
    s
}

fn number_word(w: &str) -> Option<u32> {
    const WORDS: [&str; 21] = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"];
    if let Some(n) = WORDS.iter().position(|x| *x == w) {
        return Some(n as u32);
    }
    let n = match w {
        "thirty" => 30,
        "forty" => 40,
        "fifty" => 50,
        "sixty" => 60,
        "seventy" => 70,
        "eighty" => 80,
        "ninety" => 90,
        "hundred" => 100,
        w => return w.strip_suffix('%').unwrap_or(w).parse().ok(),
    };
    Some(n)
}

/// The first number, or a word for one.
pub fn number(s: &str) -> Option<u32> {
    s.split(' ').find_map(number_word).or_else(|| {
        if any(s, &["half", "halfway"]) {
            Some(50)
        } else if any(s, &["max", "maximum", "full", "all the way up"]) {
            Some(100)
        } else if any(s, &["min", "minimum", "all the way down"]) {
            Some(0)
        } else {
            None
        }
    })
}

/// "5 minutes", "an hour and a half", "90s": the seconds, if a time is named.
pub fn duration(s: &str) -> Option<u64> {
    let s = replace_words(s, "half an hour", "30 minutes");
    let s = replace_words(&s, "an hour and a half", "90 minutes");
    let s = replace_words(&s, "a half hour", "30 minutes");
    let words: Vec<&str> = s.split([' ', '-']).collect();
    let unit = |u: &str| match u {
        "second" | "seconds" | "sec" | "secs" | "s" => Some(1),
        "minute" | "minutes" | "min" | "mins" | "m" => Some(60),
        "hour" | "hours" | "hr" | "hrs" | "h" => Some(3600),
        _ => None,
    };
    let mut total: u64 = 0;
    for (i, w) in words.iter().enumerate() {
        // "90s", "5m"
        let split = w.find(|c: char| c.is_ascii_alphabetic()).filter(|&at| at > 0);
        if let Some(at) = split
            && let (Ok(n), Some(u)) = (w[..at].parse::<u64>(), unit(&w[at..]))
        {
            total = total.saturating_add(n.saturating_mul(u));
        } else if let Some(u) = words.get(i + 1).and_then(|u| unit(u)) {
            let n = if matches!(*w, "a" | "an") { Some(1) } else { number_word(w).map(u64::from).or_else(|| w.parse().ok()) };
            total = total.saturating_add(n.unwrap_or(0).saturating_mul(u));
        }
    }
    (total > 0).then_some(total)
}

fn timer(s: &str) -> Option<Understood> {
    let reminder = has(s, "remind me") || has(s, "reminder");
    if !reminder && !has(s, "timer") && !has(s, "alarm") && !has(s, "wake me") {
        return None;
    }
    if any(s, &["cancel", "stop", "delete", "remove"]) {
        return Some(Understood::Ask("Use Undo on the timer's card to cancel it.".into()));
    }
    let Some(secs) = duration(s) else {
        return Some(Understood::Ask("In how long? For example \"in 10 minutes\". I can't set clock times yet.".into()));
    };
    if secs > u64::from(TIMER_MAX) {
        return Some(Understood::Ask("Timers go up to 24 hours.".into()));
    }
    // "to X" is the reminder's text; the time may be on either side of it.
    let message = s.split_once(" to ").map(|(_, m)| m).unwrap_or("");
    let mut words: Vec<&str> = message.split(' ').collect();
    if let Some(at) = words.iter().rposition(|w| *w == "in")
        && duration(&words[at..].join(" ")).is_some()
    {
        words.truncate(at);
    }
    let message = if reminder { words.join(" ") } else { String::new() };
    Some(Understood::Do(vec![Action::Timer { secs: secs as u32, message }]))
}

fn switched(s: &str) -> Option<bool> {
    const ON: &[&str] = &["turn on", "switch on", "enable", "activate", "put on", "start"];
    const OFF: &[&str] = &["turn off", "switch off", "disable", "deactivate", "shut off", "stop", "kill"];
    // "turn wifi off", "wifi on"
    let last = s.rsplit(' ').next();
    if any(s, OFF) || last == Some("off") {
        Some(false)
    } else if any(s, ON) || last == Some("on") {
        Some(true)
    } else {
        None
    }
}

/// What is left once verbs and articles are taken away.
fn object(s: &str, drop: &[&str]) -> String {
    s.split(' ').filter(|w| !drop.contains(w)).collect::<Vec<_>>().join(" ")
}

fn target(words: &str) -> Target {
    let w = object(words, &["the", "a", "an", "my", "window", "app", "current", "active"]);
    match w.as_str() {
        "" | "it" | "this" | "that" => Target::Current,
        "them" => Target::Opened,
        _ => Target::Named(w),
    }
}

fn step(s: &str) -> i32 {
    if any(s, &["a bit", "a little", "slightly", "a touch", "a notch", "a tad", "little bit"]) {
        5
    } else if any(s, &["much", "a lot", "way", "lots"]) {
        25
    } else {
        10
    }
}

/// A volume or brightness value from the words, once the topic is known.
fn amount(s: &str, up: &[&str], down: &[&str]) -> Option<Level> {
    let direction = if any(s, up) { Some(1) } else if any(s, down) { Some(-1) } else { None };
    let by = has(s, "by");
    match (number(s), direction) {
        (Some(n), Some(d)) if by => Some(Level::Change(d * n.min(100) as i32)),
        (Some(n), _) => Some(Level::Set(n)),
        (None, Some(d)) => Some(Level::Change(d * step(s))),
        (None, None) => None,
    }
}

fn volume(s: &str) -> Option<Understood> {
    let mic = any(s, &["mic", "microphone"]);
    if mic {
        let on = if has(s, "unmute") {
            false
        } else if has(s, "mute") {
            switched(s) != Some(false)
        } else {
            !switched(s)?
        };
        return Some(Understood::Do(vec![Action::MicMute(on)]));
    }
    let topic = any(s, &["volume", "sound", "audio", "speakers", "speaker"]);
    let words = any(s, &["louder", "quieter", "softer", "mute", "unmute", "too loud", "too quiet", "silence", "shush", "quiet down", "be quiet"]);
    if !topic && !words && !matches!(s, "turn it up" | "turn it down") {
        return None;
    }
    if has(s, "settings") {
        return None;
    }
    if has(s, "unmute") {
        return Some(Understood::Do(vec![Action::Mute(false)]));
    }
    if any(s, &["mute", "silence", "shush", "be quiet"]) {
        return Some(Understood::Do(vec![Action::Mute(switched(s) != Some(false))]));
    }
    let level = amount(
        s,
        &["louder", "up", "raise", "increase", "higher", "boost", "too quiet", "more", "crank"],
        &["quieter", "softer", "down", "lower", "decrease", "reduce", "too loud", "less", "quiet down"],
    );
    Some(match level {
        Some(Level::Set(n)) if n > VOLUME_MAX => Understood::Ask(format!("Volume goes from 0 to {VOLUME_MAX}. How loud?")),
        Some(l) => Understood::Do(vec![Action::Volume(l)]),
        None => match switched(s) {
            Some(on) => Understood::Do(vec![Action::Mute(!on)]),
            None => Understood::Ask("Louder, quieter, or a number for the volume?".into()),
        },
    })
}

fn brightness(s: &str) -> Option<Understood> {
    let topic = any(s, &["brightness", "brighter", "dimmer", "dim", "brighten", "too bright", "too dim", "too dark"])
        || (has(s, "screen") && any(s, &["darker", "lighter"]));
    if !topic || has(s, "settings") {
        return None;
    }
    let level = amount(
        s,
        &["brighter", "brighten", "up", "raise", "increase", "higher", "boost", "too dim", "too dark", "lighter", "more"],
        &["dimmer", "dim", "down", "lower", "decrease", "reduce", "too bright", "darker", "darken", "less"],
    );
    Some(match level {
        Some(Level::Set(n)) if !(1..=100).contains(&n) => Understood::Ask("Brightness goes from 1 to 100. How bright?".into()),
        Some(l) => Understood::Do(vec![Action::Brightness(l)]),
        None => Understood::Ask("Brighter, dimmer, or a number for the brightness?".into()),
    })
}

fn theme(s: &str) -> Option<Understood> {
    let mode = |m| Some(Understood::Do(vec![Action::Theme(m)]));
    let dark = any(s, &["dark mode", "dark theme", "darkmode", "night mode"]);
    let light = any(s, &["light mode", "light theme", "lightmode", "day mode"]);
    if (dark || light) && has(s, "light") && has(s, "dark") {
        return Some(if any(s, &["toggle", "between"]) {
            Understood::Do(vec![Action::Theme(ThemeMode::Toggle)])
        } else {
            Understood::Ask("Light or dark?".into())
        });
    }
    let themed = any(s, &["theme", "appearance"]) || dark || light || has(s, "mode");
    if has(s, "settings") {
        return None;
    }
    if themed && any(s, &["auto", "automatic", "automatically"]) || has(s, "follow the wallpaper") && !has(s, "accent") {
        return mode(ThemeMode::Auto);
    }
    if (dark || light || has(s, "theme")) && has(s, "toggle") {
        return mode(ThemeMode::Toggle);
    }
    if dark {
        return mode(if switched(s) == Some(false) || any(s, &["leave", "exit", "no more"]) { ThemeMode::Light } else { ThemeMode::Dark });
    }
    if light {
        return mode(if switched(s) == Some(false) || any(s, &["leave", "exit"]) { ThemeMode::Dark } else { ThemeMode::Light });
    }
    match object(s, &["the", "everything", "it", "things", "please", "desktop", "my", "mode", "theme", "appearance", "to"]).as_str() {
        "go dark" | "make dark" | "switch dark" | "dark" | "set dark" | "change dark" => mode(ThemeMode::Dark),
        "go light" | "make light" | "switch light" | "light" | "set light" | "change light" => mode(ThemeMode::Light),
        "make darker" | "go darker" | "darker" => Some(Understood::Ask("Dark mode, or a dimmer screen?".into())),
        "make lighter" | "go lighter" | "lighter" => Some(Understood::Ask("Light mode, or a brighter screen?".into())),
        _ => None,
    }
}

fn accent(s: &str) -> Option<Understood> {
    let found = s.split(' ').find_map(colour);
    let named = any(s, &["accent", "accent colour", "accent color", "highlight colour", "highlight color"]);
    let rest = object(s, &["the", "it", "everything", "things", "my", "to", "a"]);
    let make = found.is_some() && COLOURS.iter().map(|c| c.0).chain(["gray"]).any(|c| rest == format!("make {c}"));
    if !named && !make {
        return None;
    }
    Some(match found {
        Some(c) => Understood::Do(vec![Action::Accent(c)]),
        None => Understood::Ask("Which colour? A name like blue or pink, or a code like #ff8800.".into()),
    })
}

fn wallpaper(s: &str) -> Option<Understood> {
    if !any(s, &["wallpaper", "background", "wallpapers", "desktop picture"]) || has(s, "settings") {
        return None;
    }
    let rest = object(s, &["the", "a", "my", "wallpaper", "wallpapers", "background", "desktop", "picture", "to", "set", "change", "switch", "use", "put", "show", "me", "as", "make", "i", "want"]);
    let wall = |w| Some(Understood::Do(vec![Action::Wallpaper(w)]));
    match rest.as_str() {
        "" | "next" | "new" | "another" | "different" | "other" | "random" | "shuffle" => wall(Wall::Next),
        "previous" | "last" | "back" | "old" => wall(Wall::Previous),
        "open" | "choose" | "pick" | "delete" | "remove" => None,
        _ => wall(Wall::Named(rest)),
    }
}

fn simple_switches(s: &str) -> Option<Understood> {
    let ask = |what: &str| Understood::Ask(format!("Turn {what} on or off?"));
    let one = |a| Understood::Do(vec![a]);
    if has(s, "settings") {
        return None;
    }
    if any(s, &["night light", "nightlight", "blue light"]) {
        return Some(Understood::Say("This desktop has no night light yet. I can switch dark mode or dim the screen.".into()));
    }
    if any(s, &["airplane mode", "flight mode", "aeroplane mode"]) {
        return Some(Understood::Say("There is no flight mode here. I can turn Wi-Fi and Bluetooth off.".into()));
    }
    if any(s, &["wifi", "wireless"]) {
        return Some(switched(s).map_or_else(|| ask("Wi-Fi"), |on| one(Action::Wifi(on))));
    }
    if has(s, "bluetooth") {
        return Some(switched(s).map_or_else(|| ask("Bluetooth"), |on| one(Action::Bluetooth(on))));
    }
    if has(s, "dnd") {
        return Some(one(Action::Dnd(switched(s) != Some(false))));
    }
    if any(s, &["notifications", "notification"]) {
        if any(s, &["silence", "mute", "pause", "hide", "block"]) {
            return Some(one(Action::Dnd(switched(s) != Some(false))));
        }
        if has(s, "unmute") {
            return Some(one(Action::Dnd(false)));
        }
        return Some(switched(s).map_or_else(|| ask("notifications"), |on| one(Action::Dnd(!on))));
    }
    if any(s, &["keep awake", "stay awake", "keep the screen on", "keep screen on", "caffeine", "keep it awake"]) {
        return Some(one(Action::KeepAwake(switched(s) != Some(false))));
    }
    if any(s, &["allow sleep", "let it sleep", "let the screen sleep", "let the computer sleep"]) {
        return Some(one(Action::KeepAwake(false)));
    }
    let profile = |p: &str| {
        let off = switched(s) == Some(false);
        Some(one(Action::PowerProfile(if off { "balanced".into() } else { p.into() })))
    };
    if any(s, &["power saver", "power-saver", "battery saver", "save battery", "save power", "power saving", "battery saving"]) {
        return profile("power-saver");
    }
    if any(s, &["performance mode", "high performance", "performance profile", "power profile performance", "full performance"]) {
        return profile("performance");
    }
    if any(s, &["balanced mode", "balanced power", "balanced profile", "power profile balanced", "power mode balanced"]) {
        return profile("balanced");
    }
    if any(s, &["tiling", "tile windows", "tile my windows", "tile the windows", "tile everything", "tiled"]) {
        let on = if has(s, "toggle") { None } else { Some(switched(s) != Some(false)) };
        return Some(one(Action::Tiling(on)));
    }
    None
}

fn session(s: &str) -> Option<Understood> {
    let one = |a| Some(Understood::Do(vec![a]));
    // "turn off" alone could be anything; with the computer named it isn't.
    let machine = any(s, &["computer", "pc", "laptop", "system", "machine"]);
    let s = object(s, &["the", "my", "this", "computer", "pc", "laptop", "system", "machine"]);
    match s.as_str() {
        "lock" | "lock screen" | "lock it" | "lock up" => one(Action::Lock),
        "sleep" | "go to sleep" | "suspend" | "put to sleep" | "put it to sleep" => one(Action::Power(PowerAction::Suspend)),
        "hibernate" => one(Action::Power(PowerAction::Hibernate)),
        "log out" | "logout" | "sign out" | "log me out" | "end session" => one(Action::Power(PowerAction::Logout)),
        "restart" | "reboot" => one(Action::Power(PowerAction::Reboot)),
        "shut down" | "shutdown" | "power off" => one(Action::Power(PowerAction::Shutdown)),
        "turn off" | "switch off" if machine => one(Action::Power(PowerAction::Shutdown)),
        _ => None,
    }
}

fn screenshot(s: &str) -> Option<Understood> {
    (any(s, &["screenshot", "screen shot", "screen capture", "capture the screen", "capture my screen", "picture of the screen", "picture of my screen", "snapshot of the screen", "screengrab", "print screen"]) && !has(s, "settings") && !any(s, &["open", "delete", "show"]))
        .then(|| Understood::Do(vec![Action::Screenshot]))
}

fn media(s: &str) -> Option<Understood> {
    let play = |p| Some(Understood::Do(vec![Action::Media(p)]));
    let s = object(s, &["the", "my", "this", "music", "video", "song", "track", "media", "a"]);
    match s.as_str() {
        "play" | "resume" | "unpause" | "continue playing" | "start playing" => play(Play::Play),
        "pause" | "stop playing" => play(Play::Pause),
        "stop" => None,
        "next" | "skip" => play(Play::Next),
        "previous" | "go back one" => play(Play::Previous),
        _ => None,
    }
}

fn spot(s: &str) -> Option<Spot> {
    if any(s, &["next", "right"]) {
        Some(Spot::Next)
    } else if any(s, &["previous", "last", "left", "back"]) {
        Some(Spot::Previous)
    } else {
        number(s).or_else(|| ["first", "second", "third", "fourth"].iter().position(|w| has(s, w)).map(|i| i as u32 + 1)).filter(|n| *n >= 1).map(Spot::Number)
    }
}

fn windows(s: &str) -> Option<Understood> {
    let one = |a| Some(Understood::Do(vec![a]));
    let first = s.split(' ').next().unwrap_or("");
    if any(s, &["workspace", "workspaces"]) {
        if has(s, "settings") {
            return None;
        }
        if matches!(first, "move" | "send" | "put" | "throw" | "take") {
            let (before, after) = s.split_once(" to ").or_else(|| s.split_once(" on ")).unwrap_or((s, ""));
            let Some(Spot::Number(n)) = spot(after) else {
                return Some(Understood::Ask("To which workspace number?".into()));
            };
            return one(Action::Move(target(&object(before, &["move", "send", "put", "throw", "take"])), n));
        }
        return match spot(s) {
            Some(w) => one(Action::Workspace(w)),
            None => Some(Understood::Ask("Which workspace?".into())),
        };
    }
    // Where on the screen.
    let places: [(&[&str], SnapEdge); 9] = [
        (&["top left", "top-left", "upper left"], SnapEdge::TopLeft),
        (&["top right", "top-right", "upper right"], SnapEdge::TopRight),
        (&["bottom left", "bottom-left", "lower left"], SnapEdge::BottomLeft),
        (&["bottom right", "bottom-right", "lower right"], SnapEdge::BottomRight),
        (&["left"], SnapEdge::Left),
        (&["right"], SnapEdge::Right),
        (&["full screen", "fullscreen", "maximise", "maximize", "maximised", "maximized", "bigger screen"], SnapEdge::Top),
        (&["centre", "center", "middle"], SnapEdge::Center),
        (&["restore", "unsnap", "unmaximise", "unmaximize"], SnapEdge::Restore),
    ];
    if matches!(first, "put" | "move" | "snap" | "place" | "send" | "maximise" | "maximize" | "make" | "centre" | "center" | "restore" | "unsnap" | "unmaximise" | "unmaximize" | "dock") || s.starts_with("full") {
        if let Some((names, edge)) = places.iter().find(|p| any(s, p.0)) {
            let mut rest = s.to_string();
            for n in names.iter() {
                rest = replace_words(&rest, n, " ");
            }
            let rest = object(&rest, &["put", "move", "snap", "place", "send", "make", "dock", "on", "to", "in", "into", "at", "of", "half", "side", "corner", "screen", "hand", "full", "go", ""]);
            return one(Action::Snap(target(&rest), *edge));
        }
    }
    if matches!(first, "close" | "quit" | "exit") {
        let rest = object(s, &["close", "quit", "exit"]);
        if rest.contains("all") || rest.contains("everything") {
            return Some(Understood::Ask("I close one window at a time. Which one?".into()));
        }
        return one(Action::Close(target(&rest)));
    }
    if first == "focus" || s.starts_with("switch to ") || s.starts_with("bring up ") || s.starts_with("go to ") || s.starts_with("jump to ") {
        let rest = object(s, &["focus", "switch", "to", "bring", "up", "go", "jump", "on"]);
        if rest.is_empty() {
            return Some(Understood::Ask("Which window?".into()));
        }
        return one(Action::Focus(target(&rest)));
    }
    None
}

fn settings_page(words: &str) -> Option<&'static str> {
    const PAGES: &[(&str, &str)] = &[
        ("wifi", "network"), ("network", "network"), ("internet", "network"), ("bluetooth", "bluetooth"), ("display", "displays"),
        ("displays", "displays"), ("screen", "displays"), ("monitor", "displays"), ("appearance", "appearance"), ("theme", "appearance"),
        ("wallpaper", "appearance"), ("keyboard", "input"), ("mouse", "input"), ("touchpad", "input"), ("shortcuts", "shortcuts"),
        ("shortcut", "shortcuts"), ("panel", "panel"), ("search", "search"), ("default apps", "apps"), ("apps", "apps"),
        ("sound", "sound"), ("audio", "sound"), ("volume", "sound"), ("power", "power"), ("battery", "power"), ("about", "about"),
        ("window", "windows"), ("windows", "windows"), ("workspace", "windows"), ("notification", "about"),
    ];
    if words.is_empty() {
        return Some("");
    }
    PAGES.iter().find(|p| p.0 == words).map(|p| p.1)
}

fn folder(words: &str) -> Option<&'static str> {
    Some(match words {
        "downloads" | "download" => "~/Downloads",
        "documents" => "~/Documents",
        "pictures" | "photos" => "~/Pictures",
        "music" => "~/Music",
        "videos" => "~/Videos",
        "desktop" => "~/Desktop",
        "home" => "~",
        "screenshots" => "~/Pictures/Screenshots",
        _ => return None,
    })
}

/// `original`: the words as typed, since file names keep their case.
fn open(s: &str, original: &str) -> Option<Understood> {
    let first = s.split(' ').next().unwrap_or("");
    if !matches!(first, "open" | "launch" | "start" | "run" | "show" | "fire") {
        return None;
    }
    let one = |a| Some(Understood::Do(vec![a]));
    let rest = object(s, &["open", "launch", "start", "run", "show", "fire", "up", "me", "the", "a", "an", "my", "new", "app", "application", "page", "file", "called", "named"]);
    if rest.is_empty() {
        return Some(Understood::Ask("Open what?".into()));
    }
    if has(&rest, "settings") || has(&rest, "setting") {
        let page = object(&rest, &["settings", "setting", "for", "of", "to"]);
        return match settings_page(&page) {
            Some(p) => one(Action::OpenSettings(p.into())),
            None => Some(Understood::Ask(format!("I don't know a settings page called \"{page}\"."))),
        };
    }
    let bare = object(&rest, &["folder", "directory"]);
    if let Some(f) = folder(&bare) {
        return one(Action::OpenPath(f.into()));
    }
    // A path or a file name, taken as typed.
    let path = original.split_whitespace().map(|w| w.trim_matches(['"', '\'', ',', '?', '!'])).find(|w| {
        w.contains('/') || w.rsplit_once('.').is_some_and(|(a, e)| !a.is_empty() && (1..=5).contains(&e.len()) && e.chars().all(char::is_alphanumeric) && !e.chars().all(char::is_numeric))
    });
    if let Some(p) = path {
        // A name with spaces: from the word after the verb.
        let from = object(original, &["open", "Open", "the", "my", "file", "please", "Please", "launch", "show", "me"]);
        return one(Action::OpenPath(if from.ends_with(p) && !p.contains('/') { from } else { p.into() }));
    }
    if has(&rest, "folder") || has(&rest, "directory") {
        return one(Action::OpenPath(format!("~/{bare}")));
    }
    one(Action::OpenApp(rest))
}

/// One request, without "and".
fn clause(s: &str, original: &str) -> Option<Understood> {
    let s = strip_fillers(s);
    if s.is_empty() {
        return None;
    }
    if matches!(s.as_str(), "turn it off" | "turn it on" | "turn that off" | "turn that on" | "switch it off" | "switch it on" | "turn off" | "turn on" | "enable it" | "disable it") {
        return Some(Understood::Ask("Turn what on or off?".into()));
    }
    let first = s.split(' ').next().unwrap_or("");
    let opening = matches!(first, "open" | "launch" | "show" | "run" | "fire");
    let windowing = matches!(first, "put" | "move" | "snap" | "place" | "send" | "close" | "quit" | "exit" | "focus" | "maximise" | "maximize");
    // "open the sound settings" is about opening, "move volume.pdf" about a window.
    if opening {
        return screenshot(&s).filter(|_| false).or_else(|| open(&s, original));
    }
    if windowing {
        return windows(&s);
    }
    session(&s)
        .or_else(|| screenshot(&s))
        .or_else(|| theme(&s))
        .or_else(|| accent(&s))
        .or_else(|| wallpaper(&s))
        .or_else(|| simple_switches(&s))
        .or_else(|| media(&s))
        .or_else(|| volume(&s))
        .or_else(|| brightness(&s))
        .or_else(|| windows(&s))
        .or_else(|| open(&s, original))
}

fn status(s: &str) -> Option<Topic> {
    let asks = ["what is", "how loud", "how bright", "is ", "are ", "which "].iter().any(|p| s.starts_with(p)) || s.ends_with(" level") || has(s, "status");
    if !asks || any(s, &["how do", "how to", "why"]) {
        return None;
    }
    let rest = object(s, &["what", "is", "are", "the", "my", "current", "right", "now", "on", "off", "level", "status", "at", "set", "to", "it", "how", "which", "of", "enabled", "profile", "mode", "percentage"]);
    Some(match rest.as_str() {
        "volume" | "loud" | "sound" => Topic::Volume,
        "brightness" | "bright" | "screen brightness" => Topic::Brightness,
        "wifi" => Topic::Wifi,
        "bluetooth" => Topic::Bluetooth,
        "theme" | "dark" | "light" | "appearance" => Topic::Theme,
        "battery" => Topic::Battery,
        "power" => Topic::Power,
        "dnd" => Topic::Dnd,
        _ => return None,
    })
}

const UNDO: &[&str] = &[
    "undo", "undo that", "undo it", "undo this", "undo last", "undo the last one", "undo the last change", "undo all that",
    "undo the last thing", "revert", "revert that", "revert it", "put it back", "put that back", "change it back", "switch it back",
    "switch back", "change back", "take that back", "oops", "oops undo", "go back to before",
];

/// Things Striker never does, however they are asked.
const NEVER: &[&str] = &["delete", "erase", "wipe", "format", "install", "uninstall", "remove", "send", "email", "buy", "purchase", "order", "pay", "sudo", "rm"];

pub fn interpret(text: &str) -> Understood {
    let text = text.trim();
    if text.is_empty() {
        return Understood::Ask("What would you like me to do?".into());
    }
    if text.chars().count() > 1000 {
        return Understood::Ask("That is a long one. Ask me for one thing at a time.".into());
    }
    let norm = idioms(&normalise(text));
    let s = strip_fillers(&norm);
    if UNDO.contains(&s.as_str()) {
        return Understood::Undo;
    }
    let first = s.split(' ').next().unwrap_or("");
    // "send firefox to workspace 2" moves a window.
    let moving = first == "send" && any(&s, &["workspace", "left", "right"]);
    if NEVER.contains(&first) && !moving || (first == "run" && any(&s, &["rm", "sudo", "command", "script"])) {
        return Understood::Say("I don't delete, install, send, buy or run commands. I change settings, open things and arrange windows.".into());
    }
    if any(&s, &["do not", "never", "not", "without", "cannot"]) {
        return if ["do not", "never", "please do not"].iter().any(|p| s.starts_with(p)) || has(&s, "do not") {
            Understood::Say("Okay, I'll leave it as it is.".into())
        } else {
            Understood::Unknown
        };
    }
    if let Some(t) = status(&s) {
        return Understood::Status(t);
    }
    const ASKS: &[&str] = &["what", "how", "why", "when", "who", "where", "is", "are", "does", "should", "which", "explain", "tell", "did", "was"];
    if ASKS.contains(&first) || s.starts_with("do i ") || s.starts_with("do you ") || s.starts_with("do we ") {
        return Understood::Question;
    }
    if let Some(t) = timer(&s) {
        return t;
    }
    // Later is not now.
    let words: Vec<&str> = s.split(' ').collect();
    let at_a_time = words.windows(2).any(|w| w[0] == "at" && w[1].starts_with(|c: char| c.is_ascii_digit()));
    if any(&s, &["tomorrow", "tonight", "later", "when i", "after i", "every day"]) || at_a_time || (has(&s, "in") && duration(&s).is_some()) || (has(&s, "after") && duration(&s).is_some()) {
        // "Weather in Lisbon tomorrow?" asks about later; it orders nothing.
        const ORDERS: &[&str] = &[
            "turn", "set", "switch", "open", "close", "start", "stop", "launch", "run", "quit", "mute", "unmute", "lock", "restart", "reboot", "shut", "shutdown", "sleep", "suspend", "log", "make", "put", "play", "pause", "show", "hide", "move",
            "enable", "disable", "connect", "disconnect", "increase", "decrease", "raise", "lower", "remind", "schedule", "take", "change", "use", "go", "wake", "dim", "brighten", "maximise", "maximize", "minimise", "minimize",
        ];
        const WORLD: &[&str] = &["weather", "forecast", "rain", "snow", "temperature", "news", "price", "score", "match", "train", "trains", "flight", "flights", "sunrise", "sunset", "holiday"];
        if !ORDERS.contains(&first) && (text.ends_with('?') || any(&s, WORLD)) {
            return Understood::Question;
        }
        return Understood::Say("I can't schedule that for later. I can only set timers and reminders.".into());
    }

    // "turn off wifi and bluetooth", "open notes and put them on the left".
    let parts: Vec<String> = [" and then ", " then ", " and ", " , "].iter().fold(vec![s.clone()], |all, sep| {
        all.iter().flat_map(|p| p.split(sep).map(|x| x.trim().to_string())).collect()
    });
    let parts: Vec<&String> = parts.iter().filter(|p| !p.is_empty() && *p != ",").collect();
    if parts.len() > 6 {
        return Understood::Unknown;
    }
    let mut actions = Vec::new();
    let mut verb: Option<&str> = None;
    let mut opened = false;
    let mut problem = None;
    for part in &parts {
        let part = strip_fillers(part);
        let mut got = clause(&part, text);
        // "… and bluetooth" takes the last verb.
        if !matches!(got, Some(Understood::Do(_)))
            && let Some(v) = verb
            && let Some(Understood::Do(a)) = clause(&format!("{v} {part}"), text)
        {
            got = Some(Understood::Do(a));
        }
        match got {
            Some(Understood::Do(mut a)) => {
                // After opening something, "it" and "them" mean that.
                for x in &mut a {
                    let said_it = any(&part, &["it", "them"]);
                    if opened
                        && said_it
                        && let Action::Snap(t @ Target::Current, _) | Action::Move(t @ Target::Current, _) | Action::Focus(t) | Action::Close(t) = x
                    {
                        *t = Target::Opened;
                    }
                    opened |= matches!(x, Action::OpenApp(_) | Action::OpenPath(_) | Action::OpenSettings(_));
                }
                actions.extend(a);
            }
            Some(other) => {
                if problem.is_none() {
                    problem = Some(other);
                }
            }
            None => return Understood::Unknown,
        }
        verb = ["turn on", "turn off", "enable", "disable", "switch on", "switch off", "open", "close", "launch"]
            .into_iter()
            .find(|v| part.starts_with(&format!("{v} ")))
            .or(verb);
    }
    if let Some(p) = problem {
        return p;
    }
    if actions.is_empty() { Understood::Unknown } else { Understood::Do(actions) }
}
