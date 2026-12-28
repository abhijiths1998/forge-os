//! Writing forge.toml over what the user has in it: only the values that
//! changed are touched, so comments, key order and keys or tables Forge
//! doesn't know stay as written.

use std::io::{self, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use toml_edit::{Array, ArrayOfTables, DocumentMut, InlineTable, Item, RawString, Table, TableLike, Value};

use crate::config::Config;

/// What this process last read from or wrote to the file. A save changes
/// what differs from this, so a hand edit made since is left alone.
static LOADED: Mutex<Option<(PathBuf, Config)>> = Mutex::new(None);

pub(crate) fn remember(path: PathBuf, config: &Config) {
    *LOADED.lock().unwrap_or_else(|e| e.into_inner()) = Some((path, config.clone()));
}

pub(crate) fn save(path: PathBuf, config: &Config) -> io::Result<()> {
    let base = LOADED.lock().unwrap_or_else(|e| e.into_inner()).as_ref().filter(|(p, _)| *p == path).map(|(_, c)| c.clone());
    write_config(&path, config, base.as_ref())?;
    remember(path, config);
    Ok(())
}

/// Saves `new` to `path`; `base` is what `new` was made from (the file as it
/// is now when unknown). A file that doesn't parse is left as it is.
fn write_config(path: &Path, new: &Config, base: Option<&Config>) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let text = match std::fs::read_to_string(path) {
        Ok(text) => text,
        Err(e) if e.kind() == io::ErrorKind::NotFound => String::new(),
        Err(e) => return Err(e),
    };
    // Nothing of the user's to keep.
    if text.trim().is_empty() {
        return write_atomic(path, &new.to_toml());
    }
    let invalid = |e: String| io::Error::new(io::ErrorKind::InvalidData, format!("forge.toml doesn't parse, so it was left as it is: {e}"));
    let on_disk = Config::parse(&text).map_err(invalid)?;
    match merge(&text, base.unwrap_or(&on_disk), new).map_err(invalid)? {
        Some(out) => write_atomic(path, &out),
        None => Ok(()),
    }
}

/// `text` with what changed from `base` to `new`; None when nothing did.
fn merge(text: &str, base: &Config, new: &Config) -> Result<Option<String>, String> {
    let table = |c: &Config| toml::Table::try_from(c).map_err(|e| e.to_string());
    let (base, new) = (table(base)?, table(new)?);
    if base == new {
        return Ok(None);
    }
    let crlf = text.contains("\r\n");
    let unix = text.replace("\r\n", "\n");
    let mut doc: DocumentMut = unix.parse().map_err(|e: toml_edit::TomlError| e.to_string())?;
    apply(doc.as_table_mut(), &base, &new, true);
    let out = doc.to_string();
    if out == unix {
        return Ok(None);
    }
    Config::parse(&out)?;
    Ok(Some(if crlf { out.replace('\n', "\r\n") } else { out }))
}

fn apply(table: &mut dyn TableLike, base: &toml::Table, new: &toml::Table, root: bool) {
    for key in base.keys().filter(|k| !new.contains_key(*k)) {
        remove(table, key);
    }
    let empty = toml::Table::new();
    for (key, value) in new {
        let before = base.get(key);
        if before == Some(value) {
            continue;
        }
        match (table.get_mut(key), value) {
            (Some(item), toml::Value::Table(t)) if item.is_table_like() => {
                let b = before.and_then(|v| v.as_table()).unwrap_or(&empty);
                apply(item.as_table_like_mut().expect("table-like"), b, t, false);
            }
            (Some(item), toml::Value::Array(a)) if item.is_array() || item.is_array_of_tables() => {
                if all_tables(a) && (!a.is_empty() || item.is_array_of_tables() || has_tables(item)) {
                    let b = before.and_then(|v| v.as_array()).map(Vec::as_slice).unwrap_or(&[]);
                    let had_header = item.is_array_of_tables();
                    merge_tables(item, b, a);
                    if had_header && item.is_value() {
                        // The key of a `[[header]]` has no space before `=`.
                        if let Some(mut k) = table.key_mut(key) {
                            k.leaf_decor_mut().set_suffix(" ");
                        }
                    }
                } else if let Some(array) = item.as_array_mut() {
                    merge_array(array, a);
                } else {
                    set(item, to_value(value));
                }
            }
            (Some(item), _) => set(item, to_value(value)),
            (None, toml::Value::Table(t)) => {
                // A `[keybinds]` table replaces every default, so a new one
                // has to be whole. Sections can hold just what changed.
                let whole = before.is_none() || (root && key == "keybinds");
                let mut fresh = Table::new();
                fresh.decor_mut().set_prefix("\n");
                let b = if whole { &empty } else { before.and_then(|v| v.as_table()).unwrap_or(&empty) };
                apply(&mut fresh, b, t, false);
                // Only sub-tables inside: no header of its own.
                fresh.set_implicit(!fresh.is_empty() && fresh.iter().all(|(_, i)| i.is_table()));
                table.insert(key, Item::Table(fresh));
            }
            (None, toml::Value::Array(a)) if root && !a.is_empty() && all_tables(a) => {
                let mut item = Item::ArrayOfTables(ArrayOfTables::new());
                merge_tables(&mut item, &[], a);
                table.insert(key, item);
            }
            (None, _) => {
                table.insert(key, Item::Value(to_value(value)));
            }
        }
    }
}

