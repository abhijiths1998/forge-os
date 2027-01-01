//! Read-only facts for the assistant: this computer (through hearth-daemon),
//! Daymark's calendars (.ics files) and Etch's notes (folders of text).

use std::{
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

use crate::{access::Files, desktop::Desktop};

fn run(program: &str, args: &[&str]) -> String {
    let out = Command::new(program).args(args).stdin(Stdio::null()).output();
    out.map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string()).unwrap_or_default()
}

/// "2026-12-28 IST +05:30": the date here and the time zone.
pub fn now_and_zone() -> String {
    run("date", &["+%Y-%m-%d %Z %:z"])
}

/// No network names: nothing here comes from outside.
pub fn system(d: &dyn Desktop) -> String {
    let mut out = format!("Now: {}\n", run("date", &["+%A %Y-%m-%d %H:%M"]));
    let on = |b| if b { "on" } else { "off" };
    match d.daemon() {
        Ok(s) => {
            if s.audio.available {
                out += &format!("Volume: {}%{}\n", s.audio.volume, if s.audio.muted { " (muted)" } else { "" });
            }
            if s.brightness.available {
                out += &format!("Screen brightness: {}%\n", s.brightness.percent);
            }
            if s.battery.available {
                out += &format!("Battery: {}%{}\n", s.battery.percent, if s.battery.charging { ", charging" } else { "" });
            }
            if s.power.available {
                out += &format!("Power profile: {}\n", s.power.active);
            }
            out += &format!("Wi-Fi: {}\nBluetooth: {}\nAppearance: {}\nDo not disturb: {}\n", on(s.network.wifi_enabled), on(s.bluetooth.enabled), if s.dark { "dark" } else { "light" }, on(s.dnd));
        }
        Err(e) => out += &format!("The desktop didn't answer: {e}\n"),
    }
    let free = forge_engine::system::memory_free() as f64 / f64::from(1 << 30);
    out += &format!("Free memory: {free:.1} GB\n");
    if let Some(line) = run("df", &["-h", "--output=avail,size", &d.home().to_string_lossy()]).lines().nth(1) {
        out += &format!("Disk (free, size): {}\n", line.split_whitespace().collect::<Vec<_>>().join(", "));
    }
    out
}

/// yyyymmdd, `days` from today.
fn day(days: u32) -> String {
    run("date", &["-d", &format!("+{days} days"), "+%Y%m%d"])
}

fn when(value: &str) -> String {
    let v: Vec<char> = value.chars().filter(char::is_ascii_digit).collect();
    let part = |a: usize, b: usize| v.get(a..b).map(|c| c.iter().collect::<String>()).unwrap_or_default();
    if v.len() >= 12 {
        format!("{}-{}-{} {}:{}{}", part(0, 4), part(4, 6), part(6, 8), part(8, 10), part(10, 12), if value.ends_with('Z') { " UTC" } else { "" })
    } else {
        format!("{}-{}-{}", part(0, 4), part(4, 6), part(6, 8))
    }
}

/// The events of one calendar file between two days, and the repeating ones.
fn events(ics: &str, from: &str, to: &str, out: &mut Vec<String>) {
    let unfolded = ics.replace("\r\n", "\n").replace("\n ", "").replace("\n\t", "");
    let mut event: Option<[String; 5]> = None;
    let mut inner = 0u32;
    for line in unfolded.lines() {
        match line {
            "BEGIN:VEVENT" => event = Some(Default::default()),
            "END:VEVENT" => {
                let Some([summary, start, end, place, repeats]) = event.take() else { continue };
                let date: String = start.chars().take(8).collect();
                if (date.as_str() >= from && date.as_str() <= to) || (!repeats.is_empty() && date.as_str() <= to) {
                    let mut s = format!("{}  {}", when(&start), summary.replace("\\,", ",").replace("\\;", ";"));
                    if !end.is_empty() {
                        s += &format!(" (until {})", when(&end));
                    }
                    if !place.is_empty() {
                        s += &format!(" at {}", place.replace("\\,", ","));
                    }
                    if !repeats.is_empty() {
                        s += &format!(" [repeats from that day: {repeats}]");
                    }
                    out.push(s.chars().take(240).collect());
                }
            }
            // An alarm inside an event has its own SUMMARY.
            l if l.starts_with("BEGIN:") => inner += u32::from(event.is_some()),
            l if l.starts_with("END:") => inner = inner.saturating_sub(1),
            l => {
                if let (Some(e), 0, Some((key, value))) = (event.as_mut(), inner, l.split_once(':')) {
                    let at = match key.split(';').next().unwrap_or("") {
                        "SUMMARY" => 0,
                        "DTSTART" => 1,
                        "DTEND" => 2,
                        "LOCATION" => 3,
                        "RRULE" => 4,
                        _ => continue,
                    };
                    e[at] = value.to_string();
                }
            }
        }
    }
}

