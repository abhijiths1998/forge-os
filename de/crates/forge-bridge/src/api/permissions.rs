//! Touchstone's questions and the "in use" list, for the shell (its
//! Prompter). The work is in crate::prompter.

use std::thread;

use touchstone::{
    ipc::{Reply, Request},
    types::{AppId, Effect, Kind, Origin, Permission, Term},
};

use crate::{
    frb_generated::StreamSink,
    prompter::{self, Msg},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AccessTerm {
    Once,
    WhileOpen,
    Always,
}

/// Where the broker worked out the app came from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AccessOrigin {
    Unknown,
    Package,
    Flatpak,
    Website,
    DownloadedFile,
    DownloadedPackage,
}

#[derive(Clone, Debug)]
pub struct AccessQuestion {
    pub id: u64,
    pub nonce: u64,
    /// The app id the broker worked out.
    pub app: String,
    pub name: String,
    /// "camera", "files:pictures"…
    pub permission: String,
    /// The app's own words, cleaned and cut by the broker.
    pub app_words: Option<String>,
    pub terms: Vec<AccessTerm>,
    pub origin: AccessOrigin,
    /// Non-empty: a picker of what to share (`terms` is once).
    pub pick: Vec<AccessSource>,
}

/// A window or a screen that could be shared.
#[derive(Clone, Debug)]
pub struct AccessSource {
    pub id: String,
    pub window: bool,
    /// Cleaned and cut by the broker; a screen's is its output's name.
    pub title: String,
    /// The window's app id; empty for a screen.
    pub app: String,
    /// A small PNG in the broker's private folder, gone with the question.
    pub preview: Option<String>,
}

#[derive(Clone, Debug)]
pub struct AccessUse {
    pub app: String,
    pub name: String,
    pub permission: String,
    /// Taken back, but nothing has said it is over: it ends when the app
    /// is closed.
    pub ending: bool,
}

pub enum AccessKind {
    Ask,
    Withdrawn,
    InUse,
    /// A window or screen (`source`) can't be picked any more.
    SourceGone,
    /// A share was asked for and could not be offered; nothing was shared.
    ShareFailed,
    /// The broker is gone: nothing it said still holds.
    Gone,
}

pub struct AccessEvent {
    pub kind: AccessKind,
    pub question: Option<AccessQuestion>,
    pub withdrawn: u64,
    pub uses: Vec<AccessUse>,
    pub source: String,
}

/// When taking something back is true.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AccessEffect {
    Now,
    OpenFilesStay,
    NeedsRestart,
}

#[derive(Clone, Debug)]
pub struct AccessApp {
    pub app: String,
    /// Came from a file rather than a package.
    pub downloaded: bool,
    /// Runs as the user: nothing can really be taken from it.
    pub full: bool,
}

fn event(msg: Msg) -> AccessEvent {
    let mut out = AccessEvent { kind: AccessKind::Gone, question: None, withdrawn: 0, uses: Vec::new(), source: String::new() };
    match msg {
        Msg::Ask(q) => {
            out.kind = AccessKind::Ask;
            out.question = Some(AccessQuestion {
                id: q.id,
                nonce: q.nonce,
                app: q.app.to_string(),
                name: q.name,
                permission: q.permission.into(),
                app_words: q.app_words,
                terms: q
                    .terms
                    .iter()
                    .map(|t| match t {
                        Term::Once => AccessTerm::Once,
                        Term::WhileOpen => AccessTerm::WhileOpen,
                        Term::Always => AccessTerm::Always,
                    })
                    .collect(),
                origin: match q.origin {
                    Origin::Unknown => AccessOrigin::Unknown,
                    Origin::Package => AccessOrigin::Package,
                    Origin::Flatpak => AccessOrigin::Flatpak,
                    Origin::Website => AccessOrigin::Website,
                    Origin::DownloadedFile => AccessOrigin::DownloadedFile,
                    Origin::DownloadedPackage => AccessOrigin::DownloadedPackage,
                },
                pick: q.pick.into_iter().map(|s| AccessSource { id: s.id, window: s.window, title: s.title, app: s.app, preview: s.preview }).collect(),
            });
        }
        Msg::Withdrawn(id) => {
            out.kind = AccessKind::Withdrawn;
            out.withdrawn = id;
        }
        Msg::InUse(uses) => {
            out.kind = AccessKind::InUse;
            out.uses = uses.into_iter().map(|u| AccessUse { app: u.app.to_string(), name: u.name, permission: u.permission.into(), ending: u.ending }).collect();
        }
        Msg::SourceGone(source) => {
            out.kind = AccessKind::SourceGone;
            out.source = source;
        }
        Msg::ShareFailed => out.kind = AccessKind::ShareFailed,
        Msg::Disconnected => {}
    }
    out
}

/// The questions and the in-use list, for as long as the shell listens.
pub fn access_events(sink: StreamSink<AccessEvent>) {
    let Some(path) = prompter::socket() else { return };
    thread::spawn(move || prompter::run(&path, |m| sink.add(event(m)).is_ok()));
}

fn request(req: Request) -> Result<Reply, String> {
    prompter::request(&prompter::socket().ok_or("no runtime directory")?, req)
}

/// The person's answer; `allow` absent is "Don't allow".
pub fn access_answer(question: u64, nonce: u64, allow: Option<AccessTerm>) -> Result<(), String> {
    let allow = allow.map(|t| match t {
        AccessTerm::Once => Term::Once,
        AccessTerm::WhileOpen => Term::WhileOpen,
        AccessTerm::Always => Term::Always,
    });
    request(Request::Answer { question, nonce, allow }).map(|_| ())
}

/// "Share" on a picker: the one source the person chose. Not sharing is
/// [`access_answer`] with `allow` absent.
pub fn access_choose(question: u64, nonce: u64, source: String) -> Result<(), String> {
    request(Request::Choose { question, nonce, source }).map(|_| ())
}

/// "Stop": the app has to ask again. The app stays open.
pub fn access_stop(app: String, permission: String) -> Result<AccessEffect, String> {
    let app = AppId::new(&app).ok_or("not an app id")?;
    let permission: Permission = permission.parse()?;
    match request(Request::Stop { app, permission, close_app: false })? {
        Reply::Changed(Effect::Now) => Ok(AccessEffect::Now),
        Reply::Changed(Effect::NowButOpenFilesStay) => Ok(AccessEffect::OpenFilesStay),
        Reply::Changed(Effect::NeedsRestart) => Ok(AccessEffect::NeedsRestart),
        _ => Err("the broker answered something else".into()),
    }
}

/// What the broker remembers about apps (where they came from).
pub fn access_apps() -> Result<Vec<AccessApp>, String> {
    match request(Request::Apps)? {
        Reply::Apps { apps, .. } => Ok(apps
            .into_iter()
            .map(|a| AccessApp { app: a.app.to_string(), downloaded: a.record.downloaded, full: a.record.kind == Some(Kind::Full) })
            .collect()),
        _ => Err("the broker answered something else".into()),
    }
}