fn all_tables(a: &[toml::Value]) -> bool {
    a.iter().all(toml::Value::is_table)
}

fn has_tables(item: &Item) -> bool {
    item.as_array().is_some_and(|a| !a.is_empty() && a.iter().all(Value::is_inline_table))
}

/// A new value where an old one was, with the old one's spacing and the
/// comment after it.
fn set(item: &mut Item, mut new: Value) {
    if let Some(old) = item.as_value() {
        *new.decor_mut() = old.decor().clone();
    }
    *item = Item::Value(new);
}

/// Takes a key out; a comment above it moves to its neighbour.
fn remove(table: &mut dyn TableLike, key: &str) {
    let comment = table.key(key).and_then(|k| k.leaf_decor().prefix().and_then(RawString::as_str)).filter(|p| p.contains('#')).map(str::to_string);
    let keys: Vec<String> = table.iter().filter(|(_, i)| i.is_value()).map(|(k, _)| k.to_string()).collect();
    let at = keys.iter().position(|k| k == key);
    table.remove(key);
    let (Some(comment), Some(at)) = (comment, at) else { return };
    if let Some(mut next) = keys.get(at + 1).and_then(|k| table.key_mut(k)) {
        let old = next.leaf_decor().prefix().and_then(RawString::as_str).unwrap_or("").to_string();
        next.leaf_decor_mut().set_prefix(format!("{comment}{old}"));
    } else if let Some(value) = at.checked_sub(1).and_then(|i| table.get_mut(&keys[i])).and_then(Item::as_value_mut) {
        let old = value.decor().suffix().and_then(RawString::as_str).unwrap_or("").to_string();
        value.decor_mut().set_suffix(format!("{old}\n{}", comment.trim_end()));
    }
}

fn to_value(v: &toml::Value) -> Value {
    match v {
        toml::Value::String(s) => s.as_str().into(),
        toml::Value::Integer(i) => (*i).into(),
        toml::Value::Float(f) => (*f).into(),
        toml::Value::Boolean(b) => (*b).into(),
        toml::Value::Datetime(d) => d.to_string().parse().unwrap_or_else(|_| d.to_string().into()),
        toml::Value::Array(a) => Value::Array(a.iter().map(to_value).collect()),
        toml::Value::Table(t) => {
            let mut out = InlineTable::new();
            for (k, v) in t {
                out.insert(k, to_value(v));
            }
            Value::InlineTable(out)
        }
    }
}

fn same(old: &Value, new: &toml::Value) -> bool {
    match (old, new) {
        (Value::String(a), toml::Value::String(b)) => a.value() == b,
        (Value::Integer(a), toml::Value::Integer(b)) => a.value() == b,
        _ => old.clone().decorated("", "").to_string() == to_value(new).to_string(),
    }
}

/// The comment that ends a line (a comment on the line of what came before),
/// and the rest.
fn split_comment(s: &str) -> (&str, &str) {
    let end = s.find('\n').unwrap_or(s.len());
    if s[..end].contains('#') { s.split_at(end) } else { ("", s) }
}

