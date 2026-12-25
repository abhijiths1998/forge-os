//! What one frame of an output is made of, front to back: the shell's top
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
            memory::MemoryRenderBufferRenderElement,
            render_elements,
            surface::{WaylandSurfaceRenderElement, render_elements_from_surface_tree},
            texture::TextureRenderElement,
            utils::{Relocate, RelocateRenderElement, RescaleRenderElement},
        },
        gles::{GlesPixelProgram, GlesRenderer, GlesTexture, element::TextureShaderElement},
    },
    desktop::{LayerSurface, PopupManager, Window, layer_map_for_output},
    output::Output,
    reexports::wayland_server::{Resource, protocol::wl_surface::WlSurface},
    utils::{Logical, Physical, Point, Rectangle, Scale, Size},
    wayland::shell::wlr_layer::Layer,
};

use crate::{
    anim::{self, Anim, Body, Ghost, Look, RectF},
    deco::{BAR_HEIGHT, BarLook},
    glass::{Glass, Pane, Part, Rounded},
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
    Glass=TextureShaderElement,
    Inner=InnerElement,
    Warped=RelocateRenderElement<RescaleRenderElement<InnerElement>>,
    Solid=smithay::backend::renderer::element::solid::SolidColorRenderElement,
    Shadow=smithay::backend::renderer::gles::element::PixelShaderElement,
}

/// The shell's surfaces that sit on glass: their corner radii (top-left,
/// top-right, bottom-right, bottom-left), as Forge Shell, Forge Control and
/// Forge Terminal's drop-down draw them, and how thick their glass is.
fn shell_glass(namespace: &str, theme_radius: f32) -> Option<([f32; 4], Thickness)> {
    match namespace {
        "forge-bar" => Some(([theme_radius.clamp(6.0, 17.0); 4], Thickness::Thin)),
        "forge-dock" => Some(([22.0; 4], Thickness::Thin)),
        // Quick settings.
        "forge-control" => Some(([20.0; 4], Thickness::Thick)),
        // A window in a layer's clothes: square where it meets the top.
        "forge-terminal" => Some(([0.0, 0.0, 14.0, 14.0], Thickness::Regular)),
        _ => None,
    }
}

/// Shell layers drawn as separate glass pieces, read from their input
/// region: forge-shell sets one rectangle per piece. "forge-bar": a pill
/// per module in the floating styles (none in classic: the whole bar takes
/// input). "forge-widgets": a card per desktop widget. A rectangle covering
/// the whole surface (the widget layer in edit mode) only takes input and
/// gets no glass. Surface-local, with each piece's corner radius.
fn glass_parts(layer: &LayerSurface, size: Size<i32, Logical>) -> Vec<(Rectangle<i32, Logical>, f32)> {
    use smithay::wayland::compositor::{RectangleKind, SurfaceAttributes, with_states};
    let (max, round): (usize, fn(Rectangle<i32, Logical>) -> f32) = match layer.namespace() {
        "forge-bar" => (16, |r| r.size.h as f32 / 2.0),
        "forge-widgets" => (64, |r| (r.size.w.min(r.size.h) as f32 / 2.0).min(WIDGET_RADIUS)),
        _ => return Vec::new(),
    };
    with_states(layer.wl_surface(), |s| {
        let mut attrs = s.cached_state.get::<SurfaceAttributes>();
        attrs.current().input_region.as_ref().map_or_else(Vec::new, |r| {
            r.rects
                .iter()
                .filter(|(k, r)| matches!(k, RectangleKind::Add) && r.size.w > 0 && r.size.h > 0 && !(r.size.w >= size.w && r.size.h >= size.h))
                .take(max)
                .map(|(_, r)| (*r, round(*r)))
                .collect()
        })
    })
}

/// The corner radius of forge-shell's widget cards (widgets/card.dart).
const WIDGET_RADIUS: f32 = 22.0;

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
        let (kx, ky) = self.k();
        let origin: Point<i32, Physical> = (self.from.loc - self.out_loc).to_physical(self.scale).to_i32_round();
        let target: Point<i32, Physical> = (self.to.loc - self.out_loc).to_physical(self.scale).to_i32_round();
        let rescaled = RescaleRenderElement::from_element(e, origin, Scale { x: kx, y: ky });
        ForgeElement::Warped(RelocateRenderElement::from_element(rescaled, target - origin, Relocate::Relative))
    }
}

