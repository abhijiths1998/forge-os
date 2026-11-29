//! Online sources: Wallhaven, NASA APOD, Unsplash and Pexels.
//!
//! Searches are cached for 10 minutes (~/.cache/forge/wallpapers/search-*),
//! calls to one source are spaced out (Wallhaven allows 45 a minute), and
//! every request says who it is ("ForgeOS-Wallpapers/<version>"). Result
//! thumbnails are fetched here too, so the app never touches the network.
//! A download goes to ~/.local/share/forge/wallpapers/<source>-<id>.<ext>,
//! with <file>.json beside it: the source, title, author, page and licence.
//!
//! Wallhaven is SFW only unless the user has added their own API key and
//! opted in; NASA uses DEMO_KEY without one; Unsplash and Pexels need the
//! user's keys (wallpapers.toml, kept at mode 600, never logged).

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use forge_ipc::OnlineItem;
use serde_json::Value;

use crate::{Settings, downloads_dir, write_atomic};

pub const SOURCES: [&str; 4] = ["wallhaven", "nasa", "unsplash", "pexels"];
const CACHE_FOR: Duration = Duration::from_secs(600);

fn agent() -> ureq::Agent {
    ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_secs(25)))
        .user_agent(format!("ForgeOS-Wallpapers/{}", env!("CARGO_PKG_VERSION")))
        .build()
        .into()
}

fn cache_dir() -> PathBuf {
    forge_palette::cache_dir()
}

fn hash(text: &str) -> String {
    format!("{:016x}", text.bytes().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ b as u64).wrapping_mul(0x0100_0000_01b3)))
}

/// Waits until `gap` has passed since this source's last call (across
/// processes: the time is a file's date).
fn space_out(source: &str, gap: Duration) {
    let stamp = cache_dir().join(format!("last-{source}"));
    if let Ok(t) = std::fs::metadata(&stamp).and_then(|m| m.modified()) {
        if let Ok(since) = SystemTime::now().duration_since(t) {
            if since < gap {
                std::thread::sleep(gap - since);
            }
        }
    }
    let _ = std::fs::create_dir_all(cache_dir());
    let _ = std::fs::write(&stamp, b"");
}

/// A JSON GET with an optional Authorization header.
fn get_json(source: &str, url: &str, auth: Option<&str>) -> Result<Value, String> {
    space_out(source, if source == "wallhaven" { Duration::from_millis(1400) } else { Duration::from_millis(500) });
    let mut req = agent().get(url);
    if let Some(a) = auth {
        req = req.header("Authorization", a);
    }
    let mut resp = req.call().map_err(|e| format!("{source}: {}", redact(&e.to_string())))?;
    let text = resp.body_mut().read_to_string().map_err(|e| format!("{source}: {e}"))?;
    serde_json::from_str(&text).map_err(|e| format!("{source}: {e}"))
}

/// Error messages can carry the URL, and the URL a key: the key goes.
fn redact(text: &str) -> String {
    let mut out = text.to_string();
    for k in ["apikey=", "api_key="] {
        while let Some(i) = out.find(k) {
            let end = out[i..].find(['&', ' ', '"', ')']).map(|e| i + e).unwrap_or(out.len());
            out.replace_range(i..end, &format!("{k}…"));
            if out[i..].starts_with(&format!("{k}…")) {
                break;
            }
        }
    }
    out
}

