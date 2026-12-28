//! What the assistant's model may call, and the check every call goes through.
//! There is no shell, nothing that writes, deletes, installs, sends or goes
//! online; what isn't exactly one of these is refused.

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
        tool("calendar", "The user's coming events, read-only.", json!({"days": {"type": "integer", "description": "how many days ahead, at most 366"}}), &[]),
        tool("notes", "The user's notes, read-only: search them, or read one by name.", json!({"query": text("words to look for"), "name": text("a note's name, to read it")}), &[]),
    ]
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
        _ => return Err("There is no such tool.".into()),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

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
