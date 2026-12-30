//! What one frame of an output is made of, front to back: the window
//! switcher and the shell's overlay (launcher, quick settings, toasts: each
//! panel on a pane of live glass, panes.rs), then the shell's top
//! layers (bar, dock, Control Center) each over its glass pane, windows on
//! their way out (closing, minimising), the windows (content with rounded
//! corners, title bar, glass pane behind both), then the bottom layers (the
//! wallpaper). A fullscreen window on top covers the bar and dock, and gets
//! no glass or rounding.
//!
//! Animations (anim.rs) only change where things are drawn: each window's
//! elements are scaled and moved from its real frame to its animated one
//! (`Warp`); glass panes and rounded corners are made at the animated rect.

use std::{cell::RefCell, time::Instant};

use smithay::{
    backend::renderer::{
        element::{
            AsRenderElements, Kind,
            memory::{MemoryRenderBuffer, MemoryRenderBufferRenderElement},
            render_elements,
            surface::{WaylandSurfaceRenderElement, render_elements_from_surface_tree},
            texture::TextureRenderElement,
            utils::{CropRenderElement, Relocate, RelocateRenderElement, RescaleRenderElement},
        },
        gles::{GlesPixelProgram, GlesRenderer, GlesTexture},
    },
    desktop::{LayerSurface, PopupManager, Window, layer_map_for_output},
    output::Output,
    reexports::wayland_server::{Resource, backend::ObjectId, protocol::wl_surface::WlSurface},
    utils::{Logical, Physical, Point, Rectangle, Scale, Size},
    wayland::shell::wlr_layer::{KeyboardInteractivity, Layer},
};

use crate::{
    lock::{CLOCK_SIZE, LINE_SIZE, PILL_SIZE, Piece},
    anim::{self, Anim, Body, Ghost, Look, RectF, Subject},
    contrast,
    deco::{BAR_HEIGHT, BarLook},
    glass::{Glass, Liquid, Pane, Part, Rounded, Want},
    material::Thickness,
    state::{Forge, win_data},
};

render_elements! {
    pub InnerElement<=GlesRenderer>;
    Surface=WaylandSurfaceRenderElement<GlesRenderer>,
    Bar=MemoryRenderBufferRenderElement<GlesRenderer>,
    Rounded=Rounded<WaylandSurfaceRenderElement<GlesRenderer>>,
    Snapshot=TextureRenderElement<GlesTexture>,
    RoundedSnapshot=Rounded<TextureRenderElement<GlesTexture>>,
}

render_elements! {
    pub ForgeElement<=GlesRenderer>;
    Surface=WaylandSurfaceRenderElement<GlesRenderer>,
    Bar=MemoryRenderBufferRenderElement<GlesRenderer>,
    Glass=Liquid,
    Inner=InnerElement,
    Warped=RelocateRenderElement<RescaleRenderElement<InnerElement>>,
    Cropped=CropRenderElement<RelocateRenderElement<RescaleRenderElement<InnerElement>>>,
    Solid=smithay::backend::renderer::element::solid::SolidColorRenderElement,
    Shadow=smithay::backend::renderer::gles::element::PixelShaderElement,
    Mesh=crate::motion_draw::Mesh,
}

/// Panels that open where the pointer is, not on the first screen.
pub const FOLLOWS_POINTER: [&str; 5] = ["tongs", "tongs-outside", "striker", "bellows", crate::permissions::ASK];

/// The shell's surfaces that sit on glass: their corner radii (top-left,
/// top-right, bottom-right, bottom-left), as Forge Shell, Forge Control and
/// Meniscus's drop-down draw them, and how thick their glass is.
fn shell_glass(namespace: &str, theme_radius: f32) -> Option<([f32; 4], Thickness)> {
    match namespace {
        "forge-bar" => Some(([theme_radius.clamp(6.0, 17.0); 4], Thickness::Thin)),
        // The now-playing card above the dock.
        "forge-playing" => Some(([24.0; 4], Thickness::Regular)),
        // Quick settings.
        "forge-control" => Some(([20.0; 4], Thickness::Thick)),
        // The drop-down: the same slab as its windows.
        "forge-terminal" => Some(([18.0; 4], Thickness::Regular)),
        // Forge's own overlays: Tongs, Striker, and Bellows's pill.
        "tongs" => Some(([22.0; 4], Thickness::Thick)),
        "striker" => Some(([20.0; 4], Thickness::Thick)),
        "bellows" => Some(([28.0; 4], Thickness::Thick)),
        _ => None,
    }
}

/// Shell layers drawn as separate glass pieces, read from their input
/// region: hearth-shell sets one rectangle per piece. "forge-bar": a pill
/// per module in the floating styles (none in classic: the whole bar takes
/// input). "forge-widgets": a card per desktop widget. "forge-dock": the
/// dock's pill (radius 26) and its name label; the thin strip that wakes a
/// hidden dock gets none. A rectangle covering
/// the whole surface (the widget layer in edit mode) only takes input and
/// gets no glass. Surface-local, with each piece's corner radius.
fn glass_parts(layer: &LayerSurface, size: Size<i32, Logical>) -> Vec<(Rectangle<i32, Logical>, f32)> {
    use smithay::wayland::compositor::{RectangleKind, SurfaceAttributes, with_states};
    let (max, round): (usize, fn(Rectangle<i32, Logical>) -> f32) = match layer.namespace() {
        "forge-bar" => (16, |r| r.size.h as f32 / 2.0),
        "forge-dock" => (4, |r| if r.size.h >= 56 { DOCK_RADIUS } else { r.size.h as f32 / 2.0 }),
        "forge-widgets" => (64, |r| (r.size.w.min(r.size.h) as f32 / 2.0).min(WIDGET_RADIUS)),
        _ => return Vec::new(),
    };
    with_states(layer.wl_surface(), |s| {
        let mut attrs = s.cached_state.get::<SurfaceAttributes>();
        attrs.current().input_region.as_ref().map_or_else(Vec::new, |r| {
            let added = r.rects.iter().filter(|(k, r)| matches!(k, RectangleKind::Add) && r.size.w > 0 && r.size.h > 0).map(|(_, r)| *r);
            join_bands(added)
                .into_iter()
                .filter(|r| !(r.size.w >= size.w && r.size.h >= size.h) && (r.size.h >= 8 || r.size.w < 8))
                .take(max)
                .map(|r| (r, round(r)))
                .collect()
        })
    })
}

/// GTK hands an input region over in horizontal bands, top down: a card
/// beside a shorter one arrives in slices. Slices with the same sides that
/// sit on each other are one piece again.
fn join_bands(bands: impl IntoIterator<Item = Rectangle<i32, Logical>>) -> Vec<Rectangle<i32, Logical>> {
    let mut out: Vec<Rectangle<i32, Logical>> = Vec::new();
    for r in bands {
        match out.iter_mut().find(|o| o.loc.x == r.loc.x && o.size.w == r.size.w && o.loc.y + o.size.h == r.loc.y) {
            Some(o) => o.size.h += r.size.h,
            None => out.push(r),
        }
    }
    out
}

/// The corner radius of hearth-shell's widget cards (widgets/card.dart).
const WIDGET_RADIUS: f32 = 22.0;
const DOCK_RADIUS: f32 = 26.0;

