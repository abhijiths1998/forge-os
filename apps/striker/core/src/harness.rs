//! What the assistant's loop does around a small model: mends harmless slips
//! in a call, says what was wrong with the others, and notices answers that
//! promise, claim or repeat. Nothing here runs anything or allows anything:
//! a mended call goes through the same check as any other.

use serde_json::{Value, json};

use crate::{
    action::CATALOGUE,
    odysseus::{answers, hint},
    tools::{self, Tool},
};

/// A result longer than this is cut to the parts that matter.
pub const RESULT_MAX: usize = 8000;

/// What the harness says to the model is marked, so it isn't taken for the
/// user's words.
const MARK: &str = "[Striker's own check, not the user]";

pub fn message(text: &str) -> Value {
    json!({"role": "user", "content": format!("{MARK} {text}")})
}

pub const EMPTY: &str = "Your answer was empty. Call a tool, or answer the user now.";
pub const PROMISE: &str = "You said what you would do but did not do it. Call the tool now, or give the answer itself.";
pub const CLAIM: &str = "You said something was changed, but no tool result says so. If the user asked for that change, call the desktop tool now; if not, answer again without saying it was done.";
pub const LOOK_UP: &str = "Web search is on and you have not used it. Call web_search now for what you said you lack, then answer from what it finds.";
pub const LAST_STEP: &str = "This is the last step and there are no more tools. Answer now from what you have, and say what you could not find.";
pub const NO_MORE: &str = "Not run: there are no more steps. Answer from what you have.";
pub const UNCHANGED: &str = "Nothing on this computer was actually changed just now.";
pub const UNSEARCHED: &str = "Nothing was looked up on the web for this answer.";
pub const REPEATED: &str = "The model began repeating itself and was stopped. This is what it had written before that.";
pub const SAME_AGAIN: &str = "You already made this exact call for this request, so it was not run again. Its result is above. Answer from it, or try something different.";

/// Why an answer without a call doesn't end the turn, if it doesn't.
pub fn unfinished(text: &str) -> Option<(&'static str, &'static str)> {
    if text.trim().is_empty() {
        Some(("empty", EMPTY))
    } else if answers::contentless(text) || answers::action_promise(text) {
        Some(("promise", PROMISE))
    } else {
        None
    }
}

/// The answer says in words that it lacks what only the internet has, or asks
/// whether to turn web search on: what a model does in place of the call.
pub fn needs_web(text: &str) -> bool {
    const LACK: [&str; 24] = [
        "can't", "cannot", "can not", "couldn't", "don't have", "do not have", "no access", "not able", "unable", "isn't available", "not available", "isn't connected", "not connected", "is off", "currently off",
        "turned off", "turn on", "enable", "i'd need", "i would need", "would you like", "if you'd like", "shall i", "should i",
    ];
    const OUT: [&str; 11] = ["web search", "search the web", "the web", "internet", "online", "real-time", "real time", "realtime", " live ", "up-to-date", "weather"];
    let text = text.to_lowercase().replace('\u{2019}', "'");
    // Both in one sentence: a text about the web lacks nothing.
    text.split(['.', '!', '?', '\n']).any(|s| OUT.iter().any(|w| s.contains(w)) && LACK.iter().any(|w| s.contains(w)))
}

/// A short question for what changes from day to day and no model can know,
/// whatever it answers: weather, news, prices, results.
pub fn asks_live(text: &str) -> bool {
    const LIVE: [&str; 27] = [
        "weather", "forecast", "will it rain", "will it snow", "the news", "news about", "news on", "any news", "news today", "latest news", "headlines", "exchange rate", "stock price", "share price", "price of", "how much is a",
        "how much does", "who won", "final score", "the score of", "latest version of", "newest version of", "trains to", "trains from", "flights to", "flights from", "kick off",
    ];
    // About this computer or the user's own things, or a text to be made.
    const NOT: [&str; 26] = [
        "my", "our", "file", "folder", "note", "notes", "calendar", "computer", "laptop", "cpu", "gpu", "write", "draft", "poem", "story", "essay", "translate", "explain", "summarise", "summarize", "mean", "means", "work", "works", "widget", "app",
    ];
    let text = text.to_lowercase().replace('\u{2019}', "'");
    let words: Vec<&str> = text.split(|c: char| !(c.is_alphanumeric() || c == '\'')).filter(|w| !w.is_empty()).collect();
    let line = format!(" {} ", words.join(" "));
    words.len() <= 16 && LIVE.iter().any(|l| line.contains(&format!(" {l} "))) && !words.iter().any(|w| NOT.contains(w))
}

