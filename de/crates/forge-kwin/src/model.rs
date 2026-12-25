//! What KWin reports (script.js's snapshot), and the forge-ipc state made of it.

use std::collections::{BTreeSet, HashMap};

use forge_ipc::{CompState, Config, OutputInfo, SnapEdge, Toplevel, Workspace};
use serde::Deserialize;

#[derive(Deserialize, Default, Clone)]
pub struct Snapshot {
    pub desktop: u32,
    pub desktops: Vec<String>,
    /// Bottom of the stack first, as KWin lists them.
    pub windows: Vec<Window>,
    pub outputs: Vec<Output>,
}

#[derive(Deserialize, Default, Clone)]
pub struct Window {
    /// KWin's internalId.
    pub id: String,
    pub app: String,
    pub title: String,
    pub desktop: u32,
    pub focused: bool,
    pub minimized: bool,
    pub maximized: bool,
    pub fullscreen: bool,
    /// Not in the script's snapshot (its API doesn't say): asked separately.
    #[serde(skip)]
    pub xwayland: bool,
    pub snapped: String,
}

#[derive(Deserialize, Default, Clone)]
pub struct Output {
    pub name: String,
    pub make: String,
    pub model: String,
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
    pub scale: f64,
    pub primary: bool,
}

/// Small stable numbers for KWin's window uuids; never reused.
#[derive(Default)]
pub struct Ids {
    next: u32,
    by_uuid: HashMap<String, u32>,
}

impl Ids {
    pub fn get(&mut self, uuid: &str) -> u32 {
        if let Some(id) = self.by_uuid.get(uuid) {
            return *id;
        }
        self.next += 1;
        self.by_uuid.insert(uuid.to_string(), self.next);
        self.next
    }

    pub fn retain(&mut self, windows: &[Window]) {
        self.by_uuid.retain(|uuid, _| windows.iter().any(|w| &w.id == uuid));
    }

    pub fn uuid(&self, id: u32) -> Option<&str> {
        self.by_uuid.iter().find(|(_, v)| **v == id).map(|(k, _)| k.as_str())
    }
}

/// What the bridge knows that KWin's snapshot doesn't say.
pub struct Extra<'a> {
    pub locked: bool,
    pub keep_awake: bool,
    pub tiled: &'a BTreeSet<u32>,
    pub refresh: &'a HashMap<String, i32>,
}

pub fn comp_state(s: &Snapshot, ids: &mut Ids, config: &Config, extra: &Extra) -> CompState {
    // forge-comp's order: this workspace top first, then the others, then minimised.
    let rank = |w: &&Window| if w.minimized { 2 } else if w.desktop == s.desktop { 0 } else { 1 };
    let mut order: Vec<&Window> = s.windows.iter().rev().collect();
    order.sort_by_key(rank);
    let toplevels: Vec<Toplevel> = order
        .into_iter()
        .map(|w| Toplevel {
            id: ids.get(&w.id),
            app_id: w.app.clone(),
            title: w.title.clone(),
            workspace: w.desktop,
            focused: w.focused && !w.minimized,
            minimized: w.minimized,
            maximized: w.maximized,
            fullscreen: w.fullscreen,
            xwayland: w.xwayland,
        })
        .collect();
    let workspaces = (1..=s.desktops.len() as u32)
        .map(|id| Workspace {
            id,
            name: config.workspace_name(id),
            active: id == s.desktop,
            windows: toplevels.iter().filter(|t| t.workspace == id).count() as u32,
            tiling: extra.tiled.contains(&id),
            output: None,
        })
        .collect();
    let outputs = s
        .outputs
        .iter()
        .map(|o| OutputInfo {
            name: o.name.clone(),
            make: o.make.clone(),
            model: o.model.clone(),
            x: o.x,
            y: o.y,
            width: o.width,
            height: o.height,
            refresh_mhz: extra.refresh.get(&o.name).copied().unwrap_or(0),
            scale: o.scale,
            primary: o.primary,
        })
        .collect();
    CompState { active_workspace: s.desktop, workspaces, toplevels, outputs, locked: extra.locked, keep_awake: extra.keep_awake }
}

pub fn edge_name(edge: SnapEdge) -> &'static str {
    match edge {
        SnapEdge::Left => "left",
        SnapEdge::Right => "right",
        SnapEdge::Top => "top",
        SnapEdge::TopLeft => "top-left",
        SnapEdge::TopRight => "top-right",
        SnapEdge::BottomLeft => "bottom-left",
        SnapEdge::BottomRight => "bottom-right",
        SnapEdge::Center => "center",
        SnapEdge::Restore => "restore",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn win(id: &str, desktop: u32, minimized: bool) -> Window {
        Window { id: id.into(), desktop, minimized, focused: true, ..Window::default() }
    }

    #[test]
    fn ids_are_stable_and_not_reused() {
        let mut ids = Ids::default();
        assert_eq!((ids.get("a"), ids.get("b"), ids.get("a")), (1, 2, 1));
        ids.retain(&[win("b", 1, false)]);
        assert_eq!(ids.uuid(1), None);
        assert_eq!(ids.uuid(2), Some("b"));
        assert_eq!(ids.get("a"), 3);
    }

    #[test]
    fn state_follows_forge_comp_order() {
        let s = Snapshot {
            desktop: 2,
            desktops: vec!["1".into(), "2".into()],
            windows: vec![win("min", 2, true), win("low", 2, false), win("other", 1, false), win("top", 2, false)],
            outputs: Vec::new(),
        };
        let mut ids = Ids::default();
        let (tiled, refresh) = (BTreeSet::from([2]), HashMap::new());
        let extra = Extra { locked: false, keep_awake: false, tiled: &tiled, refresh: &refresh };
        let c = comp_state(&s, &mut ids, &Config::default(), &extra);
        assert!(c.workspaces[1].tiling && !c.workspaces[0].tiling);
        let order: Vec<&str> = c.toplevels.iter().map(|t| ids.uuid(t.id).unwrap()).collect();
        assert_eq!(order, ["top", "low", "other", "min"]);
        assert_eq!(c.workspaces[1].windows, 3);
        assert!(c.workspaces[1].active && !c.workspaces[0].active);
        assert!(!c.toplevels[3].focused);
    }

    #[test]
    fn snapshot_parses() {
        let s: Snapshot = serde_json::from_str(
            r#"{"desktop":1,"desktops":["1"],"windows":[],"outputs":[{"name":"V","make":"","model":"","x":0,"y":0,"width":2,"height":1,"scale":1,"primary":true}]}"#,
        )
        .unwrap();
        assert_eq!(s.outputs[0].scale, 1.0);
    }
}
