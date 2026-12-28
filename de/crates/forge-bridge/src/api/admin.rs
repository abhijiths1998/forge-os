//! Temper's Permissions page (Touchstone's Admin). The work is in
//! crate::admin and crate::prompter.

use std::{thread, time::Duration};

use touchstone::{
    Paths,
    ipc::{Event, Reply, Request, Secret},
    log::Outcome,
    types::{AppId, Effect, Folder, Kind, Permission, Setting},
};

use crate::{
    admin::{self, Source},
    api::permissions::AccessEffect,
    frb_generated::StreamSink,
    prompter::{self, Signal},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AdminSetting {
    Ask,
    Always,
    Never,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AdminSource {
    Package,
    Downloaded,
    DownloadedFile,
    Website,
    Flatpak,
    Program,
    Unknown,
}

#[derive(Clone, Debug)]
pub struct AdminApp {
    pub id: String,
    pub name: String,
    pub source: AdminSource,
    /// Runs as the person: nothing can be taken from it.
    pub full: bool,
    /// A Flatpak: only what goes through the portals is ours to set.
    pub flatpak: bool,
    pub movable: bool,
    pub needs_password: bool,
    pub running: bool,
    pub camera: AdminSetting,
    pub microphone: AdminSetting,
    pub screen: AdminSetting,
    pub location: AdminSetting,
    pub notifications: bool,
    pub network: bool,
    /// "pictures", "home"…
    pub folders: Vec<String>,
    pub x11: bool,
    pub userns: bool,
    pub gpu: bool,
}

#[derive(Clone, Debug)]
pub struct AdminSnapshot {
    pub apps: Vec<AdminApp>,
    /// Why the store can't be read: then everything is refused.
    pub store_broken: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AdminOutcome {
    Allowed,
    Blocked,
    Used,
    TakenBack,
    FullAccess,
}

#[derive(Clone, Debug)]
pub struct AdminEntry {
    /// Unix seconds.
    pub at: i64,
    pub app: String,
    pub permission: String,
    pub outcome: AdminOutcome,
    /// For [`AdminOutcome::Used`].
    pub seconds: i64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AdminNews {
    /// The broker answers (again), or something changed: read anew.
    Changed,
    /// The broker is gone.
    Gone,
}

/// Pushed by the broker for as long as Temper listens; nothing polls.
pub fn admin_events(sink: StreamSink<AdminNews>) {
    let Some(path) = prompter::socket() else { return };
    thread::spawn(move || {
        prompter::follow(&path, |signal| {
            let news = match signal {
                Signal::Connected | Signal::Event(Event::Changed | Event::InUse(_)) => AdminNews::Changed,
                Signal::Disconnected => AdminNews::Gone,
                Signal::Event(_) => return true,
            };
            sink.add(news).is_ok()
        })
    });
}

fn request(req: Request) -> Result<Reply, String> {
    let path = prompter::socket().ok_or("no runtime directory")?;
    prompter::request_within(&path, req, Duration::from_secs(15))
}

fn odd() -> String {
    "the broker answered something else".into()
}

fn app_id(app: &str) -> Result<AppId, String> {
    AppId::new(app).ok_or_else(|| "not an app id".into())
}

fn changed(req: Request) -> Result<AccessEffect, String> {
    match request(req)? {
        Reply::Changed(Effect::Now) => Ok(AccessEffect::Now),
        Reply::Changed(Effect::NowButOpenFilesStay) => Ok(AccessEffect::OpenFilesStay),
        Reply::Changed(Effect::NeedsRestart) => Ok(AccessEffect::NeedsRestart),
        _ => Err(odd()),
    }
}

fn folder_word(f: Folder) -> String {
    let p = String::from(Permission::Files(f));
    p.strip_prefix("files:").unwrap_or(&p).to_string()
}

/// Every app and what it may do. An error means the broker isn't there.
pub fn admin_snapshot() -> Result<AdminSnapshot, String> {
    let Reply::Apps { apps, store_broken } = request(Request::Apps)? else { return Err(odd()) };
    let paths = Paths::from_env().ok_or("HOME and XDG_RUNTIME_DIR must be set")?;
    // With no readable store every box gets nothing, whatever it had.
    let broken = store_broken.is_some();
    let apps = admin::rows(&paths, &forge_ipc::apps::scan(), &apps)
        .into_iter()
        .map(|r| {
            let setting = |p: Permission| match r.record.grants.get(&p) {
                Some(Setting::Always) => AdminSetting::Always,
                Some(Setting::Never) => AdminSetting::Never,
                _ => AdminSetting::Ask,
            };
            let notifications = setting(Permission::Notifications);
            AdminApp {
                camera: setting(Permission::Camera),
                microphone: setting(Permission::Microphone),
                screen: setting(Permission::Screen),
                location: setting(Permission::Location),
                // A box gets none unless given; a Flatpak has them unless not.
                notifications: !broken && (notifications == AdminSetting::Always || (r.flatpak && notifications == AdminSetting::Ask)),
                network: r.network && !broken,
                folders: admin::folders(&r.record).into_iter().map(folder_word).collect(),
                x11: r.record.x11,
                userns: r.record.userns,
                gpu: r.record.gpu,
                id: r.id.to_string(),
                name: r.name,
                source: match r.source {
                    Source::Package => AdminSource::Package,
                    Source::Downloaded => AdminSource::Downloaded,
                    Source::DownloadedFile => AdminSource::DownloadedFile,
                    Source::Website => AdminSource::Website,
                    Source::Flatpak => AdminSource::Flatpak,
                    Source::Program => AdminSource::Program,
                    Source::Unknown => AdminSource::Unknown,
                },
                full: r.full,
                flatpak: r.flatpak,
                movable: r.movable,
                needs_password: r.needs_password,
                running: r.running,
            }
        })
        .collect();
    Ok(AdminSnapshot { apps, store_broken })
}

/// `permission` as the broker writes it ("camera", "files:pictures").
pub fn admin_set(app: String, permission: String, setting: AdminSetting) -> Result<AccessEffect, String> {
    let setting = match setting {
        AdminSetting::Ask => Setting::Ask,
        AdminSetting::Always => Setting::Always,
        AdminSetting::Never => Setting::Never,
    };
    changed(Request::Set { app: app_id(&app)?, permission: permission.parse()?, setting })
}

pub fn admin_take_everything(app: String) -> Result<AccessEffect, String> {
    changed(Request::TakeEverything { app: app_id(&app)? })
}

/// Contained or full access. The password goes to the broker and nowhere
/// else; this copy is wiped when the request has been sent.
pub fn admin_set_full(app: String, full: bool, password: Option<Vec<u8>>) -> Result<AccessEffect, String> {
    let password = password.map(Secret);
    let kind = if full { Kind::Full } else { Kind::Contained };
    changed(Request::SetKind { app: app_id(&app)?, kind, password })
}

/// X11, user namespaces and the graphics card. Turning either of the first
/// two on takes the password for an app not known to be a package's; it is
/// wiped as [`admin_set_full`]'s is.
pub fn admin_set_risks(app: String, x11: bool, userns: bool, gpu: bool, password: Option<Vec<u8>>) -> Result<AccessEffect, String> {
    let password = password.map(Secret);
    changed(Request::SetRisks { app: app_id(&app)?, x11, userns, gpu, password })
}

/// Drops the app's record: its next start is a first start. Refused while it
/// runs. Its files are left where they are (deleting them is Smelter's).
pub fn admin_forget(app: String) -> Result<(), String> {
    match request(Request::Forget { app: app_id(&app)? })? {
        Reply::Forgotten { .. } => Ok(()),
        _ => Err(odd()),
    }
}

/// The last 30 days, newest first.
pub fn admin_activity() -> Result<Vec<AdminEntry>, String> {
    let Reply::Activity(entries) = request(Request::Activity)? else { return Err(odd()) };
    Ok(entries
        .into_iter()
        .map(|e| {
            let (outcome, seconds) = match e.outcome {
                Outcome::Allowed => (AdminOutcome::Allowed, 0),
                Outcome::Blocked => (AdminOutcome::Blocked, 0),
                Outcome::Used(s) => (AdminOutcome::Used, s as i64),
                Outcome::TakenBack => (AdminOutcome::TakenBack, 0),
                Outcome::FullAccess => (AdminOutcome::FullAccess, 0),
            };
            AdminEntry { at: e.at as i64, app: e.app.to_string(), permission: e.what.into(), outcome, seconds }
        })
        .collect())
}

/// "Start over" for a store that can't be read: everything is asked anew.
pub fn admin_reset() -> Result<(), String> {
    match request(Request::ResetStore)? {
        Reply::Ok => Ok(()),
        _ => Err(odd()),
    }
}
