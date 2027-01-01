//! The only part of Striker that goes online, and only when web search is on
//! (apps/striker/docs/WEBSEARCH.md). Requests are made by curl: no shell, no
//! cookies, no referrer, no proxy, no redirects it follows by itself, and the
//! addresses on its input line, never among its arguments.

pub mod address;
pub mod builtin;
pub mod page;

use std::{
    io::{Read, Write},
    net::{IpAddr, ToSocketAddrs},
    process::{Child, Command, Stdio},
    sync::mpsc,
    time::{Duration, Instant},
};

use serde_json::Value;

/// Plain, and says nothing about the user or this desktop.
const AGENT: &str = "Mozilla/5.0 (X11; Linux x86_64)";
const MOST: usize = 2 << 20;
const SECONDS: u64 = 15;
const REDIRECTS: usize = 3;
pub const RESULTS: usize = 8;
/// Where "look for one on this computer" looks, and only there.
pub const PORTS: [u16; 2] = [8080, 8888];
const BRAVE: &str = "https://api.search.brave.com/res/v1/web/search";
const STOPPED: &str = "Stopped.";
/// Starts curl's last words, which say how it went.
const MARK: &str = "\u{1}went";

pub type Stop<'a> = &'a dyn Fn() -> bool;

/// One result.
#[derive(Debug, Clone, PartialEq)]
pub struct Hit {
    pub title: String,
    pub url: String,
    pub text: String,
}

#[derive(Debug, PartialEq)]
pub struct Searched {
    pub hits: Vec<Hit>,
    /// Which engines answered, where the server says.
    pub engines: Vec<String>,
    /// Those that didn't, each with why.
    pub refused: Vec<(String, String)>,
}

#[derive(Debug)]
pub struct Opened {
    /// Where it was in the end, after redirects.
    pub url: String,
    pub title: String,
    pub text: String,
}

/// Where requests go. The release build has one way: the real one.
#[derive(Default, Clone)]
pub struct Net {
    #[cfg(debug_assertions)]
    pub test: Option<TestNet>,
}

/// For tests only, and not in a release build at all: made-up names, and a
/// local server that stands for every public address. All the checks run as
/// they always do; only the last hop goes to the local server.
#[cfg(debug_assertions)]
#[derive(Clone)]
pub struct TestNet {
    pub names: Vec<(String, Vec<IpAddr>)>,
    pub server: std::net::SocketAddr,
    /// Looked at in place of `PORTS`.
    pub ports: Vec<u16>,
    /// What each request would have pinned, as curl's `--resolve` has it.
    pub pins: std::sync::Arc<std::sync::Mutex<Vec<String>>>,
}

struct Request {
    url: String,
    /// "=https", or for the user's server on this computer "=http".
    proto: &'static str,
    /// A socket file to go through instead of a network.
    socket: Option<String>,
    resolve: Option<String>,
    headers: Vec<String>,
}

#[derive(Debug)]
struct Response {
    status: u16,
    kind: String,
    redirect: String,
    body: Vec<u8>,
}

#[derive(Debug, PartialEq)]
enum Trouble {
    Stopped,
    Unreachable,
    Slow,
    TooBig,
    Certificate,
    NoCurl,
    Other,
}

impl Trouble {
    fn words(&self, who: &str) -> String {
        match self {
            Trouble::Stopped => STOPPED.into(),
            Trouble::Unreachable => format!("{who} can't be reached."),
            Trouble::Slow => format!("{who} took more than {SECONDS} seconds."),
            Trouble::TooBig => format!("{who} sent more than {} MB, so it wasn't read.", MOST >> 20),
            Trouble::Certificate => format!("{who} has no certificate that can be trusted."),
            Trouble::NoCurl => "curl isn't installed, so nothing can be fetched.".into(),
            Trouble::Other => format!("The request to {who} failed."),
        }
    }
}

/// curl's arguments: the same for every request, whatever is asked. `-q` is
/// first, so that no curlrc is read.
fn arguments(proto: &str) -> Vec<String> {
    let mut a: Vec<String> = ["-q", "--silent", "--globoff", "--noproxy", "*", "--connect-timeout", "10"].map(String::from).to_vec();
    a.extend(["--max-time".into(), SECONDS.to_string(), "--max-filesize".into(), MOST.to_string(), "--proto".into(), proto.into()]);
    a.extend(["--user-agent".into(), AGENT.into(), "--write-out".into(), format!("%{{stderr}}\\n{MARK}\\n%{{http_code}}\\n%{{redirect_url}}\\n%{{content_type}}"), "--config".into(), "-".into()]);
    a
}

