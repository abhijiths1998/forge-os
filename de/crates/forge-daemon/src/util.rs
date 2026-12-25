//! Small helpers shared by the modules: D-Bus property access, debounced
//! signal watching, tool lookup and file paths.

use std::{
    collections::HashMap,
    future::Future,
    path::PathBuf,
    time::Duration,
};

use futures_util::StreamExt;
use zbus::{
    Connection, MatchRule, MessageStream,
    message::Type as MsgType,
    zvariant::{OwnedValue, Value},
};

pub type Props = HashMap<String, OwnedValue>;

const PROPS: &str = "org.freedesktop.DBus.Properties";

/// One property out of a property map, converted to `T`.
pub fn pget<T: TryFrom<OwnedValue>>(m: &Props, key: &str) -> Option<T> {
    m.get(key).and_then(|v| v.try_clone().ok()).and_then(|v| T::try_from(v).ok())
}

pub async fn get_all(conn: &Connection, dest: &str, path: &str, iface: &str) -> zbus::Result<Props> {
    let reply = conn.call_method(Some(dest), path, Some(PROPS), "GetAll", &(iface,)).await?;
    reply.body().deserialize()
}

pub async fn set_prop(conn: &Connection, dest: &str, path: &str, iface: &str, prop: &str, value: Value<'_>) -> zbus::Result<()> {
    conn.call_method(Some(dest), path, Some(PROPS), "Set", &(iface, prop, value)).await?;
    Ok(())
}

/// Every signal sent by `sender` (a well-known name).
pub async fn signals_from(conn: &Connection, sender: &str) -> zbus::Result<MessageStream> {
    let rule = MatchRule::builder().msg_type(MsgType::Signal).sender(sender)?.build();
    MessageStream::for_match_rule(rule, conn, Some(64)).await
}

/// Run `f` after a burst of messages on `stream` has been quiet for `delay`.
/// Returns when the stream ends or errors (the bus is gone).
pub async fn watch<F, Fut>(mut stream: MessageStream, delay: Duration, mut f: F)
where
    F: FnMut() -> Fut,
    Fut: Future<Output = ()>,
{
    while let Some(Ok(_)) = stream.next().await {
        loop {
            tokio::select! {
                _ = tokio::time::sleep(delay) => break,
                m = stream.next() => if !matches!(m, Some(Ok(_))) { return },
            }
        }
        f().await;
    }
}

pub fn runtime_forge_dir() -> PathBuf {
    let base = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    base.join("forge")
}

fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/"))
}

/// `$XDG_STATE_HOME/forge` (forged's state directory).
pub fn state_dir() -> PathBuf {
    std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".local/state"))
        .join("forge")
}

/// `$XDG_CONFIG_HOME/forge`.
pub fn config_dir() -> PathBuf {
    std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".config"))
        .join("forge")
}

/// A program by name: `$PATH`, then the places Forge installs its own tools.
pub fn find_tool(name: &str) -> Option<PathBuf> {
    let mut dirs: Vec<PathBuf> = std::env::var_os("PATH").map(|p| std::env::split_paths(&p).collect()).unwrap_or_default();
    dirs.extend([PathBuf::from("/usr/local/bin"), home().join(".local/bin"), PathBuf::from("/usr/bin")]);
    dirs.into_iter().map(|d| d.join(name)).find(|p| p.is_file())
}

/// The forge-theme-sync that came with this build. An old copy elsewhere on
/// PATH (~/.local/bin) would push its own colours, so PATH is the last resort:
/// `$FORGE_THEME_SYNC`, beside this program, /usr/bin, /usr/local/bin, and only
/// a copy with a version stamp.
pub fn theme_sync() -> Option<PathBuf> {
    if let Some(p) = std::env::var_os("FORGE_THEME_SYNC").map(PathBuf::from) {
        return Some(p);
    }
    let beside = std::env::current_exe().ok().and_then(|e| Some(e.parent()?.to_path_buf()));
    beside
        .into_iter()
        .chain(["/usr/bin".into(), "/usr/local/bin".into()])
        .map(|d: PathBuf| d.join("forge-theme-sync"))
        .find(|p| sync_version(p).is_some())
        .or_else(|| find_tool("forge-theme-sync"))
}

/// The VERSION line of a forge-theme-sync script.
fn sync_version(path: &std::path::Path) -> Option<String> {
    let text = std::fs::read_to_string(path).ok()?;
    let line = text.lines().find_map(|l| l.strip_prefix("VERSION = "))?;
    Some(line.trim_matches('"').to_string())
}

/// Warns when a plain `forge-theme-sync` would run another copy than `chosen`.
pub fn warn_shadowed(chosen: &std::path::Path) {
    let Some(path) = std::env::var_os("PATH") else { return };
    let Some(first) = std::env::split_paths(&path).map(|d| d.join("forge-theme-sync")).find(|p| p.is_file()) else { return };
    if std::fs::read(&first).ok() != std::fs::read(chosen).ok() {
        tracing::warn!(
            "{} (version {}) shadows {} (version {}) on PATH; ForgeDE runs the latter",
            first.display(),
            sync_version(&first).unwrap_or_else(|| "none".into()),
            chosen.display(),
            sync_version(chosen).unwrap_or_else(|| "none".into()),
        );
    }
}

/// Run a program to completion; Err carries its stderr (or the spawn error).
pub async fn run_tool(program: &std::path::Path, args: &[&str]) -> Result<String, String> {
    let out = tokio::process::Command::new(program)
        .args(args)
        .stdin(std::process::Stdio::null())
        .output()
        .await
        .map_err(|e| format!("{}: {e}", program.display()))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    } else {
        let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
        Err(if err.is_empty() { format!("{} failed", program.display()) } else { err })
    }
}

pub fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn read_trim(path: impl AsRef<std::path::Path>) -> Option<String> {
    std::fs::read_to_string(path).ok().map(|s| s.trim().to_string())
}