/// The wallpaper layers drawn and blurred again if they changed. Called
/// before the output's own framebuffer is bound: drawing into the glass's
/// textures in the middle of a frame loses the window surface.
pub fn update_glass(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: &mut Glass) {
    glass.blur_on = state.blur_enabled();
    glass.retain_panes(|id| {
        state.space.elements().any(|w| crate::win::surface(w).is_some_and(|s| &s.id() == id))
            || state.ghosts.iter().any(|g| &g.key == id)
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
    for layer in map.layers().rev().filter(|l| matches!(l.layer(), Layer::Bottom | Layer::Background) && !matches!(l.namespace(), "forge-livewall" | "forge-widgets")) {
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
fn shadow_program(state: &mut Forge, renderer: &mut GlesRenderer) -> Option<GlesPixelProgram> {
    if !state.config.effects.shadows {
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
        _ if matches!(layer, Layer::Top | Layer::Overlay) => {
            Look { rect: anim::scale_about_centre(f, 0.94 + 0.06 * anim::ease_out_back(t)), alpha }
        }
        _ => Look { rect: f, alpha: 1.0 },
    }
}

/// `flip`: the framebuffer's rows run bottom-up relative to the output
/// (the nested window); the rounding shader needs to know.
pub fn elements(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output, glass: Option<&Glass>, flip: bool) -> Vec<ForgeElement> {
    if state.lock.is_locked() {
        return lock_elements(state, renderer, output);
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
    let layer_elements = |renderer: &mut GlesRenderer, which: &[Layer], glass: Option<&Glass>| -> Vec<ForgeElement> {
        let mut v = Vec::new();
        let map = layer_map_for_output(output);
        for layer in map.layers().rev().filter(|l| which.contains(&l.layer())) {
            let geo = map.layer_geometry(layer).unwrap_or_default();
            let animates = !matches!(layer.layer(), Layer::Background | Layer::Bottom);
            layer.user_data().insert_if_missing(|| RefCell::new(LayerAnim::default()));
            let data = layer.user_data().get::<RefCell<LayerAnim>>().unwrap();
            let draw = |renderer: &mut GlesRenderer, alpha: f32| {
                layer.render_elements::<InnerElement>(renderer, geo.loc.to_physical_precise_round(scale), scale.into(), alpha)
            };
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
            if animates && !data.borrow().shown {
                layer_anim.set(true);
                let a = Anim::new(anim::Kind::Pop, anim::LAYER_MS, speed);
                *data.borrow_mut() = LayerAnim { shown: true, anim: a };
                look = layer_look(layer.namespace(), layer.layer(), geo, a.as_ref(), now);
                elems = draw(renderer, look.alpha);
            }
            data.borrow_mut().shown = true;
            let global = Rectangle::new(geo.loc + out_loc, geo.size);
            let rect_global = Rectangle::new(look.rect.loc + out_loc.to_f64(), look.rect.size);
            let warp = Warp::new(global, rect_global, scale, out_loc);
            v.extend(elems.into_iter().map(|e| warp.wrap(e)));
            let Some(glass) = glass else { continue };
            // A floating panel's pills, the desktop widgets: a piece of
            // glass behind each, nothing in the gaps. Else one pane behind
            // the whole surface.
            let parts = glass_parts(layer, geo.size);
            let panes: Vec<(Rectangle<i32, Physical>, [f32; 4], Thickness)> = if parts.is_empty() {
                shell_glass(layer.namespace(), radius).map(|(r, t)| (warp.rect_px(global), r, t)).into_iter().collect()
            } else {
                parts.iter().map(|(r, round)| (warp.rect_px(Rectangle::new(r.loc + global.loc, r.size)), [*round; 4], Thickness::Thin)).collect()
            };
            let key = layer.wl_surface().id();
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
                };
                v.extend(glass.pane(renderer, &key, i, pane, &theme));
                if let Some(shader) = &shadow {
                    let mut slots = glass.shadows.borrow_mut();
                    let mut slot = slots.remove(&(key.clone(), i));
                    let e = crate::shadow::element(&mut slot, shader, logical(rect, scale), warp.radius(radii[2]), thickness, true, look.alpha);
                    slots.extend(slot.map(|s| ((key.clone(), i), s)));
                    shadows.push(ForgeElement::Shadow(e));
                }
            }
            v.extend(shadows);
        }
        v
    };

    // Glass only for the layers that ask (the widget cards).
    let wallpaper = layer_elements(renderer, &[Layer::Bottom, Layer::Background], glass);
    let overlays = overlay_elements(state, renderer, output);
    out.extend(overlays);

    let fullscreen_top = state.space.elements().last().is_some_and(|w| win_data(w, |d| d.fullscreen));
    if fullscreen_top {
        out.extend(layer_elements(renderer, &[Layer::Overlay], glass));
    } else {
        out.extend(layer_elements(renderer, &[Layer::Overlay, Layer::Top], glass));
    }

    // Windows on their way out, over the rest.
    state.ghosts.retain(|g| !g.anim.done(now));
    if !state.ghosts.is_empty() {
        state.animating_now = true;
    }
    let ghosts = std::mem::take(&mut state.ghosts);
    for ghost in ghosts.iter().rev() {
        out.extend(ghost_elements(renderer, ghost, glass, &theme, scale, out_loc, fb_h, flip, now));
    }
    state.ghosts = ghosts;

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
        let r = if fullscreen || maximized { 0.0 } else { radius };
        let frame = state.frame(&window).unwrap_or_default();

        // This frame's look: its animation (dropped once done) and lift.
        let (anim, lift) = win_data(&window, |d| {
            if d.anim.is_some_and(|a| a.done(now)) {
                d.anim = None;
            }
            d.lift = anim::step_lift(d.lift, if moving { 1.0 } else { 0.0 }, dt, speed);
            (d.anim, d.lift)
        });
        let look = anim::window_look(frame, anim.as_ref(), lift, now);
        if anim.is_some() || (lift - if moving { 1.0 } else { 0.0 }).abs() > 0.002 {
            state.animating_now = true;
        }
        let morph = matches!(anim.map(|a| a.kind), Some(anim::Kind::Morph { .. }));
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
            };
            (g, pane)
        });
        if let Some((g, pane)) = pane.filter(|(_, p)| p.part == Part::Body) {
            out.extend(g.pane(renderer, &surface.id(), 0, Pane { part: Part::Rim, ..pane }, &theme));
        }
        out.extend(content(renderer, &surface, origin, content_rect, glass, round, own, r, &content_warp, scale, out_loc, fb_h, flip, look.alpha));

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
                let e = win_data(&window, |d| crate::shadow::element(&mut d.shadow, shader, r_local, r, Thickness::Regular, is_focused, look.alpha));
                out.push(ForgeElement::Shadow(e));
            }
        }
    }

    if fullscreen_top {
        out.extend(layer_elements(renderer, &[Layer::Top], glass));
    }
    out.extend(wallpaper);
    if layer_anim.get() {
        state.animating_now = true;
    }
    out.extend(wallpaper_elements(state, renderer, output));
    out
}

