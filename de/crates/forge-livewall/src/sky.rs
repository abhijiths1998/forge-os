//! Where the sun and moon are, for shaders that follow the day (`uHour`,
//! `uSun`, `uMoon`). No network: the place is `[live] place` ("lat,lon"), else
//! the system timezone's city from the tz database's tables, else a guess
//! from the UTC offset. The formulas are the low-precision ones of the
//! Astronomical Almanac: the sun to a few hundredths of a degree, the moon to
//! about one.

use std::time::{Duration, SystemTime};

use chrono::{DateTime, Local, Offset, Timelike, Utc};

const ZONEINFO: &str = "/usr/share/zoneinfo";
/// The sun's centre is this far below the horizon at sunrise and sunset:
/// 0.567° of refraction and the disc's own radius.
const SUN_HORIZON: f64 = -0.833;
/// The same for the moon, whose parallax lifts the line.
const MOON_HORIZON: f64 = 0.125;
/// How often the timezone is looked at again.
const RECHECK: Duration = Duration::from_secs(30);

/// Where on Earth (degrees, north and east positive), and how that was found.
#[derive(Debug, Clone, PartialEq)]
pub struct Place {
    pub lat: f64,
    pub lon: f64,
    pub from: String,
}

/// The sky uniforms, as the shader gets them.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct Uniforms {
    /// `uHour`: the local clock, 0-24.
    pub hour: f32,
    /// `uSun`: x is 0 at sunrise, 0.5 at noon, 1 at sunset; y the elevation.
    pub sun: [f32; 2],
    /// `uMoon`: x and y likewise; z the phase (0 new, 0.5 full).
    pub moon: [f32; 3],
}

/// The system timezone's name: `$TZ` if it names one, else where
/// /etc/localtime points.
pub fn zone_name() -> Option<String> {
    if let Ok(tz) = std::env::var("TZ") {
        let tz = tz.strip_prefix(':').unwrap_or(&tz);
        if let Some(name) = name_of(tz).filter(|n| is_zone(n)) {
            return Some(name);
        }
    }
    let target = std::fs::read_link("/etc/localtime").ok()?;
    name_of(&target.to_string_lossy()).filter(|n| is_zone(n))
}

/// "Asia/Tokyo" from itself or from a path into the tz database.
fn name_of(s: &str) -> Option<String> {
    let name = match s.split_once("zoneinfo/") {
        Some((_, n)) => n,
        None if s.starts_with('/') => return None,
        None => s,
    };
    let name = name.strip_prefix("posix/").or_else(|| name.strip_prefix("right/")).unwrap_or(name);
    (!name.is_empty()).then(|| name.to_string())
}

pub fn is_zone(name: &str) -> bool {
    !name.starts_with('/') && !name.contains("..") && std::path::Path::new(ZONEINFO).join(name).is_file()
}

/// ISO 6709 "±DDMM±DDDMM" or "±DDMMSS±DDDMMSS", as the zone tables write it.
fn parse_iso6709(s: &str) -> Option<(f64, f64)> {
    let split = s.get(1..)?.find(['+', '-'])? + 1;
    let angle = |part: &str, degrees: usize| -> Option<f64> {
        let sign = match part.get(..1)? {
            "+" => 1.0,
            "-" => -1.0,
            _ => return None,
        };
        let d = part.get(1..)?;
        if !d.bytes().all(|b| b.is_ascii_digit()) || (d.len() != degrees + 2 && d.len() != degrees + 4) {
            return None;
        }
        let num = |r: std::ops::Range<usize>| d.get(r).map_or(Some(0.0), |t| t.parse::<f64>().ok());
        Some(sign * (num(0..degrees)? + num(degrees..degrees + 2)? / 60.0 + num(degrees + 2..degrees + 4)? / 3600.0))
    };
    Some((angle(&s[..split], 2)?, angle(&s[split..], 3)?))
}

