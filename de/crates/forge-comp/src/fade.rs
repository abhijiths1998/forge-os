//! Changing the wallpaper without ever showing nothing: which picture is
//! wanted, decoded and on screen, the crossfade between two, and the accent
//! and tint that move with it. No GPU and no file system here, so it can be
//! tested: `D` is a decoded picture, `T` a texture, `K` a screen size.

use std::{
    collections::HashMap,
    hash::Hash,
    path::PathBuf,
    time::{Duration, Instant, SystemTime},
};

use crate::theme::Rgba;

pub const FADE_MS: u64 = 600;
/// How long new colours wait for the picture they belong to.
const HOLD: Duration = Duration::from_secs(3);

/// How long a fade takes at the theme's animation speed; zero when off.
pub fn duration(speed: f32) -> Duration {
    if speed <= 0.0 { Duration::ZERO } else { Duration::from_secs_f64(FADE_MS as f64 / 1000.0 / speed as f64) }
}

/// A gentle start and end.
pub fn ease(t: f32) -> f32 {
    0.5 - 0.5 * (t.clamp(0.0, 1.0) * std::f32::consts::PI).cos()
}

/// How far along a fade is, 0 to 1.
fn progress(start: Instant, dur: Duration, now: Instant) -> f32 {
    if dur.is_zero() {
        return 1.0;
    }
    (now.saturating_duration_since(start).as_secs_f32() / dur.as_secs_f32()).min(1.0)
}

/// A file as it was: a picture that failed is tried again only once this
/// (or its path) is different.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Stamp {
    pub modified: Option<SystemTime>,
    pub len: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Source {
    pub path: PathBuf,
    pub stamp: Stamp,
}

/// One picture to decode for one size.
#[derive(Clone, Debug)]
pub struct Job<K> {
    pub key: K,
    pub generation: u64,
    pub source: Source,
}

struct Fade<T> {
    from: T,
    start: Instant,
    dur: Duration,
    serial: u64,
}

struct Slot<T> {
    source: Source,
    generation: u64,
    tex: T,
    fade: Option<Fade<T>>,
}

/// What a screen of one size shows now.
pub struct View<'a, T> {
    pub to: &'a T,
    /// The picture being left, under `to`, while fading.
    pub from: Option<&'a T>,
    /// How much of `to` shows (eased).
    pub t: f32,
    /// Which fade this is, so the glass knows a new one.
    pub serial: u64,
}

#[derive(Debug, PartialEq)]
pub enum Outcome {
    /// Decoded: upload it (`take_ready`).
    Ready,
    /// Not wanted any more, or the file changed meanwhile.
    Stale,
    /// Couldn't be loaded; the caller says so once.
    Failed(PathBuf),
}

pub struct Pictures<K, D, T> {
    /// The pictures that would do, best first.
    candidates: Vec<Source>,
    wanted: Option<(Source, u64)>,
    generations: u64,
    bad: Vec<Source>,
    job: Option<Job<K>>,
    ready: Option<(Job<K>, D)>,
    /// Taken by `take_ready` and not on screen yet.
    uploading: bool,
    slots: HashMap<K, Slot<T>>,
    serials: u64,
}

impl<K: Copy + Eq + Hash, D, T: Clone> Default for Pictures<K, D, T> {
    fn default() -> Self {
        Pictures { candidates: Vec::new(), wanted: None, generations: 0, bad: Vec::new(), job: None, ready: None, uploading: false, slots: HashMap::new(), serials: 0 }
    }
}

impl<K: Copy + Eq + Hash, D, T: Clone> Pictures<K, D, T> {
    /// The pictures that would do now, best first (only files that exist).
    pub fn set(&mut self, candidates: Vec<Source>) {
        self.candidates = candidates;
        // The one asked for is broken: what's on screen is better than the
        // next one.
        if self.candidates.first().is_some_and(|c| self.bad.contains(c)) && !self.slots.is_empty() {
            return;
        }
        let Some(pick) = self.candidates.iter().find(|c| !self.bad.contains(c)).cloned() else { return };
        if self.wanted.as_ref().is_some_and(|(s, _)| *s == pick) {
            return;
        }
        // Back to one that's still on screen: nothing to decode.
        let shown = self.slots.values().find(|s| s.source == pick).map(|s| s.generation);
        let generation = shown.unwrap_or_else(|| {
            self.generations += 1;
            self.generations
        });
        self.wanted = Some((pick, generation));
        self.ready = None;
    }

