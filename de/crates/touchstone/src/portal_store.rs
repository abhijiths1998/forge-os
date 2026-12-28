//! xdg-desktop-portal's permission store: what Flatpak and the portals
//! already use. Touchstone reads and writes it rather than keeping a second
//! truth beside it.

use std::{io, process::Command};

use crate::types::{AppId, Permission};

/// The store's table and id for a permission, where the portals have one.
pub fn key(p: Permission) -> Option<(&'static str, &'static str)> {
    match p {
        Permission::Camera => Some(("devices", "camera")),
        Permission::Microphone => Some(("devices", "microphone")),
        Permission::Screen => Some(("screenshot", "screenshot")),
        Permission::Notifications => Some(("notifications", "notification")),
        _ => None,
    }
}

pub trait PortalStore: Send {
    /// "yes", "no" or "ask", if anything is stored.
    fn get(&self, p: Permission, app: &AppId) -> io::Result<Option<String>>;
    fn set(&self, p: Permission, app: &AppId, value: &str) -> io::Result<()>;
}

/// A portal store that isn't there (no session bus): every write fails, so
/// nothing that depends on it is handed out.
pub struct NoPortalStore;

impl PortalStore for NoPortalStore {
    fn get(&self, _: Permission, _: &AppId) -> io::Result<Option<String>> {
        Ok(None)
    }
    fn set(&self, _: Permission, _: &AppId, _: &str) -> io::Result<()> {
        Err(io::Error::other("no permission store"))
    }
}

/// Through `busctl`, on the bus at this address.
pub struct Busctl(pub String);

impl Busctl {
    fn call(&self, method: &str, signature: &str, args: &[&str]) -> io::Result<std::process::Output> {
        const STORE: &str = "org.freedesktop.impl.portal.PermissionStore";
        Command::new("busctl")
            .arg(format!("--address={}", self.0))
            .args(["--json=short", "--timeout=3", "call", STORE, "/org/freedesktop/impl/portal/PermissionStore", STORE])
            .args([method, signature])
            .args(args)
            .output()
    }
}

impl PortalStore for Busctl {
    fn get(&self, p: Permission, app: &AppId) -> io::Result<Option<String>> {
        let Some((table, id)) = key(p) else { return Ok(None) };
        let out = self.call("GetPermission", "sss", &[table, id, app.as_str()])?;
        if !out.status.success() {
            // Nothing stored is an error to the store; so is no store at all,
            // and then nothing is granted from it either way.
            return Ok(None);
        }
        let reply: serde_json::Value = serde_json::from_slice(&out.stdout).map_err(io::Error::other)?;
        Ok(reply["data"][0][0].as_str().map(str::to_string))
    }

    fn set(&self, p: Permission, app: &AppId, value: &str) -> io::Result<()> {
        let Some((table, id)) = key(p) else { return Ok(()) };
        let out = self.call("SetPermission", "sbssas", &[table, "true", id, app.as_str(), "1", value])?;
        if out.status.success() {
            Ok(())
        } else {
            Err(io::Error::other(String::from_utf8_lossy(&out.stderr).trim().to_string()))
        }
    }
}