/// What goes on curl's input: the address, where to connect, and headers (a
/// key among them). None of it may break out of its quotes.
fn config(request: &Request) -> Option<String> {
    let line = |name: &str, value: &str| (!value.chars().any(|c| c == '"' || c == '\\' || c.is_control())).then(|| format!("{name} = \"{value}\"\n"));
    let mut out = line("url", &request.url)?;
    if let Some(s) = &request.socket {
        out += &line("unix-socket", s)?;
    }
    if let Some(r) = &request.resolve {
        out += &line("resolve", r)?;
    }
    for h in &request.headers {
        out += &line("header", h)?;
    }
    Some(out)
}

struct Running(Child);

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn drain(from: impl Read + Send + 'static, most: usize) -> mpsc::Receiver<Vec<u8>> {
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let mut data = Vec::new();
        let _ = from.take(most as u64).read_to_end(&mut data);
        let _ = tx.send(data);
    });
    rx
}

fn curl(request: &Request, stop: Stop) -> Result<Response, Trouble> {
    if stop() {
        return Err(Trouble::Stopped);
    }
    let input = config(request).ok_or(Trouble::Other)?;
    let child = Command::new("curl").args(arguments(request.proto)).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn();
    let mut child = Running(child.map_err(|_| Trouble::NoCurl)?);
    child.0.stdin.take().ok_or(Trouble::Other)?.write_all(input.as_bytes()).map_err(|_| Trouble::Other)?;
    // One byte over, to tell a body that is too long from one that just fits.
    let body = drain(child.0.stdout.take().ok_or(Trouble::Other)?, MOST + 1);
    let said = drain(child.0.stderr.take().ok_or(Trouble::Other)?, 8192);
    let end = Instant::now() + Duration::from_secs(SECONDS + 2);
    let body = loop {
        match body.recv_timeout(Duration::from_millis(50)) {
            Ok(b) => break b,
            Err(_) if stop() => return Err(Trouble::Stopped),
            Err(_) if Instant::now() > end => return Err(Trouble::Slow),
            Err(mpsc::RecvTimeoutError::Disconnected) => return Err(Trouble::Other),
            Err(_) => {}
        }
    };
    if body.len() > MOST {
        return Err(Trouble::TooBig);
    }
    let code = child.0.wait().map_err(|_| Trouble::Other)?.code();
    match code {
        Some(0) => {}
        Some(6 | 7) => return Err(Trouble::Unreachable),
        Some(28) => return Err(Trouble::Slow),
        Some(63) => return Err(Trouble::TooBig),
        Some(35 | 51 | 60) => return Err(Trouble::Certificate),
        _ => return Err(Trouble::Other),
    }
    let said = said.recv_timeout(Duration::from_secs(2)).map_err(|_| Trouble::Other)?;
    let said = String::from_utf8_lossy(&said);
    let mut parts = said.rsplit_once(MARK).ok_or(Trouble::Other)?.1.trim_start_matches('\n').splitn(3, '\n');
    let status = parts.next().and_then(|s| s.parse().ok()).ok_or(Trouble::Other)?;
    let redirect = parts.next().unwrap_or("").to_string();
    let kind = parts.next().unwrap_or("").trim().to_lowercase();
    Ok(Response { status, kind, redirect, body })
}

