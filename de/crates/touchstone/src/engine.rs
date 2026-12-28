//! The policy. No sockets and no processes here: a question goes in, "allow",
//! "deny" or "wait" comes out, and what the world must be told is queued as
//! [`Out`] events. Deny is the default and every failure lands on it.

use std::collections::{BTreeMap, BTreeSet, HashMap};

use serde::{Deserialize, Serialize};

use crate::{
    clean,
    clock::{Clock, next_midnight},
    log::{Entry, Log, Outcome},
    password::PasswordCheck,
    portal_store::{self, PortalStore},
    store::{Record, Store},
    types::{AppId, Effect, Folder, Kind, Origin, Permission, Setting, Term, element},
};

/// A question nobody answers is "no" after this long.
pub const TIMEOUT_MS: u64 = 60_000;
/// "Allow" is not believed sooner than this after the question appeared.
pub const ARM_MS: u64 = 500;
/// How long questions wait for a shell that went away (it restarts) before
/// they count as "no". The portals give a call 25 seconds, and the user still
/// has to answer in them.
pub const GRACE_MS: u64 = 15_000;
/// After a time-out the app can't ask the same again for this long.
const QUIET_SECS: u64 = 60;

/// Who is asking, as worked out by the broker (never as claimed).
#[derive(Clone, Debug, PartialEq)]
pub enum Who {
    App { app: AppId, flatpak: bool },
    /// An ordinary program of the user's: it can't be limited.
    Host,
    Unknown,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Question {
    pub id: u64,
    /// The answer must carry it.
    pub nonce: u64,
    pub app: AppId,
    pub name: String,
    pub permission: Permission,
    /// The app's own words, cleaned and cut; show them marked as the app's.
    pub app_words: Option<String>,
    /// The terms to offer. Don't allow is always there.
    pub terms: Vec<Term>,
    #[serde(default)]
    pub origin: Origin,
    /// Not empty: a screen-sharing question, answered by picking one of
    /// these (see `Request::Choose`).
    #[serde(default)]
    pub pick: Vec<Source>,
}

/// Something that can be shared: a screen or one window. Only the prompter
/// sees these.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Source {
    /// "screen:<output name>" or "window:<ext-foreign-toplevel identifier>".
    pub id: String,
    pub window: bool,
    pub title: String,
    /// The window's app id; empty for a screen.
    #[serde(default)]
    pub app: String,
    /// A small PNG in the broker's private directory, gone with the question.
    #[serde(default)]
    pub preview: Option<String>,
}

/// The record of the portal sharing for a program that isn't boxed.
fn host_sharer(app: &AppId) -> bool {
    app.as_str() == "local.program.hearth-portal"
}

struct Pending {
    q: Question,
    /// When it was shown; `None` while it waits behind another of its app's.
    shown: Option<u64>,
}

#[derive(Debug, PartialEq)]
pub enum Verdict {
    Allow,
    Deny,
    /// The answer comes later, as [`Out::Answered`] with this id.
    Wait(u64),
}

#[derive(Clone, Debug, PartialEq)]
pub enum Out {
    Ask(Question),
    Withdrawn(u64),
    Answered { question: u64, allow: bool },
    /// Streams must stop, and launchers must take it away.
    Revoked { app: AppId, permission: Permission },
    InUse,
    Changed,
}

/// What a box is built with.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Grants {
    pub kind: Kind,
    pub network: bool,
    pub folders: Vec<Folder>,
    pub microphone: bool,
    pub notifications: bool,
    /// The portals may be spoken to (their permission store was set first).
    pub portals: bool,
    pub x11: bool,
    pub userns: bool,
    pub gpu: bool,
}

/// What a launcher says about the app it is about to start.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Launch {
    pub app: AppId,
    pub name: String,
    /// Came from outside (a file, not a package).
    pub downloaded: bool,
    /// Contained unless the user chose otherwise (files, website apps…).
    pub contained_by_default: bool,
    /// Asked for a box explicitly: never refused.
    pub force_contained: bool,
}

struct Instance {
    app: AppId,
    got: Grants,
    origin: Origin,
}

