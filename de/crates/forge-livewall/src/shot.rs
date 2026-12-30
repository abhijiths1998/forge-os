//! `--sky` and `--shot`: the sky in words, and one frame with no screen, for
//! any time and place. Neither changes a setting.

use chrono::{DateTime, Local, NaiveDateTime, SecondsFormat, TimeDelta, TimeZone, Timelike, Utc};

use std::time::Instant;

use glow::HasContext;

use crate::canvas::{self, Canvas};
use crate::gfx::{Gfx, Inputs, Shader};
use crate::sky;
use forge_wallpaper::live::{self, Kind};

/// The options both take, and whatever else was given.
struct Options {
    at: DateTime<Local>,
    place: sky::Place,
    size: (i32, i32),
    time: f32,
    /// No supersampling.
    raw: bool,
    bench: bool,
    rest: Vec<String>,
}

/// Reads the options. Call before any other thread: `--zone` sets `TZ`.
fn options(args: &[String]) -> Result<Options, String> {
    let (mut at, mut place, mut zone) = (None, None, None);
    let (mut size, mut time, mut rest) = ((1920, 1080), 8.0, Vec::new());
    let (mut raw, mut bench) = (false, false);
    let mut it = args.iter();
    while let Some(a) = it.next() {
        let mut value = || it.next().ok_or(format!("{a}: needs a value"));
        match a.as_str() {
            "--at" => at = Some(value()?.clone()),
            "--place" => {
                let v = value()?;
                live::parse_place(v)?;
                place = Some(v.clone());
            }
            "--zone" => zone = Some(value()?.clone()),
            "--size" => {
                let v = value()?;
                size = v
                    .split_once('x')
                    .and_then(|(w, h)| Some((w.parse().ok()?, h.parse().ok()?)))
                    .filter(|(w, h)| (1..=16384).contains(w) && (1..=16384).contains(h))
                    .ok_or(format!("{v}: a size is WIDTHxHEIGHT"))?;
            }
            "--time" => time = value()?.parse().map_err(|_| "--time: seconds")?,
            "--raw" => raw = true,
            "--bench" => bench = true,
            _ if a.starts_with("--") => return Err(format!("{a}? --at, --place, --zone, --size, --time, --raw, --bench")),
            _ => rest.push(a.clone()),
        }
    }
    if let Some(z) = &zone {
        if !sky::is_zone(z) {
            return Err(format!("{z}: no such timezone"));
        }
        // SAFETY: nothing else is running yet.
        unsafe { std::env::set_var("TZ", z) };
    }
    let at = match at {
        None => Local::now(),
        Some(s) => NaiveDateTime::parse_from_str(&s, "%Y-%m-%dT%H:%M")
            .or_else(|_| NaiveDateTime::parse_from_str(&s, "%Y-%m-%dT%H:%M:%S"))
            .ok()
            // The hour a clock change skips has no instant.
            .and_then(|n| Local.from_local_datetime(&n).earliest())
            .ok_or(format!("{s}: a time is 2026-12-28T18:30"))?,
    };
    // A zone asked for is a place asked for, over the setting.
    let setting = place.or_else(|| if zone.is_some() { None } else { forge_wallpaper::Settings::load().live.place });
    let place = sky::place(setting.as_deref(), sky::zone_name().as_deref(), at.offset().local_minus_utc());
    Ok(Options { at, place, size, time, raw, bench, rest })
}

fn uniforms(o: &Options) -> sky::Uniforms {
    sky::uniforms(&o.place, o.at.with_timezone(&Utc), o.at.num_seconds_from_midnight() as f64 / 3600.0)
}