/// The address of the user's own search server, as it will be used: http only
/// on this computer, https anywhere.
pub fn base(typed: &str) -> Result<String, String> {
    let bad = || "That isn't a server's address. It looks like http://127.0.0.1:8080 or https://search.example.org.".to_string();
    let typed = typed.trim().trim_end_matches('/');
    if typed.is_empty() || typed.len() > 300 || typed.chars().any(|c| c.is_control() || c.is_whitespace()) || typed.contains(['?', '#', '\\', '"', '@']) {
        return Err(bad());
    }
    let (scheme, after) = match typed.split_once("://") {
        Some((s, a)) => (Some(s.to_ascii_lowercase()), a),
        None => (None, typed),
    };
    let (authority, path) = address::split(after).ok_or_else(bad)?;
    let (host, port) = address::host_port(authority).ok_or_else(bad)?;
    let local = host == "localhost" || host.parse::<IpAddr>().is_ok_and(|ip| ip.is_loopback());
    let scheme = match scheme.as_deref() {
        None => if local { "http" } else { "https" },
        Some("https") => "https",
        Some("http") if local => "http",
        Some("http") => return Err("Without https, only a server on this computer is used. Start the address with https://.".into()),
        _ => return Err(bad()),
    };
    let host = if host.contains(':') { format!("[{host}]") } else { host };
    let port = port.map(|p| format!(":{p}")).unwrap_or_default();
    let path = address::encode(path, |b| b.is_ascii_alphanumeric() || b"-._~/%".contains(&b));
    Ok(format!("{scheme}://{host}{port}{path}"))
}

/// The first part of the user's language, "de" of "de_DE.UTF-8".
pub fn language() -> String {
    let set = ["LC_ALL", "LC_MESSAGES", "LANG"].iter().find_map(|v| std::env::var(v).ok().filter(|v| !v.is_empty()));
    language_of(set.as_deref().unwrap_or(""))
}

fn language_of(locale: &str) -> String {
    let code = locale.split(['_', '.', '@', '-']).next().unwrap_or("").to_ascii_lowercase();
    if (2..=3).contains(&code.len()) && code.bytes().all(|b| b.is_ascii_lowercase()) { code } else { "en".into() }
}

fn clip(text: &str, most: usize) -> String {
    text.chars().take(most).collect()
}

/// Words from a server, which may hold markup.
fn words(value: &Value, most: usize) -> String {
    clip(&page::tidy(&page::text(value.as_str().unwrap_or("")).1), most)
}

/// A result, if its address is one that could be opened. http is asked for
/// as https.
fn hit(title: &Value, url: &str, text: &Value) -> Option<Hit> {
    let url = match url.split_once("://") {
        Some((s, rest)) if s.eq_ignore_ascii_case("http") => format!("https://{rest}"),
        _ => url.to_string(),
    };
    let url = address::page(&url).ok()?.url();
    let title = words(title, 200);
    Some(Hit { title: if title.is_empty() { clip(&url, 200) } else { title }, url, text: words(text, 300) })
}

fn json(response: &Response) -> Option<Value> {
    serde_json::from_slice(&response.body).ok()
}

/// SearXNG's answer.
fn results_of(response: &Response, who: &str) -> Result<Searched, String> {
    let broken = || format!("{who} sent something that isn't search results.");
    let all = json(response).ok_or_else(broken)?;
    let list = all["results"].as_array().ok_or_else(broken)?;
    let (mut hits, mut engines) = (Vec::new(), Vec::new());
    for r in list {
        let Some(found) = hit(&r["title"], r["url"].as_str().unwrap_or(""), &r["content"]) else { continue };
        if hits.iter().any(|h: &Hit| h.url == found.url) {
            continue;
        }
        hits.push(found);
        let named = r["engines"].as_array().cloned().unwrap_or_else(|| vec![r["engine"].clone()]);
        for e in named.iter().filter_map(Value::as_str) {
            let e = clip(&page::tidy(e), 40);
            if !e.is_empty() && !engines.contains(&e) && engines.len() < 8 {
                engines.push(e);
            }
        }
        if hits.len() == RESULTS {
            break;
        }
    }
    let short = |v: &Value| clip(&page::tidy(v.as_str().unwrap_or("")), 40);
    let refused = all["unresponsive_engines"].as_array().into_iter().flatten().map(|e| (short(&e[0]), short(&e[1]))).filter(|e| !e.0.is_empty()).take(8).collect();
    Ok(Searched { hits, engines, refused })
}

/// Bytes of a page as text.
fn decoded(kind: &str, body: &[u8]) -> String {
    let start = String::from_utf8_lossy(&body[..body.len().min(1024)]).to_lowercase();
    let latin = |s: &str| ["charset=iso-8859-1", "charset=windows-1252", "charset=\"iso-8859-1", "charset=\"windows-1252"].iter().any(|c| s.contains(c));
    if latin(kind) || (!kind.contains("charset") && latin(&start)) {
        return body.iter().map(|&b| char::from(b)).collect();
    }
    String::from_utf8_lossy(body).into_owned()
}

