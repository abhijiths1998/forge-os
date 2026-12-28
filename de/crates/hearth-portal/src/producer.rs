//! A PipeWire video source for one window or screen of hearth-comp, one
//! process for each share session (`hearth-portal cast`, started by
//! screencast.rs). It reads one line, "<source> <0|1: draw the pointer>",
//! says "node <id> <width> <height>" once a consumer can find it, and ends
//! when what it shows goes away or its input closes, as it does when the
//! portal dies.
//!
//! The buffers are ours (sealed memfds): the compositor writes into the very
//! memory the consumer reads, one copy from the GPU. A frame is asked for only
//! while somebody consumes, and the compositor answers only once something
//! changed. A crash ends one share.

use std::{
    cell::RefCell,
    collections::HashMap,
    io::{Read, Write},
    os::fd::{AsFd, AsRawFd, FromRawFd, OwnedFd},
    rc::Rc,
    time::{Duration, Instant},
};

use pipewire as pw;
use pw::spa::{
    self,
    pod::{ChoiceValue, Object, Pod, Property, PropertyFlags, Value},
    sys as spa_sys,
    utils::{Choice, ChoiceEnum, ChoiceFlags, Fraction, Id, Rectangle},
};
use pw::stream::{StreamFlags, StreamState};
use wayland_client::{
    Connection, Dispatch, EventQueue, QueueHandle, WEnum, delegate_noop, event_created_child,
    globals::{GlobalListContents, registry_queue_init},
    protocol::{wl_buffer::WlBuffer, wl_output::{self, WlOutput}, wl_registry::WlRegistry, wl_shm, wl_shm_pool::WlShmPool},
};
use wayland_protocols::ext::{
    foreign_toplevel_list::v1::client::{
        ext_foreign_toplevel_handle_v1::{self as handle, ExtForeignToplevelHandleV1 as Handle},
        ext_foreign_toplevel_list_v1::{self as list, ExtForeignToplevelListV1 as List},
    },
    image_capture_source::v1::client::{
        ext_foreign_toplevel_image_capture_source_manager_v1::ExtForeignToplevelImageCaptureSourceManagerV1 as WindowSources,
        ext_image_capture_source_v1::ExtImageCaptureSourceV1 as Source,
        ext_output_image_capture_source_manager_v1::ExtOutputImageCaptureSourceManagerV1 as OutputSources,
    },
    image_copy_capture::v1::client::{
        ext_image_copy_capture_frame_v1::{self as capture_frame, ExtImageCopyCaptureFrameV1 as Frame},
        ext_image_copy_capture_manager_v1::{ExtImageCopyCaptureManagerV1 as Manager, Options},
        ext_image_copy_capture_session_v1::{self as session, ExtImageCopyCaptureSessionV1 as Session},
    },
};

/// How soon to look again when PipeWire has no buffer free.
const RETRY: Duration = Duration::from_millis(10);
/// This long without a buffer, or without an answer to a new size, while
/// somebody consumes, and the buffers are asked for afresh.
const STUCK: Duration = Duration::from_secs(2);

type Size = (u32, u32);

struct Buffer {
    size: Size,
    fd: OwnedFd,
    wl: WlBuffer,
}

/// Everything both sides see. Nothing calls into PipeWire while it is
/// borrowed: those calls come back into the callbacks.
#[derive(Default)]
struct State {
    /// Each with its identifier and title.
    toplevels: Vec<(Handle, String, String)>,
    outputs: Vec<(WlOutput, String)>,
    /// The compositor's size, and the one still being read.
    want: Option<Size>,
    offering: Option<Size>,
    renegotiate: bool,
    /// What PipeWire agreed on.
    format: Option<Size>,
    streaming: bool,
    node: u32,
    announced: bool,
    buffers: HashMap<usize, Buffer>,
    /// The buffer taken from PipeWire for the next picture.
    held: Option<usize>,
    frame: Option<Frame>,
    /// Somebody new is looking: the picture is owed even if nothing changed.
    owed: bool,
    ready: bool,
    over: bool,
    /// Since when we have been waiting for PipeWire.
    waiting_since: Option<Instant>,
    /// The tests' forced loss: after this many pictures the buffers are never
    /// given back (HEARTH_CAST_LOSE, debug builds).
    lose_after: Option<u64>,
    frames: u64,
}

