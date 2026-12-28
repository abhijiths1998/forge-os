//! MPRIS: show the playing player, else the most recently active one.

use std::{
    collections::HashMap,
    hash::{DefaultHasher, Hash, Hasher},
    path::Path,
    sync::Arc,
    time::Duration,
};

use forge_ipc::{Media, MediaAction};
use futures_util::StreamExt;
use zbus::{Connection, MatchRule, MessageStream, message::Type as MsgType, zvariant::OwnedValue};

use crate::{
    notifications::{clip, sandboxed},
    picture,
    state::Ctx,
    util::{Props, get_all, pget, runtime_forge_dir},
};

const ART_SIDE: u32 = 512;
const TEXT_CHARS: usize = 500;

const PREFIX: &str = "org.mpris.MediaPlayer2.";
const OBJ: &str = "/org/mpris/MediaPlayer2";
const PLAYER: &str = "org.mpris.MediaPlayer2.Player";

struct Candidate {
    name: String,
    playing: bool,
    paused: bool,
    last_active: u64,
    props: Props,
    identity: String,
}

async fn owner(c: &Connection, name: &str) -> Option<String> {
    let r = c.call_method(Some("org.freedesktop.DBus"), "/org/freedesktop/DBus", Some("org.freedesktop.DBus"), "GetNameOwner", &(name,)).await.ok()?;
    r.body().deserialize::<String>().ok()
}

async fn candidates(c: &Connection, recent: &HashMap<String, u64>) -> Vec<Candidate> {
    let names: Vec<String> = match c.call_method(Some("org.freedesktop.DBus"), "/org/freedesktop/DBus", Some("org.freedesktop.DBus"), "ListNames", &()).await {
        Ok(r) => r.body().deserialize().unwrap_or_default(),
        Err(_) => return vec![],
    };
    let mut out = Vec::new();
    for name in names.into_iter().filter(|n| n.starts_with(PREFIX)) {
        let Ok(props) = get_all(c, &name, OBJ, PLAYER).await else { continue };
        let identity = get_all(c, &name, OBJ, "org.mpris.MediaPlayer2")
            .await
            .ok()
            .and_then(|p| pget::<String>(&p, "Identity"))
            .unwrap_or_else(|| name.trim_start_matches(PREFIX).to_string());
        let status = pget::<String>(&props, "PlaybackStatus").unwrap_or_default();
        let last_active = match owner(c, &name).await {
            Some(o) => recent.get(&o).copied().unwrap_or(0),
            None => 0,
        };
        out.push(Candidate { playing: status == "Playing", paused: status == "Paused", last_active, props, identity, name });
    }
    out
}

fn pick(mut cands: Vec<Candidate>) -> Option<Candidate> {
    cands.sort_by_key(|c| (!c.playing, std::cmp::Reverse(c.last_active), !c.paused));
    cands.into_iter().next()
}

fn to_media(c: &Candidate) -> Media {
    let meta: HashMap<String, OwnedValue> = pget(&c.props, "Metadata").unwrap_or_default();
    Media {
        player: clip(c.identity.clone(), TEXT_CHARS),
        title: clip(pget::<String>(&meta, "xesam:title").unwrap_or_default(), TEXT_CHARS),
        artist: clip(pget::<Vec<String>>(&meta, "xesam:artist").map(|a| a.join(", ")).or_else(|| pget::<String>(&meta, "xesam:artist")).unwrap_or_default(), TEXT_CHARS),
        album: clip(pget::<String>(&meta, "xesam:album").unwrap_or_default(), TEXT_CHARS),
        art_url: pget::<String>(&meta, "mpris:artUrl").unwrap_or_default(),
        playing: c.playing,
        can_next: pget::<bool>(&c.props, "CanGoNext").unwrap_or(false),
        can_previous: pget::<bool>(&c.props, "CanGoPrevious").unwrap_or(false),
        // MPRIS counts in microseconds.
        position_ms: (pget::<i64>(&c.props, "Position").unwrap_or(0).max(0) / 1000) as u64,
        length_ms: (pget::<i64>(&meta, "mpris:length")
            .or_else(|| pget::<u64>(&meta, "mpris:length").and_then(|v| i64::try_from(v).ok()))
            .unwrap_or(0)
            .max(0)
            / 1000) as u64,
    }
}

/// The player's cover, as a copy of our own. A boxed player's paths are never
/// looked at, and nothing is fetched from the web: both have no cover.
async fn art(bus: &Connection, name: &str, url: String) -> String {
    let Some(path) = picture::local(&url) else { return String::new() };
    if sandboxed(bus, name).await.is_some() {
        return String::new();
    }
    tokio::task::spawn_blocking(move || copy_art(&path, &runtime_forge_dir())).await.unwrap_or_default()
}