/// Forge's own apps: they draw no frame, so Forge rounds them.
fn is_forge_app(window: &Window) -> bool {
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
    flip: bool,
    alpha: f32,
) -> Vec<ForgeElement> {
    let elems: Vec<WaylandSurfaceRenderElement<GlesRenderer>> =
        render_elements_from_surface_tree(renderer, surface, (origin - out_loc).to_physical_precise_round(scale), scale, alpha, Kind::Unspecified);
    match glass {
        Some(g) if round => {
            let rect = warp.rect_px(content_rect);
            let rs = warp.radius(r) * scale as f32;
            elems.into_iter().map(|e| match g.clip(e, rect, rs, top, fb_h, flip) {
                Ok(e) => warp.wrap(e),
                Err(e) => warp.wrap(e),
            }).collect()
        }
        _ => elems.into_iter().map(|e| warp.wrap(e)).collect(),
    }
}

/// A closing or minimising window, where its animation has got to.
#[allow(clippy::too_many_arguments)]
fn ghost_elements(
    renderer: &mut GlesRenderer,
    ghost: &Ghost,
    glass: Option<&Glass>,
    theme: &crate::theme::Theme,
    scale: f64,
    out_loc: Point<i32, Logical>,
    fb_h: i32,
    flip: bool,
    now: Instant,
) -> Vec<ForgeElement> {
    let look = ghost.look(now);
    let warp = Warp::new(ghost.frame, look.rect, scale, out_loc);
    let own = ghost.own;
    let round = (ghost.bar.is_some() || own) && ghost.radius > 0.0;
    let mut v = Vec::new();
    let pane = glass.zip(ghost.glass).map(|(g, thickness)| {
        let pane = Pane {
            rect: warp.rect_px(ghost.frame),
            radii: [warp.radius(ghost.radius) * scale as f32; 4],
            thickness,
            alpha: look.alpha,
            focused: true,
            rim: if ghost.radius > 0.0 { 1.0 } else { 0.0 },
            part: if round && g.can_clip() && thickness == Thickness::Regular { Part::Body } else { Part::Whole },
        };
        (g, pane)
    });
    if let Some((g, pane)) = pane.filter(|(_, p)| p.part == Part::Body) {
        v.extend(g.pane(renderer, &ghost.key, 0, Pane { part: Part::Rim, ..pane }, theme));
    }
    match &ghost.body {
        Body::Live(window) => {
            if let Some(surface) = crate::win::surface(window) {
                if surface.is_alive() {
                    v.extend(content(renderer, &surface, ghost.origin, ghost.content, glass, round, own, ghost.radius, &warp, scale, out_loc, fb_h, flip, look.alpha));
                }
            }
        }
        Body::Snapshot(snaps) => {
            let content_px = warp.rect_px(ghost.content);
            let rs = warp.radius(ghost.radius) * scale as f32;
            for s in snaps {
                let at = (ghost.origin + s.offset - out_loc).to_f64().to_physical(scale);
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
                    Some(g) if round => v.push(match g.clip(e, content_px, rs, own, fb_h, flip) {
                        Ok(e) => warp.wrap(e),
                        Err(e) => warp.wrap(e),
                    }),
                    _ => v.push(warp.wrap(e)),
                }
            }
        }
    }
    if let Some(bar) = &ghost.bar {
        let at = (ghost.frame.loc - out_loc).to_f64().to_physical(scale);
        if let Ok(e) = MemoryRenderBufferRenderElement::from_buffer(renderer, at, bar, Some(look.alpha), None, None, Kind::Unspecified) {
            v.push(warp.wrap(e));
        }
    }
    if let Some((g, pane)) = pane {
        v.extend(g.pane(renderer, &ghost.key, 0, pane, theme));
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
    let buffer = win_data(window, |d| {
        d.bar.update(look);
        d.bar.buffer.clone()
    })?;
    MemoryRenderBufferRenderElement::from_buffer(renderer, at.to_physical(scale), &buffer, Some(alpha), None, None, Kind::Unspecified).ok()
}

