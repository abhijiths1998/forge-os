// hearth-shell's GTK side: ONE Flutter engine driving five layer-shell
// surfaces (multi-view), so the whole shell costs one engine's memory:
//
//   panel    Top layer, along the top edge, reserves its height. Always shown.
//   overlay  Overlay layer, the whole screen, transparent. Off the screen until
//            something opens (launcher, shortcut panel, quick settings,
//            notifications, OSD, toasts); while shown, only the rectangles
//            Dart reports take clicks, the rest goes to the windows below.
//   widgets  Bottom layer (over the wallpaper, under windows), the usable
//            area. The desktop widgets: only their cards take clicks (and
//            hearth-comp draws glass behind each), the whole of it in edit
//            mode. A 1x1 corner while there are no widgets.
//   dock     Top layer, along the bottom edge: the dock, centred by Dart. Only
//            its pill (or, autohidden, a strip on the edge) takes clicks.
//   playing  Bottom layer, a card-sized surface above the dock: what's
//            playing. A 1x1 corner when nothing is.
//
// and a sixth, for Touchstone's questions:
//
//   ask      Overlay layer. While there is a question: the whole screen, with
//            the keyboard; hearth-comp draws "touchstone-ask" above everything
//            and holds back synthetic input. Otherwise a 1x1 corner. Never
//            unmapped or destroyed (see create_ask).
//
// Dart steers it over the "forge/surfaces" method channel:
//   roles                       -> {viewId: "panel" | "overlay" | "widgets" | "dock" | "playing"}
//   overlay {visible, keyboard: "none"|"on_demand"|"exclusive", regions: [[x,y,w,h],…]}
//   panel   {height?, regions?: [[x,y,w,h],…] or [] for the whole bar}
//   widgets {visible, front, regions: [[x,y,w,h],…]}   front: over the windows (edit mode)
//   dock    {visible, height, exclusive, regions: [[x,y,w,h],…]}
//   playing {visible, width, height, bottom}
//   ask     {visible, x?, y?} -> its view's id        x,y: a point of the screen

#include "my_application.h"

#include <epoxy/egl.h>
#include <epoxy/gl.h>
#include <flutter_linux/flutter_linux.h>
#include <gdk/gdkwayland.h>
#include <gtk-layer-shell.h>
#include <wayland-client.h>

#include <linux/close_range.h>
#include <unistd.h>

#include <cstring>
#include <initializer_list>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* panel;
  GtkWindow* overlay;
  FlView* panel_view;
  FlView* overlay_view;
  GtkWindow* widgets;
  FlView* widgets_view;
  gboolean widgets_visible;
  GtkWindow* dock;
  FlView* dock_view;
  int dock_height;
  GtkWindow* playing;
  FlView* playing_view;
  int playing_width, playing_height;
  FlMethodChannel* channel;
  FlEngine* engine;
  GtkWindow* ask;
  FlView* ask_view;
  int panel_height;
  gboolean overlay_visible;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static const char* kTransparent = "#00000000";

// Flutter draws each view into a subsurface of its own. It gives it the buffer
// scale once, when the view is made, and resizing all the views at once while
// frames are in flight can deadlock the embedder (the GTK thread waits for the
// raster thread's mutex while eglSwapBuffers waits for the GTK thread to commit
// the parent; seen on NVIDIA going from scale 1.5 to 2). So when a screen
// changes size or scale the shell starts over in place (all its state is the
// daemon's and the compositor's). It must happen right inside the signal:
// the compositor announces the new output before it sends the layer surfaces
// their new size, so restarting at once means no view is ever resized.
static int views_scale = 0;  // 0 until the views exist
static char** restart_args = nullptr;

static void restart(const char* why) {
  if (restart_args == nullptr) return;
  g_message("hearth-shell starts over: %s", why);
  // The engine and the GPU driver open descriptors that would otherwise live
  // through the exec, four more with every change of screen.
  close_range(3, ~0U, CLOSE_RANGE_CLOEXEC);
  execv("/proc/self/exe", restart_args);
  g_warning("hearth-shell could not restart");
}

static void scale_changed_cb(GtkWidget* window, GParamSpec*, gpointer) {
  if (views_scale == 0 || gtk_widget_get_scale_factor(window) == views_scale) return;
  restart("the scale changed");
}

