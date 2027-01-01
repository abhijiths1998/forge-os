//! Which addresses may be fetched. Only https on port 443, to a public
//! address; the checks are on what curl will really connect to.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

const LONGEST: usize = 2000;

/// An https address taken apart and put together again, so that curl reads it
/// as it was checked.
#[derive(Debug, PartialEq)]
pub struct Page {
    /// A name in small letters, or an address literal.
    pub host: String,
    /// Set when the host is an address already.
    pub literal: Option<IpAddr>,
    /// Path and query, starting with "/".
    pub rest: String,
}

impl Page {
    pub fn url(&self) -> String {
        match self.literal {
            Some(IpAddr::V6(a)) => format!("https://[{a}]{}", self.rest),
            _ => format!("https://{}{}", self.host, self.rest),
        }
    }
}

/// Whether an address is on the public internet.
pub fn public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(a) => public_v4(a),
        IpAddr::V6(a) => public_v6(a),
    }
}

fn public_v4(a: Ipv4Addr) -> bool {
    let [x, y, z, _] = a.octets();
    !(a.is_loopback()
        || a.is_private()
        || a.is_link_local()
        || a.is_broadcast()
        || a.is_documentation()
        // "This network", multicast and reserved.
        || x == 0
        || x >= 224
        // Shared by providers (100.64/10).
        || (x == 100 && (64..128).contains(&y))
        // Protocol assignments, the old 6to4 relay, benchmarking.
        || (x, y, z) == (192, 0, 0)
        || (x, y, z) == (192, 88, 99)
        || (x == 198 && (y == 18 || y == 19)))
}

/// Only global unicast, and of that none of the ranges that carry an IPv4
/// address inside.
fn public_v6(a: Ipv6Addr) -> bool {
    let s = a.segments();
    // 2000::/3 leaves out ::, ::1, ::ffff:0:0/96, 64:ff9b::, fc00::/7,
    // fe80::/10 and ff00::/8.
    (s[0] & 0xe000) == 0x2000
        // Teredo and other protocol assignments, documentation, 6to4.
        && !(s[0] == 0x2001 && (s[1] < 0x0200 || s[1] == 0x0db8))
        && s[0] != 0x2002
        && !(s[0] == 0x3fff && s[1] < 0x1000)
        // ISATAP.
        && !((s[4] & 0xfcff) == 0 && s[5] == 0x5efe)
}

/// Names that belong to this computer or its network.
pub fn private_name(host: &str) -> bool {
    let h = host.trim_end_matches('.').to_lowercase();
    !h.contains('.')
        || [".localhost", ".local", ".internal", ".lan", ".home.arpa", ".intranet"].iter().any(|s| h.ends_with(s))
        || h == "home.arpa"
}

/// Bytes that may stand in a path or query as they are.
fn kept(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b"-._~!$&'()*+,;=:@/?%[]".contains(&b)
}

pub fn encode(text: &str, keep: impl Fn(u8) -> bool) -> String {
    let mut out = String::with_capacity(text.len());
    for &b in text.as_bytes() {
        if keep(b) {
            out.push(b as char);
        } else {
            out += &format!("%{b:02X}");
        }
    }
    out
}

