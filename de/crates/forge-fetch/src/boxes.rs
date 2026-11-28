//! The boxes' right-hand edges. A preset draws each box's top (╭─ Title),
//! rows (│ key value) and bottom (╰) with fastfetch's modules, but fastfetch
//! can't pad values to a width, so the right edge is drawn here: every row of
//! a box is padded to the widest one and closed with │, and the top and
//! bottom lines are drawn again at that width. Rows wider than the terminal
//! are cut with an ellipsis. Escape codes are kept; fastfetch's "go to
//! column N" (CSI G, how it lines keys up) counts as moving there.

use unicode_width::UnicodeWidthChar;

use crate::settings::Colour;

#[derive(Debug, Clone, Copy, PartialEq)]
enum Move {
    None,
    /// CSI n G: to column n.
    To(usize),
    /// CSI n C / CSI n D: right or left by n (how fastfetch steps past a
    /// picture logo).
    By(isize),
}

#[derive(Debug, Clone)]
enum Tok {
    Esc(String, Move),
    Ch(char),
}

impl Move {
    fn apply(self, col: usize) -> usize {
        match self {
            Move::None => col,
            Move::To(c) => c,
            Move::By(d) => col.saturating_add_signed(d),
        }
    }
}

fn tokens(line: &str) -> Vec<Tok> {
    let mut out = Vec::new();
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '\x1b' {
            out.push(Tok::Ch(c));
            continue;
        }
        let mut esc = String::from(c);
        match chars.next() {
            Some('[') => {
                esc.push('[');
                let mut params = String::new();
                for n in chars.by_ref() {
                    esc.push(n);
                    if ('\x40'..='\x7e').contains(&n) {
                        let count = || params.parse::<usize>().unwrap_or(1).max(1);
                        let m = match n {
                            'G' => Move::To(count() - 1),
                            'C' => Move::By(count() as isize),
                            'D' => Move::By(-(count() as isize)),
                            _ => Move::None,
                        };
                        out.push(Tok::Esc(std::mem::take(&mut esc), m));
                        break;
                    }
                    params.push(n);
                }
            }
            Some(k @ (']' | '_' | 'P' | '^')) => {
                // OSC, APC (kitty images), DCS (sixel) and PM: up to BEL or
                // ESC \.
                esc.push(k);
                while let Some(n) = chars.next() {
                    esc.push(n);
                    if n == '\x07' {
                        break;
                    }
                    if n == '\x1b' && chars.peek() == Some(&'\\') {
                        esc.push(chars.next().unwrap());
                        break;
                    }
                }
                out.push(Tok::Esc(esc, Move::None));
            }
            Some(n) => {
                esc.push(n);
                out.push(Tok::Esc(esc, Move::None));
            }
            None => out.push(Tok::Esc(esc, Move::None)),
        }
    }
    out
}

fn width(c: char) -> usize {
    c.width().unwrap_or(0)
}

/// A line split at its first box character.
struct Split {
    toks: Vec<Tok>,
    /// Index of the box character in `toks`, and the column it's at.
    at: usize,
    col: usize,
    kind: char,
}

fn split(line: &str) -> Option<Split> {
    let toks = tokens(line);
    let mut col = 0;
    let mut found = None;
    for (i, t) in toks.iter().enumerate() {
        match t {
            Tok::Esc(_, m) => col = m.apply(col),
            Tok::Ch(c @ ('╭' | '│' | '╰')) => {
                found = Some((i, *c));
                break;
            }
            Tok::Ch(c) => col += width(*c),
        }
    }
    let (at, kind) = found?;
    Some(Split { toks, at, col, kind })
}

/// The column just past the last visible character after the box edge.
fn end_col(s: &Split) -> usize {
    let mut col = s.col;
    let mut end = s.col + 1;
    for t in &s.toks[s.at..] {
        match t {
            Tok::Esc(_, m) => col = m.apply(col),
            Tok::Ch(c) => {
                col += width(*c);
                if !c.is_whitespace() {
                    end = end.max(col);
                }
            }
        }
    }
    end
}

fn render(toks: &[Tok]) -> String {
    toks.iter()
        .map(|t| match t {
            Tok::Esc(s, _) => s.clone(),
            Tok::Ch(c) => c.to_string(),
        })
        .collect()
}