fn enc(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => (b as char).to_string(),
            b' ' => "+".into(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

fn s(v: &Value, path: &str) -> String {
    v.pointer(path).and_then(|x| x.as_str().map(str::to_string).or_else(|| x.as_u64().map(|n| n.to_string()))).unwrap_or_default()
}

/// What a search asks for.
#[derive(Debug, Clone, Default)]
pub struct Query {
    pub text: String,
    /// Wallhaven: the Anime category only.
    pub anime: bool,
    pub page: u32,
    /// The smallest size worth showing ("1920x1080").
    pub at_least: Option<String>,
}

/// One page of results (cached for 10 minutes), with thumbnails fetched.
pub fn search(source: &str, q: &Query) -> Result<Vec<OnlineItem>, String> {
    let settings = Settings::load();
    let key = hash(&format!("{source}|{}|{}|{}|{:?}", q.text, q.anime, q.page, q.at_least));
    let cached = cache_dir().join(format!("search-{key}.json"));
    let fresh = std::fs::metadata(&cached).and_then(|m| m.modified()).ok().and_then(|t| SystemTime::now().duration_since(t).ok()).is_some_and(|age| age < CACHE_FOR);
    let mut items: Vec<OnlineItem> = match fresh.then(|| std::fs::read_to_string(&cached).ok()).flatten().and_then(|t| serde_json::from_str(&t).ok()) {
        Some(items) => items,
        None => {
            let items = match source {
                "wallhaven" => wallhaven(q, &settings)?,
                "nasa" => nasa(q, &settings)?,
                "unsplash" => unsplash(q, &settings)?,
                "pexels" => pexels(q, &settings)?,
                other => return Err(format!("no source called {other} ({})", SOURCES.join(", "))),
            };
            let _ = write_atomic(&cached, serde_json::to_string(&items).unwrap_or_default().as_bytes());
            items
        }
    };
    fetch_thumbnails(&mut items);
    Ok(items)
}

/// Thumbnails into the cache, a few at a time.
fn fetch_thumbnails(items: &mut [OnlineItem]) {
    std::thread::scope(|scope| {
        for chunk in items.chunks_mut(4) {
            scope.spawn(move || {
                for it in chunk {
                    if it.thumb_url.is_empty() {
                        continue;
                    }
                    let file = cache_dir().join(format!("online-{}.img", hash(&it.thumb_url)));
                    if !file.is_file() {
                        let Ok(mut resp) = agent().get(&it.thumb_url).call() else { continue };
                        let Ok(bytes) = resp.body_mut().with_config().limit(8 << 20).read_to_vec() else { continue };
                        if write_atomic(&file, &bytes).is_err() {
                            continue;
                        }
                    }
                    it.thumbnail = Some(file.display().to_string());
                }
            });
        }
    });
}

fn wallhaven(q: &Query, settings: &Settings) -> Result<Vec<OnlineItem>, String> {
    let key = settings.keys.wallhaven.as_deref().filter(|k| !k.is_empty());
    // Sketchy/NSFW only with the user's own key and their say-so.
    let purity = if key.is_some() && settings.wallhaven_nsfw { "110" } else { "100" };
    let categories = if q.anime { "010" } else { "111" };
    let sorting = if q.text.is_empty() { "toplist" } else { "relevance" };
    let mut url = format!(
        "https://wallhaven.cc/api/v1/search?q={}&categories={categories}&purity={purity}&sorting={sorting}&ratios=landscape&page={}",
        enc(&q.text),
        q.page.max(1)
    );
    if let Some(a) = &q.at_least {
        url.push_str(&format!("&atleast={}", enc(a)));
    }
    if let Some(k) = key {
        url.push_str(&format!("&apikey={}", enc(k)));
    }
    let v = get_json("wallhaven", &url, None)?;
    Ok(v["data"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|w| {
                    let (width, height) = s(w, "/resolution").split_once('x').map(|(a, b)| (a.parse().unwrap_or(0), b.parse().unwrap_or(0))).unwrap_or((0, 0));
                    OnlineItem {
                        source: "wallhaven".into(),
                        id: s(w, "/id"),
                        title: format!("Wallhaven {}", s(w, "/id")),
                        thumb_url: s(w, "/thumbs/large"),
                        full_url: s(w, "/path"),
                        page_url: s(w, "/short_url"),
                        author: String::new(),
                        author_url: String::new(),
                        licence: "As on Wallhaven (see the page)".into(),
                        width,
                        height,
                        thumbnail: None,
                    }
                })
                .collect()
        })
        .unwrap_or_default())
}

/// NASA's picture of the day: a page is 12 days, newest first; videos are
/// left out.
fn nasa(q: &Query, settings: &Settings) -> Result<Vec<OnlineItem>, String> {
    let key = settings.keys.nasa.as_deref().filter(|k| !k.is_empty()).unwrap_or("DEMO_KEY");
    let days = |n: u64| civil_date(SystemTime::now() - Duration::from_secs(86_400 * n));
    let page = q.page.max(1) as u64;
    let (end, start) = (days((page - 1) * 12), days(page * 12 - 1));
    let url = format!("https://api.nasa.gov/planetary/apod?api_key={}&start_date={start}&end_date={end}&thumbs=true", enc(key));
    let v = get_json("nasa", &url, None)?;
    let mut out: Vec<OnlineItem> = v
        .as_array()
        .map(|a| {
            a.iter()
                .filter(|d| s(d, "/media_type") == "image")
                .map(|d| {
                    let full = Some(s(d, "/hdurl")).filter(|u| !u.is_empty()).unwrap_or_else(|| s(d, "/url"));
                    let author = s(d, "/copyright").trim().replace('\n', " ");
                    OnlineItem {
                        source: "nasa".into(),
                        id: s(d, "/date"),
                        title: s(d, "/title"),
                        thumb_url: s(d, "/url"),
                        full_url: full,
                        page_url: format!("https://apod.nasa.gov/apod/ap{}.html", s(d, "/date").replace('-', "").get(2..).unwrap_or("")),
                        licence: if author.is_empty() { "Public domain (NASA)".into() } else { format!("© {author}") },
                        author: if author.is_empty() { "NASA".into() } else { author },
                        author_url: String::new(),
                        width: 0,
                        height: 0,
                        thumbnail: None,
                    }
                })
                .collect()
        })
        .unwrap_or_default();
    out.reverse();
    Ok(out)
}

