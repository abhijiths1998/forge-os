//! Focus: the local-clock arithmetic hearth-daemon and hearthctl share (a
//! profile's schedule, "until 17:30", "45m"). The profiles themselves are in
//! forge.toml ([`crate::config::FocusProfile`]).

use crate::config::FocusProfile;

const DAYS: [&str; 7] = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"];

/// A moment on the local clock.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Local {
    pub year: i32,
    /// 1-12.
    pub month: u32,
    pub day: u32,
    pub hour: u32,
    pub minute: u32,
    /// 0: Monday.
    pub weekday: usize,
}

fn tm_of(ms: i64) -> libc::tm {
    let secs = ms.div_euclid(1000) as libc::time_t;
    // SAFETY: tm is plain data, and localtime_r only writes the one given.
    unsafe {
        let mut tm: libc::tm = std::mem::zeroed();
        libc::localtime_r(&secs, &mut tm);
        tm
    }
}

/// `ms` (Unix milliseconds) on the local clock.
pub fn local(ms: i64) -> Local {
    let tm = tm_of(ms);
    Local {
        year: tm.tm_year + 1900,
        month: tm.tm_mon as u32 + 1,
        day: tm.tm_mday as u32,
        hour: tm.tm_hour as u32,
        minute: tm.tm_min as u32,
        weekday: (tm.tm_wday as usize + 6) % 7,
    }
}

/// `hour:minute` on the local day `days` after the one `ms` falls on.
pub fn at(ms: i64, days: i32, hour: u32, minute: u32) -> i64 {
    let mut tm = tm_of(ms);
    tm.tm_mday += days;
    tm.tm_hour = hour as i32;
    tm.tm_min = minute as i32;
    tm.tm_sec = 0;
    // Summer time or not is for the library to say.
    tm.tm_isdst = -1;
    // SAFETY: mktime reads and normalises the one tm.
    unsafe { libc::mktime(&mut tm) as i64 * 1000 }
}

/// "17:30" as (17, 30).
pub fn parse_hm(s: &str) -> Option<(u32, u32)> {
    let (h, m) = s.trim().split_once(':')?;
    let digits = |x: &str| !x.is_empty() && x.len() <= 2 && x.bytes().all(|b| b.is_ascii_digit());
    if !digits(h) || !digits(m) || m.len() != 2 {
        return None;
    }
    let (h, m) = (h.parse().ok()?, m.parse().ok()?);
    (h < 24 && m < 60).then_some((h, m))
}

/// "45m", "1h", "1h30m" or "90" (minutes), as minutes. At most a week.
pub fn parse_minutes(s: &str) -> Option<u32> {
    let s = s.trim();
    let (hours, rest) = match s.split_once('h') {
        Some((h, rest)) => (h.parse::<u32>().ok()?, rest),
        None => (0, s),
    };
    let rest = rest.strip_suffix("min").or_else(|| rest.strip_suffix('m')).unwrap_or(rest);
    let minutes = if rest.is_empty() && s.contains('h') { 0 } else { rest.parse::<u32>().ok()? };
    let total = hours.checked_mul(60)?.checked_add(minutes)?;
    (1..=7 * 24 * 60).contains(&total).then_some(total)
}

/// The next time the local clock says `hour:minute`, after `now`.
pub fn next_at(now: i64, hour: u32, minute: u32) -> i64 {
    let today = at(now, 0, hour, minute);
    if today > now { today } else { at(now, 1, hour, minute) }
}

/// The profile's scheduled time of day, if it has one.
fn times(p: &FocusProfile) -> Option<((u32, u32), (u32, u32))> {
    let (start, end) = (parse_hm(&p.start)?, parse_hm(&p.end)?);
    (start != end && !p.days.is_empty()).then_some((start, end))
}

fn on_day(p: &FocusProfile, ms: i64) -> bool {
    let day = DAYS[local(ms).weekday];
    p.days.iter().any(|d| d.eq_ignore_ascii_case(day))
}