/// The title on a box's top line: what's between "╭─" and the end, without
/// the rule.
fn title(s: &Split) -> String {
    let text: String = s.toks[s.at + 1..].iter().filter_map(|t| if let Tok::Ch(c) = t { Some(*c) } else { None }).collect();
    text.trim_matches(|c: char| c == '─' || c == '╮' || c.is_whitespace()).to_string()
}

const RESET: &str = "\x1b[0m";

/// A row kept to `limit` columns (exclusive), cut with "…" if it's wider.
fn fit(s: &Split, limit: usize) -> (String, usize) {
    let mut out = Vec::new();
    let mut col = s.col;
    let mut end = s.col + 1;
    for t in &s.toks[s.at..] {
        match t {
            Tok::Esc(_, m) if *m != Move::None => {
                let to = m.apply(col);
                if to >= limit {
                    break;
                }
                col = to;
                out.push(t.clone());
            }
            Tok::Esc(_, _) => out.push(t.clone()),
            Tok::Ch(c) => {
                let w = width(*c);
                if col + w > limit {
                    // One column for the ellipsis.
                    while col + 1 > limit && !out.is_empty() {
                        if let Some(Tok::Ch(p)) = out.pop() {
                            col -= width(p);
                        }
                    }
                    out.push(Tok::Ch('…'));
                    col += 1;
                    end = col;
                    break;
                }
                col += w;
                out.push(t.clone());
                if !c.is_whitespace() {
                    end = end.max(col);
                }
            }
        }
    }
    (render(&out), end.max(col.min(end)))
}

/// Draws the right edges of every box in fastfetch's output. `columns` is
/// the terminal's width (the right edge stays inside it).
pub fn close(output: &str, columns: usize, accent: &Colour, dim: &Colour) -> String {
    let lines: Vec<&str> = output.split('\n').collect();
    let mut out: Vec<String> = lines.iter().map(|l| l.to_string()).collect();

    // Find the boxes: a top, rows at the same column, a bottom.
    struct Found {
        top: (usize, Split),
        rows: Vec<(usize, Split)>,
        bottom: (usize, Split),
        natural: usize,
    }
    let mut found: Vec<Found> = Vec::new();
    let mut i = 0;
    while i < lines.len() {
        let Some(top) = split(lines[i]).filter(|s| s.kind == '╭') else {
            i += 1;
            continue;
        };
        let ti = i;
        let mut rows = Vec::new();
        let mut j = i + 1;
        let mut bottom = None;
        while j < lines.len() {
            match split(lines[j]) {
                Some(s) if s.col == top.col && s.kind == '│' => rows.push((j, s)),
                Some(s) if s.col == top.col && s.kind == '╰' => {
                    bottom = Some((j, s));
                    break;
                }
                _ => break,
            }
            j += 1;
        }
        let Some(bottom) = bottom else {
            i = j.max(i + 1);
            continue;
        };
        let name_w: usize = title(&top).chars().map(width).sum();
        let widest = rows.iter().map(|(_, s)| end_col(s)).max().unwrap_or(top.col + 1);
        // A space after the widest row, and room for the title.
        let natural = (widest + 1).max(top.col + name_w + 6);
        i = bottom.0 + 1;
        found.push(Found { top: (ti, top), rows, bottom, natural });
    }

    // Boxes in the same column share the widest one's edge, inside the
    // terminal.
    for b in &found {
        let edge = found
            .iter()
            .filter(|o| o.top.1.col == b.top.1.col)
            .map(|o| o.natural)
            .max()
            .unwrap_or(b.natural)
            .min(columns.saturating_sub(1))
            .max(b.top.1.col + 2);
        let prefix = |s: &Split| render(&s.toks[..s.at]);
        let rule = |n: usize| "─".repeat(n);
        let (ti, top) = &b.top;
        let name = title(top);
        let name_w: usize = name.chars().map(width).sum();
        let fill = edge.saturating_sub(top.col + 3 + name_w + 1).max(1);
        out[*ti] = format!(
            "{}{}╭─ {}{}{} {}╮{RESET}",
            prefix(top),
            dim.escape(),
            accent.escape(),
            name,
            dim.escape(),
            rule(fill),
        );
        for (rj, s) in &b.rows {
            let (body, end) = fit(s, edge.saturating_sub(1));
            let pad = " ".repeat(edge.saturating_sub(end));
            out[*rj] = format!("{}{body}{RESET}{pad}{}│{RESET}", prefix(s), dim.escape());
        }
        let (bj, bottom) = &b.bottom;
        out[*bj] = format!("{}{}╰{}╯{RESET}", prefix(bottom), dim.escape(), rule(edge.saturating_sub(bottom.col + 1)));
    }
    out.join("\n")
}