impl Net {
    fn resolve(&self, host: &str, stop: Stop) -> Result<Vec<IpAddr>, Trouble> {
        #[cfg(debug_assertions)]
        if let Some(t) = &self.test {
            return Ok(t.names.iter().find(|n| n.0 == host).map(|n| n.1.clone()).unwrap_or_default());
        }
        let (tx, rx) = mpsc::channel();
        let name = host.to_string();
        std::thread::spawn(move || {
            let found = (name.as_str(), 443).to_socket_addrs().map(|a| a.map(|a| a.ip()).collect::<Vec<_>>()).unwrap_or_default();
            let _ = tx.send(found);
        });
        let end = Instant::now() + Duration::from_secs(SECONDS);
        loop {
            match rx.recv_timeout(Duration::from_millis(50)) {
                Ok(found) => return Ok(found),
                Err(_) if stop() => return Err(Trouble::Stopped),
                Err(_) if Instant::now() > end => return Err(Trouble::Slow),
                Err(mpsc::RecvTimeoutError::Disconnected) => return Err(Trouble::Other),
                Err(_) => {}
            }
        }
    }

    /// One request to a public https address: checked, resolved once, every
    /// address checked, and curl held to them.
    fn outward(&self, url: &str, who: &str, headers: Vec<String>, stop: Stop) -> Result<(address::Page, Response), String> {
        let page = address::page(url)?;
        let mut resolve = None;
        if page.literal.is_none() {
            let found = self.resolve(&page.host, stop).map_err(|t| t.words(who))?;
            if found.is_empty() {
                return Err(format!("{who} can't be found."));
            }
            if !found.iter().all(|ip| address::public(*ip)) {
                return Err("That address isn't fetched: it leads to this computer or its network.".into());
            }
            let list: Vec<String> = found.iter().take(8).map(|ip| if ip.is_ipv6() { format!("[{ip}]") } else { ip.to_string() }).collect();
            resolve = Some(format!("{}:443:{}", page.host, list.join(",")));
        }
        #[allow(unused_mut)]
        let mut request = Request { url: page.url(), proto: "=https", socket: None, resolve, headers };
        #[cfg(debug_assertions)]
        if let Some(t) = &self.test {
            t.pins.lock().unwrap_or_else(|e| e.into_inner()).extend(request.resolve.take());
            request.url = format!("http://{}{}", t.server, page.rest);
            request.proto = "=http";
            request.headers.push(format!("Host: {}", page.host));
        }
        #[allow(unused_mut)]
        let mut response = curl(&request, stop).map_err(|t| t.words(who))?;
        #[cfg(debug_assertions)]
        if let Some(t) = &self.test
            && let Some(rest) = response.redirect.strip_prefix(&format!("http://{}", t.server))
        {
            response.redirect = format!("https://{}{rest}", page.host);
        }
        Ok((page, response))
    }

    /// The user's SearXNG server: its /search path only, and no redirects.
    pub fn searx(&self, server: &str, query: &str, stop: Stop) -> Result<Searched, String> {
        let server = base(server)?;
        let who = format!("Your search server ({server})");
        let request = Request { url: format!("{server}/search?q={}&format=json", address::query_value(query)), proto: if server.starts_with("http:") { "=http" } else { "=https" }, socket: None, resolve: None, headers: Vec::new() };
        let response = curl(&request, stop).map_err(|t| match t {
            Trouble::Unreachable => format!("{who} can't be reached. Is it running?"),
            t => t.words(&who),
        })?;
        match response.status {
            200 => {}
            403 => return Err(format!("{who} answers 403: its JSON answers are turned off. Add json under search: formats: in its settings.yml.")),
            300..400 => return Err(format!("{who} answers with a redirect, which isn't followed. Give the address it leads to.")),
            n => return Err(format!("{who} answers {n}.")),
        }
        results_of(&response, &who)
    }

