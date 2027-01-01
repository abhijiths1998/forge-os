// SPDX-License-Identifier: AGPL-3.0-or-later
// Translated to Rust and changed from Odysseus
// (https://github.com/odysseus-dev/odysseus), src/clean_agent_preview.py at
// commit 2594a672: contentless_final_response, action_promise_response,
// claims_completion, thinking_runaway, today_line. 2027.

//! What is wrong with an answer, judged from its words alone.

fn squeeze(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase().replace(['’', '‘'], "'")
}

fn words(text: &str) -> Vec<&str> {
    text.split(|c: char| !(c.is_alphanumeric() || c == '\'')).filter(|w| !w.is_empty()).collect()
}

/// Without ``` blocks: a promise followed by code is still a promise.
fn without_code(text: &str) -> String {
    text.split("```").step_by(2).collect::<Vec<_>>().join(" ")
}

/// An announcement with nothing in it, or a bare heading.
pub fn contentless(text: &str) -> bool {
    let plain = squeeze(text);
    let plain = plain.trim_end_matches(['.', '!', '?', ':']).trim();
    let trimmed = text.trim();
    // "## Results", "Here is what I found:"
    let header = !trimmed.contains('\n') && plain.len() <= 80 && (trimmed.starts_with('#') || trimmed.ends_with(':'));
    let mut rest = plain;
    for lead in ["here's ", "here is "] {
        rest = rest.strip_prefix(lead).unwrap_or(rest);
    }
    for article in ["a ", "the "] {
        rest = rest.strip_prefix(article).unwrap_or(rest);
    }
    for adjective in ["concise ", "brief "] {
        rest = rest.strip_prefix(adjective).unwrap_or(rest);
    }
    let rest = rest.strip_suffix(" of the requested information").unwrap_or(rest);
    header || matches!(rest, "summary" | "answer" | "response")
}

const LEADS: &[&str] = &["let me ", "i'll ", "i will ", "i am going to ", "i'm going to ", "next i'll ", "next, i'll ", "first i'll ", "first, i'll ", "first, let me "];
const VERBS: &[&str] = &[
    "inspect", "extract", "read", "check", "review", "analyse", "analyze", "verify", "open", "search", "look", "create", "write", "render",
    "run", "use", "continue", "finish", "provide", "browse", "find", "fetch", "visit", "go", "get", "see", "take", "set", "change", "turn",
    "switch", "adjust", "pull",
];

/// A short promise to do something, with no result in it.
pub fn action_promise(text: &str) -> bool {
    let plain = squeeze(&without_code(text));
    if plain.is_empty() || plain.contains('?') || words(&plain).len() > 48 {
        return false;
    }
    if ["answer:", "result:", "found:", "saved:"].iter().any(|r| plain.contains(r)) {
        return false;
    }
    let mut rest = plain.as_str();
    for opener in ["okay", "ok", "sure", "certainly", "alright"] {
        if let Some(r) = rest.strip_prefix(opener).filter(|r| r.starts_with([',', '.', '!', ':', ' '])) {
            rest = r.trim_start_matches([',', '.', '!', ':', ' ']);
            break;
        }
    }
    LEADS.iter().any(|lead| {
        rest.strip_prefix(lead).is_some_and(|r| {
            let r = r.strip_prefix("now ").or_else(|| r.strip_prefix("first ")).unwrap_or(r);
            words(r).first().is_some_and(|w| VERBS.contains(w))
        })
    })
}

const DONE_TO: &[&str] = &[
    "set", "changed", "updated", "turned", "switched", "enabled", "disabled", "muted", "unmuted", "lowered", "raised", "dimmed",
    "brightened", "increased", "decreased", "reduced", "adjusted", "opened", "closed", "moved", "snapped", "locked", "started", "stopped",
    "created", "added", "saved", "deleted", "removed", "sent", "paused", "resumed", "scheduled", "done",
];

const DENIALS: &[&str] = &[
    "not", "can't", "cannot", "couldn't", "didn't", "don't", "won't", "unable", "failed", "no", "nothing", "never", "haven't", "hasn't",
    "isn't", "wasn't", "if", "would", "should", "can", "could", "to",
];

/// It says something was done or changed here: not a question, a denial or
/// an explanation of how.
pub fn claims_completion(text: &str) -> bool {
    let plain = squeeze(&without_code(text));
    let mut sentences = Vec::new();
    let mut from = 0;
    for (at, c) in plain.char_indices() {
        // A dot inside "9.5" or "notes.txt" ends nothing.
        if matches!(c, '.' | '!' | '?') && plain[at + 1..].chars().next().is_none_or(char::is_whitespace) {
            sentences.push(&plain[from..=at]);
            from = at + 1;
        }
    }
    sentences.push(&plain[from..]);
    sentences.into_iter().any(|sentence| {
        if sentence.contains('?') {
            return false;
        }
        let w = words(sentence);
        let Some(first) = w.first() else { return false };
        // "Done.", "All set!"
        let alone = sentence.trim_start().strip_prefix("done").is_some_and(|r| !r.trim_start().starts_with(char::is_alphanumeric));
        if (*first == "done" && alone) || (w.len() <= 3 && w.starts_with(&["all", "set"])) {
            return true;
        }
        w.iter().enumerate().any(|(i, word)| {
            // What comes before the verb, in this clause.
            let claim = match *word {
                "i've" => w.get(i + 1).is_some_and(|v| DONE_TO.contains(v)),
                "i" => {
                    let next = if w.get(i + 1) == Some(&"have") { i + 2 } else { i + 1 };
                    w.get(next).is_some_and(|v| DONE_TO.contains(v) && *v != "set" || next == i + 2 && *v == "set")
                }
                "been" => i > 0 && ["has", "have"].contains(&w[i - 1]) && w.get(i + 1).is_some_and(|v| DONE_TO.contains(v)),
                "now" => {
                    let set_to = w.get(i + 1).is_some_and(|v| ["set", "turned", "switched", "muted", "on", "off", "enabled", "disabled"].contains(v));
                    i > 0 && (w[i - 1] == "is" || w[i - 1] == "are") && set_to
                }
                _ => false,
            };
            claim && !w[..i].iter().any(|v| DENIALS.contains(v))
        })
    })
}

