// The window chrome of Forge's Flutter apps. No GTK header bar: the app draws
// Still Water's three dots and its own header (forge_ui's window.dart), right
// on the window's glass, and asks the runner to move, close, minimise or
// maximise it over the "forge/chrome" channel.
//
// Runners include it by relative path (apps/<app>/linux/runner ->
// apps/forge_ui/linux); apps/build-packages.sh copies forge_ui beside each
// app, so the path holds in the ISO build too.
#ifndef FORGE_TITLEBAR_H_
#define FORGE_TITLEBAR_H_

#include <dlfcn.h>
#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#include <wayland-egl-backend.h>
#endif

// Flutter's GTK embedder draws its (premultiplied) frame onto the window with
// GL_SRC_ALPHA, which multiplies by alpha a second time: on a transparent
// window every translucent fill comes out at alpha squared (18 % white at
// 3 %). It reaches GL through libepoxy's pointers, so those two are swapped for
// ones that take the layer as it is (as hearth-shell does). Looked up at run
// time, so runners need not link either library.
typedef void (*ForgeBlend)(unsigned int, unsigned int);
typedef void (*ForgeBlendSeparate)(unsigned int, unsigned int, unsigned int,
                                   unsigned int);
static ForgeBlend forge_real_blend;
static ForgeBlendSeparate forge_real_blend_separate;

// GL_SRC_ALPHA to GL_ONE.
static inline unsigned int forge_premultiplied(unsigned int source) {
  return source == 0x0302 ? 1 : source;
}

static inline void forge_blend(unsigned int source, unsigned int destination) {
  forge_real_blend(forge_premultiplied(source), destination);
}

static inline void forge_blend_separate(unsigned int source,
                                        unsigned int destination,
                                        unsigned int source_alpha,
                                        unsigned int destination_alpha) {
  forge_real_blend_separate(forge_premultiplied(source), destination,
                            forge_premultiplied(source_alpha),
                            destination_alpha);
}

static inline void forge_fix_blending(void) {
  typedef void (*(*GetProc)(const char*))(void);
  void* egl = dlopen("libEGL.so.1", RTLD_LAZY | RTLD_GLOBAL);
  GetProc get = egl != nullptr ? (GetProc)dlsym(egl, "eglGetProcAddress") : nullptr;
  void** blend = (void**)dlsym(RTLD_DEFAULT, "epoxy_glBlendFunc");
  void** separate = (void**)dlsym(RTLD_DEFAULT, "epoxy_glBlendFuncSeparate");
  if (get == nullptr || blend == nullptr || separate == nullptr) return;
  forge_real_blend = (ForgeBlend)get("glBlendFunc");
  forge_real_blend_separate = (ForgeBlendSeparate)get("glBlendFuncSeparate");
  if (forge_real_blend == nullptr || forge_real_blend_separate == nullptr) return;
  *blend = (void*)forge_blend;
  *separate = (void*)forge_blend_separate;
}

#ifdef GDK_WINDOWING_WAYLAND
// Flutter draws its view into a Wayland subsurface of its own and tells the
// compositor its buffer scale once, when the view is made. After the screen's
// scale changes under a running app it renders at the new scale into a surface
// still marked with the old one, and the app shows at twice the size (or half)
// until it is restarted. So the scale is said again each time the view's
// buffers are resized for it: at that point size and scale change together,
// with the next frame.
static gint forge_scale = 0;  // the window's, once it has changed

static void forge_scale_cb(GtkWidget* window, GParamSpec*, gpointer) {
  g_atomic_int_set(&forge_scale, gtk_widget_get_scale_factor(window));
}

// Takes the place of libwayland-egl's for the whole program (the embedder
// reaches it by name). Not static, so include this header in one file only.
extern "C" __attribute__((visibility("default"), used)) void
wl_egl_window_resize(struct wl_egl_window* window, int width, int height,
                     int dx, int dy) {
  typedef void (*Resize)(struct wl_egl_window*, int, int, int, int);
  typedef void (*Marshal)(void*, uint32_t, ...);
  typedef uint32_t (*Version)(void*);
  static Resize resize = (Resize)dlsym(RTLD_NEXT, "wl_egl_window_resize");
  static Marshal marshal = (Marshal)dlsym(RTLD_DEFAULT, "wl_proxy_marshal");
  static Version version = (Version)dlsym(RTLD_DEFAULT, "wl_proxy_get_version");
  int scale = g_atomic_int_get(&forge_scale);
  // wl_surface.set_buffer_scale (request 8, since version 3). `version` 3 of
  // the egl window is where it names its surface.
  if (scale > 0 && window->version >= 3 && window->surface != nullptr &&
      marshal != nullptr && version != nullptr &&
      version(window->surface) >= 3) {
    marshal(window->surface, 8, scale);
  }
  if (resize != nullptr) resize(window, width, height, dx, dy);
}
#endif

// For every window with a Flutter view, before the view is made (GTK tells the
// window of a new scale before it tells the view).
static inline void forge_follow_scale(GtkWindow* window) {
#ifdef GDK_WINDOWING_WAYLAND
  g_signal_connect(window, "notify::scale-factor", G_CALLBACK(forge_scale_cb),
                   nullptr);
#endif
}

// Before the view is made.
static inline void forge_add_titlebar(GtkWindow* window, const char* title) {
  gtk_window_set_title(window, title);
  gtk_window_set_decorated(window, FALSE);
  forge_fix_blending();
  forge_follow_scale(window);
}

static inline void forge_chrome_cb(FlMethodChannel* channel, FlMethodCall* call,
                                   gpointer user_data) {
  GtkWindow* window = GTK_WINDOW(user_data);
  const gchar* name = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(name, "startDrag") == 0) {
    GdkSeat* seat = gdk_display_get_default_seat(
        gtk_widget_get_display(GTK_WIDGET(window)));
    gint x = 0, y = 0;
    gdk_device_get_position(gdk_seat_get_pointer(seat), nullptr, &x, &y);
    gtk_window_begin_move_drag(window, 1, x, y, gtk_get_current_event_time());
  } else if (g_strcmp0(name, "close") == 0) {
    gtk_window_close(window);
  } else if (g_strcmp0(name, "minimize") == 0) {
    gtk_window_iconify(window);
  } else if (g_strcmp0(name, "toggleMaximize") == 0) {
    if (gtk_window_is_maximized(window)) {
      gtk_window_unmaximize(window);
    } else {
      gtk_window_maximize(window);
    }
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  if (response == nullptr) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  }
  fl_method_call_respond(call, response, nullptr);
}

// Once the view exists.
static inline void forge_window_channel(GtkWindow* window, FlView* view) {
#ifdef GDK_WINDOWING_WAYLAND
  // GTK 3 tells the compositor it wants server-side decorations even for an
  // undecorated window; say that the window draws its own.
  gtk_widget_realize(GTK_WIDGET(window));
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_window != nullptr && GDK_IS_WAYLAND_WINDOW(gdk_window)) {
    gdk_wayland_window_announce_csd(gdk_window);
  }
#endif
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "forge/chrome",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, forge_chrome_cb, window,
                                            nullptr);
}

#endif  // FORGE_TITLEBAR_H_