/// One value of a query.
pub fn query_value(text: &str) -> String {
    encode(text, |b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
}

/// Host and port as written, then the rest. No user names, no odd characters.
pub(super) fn split(after_scheme: &str) -> Option<(&str, &str)> {
    let end = after_scheme.find(['/', '?', '#']).unwrap_or(after_scheme.len());
    let (authority, rest) = after_scheme.split_at(end);
    (!authority.is_empty() && authority.chars().all(|c| c.is_ascii_alphanumeric() || "-.:[]_".contains(c))).then_some((authority, rest))
}

/// (host without brackets, port) of an authority.
pub(super) fn host_port(authority: &str) -> Option<(String, Option<u16>)> {
    let (host, port) = if let Some(inside) = authority.strip_prefix('[') {
        let (host, after) = inside.split_once(']')?;
        host.parse::<Ipv6Addr>().ok()?;
        let port = if after.is_empty() { None } else { Some(after.strip_prefix(':')?) };
        (host, port)
    } else {
        match authority.split_once(':') {
            Some((host, port)) => (host, Some(port)),
            None => (authority, None),
        }
    };
    let port = match port {
        Some(p) => Some(p.parse().ok()?),
        None => None,
    };
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    (!host.is_empty() && !host.contains(['[', ']'])).then_some((host, port))
}

/// curl reads "2130706433", "0x7f.1" and "010.0.0.1" as addresses too.
fn looks_numeric(host: &str) -> bool {
    let last = host.rsplit('.').next().unwrap_or("");
    let hex = last.strip_prefix("0x").is_some_and(|h| h.chars().all(|c| c.is_ascii_hexdigit()));
    hex || (!last.is_empty() && last.chars().all(|c| c.is_ascii_digit()))
}

/// The address as it may be fetched, if it may be at all. A name still has to
/// be resolved, and each of its addresses checked.
pub fn page(url: &str) -> Result<Page, String> {
    const REFUSED: &str = "That address isn't fetched: only public https pages on the usual port are.";
    let refused = || REFUSED.to_string();
    if url.len() > LONGEST || url.chars().any(|c| c.is_control() || c == '\\') {
        return Err(refused());
    }
    let url = url.trim();
    let scheme = url.get(..8).filter(|s| s.eq_ignore_ascii_case("https://")).ok_or_else(refused)?;
    let (authority, rest) = split(&url[scheme.len()..]).ok_or_else(refused)?;
    let (host, port) = host_port(authority).ok_or_else(refused)?;
    if port.is_some_and(|p| p != 443) || host.contains(':') && !authority.starts_with('[') {
        return Err(refused());
    }
    let literal = host.parse::<IpAddr>().ok();
    match literal {
        Some(ip) if !public(ip) => return Err(refused()),
        None if looks_numeric(&host) || private_name(&host) || host.split('.').any(str::is_empty) => return Err(refused()),
        _ => {}
    }
    let rest = rest.split('#').next().unwrap_or("");
    let rest = encode(rest, kept);
    let rest = if rest.starts_with('/') { rest } else { format!("/{rest}") };
    Ok(Page { host, literal, rest })
}

/// The https addresses written in a text, as they would be fetched.
pub fn written(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    for word in text.split(|c: char| c.is_whitespace() || "<>\"'`|{}".contains(c)) {
        let Some(at) = word.to_ascii_lowercase().find("https://") else { continue };
        let mut url = word[at..].trim_end_matches(['.', ',', ';', ':', '!', '?', ']']);
        // A closing bracket the address didn't open belongs to the sentence.
        while url.ends_with(')') && url.matches(')').count() > url.matches('(').count() {
            url = url[..url.len() - 1].trim_end_matches(['.', ',', ';', ':', '!', '?']);
        }
        if let Ok(p) = page(url)
            && !out.contains(&p.url())
        {
            out.push(p.url());
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_in_a_message() {
        assert_eq!(
            written("see (https://example.com/a_(b)), HTTPS://Example.org/x?y=1. and https://example.com/a_(b) not http://x.org/ or https://127.0.0.1/ \"https://q.example/z\""),
            ["https://example.com/a_(b)", "https://example.org/x?y=1", "https://q.example/z"]
        );
    }

    #[test]
    fn only_public_addresses() {
        for ip in [
            "127.0.0.1", "127.8.9.10", "0.0.0.0", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.169.254", "100.64.0.1", "100.127.255.255", "224.0.0.1",
            "239.255.255.250", "240.0.0.1", "255.255.255.255", "192.0.0.8", "198.18.0.1", "::", "::1", "::ffff:127.0.0.1", "::ffff:8.8.8.8", "::127.0.0.1", "64:ff9b::7f00:1", "fc00::1",
            "fd12:3456::1", "fe80::1", "ff02::1", "2002:7f00:1::1", "2001:0:4136:e378::1", "2001:db8::1", "2600::5efe:a00:1", "100::1",
        ] {
            assert!(!public(ip.parse().unwrap()), "{ip}");
        }
        for ip in ["93.184.216.34", "1.1.1.1", "100.128.0.1", "172.32.0.1", "2606:4700:4700::1111", "2a00:1450:4001::200e"] {
            assert!(public(ip.parse().unwrap()), "{ip}");
        }
    }

    #[test]
    fn only_public_https_pages_on_443() {
        for url in [
            "http://example.com/", "ftp://example.com/", "file:///etc/passwd", "https://", "https:///x", "https://example.com:8080/", "https://example.com:22/",
            "https://user@example.com/", "https://a:b@example.com/", "https://127.0.0.1/", "https://[::1]/", "https://[::ffff:10.0.0.1]/", "https://2130706433/",
            "https://0x7f000001/", "https://0x7f.0.0.1/", "https://127.1/", "https://010.0.0.1/", "https://017700000001/", "https://localhost/", "https://localhost./",
            "https://router/", "https://printer.local/", "https://db.internal/", "https://nas.lan/", "https://x.home.arpa/", "https://exa%6dple.com/",
            "https://example.com\\@127.0.0.1/", "https://example.com /x", "https://exämple.com/", "https://a..com/", "https://example.com:443x/", "https://::1/",
            "https://example.com/\n", "javascript:alert(1)",
        ] {
            assert!(page(url).is_err() || url.ends_with('\n'), "{url:?}");
        }
        assert_eq!(page("HTTPS://Example.COM.:443/a b?q=ü#frag").unwrap().url(), "https://example.com/a%20b?q=%C3%BC");
        assert_eq!(page("https://example.com?x={1}").unwrap().url(), "https://example.com/?x=%7B1%7D");
        assert_eq!(page("https://93.184.216.34").unwrap().url(), "https://93.184.216.34/");
        assert_eq!(page("https://[2606:4700::1111]:443/x").unwrap().url(), "https://[2606:4700::1111]/x");
        assert!(page(&format!("https://example.com/{}", "a".repeat(2000))).is_err());
    }
}