/// The events of the next `days` days. Models often ask for too few: what was
/// not read is said, with the first event after it.
pub fn calendar(data: &Path, days: u32) -> String {
    let (from, to) = (day(0), day(days));
    let (after, year) = (day(days + 1), day(days + 366));
    let (mut out, mut later) = (Vec::new(), Vec::new());
    for f in std::fs::read_dir(data.join("forgeos/calendar")).into_iter().flatten().flatten() {
        if f.path().extension().is_some_and(|e| e == "ics")
            && f.metadata().is_ok_and(|m| m.len() < 4 << 20)
            && let Ok(text) = std::fs::read_to_string(f.path())
        {
            events(&text, &from, &to, &mut out);
            events(&text, &after, &year, &mut later);
        }
    }
    out.sort();
    out.truncate(40);
    let mut said = if out.is_empty() { format!("No events in the next {days} days.") } else { out.join("\n") };
    // Repeating ones are listed above whatever the days are.
    if let Some(next) = later.into_iter().filter(|e| !e.contains("[repeats from")).min() {
        said += &format!("\nOnly {days} days were read. The next event after them: {next}. For others, ask for more days.");
    }
    said
}

/// Where Etch keeps the notes.
pub fn notes_root(home: &Path) -> PathBuf {
    let documents = PathBuf::from(run("xdg-user-dir", &["DOCUMENTS"]));
    let base = if documents.starts_with(home) && documents != home { documents } else { home.join("Documents") };
    base.join("Forge Notes")
}

pub fn notes(root: &Path, query: &str, name: &str) -> String {
    let mut all: Vec<PathBuf> = std::fs::read_dir(root).into_iter().flatten().flatten().filter(|e| e.file_type().is_ok_and(|t| t.is_dir())).map(|e| e.path()).collect();
    all.sort_by(|a, b| b.cmp(a));
    let title = |p: &Path| p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    // Only the note's own files, never a link out of it.
    let text = |p: &Path| {
        ["note.md", "summary.md", "transcript.txt"]
            .iter()
            .map(|f| p.join(f))
            .filter(|f| f.symlink_metadata().is_ok_and(|m| m.is_file()))
            .filter_map(|f| Files::text(&f).ok())
            .map(|t| t.0)
            .collect::<Vec<_>>()
            .join("\n\n")
    };
    if !name.is_empty() {
        return match all.iter().find(|p| title(p) == name) {
            Some(p) => text(p).chars().take(crate::access::MAX_READ).collect(),
            None => "There is no note by that name.".into(),
        };
    }
    let q = query.to_lowercase();
    let words: Vec<&str> = q.split_whitespace().collect();
    let found: Vec<String> = all
        .iter()
        .filter(|p| {
            let all = format!("{} {}", title(p), text(p)).to_lowercase();
            words.iter().all(|w| all.contains(w))
        })
        .take(30)
        .map(|p| title(p))
        .collect();
    match &found[..] {
        [] => "No notes match.".into(),
        // The only one is the one that was meant.
        [one] if !q.is_empty() => format!("{one}:\n{}", notes(root, "", one)),
        _ => format!("{}\nTo read one, call notes with its name.", found.join("\n")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn events_in_range_and_repeating_ones() {
        let ics = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:Dentist\\, again\r\nDTSTART:20260105T093000\r\nLOCATION:Main St\r\nBEGIN:VALARM\r\nSUMMARY:alarm\r\nEND:VALARM\r\nEND:VEVENT\r\n\
                   BEGIN:VEVENT\r\nSUMMARY:Old\r\nDTSTART;VALUE=DATE:20250101\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\nSUMMARY:Stand\r\n up\r\nDTSTART:20250101T090000Z\r\nRRULE:FREQ=DAILY\r\nEND:VEVENT\r\n";
        let mut out = Vec::new();
        events(ics, "20260101", "20260131", &mut out);
        assert_eq!(out, ["2026-01-05 09:30  Dentist, again at Main St", "2025-01-01 09:00 UTC  Standup [repeats from that day: FREQ=DAILY]"]);
    }

    #[test]
    fn the_only_note_that_matches_comes_with_its_text() {
        let d = std::env::temp_dir().join(format!("striker-notes-{}", std::process::id()));
        for (name, text) in [("2026-12-30 Garden plan", "Plant 12 tomato seedlings in March."), ("2026-12-31 Shopping", "Two tomato plants.")] {
            std::fs::create_dir_all(d.join(name)).unwrap();
            std::fs::write(d.join(name).join("note.md"), text).unwrap();
        }
        assert_eq!(notes(&d, "seedlings tomato", ""), "2026-12-30 Garden plan:\nPlant 12 tomato seedlings in March.");
        assert_eq!(notes(&d, "tomato", ""), "2026-12-31 Shopping\n2026-12-30 Garden plan\nTo read one, call notes with its name.");
        assert_eq!(notes(&d, "car", ""), "No notes match.");
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn too_few_days_still_name_the_next_event() {
        let d = std::env::temp_dir().join(format!("striker-calendar-{}", std::process::id()));
        std::fs::create_dir_all(d.join("forgeos/calendar")).unwrap();
        let event = |name: &str, days| format!("BEGIN:VEVENT\r\nSUMMARY:{name}\r\nDTSTART:{}T093000\r\nEND:VEVENT\r\n", day(days));
        std::fs::write(d.join("forgeos/calendar/a.ics"), event("Book club", 9) + &event("Dentist", 3)).unwrap();
        let short = calendar(&d, 1);
        assert!(short.starts_with("No events in the next 1 days.") && short.contains("after them: ") && short.contains("Dentist") && !short.contains("Book club"), "{short}");
        let all = calendar(&d, 14);
        assert!(all.contains("Dentist") && all.contains("Book club") && !all.contains("were read"), "{all}");
        std::fs::remove_dir_all(d).unwrap();
    }
}