/// Draws elements made for the rect `from` (logical, global) at `to`
/// instead: scaled from `from`'s corner, then moved.
#[derive(Clone, Copy)]
struct Warp {
    from: RectF,
    to: RectF,
    scale: f64,
    out_loc: Point<f64, Logical>,
}

impl Warp {
    fn new(from: Rectangle<i32, Logical>, to: RectF, scale: f64, out_loc: Point<i32, Logical>) -> Self {
        Warp { from: from.to_f64(), to, scale, out_loc: out_loc.to_f64() }
    }

    fn identity(&self) -> bool {
        let d = |a: f64, b: f64| (a - b).abs() < 0.01;
        d(self.from.loc.x, self.to.loc.x) && d(self.from.loc.y, self.to.loc.y) && d(self.from.size.w, self.to.size.w) && d(self.from.size.h, self.to.size.h)
    }

    fn k(&self) -> (f64, f64) {
        (self.to.size.w / self.from.size.w.max(1.0), self.to.size.h / self.from.size.h.max(1.0))
    }

    /// Where a rect (logical, global) inside `from` is drawn, in output pixels.
    fn rect_px(&self, r: Rectangle<i32, Logical>) -> Rectangle<i32, Physical> {
        let (kx, ky) = self.k();
        let r = r.to_f64();
        let x = self.to.loc.x + (r.loc.x - self.from.loc.x) * kx - self.out_loc.x;
        let y = self.to.loc.y + (r.loc.y - self.from.loc.y) * ky - self.out_loc.y;
        Rectangle::<f64, Logical>::new((x, y).into(), (r.size.w * kx, r.size.h * ky).into())
            .to_physical(self.scale)
            .to_i32_round()
    }

    fn radius(&self, r: f32) -> f32 {
        let (kx, ky) = self.k();
        r * kx.min(ky) as f32
    }

    fn wrap(&self, e: impl Into<InnerElement>) -> ForgeElement {
        let e = e.into();
        if self.identity() {
            return ForgeElement::Inner(e);
        }
        ForgeElement::Warped(self.moved(e))
    }

    fn moved(&self, e: InnerElement) -> RelocateRenderElement<RescaleRenderElement<InnerElement>> {
        let (kx, ky) = self.k();
        let origin: Point<i32, Physical> = (self.from.loc - self.out_loc).to_physical(self.scale).to_i32_round();
        let target: Point<i32, Physical> = (self.to.loc - self.out_loc).to_physical(self.scale).to_i32_round();
        let rescaled = RescaleRenderElement::from_element(e, origin, Scale { x: kx, y: ky });
        RelocateRenderElement::from_element(rescaled, target - origin, Relocate::Relative)
    }
}

/// The wallpaper layers drawn and blurred again if they changed. Called
/// before the output's own framebuffer is bound: drawing into the glass's
/// textures in the middle of a frame loses the window surface.
pub fn update_glass(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: &mut Glass) {
    glass.set_look(state.glass_look());
    glass.blur_on = state.blur_enabled();
    glass.retain_panes(|id| {
        id.is_null()
            || state.space.elements().any(|w| crate::win::surface(w).is_some_and(|s| &s.id() == id))
            || state.ghosts.iter().any(|g| &g.sub.key == id)
            || state.stage.has(id)
            || layer_map_for_output(output).layers().any(|l| &l.wl_surface().id() == id)
    });
    let scale = output.current_scale().fractional_scale();
    let size = output.current_mode().map(|m| m.size).unwrap_or_default();
    glass.set_output(size, scale);
    state.wallpaper_prepare(renderer);
    if !glass.wants_backdrop() {
        return;
    }
    let map = layer_map_for_output(output);
    let mut wallpaper: Vec<ForgeElement> = Vec::new();
    // A live wallpaper (forge-livewall) is left out: the glass blurs its
    // still poster (the compositor's own wallpaper, under it), so moving
    // pictures cost no blur every frame. The desktop widgets are left out
    // too: a ticking clock would blur the wallpaper again every second.
    for layer in map.layers().rev().filter(|l| matches!(l.layer(), Layer::Bottom | Layer::Background) && !matches!(l.namespace(), "forge-livewall" | "forge-widgets" | "forge-playing")) {
        let geo = map.layer_geometry(layer).unwrap_or_default();
        wallpaper.extend(layer.render_elements::<ForgeElement>(renderer, geo.loc.to_physical_precise_round(scale), scale.into(), 1.0));
    }
    drop(map);
    // The new picture whole, not the mix on screen: it's blurred once, and
    // the panes mix the two blurs.
    let (picture, fading) = state.wallpaper_target(renderer, size, scale);
    wallpaper.extend(picture.map(|e| ForgeElement::Inner(InnerElement::Snapshot(e))));
    if let Err(e) = glass.update(renderer, size, scale, &state.theme.theme, &wallpaper, fading) {
        tracing::warn!("glass: {e}");
    }
}

/// The shadow program, compiled once; None with shadows off or if it
/// wouldn't compile (said once).
pub fn shadow_program(state: &mut Forge, renderer: &mut GlesRenderer) -> Option<GlesPixelProgram> {
    if !state.config.effects.shadows || state.glass_look() == crate::glass::Look::Plain {
        return None;
    }
    state.shadow_shader.get_or_insert_with(|| crate::shadow::compile(renderer)).clone()
}

/// An output-pixel rect in output-local logical pixels.
fn logical(rect: Rectangle<i32, Physical>, scale: f64) -> Rectangle<i32, Logical> {
    rect.to_f64().to_logical(scale).to_i32_round()
}

/// A layer's open animation, kept in its user data: started when it first
/// shows something.
#[derive(Default)]
struct LayerAnim {
    shown: bool,
    anim: Option<Anim>,
    /// Its fade-out is running: the picture it still holds isn't drawn.
    closing: bool,
}

/// How a shell layer comes in: the bar drops in, the dock rises, menus
/// and panels grow and fade in; the wallpaper just appears.
pub fn layer_look(namespace: &str, layer: Layer, geo: Rectangle<i32, Logical>, anim: Option<&Anim>, now: Instant) -> Look {
    let f = geo.to_f64();
    let Some(a) = anim else { return Look { rect: f, alpha: 1.0 } };
    let t = a.t(now);
    let e = anim::ease_out_cubic(t);
    let alpha = anim::ease_out_cubic((t * 1.5).min(1.0)) as f32;
    let shifted = |dy: f64| Rectangle::new((f.loc.x, f.loc.y + dy).into(), f.size);
    match namespace {
        "forge-bar" => Look { rect: shifted(-(f.size.h + 10.0) * (1.0 - e)), alpha },
        "forge-dock" => Look { rect: shifted((f.size.h + 18.0) * (1.0 - e)), alpha },
        // The popups' overlay covers the screen: it fades and settles.
        "forge-popups" => Look { rect: shifted(10.0 * (1.0 - e)), alpha },
        // Its panels move one by one (panes.rs).
        "forge-overlay" => Look { rect: f, alpha: 1.0 },
        _ if matches!(layer, Layer::Top | Layer::Overlay) => {
            Look { rect: anim::scale_about_centre(f, 0.96 + 0.04 * anim::settle(t)), alpha }
        }
        _ => Look { rect: f, alpha: 1.0 },
    }
}

