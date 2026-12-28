//! A consumer for tests of `hearth-portal cast`: one line per picture, its size
//! and the colour in its middle.
//!
//!   cast_watch NODE-NAME [milliseconds to sit on every picture]
//!   cast_watch portal TYPES CURSOR-MODE
//!
//! The second asks xdg-desktop-portal as an app does, says what the PipeWire
//! connection it is handed can see, and watches its stream.
//! CAST_WATCH_KEEP=FILE keeps the last picture there, as it came (BGRx).

use std::{cell::Cell, collections::HashMap, io::Write, rc::Rc, time::Duration};

use futures_util::StreamExt;
use pipewire as pw;
use zbus::zvariant::{ObjectPath, OwnedValue, Value as Variant};
use pw::spa::{
    self,
    pod::{Object, Pod, Property, PropertyFlags, Value},
    sys as spa_sys,
    utils::Id,
};

struct Share {
    node: u32,
    remote: std::os::fd::OwnedFd,
    _bus: (tokio::runtime::Runtime, zbus::Connection),
}

type Results = HashMap<String, OwnedValue>;

/// One portal request and its answer, which comes as a signal.
async fn request<B: serde::Serialize + zbus::zvariant::DynamicType>(
    bus: &zbus::Connection,
    token: &str,
    method: &str,
    body: &B,
) -> Result<Results, Box<dyn std::error::Error>> {
    let me = bus.unique_name().ok_or("no name")?.trim_start_matches(':').replace('.', "_");
    let path = format!("/org/freedesktop/portal/desktop/request/{me}/{token}");
    let request = zbus::Proxy::new(bus, "org.freedesktop.portal.Desktop", path, "org.freedesktop.portal.Request").await?;
    let mut answers = request.receive_signal("Response").await?;
    bus.call_method(Some("org.freedesktop.portal.Desktop"), "/org/freedesktop/portal/desktop", Some("org.freedesktop.portal.ScreenCast"), method, body).await?;
    let answer = answers.next().await.ok_or("no answer")?;
    let (code, results): (u32, Results) = answer.body().deserialize()?;
    if code != 0 {
        return Err(format!("{method}: refused ({code})").into());
    }
    Ok(results)
}

fn ask() -> Result<Share, Box<dyn std::error::Error>> {
    let types: u32 = std::env::args().nth(2).ok_or("types")?.parse()?;
    let cursor: u32 = std::env::args().nth(3).ok_or("cursor mode")?.parse()?;
    let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(1).enable_all().build()?;
    let (node, remote, bus) = runtime.block_on(async {
        let bus = zbus::Connection::session().await?;
        let options = HashMap::from([("handle_token", Variant::from("a")), ("session_handle_token", Variant::from("s"))]);
        let created = request(&bus, "a", "CreateSession", &(options,)).await?;
        let session: String = created.get("session_handle").ok_or("no session")?.try_clone()?.try_into()?;
        let session = ObjectPath::try_from(session)?;
        let options = HashMap::from([("handle_token", Variant::from("b")), ("types", Variant::from(types)), ("cursor_mode", Variant::from(cursor))]);
        request(&bus, "b", "SelectSources", &(&session, options)).await?;
        let options = HashMap::from([("handle_token", Variant::from("c"))]);
        let started = request(&bus, "c", "Start", &(&session, "", options)).await?;
        let streams: Vec<(u32, HashMap<String, OwnedValue>)> = started.get("streams").ok_or("no streams")?.try_clone()?.try_into()?;
        let node = streams.first().ok_or("no stream")?.0;
        let options: HashMap<&str, Variant> = HashMap::new();
        let reply = bus
            .call_method(Some("org.freedesktop.portal.Desktop"), "/org/freedesktop/portal/desktop", Some("org.freedesktop.portal.ScreenCast"), "OpenPipeWireRemote", &(&session, options))
            .await?;
        let remote: zbus::zvariant::OwnedFd = reply.body().deserialize()?;
        println!("node {node}");
        Ok::<_, Box<dyn std::error::Error>>((node, std::os::fd::OwnedFd::from(remote), bus))
    })?;
    Ok(Share { node, remote, _bus: (runtime, bus) })
}