const WINDOW: usize = 2400;
const UNIT: usize = 48;
const REPEATS: usize = 8;

/// The tail repeats one stretch over and over. Digits are folded, so that
/// counting loops ("Part 37", "Part 38") are caught; a stretch without words
/// (a list of numbers that was asked for) is let be.
pub fn runaway(text: &str) -> bool {
    let mut tail: Vec<char> = text.chars().rev().take(WINDOW).map(|c| if c.is_ascii_digit() { '#' } else { c }).collect();
    tail.reverse();
    // "##" and "###" are the same stretch.
    tail.dedup_by(|a, b| *a == '#' && *b == '#');
    if tail.len() < UNIT * REPEATS {
        return false;
    }
    let unit: String = tail[tail.len() - UNIT..].iter().collect();
    if unit.chars().filter(|c| c.is_alphabetic()).count() < UNIT / 4 {
        return false;
    }
    let tail: String = tail.into_iter().collect();
    tail.matches(&unit).count() >= REPEATS
}

const WEEKDAYS: [&str; 7] = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];

/// (year, month, day) from days since 1970-01-01, and back.
fn civil(days: i64) -> (i64, i64, i64) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let (d, m) = (doy - (153 * mp + 2) / 5 + 1, if mp < 10 { mp + 3 } else { mp - 9 });
    (yoe + era * 400 + i64::from(m <= 2), m, d)
}

fn days(year: i64, month: i64, day: i64) -> i64 {
    let y = year - i64::from(month <= 2);
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let doy = (153 * (month + if month > 2 { -3 } else { 9 }) + 2) / 5 + day - 1;
    era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
}

/// The date and the coming week written out, as small models miscount
/// weekdays. `today` is "2027-01-01"; `zone` may be empty.
pub fn today_line(today: &str, zone: &str) -> Option<String> {
    let mut parts = today.trim().split('-').map(|p| p.parse::<i64>().ok());
    let (y, m, d) = (parts.next()??, parts.next()??, parts.next()??);
    let now = days(y, m, d);
    let name = |n: i64| {
        let (y, m, d) = civil(n);
        format!("{} {y:04}-{m:02}-{d:02}", WEEKDAYS[(n + 3).rem_euclid(7) as usize])
    };
    let week: Vec<String> = (1..=7).map(|n| name(now + n)).collect();
    let area = if zone.is_empty() { String::new() } else { format!(" (time zone {zone})") };
    Some(format!("Today is {}{area}. The next days, from tomorrow: {}.", name(now), week.join(", ")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn promises_and_headers_are_told_from_answers() {
        for t in ["I'll check your calendar.", "Let me look.", "Okay, let me search for that file", "First, I'll read it."] {
            assert!(action_promise(t), "{t}");
        }
        for t in ["Let me know if you need more.", "I'll need a folder name, which one?", "Your next event is the dentist.", "I can't send email."] {
            assert!(!action_promise(t) && !contentless(t), "{t}");
        }
        for t in ["Here is the summary:", "## Results", "Here's what I found:"] {
            assert!(contentless(t), "{t}");
        }
    }

    #[test]
    fn only_affirmative_claims_of_a_change() {
        for t in ["Done.", "I've set the volume to 30.", "Brightness has been lowered.", "Wi-Fi is now off.", "I turned on do not disturb for you.", "All set!"] {
            assert!(claims_completion(t), "{t}");
        }
        for t in [
            "I can't delete files, so nothing has been removed.",
            "Did you want it done?",
            "To set the volume, I have to know a number.",
            "The new deadline is set for 14 March.",
            "I found two files and I read the first.",
            "I haven't changed anything.",
            "Done looking.",
            "You can check whether Wi-Fi is now off in Settings.",
            "If I've set it wrongly, tell me.",
        ] {
            assert!(!claims_completion(t), "{t}");
        }
    }

    #[test]
    fn a_loop_is_caught_and_a_list_is_not() {
        let looped: String = (0..40).map(|i| format!("Part {i}: I should check the file again. ")).collect();
        assert!(runaway(&looped));
        let numbers: String = (0..600).map(|i| format!("{i}, ")).collect();
        assert!(!runaway(&numbers));
        let prose: String = (0..40).map(|i| format!("{} is a different thing from {}. ", "ab".repeat(i % 7 + 1), "cd".repeat(i % 11 + 1))).collect();
        assert!(!runaway(&prose));
    }

    #[test]
    fn the_week_is_written_out() {
        let line = today_line("2027-01-01", "IST").unwrap();
        assert!(line.starts_with("Today is Friday 2027-01-01 (time zone IST)."), "{line}");
        assert!(line.contains("from tomorrow: Saturday 2027-01-02,") && line.ends_with("Friday 2027-01-08."), "{line}");
        assert!(today_line("2028-02-28", "").unwrap().contains("Tuesday 2028-02-29, Wednesday 2028-03-01"));
        assert!(today_line("soon", "").is_none());
    }
}