/// Call outside a frame: it draws into the glass's textures.
pub fn elements(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>) -> Vec<ForgeElement> {
    if state.lock.is_locked() {
        if let Some(g) = glass {
            g.live_off();
        }
        state.stage.clear();
        return lock_elements(state, renderer, output, glass);
    }

    let scale = output.current_scale().fractional_scale();
    let int_scale = output.current_scale().integer_scale();
    let out_geo = state.space.output_geometry(output).unwrap_or_default();
    let out_loc = out_geo.loc;
    let out_size = output.current_mode().map(|m| m.size).unwrap_or_default();
    let fb_h = out_size.h;
    let theme = state.theme.theme.clone();
    let radius = theme.corner_radius;
    let speed = theme.animations as f64;
    let now = Instant::now();
    let dt = now.saturating_duration_since(state.last_frame).as_secs_f64().min(0.1);
    state.last_frame = now;
    let mut out: Vec<ForgeElement> = Vec::new();

    let shadow = shadow_program(state, renderer);
    let layer_anim = std::cell::Cell::new(false);
    let layer_elements = |renderer: &mut GlesRenderer, which: &[Layer], glass: Option<&Glass>, question: bool| -> Vec<ForgeElement> {
        let mut v = Vec::new();
        let map = layer_map_for_output(output);
        for layer in map.layers().rev().filter(|l| which.contains(&l.layer()) && l.namespace() != "forge-overlay" && (l.namespace() == crate::permissions::ASK) == question) {
            let geo = map.layer_geometry(layer).unwrap_or_default();
            let animates = !matches!(layer.layer(), Layer::Background | Layer::Bottom);
            layer.user_data().insert_if_missing(|| RefCell::new(LayerAnim::default()));
            let data = layer.user_data().get::<RefCell<LayerAnim>>().unwrap();
            let draw = |renderer: &mut GlesRenderer, alpha: f32| {
                layer.render_elements::<InnerElement>(renderer, geo.loc.to_physical_precise_round(scale), scale.into(), alpha)
            };
            // At rest in a 1x1 corner (Tongs), or opened again before it got
            // there: the next picture animates in again.
            let reopened = data.borrow().closing && layer.cached_state().keyboard_interactivity != KeyboardInteractivity::None;
            if geo.size.w <= 1 || reopened {
                *data.borrow_mut() = LayerAnim::default();
            } else if data.borrow().closing {
                continue;
            }
            let current = data.borrow().anim.filter(|a| !a.done(now));
            if current.is_some() {
                layer_anim.set(true);
            }
            let look = layer_look(layer.namespace(), layer.layer(), geo, current.as_ref(), now);
            let mut elems = draw(renderer, look.alpha);
            let mut look = look;
            if elems.is_empty() {
                *data.borrow_mut() = LayerAnim::default();
                continue;
            }
            if animates && !data.borrow().shown && geo.size.w > 1 {
                layer_anim.set(true);
                let a = Anim::new(anim::Kind::Pop, anim::LAYER_MS, speed);
                *data.borrow_mut() = LayerAnim { shown: true, anim: a, closing: false };
                look = layer_look(layer.namespace(), layer.layer(), geo, a.as_ref(), now);
                elems = draw(renderer, look.alpha);
            }
            data.borrow_mut().shown = geo.size.w > 1;
            let global = Rectangle::new(geo.loc + out_loc, geo.size);
            let rect_global = Rectangle::new(look.rect.loc + out_loc.to_f64(), look.rect.size);
            let warp = Warp::new(global, rect_global, scale, out_loc);
            v.extend(elems.into_iter().map(|e| warp.wrap(e)));
            let Some(glass) = glass else { continue };
            // A floating panel's pills, the desktop widgets: a piece of
            // glass behind each, nothing in the gaps. Else one pane behind
            // the whole surface.
            let parts = glass_parts(layer, geo.size);
            // A surface at rest in a 1x1 corner has no glass.
            let panes: Vec<(Rectangle<i32, Physical>, [f32; 4], Thickness)> = if parts.is_empty() && geo.size.w > 1 {
                shell_glass(layer.namespace(), radius).map(|(r, t)| (warp.rect_px(global), r, t)).into_iter().collect()
            } else {
                parts.iter().map(|(r, round)| (warp.rect_px(Rectangle::new(r.loc + global.loc, r.size)), [*round; 4], Thickness::Thin)).collect()
            };
            let key = layer.wl_surface().id();
            // The widget cards' and the bar pills' glass is as dense as
            // their text needs. A pill's width follows its figures: a few
            // pixels of that ask nothing new of the picture.
            let guard: Option<(crate::glass::Need, i32)> = match layer.namespace() {
                "forge-widgets" => Some((contrast::needed_on_card, 0)),
                "forge-bar" if !parts.is_empty() => Some((contrast::needed_on_pill, (24.0 * scale) as i32)),
                _ => None,
            };
            let floors = if let Some((need, slack)) = guard {
                let rects: Vec<_> = panes.iter().map(|p| p.0).collect();
                let (floors, busy) = glass.guard_cards(renderer, &key, &rects, &theme, dt, need, slack);
                if busy {
                    layer_anim.set(true);
                }
                floors
            } else {
                Vec::new()
            };
            let mut shadows = Vec::new();
            for (i, (rect, radii, thickness)) in panes.into_iter().enumerate() {
                let pane = Pane {
                    rect,
                    radii: radii.map(|r| warp.radius(r) * scale as f32),
                    thickness,
                    alpha: look.alpha,
                    focused: true,
                    rim: 1.0,
                    part: Part::Whole,
                    live: false,
                    floor: floors.get(i).copied().unwrap_or(0.0),
                };
                v.extend(glass.pane(renderer, &key, i, pane, &theme));
                if let Some(shader) = &shadow {
                    let mut slots = glass.shadows.borrow_mut();
                    let mut slot = slots.remove(&(key.clone(), i));
                    let e = crate::shadow::element(&mut slot, shader, logical(rect, scale), warp.radius(radii[2]), glass.look.shadow(thickness), true, look.alpha);
                    slots.extend(slot.map(|s| ((key.clone(), i), s)));
                    shadows.push(ForgeElement::Shadow(e));
                }
            }
            v.extend(shadows);
        }
        v
    };

    // Glass only for the layers that ask (the widget cards).
    let wallpaper = layer_elements(renderer, &[Layer::Bottom, Layer::Background], glass, false);
    out.extend(snap_elements(state, output));

    let fullscreen_top = state.space.elements().last().is_some_and(|w| win_data(w, |d| d.fullscreen));
    if fullscreen_top {
        out.extend(layer_elements(renderer, &[Layer::Overlay], glass, false));
    } else {
        out.extend(layer_elements(renderer, &[Layer::Overlay, Layer::Top], glass, false));
    }

    // Windows on their way out, over the rest.
    state.ghosts.retain(|g| !g.anim.done(now));
    if !state.ghosts.is_empty() {
        state.animating_now = true;
    }
    let ghosts = std::mem::take(&mut state.ghosts);
    for ghost in ghosts.iter().rev() {
        out.extend(subject_elements(renderer, &ghost.sub, ghost.look(now), 0, glass, &theme, scale, out_loc, fb_h));
    }
    state.ghosts = ghosts;
    // Windows moving with an effect: those still on screen are drawn in
    // their place below, the rest over the windows.
    if crate::motion_draw::glide(state, dt) {
        state.animating_now = true;
    }
    let mut moving_windows = Vec::new();
    for (window, mesh) in crate::motion_draw::meshes(state, renderer, output, glass) {
        match window {
            Some(window) => moving_windows.push((window, mesh)),
            None => out.extend(mesh.map(ForgeElement::Mesh)),
        }
    }

    let focused = state.focused_window();
    let windows: Vec<_> = state.space.elements().rev().cloned().collect();
    for window in windows {
        let Some(loc) = state.space.element_location(&window) else { continue };
        let geo = window.geometry();
        let origin: Point<i32, Logical> = loc - geo.loc;
        let tiled_ws = state.tiled_workspaces.contains(&state.active_workspace);
        let (fullscreen, maximized, moving) =
            win_data(&window, |d| (d.fullscreen, d.restore.is_some() && d.snapped.is_none() && (!tiled_ws || d.floating), d.moving));
        let bar = state.has_bar(&window);
        let maximized = maximized && state.edge_to_edge();
        let r = if fullscreen || maximized { 0.0 } else { radius };
        let frame = state.frame(&window).unwrap_or_default();

        // This frame's look: its animation (dropped once done) and lift.
        // With the page's spring there is no lift: a dragged window leans.
        let lifted = moving && state.springy().is_none();
        let (anim, lift, sprung) = win_data(&window, |d| {
            if d.anim.is_some_and(|a| a.done(now)) {
                d.anim = None;
            }
            d.lift = anim::step_lift(d.lift, if lifted { 1.0 } else { 0.0 }, dt, speed);
            (d.anim, d.lift, d.motion.drawn)
        });
        let mut look = anim::window_look(frame, anim.as_ref(), lift, now);
        if let Some(rect) = sprung {
            look.rect = rect;
        }
        if anim.is_some() || (lift - if lifted { 1.0 } else { 0.0 }).abs() > 0.002 {
            state.animating_now = true;
        }
        let morph = sprung.is_some() || matches!(anim.map(|a| a.kind), Some(anim::Kind::Morph { .. }));
        let frame_warp = Warp::new(frame, look.rect, scale, out_loc);
        // A gliding frame keeps its title bar's height: the content fills
        // the rest.
        let content_rect = Rectangle::new(loc, geo.size);
        let content_warp = if morph {
            let b = if bar { BAR_HEIGHT as f64 } else { 0.0 };
            let to = Rectangle::new((look.rect.loc.x, look.rect.loc.y + b).into(), (look.rect.size.w, (look.rect.size.h - b).max(1.0)).into());
            Warp::new(content_rect, to, scale, out_loc)
        } else {
            frame_warp
        };
        out.extend(popups(renderer, &window, (origin - out_loc).to_physical_precise_round(scale), scale, look.alpha).into_iter().map(|e| content_warp.wrap(e)));

        if let Some(i) = moving_windows.iter().position(|(w, _)| w == &window) {
            out.extend(moving_windows.swap_remove(i).1.map(ForgeElement::Mesh));
            // A client that hangs up needs what it last showed.
            if let (Some(ctx), Some(surface)) = (&state.render_ctx, crate::win::surface(&window)) {
                let snaps = anim::snapshot(&surface, ctx);
                if !snaps.is_empty() {
                    win_data(&window, |d| d.last = Some((snaps, geo)));
                }
            }
            continue;
        }

        let Some(surface) = crate::win::surface(&window) else { continue };
        // Forge rounds what it frames, and its own apps, which draw no
        // frame; other clients that draw their own decide their corners.
        let own = !bar && is_forge_app(&window);
        let round = (bar || own) && r > 0.0;
        let is_focused = focused.as_ref() == Some(&window);
        let pane = glass.filter(|_| !fullscreen).map(|g| {
            let pane = Pane {
                rect: frame_warp.rect_px(frame),
                radii: [frame_warp.radius(r) * scale as f32; 4],
                thickness: Thickness::Regular,
                alpha: look.alpha,
                focused: is_focused,
                rim: if r > 0.0 { 1.0 } else { 0.0 },
                // The rim lights the edge over the content where Forge has
                // cut the content to the pane's shape.
                part: if round && g.can_clip() { Part::Body } else { Part::Whole },
                live: false,
                floor: 0.0,
            };
            (g, pane)
        });
        if let Some((g, pane)) = pane.filter(|(_, p)| p.part == Part::Body) {
            out.extend(g.pane(renderer, &surface.id(), 0, Pane { part: Part::Rim, ..pane }, &theme));
        }
        out.extend(content(renderer, &surface, origin, content_rect, glass, round, own, r, &content_warp, scale, out_loc, fb_h, look.alpha));
        if let Some(ctx) = &state.render_ctx {
            let snaps = anim::snapshot(&surface, ctx);
            if !snaps.is_empty() {
                win_data(&window, |d| d.last = Some((snaps, geo)));
            }
        }

        if bar {
            let at = if morph { look.rect.loc } else { frame.loc.to_f64() };
            let width = if morph { look.rect.size.w.round() as i32 } else { frame.size.w };
            if let Some(e) = title_bar(state, renderer, &window, at - out_loc.to_f64(), width, scale, int_scale, focused.as_ref() == Some(&window), look.alpha) {
                out.push(if morph { ForgeElement::Bar(e) } else { frame_warp.wrap(e) });
            }
        }
        if let Some((g, pane)) = pane {
            out.extend(g.pane(renderer, &surface.id(), 0, pane, &theme));
        }
        // The shadow, behind everything of this window.
        let tiled_here = state.tiled_workspaces.contains(&state.active_workspace) && !win_data(&window, |d| d.floating);
        if !fullscreen && !maximized && !tiled_here && !crate::win::is_override_redirect(&window) {
            if let Some(shader) = &shadow {
                let r_local = Rectangle::<f64, Logical>::new(look.rect.loc - out_loc.to_f64(), look.rect.size).to_i32_round();
                let thickness = state.glass_look().shadow(Thickness::Regular);
                let e = win_data(&window, |d| crate::shadow::element(&mut d.shadow, shader, r_local, r, thickness, is_focused, look.alpha));
                out.push(ForgeElement::Shadow(e));
            }
        }
    }

    if fullscreen_top {
        out.extend(layer_elements(renderer, &[Layer::Top], glass, false));
    }
    out.extend(wallpaper);
    // The permission question goes over everything, the switcher and the
    // shell's overlay included.
    let question = layer_elements(renderer, &[Layer::Overlay, Layer::Top], glass, true);
    if layer_anim.get() {
        state.animating_now = true;
    }
    out.extend(wallpaper_elements(state, renderer, output));
    // What pops up goes on top, and sees all of the above behind its glass.
    let mut top = popup_elements(state, renderer, output, glass, &out, speed);
    top.extend(out);
    let mut top: Vec<ForgeElement> = question.into_iter().chain(top).collect();
    // Unlocked: the lock screen fades away over the desktop.
    if let Some(left) = state.lock.leaving_left(speed, now) {
        state.animating_now = true;
        let mut lock = lock_layers(state, renderer, output, glass, 1.0, left as f32);
        lock.append(&mut top);
        return lock;
    }
    top
}