pub fn sky(args: &[String]) -> Result<(), String> {
    let o = options(args)?;
    if let Some(extra) = o.rest.first() {
        return Err(format!("{extra}: --sky takes only options"));
    }
    let offset = TimeDelta::seconds(o.at.offset().local_minus_utc() as i64);
    let midday = o.at.date_naive().and_hms_opt(12, 0, 0).ok_or("no such date")?.and_utc() - offset;
    let (rise, noon, set) = sky::sun_times(&o.place, sky::days_since_j2000(midday));
    // Days since J2000 back to the local clock, to the nearest minute.
    let clock = |days: f64| {
        let seconds = ((days + 10_957.5) * 86_400.0).round() as i64;
        let t = Local.timestamp_opt(seconds + 30, 0).single();
        t.map(|t| t.format("%H:%M").to_string()).unwrap_or_default()
    };
    let days = sky::days_since_j2000(o.at.with_timezone(&Utc));
    let u = uniforms(&o);
    let polar = if sky::sun(&o.place, noon).elevation > 0.0 { "none: the sun stays up" } else { "none: the sun stays down" };
    let event = |e: Option<f64>| e.map(clock).unwrap_or_else(|| polar.into());
    let name = ["new", "waxing crescent", "first quarter", "waxing gibbous", "full", "waning gibbous", "last quarter", "waning crescent"];
    println!("place    {:.2}, {:.2} ({})", o.place.lat, o.place.lon, o.place.from);
    println!("time     {}", o.at.to_rfc3339_opts(SecondsFormat::Secs, false));
    println!("sunrise  {}", event(rise));
    println!("noon     {}", clock(noon));
    println!("sunset   {}", event(set));
    println!("sun      x {:.3}  elevation {:.1}°  hour angle {:.1}°", u.sun[0], u.sun[1], sky::sun(&o.place, days).hour_angle);
    println!("moon     x {:.3}  elevation {:.1}°  phase {:.3} ({})", u.moon[0], u.moon[1], u.moon[2], name[(u.moon[2] * 8.0).round() as usize % 8]);
    Ok(())
}

pub fn shot(args: &[String]) -> Result<(), String> {
    let o = options(args)?;
    let [out, source] = o.rest.as_slice() else { return Err("forge-livewall --shot OUT.png <source>".into()) };
    let Kind::Shader(path) = live::resolve(source)? else { return Err(format!("{source}: --shot draws shaders only")) };
    let text = std::fs::read_to_string(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    let g = Gfx::headless()?;
    let shader = g.shader(&text)?;
    // As on a screen of the size asked for: the shader's own scale, else 1.
    let mut scale = shader.hints.scale.unwrap_or(1.0);
    if o.raw {
        scale = scale.min(1.0);
    }
    let (w, h) = o.size;
    let size = canvas::frame_size(o.size, scale, shader.hints.max, g.limit());
    let mut canvas = Canvas::new(&g, &shader, size)?;
    let (accent, dark) = crate::theme_colours();
    let inputs = Inputs { time: o.time, accent, dark, sky: uniforms(&o) };
    canvas.render(&g, &shader, &inputs);
    let mut px = g.read_scaled(&canvas.frame, w, h)?;
    // The wallpaper is opaque, whatever the shader left in alpha.
    px.iter_mut().skip(3).step_by(4).for_each(|a| *a = 255);
    image::RgbaImage::from_raw(w as u32, h as u32, px)
        .ok_or("no picture")?
        .save(out)
        .map_err(|e| format!("{out}: {e}"))?;
    if o.bench {
        bench(&g, &shader, &mut canvas, o.size, inputs)?;
    }
    Ok(())
}

/// Times 60 frames as the screen would get them (the layer's strip, the frame
/// and the scaling), after 5 to warm up.
fn bench(g: &Gfx, shader: &Shader, canvas: &mut Canvas, (w, h): (i32, i32), mut inputs: Inputs) -> Result<(), String> {
    let screen = g.target(w, h)?;
    let step = 1.0 / shader.hints.fps.unwrap_or(30).clamp(1, 60) as f32;
    let mut times = Vec::new();
    unsafe { g.gl.finish() };
    for i in 0..65 {
        inputs.time += step;
        let start = Instant::now();
        canvas.render(g, shader, &inputs);
        g.blit(&canvas.frame, Some(screen.fb), w, h);
        unsafe { g.gl.finish() };
        if i >= 5 {
            times.push(start.elapsed().as_secs_f64() * 1000.0);
        }
    }
    times.sort_by(f64::total_cmp);
    let layer = canvas.layer_size().map_or("none".into(), |(w, h)| format!("{w}x{h}"));
    println!("frame {}x{}, layer {layer}, screen {w}x{h}", canvas.frame.w, canvas.frame.h);
    println!("ms per frame: median {:.2}  p95 {:.2}  max {:.2}", times[times.len() / 2], times[times.len() * 95 / 100 - 1], times[times.len() - 1]);
    g.free(screen);
    Ok(())
}