/// "YYYY-MM-DD" in UTC.
fn civil_date(t: SystemTime) -> String {
    let days = t.duration_since(SystemTime::UNIX_EPOCH).map(|d| d.as_secs() / 86_400).unwrap_or(0) as i64;
    // Howard Hinnant's days-to-civil.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + if m <= 2 { 1 } else { 0 };
    format!("{y:04}-{m:02}-{d:02}")
}

fn need_key<'a>(k: &'a Option<String>, source: &str) -> Result<&'a str, String> {
    k.as_deref().filter(|k| !k.is_empty()).ok_or(format!("{source} needs your API key (Forge Themes → Wallpapers → Online → Keys)"))
}

fn unsplash(q: &Query, settings: &Settings) -> Result<Vec<OnlineItem>, String> {
    let key = need_key(&settings.keys.unsplash, "Unsplash")?;
    let page = q.page.max(1);
    let url = if q.text.is_empty() {
        format!("https://api.unsplash.com/photos?order_by=popular&per_page=24&page={page}")
    } else {
        format!("https://api.unsplash.com/search/photos?query={}&orientation=landscape&per_page=24&page={page}", enc(&q.text))
    };
    let v = get_json("unsplash", &url, Some(&format!("Client-ID {key}")))?;
    let list = v.get("results").cloned().unwrap_or(v);
    Ok(list
        .as_array()
        .map(|a| {
            a.iter()
                .map(|p| OnlineItem {
                    source: "unsplash".into(),
                    id: s(p, "/id"),
                    title: Some(s(p, "/alt_description")).filter(|t| !t.is_empty()).unwrap_or_else(|| "Unsplash photo".into()),
                    thumb_url: s(p, "/urls/small"),
                    // The terms: use their URLs, and tell them about downloads.
                    full_url: s(p, "/urls/full"),
                    page_url: s(p, "/links/html"),
                    author: s(p, "/user/name"),
                    author_url: s(p, "/user/links/html"),
                    licence: format!("Unsplash License; photo by {} on Unsplash|{}", s(p, "/user/name"), s(p, "/links/download_location")),
                    width: p["width"].as_u64().unwrap_or(0) as u32,
                    height: p["height"].as_u64().unwrap_or(0) as u32,
                    thumbnail: None,
                })
                .collect()
        })
        .unwrap_or_default())
}

fn pexels(q: &Query, settings: &Settings) -> Result<Vec<OnlineItem>, String> {
    let key = need_key(&settings.keys.pexels, "Pexels")?;
    let page = q.page.max(1);
    let url = if q.text.is_empty() {
        format!("https://api.pexels.com/v1/curated?per_page=24&page={page}")
    } else {
        format!("https://api.pexels.com/v1/search?query={}&orientation=landscape&per_page=24&page={page}", enc(&q.text))
    };
    let v = get_json("pexels", &url, Some(key))?;
    Ok(v["photos"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|p| OnlineItem {
                    source: "pexels".into(),
                    id: s(p, "/id"),
                    title: Some(s(p, "/alt")).filter(|t| !t.is_empty()).unwrap_or_else(|| "Pexels photo".into()),
                    thumb_url: s(p, "/src/medium"),
                    full_url: s(p, "/src/original"),
                    page_url: s(p, "/url"),
                    author: s(p, "/photographer"),
                    author_url: s(p, "/photographer_url"),
                    licence: format!("Pexels License; photo by {} on Pexels", s(p, "/photographer")),
                    width: p["width"].as_u64().unwrap_or(0) as u32,
                    height: p["height"].as_u64().unwrap_or(0) as u32,
                    thumbnail: None,
                })
                .collect()
        })
        .unwrap_or_default())
}

fn folder_size(dir: &Path) -> u64 {
    std::fs::read_dir(dir).map(|r| r.flatten().filter_map(|e| e.metadata().ok()).map(|m| m.len()).sum()).unwrap_or(0)
}