/// The window switcher and the shell's overlay, over `below`.
fn popup_elements(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>, below: &[ForgeElement], speed: f64) -> Vec<ForgeElement> {
    let scale = output.current_scale().fractional_scale();
    let theme = state.theme.theme.clone();
    let out_loc = state.space.output_geometry(output).unwrap_or_default().loc;
    // At rest the shell keeps it the screen's size, above the screen.
    let overlay = find_layer(output, "forge-overlay").filter(|(_, geo)| geo.size.w > 1 && geo.size.h > 1 && geo.loc.y + geo.size.h > 0);
    if state.panes.step(Instant::now(), speed) && overlay.is_some() {
        state.animating_now = true;
    }
    let id = overlay.as_ref().map(|(l, _)| l.wl_surface().id());
    // None until the shell has said where its panels are.
    let panes = id.as_ref().is_some_and(|id| state.panes.declared(id));
    let to_px = |r: RectF, at: Point<i32, Logical>| -> Rectangle<i32, Physical> {
        Rectangle::new(r.loc + at.to_f64(), r.size).to_physical(scale).to_i32_round()
    };
    let switcher = state.switcher_view(output.current_scale().integer_scale(), glass.is_some()).and_then(|buf| {
        let out_geo = state.space.output_geometry(output)?;
        let (w, h) = crate::switcher::size(state.switcher.list.len());
        let loc = Point::<i32, Logical>::from(((out_geo.size.w - w) / 2, (out_geo.size.h - h) / 2));
        Some((buf, Rectangle::<i32, Logical>::new(loc, (w, h).into())))
    });

    let mut wants = Vec::new();
    if let (Some((_, geo)), true) = (&overlay, panes) {
        wants.extend(state.panes.views(geo.size).iter().map(|v| Want { id: v.id, rect: to_px(v.drawn, geo.loc), reach: to_px(v.reach, geo.loc), thickness: v.thickness }));
    }
    if let Some((_, rect)) = &switcher {
        let px = to_px(rect.to_f64(), (0, 0).into());
        wants.push(Want { id: SWITCHER, rect: px, reach: px, thickness: Thickness::Thick });
    }
    // Only liquid glass blurs what is really below, moving windows and all.
    if let Some(g) = glass.filter(|g| g.look != crate::glass::Look::Liquid) {
        g.live_off();
    }
    if let Some(g) = glass.filter(|g| g.look == crate::glass::Look::Liquid) {
        let clear = crate::winit::clear_colour(state);
        let report = g.live_update(renderer, below, &wants, &theme, clear);
        // Not for good: nothing else may draw to collect it.
        if report.pending {
            state.animating_now = true;
        }
        for (pane, samples) in report.samples {
            let Some(want) = wants.iter().find(|w| w.id == pane) else { continue };
            let was = if pane == SWITCHER { state.switcher.tint as f64 } else { state.panes.tint_target(pane) };
            let needed = contrast::needed(&samples, &want.thickness.material(&theme), theme.dark, was > 0.0);
            let tint = contrast::settle(was as f32, needed);
            if (tint as f64 - was).abs() > 1e-6 {
                state.animating_now = true;
                if pane == SWITCHER {
                    state.switcher.tint = tint;
                } else {
                    state.panes.set_tint(pane, tint as f64);
                }
            }
        }
    }

    let mut out = Vec::new();
    let shadow = shadow_program(state, renderer);
    if let Some((buf, rect)) = switcher {
        if let Ok(e) = MemoryRenderBufferRenderElement::from_buffer(renderer, rect.loc.to_f64().to_physical(scale), &buf, None, None, None, Kind::Unspecified) {
            out.push(ForgeElement::Bar(e));
        }
        if let Some(g) = glass {
            let px = to_px(rect.to_f64(), (0, 0).into());
            pane_at(&mut out, renderer, g, &ObjectId::null(), 0, px, crate::switcher::RADIUS as f64, Thickness::Thick, 1.0, state.switcher.tint, &theme, scale, &shadow);
        }
    }

    let Some((layer, geo)) = overlay else { return out };
    let surface = layer.wl_surface().clone();
    let at = |renderer: &mut GlesRenderer, alpha: f32| -> Vec<WaylandSurfaceRenderElement<GlesRenderer>> {
        render_elements_from_surface_tree(renderer, &surface, geo.loc.to_physical_precise_round(scale), scale, alpha, Kind::Unspecified)
    };
    let Some(g) = glass.filter(|_| panes) else {
        out.extend(at(renderer, 1.0).into_iter().map(ForgeElement::Surface));
        return out;
    };
    let key = surface.id();
    let views = state.panes.views(geo.size);
    let ids: Vec<usize> = views.iter().map(|v| v.id as usize).collect();
    g.retain_indices(&key, &ids);
    let fb_h = output.current_mode().map(|m| m.size.h).unwrap_or_default();
    let global = geo.loc + out_loc;
    for view in views.iter().rev().filter(|v| v.alpha > 0.001) {
        let rect = to_px(view.drawn, geo.loc);
        if view.content {
            // Painted at its resting place; drawn where the pane is.
            let shift = |r: RectF| Rectangle::new(r.loc + global.to_f64(), r.size);
            let warp = Warp { from: shift(Rectangle::new(view.rest.loc, view.now.size)), to: shift(view.drawn), scale, out_loc: out_loc.to_f64() };
            let radius = warp.radius(view.radius as f32) * scale as f32;
            for e in at(renderer, view.alpha) {
                let e: InnerElement = match g.clip(e, rect, radius, true, fb_h) {
                    Ok(e) => e.into(),
                    Err(e) => e.into(),
                };
                out.extend(CropRenderElement::from_element(warp.moved(e), scale, rect).map(ForgeElement::Cropped));
            }
        }
        pane_at(&mut out, renderer, g, &key, view.id as usize, rect, view.radius * view.drawn.size.w / view.now.size.w, view.thickness, view.alpha, view.tint_floor, &theme, scale, &shadow);
    }
    out
}