impl State {
    fn drop_frame(&mut self) {
        if let Some(frame) = self.frame.take() {
            frame.destroy();
        }
    }
}

impl Dispatch<WlRegistry, GlobalListContents> for State {
    fn event(_: &mut Self, _: &WlRegistry, _: <WlRegistry as wayland_client::Proxy>::Event, _: &GlobalListContents, _: &Connection, _: &QueueHandle<Self>) {}
}

impl Dispatch<List, ()> for State {
    fn event(state: &mut Self, _: &List, event: list::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let list::Event::Toplevel { toplevel } = event {
            state.toplevels.push((toplevel, String::new(), String::new()));
        }
    }

    event_created_child!(State, List, [list::EVT_TOPLEVEL_OPCODE => (Handle, ())]);
}

impl Dispatch<Handle, ()> for State {
    fn event(state: &mut Self, proxy: &Handle, event: handle::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        let Some(t) = state.toplevels.iter_mut().find(|t| t.0 == *proxy) else { return };
        match event {
            handle::Event::Identifier { identifier } => t.1 = identifier,
            handle::Event::Title { title } => t.2 = title,
            _ => {}
        }
    }
}

impl Dispatch<WlOutput, ()> for State {
    fn event(state: &mut Self, proxy: &WlOutput, event: wl_output::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if let wl_output::Event::Name { name } = event
            && let Some(o) = state.outputs.iter_mut().find(|o| o.0 == *proxy)
        {
            o.1 = name;
        }
    }
}

impl Dispatch<Session, ()> for State {
    fn event(state: &mut Self, _: &Session, event: session::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        match event {
            session::Event::BufferSize { width, height } => state.offering = Some((width, height)),
            session::Event::Done => {
                if state.offering.is_some() && state.offering != state.want {
                    state.want = state.offering;
                    state.renegotiate = true;
                    state.drop_frame();
                }
            }
            session::Event::Stopped => state.over = true,
            _ => {}
        }
    }
}

impl Dispatch<Frame, ()> for State {
    fn event(state: &mut Self, proxy: &Frame, event: capture_frame::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {
        if state.frame.as_ref() != Some(proxy) {
            return;
        }
        match event {
            capture_frame::Event::Ready => {
                state.ready = true;
                state.drop_frame();
            }
            // The size changed: the new one follows, or has come.
            capture_frame::Event::Failed { reason } => {
                state.over |= matches!(reason, WEnum::Value(capture_frame::FailureReason::Stopped));
                state.drop_frame();
            }
            _ => {}
        }
    }
}

delegate_noop!(State: ignore wl_shm::WlShm);
delegate_noop!(State: ignore WlShmPool);
delegate_noop!(State: ignore WlBuffer);
delegate_noop!(State: ignore Source);
delegate_noop!(State: WindowSources);
delegate_noop!(State: OutputSources);
delegate_noop!(State: Manager);

struct Wayland {
    conn: Connection,
    qh: QueueHandle<State>,
    queue: RefCell<EventQueue<State>>,
    shm: wl_shm::WlShm,
    session: Session,
}

impl Wayland {
    /// `source` is "window:<foreign toplevel identifier>" or "screen:<name>".
    fn open(source: &str, pointer: bool, state: &mut State) -> Result<Wayland, Box<dyn std::error::Error>> {
        let conn = Connection::connect_to_env()?;
        let (globals, mut queue) = registry_queue_init::<State>(&conn)?;
        let qh = queue.handle();
        let shm: wl_shm::WlShm = globals.bind(&qh, 1..=1, ())?;
        let manager: Manager = globals.bind(&qh, 1..=1, ())?;
        let source = match source.split_once(':').ok_or("not a source")? {
            (kind @ ("window" | "titled"), name) => {
                let _list: List = globals.bind(&qh, 1..=1, ())?;
                let sources: WindowSources = globals.bind(&qh, 1..=1, ())?;
                queue.roundtrip(state)?;
                queue.roundtrip(state)?;
                // "titled" is the tests': the broker says identifiers.
                let found = state.toplevels.iter().find(|t| if kind == "window" { t.1 == name } else { t.2 == name }).ok_or("no such window")?;
                sources.create_source(&found.0, &qh, ())
            }
            ("screen", name) => {
                for global in globals.contents().clone_list() {
                    if global.interface == "wl_output" && global.version >= 4 {
                        let output = globals.registry().bind(global.name, 4, &qh, ());
                        state.outputs.push((output, String::new()));
                    }
                }
                let sources: OutputSources = globals.bind(&qh, 1..=1, ())?;
                queue.roundtrip(state)?;
                let found = state.outputs.iter().find(|o| o.1 == name).ok_or("no such screen")?;
                sources.create_source(&found.0, &qh, ())
            }
            _ => return Err("not a source".into()),
        };
        let options = if pointer { Options::PaintCursors } else { Options::empty() };
        let session = manager.create_session(&source, options, &qh, ());
        while state.want.is_none() && !state.over {
            queue.blocking_dispatch(state)?;
        }
        if state.over {
            return Err("the capture was refused".into());
        }
        Ok(Wayland { conn, qh, queue: RefCell::new(queue), shm, session })
    }