// A screen's size and scale as the views were made for it.
static guint monitor_shape(GdkMonitor* monitor) {
  GdkRectangle g;
  gdk_monitor_get_geometry(monitor, &g);
  return (static_cast<guint>(g.width) << 16 | static_cast<guint>(g.height)) ^
         (static_cast<guint>(gdk_monitor_get_scale_factor(monitor)) << 28);
}

static void monitor_changed_cb(GdkMonitor* monitor, GParamSpec*, gpointer) {
  guint was = GPOINTER_TO_UINT(g_object_get_data(G_OBJECT(monitor), "forge-shape"));
  if (was != monitor_shape(monitor)) restart("a screen changed");
}

static void watch_monitor(GdkDisplay*, GdkMonitor* monitor, gpointer) {
  g_object_set_data(G_OBJECT(monitor), "forge-shape", GUINT_TO_POINTER(monitor_shape(monitor)));
  g_signal_connect(monitor, "notify::geometry", G_CALLBACK(monitor_changed_cb), nullptr);
  g_signal_connect(monitor, "notify::scale-factor", G_CALLBACK(monitor_changed_cb), nullptr);
}

// With a screen gone GTK makes the surfaces anew, and Flutter's pictures stay
// behind on the old ones: an empty bar and no dock. Without any screen there is
// nothing to start on; then it waits for the next one.
static void monitor_removed_cb(GdkDisplay* display, GdkMonitor*, gpointer) {
  if (gdk_display_get_n_monitors(display) > 0) restart("a screen is gone");
}

static void monitor_added_cb(GdkDisplay* display, GdkMonitor* monitor, gpointer) {
  if (gdk_display_get_n_monitors(display) == 1) restart("there is a screen again");
  watch_monitor(display, monitor, nullptr);
}

static void watch_monitors() {
  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr) return;
  for (int i = 0; i < gdk_display_get_n_monitors(display); i++) {
    watch_monitor(display, gdk_display_get_monitor(display, i), nullptr);
  }
  g_signal_connect(display, "monitor-added", G_CALLBACK(monitor_added_cb), nullptr);
  g_signal_connect(display, "monitor-removed", G_CALLBACK(monitor_removed_cb), nullptr);
}

// The last line of defence: a GTK thread that stops turning (the embedder has
// more than one way to deadlock) leaves a frozen shell that nothing else
// notices. Five checks in a row, two seconds apart, start it over. Counting
// checks, not time, so a suspend doesn't look like a hang.
static gint main_loop_alive = 1;

static gboolean alive_cb(gpointer) {
  g_atomic_int_set(&main_loop_alive, 1);
  return G_SOURCE_REMOVE;
}

static gpointer watchdog_thread(gpointer) {
  for (int stuck = 0;;) {
    g_usleep(2 * G_USEC_PER_SEC);
    stuck = g_atomic_int_compare_and_exchange(&main_loop_alive, 1, 0) ? 0 : stuck + 1;
    if (stuck >= 5) restart("its main loop is stuck");
    g_idle_add_full(G_PRIORITY_HIGH, alive_cb, nullptr, nullptr);
  }
  return nullptr;
}

// Flutter's GTK embedder draws its (premultiplied) frame onto the window with
// GL_SRC_ALPHA, which multiplies by alpha a second time: on our transparent
// surfaces every translucent fill comes out at alpha squared (the design's
// 18 % white at 3 %). It reaches GL through libepoxy's pointers, so those two
// are swapped for ones that take the layer as it is. Skia resolves GL itself
// and is left alone.
static PFNGLBLENDFUNCPROC real_blend;
static PFNGLBLENDFUNCSEPARATEPROC real_blend_separate;

static GLenum premultiplied(GLenum source) { return source == GL_SRC_ALPHA ? GL_ONE : source; }

static void blend(GLenum source, GLenum destination) { real_blend(premultiplied(source), destination); }

static void blend_separate(GLenum source, GLenum destination, GLenum source_alpha, GLenum destination_alpha) {
  real_blend_separate(premultiplied(source), destination, premultiplied(source_alpha), destination_alpha);
}