/// The switcher's id among the live panes (the shell's are small numbers).
const SWITCHER: u32 = u32::MAX;

/// A live pane and its shadow.
#[allow(clippy::too_many_arguments)]
fn pane_at(
    out: &mut Vec<ForgeElement>,
    renderer: &mut GlesRenderer,
    g: &Glass,
    key: &ObjectId,
    index: usize,
    rect: Rectangle<i32, Physical>,
    radius: f64,
    thickness: Thickness,
    alpha: f32,
    floor: f32,
    theme: &crate::theme::Theme,
    scale: f64,
    shadow: &Option<GlesPixelProgram>,
) {
    // A square pane is one that covers the screen (the app launcher's veil):
    // there is no edge of it to light.
    let rim = if radius > 0.0 { 1.0 } else { 0.0 };
    let p = Pane { rect, radii: [(radius * scale) as f32; 4], thickness, alpha, focused: true, rim, part: Part::Whole, live: true, floor };
    out.extend(g.pane(renderer, key, index, p, theme));
    if let Some(shader) = shadow {
        let mut slots = g.shadows.borrow_mut();
        let mut slot = slots.remove(&(key.clone(), index));
        let e = crate::shadow::element(&mut slot, shader, logical(rect, scale), radius as f32, g.look.shadow(thickness), true, alpha);
        slots.extend(slot.map(|s| ((key.clone(), index), s)));
        out.push(ForgeElement::Shadow(e));
    }
}