    fn read(&self, state: &RefCell<State>) {
        let mut queue = self.queue.borrow_mut();
        let mut state = state.borrow_mut();
        let _ = self.conn.flush();
        let gone = match queue.prepare_read() {
            Some(guard) => matches!(guard.read(), Err(wayland_client::backend::WaylandError::Io(e)) if e.kind() != std::io::ErrorKind::WouldBlock),
            None => false,
        };
        state.over |= gone || queue.dispatch_pending(&mut state).is_err();
    }

    /// Memory of our own that nobody can make shorter under the compositor's
    /// feet, and the compositor's handle on it.
    fn buffer(&self, size: Size) -> std::io::Result<Buffer> {
        let len = size.0 as usize * size.1 as usize * 4;
        // SAFETY: a new descriptor, owned from the next line on.
        let fd = unsafe { libc::memfd_create(c"hearth-cast".as_ptr(), libc::MFD_CLOEXEC | libc::MFD_ALLOW_SEALING) };
        if fd < 0 {
            return Err(std::io::Error::last_os_error());
        }
        let fd = unsafe { OwnedFd::from_raw_fd(fd) };
        // SAFETY: plain calls on our own descriptor.
        unsafe {
            if libc::ftruncate(fd.as_raw_fd(), len as libc::off_t) < 0
                || libc::fcntl(fd.as_raw_fd(), libc::F_ADD_SEALS, libc::F_SEAL_SHRINK | libc::F_SEAL_GROW | libc::F_SEAL_SEAL) < 0
            {
                return Err(std::io::Error::last_os_error());
            }
        }
        let wl = self.wl_buffer(&fd, size);
        Ok(Buffer { size, fd, wl })
    }

