//! One turn of a conversation, with tools, on either engine. Messages go in as
//! OpenAI writes them; the answer streams; calls come back as they were asked,
//! unchecked: the caller checks them.

use std::time::Duration;

use serde_json::{Value, json};

use crate::http::{self, Address, Cancel};

#[derive(Clone, Debug)]
pub enum Backend {
    Ollama { address: Address, model: String },
    /// colibri's server. `think` lets the model reason before it answers:
    /// better on hard questions, many times the tokens.
    Colibri { address: Address, key: String, model: String, think: bool },
    /// llama.cpp's server. `report` is where the engine host is to hear how
    /// fast the answers were written.
    Llama { address: Address, key: String, model: String, think: bool, report: Option<std::path::PathBuf> },
}

#[derive(Clone, Debug, PartialEq)]
pub struct Call {
    pub id: String,
    pub name: String,
    /// The arguments as written: JSON, if the model kept to it.
    pub arguments: String,
}

#[derive(Debug, Default)]
pub struct Turn {
    pub text: String,
    pub calls: Vec<Call>,
    /// The answer ran into the length limit.
    pub cut: bool,
    /// Tokens written, if the engine said.
    pub tokens: Option<u64>,
    /// llama.cpp's `timings`.
    pub tokens_per_second: Option<f64>,
}

