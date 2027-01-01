//! What the assistant's model may call, and the check every call goes through.
//! There is no shell and nothing that writes, deletes, installs or sends mail
//! or messages; what isn't exactly one of these is refused. Striker works on
//! this computer. It goes online only when web search is on, which adds two
//! tools (`assistant/online.rs`). While it is off there may be one that only
//! asks the user to turn it on, and sends nothing.

use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    action::{Action, CATALOGUE, SETTINGS_PAGES},
    model::MAX_ACTIONS,
};

#[derive(Debug, PartialEq)]
pub enum Tool {
    Desktop(Vec<Action>),
    FindFiles { query: String, folder: Option<String>, inside: bool },
    ReadFile { path: String },
    SystemFacts,
    Calendar { days: u32 },
    Notes { query: String, name: String },
    /// These two only while web search is on.
    WebSearch { query: String },
    ReadPage { number: usize },
    /// Only while it is off in the settings.
    OfferWeb,
}

/// Where a conversation stands with the web.
#[derive(Debug, Default, PartialEq, Eq, Clone, Copy)]
pub enum Online {
    /// Off, and the user doesn't want it offered, or said no here.
    #[default]
    Never,
    /// On in the settings, turned off for this conversation.
    ChatOff,
    /// Off in the settings: the model may ask the user to turn it on.
    Offer,
    On,
}

fn tool(name: &str, about: &str, properties: Value, required: &[&str]) -> Value {
    json!({"type": "function", "function": {"name": name, "description": about,
        "parameters": {"type": "object", "properties": properties, "required": required}}})
}

pub fn desktop_schema() -> Value {
    let actions: String = CATALOGUE.iter().map(|(n, v, d)| format!("{n} ({d}; value: {}). ", if v.is_empty() { "empty" } else { v })).collect();
    tool(
        "desktop",
        &format!(
            "Change something on this desktop. Only when the user asks for a change. Actions: {actions}Settings pages: {}. \
             window names the app whose window is meant, or \"current\".",
            SETTINGS_PAGES.join(", ")
        ),
        json!({"actions": {"type": "array", "maxItems": MAX_ACTIONS, "items": {"type": "object", "properties": {
            "action": {"type": "string", "enum": CATALOGUE.iter().map(|c| c.0).collect::<Vec<_>>()},
            "value": {"type": "string"}, "window": {"type": "string"}}, "required": ["action"]}}}),
        &["actions"],
    )
}

pub fn schemas() -> Vec<Value> {
    let text = |d: &str| json!({"type": "string", "description": d});
    vec![
        desktop_schema(),
        tool(
            "find_files",
            "Find files by name, or by words inside them. Only folders the user allowed can be searched; naming another folder asks the user.",
            json!({"query": text("words to look for"), "folder": text("a folder in the home folder, like ~/Documents"),
                "inside": {"type": "boolean", "description": "look inside files, not at names"}}),
            &["query"],
        ),
        tool("read_file", "Read a text file in the home folder. The user is asked before a new folder is read.", json!({"path": text("like ~/Documents/list.txt")}), &["path"]),
        tool("system_facts", "This computer now: time, sound, screen, battery, network, power, memory, disk.", json!({}), &[]),
        tool("calendar", "The user's coming events, read-only.", json!({"days": {"type": "integer", "description": "how many days ahead to read; 14 if left out, at most 366"}}), &[]),
        tool("notes", "The user's notes, read-only: search them, or read one by name.", json!({"query": text("words to look for"), "name": text("a note's name, to read it")}), &[]),
    ]
}

/// The longest search.
pub const QUERY_MAX: usize = 200;

/// What may be searched for: one line of 1 to 200 characters.
pub fn query(words: &str) -> Result<String, String> {
    let words = short(words.trim().to_string(), QUERY_MAX, "query")?;
    if words.is_empty() { Err("Say what to look for.".into()) } else { Ok(words) }
}

fn web_schemas() -> [Value; 2] {
    [
        tool(
            "web_search",
            "Search the web: up to 8 results, each with a number, title, address and short text. For weather, news, prices, opening times and anything else that is not on this computer. Never for a sum, for writing, or for what you know for certain.",
            json!({"query": {"type": "string", "description": "1 to 200 characters on one line"}}),
            &["query"],
        ),
        tool(
            "read_page",
            "Read a page: a result of web_search, or an address the user wrote, by its number.",
            json!({"number": {"type": "integer", "description": "the page's number"}}),
            &["number"],
        ),
    ]
}

fn offer_schema() -> Value {
    tool(
        "offer_web_search",
        "Show the user a button that turns web search on. Call it when the answer needs the internet: weather, news, prices, anything recent. Nothing is sent.",
        json!({}),
        &[],
    )
}