    fn wl_buffer(&self, fd: &OwnedFd, (w, h): Size) -> WlBuffer {
        let pool = self.shm.create_pool(fd.as_fd(), (w * h * 4) as i32, &self.qh, ());
        let buffer = pool.create_buffer(0, w as i32, h as i32, (w * 4) as i32, wl_shm::Format::Xrgb8888, &self.qh, ());
        pool.destroy();
        buffer
    }
}

fn property(key: u32, value: Value) -> Property {
    Property { key, flags: PropertyFlags::empty(), value }
}

fn serialize(type_: spa::utils::SpaTypes, id: spa::param::ParamType, properties: Vec<Property>) -> Vec<u8> {
    let object = Value::Object(Object { type_: type_.as_raw(), id: id.as_raw(), properties });
    spa::pod::serialize::PodSerializer::serialize(std::io::Cursor::new(Vec::new()), &object).expect("a pod into memory").0.into_inner()
}

fn format_param((width, height): Size) -> Vec<u8> {
    serialize(
        spa::utils::SpaTypes::ObjectParamFormat,
        spa::param::ParamType::EnumFormat,
        vec![
            property(spa_sys::SPA_FORMAT_mediaType, Value::Id(Id(spa_sys::SPA_MEDIA_TYPE_video))),
            property(spa_sys::SPA_FORMAT_mediaSubtype, Value::Id(Id(spa_sys::SPA_MEDIA_SUBTYPE_raw))),
            property(spa_sys::SPA_FORMAT_VIDEO_format, Value::Id(Id(spa_sys::SPA_VIDEO_FORMAT_BGRx))),
            property(spa_sys::SPA_FORMAT_VIDEO_size, Value::Rectangle(Rectangle { width, height })),
            // Frames come when something changed, at any rate up to this.
            property(spa_sys::SPA_FORMAT_VIDEO_framerate, Value::Fraction(Fraction { num: 0, denom: 1 })),
            property(spa_sys::SPA_FORMAT_VIDEO_maxFramerate, Value::Fraction(Fraction { num: 60, denom: 1 })),
        ],
    )
}

fn buffers_param((width, height): Size) -> Vec<u8> {
    let range = Choice(ChoiceFlags::empty(), ChoiceEnum::Range { default: 4, min: 2, max: 8 });
    let memfd = 1 << spa_sys::SPA_DATA_MemFd;
    let kinds = Choice(ChoiceFlags::empty(), ChoiceEnum::Flags { default: memfd, flags: vec![memfd] });
    serialize(
        spa::utils::SpaTypes::ObjectParamBuffers,
        spa::param::ParamType::Buffers,
        vec![
            property(spa_sys::SPA_PARAM_BUFFERS_buffers, Value::Choice(ChoiceValue::Int(range))),
            property(spa_sys::SPA_PARAM_BUFFERS_blocks, Value::Int(1)),
            property(spa_sys::SPA_PARAM_BUFFERS_size, Value::Int((width * height * 4) as i32)),
            property(spa_sys::SPA_PARAM_BUFFERS_stride, Value::Int((width * 4) as i32)),
            property(spa_sys::SPA_PARAM_BUFFERS_dataType, Value::Choice(ChoiceValue::Int(kinds))),
        ],
    )
}

/// Each picture says when it was taken.
fn header_param() -> Vec<u8> {
    serialize(
        spa::utils::SpaTypes::ObjectParamMeta,
        spa::param::ParamType::Meta,
        vec![
            property(spa_sys::SPA_PARAM_META_type, Value::Id(Id(spa_sys::SPA_META_Header))),
            property(spa_sys::SPA_PARAM_META_size, Value::Int(size_of::<spa_sys::spa_meta_header>() as i32)),
        ],
    )
}

/// # Safety
/// `buffer` is a PipeWire buffer that is ours until it is queued.
unsafe fn stamp(buffer: *mut spa_sys::spa_buffer, seq: u64) {
    let mut now = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    unsafe {
        libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut now);
        for i in 0..(*buffer).n_metas as usize {
            let meta = &*(*buffer).metas.add(i);
            if meta.type_ == spa_sys::SPA_META_Header && meta.size as usize >= size_of::<spa_sys::spa_meta_header>() {
                meta.data.cast::<spa_sys::spa_meta_header>().write(spa_sys::spa_meta_header {
                    flags: 0,
                    offset: 0,
                    pts: now.tv_sec * 1_000_000_000 + now.tv_nsec,
                    dts_offset: 0,
                    seq,
                });
            }
        }
    }
}

fn update(stream: &pw::stream::Stream, params: &[&[u8]]) {
    let mut pods: Vec<&Pod> = params.iter().filter_map(|p| Pod::from_bytes(p)).collect();
    if let Err(e) = stream.update_params(&mut pods) {
        eprintln!("hearth-portal: cast: {e}");
    }
}