static void fix_embedder_blending() {
  real_blend = (PFNGLBLENDFUNCPROC)eglGetProcAddress("glBlendFunc");
  real_blend_separate = (PFNGLBLENDFUNCSEPARATEPROC)eglGetProcAddress("glBlendFuncSeparate");
  if (real_blend == nullptr || real_blend_separate == nullptr) return;
  epoxy_glBlendFunc = blend;
  epoxy_glBlendFuncSeparate = blend_separate;
}

static GtkWindow* make_window(MyApplication* self, const char* title) {
  GtkWindow* w = GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  gtk_window_set_title(w, title);
  gtk_window_set_decorated(w, FALSE);
  gtk_widget_set_app_paintable(GTK_WIDGET(w), TRUE);
  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(w));
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(w), visual);
  g_signal_connect(w, "notify::scale-factor", G_CALLBACK(scale_changed_cb), nullptr);
  return w;
}

static FlView* add_view(GtkWindow* window, FlView* view);

static void set_input(GtkWindow* window, cairo_region_t* region);
static void set_input_regions(GtkWindow* window, FlValue* regions);

// The question's surface. Like the overlay it is made once, stays mapped for
// the life of the shell, and at rest is a 1x1 click-through corner without the
// keyboard (hearth-comp counts it as a question only when wider than that).
// Never destroyed: Flutter's embedder uses freed memory when a view goes while
// the engine runs. Kept mapped rather than hidden, so that no EGL surface is
// made or torn down per question. No scale watch: it comes and goes, and on a
// screen of another scale that would start the shell over.
static void set_ask_full(MyApplication* self, gboolean full) {
  GtkWindow* w = self->ask;
  if (!gtk_layer_is_supported()) {
    // Only when run outside a session, for work on the card itself.
    gtk_widget_set_visible(GTK_WIDGET(w), full);
    return;
  }
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_BOTTOM, full);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_RIGHT, full);
  gtk_layer_set_keyboard_mode(w, full ? GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE : GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
  gtk_widget_set_size_request(GTK_WIDGET(w), full ? -1 : 1, full ? -1 : 1);
  if (!full) gtk_window_resize(w, 1, 1);
  if (full) {
    set_input(w, nullptr);
  } else {
    set_input_regions(w, nullptr);
  }
}

static void create_ask(MyApplication* self) {
  GtkWindow* w = GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  gtk_window_set_title(w, "forge-ask");
  gtk_window_set_decorated(w, FALSE);
  gtk_widget_set_app_paintable(GTK_WIDGET(w), TRUE);
  GdkVisual* visual = gdk_screen_get_rgba_visual(gtk_widget_get_screen(GTK_WIDGET(w)));
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(w), visual);
  if (gtk_layer_is_supported()) {
    gtk_layer_init_for_window(w);
    gtk_layer_set_namespace(w, "touchstone-ask");
    gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_OVERLAY);
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_TOP, TRUE);
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
    gtk_layer_set_exclusive_zone(w, -1);
    gtk_widget_set_size_request(GTK_WIDGET(w), 1, 1);
  } else {
    gtk_window_set_default_size(w, 1280, 800);
  }
  self->ask = w;
  self->ask_view = add_view(w, fl_view_new_for_engine(self->engine));
  if (gtk_layer_is_supported()) {
    gtk_widget_show(GTK_WIDGET(w));
    set_input_regions(w, nullptr);
  }
}

// Puts it up on the screen at x,y (-1: leave it where it is) and returns its
// view. Moving it to another screen is the one thing that still gives it a new
// surface: only done when there is another screen to go to.
static int64_t show_ask(MyApplication* self, int x, int y) {
  if (gtk_layer_is_supported() && x >= 0 && y >= 0 && gdk_display_get_n_monitors(gdk_display_get_default()) > 1) {
    GdkMonitor* monitor = gdk_display_get_monitor_at_point(gdk_display_get_default(), x + 1, y + 1);
    if (monitor != nullptr && monitor != gtk_layer_get_monitor(self->ask)) gtk_layer_set_monitor(self->ask, monitor);
  }
  set_ask_full(self, TRUE);
  gtk_widget_grab_focus(GTK_WIDGET(self->ask_view));
  return fl_view_get_id(self->ask_view);
}

static void hide_ask(MyApplication* self) { set_ask_full(self, FALSE); }