    /// The file asked for, to watch for changes.
    pub fn asked(&self) -> Option<&Source> {
        self.candidates.first()
    }

    /// The next picture to decode for the screen sizes in use: one at a time,
    /// so a run of changes can't pile up threads and memory.
    pub fn next_job(&mut self, keys: &[K]) -> Option<Job<K>> {
        if self.job.is_some() || self.ready.is_some() || self.uploading {
            return None;
        }
        let (source, generation) = self.wanted.as_ref()?;
        if self.bad.contains(source) {
            return None;
        }
        let key = *keys.iter().find(|k| self.slots.get(*k).is_none_or(|s| s.generation != *generation))?;
        let job = Job { key, generation: *generation, source: source.clone() };
        self.job = Some(job.clone());
        Some(job)
    }

    /// The decode came back (None: it failed, or its thread did). `now` is
    /// the file as it is now.
    pub fn finished(&mut self, decoded: Option<D>, now: Option<Stamp>) -> Outcome {
        let Some(job) = self.job.take() else { return Outcome::Stale };
        if self.wanted.as_ref().is_none_or(|(_, g)| *g != job.generation) {
            return Outcome::Stale;
        }
        // Replaced while it was read: read the new one.
        if let Some(stamp) = now.filter(|s| *s != job.source.stamp) {
            self.generations += 1;
            let source = Source { path: job.source.path.clone(), stamp };
            if let Some(first) = self.candidates.iter_mut().find(|c| c.path == source.path) {
                *first = source.clone();
            }
            self.wanted = Some((source, self.generations));
            return Outcome::Stale;
        }
        match decoded {
            Some(d) => {
                self.ready = Some((job, d));
                Outcome::Ready
            }
            None => self.failed(job.source),
        }
    }

    /// `source` can't be shown (decoding, or the upload after it).
    pub fn failed(&mut self, source: Source) -> Outcome {
        let path = source.path.clone();
        self.bad.retain(|b| b.path != path);
        self.bad.push(source);
        self.ready = None;
        self.uploading = false;
        match self.slots.values().max_by_key(|s| s.generation) {
            // Keep the picture on screen (and use it for other sizes).
            Some(s) => self.wanted = Some((s.source.clone(), s.generation)),
            None => {
                self.wanted = None;
                let candidates = std::mem::take(&mut self.candidates);
                self.set(candidates);
            }
        }
        Outcome::Failed(path)
    }

    /// The decoded picture waiting to be uploaded. Nothing else is decoded
    /// until `show` (or `failed`) says what became of it.
    pub fn take_ready(&mut self) -> Option<(Job<K>, D)> {
        let ready = self.ready.take();
        self.uploading |= ready.is_some();
        ready
    }

    /// Puts an uploaded picture on screen, fading from what is there over
    /// `dur` (zero: a cut). A change during a fade starts from the mix on
    /// screen, which `bake` makes into one texture. Sizes not in `keys` are
    /// forgotten.
    pub fn show(&mut self, job: Job<K>, tex: T, keys: &[K], now: Instant, dur: Duration, bake: impl FnOnce(&T, &T, f32) -> Option<T>) {
        self.uploading = false;
        // What this screen shows now: its own picture, or another size's.
        let here = self.slots.get(&job.key).or_else(|| self.slots.values().max_by_key(|s| s.generation));
        let from = here.filter(|s| s.generation != job.generation && !dur.is_zero()).map(|s| match &s.fade {
            Some(f) if progress(f.start, f.dur, now) < 1.0 => bake(&f.from, &s.tex, ease(progress(f.start, f.dur, now))).unwrap_or_else(|| s.tex.clone()),
            _ => s.tex.clone(),
        });
        let fade = from.map(|from| {
            self.serials += 1;
            Fade { from, start: now, dur, serial: self.serials }
        });
        self.slots.insert(job.key, Slot { source: job.source, generation: job.generation, tex, fade });
        self.slots.retain(|k, _| keys.contains(k));
    }