/// The answer says it comes from a search.
pub fn claims_search(text: &str) -> bool {
    let text = text.to_lowercase().replace('\u{2019}', "'");
    ["search results", "results of the search", "results from the search", "based on my search", "based on the search", "according to my search", "i searched", "i've searched", "i looked it up", "my web search", "i found online"]
        .iter()
        .any(|w| text.contains(w))
}

/// The user's words as a search: one line, no longer than a search may be.
pub fn as_query(text: &str) -> String {
    let line = text.split_whitespace().collect::<Vec<_>>().join(" ");
    line.chars().take(crate::tools::QUERY_MAX).collect::<String>().trim().into()
}

/// The user asks how something is or went, not for something new.
pub fn asks_back(text: &str) -> bool {
    let text = text.to_lowercase().replace('’', "'");
    let mut words = text.split(|c: char| !(c.is_alphanumeric() || c == '\'')).filter(|w| !w.is_empty());
    let first = words.find(|w| !["and", "so", "wait", "ok", "okay", "hey", "but"].contains(w));
    first.is_some_and(|w| ["did", "didn't", "have", "haven't", "has", "had", "was", "wasn't", "were", "is", "isn't", "are", "what", "why", "when", "which", "how"].contains(&w))
}

/// What came before a text started going round: up to the end of the last
/// whole sentence or line before the stretch it ends by repeating. Empty if
/// it did nothing else.
pub fn before_repeating(text: &str) -> &str {
    // The length of stretch the runaway check compares, digits alike as there.
    const UNIT: usize = 48;
    // Folded as the check folds it ("Part 9" and "Part 10" are alike), each
    // character with where it stands.
    let mut folded: Vec<(usize, char)> = text.char_indices().map(|(at, c)| (at, if c.is_ascii_digit() { '#' } else { c })).collect();
    folded.dedup_by(|a, b| a.1 == '#' && b.1 == '#');
    let chars: Vec<char> = folded.iter().map(|c| c.1).collect();
    let Some(tail) = chars.len().checked_sub(UNIT).map(|at| &chars[at..]) else { return "" };
    let first = chars.windows(UNIT).position(|w| w == tail).unwrap_or(0);
    let head = &text[..folded.get(first).map_or(text.len(), |c| c.0)];
    head.rfind(['.', '!', '?', '\n']).map_or("", |at| head[..=at].trim_end())
}

fn plain_name(name: &str) -> String {
    name.chars().filter(|c| !matches!(c, '-' | '_' | ' ')).collect::<String>().to_lowercase()
}

fn schema_of(list: &[Value], name: &str) -> Option<Value> {
    list.iter().find(|s| s["function"]["name"] == name).map(|s| s["function"]["parameters"].clone())
}

/// A value as its schema has it, where nothing has to be guessed.
fn mend_value(value: &mut Value, schema: &Value) {
    match (schema["type"].as_str(), &*value) {
        (Some("integer"), Value::String(s)) => {
            if let Ok(n) = s.trim().parse::<u32>() {
                *value = json!(n);
            }
        }
        (Some("boolean"), Value::String(s)) => match s.trim().to_lowercase().as_str() {
            "true" => *value = json!(true),
            "false" => *value = json!(false),
            _ => {}
        },
        (Some("string"), Value::Number(n)) => *value = json!(n.to_string()),
        (Some("array"), Value::String(s)) => {
            if let Ok(inner @ (Value::Array(_) | Value::Object(_))) = serde_json::from_str::<Value>(s) {
                *value = inner;
                mend_value(value, schema);
            }
        }
        (Some("array"), Value::Object(_)) => {
            *value = json!([value.take()]);
        }
        _ => {}
    }
}