/// Forge's own apps: they draw no frame, so Forge rounds them.
pub fn is_forge_app(window: &Window) -> bool {
    crate::win::app_id(window).starts_with("org.forgeos.")
}

/// A window's content: its surface tree, with its corners rounded if asked
/// (all four with `top`, else the title bar has the top ones).
#[allow(clippy::too_many_arguments)]
fn content(
    renderer: &mut GlesRenderer,
    surface: &WlSurface,
    origin: Point<i32, Logical>,
    content_rect: Rectangle<i32, Logical>,
    glass: Option<&Glass>,
    round: bool,
    top: bool,
    r: f32,
    warp: &Warp,
    scale: f64,
    out_loc: Point<i32, Logical>,
    fb_h: i32,
    alpha: f32,
) -> Vec<ForgeElement> {
    let elems: Vec<WaylandSurfaceRenderElement<GlesRenderer>> =
        render_elements_from_surface_tree(renderer, surface, (origin - out_loc).to_physical_precise_round(scale), scale, alpha, Kind::Unspecified);
    match glass {
        Some(g) if round => {
            let rect = warp.rect_px(content_rect);
            let rs = warp.radius(r) * scale as f32;
            elems.into_iter().map(|e| match g.clip(e, rect, rs, top, fb_h) {
                Ok(e) => warp.wrap(e),
                Err(e) => warp.wrap(e),
            }).collect()
        }
        _ => elems.into_iter().map(|e| warp.wrap(e)).collect(),
    }
}

/// A window drawn from what `sub` holds, at `look`: one closing or
/// minimising, or (identity look, its own origin) into a motion texture.
/// `pane` numbers its glass pane.
#[allow(clippy::too_many_arguments)]
pub fn subject_elements(
    renderer: &mut GlesRenderer,
    sub: &Subject,
    look: Look,
    index: usize,
    glass: Option<&Glass>,
    theme: &crate::theme::Theme,
    scale: f64,
    out_loc: Point<i32, Logical>,
    fb_h: i32,
) -> Vec<ForgeElement> {
    let warp = Warp::new(sub.frame, look.rect, scale, out_loc);
    let own = sub.own;
    let round = (sub.bar.is_some() || own) && sub.radius > 0.0;
    let mut v = Vec::new();
    let pane = glass.zip(sub.glass).map(|(g, thickness)| {
        let pane = Pane {
            rect: warp.rect_px(sub.frame),
            radii: [warp.radius(sub.radius) * scale as f32; 4],
            thickness,
            alpha: look.alpha,
            focused: sub.focused,
            rim: if sub.radius > 0.0 { 1.0 } else { 0.0 },
            part: if round && g.can_clip() && thickness == Thickness::Regular { Part::Body } else { Part::Whole },
            live: false,
            floor: 0.0,
        };
        (g, pane)
    });
    if let Some((g, pane)) = pane.filter(|(_, p)| p.part == Part::Body) {
        v.extend(g.pane(renderer, &sub.key, index, Pane { part: Part::Rim, ..pane }, theme));
    }
    match &sub.body {
        Body::Live(window) => {
            if let Some(surface) = crate::win::surface(window) {
                if surface.is_alive() {
                    v.extend(content(renderer, &surface, sub.origin, sub.content, glass, round, own, sub.radius, &warp, scale, out_loc, fb_h, look.alpha));
                }
            }
        }
        Body::Snapshot(snaps) => {
            let content_px = warp.rect_px(sub.content);
            let rs = warp.radius(sub.radius) * scale as f32;
            for s in snaps {
                let at = (sub.origin + s.offset - out_loc).to_f64().to_physical(scale);
                let e = TextureRenderElement::from_static_texture(
                    s.id.clone(),
                    smithay::backend::renderer::Renderer::context_id(renderer),
                    at,
                    s.tex.clone(),
                    s.scale,
                    s.transform,
                    Some(look.alpha),
                    Some(s.src),
                    Some(s.size),
                    None,
                    Kind::Unspecified,
                );
                match glass {
                    Some(g) if round => v.push(match g.clip(e, content_px, rs, own, fb_h) {
                        Ok(e) => warp.wrap(e),
                        Err(e) => warp.wrap(e),
                    }),
                    _ => v.push(warp.wrap(e)),
                }
            }
        }
    }
    if let Some(bar) = &sub.bar {
        let at = (sub.frame.loc - out_loc).to_f64().to_physical(scale);
        if let Ok(e) = MemoryRenderBufferRenderElement::from_buffer(renderer, at, bar, Some(look.alpha), None, None, Kind::Unspecified) {
            v.push(warp.wrap(e));
        }
    }
    if let Some((g, pane)) = pane {
        v.extend(g.pane(renderer, &sub.key, index, pane, theme));
    }
    v
}

/// One window by itself, at the origin: its surfaces and its menus, nothing
/// above or below it. For sharing it.
pub fn window_only(renderer: &mut GlesRenderer, window: &Window, scale: f64) -> Vec<WaylandSurfaceRenderElement<GlesRenderer>> {
    let origin: Point<i32, Physical> = (Point::from((0, 0)) - window.geometry().loc).to_physical_precise_round(scale);
    let mut v = popups(renderer, window, origin, scale, 1.0);
    if let Some(surface) = crate::win::surface(window).filter(|s| s.is_alive()) {
        v.extend(render_elements_from_surface_tree::<_, WaylandSurfaceRenderElement<GlesRenderer>>(renderer, &surface, origin, scale, 1.0, Kind::Unspecified));
    }
    v
}

/// A window's menus and tooltips, never clipped by its corners.
fn popups(renderer: &mut GlesRenderer, window: &Window, origin: Point<i32, Physical>, scale: f64, alpha: f32) -> Vec<WaylandSurfaceRenderElement<GlesRenderer>> {
    let Some(toplevel) = window.toplevel() else { return Vec::new() };
    let mut v = Vec::new();
    for (popup, offset) in PopupManager::popups_for_surface(toplevel.wl_surface()) {
        let at = origin + (window.geometry().loc + offset - popup.geometry().loc).to_physical_precise_round(scale);
        v.extend(render_elements_from_surface_tree(renderer, popup.wl_surface(), at, scale, alpha, Kind::Unspecified));
    }
    v
}

/// A window's title bar, `width` wide at `at` (output-local).
#[allow(clippy::too_many_arguments)]
fn title_bar(
    state: &Forge,
    renderer: &mut GlesRenderer,
    window: &Window,
    at: Point<f64, Logical>,
    width: i32,
    scale: f64,
    int_scale: i32,
    focused: bool,
    alpha: f32,
) -> Option<MemoryRenderBufferRenderElement<GlesRenderer>> {
    let buffer = bar_buffer(state, window, width, int_scale, focused)?;
    MemoryRenderBufferRenderElement::from_buffer(renderer, at.to_physical(scale), &buffer, Some(alpha), None, None, Kind::Unspecified).ok()
}