/// The layer surfaces of `output` whose namespace is `ns`.
pub fn find_layer(output: &Output, ns: &str) -> Option<(LayerSurface, Rectangle<i32, Logical>)> {
    let map = layer_map_for_output(output);
    let layer = map.layers().find(|l| l.namespace() == ns)?.clone();
    let geo = map.layer_geometry(&layer)?;
    Some((layer, geo))
}

/// Starts a window's ghost: what it last showed shrinking away (closing),
/// or the live window heading for the dock (minimising).
pub fn start_ghost(state: &mut Forge, window: &Window, minimizing: bool) {
    let speed = state.theme.theme.animations as f64;
    let Some(frame) = state.frame(window) else { return };
    let Some(loc) = state.space.element_location(window) else { return };
    let Some(surface) = crate::win::surface(window) else { return };
    let geo = window.geometry();
    let (fullscreen, maximized) = win_data(window, |d| (d.fullscreen, d.restore.is_some() && d.snapped.is_none()));
    let to = if minimizing {
        let target = state
            .output
            .as_ref()
            .and_then(|o| {
                let out_loc = state.space.output_geometry(o)?.loc;
                match find_layer(o, "forge-dock") {
                    Some((_, g)) => Some(Point::from((g.loc.x as f64 + g.size.w as f64 / 2.0, g.loc.y as f64 + g.size.h as f64 / 2.0)) + out_loc.to_f64()),
                    None => {
                        let g = state.space.output_geometry(o)?;
                        Some(Point::from((g.loc.x as f64 + g.size.w as f64 / 2.0, (g.loc.y + g.size.h) as f64)))
                    }
                }
            })
            .unwrap_or_else(|| Point::from((frame.loc.x as f64, frame.loc.y as f64)));
        anim::shrunk_at(frame.to_f64(), target)
    } else {
        anim::scale_about_centre(frame.to_f64(), 0.9)
    };
    let (body, ms) = if minimizing {
        (Body::Live(window.clone()), anim::MINIMIZE_MS)
    } else {
        let Some(ctx) = state.render_ctx.clone() else { return };
        let snaps = anim::snapshot(&surface, &ctx);
        if snaps.is_empty() {
            return;
        }
        (Body::Snapshot(snaps), anim::CLOSE_MS)
    };
    let Some(anim) = Anim::new(anim::Kind::Open, ms, speed) else { return };
    let bar = if state.has_bar(window) { win_data(window, |d| d.bar.buffer.clone()) } else { None };
    state.ghosts.retain(|g| g.window() != Some(window));
    state.ghosts.push(Ghost {
        body,
        frame,
        content: Rectangle::new(loc, geo.size),
        origin: loc - geo.loc,
        bar,
        key: surface.id(),
        radius: if fullscreen || maximized { 0.0 } else { state.theme.theme.corner_radius },
        glass: (!fullscreen).then_some(Thickness::Regular),
        own: !win_data(window, |d| d.ssd) && is_forge_app(window),
        to,
        anim,
        minimizing,
    });
}

