#include "blur.h"

#include <gdk/gdkwayland.h>

#include <algorithm>
#include <cmath>
#include <cstring>

#include "ext-background-effect-v1-client-protocol.h"

namespace {

wl_compositor* compositor = nullptr;
ext_background_effect_manager_v1* manager = nullptr;

void global(void*, wl_registry* registry, uint32_t name, const char* interface, uint32_t version) {
  if (strcmp(interface, wl_compositor_interface.name) == 0) {
    compositor = static_cast<wl_compositor*>(
        wl_registry_bind(registry, name, &wl_compositor_interface, std::min(version, 4u)));
  } else if (strcmp(interface, ext_background_effect_manager_v1_interface.name) == 0) {
    manager = static_cast<ext_background_effect_manager_v1*>(
        wl_registry_bind(registry, name, &ext_background_effect_manager_v1_interface, 1));
  }
}

void global_remove(void*, wl_registry*, uint32_t) {}

const wl_registry_listener registry_listener = {global, global_remove};

gboolean supported() {
  static gboolean looked = FALSE;
  GdkDisplay* display = gdk_display_get_default();
  if (!looked && GDK_IS_WAYLAND_DISPLAY(display)) {
    looked = TRUE;
    wl_display* wl = gdk_wayland_display_get_wl_display(display);
    // On a queue of our own, so the round trip dispatches nothing of GTK's.
    wl_event_queue* queue = wl_display_create_queue(wl);
    wl_display* wrapper = static_cast<wl_display*>(wl_proxy_create_wrapper(wl));
    wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(wrapper), queue);
    wl_registry* registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    wl_registry_add_listener(registry, &registry_listener, nullptr);
    wl_display_roundtrip_queue(wl, queue);
    wl_registry_destroy(registry);
    if (compositor != nullptr) wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(compositor), nullptr);
    if (manager != nullptr) wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(manager), nullptr);
    wl_event_queue_destroy(queue);
  }
  return manager != nullptr && compositor != nullptr;
}

struct Effect {
  wl_surface* surface;
  ext_background_effect_surface_v1* effect;
};

// A rounded rectangle as rows, so the blur doesn't show past the corners.
void add_rounded(wl_region* region, const BlurRect& r) {
  const int radius = std::max(0, std::min({r.radius, r.width / 2, r.height / 2}));
  wl_region_add(region, r.x, r.y + radius, r.width, r.height - 2 * radius);
  for (int row = 0; row < radius; row++) {
    const double dy = radius - row - 0.5;
    const int inset = static_cast<int>(std::ceil(radius - std::sqrt(radius * radius - dy * dy)));
    wl_region_add(region, r.x + inset, r.y + row, r.width - 2 * inset, 1);
    wl_region_add(region, r.x + inset, r.y + r.height - 1 - row, r.width - 2 * inset, 1);
  }
}

}  // namespace

void forge_blur_set(GtkWindow* window, const std::vector<BlurRect>& rects) {
  GdkWindow* gdk = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk == nullptr || !supported() || !GDK_IS_WAYLAND_WINDOW(gdk)) return;
  wl_surface* surface = gdk_wayland_window_get_wl_surface(gdk);
  if (surface == nullptr) return;
  auto* have = static_cast<Effect*>(g_object_get_data(G_OBJECT(window), "forge-blur"));
  if (have == nullptr) {
    have = g_new0(Effect, 1);
    g_object_set_data_full(G_OBJECT(window), "forge-blur", have, g_free);
  }
  if (have->surface != surface) {
    if (have->effect != nullptr) ext_background_effect_surface_v1_destroy(have->effect);
    have->surface = surface;
    have->effect = ext_background_effect_manager_v1_get_background_effect(manager, surface);
  }
  wl_region* region = nullptr;
  if (!rects.empty()) {
    region = wl_compositor_create_region(compositor);
    for (const BlurRect& r : rects) add_rounded(region, r);
  }
  ext_background_effect_surface_v1_set_blur_region(have->effect, region);
  if (region != nullptr) wl_region_destroy(region);
  // It takes effect with the surface's next commit.
  gtk_widget_queue_draw(GTK_WIDGET(window));
}
