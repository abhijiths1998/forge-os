// forge-shell's GTK side: ONE Flutter engine driving two layer-shell
// surfaces (multi-view), so the whole shell costs one engine's memory:
//
//   panel    Top layer, along the top edge, reserves its height. Always shown.
//   overlay  Overlay layer, the whole screen, transparent. Hidden until
//            something opens (launcher, shortcut panel, quick settings,
//            notifications, OSD, toasts); while shown, only the rectangles
//            Dart reports take clicks, the rest goes to the windows below.
//   widgets  Bottom layer (over the wallpaper, under windows), the usable
//            area. The desktop widgets: only their cards take clicks (and
//            forge-comp draws glass behind each), the whole of it in edit
//            mode. A 1x1 corner while there are no widgets.
//
// Dart steers it over the "forge/surfaces" method channel:
//   roles                       -> {viewId: "panel" | "overlay" | "widgets"}
//   overlay {visible, keyboard: "none"|"on_demand"|"exclusive", regions: [[x,y,w,h],…]}
//   panel   {height?, regions?: [[x,y,w,h],…] or [] for the whole bar}
//   widgets {visible, front, regions: [[x,y,w,h],…]}   front: over the windows (edit mode)
//
// Behind the panel, the popups' cards (overlay's "blur": [[x,y,w,h,radius],…])
// and the widget cards (widgets' "radius") the runner also asks for blur
// (blur.cc), for compositors that don't draw the glass themselves.

#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk-layer-shell.h>

#include <cstring>
#include <initializer_list>
#include <vector>

#include "blur.h"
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
  FlMethodChannel* channel;
  int panel_height;
  gboolean overlay_visible;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static const char* kTransparent = "#00000000";

static GtkWindow* make_window(MyApplication* self, const char* title) {
  GtkWindow* w = GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  gtk_window_set_title(w, title);
  gtk_window_set_decorated(w, FALSE);
  gtk_widget_set_app_paintable(GTK_WIDGET(w), TRUE);
  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(w));
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(w), visual);
  return w;
}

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
  // "forge-widgets": forge-comp draws a glass card behind each input rect,
  // and leaves this layer out of the wallpaper it blurs.
  gtk_layer_set_namespace(w, "forge-widgets");
  gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_BOTTOM);
  // Exclusive zone 0: the area the panel leaves free.
  gtk_layer_set_exclusive_zone(w, 0);
  // On demand: sticky notes and to-dos take typing once clicked.
  gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_ON_DEMAND);
}

// Like the overlay, the widget layer is never unmapped (a hidden view would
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

// The overlay is never unmapped: a hidden view gets no frame callbacks,
// which would stall the engine's shared raster thread (and so the panel).
// At rest it's a 1x1 transparent, click-through surface in the corner.
static void set_overlay_full(MyApplication* self, gboolean full) {
  GtkWindow* w = self->overlay;
  if (gtk_layer_is_supported()) {
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_BOTTOM, full);
    gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_LEFT, full);
    if (!full) gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
  }
  gtk_widget_set_size_request(GTK_WIDGET(w), full ? -1 : 1, full ? -1 : 1);
  if (!full) gtk_window_resize(w, 1, 1);
}

// Only the given rectangles of `window` take input; an empty list means none.
static void set_input_regions(GtkWindow* window, FlValue* regions) {
  GdkWindow* gw = gtk_widget_get_window(GTK_WIDGET(window));
  if (gw == nullptr) return;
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
  gdk_window_input_shape_combine_region(gw, region, 0, 0);
  cairo_region_destroy(region);
}

static FlValue* lookup(FlValue* map, const char* key) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return nullptr;
  return fl_value_lookup_string(map, key);
}

static int number(FlValue* v) {
  return fl_value_get_type(v) == FL_VALUE_TYPE_FLOAT ? (int)fl_value_get_float(v) : (int)fl_value_get_int(v);
}

