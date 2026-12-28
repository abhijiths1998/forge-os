//! Sharing a window or a screen: ext-image-copy-capture (what
//! hearth-portal's producers use), and the list of what can be shared, with
//! small pictures, for the question the shell draws.
//!
//! A window is drawn by itself: its surfaces and its menus, nothing that is
//! above or below it, covered or on another workspace all the same. A frame
//! is given out only once something in the window changed. Only hearth-portal
//! and the shell see these globals.

use std::{
    collections::HashMap,
    os::unix::fs::DirBuilderExt,
    path::PathBuf,
    time::Duration,
};

use smithay::{
    backend::renderer::{damage::OutputDamageTracker, element::RenderElement, gles::GlesRenderer},
    desktop::{Window, find_popup_root_surface},
    output::Output,
    reexports::{
        calloop::timer::{TimeoutAction, Timer},
        wayland_protocols::ext::{
            image_capture_source::v1::server::{
                ext_foreign_toplevel_image_capture_source_manager_v1::{self as source_manager, ExtForeignToplevelImageCaptureSourceManagerV1 as SourceManager},
                ext_image_capture_source_v1::{self, ExtImageCaptureSourceV1},
                ext_output_image_capture_source_manager_v1::{self as output_manager, ExtOutputImageCaptureSourceManagerV1 as OutputManager},
            },
            image_copy_capture::v1::server::{
                ext_image_copy_capture_cursor_session_v1::{self as cursor_session, ExtImageCopyCaptureCursorSessionV1 as CursorSession},
                ext_image_copy_capture_frame_v1::{self as capture_frame, ExtImageCopyCaptureFrameV1 as CaptureFrame, FailureReason},
                ext_image_copy_capture_manager_v1::{self as copy_manager, ExtImageCopyCaptureManagerV1 as CopyManager},
                ext_image_copy_capture_session_v1::{self as capture_session, ExtImageCopyCaptureSessionV1 as CaptureSession},
            },
        },
        wayland_server::{
            Client, DataInit, Dispatch, DisplayHandle, GlobalDispatch, New, Resource,
            backend::{ClientId, ObjectId},
            protocol::{wl_buffer::WlBuffer, wl_output, wl_shm, wl_surface::WlSurface},
        },
    },
    utils::{Logical, Physical, Point, Size, Transform},
    wayland::{compositor::get_parent, foreign_toplevel_list::ForeignToplevelHandle, seat::WaylandFocus, shm::with_buffer_contents},
};
use touchstone::{engine::Source, ipc::Request};

use crate::{
    capture,
    cursor::Cursors,
    glass::Glass,
    render::{self, ForgeElement},
    wm::Hit,
    state::{ClientState, Forge},
    state::win_data,
};

/// Where hearth-portal is installed: its producer processes stream what the
/// user picked. The path Touchstone takes it as a gate by.
pub const PRODUCER: &str = "/usr/bin/hearth-portal";
/// Previews are this wide at most, in pixels.
const PREVIEW: i32 = 320;
/// How often a window nobody sees is asked for its next frame, at most.
const PACE: Duration = Duration::from_millis(16);

/// The programs the capture globals are shown to.
pub struct Allowed(Vec<PathBuf>);

impl Allowed {
    fn sees(&self, client: &Client) -> bool {
        client.get_data::<ClientState>().is_some_and(|c| !c.sandboxed && c.exe.as_ref().is_some_and(|e| self.0.contains(e)))
    }
}

pub fn init(dh: &DisplayHandle, shells: &[PathBuf], producers: &[PathBuf]) {
    let allowed = || Allowed([shells, producers].concat());
    dh.create_global::<Forge, SourceManager, Allowed>(1, allowed());
    dh.create_global::<Forge, OutputManager, Allowed>(1, allowed());
    dh.create_global::<Forge, CopyManager, Allowed>(1, allowed());
}

#[derive(Default)]
pub struct WindowCaptures {
    next: u64,
    sessions: HashMap<u64, Session>,
    /// Lists the broker asked for: (its number, the portal's source types).
    listing: Vec<(u64, u32)>,
    pacing: bool,
    /// The theme's pointer images, once a capture has asked for the pointer.
    cursors: Option<Cursors>,
}

/// What a session shows.
#[derive(Clone)]
pub enum Target {
    /// A window's id and its handle's identifier.
    Window(u32, String),
    Screen(Output),
}