/// The coordinates of `zone` in a zone.tab or zone1970.tab.
fn in_table(table: &str, zone: &str) -> Option<(f64, f64)> {
    table.lines().filter(|l| !l.starts_with('#')).find_map(|l| {
        let mut f = l.split('\t');
        let (_, coords, name) = (f.next()?, f.next()?, f.next()?);
        (name == zone).then(|| parse_iso6709(coords)).flatten()
    })
}

/// The zone `alias` stands for, from tzdata.zi's "L target alias" lines.
fn alias_target<'a>(tzdata: &'a str, alias: &str) -> Option<&'a str> {
    tzdata.lines().find_map(|l| {
        let mut f = l.split_whitespace();
        match (f.next(), f.next(), f.next()) {
            (Some("L"), Some(target), Some(name)) if name == alias => Some(target),
            _ => None,
        }
    })
}

fn zone_coords(tables: &[String], tzdata: &str, zone: &str) -> Option<(f64, f64)> {
    let find = |z: &str| tables.iter().find_map(|t| in_table(t, z));
    find(zone).or_else(|| find(alias_target(tzdata, zone)?))
}

/// The place: `setting` ("lat,lon") if it is a good one, else the zone's
/// city, else 25° N at the longitude the UTC offset suggests.
pub fn place(setting: Option<&str>, zone: Option<&str>, offset_seconds: i32) -> Place {
    if let Some((lat, lon)) = setting.and_then(|s| forge_wallpaper::live::parse_place(s).ok()) {
        return Place { lat, lon, from: "set".into() };
    }
    if let Some(zone) = zone {
        let read = |n: &str| std::fs::read_to_string(format!("{ZONEINFO}/{n}")).unwrap_or_default();
        let tables = [read("zone1970.tab"), read("zone.tab")];
        if let Some((lat, lon)) = zone_coords(&tables, &read("tzdata.zi"), zone) {
            return Place { lat, lon, from: format!("timezone {zone}") };
        }
    }
    let lon = wrap(15.0 * offset_seconds as f64 / 3600.0);
    Place { lat: 25.0, lon, from: "guessed from the UTC offset".into() }
}

/// The local offset from UTC now, in seconds (chrono notices a changed
/// timezone within a second).
pub fn local_offset() -> i32 {
    Local::now().offset().fix().local_minus_utc()
}

/// The running clock: the sky now, with the place followed as the timezone
/// changes.
pub struct Clock {
    setting: Option<String>,
    place: Place,
    checked: SystemTime,
}

impl Clock {
    pub fn new(setting: Option<String>) -> Clock {
        let place = place(setting.as_deref(), zone_name().as_deref(), local_offset());
        Clock { setting, place, checked: SystemTime::now() }
    }

    pub fn place(&mut self) -> &Place {
        // Wall time, so waking from sleep looks again at once.
        if self.checked.elapsed().map_or(true, |e| e >= RECHECK) {
            *self = Clock::new(self.setting.take());
        }
        &self.place
    }

    pub fn now(&mut self) -> Uniforms {
        let now = Local::now();
        let hour = now.num_seconds_from_midnight() as f64 / 3600.0;
        uniforms(self.place(), now.with_timezone(&Utc), hour)
    }
}

/// The uniforms at `place` and instant `at`, `hour` being the local clock.
pub fn uniforms(place: &Place, at: DateTime<Utc>, hour: f64) -> Uniforms {
    let days = days_since_j2000(at);
    let sun = sun(place, days);
    let moon = moon(place, days);
    Uniforms {
        hour: hour as f32,
        sun: [sun.x() as f32, sun.elevation as f32],
        moon: [moon.x() as f32, moon.elevation as f32, phase(days) as f32],
    }
}

/// Days (and fraction) since 2000-01-01 12:00 UTC.
pub fn days_since_j2000(at: DateTime<Utc>) -> f64 {
    at.timestamp_millis() as f64 / 86_400_000.0 - 10_957.5
}