/// A shell layer (a menu, the launcher) as it goes: what it last showed
/// fades away. Called while its textures are still there.
pub fn start_layer_ghost(state: &mut Forge, layer: &LayerSurface, geo: Rectangle<i32, Logical>) {
    let speed = state.theme.theme.animations as f64;
    if matches!(layer.layer(), Layer::Background | Layer::Bottom) {
        return;
    }
    let Some(ctx) = state.render_ctx.clone() else { return };
    let snaps = anim::snapshot(layer.wl_surface(), &ctx);
    if snaps.is_empty() {
        return;
    }
    let Some(anim) = Anim::new(anim::Kind::Open, anim::CLOSE_MS, speed) else { return };
    let out_loc = state.output.as_ref().and_then(|o| state.space.output_geometry(o)).map(|g| g.loc).unwrap_or_default();
    let global = Rectangle::new(geo.loc + out_loc, geo.size);
    let f = global.to_f64();
    let to = match layer.namespace() {
        "forge-popups" => Rectangle::new((f.loc.x, f.loc.y + 8.0).into(), f.size),
        _ => anim::scale_about_centre(f, 0.95),
    };
    let glass = shell_glass(layer.namespace(), state.theme.theme.corner_radius);
    state.ghosts.push(Ghost {
        body: Body::Snapshot(snaps),
        frame: global,
        content: global,
        origin: global.loc,
        bar: None,
        key: layer.wl_surface().id(),
        radius: glass.map(|(r, _)| r[2]).unwrap_or(0.0),
        glass: glass.map(|(_, t)| t),
        own: false,
        to,
        anim,
        minimizing: false,
    });
}

/// The wallpaper picture (two while fading), at the very back.
fn wallpaper_elements(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output) -> Vec<ForgeElement> {
    let Some(size) = output.current_mode().map(|m| m.size) else { return Vec::new() };
    let scale = output.current_scale().fractional_scale();
    state.wallpaper_elements(renderer, size, scale).into_iter().map(|e| ForgeElement::Inner(InnerElement::Snapshot(e))).collect()
}

/// What the compositor draws over everything: the alt-tab switcher and,
/// while a window is dragged to an edge, where it will snap.
fn overlay_elements(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output) -> Vec<ForgeElement> {
    use smithay::backend::renderer::element::solid::SolidColorRenderElement;
    let mut out = Vec::new();
    let scale = output.current_scale().fractional_scale();
    let Some(out_geo) = state.space.output_geometry(output) else { return out };
    if let Some(buf) = state.switcher_view(output.current_scale().integer_scale()) {
        let (w, h) = crate::switcher::size(state.switcher.list.len());
        let loc = Point::<f64, Logical>::from(((out_geo.size.w - w) as f64 / 2.0, (out_geo.size.h - h) as f64 / 2.0));
        if let Ok(e) = MemoryRenderBufferRenderElement::from_buffer(renderer, loc.to_physical(scale), &buf, None, None, None, Kind::Unspecified) {
            out.push(ForgeElement::Bar(e));
        }
    }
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

/// Locked: only the lock screen (an external locker's surface, or ours
/// over the dimmed wallpaper). Nothing of the session shows.
fn lock_elements(state: &mut Forge, renderer: &mut GlesRenderer, output: &Output) -> Vec<ForgeElement> {
    use smithay::backend::renderer::element::solid::SolidColorRenderElement;
    let mut out = Vec::new();
    let scale = output.current_scale().fractional_scale();
    if state.lock.external {
        if let Some((_, surface)) = state.lock.surfaces.iter().find(|(o, _)| o == output) {
            out.extend(
                render_elements_from_surface_tree(renderer, surface.wl_surface(), (0, 0), scale, 1.0, Kind::Unspecified)
                    .into_iter()
                    .map(ForgeElement::Surface),
            );
            return out;
        }
    }
    let Some(size) = output.current_mode().map(|m| m.size) else { return out };
    if let Some(buf) = state.lock_view(output) {
        if let Ok(e) = MemoryRenderBufferRenderElement::from_buffer(renderer, (0.0, 0.0), &buf, None, None, None, Kind::Unspecified) {
            out.push(ForgeElement::Bar(e));
        }
    }
    let id = state.lock_dim_id.clone();
    out.push(ForgeElement::Solid(SolidColorRenderElement::new(id, Rectangle::from_size(size), 0usize, [0.0, 0.0, 0.0, 0.5], Kind::Unspecified)));
    out.extend(wallpaper_elements(state, renderer, output));
    out
}