// [[x,y,w,h(,radius)],…] as blur rects; `radius` < 0 rounds each fully (pills).
static std::vector<BlurRect> blur_rects(FlValue* list, int radius) {
  std::vector<BlurRect> rects;
  if (list == nullptr || fl_value_get_type(list) != FL_VALUE_TYPE_LIST) return rects;
  for (size_t i = 0; i < fl_value_get_length(list); i++) {
    FlValue* r = fl_value_get_list_value(list, i);
    if (fl_value_get_type(r) != FL_VALUE_TYPE_LIST || fl_value_get_length(r) < 4) continue;
    BlurRect b = {number(fl_value_get_list_value(r, 0)), number(fl_value_get_list_value(r, 1)),
                  number(fl_value_get_list_value(r, 2)), number(fl_value_get_list_value(r, 3)), radius};
    if (fl_value_get_length(r) > 4) b.radius = number(fl_value_get_list_value(r, 4));
    if (b.radius < 0) b.radius = b.height / 2;
    // The catch-all input rect (edit mode) isn't a card.
    if (b.width < 20000) rects.push_back(b);
  }
  return rects;
}

// The whole bar: wider than any screen, the compositor clips it.
static void blur_whole_panel(MyApplication* self) {
  forge_blur_set(self->panel, {{0, 0, 32000, self->panel_height, 0}});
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
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(roles));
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
    if (show != self->overlay_visible) set_overlay_full(self, show);
    self->overlay_visible = show;
    set_input_regions(self->overlay, show ? lookup(args, "regions") : nullptr);
    forge_blur_set(self->overlay, blur_rects(show ? lookup(args, "blur") : nullptr, 20));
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
    FlValue* radius = lookup(args, "radius");
    forge_blur_set(self->widgets, blur_rects(show ? lookup(args, "regions") : nullptr,
                                             radius != nullptr ? number(radius) : 16));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "panel") == 0) {
    FlValue* h = lookup(args, "height");
    if (h != nullptr) {
      self->panel_height = (int)fl_value_get_int(h);
      if (gtk_layer_is_supported()) gtk_layer_set_exclusive_zone(self->panel, self->panel_height);
      gtk_widget_set_size_request(GTK_WIDGET(self->panel), -1, self->panel_height);
    }
    // The floating styles: only the pills take input (clicks in the gaps
    // reach the desktop), and forge-comp draws glass behind each one.
    // An empty list puts the whole bar back; no "regions" leaves it.
    FlValue* regions = lookup(args, "regions");
    if (regions != nullptr) {
      GdkWindow* gw = gtk_widget_get_window(GTK_WIDGET(self->panel));
      if (fl_value_get_type(regions) == FL_VALUE_TYPE_LIST && fl_value_get_length(regions) > 0) {
        set_input_regions(self->panel, regions);
        forge_blur_set(self->panel, blur_rects(regions, -1));
      } else if (gw != nullptr) {
        gdk_window_input_shape_combine_region(gw, nullptr, 0, 0);
        blur_whole_panel(self);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static FlView* add_view(GtkWindow* window, FlView* view) {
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
  self->panel_height = h != nullptr ? atoi(h) : 36;
  if (self->panel_height < 24) self->panel_height = 36;

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  self->panel = make_window(self, "forge-panel");
  place_panel(self);
  self->panel_view = add_view(self->panel, fl_view_new(project));
  FlEngine* engine = fl_view_get_engine(self->panel_view);

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(fl_engine_get_binary_messenger(engine), "forge/surfaces",
                                        FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb, self, nullptr);

  fl_register_plugins(FL_PLUGIN_REGISTRY(self->panel_view));
  gtk_widget_show(GTK_WIDGET(self->panel));
  blur_whole_panel(self);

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
  gtk_widget_show(GTK_WIDGET(self->widgets));
  set_input_regions(self->widgets, nullptr);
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
  g_set_prgname("forge-shell");
  return MY_APPLICATION(g_object_new(my_application_get_type(), "application-id", "org.forgeos.shell",
                                     "flags", G_APPLICATION_NON_UNIQUE, nullptr));
}