/// A window's title bar painted for this width and focus.
pub fn bar_buffer(state: &Forge, window: &Window, width: i32, int_scale: i32, focused: bool) -> Option<MemoryRenderBuffer> {
    let title = crate::win::title(window);
    let look = BarLook {
        title,
        width,
        scale: int_scale,
        focused,
        hover: state.hover.as_ref().filter(|(w, _)| w == window).map(|(_, b)| *b),
        maximized: win_data(window, |d| d.restore.is_some() && d.snapped.is_none()),
        theme: state.theme.theme.clone(),
    };
    win_data(window, |d| {
        d.bar.update(look);
        d.bar.buffer.clone()
    })
}

/// The layer surfaces of `output` whose namespace is `ns`.
pub fn find_layer(output: &Output, ns: &str) -> Option<(LayerSurface, Rectangle<i32, Logical>)> {
    let map = layer_map_for_output(output);
    let layer = map.layers().find(|l| l.namespace() == ns)?.clone();
    let geo = map.layer_geometry(&layer)?;
    Some((layer, geo))
}

/// How a window leaves the screen.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Leave {
    /// Closed: what it last showed shrinks a little and fades.
    Close,
    /// To its icon in the dock.
    Minimize,
    /// Off with its workspace, this far sideways.
    Slide(f64),
}

/// Starts a window's ghost, from wherever the window is being drawn now.
/// Call while it is still in the space.
pub fn start_ghost(state: &mut Forge, window: &Window, leave: Leave) {
    let speed = state.theme.theme.animations as f64;
    let Some(mut frame) = state.frame(window) else { return };
    let Some(loc) = state.space.element_location(window) else { return };
    let Some(surface) = crate::win::surface(window) else { return };
    let mut geo = window.geometry();
    let mut snaps = Vec::new();
    if leave == Leave::Close {
        let Some(ctx) = state.render_ctx.clone() else { return };
        snaps = anim::snapshot(&surface, &ctx);
        // A client that hung up has lost some or all of its surfaces
        // already: what was last on screen stands in.
        if let Some((last, was)) = win_data(window, |d| d.last.take()) {
            if last.len() > snaps.len() {
                frame.size = (was.size.w, was.size.h + frame.size.h - geo.size.h).into();
                (snaps, geo) = (last, was);
            }
        }
    }
    let (fullscreen, maximized) = win_data(window, |d| (d.fullscreen, d.restore.is_some() && d.snapped.is_none()));
    let from = anim::window_look(frame, win_data(window, |d| d.anim).as_ref(), 0.0, Instant::now());
    let to = match leave {
        Leave::Close => anim::scale_about_centre(from.rect, anim::WINDOW_SCALE),
        Leave::Minimize => anim::shrunk_at(frame.to_f64(), state.dock_point(win_data(window, |d| d.id), frame)),
        Leave::Slide(dx) => Rectangle::new((frame.loc.x as f64 + dx, frame.loc.y as f64).into(), frame.size.to_f64()),
    };
    let (body, ms) = if leave != Leave::Close {
        let ms = if leave == Leave::Minimize { anim::MINIMIZE_MS } else { anim::SLIDE_MS };
        (Body::Live(window.clone()), ms)
    } else {
        if snaps.is_empty() {
            return;
        }
        (Body::Snapshot(snaps), anim::CLOSE_MS)
    };
    let bar = if state.has_bar(window) { win_data(window, |d| d.bar.buffer.clone()) } else { None };
    state.ghosts.retain(|g| g.window() != Some(window));
    let sub = Subject {
        body,
        frame,
        content: Rectangle::new(loc, geo.size),
        origin: loc - geo.loc,
        bar,
        key: surface.id(),
        radius: if fullscreen || (maximized && state.edge_to_edge()) { 0.0 } else { state.theme.theme.corner_radius },
        glass: (!fullscreen).then_some(Thickness::Regular),
        own: !win_data(window, |d| d.ssd) && is_forge_app(window),
        focused: true,
    };
    // theme.json's effects, where it names one; else as below.
    let sub = match leave {
        Leave::Close => state.show_close(window, sub),
        Leave::Minimize => state.show_minimise(window, sub),
        Leave::Slide(_) => Err(sub),
    };
    let Err(sub) = sub else { return };
    let Some(anim) = Anim::new(anim::Kind::Open, ms, speed) else { return };
    state.ghosts.push(Ghost {
        sub,
        from,
        to,
        anim,
        minimizing: leave == Leave::Minimize,
    });
}

/// A surface that rests as one pixel instead of going away (Tongs) has just
/// been told to: fade out the picture it still has.
pub fn start_rest_ghost(state: &mut Forge, layer: &LayerSurface, geo: Rectangle<i32, Logical>) {
    let Some(data) = layer.user_data().get::<RefCell<LayerAnim>>() else { return };
    {
        let mut data = data.borrow_mut();
        if !data.shown || data.closing || geo.size.w <= 1 {
            return;
        }
        data.closing = true;
    }
    start_layer_ghost(state, layer, geo);
}

/// A shell layer (a menu, the launcher) as it goes: what it last showed
/// fades away. Called while its textures are still there.
pub fn start_layer_ghost(state: &mut Forge, layer: &LayerSurface, geo: Rectangle<i32, Logical>) {
    let speed = state.theme.theme.animations as f64;
    // The overlay's panels close pane by pane, not as one picture.
    if matches!(layer.layer(), Layer::Background | Layer::Bottom) || layer.namespace() == "forge-overlay" {
        return;
    }
    let Some(ctx) = state.render_ctx.clone() else { return };
    let snaps = anim::snapshot(layer.wl_surface(), &ctx);
    if snaps.is_empty() {
        return;
    }
    let Some(anim) = Anim::new(anim::Kind::Open, anim::CLOSE_MS, speed) else { return };
    // The screen it is on; one already unmapped was on the pointer's.
    let on = state.space.outputs().find(|o| layer_map_for_output(o).layers().any(|l| l == layer)).or(state.output.as_ref());
    let out_loc = on.and_then(|o| state.space.output_geometry(o)).map(|g| g.loc).unwrap_or_default();
    let global = Rectangle::new(geo.loc + out_loc, geo.size);
    let f = global.to_f64();
    let from = anim::Look { rect: f, alpha: 1.0 };
    let to = match layer.namespace() {
        "forge-popups" => Rectangle::new((f.loc.x, f.loc.y + 8.0).into(), f.size),
        _ => anim::scale_about_centre(f, 0.96),
    };
    let glass = shell_glass(layer.namespace(), state.theme.theme.corner_radius);
    state.ghosts.push(Ghost {
        sub: Subject {
            body: Body::Snapshot(snaps),
            frame: global,
            content: global,
            origin: global.loc,
            bar: None,
            key: layer.wl_surface().id(),
            radius: glass.map(|(r, _)| r[2]).unwrap_or(0.0),
            glass: glass.map(|(_, t)| t),
            own: false,
            focused: true,
        },
        from,
        to,
        anim,
        minimizing: false,
    });
}