static void place_panel(MyApplication* self) {
  GtkWindow* w = self->panel;
  if (!gtk_layer_is_supported()) {
    gtk_window_set_default_size(w, 1280, self->panel_height);
    return;
  }
  gtk_layer_init_for_window(w);
  // "forge-bar": the compositor draws its glass pane behind it.
  gtk_layer_set_namespace(w, "forge-bar");
  gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_TOP);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_TOP, TRUE);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_RIGHT, TRUE);
  gtk_layer_set_exclusive_zone(w, self->panel_height);
  gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
  gtk_window_set_default_size(w, -1, self->panel_height);
  gtk_widget_set_size_request(GTK_WIDGET(w), -1, self->panel_height);
}

static void place_overlay(MyApplication* self) {
  GtkWindow* w = self->overlay;
  if (!gtk_layer_is_supported()) {
    gtk_window_set_default_size(w, 1280, 800);
    return;
  }
  gtk_layer_init_for_window(w);
  gtk_layer_set_namespace(w, "forge-overlay");
  gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_OVERLAY);
  for (auto edge : {GTK_LAYER_SHELL_EDGE_TOP, GTK_LAYER_SHELL_EDGE_BOTTOM,
                    GTK_LAYER_SHELL_EDGE_LEFT, GTK_LAYER_SHELL_EDGE_RIGHT}) {
    gtk_layer_set_anchor(w, edge, TRUE);
  }
  gtk_layer_set_exclusive_zone(w, -1);
  gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_ON_DEMAND);
}

static void place_widgets(MyApplication* self) {
  GtkWindow* w = self->widgets;
  if (!gtk_layer_is_supported()) {
    gtk_window_set_default_size(w, 1280, 760);
    return;
  }
  gtk_layer_init_for_window(w);
  // "forge-widgets": hearth-comp draws a glass card behind each input rect,
  // and leaves this layer out of the wallpaper it blurs.
  gtk_layer_set_namespace(w, "forge-widgets");
  gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_BOTTOM);
  // Exclusive zone 0: the area the panel leaves free.
  gtk_layer_set_exclusive_zone(w, 0);
  // No keyboard until a text field is pointed at (or edit mode): a click on
  // a widget leaves it with the window.
  gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
}

// The keyboard went elsewhere (a click on a window): a text field on a
// widget drops its focus.
static gboolean widgets_focus_out(GtkWidget*, GdkEventFocus*, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->channel != nullptr)
    fl_method_channel_invoke_method(self->channel, "widgetsBlur", nullptr, nullptr, nullptr, nullptr);
  return FALSE;
}

// The widget layer too is never unmapped (a hidden view would
// stall the shared engine): without widgets it's a 1x1 corner.
static void set_widgets_full(MyApplication* self, gboolean full) {
  GtkWindow* w = self->widgets;
  if (gtk_layer_is_supported()) {
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_TOP, TRUE);
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_BOTTOM, full);
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_RIGHT, full);
  }
  gtk_widget_set_size_request(GTK_WIDGET(w), full ? -1 : 1, full ? -1 : 1);
  if (!full) gtk_window_resize(w, 1, 1);
}

static void place_dock(MyApplication* self) {
  GtkWindow* w = self->dock;
  if (!gtk_layer_is_supported()) {
    gtk_window_set_default_size(w, 1280, self->dock_height);
    return;
  }
  gtk_layer_init_for_window(w);
  // "forge-dock": glass behind its input rects; minimised windows go to it.
  gtk_layer_set_namespace(w, "forge-dock");
  gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_TOP);
  gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
}

static void set_dock(MyApplication* self, gboolean visible, int height, int exclusive) {
  GtkWindow* w = self->dock;
  if (gtk_layer_is_supported()) {
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_BOTTOM, TRUE);
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_RIGHT, visible);
    gtk_layer_set_exclusive_zone(w, visible ? exclusive : 0);
  }
  self->dock_height = height;
  gtk_widget_set_size_request(GTK_WIDGET(w), visible ? -1 : 1, visible ? height : 1);
  gtk_window_resize(w, 1, visible ? height : 1);
}

static void place_playing(MyApplication* self) {
  GtkWindow* w = self->playing;
  if (!gtk_layer_is_supported()) return;
  gtk_layer_init_for_window(w);
  gtk_layer_set_namespace(w, "forge-playing");
  gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_BOTTOM);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_BOTTOM, TRUE);
  // Its own place, whatever the dock reserves.
  gtk_layer_set_exclusive_zone(w, -1);
  gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
}