    /// The SearXNG Forge starts itself, over its socket file.
    pub fn builtin(&self, search: &builtin::Builtin, query: &str, stop: Stop) -> Result<Searched, String> {
        let who = "The built-in search";
        search.with(stop, |socket| {
            let request = builtin::request(socket, &format!("/search?q={}&format=json", address::query_value(query)));
            let response = curl(&request, stop).map_err(|t| t.words(who))?;
            if response.status != 200 {
                return Err(format!("{who} answers {}.", response.status));
            }
            results_of(&response, who)
        })
    }

    fn wikipedia_in(&self, language: &str, query: &str, stop: Stop) -> Result<Searched, String> {
        let site = format!("https://{language}.wikipedia.org");
        let url = format!("{site}/w/api.php?action=query&list=search&srsearch={}&srlimit={RESULTS}&format=json&utf8=1", address::query_value(query));
        let (_, response) = self.outward(&url, "Wikipedia", Vec::new(), stop)?;
        if response.status != 200 {
            return Err(format!("Wikipedia answers {}.", response.status));
        }
        let broken = || "Wikipedia sent something that isn't search results.".to_string();
        let all = json(&response).ok_or_else(broken)?;
        let list = all["query"]["search"].as_array().ok_or_else(broken)?;
        let hits = list.iter().filter_map(|r| {
            let name = r["title"].as_str()?.replace(' ', "_");
            let path = address::encode(&name, |b| b.is_ascii_alphanumeric() || b"-._~()',!:*/".contains(&b));
            hit(&r["title"], &format!("{site}/wiki/{path}"), &r["snippet"])
        });
        Ok(Searched { hits: hits.take(RESULTS).collect(), engines: Vec::new(), refused: Vec::new() })
    }

    /// Wikipedia in the user's language, and in English if that has nothing.
    pub fn wikipedia(&self, language: &str, query: &str, stop: Stop) -> Result<Searched, String> {
        let language = language_of(language);
        if language != "en" {
            match self.wikipedia_in(&language, query, stop) {
                Ok(s) if !s.hits.is_empty() => return Ok(s),
                _ if stop() => return Err(STOPPED.into()),
                _ => {}
            }
        }
        self.wikipedia_in("en", query, stop)
    }

    /// Brave Search with the user's key, sent on curl's input. No redirect is
    /// followed, so the key goes nowhere else.
    pub fn brave(&self, key: &str, query: &str, stop: Stop) -> Result<Searched, String> {
        let url = format!("{BRAVE}?q={}&count={RESULTS}", address::query_value(query));
        let (_, response) = self.outward(&url, "Brave Search", vec!["Accept: application/json".into(), format!("X-Subscription-Token: {key}")], stop)?;
        match response.status {
            200 => {}
            401 | 403 => return Err("Brave didn't accept the key.".into()),
            429 => return Err("Brave says that is too many searches for now.".into()),
            n => return Err(format!("Brave Search answers {n}.")),
        }
        let broken = || "Brave Search sent something that isn't search results.".to_string();
        let all = json(&response).ok_or_else(broken)?;
        // No "web" at all is its way of saying there is nothing.
        if all["type"] != "search" && all.get("web").is_none() {
            return Err(broken());
        }
        let list = all["web"]["results"].as_array().cloned().unwrap_or_default();
        let hits = list.iter().filter_map(|r| hit(&r["title"], r["url"].as_str().unwrap_or(""), &r["description"]));
        Ok(Searched { hits: hits.take(RESULTS).collect(), engines: Vec::new(), refused: Vec::new() })
    }

    /// A page as text. Each redirect is a new address, checked like the first.
    pub fn read(&self, url: &str, stop: Stop) -> Result<Opened, String> {
        let mut url = url.to_string();
        for _ in 0..=REDIRECTS {
            let (page, response) = self.outward(&url, "The page", Vec::new(), stop)?;
            if matches!(response.status, 301 | 302 | 303 | 307 | 308) && !response.redirect.is_empty() {
                url = response.redirect;
                continue;
            }
            if response.status != 200 {
                return Err(format!("The page answers {}.", response.status));
            }
            let plain = response.kind.starts_with("text/");
            let html = response.kind.starts_with("text/html") || response.kind.starts_with("application/xhtml+xml");
            if !plain && !html {
                return Err("That is neither text nor a web page, so it wasn't read.".into());
            }
            if response.body.contains(&0) {
                return Err("The page isn't text that can be read.".into());
            }
            let body = decoded(&response.kind, &response.body);
            let (title, text) = if html { page::text(&body) } else { (String::new(), body.lines().map(page::tidy).collect::<Vec<_>>().join("\n")) };
            if text.trim().is_empty() {
                return Err("There is no text on the page.".into());
            }
            return Ok(Opened { url: page.url(), title, text });
        }
        Err("The page was sent on too many times.".into())
    }