/// The wallpaper picture (two while fading), at the very back.
fn wallpaper_elements(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output) -> Vec<ForgeElement> {
    let Some(size) = output.current_mode().map(|m| m.size) else { return Vec::new() };
    let scale = output.current_scale().fractional_scale();
    state.wallpaper_elements(renderer, size, scale, 1.0).into_iter().map(|e| ForgeElement::Inner(InnerElement::Snapshot(e))).collect()
}

/// While a window is dragged to an edge, where it will snap.
fn snap_elements(state: &mut Forge, output: &Output) -> Vec<ForgeElement> {
    use smithay::backend::renderer::element::solid::SolidColorRenderElement;
    let mut out = Vec::new();
    let scale = output.current_scale().fractional_scale();
    let Some(out_geo) = state.space.output_geometry(output) else { return out };
    if let Some((rect, _)) = state.snap_preview {
        if out_geo.overlaps(rect) {
            let local = Rectangle::new(rect.loc - out_geo.loc, rect.size);
            let mut c = state.theme.theme.accent;
            c.3 = 0.22;
            let id = state.snap_preview_id.clone();
            let geo = local.to_physical_precise_round(scale);
            out.push(ForgeElement::Solid(SolidColorRenderElement::new(id, geo, state.snap_preview_commit, [c.0 * c.3, c.1 * c.3, c.2 * c.3, c.3], Kind::Unspecified)));
        }
    }
    out
}

/// Locked: only the lock screen, over an opaque backdrop. Nothing of the
/// session shows.
fn lock_elements(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>) -> Vec<ForgeElement> {
    let speed = state.theme.theme.animations as f64;
    let now = Instant::now();
    // The wallpaper and backdrop are whole from the first frame: only the
    // clock and field come in over them.
    let entered = state.lock.entered(speed, now);
    if entered < 1.0 || state.lock.entry.shake(now, speed).is_some() {
        state.animating_now = true;
    }
    lock_layers(state, renderer, output, glass, anim::settle(entered), 1.0)
}

/// Our lock screen, front to back: `ui` is how far the clock and field are
/// in, `whole` how opaque all of it is (less than 1 only as it leaves).
fn lock_layers(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>, ui: f64, whole: f32) -> Vec<ForgeElement> {
    use smithay::backend::renderer::element::solid::SolidColorRenderElement;
    let mut out = Vec::new();
    let Some(size) = output.current_mode().map(|m| m.size) else { return out };
    let scale = output.current_scale().fractional_scale();
    let theme = state.theme.theme.clone();
    let now = Instant::now();
    let (width, height) = (size.w as f64 / scale, size.h as f64 / scale);
    let alpha = ui as f32 * whole;
    let rise = (1.0 - ui) * 10.0;
    let shift = state.lock.entry.shake(now, theme.animations as f64).unwrap_or(0.0);

    let pill = Rectangle::<f64, Logical>::new(
        (((width - PILL_SIZE.0 as f64) / 2.0).round() + shift, (height * 0.64 - PILL_SIZE.1 as f64 / 2.0).round() + rise).into(),
        (PILL_SIZE.0 as f64, PILL_SIZE.1 as f64).into(),
    );
    let put = |state: &mut Forge, renderer: &mut GlesRenderer, out: &mut Vec<ForgeElement>, piece: Piece, at: (f64, f64), logical: (i32, i32)| {
        // What the words are over: the middle of the piece, where they are.
        let light = match piece {
            Piece::Field { .. } => None,
            _ => state.wallpaper.grid((size.w, size.h), now).and_then(|g| {
                let w = logical.0 as f64;
                g.wants_light_ink((at.0 + w * 0.2) / width, at.1 / height, w * 0.6 / width, logical.1 as f64 / height)
            }),
        };
        let Some(buf) = state.lock.piece(piece, scale, &theme, light) else { return };
        let at = Point::<f64, Logical>::from(at).to_physical(scale);
        if let Ok(e) = MemoryRenderBufferRenderElement::from_buffer(renderer, at.to_i32_round::<i32>().to_f64(), &buf, Some(alpha), None, Some(logical.into()), Kind::Unspecified) {
            out.push(ForgeElement::Bar(e));
        }
    };

    let caps = state.seat.get_keyboard().is_some_and(|k| k.modifier_state().caps_lock);
    if let Some(line) = state.lock.entry.line(caps, now) {
        let at = (((width - LINE_SIZE.0 as f64) / 2.0).round(), pill.loc.y + pill.size.h + 12.0);
        put(state, renderer, &mut out, Piece::Line(line), at, LINE_SIZE);
    }
    let shapes = state.lock.entry.shapes.clone();
    let field = Piece::Field { shapes, solid: glass.is_none(), dark: theme.dark };
    put(state, renderer, &mut out, field, (pill.loc.x, pill.loc.y), PILL_SIZE);
    if let Some(g) = glass {
        let radius = PILL_SIZE.1 as f32 / 2.0;
        let pane = Pane {
            rect: pill.to_physical(scale).to_i32_round(),
            radii: [radius * scale as f32; 4],
            thickness: Thickness::Thick,
            alpha,
            focused: true,
            rim: 1.0,
            part: Part::Whole,
            live: false,
            floor: 0.0,
        };
        out.extend(g.pane(renderer, &ObjectId::null(), 0, pane, &theme));
        if let Some(shader) = shadow_program(state, renderer) {
            let thickness = state.glass_look().shadow(Thickness::Thick);
            let e = crate::shadow::element(&mut state.lock.shadow, &shader, pill.to_i32_round(), radius, thickness, true, alpha);
            out.push(ForgeElement::Shadow(e));
        }
    }
    let top = (height * 0.14).min(149.0).round() + rise;
    let minute = chrono::Local::now().timestamp() / 60;
    put(state, renderer, &mut out, Piece::Clock { minute }, (((width - CLOCK_SIZE.0 as f64) / 2.0).round(), top), CLOCK_SIZE);

    out.extend(state.wallpaper_elements(renderer, size, scale, whole).into_iter().map(|e| ForgeElement::Inner(InnerElement::Snapshot(e))));
    // Under the wallpaper, so nothing else can show even before it is there.
    // Not while it leaves: it would darken the desktop as it comes back, and
    // fill the screen a second time each frame.
    if whole >= 1.0 {
        let dark = if theme.dark { [0.10, 0.11, 0.20] } else { [0.45, 0.55, 0.57] };
        let colour = [dark[0], dark[1], dark[2], 1.0];
        let id = state.lock_dim_id.clone();
        out.push(ForgeElement::Solid(SolidColorRenderElement::new(id, Rectangle::from_size(size), 0, colour, Kind::Unspecified)));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_card_beside_a_shorter_one_is_one_piece_again() {
        let r = |x, y, w, h| Rectangle::<i32, Logical>::new((x, y).into(), (w, h).into());
        // A 300 high card and a 240 high one, as the region arrives.
        let bands = [r(0, 0, 300, 240), r(400, 0, 200, 240), r(0, 240, 300, 60), r(0, 400, 300, 50)];
        assert_eq!(join_bands(bands), [r(0, 0, 300, 300), r(400, 0, 200, 240), r(0, 400, 300, 50)]);
    }
}