/// Puts `new` into an array, keeping each remaining element as written,
/// with the comments above it and on its line.
fn merge_array(array: &mut Array, new: &[toml::Value]) {
    let raw = |r: Option<&RawString>| r.and_then(RawString::as_str).unwrap_or("").to_string();
    let old: Vec<Value> = array.iter().cloned().collect();
    let trailing = array.trailing().as_str().unwrap_or("").to_string();
    let prefixes: Vec<String> = old.iter().map(|v| raw(v.decor().prefix())).collect();
    let suffixes: Vec<String> = old.iter().map(|v| raw(v.decor().suffix())).collect();
    let multiline = trailing.contains('\n') || prefixes.iter().any(|p| p.contains('\n'));
    let (mut head, mut tail) = ("".to_string(), trailing.clone());
    // For each old element: the comment on its line, and what's above it.
    let mut after = vec![String::new(); old.len()];
    let mut above = prefixes.clone();
    for i in 0..old.len() {
        if i == 0 {
            let (h, rest) = split_comment(&prefixes[0]);
            head = h.to_string();
            above[0] = rest.to_string();
        } else {
            let (c, rest) = split_comment(&prefixes[i]);
            after[i - 1].push_str(c);
            above[i] = rest.to_string();
        }
    }
    if let Some(last) = old.len().checked_sub(1) {
        let (c, rest) = split_comment(&trailing);
        after[last].push_str(c);
        tail = rest.to_string();
    }
    let indent = above.last().and_then(|p| p.rfind('\n').map(|i| p[i..].to_string()));
    let mut used = vec![false; old.len()];
    let matches: Vec<Option<usize>> = new
        .iter()
        .map(|v| {
            let found = (0..old.len()).find(|&i| !used[i] && same(&old[i], v));
            if let Some(i) = found {
                used[i] = true;
            }
            found
        })
        .collect();
    // Comments above elements that are going stay in the list.
    let orphans: String = (0..old.len()).filter(|&i| !used[i] && above[i].contains('#')).map(|i| above[i][..above[i].rfind('\n').unwrap_or(0)].to_string()).collect();
    array.clear();
    let mut previous = head;
    for (j, (value, found)) in new.iter().zip(&matches).enumerate() {
        let (mut v, before, suffix) = match found {
            Some(i) => (old[*i].clone(), above[*i].clone(), suffixes[*i].clone()),
            None => (to_value(value), indent.clone().unwrap_or_default(), String::new()),
        };
        let mut before = before;
        if before.is_empty() && multiline {
            before = indent.clone().unwrap_or_else(|| "\n    ".into());
        } else if before.is_empty() && j > 0 {
            before = " ".into();
        } else if j == 0 && !multiline {
            before.clear();
        }
        v.decor_mut().set_prefix(format!("{previous}{before}"));
        v.decor_mut().set_suffix(suffix);
        array.push_formatted(v);
        previous = found.map(|i| after[i].clone()).unwrap_or_default();
    }
    if multiline && !new.is_empty() {
        array.set_trailing_comma(true);
        if !tail.contains('\n') {
            tail = format!("\n{tail}");
        }
    } else if new.is_empty() {
        array.set_trailing_comma(false);
    }
    array.set_trailing(format!("{previous}{orphans}{tail}"));
}

/// What tells one `[[outputs]]` or `[[window_rules]]` entry from another.
fn identity(get: impl Fn(&str) -> Option<String>) -> [Option<String>; 3] {
    [get("name"), get("app_id").map(|id| crate::legacy::app_id(&id)), get("title_contains")]
}