    /// Lets go of finished fades' old pictures. True while one still runs.
    pub fn tick(&mut self, now: Instant) -> bool {
        let mut fading = false;
        for s in self.slots.values_mut() {
            if s.fade.as_ref().is_some_and(|f| progress(f.start, f.dur, now) >= 1.0) {
                s.fade = None;
            }
            fading |= s.fade.is_some();
        }
        fading
    }

    /// What to draw on a screen of this size; before its own texture is
    /// ready, another size's (to be scaled). None only before the very first
    /// picture.
    pub fn view(&self, key: K, now: Instant) -> Option<(K, View<'_, T>)> {
        let (k, s) = self.slots.get_key_value(&key).or_else(|| self.slots.iter().max_by_key(|(_, s)| s.generation))?;
        let t = s.fade.as_ref().map_or(1.0, |f| ease(progress(f.start, f.dur, now)));
        let serial = s.fade.as_ref().map_or(0, |f| f.serial);
        Some((*k, View { to: &s.tex, from: s.fade.as_ref().map(|f| &f.from), t, serial }))
    }

    /// A new picture is on its way for one of these sizes.
    pub fn pending(&self, keys: &[K]) -> bool {
        let Some((source, generation)) = &self.wanted else { return false };
        !self.bad.contains(source) && keys.iter().any(|k| self.slots.get(k).is_none_or(|s| s.generation != *generation))
    }

    /// The time the running fade has left.
    pub fn left(&self, now: Instant) -> Option<Duration> {
        self.slots.values().filter_map(|s| s.fade.as_ref()).map(|f| (f.start + f.dur).saturating_duration_since(now)).max().filter(|d| !d.is_zero())
    }
}

// --- the accent and tint ------------------------------------------------------

/// The theme's colours that move with the wallpaper.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Tone {
    pub accent: Rgba,
    /// 1 dark, 0 light, between while blending.
    pub dark: f32,
}

impl Tone {
    fn mix(a: Tone, b: Tone, t: f32) -> Tone {
        let l = |a: f32, b: f32| a + (b - a) * t;
        let (x, y) = (a.accent, b.accent);
        Tone { accent: Rgba(l(x.0, y.0), l(x.1, y.1), l(x.2, y.2), l(x.3, y.3)), dark: l(a.dark, b.dark) }
    }
}

pub struct ToneFade {
    shown: Tone,
    from: Tone,
    to: Tone,
    since: Instant,
    /// None while waiting for the picture.
    running: Option<(Instant, Duration)>,
}

impl ToneFade {
    pub fn new(tone: Tone) -> Self {
        ToneFade { shown: tone, from: tone, to: tone, since: Instant::now(), running: None }
    }

    pub fn retarget(&mut self, to: Tone, now: Instant) {
        if to != self.to {
            (self.from, self.to, self.since, self.running) = (self.shown, to, now, None);
        }
    }

    /// The colours for this frame, and whether more frames are needed.
    /// With a picture still being decoded they wait for it; with one fading
    /// they end together.
    pub fn step(&mut self, now: Instant, picture_pending: bool, picture_left: Option<Duration>, full: Duration) -> (Tone, bool) {
        if self.shown == self.to {
            return (self.shown, false);
        }
        if self.running.is_none() {
            if picture_pending && picture_left.is_none() && !full.is_zero() && now.saturating_duration_since(self.since) < HOLD {
                return (self.shown, false);
            }
            self.running = Some((now, picture_left.map_or(full, |l| l.min(full))));
        }
        let (start, dur) = self.running.unwrap();
        let t = progress(start, dur, now);
        self.shown = if t >= 1.0 { self.to } else { Tone::mix(self.from, self.to, ease(t)) };
        (self.shown, t < 1.0)
    }