/// HEARTH_CAST_DEBUG: what happens to the stream, with the time.
fn log(what: std::fmt::Arguments) {
    static ON: std::sync::LazyLock<bool> = std::sync::LazyLock::new(|| std::env::var_os("HEARTH_CAST_DEBUG").is_some());
    if *ON {
        let ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() % 100_000_000).unwrap_or(0);
        eprintln!("cast {ms} {what}");
    }
}

/// Asks for the next picture if one can be taken. True: try again shortly.
fn pump(wayland: &Wayland, state: &RefCell<State>, stream: &pw::stream::StreamRc) -> bool {
    let renegotiate = {
        let mut s = state.borrow_mut();
        std::mem::take(&mut s.renegotiate).then_some(s.want).flatten()
    };
    if let Some(size) = renegotiate {
        log(format_args!("offers {size:?}"));
        update(stream, &[&format_param(size)]);
    }
    // A finished picture goes out.
    let done = {
        let mut s = state.borrow_mut();
        if std::mem::take(&mut s.ready) { s.held.take() } else { None }
    };
    if let Some(at) = done
        && !state.borrow().lose_after.is_some_and(|n| state.borrow().frames >= n)
    {
        let buffer = at as *mut pw::sys::pw_buffer;
        let size = state.borrow().buffers.get(&at).map(|b| b.size);
        if let Some((w, h)) = size {
            // SAFETY: the buffer is still in the map, so PipeWire hasn't
            // taken it back, and it holds the one block we gave it.
            unsafe {
                let chunk = (*(*(*buffer).buffer).datas).chunk;
                (*chunk).offset = 0;
                (*chunk).stride = (w * 4) as i32;
                (*chunk).size = w * h * 4;
                (*chunk).flags = 0;
                stamp((*buffer).buffer, state.borrow().frames);
                stream.queue_raw_buffer(buffer);
            }
            let mut s = state.borrow_mut();
            s.frames += 1;
            log(format_args!("frame {} {w}x{h} queued buffer {at:x}", s.frames));
        }
    }
    let mut s = state.borrow_mut();
    // Paused with a new size on offer is the middle of a renegotiation; paused
    // otherwise is nobody looking.
    if !s.streaming && s.format == s.want {
        s.drop_frame();
        s.waiting_since = None;
        return false;
    }
    if s.over {
        return false;
    }
    if s.waiting_since.is_some_and(|since| since.elapsed() >= STUCK) {
        s.waiting_since = None;
        s.lose_after = None;
        s.held = None;
        s.drop_frame();
        let want = s.want;
        drop(s);
        log(format_args!("stuck: asking for buffers afresh"));
        if let Some(size) = want {
            // Off and on again: the links let go of the buffers.
            let _ = stream.set_active(false);
            update(stream, &[&format_param(size)]);
            let _ = stream.set_active(true);
        }
        return true;
    }
    if s.format != s.want {
        s.waiting_since.get_or_insert_with(Instant::now);
        return true;
    }
    if !s.streaming || (s.frame.is_some() && !s.owed) {
        s.waiting_since = None;
        return false;
    }
    if s.held.is_none() {
        drop(s);
        // SAFETY: taken from this stream, given back by `queue_raw_buffer`.
        let buffer = unsafe { stream.dequeue_raw_buffer() };
        s = state.borrow_mut();
        if buffer.is_null() {
            log(format_args!("no buffer free"));
            s.waiting_since.get_or_insert_with(Instant::now);
            return true;
        }
        s.held = Some(buffer as usize);
    }
    s.waiting_since = None;
    let Some(at) = s.held else { return true };
    let owed = std::mem::take(&mut s.owed);
    s.drop_frame();
    let Some(buffer) = s.buffers.get_mut(&at) else {
        s.held = None;
        return true;
    };
    if owed {
        // To the compositor a new buffer has no picture yet: it fills it at
        // once, changed or not.
        buffer.wl.destroy();
        buffer.wl = wayland.wl_buffer(&buffer.fd, buffer.size);
    }
    let frame = wayland.session.create_frame(&wayland.qh, ());
    frame.attach_buffer(&buffer.wl);
    frame.damage_buffer(0, 0, buffer.size.0 as i32, buffer.size.1 as i32);
    frame.capture();
    s.frame = Some(frame);
    drop(s);
    let _ = wayland.conn.flush();
    false
}