/// Entry by entry, so that unknown keys and comments in an entry stay.
fn merge_tables(item: &mut Item, base: &[toml::Value], new: &[toml::Value]) {
    let inline = item.is_array();
    let docs: Vec<Table> = match item {
        Item::ArrayOfTables(a) => a.iter().cloned().collect(),
        Item::Value(Value::Array(a)) => a.iter().filter_map(|v| v.as_inline_table()).map(|t| t.clone().into_table()).collect(),
        _ => Vec::new(),
    };
    let base: Vec<&toml::Table> = base.iter().filter_map(|v| v.as_table()).collect();
    let new: Vec<&toml::Table> = new.iter().filter_map(|v| v.as_table()).collect();
    let id = |t: &toml::Table| identity(|k| t.get(k).and_then(|v| v.as_str()).map(str::to_string));
    let doc_id = |t: &Table| identity(|k| t.get(k).and_then(Item::as_str).map(str::to_string));

    // Which old entry each new one is: unchanged, then same identity, then
    // same place (its identity was edited).
    let mut from: Vec<Option<usize>> = vec![None; new.len()];
    let mut taken = vec![false; base.len()];
    let passes: [&dyn Fn(usize, usize) -> bool; 3] =
        [&|j, i| new[j] == base[i], &|j, i| id(new[j]) == id(base[i]), &|j, i| j == i && new.len() == base.len()];
    for pass in passes {
        for j in 0..new.len() {
            if from[j].is_none()
                && let Some(i) = (0..base.len()).find(|&i| !taken[i] && pass(j, i))
            {
                from[j] = Some(i);
                taken[i] = true;
            }
        }
    }
    // Where each old entry is in the file now.
    let mut claimed = vec![false; docs.len()];
    let at: Vec<Option<usize>> = base
        .iter()
        .map(|b| {
            let found = (0..docs.len()).find(|&d| !claimed[d] && doc_id(&docs[d]) == id(b));
            if let Some(d) = found {
                claimed[d] = true;
            }
            found
        })
        .collect();

    let mut out: Vec<Table> = Vec::new();
    for (j, table) in new.iter().enumerate() {
        match from[j].and_then(|i| at[i].map(|d| (i, d))) {
            Some((i, d)) => {
                let mut doc = docs[d].clone();
                apply(&mut doc, base[i], table, false);
                out.push(doc);
            }
            // Taken out by hand and not changed here: it stays out.
            None if from[j].is_some_and(|i| base[i] == *table) => {}
            None => {
                let mut fresh = Table::new();
                fresh.decor_mut().set_prefix("\n");
                fresh.set_position(out.last().and_then(Table::position));
                apply(&mut fresh, &toml::Table::new(), table, false);
                out.push(fresh);
            }
        }
    }
    // Added by hand since.
    out.extend(docs.iter().zip(&claimed).filter(|(_, c)| !**c).map(|(d, _)| d.clone()));

    if out.is_empty() {
        // Without the key the defaults would come back.
        set(item, Value::Array(Array::new()));
    } else if inline {
        let was_empty = item.as_array().is_none_or(Array::is_empty);
        if was_empty {
            let mut a = ArrayOfTables::new();
            out.into_iter().for_each(|t| a.push(t));
            *item = Item::ArrayOfTables(a);
        } else {
            let mut a: Array = out.into_iter().map(|t| Value::InlineTable(t.into_inline_table())).collect();
            a.fmt();
            set(item, Value::Array(a));
        }
    } else {
        let mut a = ArrayOfTables::new();
        out.into_iter().for_each(|t| a.push(t));
        *item = Item::ArrayOfTables(a);
    }
}

/// The file a path leads to, through any symlinks (which may dangle).
fn target(path: &Path) -> io::Result<PathBuf> {
    let mut at = path.to_path_buf();
    for _ in 0..32 {
        match std::fs::read_link(&at) {
            Ok(to) => at = at.parent().map(|d| d.join(&to)).unwrap_or(to),
            Err(_) => return Ok(at),
        }
    }
    Err(io::Error::other("too many symlinks"))
}

/// Temp file and rename, so readers never see half. A symlink stays one and
/// the file keeps its mode.
pub(crate) fn write_atomic(path: &Path, text: &str) -> io::Result<()> {
    let to = target(path)?;
    if let Some(dir) = to.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mode = std::fs::metadata(&to).ok().map(|m| m.permissions().mode() & 0o7777);
    let beside = |of: &Path| {
        let mut name = of.as_os_str().to_os_string();
        name.push(format!(".{}.tmp", std::process::id()));
        PathBuf::from(name)
    };
    let tmp = beside(&to);
    let _ = std::fs::remove_file(&tmp);
    let written = (|| {
        let mut file = std::fs::OpenOptions::new().write(true).create_new(true).mode(mode.map_or(0o666, |_| 0o600)).open(&tmp)?;
        file.write_all(text.as_bytes())?;
        if let Some(mode) = mode {
            file.set_permissions(std::fs::Permissions::from_mode(mode))?;
        }
        file.sync_all()?;
        std::fs::rename(&tmp, &to)
    })();
    if written.is_err() {
        let _ = std::fs::remove_file(&tmp);
        return written;
    }
    // The desktop watches the folder of forge.toml, not of the link's
    // target: put the same link back so that it notices.
    if to != path
        && let Ok(link) = std::fs::read_link(path)
    {
        let tmp = beside(path);
        let _ = std::fs::remove_file(&tmp);
        if std::os::unix::fs::symlink(link, &tmp).is_ok() && std::fs::rename(&tmp, path).is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
    }
    Ok(())
}

#[cfg(test)]
#[path = "save_tests.rs"]
mod tests;