struct Session {
    resource: CaptureSession,
    /// `None` once it is gone.
    target: Option<Target>,
    /// The pointer is drawn in: asked for when the session was made.
    pointer: bool,
    size: Size<i32, Physical>,
    /// What the last frame given out showed.
    seen: Option<OutputDamageTracker>,
    /// The client's buffers that hold a picture. One that holds none yet (its
    /// stream started again) is filled even if nothing changed, or a still
    /// window would never appear.
    filled: Vec<ObjectId>,
    frame: Option<Frame>,
}

struct Frame {
    resource: CaptureFrame,
    buffer: Option<WlBuffer>,
    /// `capture` was sent: it waits for a change.
    waiting: bool,
}

/// What a source was made from: a window (its handle's identifier) or a
/// screen.
pub enum SourceData {
    Window(Option<String>),
    Screen(Option<Output>),
}

/// Which session an object belongs to.
pub struct Key(u64);

impl Forge {
    /// The window of a handle's identifier, while it is open.
    fn window_of(&self, identifier: &str) -> Option<u32> {
        self.protocols.foreign_handles.iter().find(|(_, h)| h.identifier() == identifier).map(|(id, _)| *id)
    }

    /// The size it is shared at: its own, in the pixels of the screen.
    /// `None` if it is no longer there.
    fn capture_size(&self, target: &Target) -> Option<(Size<i32, Physical>, f64)> {
        match target {
            Target::Window(id, _) => {
                let scale = self.output.as_ref().map_or(1.0, |o| o.current_scale().fractional_scale());
                let size = self.window_by_id(*id)?.geometry().size.to_f64().to_physical(scale).to_i32_round::<i32>();
                Some(((size.w.max(1), size.h.max(1)).into(), scale))
            }
            Target::Screen(output) => {
                self.space.outputs().find(|o| *o == output)?;
                Some((output.current_mode()?.size, output.current_scale().fractional_scale()))
            }
        }
    }

    fn new_session(&mut self, client_session: New<CaptureSession>, target: Option<Target>, pointer: bool, init: &mut DataInit<'_, Self>) {
        let key = self.window_captures.next;
        self.window_captures.next += 1;
        let resource = init.init(client_session, Key(key));
        match target.and_then(|t| Some((self.capture_size(&t)?.0, t))) {
            Some((size, target)) => {
                constraints(&resource, size);
                self.window_captures.sessions.insert(key, Session { resource, target: Some(target), pointer, size, seen: None, filled: Vec::new(), frame: None });
            }
            None => resource.stopped(),
        }
    }

    /// Ends the sessions showing something that is gone.
    fn end_sessions(&mut self, gone: impl Fn(&Target) -> bool) {
        for session in self.window_captures.sessions.values_mut() {
            if session.target.as_ref().is_some_and(&gone) {
                session.target = None;
                if let Some(frame) = session.frame.take().filter(|f| f.waiting) {
                    frame.resource.failed(FailureReason::Stopped);
                }
                session.resource.stopped();
            }
        }
    }

    /// A window closed: its captures end, and whoever shares it is told.
    pub fn window_capture_gone(&mut self, handle: &ForeignToplevelHandle) {
        let identifier = handle.identifier();
        self.end_sessions(|t| matches!(t, Target::Window(_, i) if *i == identifier));
        self.tell_broker(Request::SourceGone { source: format!("window:{identifier}") });
    }

    /// The same for a screen that was unplugged.
    pub fn screen_capture_gone(&mut self, output: &Output) {
        self.end_sessions(|t| matches!(t, Target::Screen(o) if o == output));
        self.tell_broker(Request::SourceGone { source: format!("screen:{}", output.name()) });
    }

    /// The broker wants to know what there is to share; answered at the next
    /// draw, when there is a renderer.
    pub fn list_sources(&mut self, request: u64, types: u32) {
        self.window_captures.listing.push((request, types));
        self.request_redraw_all();
    }

    /// Whether there is anything for [`Forge::fulfil_window_captures`].
    pub fn window_captures_wanted(&self) -> bool {
        !self.window_captures.listing.is_empty() || self.window_captures.sessions.values().any(|s| s.frame.as_ref().is_some_and(|f| f.waiting))
    }