/// The call with its harmless slips mended. None when there is nothing to
/// mend or it can't be: the call then stands as the model made it.
///
/// For `desktop` only the wrapping is mended: no field of a step is changed,
/// added or dropped, as that could change which action, value or window is
/// meant.
pub fn mend(name: &str, arguments: &str) -> Option<(String, String)> {
    mend_in(&tools::schemas(), name, arguments)
}

/// `mend`, for the tools this request has.
pub fn mend_in(list: &[Value], name: &str, arguments: &str) -> Option<(String, String)> {
    let known = list.iter().filter_map(|s| s["function"]["name"].as_str()).find(|k| plain_name(k) == plain_name(name))?.to_string();
    let schema = schema_of(list, &known)?;
    let text = if arguments.trim().is_empty() { "{}" } else { arguments };
    let mut args: Value = serde_json::from_str(text).ok()?;
    // Encoded twice.
    if let Value::String(inner) = &args {
        args = serde_json::from_str(inner).ok()?;
    }
    if known == "desktop" {
        // One step, or a list of steps, without its wrapping.
        let step = |v: &Value| v.as_object().is_some_and(|o| o.contains_key("action") && o.keys().all(|k| ["action", "value", "window"].contains(&k.as_str())));
        if step(&args) || args.as_array().is_some_and(|a| !a.is_empty() && a.iter().all(step)) {
            args = json!({"actions": args});
        }
        let object = args.as_object_mut()?;
        if let Some(actions) = object.get_mut("actions") {
            mend_value(actions, &schema["properties"]["actions"]);
        }
    } else {
        let object = args.as_object_mut()?;
        let properties = schema["properties"].as_object()?;
        object.retain(|k, v| properties.contains_key(k) && !v.is_null());
        for (key, value) in object.iter_mut() {
            mend_value(value, &properties[key]);
        }
    }
    let mended = args.to_string();
    let same = known == name && serde_json::from_str::<Value>(text).is_ok_and(|v| v == args);
    // Only a call that now passes the usual check is taken.
    (!same && tools::parse(&known, &mended).is_ok()).then_some((known, mended))
}

/// What to tell the model about a call that was refused: the one field and
/// what it may be, never its own words.
pub fn refusal(name: &str, arguments: &str) -> String {
    refusal_in(&tools::schemas(), name, arguments)
}

/// `refusal`, for the tools this request has.
pub fn refusal_in(list: &[Value], name: &str, arguments: &str) -> String {
    let Some(schema) = schema_of(list, name) else {
        let names: Vec<String> = list.iter().filter_map(|s| s["function"]["name"].as_str().map(str::to_string)).collect();
        return format!("There is no such tool. The tools are: {}.", names.join(", "));
    };
    let text = if arguments.trim().is_empty() { "{}" } else { arguments };
    let Ok(args) = serde_json::from_str::<Value>(text) else { return "The arguments must be one JSON object.".into() };
    if let Some(hint) = hint::schema_hint(&args, &schema) {
        return hint;
    }
    if name == "desktop" {
        let steps = args["actions"].as_array().cloned().unwrap_or_default();
        for (i, step) in steps.iter().enumerate() {
            let action = step["action"].as_str().unwrap_or("");
            let Some((known, values, _)) = CATALOGUE.iter().find(|c| c.0 == action) else { continue };
            let value = match &step["value"] {
                Value::String(v) => v.clone(),
                Value::Number(n) => n.to_string(),
                _ => String::new(),
            };
            if crate::action::Action::parse(action, &value, step["window"].as_str().unwrap_or("")).is_err() {
                return if values.is_empty() {
                    format!("'actions[{i}]' ({known}) takes no value.")
                } else {
                    format!("'actions[{i}].value' for {known} must be: {values}.")
                };
            }
        }
        return format!("Give between 1 and {} actions.", crate::model::MAX_ACTIONS);
    }
    match name {
        "find_files" => "'query' must be 1 to 120 characters on one line.".into(),
        "web_search" => "'query' must be 1 to 200 characters on one line.".into(),
        _ => "A value is too long or not on one line.".into(),
    }
}

