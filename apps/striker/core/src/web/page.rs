//! A web page as plain text: what someone reading it would see, without
//! scripts, styles, navigation, forms, comments and hidden parts.

/// The longest text kept of one page.
const LONGEST: usize = 200_000;

const DROPPED: &[&str] = &["script", "style", "noscript", "template", "nav", "footer", "aside", "form", "svg", "iframe", "select", "button", "canvas", "object", "dialog", "math"];
/// Their content is not markup.
const RAW: &[&str] = &["script", "style", "textarea", "title", "xmp"];
const VOID: &[&str] = &["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr", "param"];
const BLOCKS: &[&str] = &[
    "address", "article", "blockquote", "br", "caption", "dd", "div", "dl", "dt", "figure", "figcaption", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "ol", "p", "pre", "section", "table",
    "tbody", "td", "th", "thead", "tr", "ul", "body",
];

struct Tag<'a> {
    name: String,
    closing: bool,
    selfclosed: bool,
    attributes: &'a str,
    /// Just past its ">".
    end: usize,
}

/// The tag that starts at `at` (a "<"), if one does.
fn tag(html: &str, at: usize) -> Option<Tag<'_>> {
    let b = html.as_bytes();
    let closing = b.get(at + 1) == Some(&b'/');
    let from = at + 1 + usize::from(closing);
    if !b.get(from).is_some_and(u8::is_ascii_alphabetic) {
        return None;
    }
    let mut i = from;
    while i < b.len() && (b[i].is_ascii_alphanumeric() || b[i] == b'-' || b[i] == b':') {
        i += 1;
    }
    let name = html[from..i].to_ascii_lowercase();
    let attributes = i;
    // To the ">" that is not inside quotes.
    let mut quote = None;
    while i < b.len() {
        match (quote, b[i]) {
            (Some(q), c) if c == q => quote = None,
            (None, c @ (b'"' | b'\'')) if b[..i].iter().rev().find(|c| !c.is_ascii_whitespace()) == Some(&b'=') => quote = Some(c),
            (None, b'>') => break,
            _ => {}
        }
        i += 1;
    }
    let inner = &html[attributes..i];
    Some(Tag { name, closing, selfclosed: inner.ends_with('/'), attributes: inner, end: (i + 1).min(b.len()) })
}

/// (name, value) of each attribute, names in small letters.
fn attributes(text: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let mut rest = text.trim_start_matches([' ', '\t', '\r', '\n', '/']);
    while !rest.is_empty() {
        let end = rest.find(|c: char| c.is_ascii_whitespace() || c == '=' || c == '/').unwrap_or(rest.len());
        let name = rest[..end].to_ascii_lowercase();
        rest = rest[end..].trim_start();
        let mut value = "";
        if let Some(after) = rest.strip_prefix('=') {
            let after = after.trim_start();
            if let Some(q) = after.chars().next().filter(|c| *c == '"' || *c == '\'') {
                let inside = &after[1..];
                let close = inside.find(q).unwrap_or(inside.len());
                value = &inside[..close];
                rest = inside.get(close + 1..).unwrap_or("");
            } else {
                let close = after.find(|c: char| c.is_ascii_whitespace()).unwrap_or(after.len());
                value = &after[..close];
                rest = &after[close..];
            }
        }
        out.push((name, value.to_string()));
        rest = rest.trim_start_matches([' ', '\t', '\r', '\n', '/']);
    }
    out
}

fn hidden(tag: &Tag<'_>) -> bool {
    attributes(tag.attributes).iter().any(|(n, v)| {
        let v = v.to_ascii_lowercase().replace(char::is_whitespace, "");
        match n.as_str() {
            "hidden" => true,
            "aria-hidden" => v == "true",
            "type" => tag.name == "input" && v == "hidden",
            "style" => ["display:none", "visibility:hidden", "font-size:0;", "opacity:0;"].iter().any(|s| format!("{v};").contains(s)),
            _ => false,
        }
    })
}

/// Where `</name` next starts, whatever its case.
fn closing(html: &str, from: usize, name: &str) -> usize {
    let (b, n) = (html.as_bytes(), name.len());
    (from..b.len()).find(|&i| b[i] == b'<' && b.get(i + 1) == Some(&b'/') && b.get(i + 2..i + 2 + n).is_some_and(|w| w.eq_ignore_ascii_case(name.as_bytes()))).unwrap_or(b.len())
}

fn entity(name: &str) -> Option<char> {
    if let Some(number) = name.strip_prefix('#') {
        let n = match number.strip_prefix(['x', 'X']) {
            Some(hex) => u32::from_str_radix(hex, 16).ok()?,
            None => number.parse().ok()?,
        };
        return char::from_u32(n);
    }
    Some(match name {
        "amp" => '&',
        "lt" => '<',
        "gt" => '>',
        "quot" => '"',
        "apos" => '\'',
        "nbsp" => ' ',
        "ndash" => '–',
        "mdash" => '—',
        "hellip" => '…',
        "lsquo" => '‘',
        "rsquo" => '’',
        "ldquo" => '“',
        "rdquo" => '”',
        "copy" => '©',
        "deg" => '°',
        "euro" => '€',
        "pound" => '£',
        "times" => '×',
        "middot" => '·',
        _ => return None,
    })
}