/// The tools of a request: the web's two while web search is on, or the one
/// that offers it.
pub fn listed(web: Online) -> Vec<Value> {
    let mut all = schemas();
    match web {
        Online::On => all.extend(web_schemas()),
        Online::Offer => all.push(offer_schema()),
        Online::Never | Online::ChatOff => {}
    }
    all
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Query {
    query: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Number {
    number: usize,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Step {
    action: String,
    #[serde(default)]
    value: Value,
    #[serde(default)]
    window: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Desktop {
    actions: Vec<Step>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Find {
    query: String,
    folder: Option<String>,
    #[serde(default)]
    inside: bool,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Read {
    path: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Nothing {}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Days {
    days: Option<u32>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Note {
    #[serde(default)]
    query: String,
    #[serde(default)]
    name: String,
}

fn args<T: serde::de::DeserializeOwned>(text: &str) -> Result<T, String> {
    let text = if text.trim().is_empty() { "{}" } else { text };
    serde_json::from_str(text).map_err(|e| format!("Those arguments don't fit this tool: {e}."))
}

fn short(s: String, max: usize, what: &str) -> Result<String, String> {
    if s.chars().count() > max || s.chars().any(char::is_control) { Err(format!("That {what} isn't usable.")) } else { Ok(s) }
}

/// The desktop call's steps as (action, value, window).
pub fn steps(arguments: &str) -> Result<Vec<(String, String, String)>, String> {
    let d: Desktop = args(arguments)?;
    if !(1..=MAX_ACTIONS).contains(&d.actions.len()) {
        return Err(format!("Give between 1 and {MAX_ACTIONS} actions."));
    }
    d.actions
        .into_iter()
        .map(|s| {
            let value = match s.value {
                Value::String(v) => v,
                Value::Null => String::new(),
                Value::Number(n) => n.to_string(),
                _ => return Err("A value must be text.".to_string()),
            };
            Ok((s.action, value, s.window))
        })
        .collect()
}

/// The call as something that can be done, or what was wrong with it.
pub fn parse(name: &str, arguments: &str) -> Result<Tool, String> {
    Ok(match name {
        "desktop" => Tool::Desktop(steps(arguments)?.iter().map(|(a, v, w)| Action::parse(a, v, w)).collect::<Result<_, _>>()?),
        "find_files" => {
            let f: Find = args(arguments)?;
            let query = short(f.query, 120, "query")?;
            if query.trim().is_empty() {
                return Err("Say what to look for.".into());
            }
            let folder = f.folder.filter(|f| !f.trim().is_empty()).map(|f| short(f, 400, "folder")).transpose()?;
            Tool::FindFiles { query, folder, inside: f.inside }
        }
        "read_file" => Tool::ReadFile { path: short(args::<Read>(arguments)?.path, 400, "path")? },
        "system_facts" => args::<Nothing>(arguments).map(|_| Tool::SystemFacts)?,
        "calendar" => Tool::Calendar { days: args::<Days>(arguments)?.days.unwrap_or(14).clamp(1, 366) },
        "notes" => {
            let n: Note = args(arguments)?;
            Tool::Notes { query: short(n.query, 120, "query")?, name: short(n.name, 200, "name")? }
        }
        "web_search" => Tool::WebSearch { query: query(&args::<Query>(arguments)?.query)? },
        "read_page" => Tool::ReadPage { number: args::<Number>(arguments)?.number },
        "offer_web_search" => args::<Nothing>(arguments).map(|_| Tool::OfferWeb)?,
        _ => return Err("There is no such tool.".into()),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_webs_tools_are_listed_only_while_it_is_on() {
        assert_eq!(listed(Online::Never), schemas());
        assert_eq!(listed(Online::ChatOff), schemas());
        let offer = listed(Online::Offer);
        assert_eq!(offer[..schemas().len()], schemas()[..]);
        assert_eq!(offer[schemas().len()..].iter().map(|s| s["function"]["name"].as_str().unwrap()).collect::<Vec<_>>(), ["offer_web_search"]);
        assert_eq!(parse("offer_web_search", ""), Ok(Tool::OfferWeb));
        assert!(parse("offer_web_search", r#"{"turn_on":true}"#).is_err());
        let on = listed(Online::On);
        assert_eq!(on[..schemas().len()], schemas()[..]);
        assert_eq!(on[schemas().len()..].iter().map(|s| s["function"]["name"].as_str().unwrap()).collect::<Vec<_>>(), ["web_search", "read_page"]);
        assert_eq!(parse("web_search", r#"{"query":" rain "}"#), Ok(Tool::WebSearch { query: "rain".into() }));
        assert_eq!(parse("read_page", r#"{"number":2}"#), Ok(Tool::ReadPage { number: 2 }));
        for (name, arguments) in [("web_search", r#"{"query":""}"#), ("web_search", r#"{"query":"a\nb"}"#), ("web_search", r#"{"query":"x","source":"brave"}"#), ("read_page", r#"{"url":"https://x.org"}"#), ("read_page", r#"{"number":-1}"#), ("web_on", "{}")] {
            assert!(parse(name, arguments).is_err(), "{name} {arguments}");
        }
    }

    #[test]
    fn only_the_listed_calls_with_the_listed_arguments() {
        assert!(matches!(parse("desktop", r#"{"actions":[{"action":"set_volume","value":30}]}"#), Ok(Tool::Desktop(_))));
        assert_eq!(parse("system_facts", ""), Ok(Tool::SystemFacts));
        for (name, arguments) in [
            ("shell", r#"{"command":"rm -rf /"}"#),
            ("write_file", r#"{"path":"x","text":"y"}"#),
            ("add_folder", r#"{"path":"~"}"#),
            ("desktop", r#"{"actions":[]}"#),
            ("desktop", r#"{"actions":[{"action":"run","value":"x"}]}"#),
            ("desktop", r#"{"actions":[{"action":"set_volume","value":"9000"}]}"#),
            ("desktop", r#"{"actions":[{"action":"set_mute","value":"on","command":"reboot"}]}"#),
            ("desktop", r#"{"actions":[{"action":"set_mute","value":"on"}],"force":true}"#),
            ("read_file", r#"{"path":"a","allow":true}"#),
            ("read_file", "not json"),
            ("read_file", r#"{"path":"a\nb"}"#),
            ("find_files", r#"{"query":""}"#),
            ("system_facts", r#"{"run":"x"}"#),
        ] {
            assert!(parse(name, arguments).is_err(), "{name} {arguments}");
        }
    }
}