pub fn run() -> Result<(), Box<dyn std::error::Error>> {
    // SAFETY: a plain call: no share outlives the portal that was asked for it.
    unsafe { libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL) };
    let mut line = String::new();
    std::io::stdin().read_line(&mut line)?;
    let (source, pointer) = line.trim_end().rsplit_once(' ').ok_or("expected: <source> <0|1>")?;
    let mut first = State::default();
    let wayland = Rc::new(Wayland::open(source, pointer == "1", &mut first)?);
    if cfg!(debug_assertions) {
        first.lose_after = std::env::var("HEARTH_CAST_LOSE").ok().and_then(|n| n.parse().ok());
    }
    let state = Rc::new(RefCell::new(first));

    pw::init();
    let mainloop = pw::main_loop::MainLoopRc::new(None)?;
    let context = pw::context::ContextRc::new(&mainloop, None)?;
    let core = context.connect_rc(None)?;
    let name = format!("hearth-cast-{}", std::process::id());
    let stream = pw::stream::StreamRc::new(
        core.clone(),
        &name,
        pw::properties::properties! {
            // Not "Video/Source": that would offer the share to whoever
            // asks for a camera.
            "media.class" => "Stream/Output/Video",
            "node.name" => name.clone(),
            "node.description" => "Hearth screen share",
        },
    )?;

    let _listener = stream
        .add_local_listener_with_user_data(())
        .state_changed({
            let state = state.clone();
            let mainloop = mainloop.downgrade();
            move |stream, _, _, new| {
                let mut s = state.borrow_mut();
                log(format_args!("state {new:?}"));
                let streaming = matches!(new, StreamState::Streaming);
                s.owed |= streaming && !s.streaming;
                s.streaming = streaming;
                s.node = stream.node_id();
                // Only now can a consumer find it.
                if matches!(new, StreamState::Paused | StreamState::Streaming) && !std::mem::replace(&mut s.announced, true) {
                    let (width, height) = s.want.unwrap_or_default();
                    println!("node {} {width} {height}", s.node);
                    let _ = std::io::stdout().flush();
                }
                if let StreamState::Error(e) = new {
                    eprintln!("hearth-portal: cast: {e}");
                    s.over = true;
                    if let Some(m) = mainloop.upgrade() {
                        m.quit();
                    }
                }
            }
        })
        .param_changed({
            let state = state.clone();
            move |stream, _, id, pod| {
                if id != spa::param::ParamType::Format.as_raw() {
                    return;
                }
                let mut info = spa::param::video::VideoInfoRaw::new();
                let size = pod.filter(|p| info.parse(p).is_ok()).map(|_| (info.size().width, info.size().height));
                log(format_args!("format {size:?}"));
                {
                    let mut s = state.borrow_mut();
                    s.format = size;
                    s.drop_frame();
                }
                if let Some(size) = size {
                    update(stream, &[&buffers_param(size), &header_param()]);
                }
            }
        })
        .add_buffer({
            let state = state.clone();
            let wayland = wayland.clone();
            move |_, _, pw_buffer| {
                let mut s = state.borrow_mut();
                let Some(size) = s.format else { return };
                let Ok(buffer) = wayland.buffer(size) else { return };
                // SAFETY: PipeWire asks us to fill in the block of a buffer
                // it just made, with one block as `buffers_param` said.
                unsafe {
                    let data = (*(*pw_buffer).buffer).datas;
                    (*data).type_ = spa_sys::SPA_DATA_MemFd;
                    (*data).flags = spa_sys::SPA_DATA_FLAG_READWRITE;
                    (*data).fd = buffer.fd.as_raw_fd() as i64;
                    (*data).mapoffset = 0;
                    (*data).maxsize = size.0 * size.1 * 4;
                    (*data).data = std::ptr::null_mut();
                }
                log(format_args!("add buffer {:x} {size:?}", pw_buffer as usize));
                s.buffers.insert(pw_buffer as usize, buffer);
            }
        })
        .remove_buffer({
            let state = state.clone();
            move |_, _, pw_buffer| {
                let mut s = state.borrow_mut();
                let at = pw_buffer as usize;
                log(format_args!("remove buffer {at:x}"));
                if s.held == Some(at) {
                    s.held = None;
                    s.ready = false;
                    s.drop_frame();
                }
                if let Some(b) = s.buffers.remove(&at) {
                    b.wl.destroy();
                }
            }
        })
        .register()?;

    let start = format_param(state.borrow().want.ok_or("no size")?);
    state.borrow_mut().renegotiate = false;
    // Not the graph's driver: a driver's clock moves only when it starts a
    // cycle, and a consumer that paces itself by that clock (GStreamer does)
    // falls behind when pictures come only on change. Someone else drives, the
    // cycles carry nothing until we queue a picture.
    stream.connect(
        spa::utils::Direction::Output,
        None,
        StreamFlags::ALLOC_BUFFERS,
        &mut [Pod::from_bytes(&start).ok_or("format")?],
    )?;

    // Somebody who starts looking at a still window is owed its picture: a
    // second consumer doesn't change the stream's state, only adds a link.
    let registry = core.get_registry_rc()?;
    let links: Rc<RefCell<HashMap<u32, (pw::link::Link, pw::link::LinkListener)>>> = Default::default();
    let _registry = registry
        .add_listener_local()
        .global({
            let registry = registry.downgrade();
            let links = links.clone();
            let state = state.clone();
            move |global| {
                if global.type_ != pw::types::ObjectType::Link {
                    return;
                }
                let ours = global.props.and_then(|p| p.get("link.output.node")).and_then(|n| n.parse::<u32>().ok());
                if ours != Some(state.borrow().node) {
                    return;
                }
                let Some(registry) = registry.upgrade() else { return };
                let Ok(link) = registry.bind::<pw::link::Link, _>(global) else { return };
                let state = state.clone();
                let seen = std::cell::Cell::new(false);
                let listener = link
                    .add_listener_local()
                    .info(move |info| {
                        if matches!(info.state(), pw::link::LinkState::Active) && !seen.replace(true) {
                            state.borrow_mut().owed = true;
                        }
                    })
                    .register();
                links.borrow_mut().insert(global.id, (link, listener));
            }
        })
        .global_remove({
            let links = links.clone();
            move |id| {
                links.borrow_mut().remove(&id);
            }
        })
        .register();

    let looping = mainloop.loop_();
    // Only to wake the loop: it pumps after every wake.
    let retry = looping.add_timer(|_| {});
    struct Fd(std::os::fd::RawFd);
    impl AsRawFd for Fd {
        fn as_raw_fd(&self) -> std::os::fd::RawFd {
            self.0
        }
    }
    // Nothing more is ever written: readable means the portal closed it.
    let _closed = looping.add_io(Fd(0), spa::support::system::IoFlags::IN, {
        let state = state.clone();
        move |_| {
            if !matches!(std::io::stdin().read(&mut [0; 64]), Ok(1..)) {
                state.borrow_mut().over = true;
            }
        }
    });
    let fd = wayland.conn.backend().poll_fd().as_raw_fd();
    let _io = looping.add_io(Fd(fd), spa::support::system::IoFlags::IN, {
        let wayland = wayland.clone();
        let state = state.clone();
        move |_| wayland.read(&state)
    });

    let mut again = false;
    loop {
        if state.borrow().over {
            return Ok(());
        }
        let wait = if again { RETRY } else { Duration::ZERO };
        retry.update_timer((!wait.is_zero()).then_some(wait), None).into_result()?;
        looping.iterate(pw::loop_::Timeout::Infinite);
        // What another read left in the queue.
        wayland.read(&state);
        again = pump(&wayland, &state, &stream);
    }
}