static void set_playing(MyApplication* self, gboolean visible, int width, int height, int bottom) {
  GtkWindow* w = self->playing;
  if (gtk_layer_is_supported()) {
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_LEFT, !visible);
    gtk_layer_set_margin(w, GTK_LAYER_SHELL_EDGE_BOTTOM, visible ? bottom : 0);
  }
  self->playing_width = visible ? width : 1;
  self->playing_height = visible ? height : 1;
  gtk_widget_set_size_request(GTK_WIDGET(w), self->playing_width, self->playing_height);
  gtk_window_resize(w, self->playing_width, self->playing_height);
}

// Tell the compositor now what has just been asked of the window. Left to GTK
// it waits for the next frame it paints, two screen refreshes later; the
// picture on the window at rest is empty, so nothing old is shown meanwhile.
static void commit_now(GtkWindow* window) {
  GdkWindow* gdk = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk == nullptr || !gtk_layer_is_supported()) return;
  wl_surface_commit(gdk_wayland_window_get_wl_surface(gdk));
  wl_display_flush(gdk_wayland_display_get_wl_display(gdk_window_get_display(gdk)));
}

// The overlay is never unmapped: a hidden view gets no frame callbacks,
// which would stall the engine's shared raster thread (and so the panel).
// Nor is it made smaller: resizing a 1x1 corner to the screen cost the app
// launcher some 50 ms at every opening. At rest it keeps the screen's size,
// stands off the screen above it (margins take nothing from its size), takes
// no input and has nothing to draw.
static const int kOffScreen = 20000;

static void set_overlay_full(MyApplication* self, gboolean full) {
  GtkWindow* w = self->overlay;
  if (gtk_layer_is_supported()) {
    if (!full) gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
    gtk_layer_set_margin(w, GTK_LAYER_SHELL_EDGE_TOP, full ? 0 : -kOffScreen);
    gtk_layer_set_margin(w, GTK_LAYER_SHELL_EDGE_BOTTOM, full ? 0 : kOffScreen);
    // A commit, or the move waits for the next drawing.
    gtk_widget_queue_draw(GTK_WIDGET(w));
  } else {
    // Only when run outside a session, for work on the panels themselves.
    gtk_widget_set_opacity(GTK_WIDGET(w), full ? 1 : 0);
  }
}

// The part of `window` that takes input (null: all of it). GDK hands it over
// with the window's next drawing, and Flutter has often drawn its last frame
// already: without one more, the glass (which follows it) keeps its old shape.
static void set_input(GtkWindow* window, cairo_region_t* region) {
  GdkWindow* gw = gtk_widget_get_window(GTK_WIDGET(window));
  if (gw == nullptr) return;
  gdk_window_input_shape_combine_region(gw, region, 0, 0);
  gtk_widget_queue_draw(GTK_WIDGET(window));
}

// Only the given rectangles of `window` take input; an empty list means none.
static void set_input_regions(GtkWindow* window, FlValue* regions) {
  cairo_region_t* region = cairo_region_create();
  if (regions != nullptr && fl_value_get_type(regions) == FL_VALUE_TYPE_LIST) {
    for (size_t i = 0; i < fl_value_get_length(regions); i++) {
      FlValue* r = fl_value_get_list_value(regions, i);
      if (fl_value_get_type(r) != FL_VALUE_TYPE_LIST || fl_value_get_length(r) != 4) continue;
      auto n = [&](size_t k) {
        FlValue* v = fl_value_get_list_value(r, k);
        return fl_value_get_type(v) == FL_VALUE_TYPE_FLOAT ? (int)fl_value_get_float(v)
                                                           : (int)fl_value_get_int(v);
      };
      cairo_rectangle_int_t rect = {n(0), n(1), n(2), n(3)};
      cairo_region_union_rectangle(region, &rect);
    }
  }
  set_input(window, region);
  cairo_region_destroy(region);
}

static FlValue* lookup(FlValue* map, const char* key) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return nullptr;
  return fl_value_lookup_string(map, key);
}