/// A body as seen from the place.
#[derive(Debug, Clone, Copy)]
pub struct Seen {
    /// Degrees above the horizon, refraction included.
    pub elevation: f64,
    /// Degrees past its highest point, -180 to 180.
    pub hour_angle: f64,
    /// Cosine of the hour angle of rising and setting: beyond ±1 it does
    /// neither that day.
    pub rise_cos: f64,
}

impl Seen {
    /// The hour angle of rising and setting, kept sensible near the poles.
    pub fn half_day(&self) -> f64 {
        self.rise_cos.clamp(-1.0, 1.0).acos().to_degrees().clamp(15.0, 165.0)
    }

    /// 0 at rising, 0.5 at the highest, 1 at setting, linear past both.
    pub fn x(&self) -> f64 {
        0.5 + self.hour_angle / (2.0 * self.half_day())
    }
}

fn wrap(degrees: f64) -> f64 {
    let d = degrees.rem_euclid(360.0);
    if d > 180.0 { d - 360.0 } else { d }
}

fn sin(d: f64) -> f64 {
    d.to_radians().sin()
}

fn cos(d: f64) -> f64 {
    d.to_radians().cos()
}

/// The ecliptic's tilt.
fn obliquity(days: f64) -> f64 {
    23.439 - 0.000_000_4 * days
}

/// The sun's ecliptic longitude (it carries the equation of time).
fn sun_longitude(days: f64) -> f64 {
    let l = 280.460 + 0.985_647_4 * days;
    let g = 357.528 + 0.985_600_3 * days;
    (l + 1.915 * sin(g) + 0.020 * sin(2.0 * g)).rem_euclid(360.0)
}

fn moon_position(days: f64) -> (f64, f64) {
    let t = days / 36_525.0;
    let a = |base: f64, rate: f64| sin(base + rate * t);
    let lon = 218.32 + 481_267.881 * t + 6.29 * a(134.9, 477_198.85) - 1.27 * a(259.2, -413_335.38)
        + 0.66 * a(235.7, 890_534.23)
        + 0.21 * a(269.9, 954_397.70)
        - 0.19 * a(357.5, 35_999.05)
        - 0.11 * a(186.6, 966_404.05);
    let lat = 5.13 * a(93.3, 483_202.03) + 0.28 * a(228.2, 960_400.87) - 0.28 * a(318.3, 6_003.18) - 0.17 * a(217.6, -407_332.20);
    (lon.rem_euclid(360.0), lat)
}

/// 0 new, 0.5 full, towards 1 new again.
pub fn phase(days: f64) -> f64 {
    (moon_position(days).0 - sun_longitude(days)).rem_euclid(360.0) / 360.0
}

/// From ecliptic coordinates to height and hour angle at the place.
fn seen(place: &Place, days: f64, lon: f64, lat: f64, horizon: f64, parallax: f64) -> Seen {
    let e = obliquity(days);
    let ra = (sin(lon) * cos(e) - lat.to_radians().tan() * sin(e)).atan2(cos(lon)).to_degrees();
    let dec = (sin(lat) * cos(e) + cos(lat) * sin(e) * sin(lon)).asin().to_degrees();
    let sidereal = 280.460_618_37 + 360.985_647_366_29 * days;
    let hour_angle = wrap(sidereal + place.lon - ra);
    let h = (sin(place.lat) * sin(dec) + cos(place.lat) * cos(dec) * cos(hour_angle)).asin().to_degrees();
    let h = h - parallax * cos(h);
    // Bennett's refraction, held at its value just under the horizon.
    let low = h.max(-1.0);
    let refraction = (1.02 / (low + 10.3 / (low + 5.11)).to_radians().tan() / 60.0).max(0.0);
    // cos(pole) is never quite 0, so this stays finite.
    let rise_cos = (sin(horizon) - sin(place.lat) * sin(dec)) / (cos(place.lat) * cos(dec)).max(1e-9);
    Seen { elevation: h + refraction, hour_angle, rise_cos }
}