    /// Called by the backends after `output`'s frame, with the renderer free.
    pub fn fulfil_window_captures(&mut self, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>) {
        for (request, types) in std::mem::take(&mut self.window_captures.listing) {
            let sources = self.sources(renderer, request, types);
            self.tell_broker(Request::Sources { request, sources });
        }
        // The lock screen is in front of everything, shared windows too.
        if self.lock.is_locked() {
            return;
        }
        let keys: Vec<u64> = self.window_captures.sessions.keys().copied().collect();
        for key in keys {
            self.fill_frame(renderer, key, output, glass);
        }
        self.pace_captured();
    }

    fn fill_frame(&mut self, renderer: &mut GlesRenderer, key: u64, drawn: &Output, glass: Option<&Glass>) {
        let Some(session) = self.window_captures.sessions.get(&key) else { return };
        if !session.frame.as_ref().is_some_and(|f| f.waiting) {
            return;
        }
        let Some(target) = session.target.clone() else { return };
        if matches!(&target, Target::Screen(o) if o != drawn) {
            return;
        }
        let Some((size, scale)) = self.capture_size(&target) else { return };
        let pointer = session.pointer;
        match &target {
            Target::Window(id, _) => {
                let Some(window) = self.window_by_id(*id) else { return };
                let mut elements = Vec::new();
                // Only while it is over this window: where else it goes is
                // not the app's to know.
                if pointer && self.pointer_over(&window)
                    && let Some(at) = self.space.element_location(&window)
                {
                    elements = self.capture_pointer(renderer, at.to_f64(), scale);
                }
                elements.extend(render::window_only(renderer, &window, scale).into_iter().map(ForgeElement::Surface));
                self.give_frame(renderer, key, size, scale, &elements, [0.0, 0.0, 0.0, 1.0]);
            }
            Target::Screen(output) => {
                let mut elements = Vec::new();
                if pointer
                    && let Some(geo) = self.space.output_geometry(output).map(|g| g.to_f64())
                    && self.seat.get_pointer().is_some_and(|p| geo.contains(p.current_location()))
                {
                    elements = self.capture_pointer(renderer, geo.loc, scale);
                }
                elements.extend(render::elements(self, renderer, output, glass));
                let clear = crate::winit::clear_colour(self);
                self.give_frame(renderer, key, size, scale, &elements, clear);
            }
        }
    }

    fn capture_pointer(&mut self, renderer: &mut GlesRenderer, origin: Point<f64, Logical>, scale: f64) -> Vec<ForgeElement> {
        let mut cursors = self.window_captures.cursors.take().unwrap_or_else(Cursors::new);
        let elements = self.pointer_elements(renderer, &mut cursors, origin, scale);
        self.window_captures.cursors = Some(cursors);
        elements
    }

    /// Is what the pointer is on a part of this window: its content or one of
    /// its menus, with nothing above it there.
    fn pointer_over(&self, window: &Window) -> bool {
        let Some(pointer) = self.seat.get_pointer() else { return false };
        let Hit::Surface(mut root, _) = self.under(pointer.current_location()) else { return false };
        while let Some(parent) = get_parent(&root) {
            root = parent;
        }
        if let Some(popup) = self.popups.find_popup(&root) {
            let Ok(of) = find_popup_root_surface(&popup) else { return false };
            root = of;
        }
        window.wl_surface().is_some_and(|s| *s == root)
    }

    /// Whether the waiting frame can take a picture of `size`. A new size is
    /// told to the client; a buffer of another one, also one asked for before
    /// the client had heard, fails for that reason and nothing worse (an
    /// unknown failure ends a share).
    pub fn frame_fits(&mut self, key: u64, size: Size<i32, Physical>) -> bool {
        let Some(session) = self.window_captures.sessions.get_mut(&key) else { return false };
        if session.size != size {
            session.size = size;
            session.seen = None;
            session.filled.clear();
            constraints(&session.resource, size);
            if let Some(frame) = session.frame.take() {
                frame.resource.failed(FailureReason::BufferConstraints);
            }
            return false;
        }
        let fits = session.frame.as_ref().and_then(|f| f.buffer.as_ref()).is_some_and(|b| {
            with_buffer_contents(b, |_, _, d| d.width == size.w && d.height == size.h).unwrap_or(false)
        });
        if !fits {
            if let Some(frame) = session.frame.take() {
                frame.resource.failed(FailureReason::BufferConstraints);
            }
        }
        fits
    }