fn decode(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find('&') {
        out += &rest[..at];
        rest = &rest[at..];
        let end = rest.bytes().take(12).position(|b| b == b';');
        match end.and_then(|e| Some((e, entity(&rest[1..e])?))) {
            Some((e, c)) => {
                out.push(c);
                rest = &rest[e + 1..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out + rest
}

/// Characters that can't be seen, or that reorder what is.
fn unseen(c: char) -> bool {
    (c.is_control() && !c.is_whitespace())
        || matches!(c, '\u{ad}' | '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2064}' | '\u{2066}'..='\u{2069}' | '\u{feff}' | '\u{e0000}'..='\u{e007f}')
}

/// Text made safe to show between fences: one run of spaces for each gap,
/// nothing unseen, and no fence of its own.
pub fn tidy(text: &str) -> String {
    let clean: String = text.chars().filter(|c| !unseen(*c)).collect();
    let mut out = clean.split_whitespace().collect::<Vec<_>>().join(" ");
    // Until none is left: taking one out may join the halves of another.
    while out.contains("<<<") || out.contains(">>>") {
        out = out.replace("<<<", "<").replace(">>>", ">");
    }
    out
}

/// (title, text) of a page.
pub fn text(html: &str) -> (String, String) {
    let (mut out, mut line, mut title) = (String::new(), String::new(), String::new());
    // The element being left out, and how deep in its own kind.
    let mut dropped: Option<(String, u32)> = None;
    let mut at = 0;
    let flush = |line: &mut String, out: &mut String| {
        let t = tidy(&decode(line));
        if !t.is_empty() && t != "-" && !t.chars().all(|c| c == '#') && out.len() < LONGEST {
            *out += &t;
            out.push('\n');
        }
        line.clear();
    };
    while at < html.len() {
        let Some(open) = html[at..].find('<').map(|i| at + i) else {
            if dropped.is_none() {
                line += &html[at..];
            }
            break;
        };
        if dropped.is_none() {
            line += &html[at..open];
        }
        if html[open..].starts_with("<!--") {
            at = html[open + 4..].find("-->").map_or(html.len(), |i| open + 4 + i + 3);
            continue;
        }
        if html[open..].starts_with("<!") || html[open..].starts_with("<?") {
            at = html[open..].find('>').map_or(html.len(), |i| open + i + 1);
            continue;
        }
        let Some(t) = tag(html, open) else {
            if dropped.is_none() {
                line.push('<');
            }
            at = open + 1;
            continue;
        };
        at = t.end;
        if !t.closing && RAW.contains(&t.name.as_str()) {
            let end = closing(html, at, &t.name);
            if t.name == "title" && title.is_empty() && dropped.is_none() {
                title = tidy(&decode(&html[at..end])).chars().take(200).collect();
            }
            at = end;
            continue;
        }
        if let Some((name, depth)) = &mut dropped {
            if t.name == *name {
                if t.closing {
                    *depth -= 1;
                } else if name == "p" || name == "li" {
                    // These end where the next one starts.
                    *depth = 0;
                    at = open;
                } else if !t.selfclosed {
                    *depth += 1;
                }
                if *depth == 0 {
                    dropped = None;
                }
            }
            continue;
        }
        if !t.closing && !VOID.contains(&t.name.as_str()) && !t.selfclosed && (DROPPED.contains(&t.name.as_str()) || hidden(&t)) {
            if !matches!(t.name.as_str(), "html" | "body") {
                flush(&mut line, &mut out);
                dropped = Some((t.name, 1));
                continue;
            }
        }
        if BLOCKS.contains(&t.name.as_str()) {
            flush(&mut line, &mut out);
            if !t.closing {
                match t.name.as_bytes() {
                    [b'h', n @ b'1'..=b'6'] => line += &format!("{} ", "#".repeat(usize::from(n - b'0'))),
                    b"li" => line += "- ",
                    _ => {}
                }
            }
        } else {
            line.push(' ');
        }
    }
    flush(&mut line, &mut out);
    // A space that an inline tag left before punctuation.
    let text = out.replace(" .", ".").replace(" ,", ",");
    (title, text.trim_end().to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_a_reader_would_see() {
        let (title, text) = text(
            "<!DOCTYPE html><html><head><title>The &amp; Page</title><style>p{color:red}</style><script>var x='<p>SCRIPT</p>';</script></head>\
             <body><nav><ul><li>Home NAV</li></ul></nav><header><h1>Big  news</h1></header><!-- COMMENT <p>x</p> -->\
             <p>Read <a href=\"https://x.example/?a=1>2\">the <b>full</b> story</a>.</p>\
             <div hidden>HIDDEN1</div><div style=\"display: none\"><div>HIDDEN2</div>HIDDEN3</div><span aria-hidden=\"true\">HIDDEN4</span>\
             <p style='visibility:hidden'>HIDDEN5<p>Shown after.</p>\
             <ul><li>one</li><li>two &lt;3</li></ul><form><input value=FORM>FORM</form><footer>FOOTER</footer>\
             <p>a\u{200b}b &#x3c;&#x3c;&#x3c; end &gt;&gt;&gt; 2 < 3</p></body></html>",
        );
        assert_eq!(title, "The & Page");
        assert_eq!(text, "# Big news\nRead the full story.\nShown after.\n- one\n- two <3\nab < end > 2 < 3");
    }

    #[test]
    fn broken_markup_ends() {
        for html in ["<p", "<!-- open", "<script>never closed", "<div hidden><div>x", "a < b <", "<a href=\"x>y", "&#99999999;&amp"] {
            let _ = text(html);
        }
        assert_eq!(text("plain words").1, "plain words");
        assert_eq!(tidy("<<<<<<>>>>>>x<<\u{200b}<"), "<<>>x<");
    }
}