/// From what the launcher (our own program, never the app) found out.
fn origin_of(launch: &Launch) -> Origin {
    if launch.app.as_str().starts_with("file.") {
        return Origin::DownloadedFile;
    }
    match (launch.downloaded, launch.contained_by_default) {
        (true, true) => Origin::DownloadedPackage,
        (false, true) => Origin::Website,
        (false, false) => Origin::Package,
        // A menu entry someone added: we can't say.
        (true, false) => Origin::Unknown,
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Use {
    pub app: AppId,
    pub name: String,
    pub permission: Permission,
    pub since: u64,
    /// Taken back, and nobody has yet said the stream is over.
    #[serde(default)]
    pub ending: bool,
}

#[derive(Debug, thiserror::Error, PartialEq)]
pub enum Refused {
    #[error("no such question")]
    NoQuestion,
    #[error("too soon: the question has only just appeared")]
    TooSoon,
    #[error("that permission can't be given for that long")]
    NoSuchTerm,
    #[error("full access needs the user's password")]
    Password,
    #[error("too many wrong passwords; wait a minute")]
    Wait,
    #[error("{0}")]
    Store(String),
    #[error("close the app first")]
    Running,
}

pub struct Engine {
    store: Store,
    log: Log,
    clock: Box<dyn Clock>,
    portal: Box<dyn PortalStore>,
    password: Box<dyn PasswordCheck>,
    instances: BTreeMap<String, Instance>,
    pending: Vec<Pending>,
    while_open: BTreeSet<(AppId, Permission)>,
    in_use: Vec<Use>,
    /// What was allowed since the app (or the broker) started.
    given: BTreeSet<(AppId, Permission)>,
    locked: bool,
    prompter: bool,
    /// Since when questions have been waiting for a prompter to come back.
    gone: Option<u64>,
    next_question: u64,
    wrong: HashMap<(), (u32, u64)>,
    out: Vec<Out>,
}

impl Engine {
    pub fn new(store: Store, log: Log, clock: Box<dyn Clock>, portal: Box<dyn PortalStore>, password: Box<dyn PasswordCheck>) -> Engine {
        Engine {
            store,
            log,
            clock,
            portal,
            password,
            instances: BTreeMap::new(),
            pending: Vec::new(),
            while_open: BTreeSet::new(),
            in_use: Vec::new(),
            given: BTreeSet::new(),
            locked: false,
            prompter: false,
            gone: None,
            next_question: 1,
            wrong: HashMap::new(),
            out: Vec::new(),
        }
    }

    pub fn take_events(&mut self) -> Vec<Out> {
        std::mem::take(&mut self.out)
    }

    pub fn store(&self) -> &Store {
        &self.store
    }

    pub fn locked(&self) -> bool {
        self.locked
    }

    fn name_of(&self, app: &AppId) -> String {
        match self.store.app(app) {
            Some(r) if !r.name.is_empty() => r.name.clone(),
            _ => app.as_str().to_string(),
        }
    }

    /// Whether `touchstone run` ever started it (launching records the name).
    /// Otherwise it is Flatpak's own.
    fn ours(&self, app: &AppId) -> bool {
        self.store.app(app).is_some_and(|r| !r.name.is_empty())
    }

    fn record(&self, app: &AppId) -> Record {
        self.store.app(app).cloned().unwrap_or_default()
    }

    fn note(&mut self, app: &AppId, permission: Permission, outcome: Outcome) {
        let at = self.clock.unix();
        self.log.add(at, app, permission, outcome);
    }

    fn deny(&mut self, app: &AppId, permission: Permission) -> Verdict {
        self.note(app, permission, Outcome::Blocked);
        Verdict::Deny
    }

    /// May this app do this, now?
    pub fn check(&mut self, who: &Who, permission: Permission, app_words: Option<&str>) -> Verdict {
        let verdict = self.decide(who, permission, app_words);
        if let (Verdict::Allow, Who::App { app, .. }) = (&verdict, who) {
            self.given.insert((app.clone(), permission));
        }
        verdict
    }

    fn decide(&mut self, who: &Who, permission: Permission, app_words: Option<&str>) -> Verdict {
        if self.locked {
            return match who {
                Who::App { app, .. } => self.deny(&app.clone(), permission),
                _ => Verdict::Deny,
            };
        }
        let (app, flatpak) = match who {
            Who::App { app, flatpak } => (app.clone(), *flatpak),
            Who::Host => return Verdict::Allow,
            Who::Unknown => return Verdict::Deny,
        };
        if self.store.broken().is_some() {
            return self.deny(&app, permission);
        }
        let record = self.record(&app);
        let boxed = self.instances.values().any(|i| i.app == app && i.got.kind == Kind::Contained);
        if record.kind == Some(Kind::Full) && !boxed {
            self.note(&app, permission, Outcome::FullAccess);
            return Verdict::Allow;
        }
        // The portals' own answer counts: "no" from anywhere is no. "yes" is
        // honoured for Flatpaks, whose truth that store is.
        match self.portal.get(permission, &app) {
            Ok(Some(v)) if v == "no" => return self.deny(&app, permission),
            // Without it the portal would write our answer down for good,
            // "only this once" included.
            Ok(None) if flatpak && portal_store::key(permission).is_some() && permission != Permission::Notifications => {
                let _ = self.portal.set(permission, &app, "ask");
            }
            // Never for what can't be given for good, whatever is stored.
            Ok(Some(v)) if v == "yes" && flatpak && permission.allows(Term::Always) => {
                self.note(&app, permission, Outcome::Allowed);
                return Verdict::Allow;
            }
            Ok(_) => {}
            Err(_) => return self.deny(&app, permission),
        }
        match record.grants.get(&permission) {
            Some(Setting::Never) => return self.deny(&app, permission),
            Some(Setting::Always) if permission.allows(Term::Always) => {
                self.note(&app, permission, Outcome::Allowed);
                return Verdict::Allow;
            }
            _ => {}
        }
        if self.while_open.contains(&(app.clone(), permission)) {
            self.note(&app, permission, Outcome::Allowed);
            return Verdict::Allow;
        }
        if record.refused.get(&permission).is_some_and(|until| *until > self.clock.unix()) {
            return self.deny(&app, permission);
        }
        if let Some(p) = self.pending.iter().find(|p| p.q.app == app && p.q.permission == permission && p.q.pick.is_empty()) {
            return Verdict::Wait(p.q.id);
        }
        if !self.prompter {
            return self.deny(&app, permission);
        }
        Verdict::Wait(self.question(app, flatpak, permission, app_words, Vec::new()))
    }

    /// Who would be asked to pick what to share; `None`: refused without
    /// asking. Picking is asked every time, whoever it is: it is how the
    /// user says what they share.
    pub fn sharer(&mut self, who: &Who) -> Option<AppId> {
        let permission = Permission::Screen;
        let app = match who {
            _ if !self.prompter => None,
            Who::App { app, .. } => Some(app.clone()),
            Who::Host if !self.locked => return self.program("hearth-portal"),
            _ => None,
        };
        let Some(app) = app else {
            if let Who::App { app, .. } = who {
                self.deny(&app.clone(), permission);
            }
            return None;
        };
        let record = self.record(&app);
        if self.locked
            || self.store.broken().is_some()
            || !matches!(self.portal.get(permission, &app), Ok(v) if v.as_deref() != Some("no"))
            || record.grants.get(&permission) == Some(&Setting::Never)
            || record.refused.get(&permission).is_some_and(|until| *until > self.clock.unix())
        {
            self.deny(&app, permission);
            return None;
        }
        Some(app)
    }

    /// Asks what to share. Only [`Verdict::Wait`] or [`Verdict::Deny`].
    pub fn share(&mut self, who: &Who, mut sources: Vec<Source>) -> Verdict {
        let Some(app) = self.sharer(who) else { return Verdict::Deny };
        if sources.is_empty() {
            return self.deny(&app, Permission::Screen);
        }
        for s in &mut sources {
            s.title = clean::clean(&s.title, clean::WORDS);
            s.app = clean::clean(&s.app, clean::NAME);
        }
        let flatpak = matches!(who, Who::App { flatpak: true, .. });
        Verdict::Wait(self.question(app, flatpak, Permission::Screen, None, sources))
    }

    /// A window or screen is gone: pickers go on without it, and one with
    /// nothing left is withdrawn (nothing is held against the app). Says
    /// whether any picker offered it.
    pub fn source_gone(&mut self, source: &str) -> bool {
        let mut offered = false;
        let mut i = 0;
        while i < self.pending.len() {
            let pick = &mut self.pending[i].q.pick;
            let before = pick.len();
            pick.retain(|s| s.id != source);
            if pick.len() == before {
                i += 1;
                continue;
            }
            offered = true;
            if !pick.is_empty() {
                i += 1;
                continue;
            }
            let p = self.pending.remove(i);
            if p.shown.is_some() {
                self.out.push(Out::Withdrawn(p.q.id));
            }
            self.out.push(Out::Answered { question: p.q.id, allow: false });
        }
        self.show_next();
        offered
    }

    /// Queues a new question and shows it if the app has none up.
    fn question(&mut self, app: AppId, flatpak: bool, permission: Permission, app_words: Option<&str>, pick: Vec<Source>) -> u64 {
        let id = self.next_question;
        self.next_question += 1;
        let instance = self.instances.values().find(|i| i.app == app);
        let origin = match instance {
            Some(i) => i.origin,
            None if flatpak => Origin::Flatpak,
            None if app.as_str().starts_with("file.") => Origin::DownloadedFile,
            None => Origin::Unknown,
        };
        // "While open" only where we will see it close.
        let tied = instance.is_some();
        let q = Question {
            origin,
            id,
            nonce: random_u64(),
            name: clean::clean(&self.name_of(&app), clean::NAME),
            app_words: app_words.map(|w| clean::clean(w, clean::WORDS)).filter(|w| !w.is_empty()),
            terms: [Term::Once, Term::WhileOpen, Term::Always]
                .into_iter()
                .filter(|t| permission.allows(*t) && (*t != Term::WhileOpen || tied) && (pick.is_empty() || *t == Term::Once))
                .collect(),
            app,
            permission,
            pick,
        };
        self.pending.push(Pending { q, shown: None });
        self.show_next();
        id
    }

    /// Shows the oldest waiting question of each app that has none up.
    fn show_next(&mut self) {
        if !self.prompter {
            return;
        }
        let mut up: BTreeSet<AppId> = self.pending.iter().filter(|p| p.shown.is_some()).map(|p| p.q.app.clone()).collect();
        let now = self.clock.mono();
        for p in &mut self.pending {
            if up.insert(p.q.app.clone()) {
                p.shown = Some(now);
                self.out.push(Out::Ask(p.q.clone()));
            }
        }
    }

    fn finish(&mut self, index: usize, allow: bool) {
        let p = self.pending.remove(index);
        if p.shown.is_some() {
            self.out.push(Out::Withdrawn(p.q.id));
        }
        self.note(&p.q.app, p.q.permission, if allow { Outcome::Allowed } else { Outcome::Blocked });
        self.out.push(Out::Answered { question: p.q.id, allow });
    }

    /// The user's answer; `None` is "Don't allow".
    pub fn answer(&mut self, question: u64, nonce: u64, allow: Option<Term>) -> Result<(), Refused> {
        self.tick();
        let index = self
            .pending
            .iter()
            .position(|p| p.q.id == question && p.q.nonce == nonce && p.shown.is_some())
            .ok_or(Refused::NoQuestion)?;
        let (app, permission) = (self.pending[index].q.app.clone(), self.pending[index].q.permission);
        let shown = self.pending[index].shown.unwrap_or(u64::MAX);
        let mut allowed = false;
        match allow {
            // Closing the picker of a program that isn't limited says
            // nothing about the next time.
            None if host_sharer(&app) => {}
            None => {
                let until = next_midnight(self.clock.unix());
                // If it can't be written it is still "no" this time.
                let _ = self.store.update(&app, |r| {
                    r.refused.insert(permission, until);
                });
            }
            Some(term) => {
                if self.locked {
                    return Err(Refused::NoQuestion);
                }
                if self.clock.mono() < shown.saturating_add(ARM_MS) {
                    return Err(Refused::TooSoon);
                }
                if !self.pending[index].q.terms.contains(&term) {
                    return Err(Refused::NoSuchTerm);
                }
                match term {
                    Term::Once => {}
                    // The box may have closed since the question was put.
                    Term::WhileOpen => {
                        if self.instances.values().any(|i| i.app == app) {
                            self.while_open.insert((app.clone(), permission));
                        }
                    }
                    Term::Always => {
                        if !self.ours(&app) && self.portal.set(permission, &app, "yes").is_err() {
                            return Err(Refused::Store("the portals' permission store can't be written".into()));
                        }
                        self.store
                            .update(&app, |r| {
                                r.grants.insert(permission, Setting::Always);
                                r.refused.remove(&permission);
                            })
                            .map_err(|e| Refused::Store(e.to_string()))?;
                    }
                }
                allowed = true;
                self.given.insert((app.clone(), permission));
            }
        }
        self.finish(index, allowed);
        self.show_next();
        self.out.push(Out::Changed);
        Ok(())
    }

    /// Ends questions nobody answered. Call when [`Engine::next_deadline`] passes.
    pub fn tick(&mut self) {
        let now = self.clock.mono();
        if self.gone.is_some_and(|since| since + GRACE_MS <= now) {
            self.gone = None;
            self.deny_all_pending();
        }
        while let Some(index) = self.pending.iter().position(|p| p.shown.is_some_and(|s| s + TIMEOUT_MS <= now)) {
            let (app, permission) = (self.pending[index].q.app.clone(), self.pending[index].q.permission);
            let until = self.clock.unix() + QUIET_SECS;
            if !host_sharer(&app) {
                let _ = self.store.update(&app, |r| {
                    r.refused.insert(permission, until);
                });
            }
            self.finish(index, false);
            self.show_next();
        }
    }

    /// Milliseconds until something must happen by itself; `None` when
    /// nothing will (no timer, no wake-ups).
    pub fn next_deadline(&self) -> Option<u64> {
        let now = self.clock.mono();
        let shown = self.pending.iter().filter_map(|p| p.shown).map(|s| (s + TIMEOUT_MS).saturating_sub(now));
        let gone = self.gone.filter(|_| !self.pending.is_empty()).map(|s| (s + GRACE_MS).saturating_sub(now));
        shown.chain(gone).min()
    }

    fn deny_all_pending(&mut self) {
        // No refusal is remembered: the user didn't say no.
        while !self.pending.is_empty() {
            self.finish(0, false);
        }
    }

    /// The screen was locked or unlocked.
    pub fn set_locked(&mut self, locked: bool) {
        self.locked = locked;
        if locked {
            self.deny_all_pending();
        }
    }

    /// Whether something that can draw questions is connected. When it goes,
    /// open questions wait [`GRACE_MS`] for one to come back, which is asked
    /// again: a new nonce and a new arming time, so nothing from before can
    /// answer.
    pub fn set_prompter(&mut self, there: bool) {
        if std::mem::replace(&mut self.prompter, there) == there {
            return;
        }
        if !there {
            self.gone = Some(self.clock.mono());
            self.pending.iter_mut().for_each(|p| p.shown = None);
            return;
        }
        // One that comes too late finds them refused.
        self.tick();
        if self.gone.take().is_some() {
            self.pending.iter_mut().for_each(|p| p.q.nonce = random_u64());
            self.show_next();
        }
    }

    /// The questions on screen, for a prompter that has just connected.
    pub fn shown(&self) -> Vec<Question> {
        self.pending.iter().filter(|p| p.shown.is_some()).map(|p| p.q.clone()).collect()
    }

    // --- Launching -------------------------------------------------------------------

    /// An app is about to start as `instance`: what its box gets.
    pub fn launch(&mut self, instance: &str, launch: &Launch) -> Grants {
        let app = launch.app.clone();
        let mut name = clean::clean(&launch.name, clean::NAME);
        if name.is_empty() {
            name = app.as_str().into();
        }
        let downloaded = launch.downloaded;
        let packaged = origin_of(launch) == Origin::Package;
        let _ = self.store.update(&app, |r| {
            r.name = name;
            r.downloaded |= downloaded;
            r.packaged = packaged;
            // What was given without a password was given to a package's
            // program, not to whatever else now goes by its name.
            if !packaged {
                if !r.full_approved && r.kind == Some(Kind::Full) {
                    r.kind = None;
                }
                if !r.risks_approved {
                    (r.x11, r.userns) = (false, false);
                }
            }
        });
        let record = self.record(&app);
        let kind = match record.kind {
            _ if launch.force_contained || self.store.broken().is_some() => Kind::Contained,
            Some(k) => k,
            None if launch.contained_by_default => Kind::Contained,
            None => Kind::Full,
        };
        let mut got = Grants { kind, ..Default::default() };
        if kind == Kind::Contained && self.store.broken().is_none() {
            let always = |p: Permission| record.grants.get(&p) == Some(&Setting::Always);
            let held = |p: Permission| always(p) || self.while_open.contains(&(app.clone(), p));
            // Not said either way: on for what was installed, off for what
            // was downloaded.
            got.network = match record.grants.get(&Permission::Network) {
                Some(Setting::Never) => false,
                _ => held(Permission::Network) || !record.downloaded,
            };
            got.folders = Folder::ALL.into_iter().filter(|f| held(Permission::Files(*f))).collect();
            got.microphone = held(Permission::Microphone);
            got.notifications = held(Permission::Notifications);
            (got.x11, got.userns, got.gpu) = (record.x11, record.userns, record.gpu);
            got.portals = self.prepare_portals(&app, &record);
        }
        self.instances.insert(instance.to_string(), Instance { app, got: got.clone(), origin: origin_of(launch) });
        self.out.push(Out::Changed);
        got
    }

    /// The portals ask their own store first. For our boxes it says "no" or
    /// "ask", never "yes", so every use comes back to the broker. If it can't
    /// be written, the box doesn't get to speak to the portals.
    fn prepare_portals(&mut self, app: &AppId, record: &Record) -> bool {
        [Permission::Camera, Permission::Microphone, Permission::Screen, Permission::Notifications].into_iter().all(|p| {
            let value = match record.grants.get(&p) {
                Some(Setting::Never) => "no",
                Some(Setting::Always) if p == Permission::Notifications => "yes",
                // Notifications are never asked about: not given is no.
                _ if p == Permission::Notifications => "no",
                _ => "ask",
            };
            self.portal.set(p, app, value).is_ok()
        })
    }

    /// The app's last process is gone.
    pub fn closed(&mut self, instance: &str) {
        let Some(gone) = self.instances.remove(instance) else { return };
        if !self.instances.values().any(|i| i.app == gone.app) {
            self.while_open.retain(|(a, _)| *a != gone.app);
            self.given.retain(|(a, _)| *a != gone.app);
            let uses: Vec<Use> = self.in_use.iter().filter(|u| u.app == gone.app).cloned().collect();
            for u in uses {
                self.used(&u.app, u.permission, false);
            }
            while let Some(i) = self.pending.iter().position(|p| p.q.app == gone.app) {
                self.finish(i, false);
            }
        }
        self.out.push(Out::Changed);
    }

    pub fn app_of_instance(&self, instance: &str) -> Option<&AppId> {
        self.instances.get(instance).map(|i| &i.app)
    }

    pub fn instances_of<'a>(&'a self, app: &'a AppId) -> impl Iterator<Item = &'a str> {
        self.instances.iter().filter(move |(_, i)| i.app == *app).map(|(k, _)| k.as_str())
    }

    // --- In use ----------------------------------------------------------------------

    /// A full-access program seen using something: it gets a name, so that
    /// the dot can show it and "Stop" has something to stop.
    pub fn program(&mut self, exe: &str) -> Option<AppId> {
        let app = AppId::new(&format!("local.program.{}", element(exe)))?;
        if self.store.app(&app).is_none() {
            // The portal casting for a program that isn't boxed.
            let shown = if exe == "hearth-portal" { "Screen sharing" } else { exe };
            let name = clean::clean(shown, clean::NAME);
            let _ = self.store.update(&app, |r| {
                r.name = name;
                r.kind = Some(Kind::Full);
            });
        }
        Some(app)
    }

    /// The compositor or a portal says a stream started or stopped.
    pub fn used(&mut self, app: &AppId, permission: Permission, on: bool) {
        let now = self.clock.unix();
        let found = self.in_use.iter().position(|u| u.app == *app && u.permission == permission);
        match (on, found) {
            (true, None) => {
                self.in_use.push(Use { app: app.clone(), name: self.name_of(app), permission, since: now, ending: false });
            }
            (true, Some(i)) if self.in_use[i].ending => self.in_use[i].ending = false,
            (false, Some(i)) => {
                let u = self.in_use.remove(i);
                self.log.add(now, app, permission, Outcome::Used(now.saturating_sub(u.since)));
            }
            _ => return,
        }
        self.out.push(Out::InUse);
    }

    pub fn in_use(&self) -> Vec<Use> {
        self.in_use.clone()
    }

    /// Whether something taken back from `app` is still reported running.
    pub fn ending(&self, app: &AppId) -> bool {
        self.in_use.iter().any(|u| u.app == *app && u.ending)
    }

    // --- The user changing their mind -------------------------------------------------

    /// How soon taking `permission` from `app` is true.
    fn effect(&self, app: &AppId, permission: Permission) -> Effect {
        self.instances.values().filter(|i| i.app == *app && i.got.kind == Kind::Contained).fold(Effect::Now, |worst, i| {
            let effect = match permission {
                // A running box keeps its network and sockets.
                Permission::Network if i.got.network => Effect::NeedsRestart,
                Permission::Notifications if i.got.notifications => Effect::NeedsRestart,
                Permission::Files(f) if i.got.folders.contains(&f) => {
                    // An app that makes its own namespaces may hold a copy.
                    if i.got.userns { Effect::NeedsRestart } else { Effect::NowButOpenFilesStay }
                }
                _ => Effect::Now,
            };
            worst.worse(effect)
        })
    }

    fn take_away(&mut self, app: &AppId, permission: Permission) -> Effect {
        let mut effect = self.effect(app, permission);
        self.while_open.remove(&(app.clone(), permission));
        // Streams nobody watches: a camera or location handed out through
        // the portals, and a Flatpak's own line to the sound server. If it
        // was allowed, only closing the app is sure to end it.
        let unwatched = match permission {
            Permission::Camera | Permission::Location => true,
            Permission::Microphone => !self.ours(app),
            _ => false,
        };
        if unwatched && self.given.contains(&(app.clone(), permission)) {
            effect = effect.worse(Effect::NeedsRestart);
        }
        // It stays in the list, as ending, until its gate says it is over.
        if let Some(u) = self.in_use.iter_mut().find(|u| u.app == *app && u.permission == permission && !u.ending) {
            u.ending = true;
            self.out.push(Out::InUse);
        }
        while let Some(i) = self.pending.iter().position(|p| p.q.app == *app && p.q.permission == permission) {
            self.finish(i, false);
        }
        self.show_next();
        self.note(app, permission, Outcome::TakenBack);
        self.out.push(Out::Revoked { app: app.clone(), permission });
        self.out.push(Out::Changed);
        effect
    }

    /// Temper's switch. Anything but "Always" takes away what is held.
    pub fn set(&mut self, app: &AppId, permission: Permission, setting: Setting) -> Result<Effect, Refused> {
        if setting == Setting::Always && !permission.allows(Term::Always) {
            return Err(Refused::NoSuchTerm);
        }
        self.store
            .update(app, |r| {
                r.refused.remove(&permission);
                match setting {
                    Setting::Ask => r.grants.remove(&permission),
                    s => r.grants.insert(permission, s),
                };
            })
            .map_err(|e| Refused::Store(e.to_string()))?;
        let record = self.record(app);
        let value = match setting {
            Setting::Never => "no",
            Setting::Always if permission == Permission::Notifications || !self.ours(app) => "yes",
            _ if permission == Permission::Notifications && self.ours(app) => "no",
            _ => "ask",
        };
        // Full access ignores all of this.
        let synced = portal_store::key(permission).is_none()
            || record.kind == Some(Kind::Full)
            || self.portal.set(permission, app, value).is_ok();
        let effect = if setting == Setting::Always {
            self.out.push(Out::Changed);
            let missing = self.instances.values().any(|i| {
                i.app == *app
                    && match permission {
                        Permission::Network => !i.got.network,
                        Permission::Files(f) => !i.got.folders.contains(&f),
                        _ => false,
                    }
            });
            if missing { Effect::NeedsRestart } else { Effect::Now }
        } else {
            self.take_away(app, permission)
        };
        // A portal store that didn't take the change may still say yes.
        Ok(if synced { effect } else { Effect::NeedsRestart })
    }

    /// "Stop": it has to ask again.
    pub fn stop(&mut self, app: &AppId, permission: Permission) -> Result<Effect, Refused> {
        self.set(app, permission, Setting::Ask)
    }

    /// "Take everything back".
    pub fn take_everything(&mut self, app: &AppId) -> Result<Effect, Refused> {
        let mut all = vec![
            Permission::Camera,
            Permission::Microphone,
            Permission::Screen,
            Permission::Clipboard,
            Permission::Network,
            Permission::Input,
            Permission::Location,
            Permission::Notifications,
        ];
        all.extend(Folder::ALL.map(Permission::Files));
        all.into_iter().try_fold(Effect::Now, |worst, p| Ok(worst.worse(self.set(app, p, Setting::Never)?)))
    }

    /// The user's password, five tries a minute.
    fn verify(&mut self, password: Option<&[u8]>) -> Result<(), Refused> {
        let now = self.clock.mono();
        let (count, until) = self.wrong.get(&()).copied().unwrap_or_default();
        if count >= 5 && now < until {
            return Err(Refused::Wait);
        }
        if !password.is_some_and(|p| self.password.check(p)) {
            if password.is_some() {
                self.wrong.insert((), (count + 1, now + 60_000));
            }
            return Err(Refused::Password);
        }
        self.wrong.clear();
        Ok(())
    }

    /// Moves an app into a box, or out of it. Out, for anything not known to
    /// be a package's, takes the user's password.
    pub fn set_kind(&mut self, app: &AppId, kind: Kind, password: Option<&[u8]>) -> Result<Effect, Refused> {
        let ask = kind == Kind::Full && self.store.app(app).is_none_or(Record::needs_password);
        if ask {
            self.verify(password)?;
        }
        self.store
            .update(app, |r| {
                r.kind = Some(kind);
                r.full_approved |= ask;
            })
            .map_err(|e| Refused::Store(e.to_string()))?;
        self.out.push(Out::Changed);
        Ok(if self.instances.values().any(|i| i.app == *app && i.got.kind != kind) { Effect::NeedsRestart } else { Effect::Now })
    }

    /// The named risks and needs of one app, with no password given.
    pub fn set_flags(&mut self, app: &AppId, x11: bool, userns: bool, gpu: bool) -> Result<Effect, Refused> {
        self.set_risks(app, x11, userns, gpu, None)
    }

    /// Turning x11 or user namespaces on weakens the box: for anything not
    /// known to be a package's, that takes the password too.
    pub fn set_risks(&mut self, app: &AppId, x11: bool, userns: bool, gpu: bool, password: Option<&[u8]>) -> Result<Effect, Refused> {
        let record = self.record(app);
        let ask = (x11 && !record.x11 || userns && !record.userns) && record.needs_password();
        if ask {
            self.verify(password)?;
        }
        self.store
            .update(app, |r| {
                (r.x11, r.userns, r.gpu) = (x11, userns, gpu);
                r.risks_approved |= ask;
            })
            .map_err(|e| Refused::Store(e.to_string()))?;
        self.out.push(Out::Changed);
        Ok(if self.instances.values().any(|i| i.app == *app) { Effect::NeedsRestart } else { Effect::Now })
    }

    /// Drops everything remembered about an app, so that its next start asks
    /// as a first one does. The activity log stays, and so does the app's own
    /// data. Only a box is seen to run; a full-access program is not.
    pub fn forget(&mut self, app: &AppId) -> Result<(), Refused> {
        if self.instances.values().any(|i| i.app == *app) || self.in_use.iter().any(|u| u.app == *app) {
            return Err(Refused::Running);
        }
        if let Some(why) = self.store.broken() {
            return Err(Refused::Store(format!("the permission store is broken: {why}")));
        }
        // The portals' own answers would outlive the record.
        for p in [Permission::Camera, Permission::Microphone, Permission::Screen, Permission::Notifications] {
            let cleared = match self.portal.get(p, app) {
                Ok(Some(v)) if v != "ask" => self.portal.set(p, app, "ask"),
                other => other.map(|_| ()),
            };
            cleared.map_err(|_| Refused::Store("the portals' permission store can't be written".into()))?;
        }
        while let Some(index) = self.pending.iter().position(|p| p.q.app == *app) {
            self.finish(index, false);
        }
        self.store.remove(app).map_err(|e| Refused::Store(e.to_string()))?;
        self.while_open.retain(|(a, _)| a != app);
        self.given.retain(|(a, _)| a != app);
        self.show_next();
        self.out.push(Out::Changed);
        Ok(())
    }

    pub fn reset_store(&mut self) -> Result<(), Refused> {
        self.store.reset().map_err(|e| Refused::Store(e.to_string()))?;
        self.out.push(Out::Changed);
        Ok(())
    }

    pub fn activity(&mut self) -> Vec<Entry> {
        let now = self.clock.unix();
        self.log.entries(now)
    }
}

pub fn random_u64() -> u64 {
    let mut b = [0u8; 8];
    // getrandom can't fail for eight bytes once the system is up.
    let n = unsafe { libc::getrandom(b.as_mut_ptr().cast(), b.len(), 0) };
    assert_eq!(n, 8, "no randomness");
    u64::from_le_bytes(b)
}