    /// Fills the waiting frame, if anything changed since the last one.
    fn give_frame<E: RenderElement<GlesRenderer>>(&mut self, renderer: &mut GlesRenderer, key: u64, size: Size<i32, Physical>, scale: f64, elements: &[E], clear: [f32; 4]) {
        if !self.frame_fits(key, size) {
            return;
        }
        let Some(session) = self.window_captures.sessions.get_mut(&key) else { return };
        let Some(wanted) = session.frame.as_ref().and_then(|f| f.buffer.as_ref()).map(Resource::id) else { return };
        let seen = session.seen.get_or_insert_with(|| OutputDamageTracker::new(size, scale, Transform::Normal));
        let changed = matches!(seen.damage_output(1, elements), Ok((Some(_), _)));
        if !changed && session.filled.contains(&wanted) {
            return;
        }
        // No stream has more than a handful.
        session.filled.retain(|b| *b != wanted);
        session.filled.truncate(15);
        session.filled.insert(0, wanted);
        let Some(Frame { resource, buffer: Some(buffer), .. }) = session.frame.take() else { return };
        let written = capture::offscreen(renderer, size, scale, elements, clear)
            .map(|pixels| capture::write_shm(&buffer, &pixels, size.w as usize, size.h as usize, false));
        if !matches!(written, Ok(true)) {
            resource.failed(FailureReason::Unknown);
            return;
        }
        resource.transform(wl_output::Transform::Normal);
        resource.damage(0, 0, size.w, size.h);
        let now = capture::now();
        resource.presentation_time((now.0 >> 32) as u32, now.0 as u32, now.1);
        resource.ready();
        tracing::debug!("shared frame {}x{}", size.w, size.h);
    }

    /// A surface of a shared window committed.
    pub fn captured_window_committed(&mut self, root: &WlSurface) {
        if self.window_captures.sessions.is_empty() {
            return;
        }
        let shared = self
            .window_captures
            .sessions
            .values()
            .filter_map(|s| match s.target { Some(Target::Window(id, _)) => self.window_by_id(id), _ => None })
            .any(|w| w.wl_surface().is_some_and(|s| *s == *root));
        if shared {
            self.pace_captured();
        }
    }

    /// The shared windows no screen is showing get no frame callbacks, and
    /// would stop drawing: they get them here, one short timer at a time, and
    /// only while a frame is awaited. A window that draws nothing more wakes
    /// nothing more.
    fn pace_captured(&mut self) {
        if self.window_captures.pacing || self.unseen_shared().is_empty() {
            return;
        }
        let added = self.loop_handle.insert_source(Timer::from_duration(PACE), |_, _, state| {
            state.window_captures.pacing = false;
            let Some(output) = state.output.clone() else { return TimeoutAction::Drop };
            let time = state.start_time.elapsed();
            for window in state.unseen_shared() {
                window.send_frame(&output, time, Some(Duration::ZERO), |_, _| Some(output.clone()));
            }
            let _ = state.display_handle.flush_clients();
            TimeoutAction::Drop
        });
        self.window_captures.pacing = added.is_ok();
    }

    fn unseen_shared(&self) -> Vec<Window> {
        self.window_captures
            .sessions
            .values()
            .filter(|s| s.frame.as_ref().is_some_and(|f| f.waiting))
            .filter_map(|s| match s.target { Some(Target::Window(id, _)) => self.window_by_id(id), _ => None })
            .filter(|w| !self.space.elements().any(|shown| shown == w))
            .collect()
    }