    pub fn shown(&self) -> Tone {
        self.shown
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    type P = Pictures<u32, &'static str, String>;

    fn src(name: &str, stamp: u64) -> Source {
        Source { path: name.into(), stamp: Stamp { modified: None, len: stamp } }
    }

    fn ms(n: u64) -> Duration {
        Duration::from_millis(n)
    }

    const DUR: Duration = Duration::from_millis(600);

    /// Decodes and uploads what's wanted for key 1.
    fn load(p: &mut P, now: Instant, dur: Duration) {
        let job = p.next_job(&[1]).expect("a job");
        let stamp = job.source.stamp;
        assert_eq!(p.finished(Some("pixels"), Some(stamp)), Outcome::Ready);
        let (job, _) = p.take_ready().unwrap();
        let name = job.source.path.display().to_string();
        p.show(job, name, &[1], now, dur, |a, b, t| Some(format!("{a}+{b}@{t:.1}")));
    }

    fn on_screen(p: &P, now: Instant) -> (String, Option<String>, f32) {
        let (_, v) = p.view(1, now).expect("never nothing");
        (v.to.clone(), v.from.cloned(), v.t)
    }

    #[test]
    fn the_old_picture_stays_until_the_new_one_is_ready_then_fades() {
        let mut p = P::default();
        let t0 = Instant::now();
        assert!(p.view(1, t0).is_none());
        p.set(vec![src("a", 1)]);
        load(&mut p, t0, DUR);
        assert_eq!(on_screen(&p, t0), ("a".into(), None, 1.0));
        p.set(vec![src("b", 1)]);
        assert!(p.pending(&[1]));
        let job = p.next_job(&[1]).unwrap();
        assert_eq!(on_screen(&p, t0).0, "a");
        assert_eq!(p.finished(Some("pixels"), Some(job.source.stamp)), Outcome::Ready);
        let (job, _) = p.take_ready().unwrap();
        p.show(job, "b".into(), &[1], t0, DUR, |_, _, _| panic!("nothing to bake"));
        assert_eq!(on_screen(&p, t0), ("b".into(), Some("a".into()), 0.0));
        let (_, _, t) = on_screen(&p, t0 + ms(300));
        assert!((t - 0.5).abs() < 1e-3);
        assert_eq!(p.left(t0 + ms(200)), Some(ms(400)));
        assert!(p.tick(t0 + ms(599)));
        assert!(!p.tick(t0 + ms(600)), "the old one is let go");
        assert_eq!(on_screen(&p, t0 + ms(600)), ("b".into(), None, 1.0));
        assert!(!p.pending(&[1]) && p.next_job(&[1]).is_none(), "idle again");
    }

    #[test]
    fn a_late_decode_of_an_old_picture_is_dropped() {
        let mut p = P::default();
        let t0 = Instant::now();
        p.set(vec![src("a", 1)]);
        load(&mut p, t0, DUR);
        p.set(vec![src("b", 1)]);
        let b = p.next_job(&[1]).unwrap();
        p.set(vec![src("c", 1)]);
        assert!(p.next_job(&[1]).is_none(), "one decode at a time");
        assert_eq!(p.finished(Some("b"), Some(b.source.stamp)), Outcome::Stale);
        assert!(p.take_ready().is_none());
        load(&mut p, t0, DUR);
        assert_eq!(on_screen(&p, t0).0, "c");
    }

    #[test]
    fn a_change_during_a_fade_starts_from_what_is_on_screen() {
        let mut p = P::default();
        let t0 = Instant::now();
        p.set(vec![src("a", 1)]);
        load(&mut p, t0, DUR);
        p.set(vec![src("b", 1)]);
        load(&mut p, t0, DUR);
        let first = p.view(1, t0).unwrap().1.serial;
        p.set(vec![src("c", 1)]);
        load(&mut p, t0 + ms(300), DUR);
        assert_eq!(on_screen(&p, t0 + ms(300)), ("c".into(), Some("a+b@0.5".into()), 0.0));
        assert_ne!(p.view(1, t0 + ms(300)).unwrap().1.serial, first);
    }

    #[test]
    fn a_broken_picture_is_tried_once_and_the_old_one_stays() {
        let mut p = P::default();
        let t0 = Instant::now();
        p.set(vec![src("a", 1)]);
        load(&mut p, t0, DUR);
        p.set(vec![src("broken", 0), src("fallback", 1)]);
        let job = p.next_job(&[1]).unwrap();
        assert_eq!(p.finished(None, Some(job.source.stamp)), Outcome::Failed("broken".into()));
        assert_eq!(on_screen(&p, t0).0, "a");
        // Asked for again, unchanged: no decode, frame after frame.
        p.set(vec![src("broken", 0), src("fallback", 1)]);
        assert!(!p.pending(&[1]));
        for _ in 0..3 {
            assert!(p.next_job(&[1]).is_none());
        }
        // A new screen size gets the picture on screen, not the broken one.
        assert_eq!(p.next_job(&[1, 2]).unwrap().source.path, PathBuf::from("a"));
    }

    #[test]
    fn at_the_start_a_broken_picture_gives_way_to_the_next() {
        let mut p = P::default();
        p.set(vec![src("broken", 0), src("fallback", 1)]);
        let job = p.next_job(&[1]).unwrap();
        assert_eq!(p.finished(None, Some(job.source.stamp)), Outcome::Failed("broken".into()));
        assert_eq!(p.next_job(&[1]).unwrap().source.path, PathBuf::from("fallback"));
        assert_eq!(p.finished(None, None), Outcome::Failed("fallback".into()), "deleted");
        assert!(p.next_job(&[1]).is_none(), "nothing left, no loop");
    }

    #[test]
    fn a_changed_file_is_tried_again() {
        let mut p = P::default();
        let t0 = Instant::now();
        p.set(vec![src("a", 1)]);
        load(&mut p, t0, DUR);
        p.set(vec![src("b", 1)]);
        let job = p.next_job(&[1]).unwrap();
        assert_eq!(p.finished(None, Some(job.source.stamp)), Outcome::Failed("b".into()));
        // The same path, written again.
        p.set(vec![src("b", 2)]);
        load(&mut p, t0, DUR);
        assert_eq!(on_screen(&p, t0).0, "b");
    }

    #[test]
    fn a_file_replaced_while_decoding_is_read_again() {
        let mut p = P::default();
        p.set(vec![src("a", 1)]);
        p.next_job(&[1]).unwrap();
        // Half written when read (it failed), whole now: not "bad".
        assert_eq!(p.finished(None, Some(src("a", 9).stamp)), Outcome::Stale);
        assert_eq!(p.next_job(&[1]).unwrap().source, src("a", 9));
    }

    #[test]
    fn a_new_size_borrows_the_old_texture_without_fading() {
        let mut p = P::default();
        let t0 = Instant::now();
        p.set(vec![src("a", 1)]);
        load(&mut p, t0, DUR);
        let (k, v) = p.view(2, t0).unwrap();
        assert_eq!((k, v.to.as_str()), (1, "a"), "scaled from the old size");
        let job = p.next_job(&[2]).unwrap();
        p.finished(Some("pixels"), Some(job.source.stamp));
        let (job, _) = p.take_ready().unwrap();
        p.show(job, "a@2".into(), &[2], t0, DUR, |_, _, _| None);
        let (k, v) = p.view(2, t0).unwrap();
        assert_eq!((k, v.from, p.view(1, t0).unwrap().0), (2, None, 2), "the old size is gone");
    }

    #[test]
    fn animations_off_cuts() {
        let mut p = P::default();
        let t0 = Instant::now();
        assert_eq!(duration(0.0), Duration::ZERO);
        assert_eq!(duration(1.0), DUR);
        assert_eq!(duration(2.0), ms(300));
        p.set(vec![src("a", 1)]);
        load(&mut p, t0, Duration::ZERO);
        p.set(vec![src("b", 1)]);
        load(&mut p, t0, Duration::ZERO);
        assert_eq!(on_screen(&p, t0), ("b".into(), None, 1.0));
        assert!(!p.tick(t0));
    }

    fn tone(v: f32) -> Tone {
        Tone { accent: Rgba(v, v, v, 1.0), dark: v }
    }

    #[test]
    fn colours_wait_for_the_picture_and_end_with_it() {
        let t0 = Instant::now();
        let mut f = ToneFade::new(tone(0.0));
        f.retarget(tone(1.0), t0);
        assert_eq!(f.step(t0, true, None, DUR), (tone(0.0), false), "held while decoding");
        // The picture fades: the colours run over what it has left.
        assert_eq!(f.step(t0 + ms(100), false, Some(DUR), DUR), (tone(0.0), true));
        let (mid, more) = f.step(t0 + ms(400), false, Some(ms(300)), DUR);
        assert!(more && (mid.dark - 0.5).abs() < 1e-3);
        assert_eq!(f.step(t0 + ms(700), false, None, DUR), (tone(1.0), false));
        // A decode that never comes doesn't hold them for ever; off: a cut.
        f.retarget(tone(0.0), t0);
        assert!(f.step(t0 + HOLD, true, None, DUR).1);
        f.retarget(tone(0.5), t0);
        assert_eq!(f.step(t0, true, None, Duration::ZERO), (tone(0.5), false));
    }
}