pub fn sun(place: &Place, days: f64) -> Seen {
    seen(place, days, sun_longitude(days), 0.0, SUN_HORIZON, 0.0)
}

pub fn moon(place: &Place, days: f64) -> Seen {
    let (lon, lat) = moon_position(days);
    seen(place, days, lon, lat, MOON_HORIZON, 0.95)
}

/// Solar noon, and sunrise and sunset if there are any, for the day around
/// `midday` (days since J2000, about local noon).
pub fn sun_times(place: &Place, midday: f64) -> (Option<f64>, f64, Option<f64>) {
    let mut noon = midday;
    for _ in 0..4 {
        noon -= sun(place, noon).hour_angle / 360.0;
    }
    // side: -1 rising, 1 setting.
    let event = |side: f64| {
        let mut t = noon + side * sun(place, noon).half_day() / 360.0;
        for _ in 0..4 {
            let s = sun(place, t);
            if s.rise_cos.abs() > 1.0 {
                return None;
            }
            t -= wrap(s.hour_angle - side * s.rise_cos.acos().to_degrees()) / 360.0;
        }
        Some(t)
    };
    (event(-1.0), noon, event(1.0))
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{NaiveDateTime, TimeDelta};

    fn utc(s: &str) -> DateTime<Utc> {
        NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M").unwrap().and_utc()
    }

    fn at(lat: f64, lon: f64) -> Place {
        Place { lat, lon, from: String::new() }
    }

    /// Sunrise and sunset on `date` within four minutes of those given (local,
    /// `offset` hours from UTC).
    fn check(p: &Place, date: &str, offset: f64, rise: &str, set: &str) {
        let shift = TimeDelta::seconds((offset * 3600.0) as i64);
        let midday = days_since_j2000(utc(&format!("{date} 12:00")) - shift);
        let (r, _, s) = sun_times(p, midday);
        for (got, want) in [(r, rise), (s, set)] {
            let want = days_since_j2000(utc(&format!("{date} {want}")) - shift);
            let off = (got.expect("the sun rises and sets") - want) * 1440.0;
            assert!(off.abs() <= 4.0, "{date} at {},{}: {off:.1} minutes off", p.lat, p.lon);
        }
    }

    #[test]
    fn sunrise_and_sunset_around_the_world() {
        check(&at(22.5333, 88.3667), "2026-12-28", 5.5, "06:17", "17:00");
        let london = at(51.5083, -0.1253);
        check(&london, "2026-06-21", 1.0, "04:43", "21:21");
        check(&london, "2026-12-21", 0.0, "08:04", "15:53");
        let sydney = at(-33.8667, 151.2167);
        check(&sydney, "2026-12-21", 11.0, "05:41", "20:05");
        check(&sydney, "2026-06-21", 10.0, "07:00", "16:54");
        check(&at(0.0, 0.0), "2026-03-20", 0.0, "06:04", "18:11");
    }

    #[test]
    fn the_uniforms_follow_the_day() {
        let kolkata = at(22.5333, 88.3667);
        let x = |t: &str| uniforms(&kolkata, utc(t), 0.0).sun;
        // 06:17, about 11:39 and 17:00 IST.
        assert!(x("2026-12-28 00:47")[0].abs() < 0.02);
        assert!((x("2026-12-28 06:09")[0] - 0.5).abs() < 0.02 && x("2026-12-28 06:09")[1] > 43.0);
        assert!((x("2026-12-28 11:30")[0] - 1.0).abs() < 0.02 && x("2026-12-28 11:30")[1].abs() < 1.0);
        assert!(x("2026-12-28 18:30")[1] < -50.0);
    }

    #[test]
    fn polar_night_and_midnight_sun_stay_finite() {
        let tromso = at(69.6492, 18.9553);
        for (date, lat) in [("2026-12-21", tromso.lat), ("2026-06-21", tromso.lat), ("2026-06-21", 90.0), ("2026-12-21", -90.0)] {
            let p = at(lat, tromso.lon);
            let (rise, _, set) = sun_times(&p, days_since_j2000(utc(&format!("{date} 11:00"))));
            assert!(rise.is_none() && set.is_none());
            for h in ["00:00", "06:00", "11:00", "18:00"] {
                let u = uniforms(&p, utc(&format!("{date} {h}")), 0.0);
                assert!(u.sun.iter().chain(&u.moon).all(|v| v.is_finite()), "{u:?}");
            }
        }
        // Polar night: the noon sun is under the horizon.
        assert!(uniforms(&tromso, utc("2026-12-21 10:45"), 0.0).sun[1] < 0.0);
    }

    #[test]
    fn moon_phases() {
        let full = phase(days_since_j2000(utc("2026-12-24 01:28")));
        assert!((full - 0.5).abs() < 0.01, "{full}");
        // The solar eclipse of August 2026: a new moon.
        let new = phase(days_since_j2000(utc("2026-08-12 17:37")));
        assert!(!(0.01..=0.99).contains(&new), "{new}");
        // A full moon is up at midnight.
        let u = uniforms(&at(22.5333, 88.3667), utc("2026-12-23 18:30"), 0.0);
        assert!(u.moon[1] > 45.0, "{u:?}");
    }

    #[test]
    fn zone_tables() {
        assert_eq!(parse_iso6709("+2232+08822"), Some((22.0 + 32.0 / 60.0, 88.0 + 22.0 / 60.0)));
        let (lat, lon) = parse_iso6709("-690022+0393524").unwrap();
        assert!((lat + 69.006_11).abs() < 1e-4 && (lon - 39.59).abs() < 1e-4);
        assert_eq!(parse_iso6709("+22+088"), None);
        assert_eq!(parse_iso6709("garbage"), None);
        let tables = ["# c\nIN\t+2232+08822\tAsia/Kolkata\n".to_string(), "NO\t+5955+01045\tEurope/Oslo\tcomment\n".to_string()];
        let tz = "# x\nL Asia/Kolkata Asia/Calcutta\n";
        assert!(zone_coords(&tables, tz, "Europe/Oslo").is_some());
        assert_eq!(zone_coords(&tables, tz, "Asia/Calcutta"), zone_coords(&tables, tz, "Asia/Kolkata"));
        assert_eq!(zone_coords(&tables, tz, "Etc/UTC"), None);
        assert_eq!(name_of("/usr/share/zoneinfo/Asia/Kolkata").as_deref(), Some("Asia/Kolkata"));
        assert_eq!(name_of("../usr/share/zoneinfo/posix/UTC").as_deref(), Some("UTC"));
    }

    #[test]
    fn places() {
        let set = place(Some("12.97, 77.59"), Some("Asia/Tokyo"), 0);
        assert_eq!((set.lat, set.lon), (12.97, 77.59));
        let guess = place(Some("nonsense"), Some("Etc/UTC"), 5 * 3600 + 1800);
        assert_eq!((guess.lat, guess.lon), (25.0, 82.5));
        assert_eq!(place(None, None, 14 * 3600).lon, -150.0);
    }

    /// The only test that reads or writes `TZ`: a changed timezone moves the
    /// offset, the zone and the running clock's place.
    #[test]
    fn a_changed_timezone_is_noticed() {
        // SAFETY: no other test in this crate reads the local timezone.
        let tz = |v: &str| unsafe { std::env::set_var("TZ", v) };
        tz("Asia/Tokyo");
        assert_eq!(local_offset(), 9 * 3600);
        let mut clock = Clock::new(None);
        assert_eq!(clock.place().from, "timezone Asia/Tokyo");
        tz(":Asia/Calcutta");
        // chrono looks again after a second.
        std::thread::sleep(Duration::from_millis(1100));
        assert_eq!(local_offset(), 5 * 3600 + 1800);
        assert_eq!(zone_name().as_deref(), Some("Asia/Calcutta"));
        clock.checked -= RECHECK;
        assert!((clock.place().lon - 88.37).abs() < 0.1);
    }
}