    /// Every screen and window that may be offered, each with a picture.
    fn sources(&mut self, renderer: &mut GlesRenderer, request: u64, types: u32) -> Vec<Source> {
        let dir = self.permissions.preview_dir();
        if let Some(d) = &dir {
            let _ = std::fs::DirBuilder::new().mode(0o700).create(d);
        }
        if self.lock.is_locked() {
            return Vec::new();
        }
        let mut found = Vec::new();
        let mut n = 0;
        let mut preview = |rgba: Vec<u8>, size: Size<i32, Physical>| {
            n += 1;
            let path = dir.as_ref()?.join(format!("{request}-{n}.png"));
            capture::save_png(rgba, size.w as u32, size.h as u32, &path).ok()?;
            Some(path.to_string_lossy().into_owned())
        };
        if types & 1 != 0 {
            let outputs: Vec<Output> = self.space.outputs().cloned().collect();
            for output in outputs {
                let Some(size) = output.current_mode().map(|m| m.size) else { continue };
                let picture = capture::capture(self, renderer, &output, None, smithay::utils::Rectangle::from_size(size))
                    .ok()
                    .map(|rgba| capture::shrink(&rgba, size, PREVIEW))
                    .and_then(|(rgba, size)| preview(rgba, size));
                found.push(Source { id: format!("screen:{}", output.name()), window: false, title: output.name(), app: String::new(), preview: picture });
            }
        }
        if types & 2 != 0 {
            let windows: Vec<(Window, String)> = self
                .all_windows()
                .filter_map(|w| Some((w.clone(), self.protocols.foreign_handles.get(&win_data(w, |d| d.id))?.identifier())))
                .collect();
            for (window, identifier) in windows {
                let geometry = window.geometry().size;
                let scale = (PREVIEW as f64 / geometry.w.max(geometry.h).max(1) as f64).min(1.0);
                let size: Size<i32, Physical> = geometry.to_f64().to_physical(scale).to_i32_round::<i32>();
                let size: Size<i32, Physical> = (size.w.max(1), size.h.max(1)).into();
                let elements = render::window_only(renderer, &window, scale);
                let picture = capture::offscreen(renderer, size, scale, &elements, [0.0, 0.0, 0.0, 1.0]).ok().and_then(|rgba| preview(rgba, size));
                found.push(Source {
                    id: format!("window:{identifier}"),
                    window: true,
                    title: crate::win::title(&window),
                    app: crate::win::app_id(&window),
                    preview: picture,
                });
            }
        }
        found
    }

    fn drop_session(&mut self, key: u64) {
        self.window_captures.sessions.remove(&key);
    }
}

fn constraints(session: &CaptureSession, size: Size<i32, Physical>) {
    session.buffer_size(size.w as u32, size.h as u32);
    session.shm_format(wl_shm::Format::Xrgb8888);
    session.done();
}

impl GlobalDispatch<SourceManager, Allowed> for Forge {
    fn bind(_: &mut Self, _: &DisplayHandle, _: &Client, resource: New<SourceManager>, _: &Allowed, init: &mut DataInit<'_, Self>) {
        init.init(resource, ());
    }

    fn can_view(client: Client, allowed: &Allowed) -> bool {
        allowed.sees(&client)
    }
}

impl GlobalDispatch<CopyManager, Allowed> for Forge {
    fn bind(_: &mut Self, _: &DisplayHandle, _: &Client, resource: New<CopyManager>, _: &Allowed, init: &mut DataInit<'_, Self>) {
        init.init(resource, ());
    }

    fn can_view(client: Client, allowed: &Allowed) -> bool {
        allowed.sees(&client)
    }
}

impl Dispatch<SourceManager, ()> for Forge {
    fn request(_: &mut Self, _: &Client, _: &SourceManager, request: source_manager::Request, _: &(), _: &DisplayHandle, init: &mut DataInit<'_, Self>) {
        if let source_manager::Request::CreateSource { source, toplevel_handle } = request {
            let identifier = ForeignToplevelHandle::from_resource(&toplevel_handle).map(|h| h.identifier());
            init.init(source, SourceData::Window(identifier));
        }
    }
}

impl GlobalDispatch<OutputManager, Allowed> for Forge {
    fn bind(_: &mut Self, _: &DisplayHandle, _: &Client, resource: New<OutputManager>, _: &Allowed, init: &mut DataInit<'_, Self>) {
        init.init(resource, ());
    }

    fn can_view(client: Client, allowed: &Allowed) -> bool {
        allowed.sees(&client)
    }
}

impl Dispatch<OutputManager, ()> for Forge {
    fn request(_: &mut Self, _: &Client, _: &OutputManager, request: output_manager::Request, _: &(), _: &DisplayHandle, init: &mut DataInit<'_, Self>) {
        if let output_manager::Request::CreateSource { source, output } = request {
            init.init(source, SourceData::Screen(Output::from_resource(&output)));
        }
    }
}

