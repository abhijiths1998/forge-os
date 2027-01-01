// SPDX-License-Identifier: AGPL-3.0-or-later
// Translated to Rust and changed from Odysseus
// (https://github.com/odysseus-dev/odysseus), src/search_passages.py at commit
// 2594a672: search_excerpt. Changed to keep whole lines, and for files and
// notes instead of web pages. 2027.

//! A long text cut to size, keeping its start and the lines that share words
//! with what was asked, in their own order, and saying what was left out.

const FILLER: &[&str] = &[
    "the", "and", "for", "with", "from", "this", "that", "what", "which", "how", "find", "search", "about", "please", "my", "is", "in", "on",
    "of", "to", "me", "tell", "does", "say", "it", "read", "file", "note", "notes", "documents", "txt",
];

fn words(text: &str) -> impl Iterator<Item = String> + '_ {
    text.split(|c: char| !c.is_alphanumeric()).filter(|w| w.chars().count() >= 2).map(str::to_lowercase)
}

/// At most about `max` bytes of `text`; all of it if it fits.
pub fn excerpt(text: &str, question: &str, max: usize) -> String {
    if text.len() <= max {
        return text.to_string();
    }
    // A line longer than a sixth of the room is taken in pieces.
    let piece = (max / 6).max(40);
    let mut lines: Vec<&str> = Vec::new();
    for line in text.lines() {
        let mut rest = line;
        while rest.len() > piece {
            let mut at = piece;
            while !rest.is_char_boundary(at) {
                at -= 1;
            }
            let at = rest[..at].rfind(' ').map_or(at, |s| s + 1);
            lines.push(&rest[..at]);
            rest = &rest[at..];
        }
        lines.push(rest);
    }
    let mut terms: Vec<String> = words(question).filter(|w| !FILLER.contains(&w.as_str()) && !w.chars().all(|c| c.is_ascii_digit())).collect();
    terms.sort();
    terms.dedup();
    terms.truncate(24);
    let has: Vec<Vec<usize>> = lines
        .iter()
        .map(|l| {
            let own: Vec<String> = words(l).collect();
            (0..terms.len()).filter(|&t| own.contains(&terms[t])).collect()
        })
        .collect();
    // A word found on few lines says more than one found everywhere.
    let weight: Vec<f64> = (0..terms.len()).map(|t| 1.0 / (1.0 + (has.iter().filter(|h| h.contains(&t)).count() as f64).ln_1p())).collect();
    let score = |i: usize| has[i].iter().map(|&t| weight[t]).sum::<f64>();
    let mut best: Vec<usize> = (0..lines.len()).filter(|&i| !has[i].is_empty()).collect();
    best.sort_by(|&a, &b| score(b).total_cmp(&score(a)).then(a.cmp(&b)));

    let mut keep = vec![false; lines.len()];
    // Room for the notes on what was left out.
    let mut used = 160;
    let take = |i: usize, keep: &mut Vec<bool>, used: &mut usize, limit: usize| {
        if i < lines.len() && !keep[i] && *used + lines[i].len() < limit {
            keep[i] = true;
            *used += lines[i].len() + 1;
        }
    };
    // The start: what the thing is, and any caveat it opens with.
    let lead = (max / 5).min(600) + used;
    for (i, line) in lines.iter().enumerate() {
        if used + line.len() + 1 > lead {
            break;
        }
        take(i, &mut keep, &mut used, max);
    }
    // The best lines, each with its neighbours.
    for &i in &best {
        for j in [i, i + 1, i.saturating_sub(1)] {
            take(j, &mut keep, &mut used, max);
        }
    }
    // Whatever room is left goes to what follows the start.
    for i in 0..lines.len() {
        take(i, &mut keep, &mut used, max.saturating_sub(if best.is_empty() { 0 } else { max / 4 }));
    }
    let (mut out, mut skipped) = (Vec::new(), 0usize);
    for (i, line) in lines.iter().enumerate() {
        if keep[i] {
            if skipped > 0 {
                out.push(format!("[... {skipped} lines left out ...]"));
                skipped = 0;
            }
            out.push(line.to_string());
        } else {
            skipped += 1;
        }
    }
    if skipped > 0 {
        out.push(format!("[... {skipped} lines left out ...]"));
    }
    out.join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_start_and_the_asked_for_line_survive() {
        let filler: String = (0..200).map(|i| format!("Item {i} was discussed and put off.\n")).collect();
        let text = format!("Minutes of the meeting\n{filler}The new deadline is 14 March.\n{filler}The end.");
        let cut = excerpt(&text, "what is the new deadline?", 2000);
        assert!(cut.len() <= 2100, "{}", cut.len());
        assert!(cut.starts_with("Minutes of the meeting\n") && cut.contains("deadline is 14 March.") && cut.contains("lines left out"), "{cut}");
        assert_eq!(excerpt("short", "x", 2000), "short");
        // One endless line is cut too, on a word.
        let long = excerpt(&"word ".repeat(5000), "nothing", 1000);
        assert!(long.len() <= 1100 && long.contains("word"), "{}", long.len());
    }
}