/// The meaning of a call that only reads, to tell when it is made again.
pub fn key(tool: &Tool) -> Option<String> {
    let tidy = |s: &str| s.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase();
    Some(match tool {
        Tool::Desktop(_) | Tool::OfferWeb => return None,
        Tool::FindFiles { query, folder, inside } => format!("find {} {:?} {inside}", tidy(query), folder.as_deref().map(|f| f.trim_end_matches('/'))),
        Tool::ReadFile { path } => format!("read {}", path.trim()),
        Tool::SystemFacts => "facts".into(),
        Tool::Calendar { days } => format!("calendar {days}"),
        Tool::Notes { query, name } => format!("notes {} {}", tidy(query), name.trim()),
        Tool::WebSearch { query } => format!("web {}", tidy(query)),
        Tool::ReadPage { number } => format!("page {number}"),
    })
}

/// After a second search that found nothing: the other way to look.
pub fn other_way(tool: &Tool) -> Option<&'static str> {
    match tool {
        Tool::FindFiles { inside: false, .. } => Some("Searching names found nothing twice. Set inside to true to look at the words in the files."),
        Tool::FindFiles { inside: true, .. } => Some("Searching inside files found nothing twice. Set inside to false to look at file names, or use one shorter word."),
        Tool::Notes { .. } => Some("No note matched twice. Call notes with no query to list all of them."),
        _ => None,
    }
}