impl Dispatch<ExtImageCaptureSourceV1, SourceData> for Forge {
    fn request(_: &mut Self, _: &Client, _: &ExtImageCaptureSourceV1, _: ext_image_capture_source_v1::Request, _: &SourceData, _: &DisplayHandle, _: &mut DataInit<'_, Self>) {}
}

impl Dispatch<CopyManager, ()> for Forge {
    fn request(state: &mut Self, client: &Client, _: &CopyManager, request: copy_manager::Request, _: &(), _: &DisplayHandle, init: &mut DataInit<'_, Self>) {
        match request {
            copy_manager::Request::CreateSession { session, source, options } => {
                let pointer = options.into_result().is_ok_and(|o| o.contains(copy_manager::Options::PaintCursors));
                let target = match source.data::<SourceData>() {
                    Some(SourceData::Window(Some(i))) => state.window_of(i).map(|id| Target::Window(id, i.clone())),
                    Some(SourceData::Screen(o)) => o.clone().map(Target::Screen),
                    _ => None,
                };
                // Reported like any capture, unless it is the portal's.
                let target = target.filter(|_| state.screen_captured(client));
                state.new_session(session, target, pointer, init);
            }
            copy_manager::Request::CreatePointerCursorSession { session, .. } => {
                // The pointer goes into the picture or not at all: a cursor
                // session never sees it enter.
                init.init(session, ());
            }
            _ => {}
        }
    }
}

impl Dispatch<CursorSession, ()> for Forge {
    fn request(state: &mut Self, _: &Client, _: &CursorSession, request: cursor_session::Request, _: &(), _: &DisplayHandle, init: &mut DataInit<'_, Self>) {
        if let cursor_session::Request::GetCaptureSession { session } = request {
            state.new_session(session, None, false, init);
        }
    }
}

impl Dispatch<CaptureSession, Key> for Forge {
    fn request(state: &mut Self, _: &Client, _: &CaptureSession, request: capture_session::Request, key: &Key, _: &DisplayHandle, init: &mut DataInit<'_, Self>) {
        if let capture_session::Request::CreateFrame { frame } = request {
            let frame = init.init(frame, Key(key.0));
            // Some clients ask for a new frame without closing the one still
            // waiting (xdg-desktop-portal-wlr did when its consumer paused and
            // resumed). The protocol's error would end the share, so the newer
            // frame replaces the older, which never hears from us again (a
            // failure would make it drop the new one).
            match state.window_captures.sessions.get_mut(&key.0).filter(|s| s.target.is_some()) {
                Some(s) => s.frame = Some(Frame { resource: frame, buffer: None, waiting: false }),
                None => frame.failed(FailureReason::Stopped),
            }
        }
    }

    fn destroyed(state: &mut Self, _: ClientId, _: &CaptureSession, key: &Key) {
        state.drop_session(key.0);
    }
}

impl Dispatch<CaptureFrame, Key> for Forge {
    fn request(state: &mut Self, client: &Client, resource: &CaptureFrame, request: capture_frame::Request, key: &Key, _: &DisplayHandle, _: &mut DataInit<'_, Self>) {
        let allowed = matches!(request, capture_frame::Request::Capture) && state.screen_captured(client);
        let Some(frame) = state.window_captures.sessions.get_mut(&key.0).and_then(|s| s.frame.as_mut()).filter(|f| f.resource == *resource) else { return };
        match request {
            // Said here, not only in `destroyed`: that comes after the next
            // frame has been asked for.
            capture_frame::Request::Destroy => {
                if let Some(s) = state.window_captures.sessions.get_mut(&key.0) {
                    s.frame = None;
                }
            }
            capture_frame::Request::AttachBuffer { buffer } if !frame.waiting => frame.buffer = Some(buffer),
            capture_frame::Request::Capture => {
                if frame.waiting {
                    resource.post_error(capture_frame::Error::AlreadyCaptured, "captured twice");
                } else if frame.buffer.is_none() {
                    resource.post_error(capture_frame::Error::NoBuffer, "no buffer");
                } else if allowed {
                    frame.waiting = true;
                    state.request_redraw_all();
                } else {
                    resource.failed(FailureReason::Stopped);
                }
            }
            _ => {}
        }
    }

    fn destroyed(state: &mut Self, _: ClientId, resource: &CaptureFrame, key: &Key) {
        if let Some(s) = state.window_captures.sessions.get_mut(&key.0) {
            if s.frame.as_ref().is_some_and(|f| f.resource == *resource) {
                s.frame = None;
            }
        }
    }
}