static int integer(FlValue* map, const char* key, int fallback) {
  FlValue* v = lookup(map, key);
  return v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_INT ? (int)fl_value_get_int(v) : fallback;
}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* call, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (strcmp(method, "roles") == 0) {
    g_autoptr(FlValue) roles = fl_value_new_map();
    fl_value_set_take(roles, fl_value_new_int(fl_view_get_id(self->panel_view)), fl_value_new_string("panel"));
    fl_value_set_take(roles, fl_value_new_int(fl_view_get_id(self->overlay_view)), fl_value_new_string("overlay"));
    if (self->widgets_view != nullptr)
      fl_value_set_take(roles, fl_value_new_int(fl_view_get_id(self->widgets_view)), fl_value_new_string("widgets"));
    fl_value_set_take(roles, fl_value_new_int(fl_view_get_id(self->dock_view)), fl_value_new_string("dock"));
    fl_value_set_take(roles, fl_value_new_int(fl_view_get_id(self->playing_view)), fl_value_new_string("playing"));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(roles));
  } else if (strcmp(method, "ask") == 0) {
    FlValue* visible = lookup(args, "visible");
    if (visible != nullptr && fl_value_get_bool(visible)) {
      g_autoptr(FlValue) view = fl_value_new_int(show_ask(self, integer(args, "x", -1), integer(args, "y", -1)));
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(view));
    } else {
      hide_ask(self);
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else if (strcmp(method, "overlay") == 0) {
    FlValue* visible = lookup(args, "visible");
    FlValue* keyboard = lookup(args, "keyboard");
    gboolean show = visible != nullptr && fl_value_get_bool(visible);
    if (keyboard != nullptr && gtk_layer_is_supported()) {
      const gchar* k = fl_value_get_string(keyboard);
      GtkLayerShellKeyboardMode mode = GTK_LAYER_SHELL_KEYBOARD_MODE_ON_DEMAND;
      if (strcmp(k, "none") == 0) mode = GTK_LAYER_SHELL_KEYBOARD_MODE_NONE;
      if (strcmp(k, "exclusive") == 0) mode = GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE;
      gtk_layer_set_keyboard_mode(self->overlay, mode);
    }
    gboolean changed = show != self->overlay_visible;
    if (changed) set_overlay_full(self, show);
    self->overlay_visible = show;
    set_input_regions(self->overlay, show ? lookup(args, "regions") : nullptr);
    // Only as it arrives: later commits are GTK's, with what it has drawn.
    if (show && changed) commit_now(self->overlay);
    if (show) gtk_widget_grab_focus(GTK_WIDGET(self->overlay_view));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "widgets") == 0) {
    FlValue* visible = lookup(args, "visible");
    gboolean show = visible != nullptr && fl_value_get_bool(visible);
    if (show != self->widgets_visible) set_widgets_full(self, show);
    self->widgets_visible = show;
    // Edit mode lifts the layer over the windows (still under the panel).
    FlValue* front = lookup(args, "front");
    if (front != nullptr && gtk_layer_is_supported()) {
      gtk_layer_set_layer(self->widgets, fl_value_get_bool(front) ? GTK_LAYER_SHELL_LAYER_TOP : GTK_LAYER_SHELL_LAYER_BOTTOM);
    }
    set_input_regions(self->widgets, show ? lookup(args, "regions") : nullptr);
    FlValue* keyboard = lookup(args, "keyboard");
    if (keyboard != nullptr && gtk_layer_is_supported()) {
      gboolean take = strcmp(fl_value_get_string(keyboard), "none") != 0;
      gtk_layer_set_keyboard_mode(self->widgets, take ? GTK_LAYER_SHELL_KEYBOARD_MODE_ON_DEMAND : GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
      if (take) gtk_widget_grab_focus(GTK_WIDGET(self->widgets_view));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "dock") == 0) {
    FlValue* visible = lookup(args, "visible");
    gboolean show = visible != nullptr && fl_value_get_bool(visible);
    set_dock(self, show, integer(args, "height", self->dock_height), integer(args, "exclusive", 0));
    set_input_regions(self->dock, show ? lookup(args, "regions") : nullptr);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "playing") == 0) {
    FlValue* visible = lookup(args, "visible");
    gboolean show = visible != nullptr && fl_value_get_bool(visible);
    set_playing(self, show, integer(args, "width", 400), integer(args, "height", 82), integer(args, "bottom", 122));
    // The whole card takes clicks, or nothing does.
    if (show) {
      set_input(self->playing, nullptr);
    } else {
      set_input_regions(self->playing, nullptr);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "panel") == 0) {
    FlValue* h = lookup(args, "height");
    if (h != nullptr) {
      self->panel_height = (int)fl_value_get_int(h);
      // What a restarted shell starts at (a resize while it is still mapping
      // is lost).
      g_autofree gchar* height = g_strdup_printf("%d", self->panel_height);
      g_setenv("FORGE_PANEL_HEIGHT", height, TRUE);
      if (gtk_layer_is_supported()) gtk_layer_set_exclusive_zone(self->panel, self->panel_height);
      gtk_widget_set_size_request(GTK_WIDGET(self->panel), -1, self->panel_height);
      // A smaller request alone doesn't shrink the window.
      gtk_window_resize(self->panel, 1, self->panel_height);
    }
    // The floating styles: only the pills take input (clicks in the gaps
    // reach the desktop), and hearth-comp draws glass behind each one.
    // An empty list puts the whole bar back; no "regions" leaves it.
    FlValue* regions = lookup(args, "regions");
    if (regions != nullptr) {
      if (fl_value_get_type(regions) == FL_VALUE_TYPE_LIST && fl_value_get_length(regions) > 0) {
        set_input_regions(self->panel, regions);
      } else {
        set_input(self->panel, nullptr);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// Flutter draws each view on a synchronized subsurface (fl_subsurface.cc):
// what its raster thread swaps is applied only when the GTK thread commits the
// window. That thread takes the view's frame mutex whenever the view is sized,
// and the raster thread holds it across eglSwapBuffers, so once the swap waits
// for a buffer back, both wait for ever (the shell froze, more often the more
// views were resized or made). Desynchronized, what is swapped is applied at
// once and the swap never depends on the GTK thread; the price is that a resize
// may show one frame at the old size. The engine has no setting for it, so the
// subsurface is read out of its private structs, every step checked, and again
// whenever the engine may have made a new one.
// The layout this relies on is that of one engine: the build stops on another
// (CMakeLists.txt says what to recheck), and the sizes of both types are
// compared before a field is read, as a wrong offset could crash in G_IS_OBJECT.
static void desync_subsurface(GtkWidget* renderer, gpointer) {
  if (!gtk_widget_get_realized(renderer)) return;  // no subsurface yet
  // FlViewRendererSubsurface: its parent, then ten pointer-sized fields, of
  // which the third is the subsurface. FlSubsurface: GObject, wl_surface,
  // wl_subsurface.
  GTypeQuery parent, self, sub;
  g_type_query(g_type_parent(G_OBJECT_TYPE(renderer)), &parent);
  g_type_query(G_OBJECT_TYPE(renderer), &self);
  const GType sub_type = g_type_from_name("FlSubsurface");
  if (sub_type != 0) g_type_query(sub_type, &sub);
  wl_proxy* proxy = nullptr;
  if (sub_type != 0 && sub.instance_size == sizeof(GObject) + 2 * sizeof(gpointer) &&
      self.instance_size == parent.instance_size + 10 * sizeof(gpointer)) {
    GObject* subsurface = *reinterpret_cast<GObject**>(reinterpret_cast<char*>(renderer) + parent.instance_size + 2 * sizeof(gpointer));
    if (subsurface == nullptr) return;  // the window has no surface just now
    if (G_IS_OBJECT(subsurface) && G_OBJECT_TYPE(subsurface) == sub_type) {
      proxy = *reinterpret_cast<wl_proxy**>(reinterpret_cast<char*>(subsurface) + sizeof(GObject) + sizeof(gpointer));
    }
  }
  if (proxy == nullptr || g_strcmp0(wl_proxy_get_class(proxy), "wl_subsurface") != 0) {
    static gboolean said = FALSE;
    if (!said) g_warning("Flutter's view is not laid out as expected: the shell may freeze");
    said = TRUE;
    return;
  }
  wl_subsurface_set_desync(reinterpret_cast<wl_subsurface*>(proxy));
}

static void watch_renderer(GtkWidget* widget, gpointer) {
  if (g_strcmp0(G_OBJECT_TYPE_NAME(widget), "FlViewRendererSubsurface") == 0) {
    // After the class handlers, which make the subsurface, and before Flutter's
    // own size_allocate handler, which waits for a frame on it.
    for (const char* signal : {"realize", "map"}) g_signal_connect(widget, signal, G_CALLBACK(desync_subsurface), nullptr);
    g_signal_connect(widget, "size-allocate",
                     G_CALLBACK(+[](GtkWidget* w, GdkRectangle*, gpointer) { desync_subsurface(w, nullptr); }), nullptr);
  } else if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), watch_renderer, nullptr);
  }
}