    /// A SearXNG on this computer: asked without any words, so nothing is
    /// searched. It says "no query" (400), or 403 when JSON is off.
    pub fn look(&self, stop: Stop) -> Option<String> {
        #[allow(unused_mut)]
        let mut ports = PORTS.to_vec();
        #[cfg(debug_assertions)]
        if let Some(t) = &self.test {
            ports = t.ports.clone();
        }
        let mut closed = None;
        for port in ports {
            let server = format!("http://127.0.0.1:{port}");
            let request = Request { url: format!("{server}/search?format=json"), proto: "=http", socket: None, resolve: None, headers: Vec::new() };
            match curl(&request, stop) {
                Ok(r) if r.status == 200 && json(&r).is_some_and(|v| v["results"].is_array()) => return Some(server),
                Ok(r) if r.status == 400 && json(&r).is_some_and(|v| v["error"].is_string()) => return Some(server),
                Ok(r) if r.status == 403 => closed = closed.or(Some(server)),
                _ => {}
            }
        }
        closed
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn curl_is_held_to_what_was_checked_and_told_nothing_in_its_arguments() {
        let a = arguments("=https");
        assert_eq!(a[0], "-q");
        for pair in [["--noproxy", "*"], ["--proto", "=https"], ["--max-time", "15"], ["--max-filesize", "2097152"], ["--config", "-"], ["--user-agent", AGENT]] {
            assert!(a.windows(2).any(|w| w == pair), "{pair:?}");
        }
        assert!(a.contains(&"--globoff".to_string()));
        for never in ["--location", "-L", "--cookie", "--cookie-jar", "--referer", "--insecure", "-k", "--header"] {
            assert!(!a.iter().any(|x| x == never), "{never}");
        }
        assert!(!a.join(" ").contains("Forge") && !a.join(" ").contains("Striker"));
        let request = Request { url: "https://example.com/?q=a".into(), proto: "=https", socket: None, resolve: Some("example.com:443:93.184.216.34".into()), headers: vec!["X-Subscription-Token: abc".into()] };
        assert_eq!(config(&request).unwrap(), "url = \"https://example.com/?q=a\"\nresolve = \"example.com:443:93.184.216.34\"\nheader = \"X-Subscription-Token: abc\"\n");
        for bad in ["a\"b", "a\nproxy = \"x", "a\\"] {
            let request = Request { url: "https://example.com/".into(), proto: "=https", socket: None, resolve: None, headers: vec![bad.into()] };
            assert_eq!(config(&request), None, "{bad:?}");
        }
    }

    #[test]
    fn the_users_server_is_http_only_on_this_computer() {
        for (typed, used) in [
            ("127.0.0.1:8080", "http://127.0.0.1:8080"),
            ("http://localhost:8888/", "http://localhost:8888"),
            ("http://[::1]:8080", "http://[::1]:8080"),
            ("search.example.org", "https://search.example.org"),
            ("https://192.168.1.5:8443/searx/", "https://192.168.1.5:8443/searx"),
        ] {
            assert_eq!(base(typed).as_deref(), Ok(used), "{typed}");
        }
        for typed in ["", "http://192.168.1.5", "http://search.example.org", "ftp://x", "file:///etc", "http://127.0.0.1.example.org", "a b", "https://u@h", "https://h/?q=1", "https://h\"", "http://127.0.0.1:99999"] {
            assert!(base(typed).is_err(), "{typed}");
        }
    }

    #[test]
    fn the_language_of_the_locale() {
        for (locale, code) in [("de_DE.UTF-8", "de"), ("en_GB.UTF-8", "en"), ("C", "en"), ("POSIX", "en"), ("", "en"), ("te_IN", "te"), ("../x", "en")] {
            assert_eq!(language_of(locale), code, "{locale}");
        }
    }
}