/// With CAST_WATCH_LOG: what happens to the stream, with the time (stderr).
fn log(what: std::fmt::Arguments) {
    if std::env::var_os("CAST_WATCH_LOG").is_some() {
        let ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() % 100_000_000).unwrap_or(0);
        eprintln!("watch {ms} {what}");
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let node = std::env::args().nth(1).ok_or("cast_watch NODE [ms]")?;
    let keep = std::env::var("CAST_WATCH_KEEP").ok();
    let delay = Duration::from_millis(std::env::args().nth(2).and_then(|d| d.parse().ok()).unwrap_or(0));
    pw::init();
    let mainloop = pw::main_loop::MainLoopRc::new(None)?;
    let context = pw::context::ContextRc::new(&mainloop, None)?;
    // Lives as long as we do: the session ends with our D-Bus connection.
    let asked = if node == "portal" { Some(ask()?) } else { None };
    let (core, target) = match &asked {
        Some(share) => (context.connect_fd_rc(share.remote.try_clone()?, None)?, Some(share.node)),
        None => (context.connect_rc(None)?, None),
    };
    let registry = core.get_registry_rc()?;
    let _seen = asked.is_some().then(|| {
        registry
            .add_listener_local()
            .global(|g| {
                let named = g.props.and_then(|p| p.get("node.name")).unwrap_or("");
                println!("sees {} {} {named}", g.type_, g.id);
                let _ = std::io::stdout().flush();
            })
            .register()
    });
    let mut properties = pw::properties::properties! { "media.type" => "Video", "media.category" => "Capture" };
    if target.is_none() {
        properties.insert("target.object", node);
    }
    let stream = pw::stream::StreamBox::new(&core, "cast-watch", properties)?;
    let size = Rc::new(Cell::new((0u32, 0u32)));
    let _listener = stream
        .add_local_listener_with_user_data(0u64)
        .param_changed({
            let size = size.clone();
            move |_, _, id, pod| {
                let mut info = spa::param::video::VideoInfoRaw::new();
                if id == spa::param::ParamType::Format.as_raw() && pod.is_some_and(|p| info.parse(p).is_ok()) {
                    size.set((info.size().width, info.size().height));
                    log(format_args!("format {:?}", size.get()));
                }
            }
        })
        .state_changed(|_, _, old, new| log(format_args!("state {old:?} -> {new:?}")))
        .add_buffer(|_, _, b| log(format_args!("add buffer {:x}", b as usize)))
        .remove_buffer(|_, _, b| log(format_args!("remove buffer {:x}", b as usize)))
        .process(move |stream, n| {
            // Every picture waiting, the newest last, as a real consumer would.
            while let Some(mut buffer) = stream.dequeue_buffer() {
                let (w, h) = size.get();
                let Some(data) = buffer.datas_mut().first_mut() else { continue };
                let len = data.chunk().size() as usize;
                log(format_args!("got len {len} at size {w}x{h}"));
                let Some(pixels) = data.data() else { continue };
                let at = (h / 2 * w + w / 2) as usize * 4;
                if len != (w * h * 4) as usize || at + 3 > pixels.len() {
                    continue;
                }
                *n += 1;
                if let Some(keep) = &keep {
                    let part = format!("{keep}.part");
                    let _ = std::fs::write(&part, &pixels[..len]).and_then(|_| std::fs::rename(&part, keep));
                }
                let out = std::io::stdout();
                let mut out = out.lock();
                let _ = writeln!(out, "pic {w}x{h} {:02x}{:02x}{:02x} {n}", pixels[at + 2], pixels[at + 1], pixels[at]);
                let _ = out.flush();
                std::thread::sleep(delay);
                log(format_args!("done with it"));
            }
        })
        .register()?;
    let format = Value::Object(Object {
        type_: spa::utils::SpaTypes::ObjectParamFormat.as_raw(),
        id: spa::param::ParamType::EnumFormat.as_raw(),
        properties: [
            (spa_sys::SPA_FORMAT_mediaType, spa_sys::SPA_MEDIA_TYPE_video),
            (spa_sys::SPA_FORMAT_mediaSubtype, spa_sys::SPA_MEDIA_SUBTYPE_raw),
            (spa_sys::SPA_FORMAT_VIDEO_format, spa_sys::SPA_VIDEO_FORMAT_BGRx),
        ]
        .map(|(key, id)| Property { key, flags: PropertyFlags::empty(), value: Value::Id(Id(id)) })
        .into(),
    });
    let format = spa::pod::serialize::PodSerializer::serialize(std::io::Cursor::new(Vec::new()), &format)?.0.into_inner();
    stream.connect(
        spa::utils::Direction::Input,
        target,
        pw::stream::StreamFlags::AUTOCONNECT | pw::stream::StreamFlags::MAP_BUFFERS,
        &mut [Pod::from_bytes(&format).ok_or("format")?],
    )?;
    mainloop.run();
    Ok(())
}