/// `dir/art-<which>.png` for the file at `path`, as a `file:` URL, or nothing.
/// Made once for each state of the file.
fn copy_art(path: &Path, dir: &Path) -> String {
    let Ok(meta) = std::fs::metadata(path) else { return String::new() };
    let mut which = DefaultHasher::new();
    (path, meta.len(), meta.modified().ok()).hash(&mut which);
    let copy = dir.join(format!("art-{:016x}.png", which.finish()));
    if !copy.is_file() {
        let Some(png) = picture::from_file(path, ART_SIDE) else { return String::new() };
        if picture::save(&copy, &png).is_err() {
            return String::new();
        }
        // A few, so that one being read stays while the next arrives.
        picture::keep_newest(dir, "art-", 4);
    }
    format!("file://{}", copy.display())
}

pub async fn run(ctx: Arc<Ctx>) {
    let c = ctx.session.clone();
    let props_rule = MatchRule::builder()
        .msg_type(MsgType::Signal)
        .interface("org.freedesktop.DBus.Properties")
        .and_then(|b| b.member("PropertiesChanged"))
        .and_then(|b| b.path(OBJ))
        .map(|b| b.build());
    let owner_rule = MatchRule::builder()
        .msg_type(MsgType::Signal)
        .sender("org.freedesktop.DBus")
        .and_then(|b| b.interface("org.freedesktop.DBus"))
        .and_then(|b| b.member("NameOwnerChanged"))
        .and_then(|b| b.arg0ns("org.mpris.MediaPlayer2"))
        .map(|b| b.build());
    let (Ok(props_rule), Ok(owner_rule)) = (props_rule, owner_rule) else { return };
    let (Ok(mut props_s), Ok(mut owner_s)) = (
        MessageStream::for_match_rule(props_rule, &c, Some(64)).await,
        MessageStream::for_match_rule(owner_rule, &c, Some(16)).await,
    ) else {
        return;
    };
    let mut recent: HashMap<String, u64> = HashMap::new();
    let mut tick = 0u64;
    let mut first = true;
    loop {
        if !first {
            // A burst of signals (a track change sends several) settles first.
            // A stream that ends or errors means the bus is gone: stop, or
            // the select below would spin on it for ever.
            let msg = tokio::select! { m = props_s.next() => (m, true), m = owner_s.next() => (m, false) };
            let (Some(Ok(m)), is_props) = msg else { return };
            if is_props && let Some(s) = m.header().sender() {
                tick += 1;
                recent.insert(s.to_string(), tick);
            }
            loop {
                tokio::select! {
                    _ = tokio::time::sleep(Duration::from_millis(120)) => break,
                    m = props_s.next() => {
                        let Some(Ok(m)) = m else { return };
                        if let Some(s) = m.header().sender() {
                            tick += 1;
                            recent.insert(s.to_string(), tick);
                        }
                    }
                    m = owner_s.next() => {
                        let Some(Ok(_)) = m else { return };
                    }
                }
            }
        }
        first = false;
        let media = match pick(candidates(&c, &recent).await) {
            Some(player) => {
                let mut media = to_media(&player);
                media.art_url = art(&c, &player.name, media.art_url).await;
                Some(media)
            }
            None => None,
        };
        ctx.hub.set(|s| &mut s.media, media);
    }
}

impl Ctx {
    /// The player the panel is showing.
    async fn current_player(&self) -> Option<String> {
        let shown = self.hub.read(|s| s.media.as_ref().map(|m| m.player.clone()));
        let mut c = candidates(&self.session, &HashMap::new()).await;
        c.sort_by_key(|c| (!c.playing, Some(&c.identity) != shown.as_ref()));
        c.into_iter().next().map(|c| c.name)
    }

    pub async fn media(&self, action: MediaAction) -> Result<(), String> {
        let name = self.current_player().await.ok_or("no media player")?;
        let method = match action {
            MediaAction::PlayPause => "PlayPause",
            MediaAction::Next => "Next",
            MediaAction::Previous => "Previous",
            MediaAction::Stop => "Stop",
        };
        self.session.call_method(Some(name.as_str()), OBJ, Some(PLAYER), method, &()).await.map(|_| ()).map_err(|e| e.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn art_is_our_copy_of_a_real_picture() {
        let dir = std::env::temp_dir().join(format!("hearth-art-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let cover = dir.join("cover.png");
        std::fs::write(&cover, picture::from_pixels(2, 2, 8, 8, 4, &[9; 16], 256).unwrap()).unwrap();
        let url = copy_art(&cover, &dir);
        assert!(url.starts_with("file://") && url.contains("/art-"), "{url}");
        assert_eq!(copy_art(&cover, &dir), url);
        assert_eq!(copy_art(Path::new("/dev/zero"), &dir), "");
        std::fs::remove_dir_all(dir).unwrap();
    }
}