/// The scheduled stretch `now` is in: (start, end). One that ends before it
/// starts runs over midnight and belongs to the day it starts on.
pub fn window(p: &FocusProfile, now: i64) -> Option<(i64, i64)> {
    let (s, e) = times(p)?;
    [-1, 0].into_iter().find_map(|d| {
        let start = at(now, d, s.0, s.1);
        let end = at(now, d + i32::from(e < s), e.0, e.1);
        (on_day(p, at(now, d, 12, 0)) && start <= now && now < end).then_some((start, end))
    })
}

/// When the next scheduled stretch starts, within a week.
pub fn next_start(p: &FocusProfile, now: i64) -> Option<i64> {
    let (s, _) = times(p)?;
    (0..=7).filter(|d| on_day(p, at(now, *d, 12, 0))).map(|d| at(now, d, s.0, s.1)).find(|t| *t > now)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn profile(days: &[&str], start: &str, end: &str) -> FocusProfile {
        FocusProfile { days: days.iter().map(|d| d.to_string()).collect(), start: start.into(), end: end.into(), ..Default::default() }
    }

    /// Noon on a Wednesday, whatever the zone.
    fn wednesday() -> i64 {
        let now = 1_800_000_000_000;
        (0..7).map(|d| at(now, d, 12, 0)).find(|t| local(*t).weekday == 2).unwrap()
    }

    #[test]
    fn times_and_lengths() {
        assert_eq!(parse_hm("17:30"), Some((17, 30)));
        assert_eq!(parse_hm("7:05"), Some((7, 5)));
        for bad in ["", "17", "24:00", "12:60", "12:5", "-1:00", "a:00", "+1:00"] {
            assert_eq!(parse_hm(bad), None, "{bad}");
        }
        for (s, m) in [("45m", 45), ("90", 90), ("1h", 60), ("1h30m", 90), ("2h5", 125), ("25min", 25)] {
            assert_eq!(parse_minutes(s), Some(m), "{s}");
        }
        for bad in ["", "0", "0m", "m", "h", "-5", "200h", "x", "4294967295h"] {
            assert_eq!(parse_minutes(bad), None, "{bad}");
        }
    }

    #[test]
    fn until_a_time_is_today_or_tomorrow() {
        let noon = wednesday();
        assert_eq!(next_at(noon, 17, 30), noon + (5 * 60 + 30) * 60_000);
        let tomorrow = local(next_at(noon, 9, 0));
        assert_eq!((tomorrow.weekday, tomorrow.hour), (3, 9));
        assert_eq!(local(next_at(noon, 12, 0)).weekday, 3);
    }

    #[test]
    fn a_schedule_holds_on_its_days_between_its_times() {
        let noon = wednesday();
        let p = profile(&["wed"], "09:00", "17:00");
        assert_eq!(window(&p, noon), Some((at(noon, 0, 9, 0), at(noon, 0, 17, 0))));
        assert_eq!(window(&p, at(noon, 0, 9, 0)).map(|w| w.0), Some(at(noon, 0, 9, 0)));
        assert_eq!(window(&p, at(noon, 0, 17, 0)), None);
        assert_eq!(window(&p, at(noon, 1, 12, 0)), None);
        assert_eq!(next_start(&p, noon), Some(at(noon, 7, 9, 0)));
        assert_eq!(next_start(&p, at(noon, 0, 8, 0)), Some(at(noon, 0, 9, 0)));
        for p in [profile(&[], "09:00", "17:00"), profile(&["wed"], "09:00", "09:00"), profile(&["wed"], "", "")] {
            assert_eq!((window(&p, noon), next_start(&p, noon)), (None, None));
        }
    }

    #[test]
    fn over_midnight_belongs_to_the_day_it_starts() {
        let noon = wednesday();
        let p = profile(&["Wed"], "22:00", "02:00");
        let start = at(noon, 0, 22, 0);
        let end = at(noon, 1, 2, 0);
        assert_eq!(window(&p, at(noon, 0, 23, 0)), Some((start, end)));
        assert_eq!(window(&p, at(noon, 1, 1, 59)), Some((start, end)));
        assert_eq!(window(&p, at(noon, 0, 1, 0)), None);
        assert_eq!(window(&p, end), None);
    }
}