/// What a line looks like without escape codes (for tests).
#[cfg(test)]
fn plain(line: &str) -> String {
    let mut out = String::new();
    let mut col = 0;
    for t in tokens(line) {
        match t {
            Tok::Esc(_, m) => {
                let to = m.apply(col);
                while col < to {
                    out.push(' ');
                    col += 1;
                }
            }
            Tok::Ch(c) => {
                out.push(c);
                col += width(c);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn colours() -> (Colour, Colour) {
        (Colour::Rgb(1, 2, 3), Colour::Sgr("90".into()))
    }

    #[test]
    fn closes_a_box_after_a_logo() {
        let text = "LOGO  ╭─ System ─╮\nLOGO  │ OS\x1b[16GForge OS 3.0\nLOGO  │ Kernel\x1b[16G6.18\nLOGO  ╰\nLOGO";
        let (a, d) = colours();
        let out = close(text, 80, &a, &d);
        let lines: Vec<String> = out.lines().map(plain).collect();
        // The widest row ends at column 27; the edge is one space after it.
        assert_eq!(lines[0], "LOGO  ╭─ System ────────────╮");
        assert_eq!(lines[1], "LOGO  │ OS     Forge OS 3.0 │");
        assert_eq!(lines[2], "LOGO  │ Kernel 6.18         │");
        assert_eq!(lines[3], "LOGO  ╰─────────────────────╯");
        assert_eq!(lines[4], "LOGO");
        // Every edge in the same column.
        let edge = |l: &str| l.chars().count();
        assert!(lines[..4].iter().all(|l| edge(l) == edge(&lines[0])));
    }

    #[test]
    fn cuts_rows_wider_than_the_terminal() {
        let text = "╭─ Hardware\n│ GPU  NVIDIA GeForce RTX 3050 6GB Laptop GPU\n╰";
        let (a, d) = colours();
        let out = close(text, 30, &a, &d);
        let lines: Vec<String> = out.lines().map(plain).collect();
        assert!(lines.iter().all(|l| l.chars().count() <= 30), "{lines:?}");
        assert!(lines[1].contains('…') && lines[1].ends_with('│'));
    }

    #[test]
    fn leaves_other_lines_alone() {
        let text = "no boxes here\n│ a stray edge with no top";
        let (a, d) = colours();
        assert_eq!(close(text, 80, &a, &d), text);
    }

    #[test]
    fn image_escapes_take_no_room() {
        // A kitty image (APC) and a sixel (DCS) before the box.
        let text = "\x1b_Gf=100,a=T;AAAA\x1b\\  ╭─ T\n\x1bPq#0;2;0;0;0~~\x1b\\  │ row\n  ╰";
        let (a, d) = colours();
        let lines: Vec<String> = close(text, 80, &a, &d).lines().map(plain).collect();
        assert_eq!(lines[1], "  │ row  │", "{lines:?}");
    }

    #[test]
    fn boxes_share_one_width() {
        let text = "╭─ A\n│ short\n╰\n\n╭─ B\n│ a much longer row\n╰";
        let (a, d) = colours();
        let lines: Vec<String> = close(text, 80, &a, &d).lines().map(plain).collect();
        let w = |l: &str| l.chars().map(width).sum::<usize>();
        assert_eq!(w(&lines[0]), w(&lines[5]), "{lines:?}");
        assert_eq!(w(&lines[1]), w(&lines[5]));
    }

    #[test]
    fn steps_past_a_picture() {
        // fastfetch moves right past an image logo instead of printing spaces.
        let text = "\x1b[10C╭─ T\n\x1b[10C│ row\n\x1b[10C╰";
        let (a, d) = colours();
        let lines: Vec<String> = close(text, 80, &a, &d).lines().map(plain).collect();
        assert_eq!(lines[1], format!("{}│ row  │", " ".repeat(10)), "{lines:?}");
    }

    #[test]
    fn wide_characters_count_twice() {
        let text = "╭─ T\n│ 日本\n╰";
        let (a, d) = colours();
        let lines: Vec<String> = close(text, 80, &a, &d).lines().map(plain).collect();
        let w = |l: &str| l.chars().map(width).sum::<usize>();
        assert_eq!(w(&lines[0]), w(&lines[1]));
    }
}