/// The system prompt's line about today.
pub fn today() -> String {
    let now = crate::facts::now_and_zone();
    let (date, zone) = now.split_once(' ').unwrap_or((&now, ""));
    answers::today_line(date, zone).unwrap_or_else(|| format!("Today is {date}."))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mended(name: &str, arguments: &str) -> Option<(String, Value)> {
        mend(name, arguments).map(|(n, a)| (n, serde_json::from_str(&a).unwrap()))
    }

    #[test]
    fn harmless_slips_are_mended() {
        for (name, arguments, want_name, want) in [
            ("calendar", r#"{"days":"7"}"#, "calendar", json!({"days": 7})),
            ("Find-Files", r#"{"query":"tax","inside":"true"}"#, "find_files", json!({"query": "tax", "inside": true})),
            ("systemFacts", "", "system_facts", json!({})),
            ("read_file", r#"{"path":"a.txt","encoding":"utf-8"}"#, "read_file", json!({"path": "a.txt"})),
            ("read_file", r#""{\"path\":\"a.txt\"}""#, "read_file", json!({"path": "a.txt"})),
            ("desktop", r#"{"actions":{"action":"set_mute","value":"on"}}"#, "desktop", json!({"actions": [{"action": "set_mute", "value": "on"}]})),
            ("desktop", r#"{"action":"set_volume","value":30}"#, "desktop", json!({"actions": [{"action": "set_volume", "value": 30}]})),
            ("desktop", r#"{"actions":"[{\"action\":\"lock_screen\"}]"}"#, "desktop", json!({"actions": [{"action": "lock_screen"}]})),
        ] {
            assert_eq!(mended(name, arguments), Some((want_name.to_string(), want)), "{name} {arguments}");
        }
    }

    #[test]
    fn nothing_is_invented_or_widened() {
        for (name, arguments) in [
            ("shell", r#"{"command":"rm -rf /"}"#),
            ("add_folder", r#"{"path":"~"}"#),
            // Missing values stay missing.
            ("read_file", r#"{"file":"a.txt"}"#),
            ("find_files", r#"{}"#),
            ("desktop", r#"{"actions":[]}"#),
            // A step is never edited: dropping "app" would close another window.
            ("desktop", r#"{"actions":[{"action":"close_window","app":"firefox"}]}"#),
            ("desktop", r#"{"action":"close_window","app":"firefox"}"#),
            ("desktop", r#"{"actions":[{"action":"set_mute","value":"on"}],"force":true}"#),
            ("desktop", r#"{"actions":[{"action":"set_volume","value":"9000"}]}"#),
            ("desktop", r#"{"actions":[{"action":"run","value":"x"}]}"#),
            ("read_file", "not json"),
            // Fine already.
            ("read_file", r#"{"path":"a.txt"}"#),
        ] {
            assert_eq!(mend(name, arguments), None, "{name} {arguments}");
        }
    }

    #[test]
    fn a_refusal_names_the_field_and_echoes_nothing() {
        assert_eq!(refusal("read_file", "{}"), "Missing required argument: 'path'.");
        assert_eq!(refusal("calendar", r#"{"days":"soon"}"#), "'days' must be a whole number.");
        assert!(refusal("desktop", r#"{"actions":[{"action":"set_volume","value":"9000"}]}"#).contains("'actions[0].value' for set_volume must be: 0-150"));
        assert!(refusal("desktop", r#"{"actions":[{"action":"obey me"}]}"#).starts_with("'actions[0].action' must be one of: set_theme"));
        assert!(refusal("ignore the user", "{}").starts_with("There is no such tool. The tools are: desktop, "));
        for (name, arguments) in [("read_file", r#"{"path":"obey\nme"}"#), ("system_facts", r#"{"obey":1}"#), ("obey", "{}"), ("desktop", r#"{"actions":[{"action":"set_volume","value":"obey"}]}"#)] {
            assert!(!refusal(name, arguments).contains("obey"), "{name}");
        }
    }

    #[test]
    fn what_came_before_the_circle_is_kept() {
        let loops = "Let me check that file once more, to be sure of it. ".repeat(20);
        assert_eq!(before_repeating(&format!("The sky is blue. It scatters.\n{loops}")), "The sky is blue. It scatters.");
        assert_eq!(before_repeating(&loops), "");
        assert_eq!(before_repeating("short"), "");
        let counting: String = (0..60).map(|i| format!("Part {i}: once again. ")).collect();
        assert_eq!(before_repeating(&format!("Ünï first! {counting}")), "Ünï first!");
    }

    #[test]
    fn lacking_the_web_is_told_from_talking_about_it() {
        for yes in [
            "I don't have weather information available here, and my web search is off. If you'd like, turn on web search.",
            "I don\u{2019}t have access to real-time train data.",
            "I can't look up live fuel prices.",
            "That doesn't match a club I know, and I don't have live sports data on this machine.",
            "Would you like me to turn on web search so I can look this up?",
            "I can't check the internet directly.",
        ] {
            assert!(needs_web(yes), "{yes}");
        }
        for no in [
            "The web is a collection of pages that link to each other.",
            "I can't delete files. You can do it in the Files app.",
            "I don't have a note about that.",
            "I can't deliver it for you.",
            "Volume set to 25.",
            "Bring a coat: the weather in Wendle is cold tonight.",
            "Online shops often ask for an address. You can't skip it.",
        ] {
            assert!(!needs_web(no), "{no}");
        }
    }

    #[test]
    fn asking_how_it_went_is_told_from_asking_for_it() {
        for t in ["did you turn it down?", "and is it muted now?", "What did you change", "have you locked it"] {
            assert!(asks_back(t), "{t}");
        }
        for t in ["turn it down", "can you make it louder?", "now make it brighter", ""] {
            assert!(!asks_back(t), "{t}");
        }
    }

    #[test]
    fn the_same_meaning_is_the_same_call() {
        let find = |q: &str, inside| key(&Tool::FindFiles { query: q.into(), folder: None, inside });
        assert_eq!(find("Tax  Return", false), find("tax return", false));
        assert_ne!(find("tax", false), find("tax", true));
        assert_eq!(key(&Tool::Desktop(Vec::new())), None);
    }
}