/// Downloads a result, with its credit in a .json beside it; the file.
pub fn download(item: &OnlineItem) -> Result<PathBuf, String> {
    let dir = downloads_dir();
    let cap = Settings::load().download_cap_mb.max(1) << 20;
    if folder_size(&dir) >= cap {
        return Err(format!("downloads are over the {} MB limit (wallpapers.toml download_cap_mb)", cap >> 20));
    }
    let ext = item.full_url.rsplit('.').next().filter(|e| ["jpg", "jpeg", "png", "webp"].contains(&e.to_ascii_lowercase().as_str())).unwrap_or("jpg");
    let safe_id: String = item.id.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').collect();
    let file = dir.join(format!("{}-{safe_id}.{}", item.source, ext.to_ascii_lowercase()));
    if !file.is_file() {
        let mut resp = agent().get(&item.full_url).call().map_err(|e| format!("{}: {e}", item.source))?;
        let bytes = resp.body_mut().with_config().limit(80 << 20).read_to_vec().map_err(|e| format!("{}: {e}", item.source))?;
        write_atomic(&file, &bytes)?;
        // Unsplash asks to be told about each download.
        if item.source == "unsplash" {
            if let (Some(loc), Some(key)) = (item.licence.split_once('|').map(|(_, l)| l.to_string()), Settings::load().keys.unsplash) {
                let _ = agent().get(&loc).header("Authorization", &format!("Client-ID {key}")).call();
            }
        }
    }
    let mut credit = serde_json::to_value(item).map_err(|e| e.to_string())?;
    credit["licence"] = Value::String(item.licence.split('|').next().unwrap_or("").to_string());
    credit.as_object_mut().map(|o| o.remove("thumbnail"));
    write_atomic(&PathBuf::from(format!("{}.json", file.display())), serde_json::to_string_pretty(&credit).unwrap_or_default().as_bytes())?;
    Ok(file)
}

/// A result from a recent search, by source and id (for `forgectl
/// wallpaper download SOURCE ID`).
pub fn find_cached(source: &str, id: &str) -> Option<OnlineItem> {
    std::fs::read_dir(cache_dir()).ok()?.flatten().filter(|e| e.file_name().to_string_lossy().starts_with("search-")).find_map(|e| {
        let items: Vec<OnlineItem> = serde_json::from_str(&std::fs::read_to_string(e.path()).ok()?).ok()?;
        items.into_iter().find(|i| i.source == source && i.id == id)
    })
}

/// The credit saved beside a downloaded file.
pub fn credit(file: &Path) -> Option<OnlineItem> {
    serde_json::from_str(&std::fs::read_to_string(format!("{}.json", file.display())).ok()?).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates() {
        assert_eq!(civil_date(SystemTime::UNIX_EPOCH), "1970-01-01");
        assert_eq!(civil_date(SystemTime::UNIX_EPOCH + Duration::from_secs(86_400 * 20_786)), "2026-11-29");
    }

    #[test]
    fn keys_never_show() {
        assert_eq!(redact("GET https://x/search?q=a&apikey=SECRET&page=1: 401"), "GET https://x/search?q=a&apikey=…&page=1: 401");
        assert_eq!(redact("https://api.nasa.gov/apod?api_key=ABC"), "https://api.nasa.gov/apod?api_key=…");
    }

    #[test]
    fn encoding() {
        assert_eq!(enc("night city & rain"), "night+city+%26+rain");
    }

    #[test]
    fn parses_saved_responses() {
        // Shapes as the APIs send them (cut down).
        let wh: Value = serde_json::from_str(r#"{"data":[{"id":"abc123","short_url":"https://whvn.cc/abc123","path":"https://w.wallhaven.cc/full/ab/wallhaven-abc123.jpg","thumbs":{"large":"https://th.wallhaven.cc/lg/ab/abc123.jpg"},"resolution":"3840x2160"}]}"#).unwrap();
        let w = &wh["data"][0];
        assert_eq!(s(w, "/thumbs/large"), "https://th.wallhaven.cc/lg/ab/abc123.jpg");
        assert_eq!(s(w, "/resolution"), "3840x2160");
        let px: Value = serde_json::from_str(r#"{"photos":[{"id":2014422,"photographer":"Joey","src":{"original":"https://images.pexels.com/photos/2014422/a.jpeg"}}]}"#).unwrap();
        assert_eq!(s(&px["photos"][0], "/id"), "2014422");
    }
}