static FlView* add_view(GtkWindow* window, FlView* view) {
  watch_renderer(GTK_WIDGET(view), nullptr);
  GdkRGBA bg;
  gdk_rgba_parse(&bg, kTransparent);
  fl_view_set_background_color(view, &bg);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  return view;
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  const char* h = g_getenv("FORGE_PANEL_HEIGHT");
  // 50 is the default style's (still-water).
  self->panel_height = h != nullptr ? atoi(h) : 50;
  if (self->panel_height < 24) self->panel_height = 50;

  fix_embedder_blending();
  // Before any view: a screen that changes from here on restarts the shell.
  watch_monitors();

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  self->panel = make_window(self, "forge-panel");
  place_panel(self);
  self->panel_view = add_view(self->panel, fl_view_new(project));
  FlEngine* engine = fl_view_get_engine(self->panel_view);
  self->engine = engine;

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(fl_engine_get_binary_messenger(engine), "forge/surfaces",
                                        FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb, self, nullptr);

  fl_register_plugins(FL_PLUGIN_REGISTRY(self->panel_view));
  gtk_widget_show(GTK_WIDGET(self->panel));

  // The engine runs once the panel's view is realised; only then can it
  // take a second view.
  self->overlay = make_window(self, "forge-overlay");
  place_overlay(self);
  self->overlay_view = add_view(self->overlay, fl_view_new_for_engine(engine));
  set_overlay_full(self, FALSE);
  gtk_widget_show(GTK_WIDGET(self->overlay));
  set_input_regions(self->overlay, nullptr);

  self->widgets = make_window(self, "forge-widgets");
  place_widgets(self);
  self->widgets_view = add_view(self->widgets, fl_view_new_for_engine(engine));
  set_widgets_full(self, FALSE);
  g_signal_connect(self->widgets, "focus-out-event", G_CALLBACK(widgets_focus_out), self);
  gtk_widget_show(GTK_WIDGET(self->widgets));
  set_input_regions(self->widgets, nullptr);

  self->dock = make_window(self, "forge-dock");
  place_dock(self);
  self->dock_view = add_view(self->dock, fl_view_new_for_engine(engine));
  set_dock(self, FALSE, 1, 0);
  gtk_widget_show(GTK_WIDGET(self->dock));
  set_input_regions(self->dock, nullptr);

  self->playing = make_window(self, "forge-playing");
  place_playing(self);
  self->playing_view = add_view(self->playing, fl_view_new_for_engine(engine));
  set_playing(self, FALSE, 1, 1, 0);
  gtk_widget_show(GTK_WIDGET(self->playing));

  create_ask(self);

  views_scale = gtk_widget_get_scale_factor(GTK_WIDGET(self->panel));
  GPtrArray* args = g_ptr_array_new();
  g_ptr_array_add(args, g_strdup("hearth-shell"));
  for (char** a = self->dart_entrypoint_arguments; a != nullptr && *a != nullptr; a++) g_ptr_array_add(args, g_strdup(*a));
  g_ptr_array_add(args, nullptr);
  restart_args = reinterpret_cast<char**>(g_ptr_array_free(args, FALSE));
  g_thread_unref(g_thread_new("watchdog", watchdog_thread, nullptr));
  set_input_regions(self->playing, nullptr);
}

static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }
  g_application_activate(application);
  *exit_status = 0;
  return TRUE;
}

static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // One shell per session.
  g_set_prgname("hearth-shell");
  return MY_APPLICATION(g_object_new(my_application_get_type(), "application-id", "org.forgeos.shell",
                                     "flags", G_APPLICATION_NON_UNIQUE, nullptr));
}