pub enum Delta<'a> {
    Text(&'a str),
    /// The model is thinking. What it thinks isn't shown; it is passed so that
    /// a caller can tell when it goes round in circles.
    Thinking(&'a str),
}

const MAX_TEXT: usize = 1 << 17;
const MAX_ARGUMENTS: usize = 1 << 14;
const MAX_CALLS: usize = 8;

fn add(turn: &mut Turn, text: &str, on: &mut dyn FnMut(Delta)) {
    if !text.is_empty() && turn.text.len() < MAX_TEXT {
        turn.text.push_str(text);
        on(Delta::Text(text));
    }
}

/// Ollama wants arguments as objects and names the tool in its answer.
fn for_ollama(messages: &[Value]) -> Vec<Value> {
    messages
        .iter()
        .map(|m| {
            let mut m = m.clone();
            if let Some(calls) = m.get_mut("tool_calls").and_then(Value::as_array_mut) {
                for c in calls {
                    let args = c["function"]["arguments"].as_str().and_then(|a| serde_json::from_str::<Value>(a).ok()).filter(Value::is_object);
                    c["function"]["arguments"] = args.unwrap_or_else(|| json!({}));
                }
            }
            if m["role"] == "tool" {
                m["tool_name"] = m["name"].clone();
            }
            m
        })
        .collect()
}

impl Backend {
    /// Thinking on or off from the next turn; Ollama's models decide alone.
    pub fn set_think(&mut self, on: bool) {
        if let Backend::Colibri { think, .. } | Backend::Llama { think, .. } = self {
            *think = on;
        }
    }

    pub fn chat(&self, messages: &[Value], tools: &[Value], cancel: &Cancel, on: &mut dyn FnMut(Delta)) -> Result<Turn, String> {
        let mut turn = Turn::default();
        match self {
            Backend::Ollama { address, model } => {
                let body = json!({
                    "model": model,
                    "messages": for_ollama(messages),
                    "tools": tools,
                    "stream": true,
                    "keep_alive": "2m",
                    "options": {"temperature": 0.2, "num_predict": 2048, "num_ctx": 8192},
                });
                let mut done = false;
                http::request(address.clone(), "POST", "/api/chat", &body.to_string(), Duration::from_secs(300), Some(cancel), |v| {
                    let m = &v["message"];
                    if let Some(t) = m["thinking"].as_str().filter(|t| !t.is_empty()) {
                        on(Delta::Thinking(t));
                    }
                    add(&mut turn, m["content"].as_str().unwrap_or(""), on);
                    for c in m["tool_calls"].as_array().into_iter().flatten().take(MAX_CALLS.saturating_sub(turn.calls.len())) {
                        let f = &c["function"];
                        let arguments = f["arguments"].to_string();
                        if arguments.len() <= MAX_ARGUMENTS {
                            turn.calls.push(Call { id: format!("call_{}", turn.calls.len()), name: f["name"].as_str().unwrap_or("").into(), arguments });
                        }
                    }
                    turn.cut |= v["done_reason"] == "length";
                    turn.tokens = v["eval_count"].as_u64().or(turn.tokens);
                    done |= v["done"] == true;
                })?;
                if !done {
                    return Err("it stopped in the middle".into());
                }
            }
            Backend::Colibri { address, key, model, think } | Backend::Llama { address, key, model, think, .. } => {
                let llama = matches!(self, Backend::Llama { .. });
                let mut body = json!({
                    "model": model,
                    "messages": messages,
                    "stream": true,
                    "stream_options": {"include_usage": true},
                    "max_tokens": if *think { 8192 } else { 2048 },
                    // The models' cards. Their penalties are left out: colibri
                    // refuses a request that asks for one.
                    "temperature": if *think { 1.0 } else { 0.7 },
                    "top_p": if *think { 0.95 } else { 0.8 },
                    "top_k": 20,
                });
                if llama {
                    // Passed to the model's chat template, per request.
                    body["chat_template_kwargs"] = json!({"enable_thinking": think});
                    body["cache_prompt"] = json!(true);
                } else {
                    body["enable_thinking"] = json!(think);
                }
                if !tools.is_empty() {
                    body["tools"] = json!(tools);
                }
                let mut done = false;
                let mut calls: Vec<Call> = Vec::new();
                let mut failure = String::new();
                // The first answer can take minutes on a slow disk; the server
                // sends something every ten seconds meanwhile.
                let status = http::lines(address, "POST", "/v1/chat/completions", Some(key), &body.to_string(), Duration::from_secs(900), Some(cancel), |status, line| {
                    if status != 200 {
                        let v: Value = serde_json::from_str(line).unwrap_or_default();
                        failure = v["error"]["message"].as_str().unwrap_or("").chars().take(200).collect();
                        return Ok(());
                    }
                    let Some(data) = line.strip_prefix("data:").map(str::trim) else {
                        return if line.starts_with(':') || line.starts_with("event:") { Ok(()) } else { Err("it answered with something else".into()) };
                    };
                    if data == "[DONE]" {
                        done = true;
                        return Ok(());
                    }
                    let v: Value = serde_json::from_str(data).map_err(|_| "it answered with something else".to_string())?;
                    if let Some(e) = v.get("error") {
                        return Err(e["message"].as_str().unwrap_or("the engine failed").chars().take(200).collect());
                    }
                    turn.tokens = v["usage"]["completion_tokens"].as_u64().or(turn.tokens);
                    // llama.cpp's own measure; a few tokens say nothing.
                    if v["timings"]["predicted_n"].as_u64() >= Some(8) {
                        turn.tokens_per_second = v["timings"]["predicted_per_second"].as_f64().or(turn.tokens_per_second);
                    }
                    let choice = &v["choices"][0];
                    let d = &choice["delta"];
                    if let Some(t) = d["reasoning_content"].as_str() {
                        on(Delta::Thinking(t));
                    }
                    add(&mut turn, d["content"].as_str().unwrap_or(""), on);
                    for c in d["tool_calls"].as_array().into_iter().flatten() {
                        let at = c["index"].as_u64().unwrap_or(0) as usize;
                        if at >= MAX_CALLS {
                            continue;
                        }
                        calls.resize(calls.len().max(at + 1), Call { id: String::new(), name: String::new(), arguments: String::new() });
                        let call = &mut calls[at];
                        if let Some(id) = c["id"].as_str() {
                            call.id = id.chars().take(64).collect();
                        }
                        if let Some(n) = c["function"]["name"].as_str() {
                            call.name = n.chars().take(64).collect();
                        }
                        if let Some(a) = c["function"]["arguments"].as_str()
                            && call.arguments.len() + a.len() <= MAX_ARGUMENTS
                        {
                            call.arguments.push_str(a);
                        }
                    }
                    if let Some(f) = choice["finish_reason"].as_str() {
                        turn.cut |= f == "length";
                        done = true;
                    }
                    Ok(())
                })?;
                if status != 200 {
                    return Err(if failure.is_empty() { format!("it answered {status}") } else { failure });
                }
                if !done {
                    return Err("it stopped in the middle".into());
                }
                for (i, mut c) in calls.into_iter().enumerate() {
                    if c.id.is_empty() {
                        c.id = format!("call_{i}");
                    }
                    turn.calls.push(c);
                }
                if let (Backend::Llama { report: Some(to), .. }, Some(rate)) = (self, turn.tokens_per_second) {
                    crate::host::measured(to, rate);
                }
            }
        }
        Ok(turn)
    }
}
