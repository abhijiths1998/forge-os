// Tongs's GTK side. One process stays around:
//
//   tongs                    opens or closes the overlay
//   tongs clipboard|emoji|symbols   opens it on that tab
//   tongs hide | quit
//   tongs --background       starts hidden, ready for the first Super+V
//
// A second `tongs` hands its words to the running one (GApplication). The
// overlay is two layer-shell surfaces: a clear one over the whole screen,
// which closes Tongs when clicked, and the panel on top of it, with the
// keyboard. (On one layer the later-mapped is on top, so the sheet is mapped
// first and, like the panel, never again.) The panel is exactly its own size so that hearth-comp can put
// glass under it (namespace "tongs"). The panel is never unmapped (a hidden
// Flutter view gets no frame callbacks and doesn't draw again): at rest it
// is one clear, click-through pixel in a corner, as Forge Shell's overlay
// does it. Dart decides what is shown; the
// channel "forge/tongs" carries commands to it and its wishes back.
//
// TONGS_TIMING=1 prints when a command arrived and when the panel was on
// screen (microseconds since 1970).
#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef HAVE_LAYER_SHELL
#include <gtk-layer-shell.h>
#endif

#include <cstring>
#include <initializer_list>

#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr int kWidth = 460;
constexpr int kHeight = 560;
}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  GtkWindow* window;
  GtkWindow* catcher;
  GtkWidget* view;
  FlMethodChannel* channel;
  gboolean dart_ready;
  gboolean layered;
  gboolean open;
  gboolean drawn;  // since it was opened
  FlMethodCall* hiding;  // "hide", answered once the screen has it
  guint hide_timeout;
  char* pending;  // the command that came before Dart was ready
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void timing(const char* what) {
  if (g_getenv("TONGS_TIMING") != nullptr) {
    g_printerr("tongs-timing %s %" G_GINT64_FORMAT "\n", what, g_get_real_time());
  }
}

static void send_command(MyApplication* self, const char* command) {
  if (!self->dart_ready) {
    g_free(self->pending);
    self->pending = g_strdup(command);
    return;
  }
  g_autoptr(FlValue) value = fl_value_new_string(command);
  fl_method_channel_invoke_method(self->channel, "command", value, nullptr, nullptr, nullptr);
}

// Whether any of the families (a list of names) is installed.
static gboolean has_font(MyApplication* self, FlValue* list) {
  PangoFontFamily** families = nullptr;
  int n = 0;
  pango_context_list_families(gtk_widget_get_pango_context(self->view), &families, &n);
  gboolean found = FALSE;
  for (int i = 0; i < n && !found; i++) {
    for (size_t j = 0; j < fl_value_get_length(list) && !found; j++) {
      FlValue* v = fl_value_get_list_value(list, j);
      found = fl_value_get_type(v) == FL_VALUE_TYPE_STRING &&
              g_ascii_strcasecmp(pango_font_family_get_name(families[i]), fl_value_get_string(v)) == 0;
    }
  }
  g_free(families);
  return found;
}

// Which of the strings the emoji font can draw.
static FlValue* supported(MyApplication* self, FlValue* list) {
  FlValue* out = fl_value_new_list();
  g_autoptr(PangoLayout) layout = gtk_widget_create_pango_layout(self->view, nullptr);
  PangoFontDescription* font = pango_font_description_from_string("Noto Color Emoji 16");
  pango_layout_set_font_description(layout, font);
  pango_font_description_free(font);
  for (size_t i = 0; i < fl_value_get_length(list); i++) {
    FlValue* v = fl_value_get_list_value(list, i);
    pango_layout_set_text(layout, fl_value_get_type(v) == FL_VALUE_TYPE_STRING ? fl_value_get_string(v) : "", -1);
    fl_value_append_take(out, fl_value_new_bool(pango_layout_get_unknown_glyphs_count(layout) == 0));
  }
  return out;
}

#ifdef HAVE_LAYER_SHELL
// A surface that stays mapped, at rest one click-through pixel: empty (or
// not) input, and `width` x `height` (-1: as the anchors stretch it).
static void shape(GtkWindow* w, GtkWidget* child, gboolean open, int width, int height) {
  gtk_widget_set_size_request(child, open ? width : 1, open ? height : 1);
  gtk_window_resize(w, open && width > 0 ? width : 1, open && height > 0 ? height : 1);
  GdkWindow* gw = gtk_widget_get_window(GTK_WIDGET(w));
  if (gw != nullptr) {
    cairo_region_t* nothing = open ? nullptr : cairo_region_create();
    gdk_window_input_shape_combine_region(gw, nothing, 0, 0);
    if (nothing != nullptr) cairo_region_destroy(nothing);
  }
  gtk_widget_queue_draw(GTK_WIDGET(w));
}
#endif

// The panel open (in the middle, with the keyboard) or at rest.
static void set_open(MyApplication* self, gboolean open) {
  GtkWindow* w = self->window;
  self->open = open;
  self->drawn = FALSE;
  if (!self->layered) {
    open ? gtk_window_present(w) : gtk_widget_hide(GTK_WIDGET(w));
    return;
  }
#ifdef HAVE_LAYER_SHELL
  GtkWindow* c = self->catcher;
  gtk_layer_set_anchor(c, GTK_LAYER_SHELL_EDGE_BOTTOM, open);
  gtk_layer_set_anchor(c, GTK_LAYER_SHELL_EDGE_RIGHT, open);
  shape(c, gtk_bin_get_child(GTK_BIN(c)), open, -1, -1);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_TOP, !open);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_LEFT, !open);
  gtk_layer_set_keyboard_mode(w, open ? GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE
                                      : GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
  shape(w, self->view, open, kWidth, kHeight);
#endif
}

// Answers "hide" once the compositor has the resting surfaces, and so has
// given the keyboard back: Dart pastes only after that.
static gboolean finish_hide(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->hiding == nullptr) return G_SOURCE_REMOVE;
  gdk_display_sync(gdk_display_get_default());
  g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  fl_method_call_respond(self->hiding, response, nullptr);
  g_clear_object(&self->hiding);
  if (self->hide_timeout != 0) g_source_remove(self->hide_timeout);
  self->hide_timeout = 0;
  timing("hidden");
  return G_SOURCE_REMOVE;
}

static gboolean hide_timed_out(gpointer user_data) {
  MY_APPLICATION(user_data)->hide_timeout = 0;
  return finish_hide(user_data);
}

static void method_call_cb(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (strcmp(method, "ready") == 0) {
    self->dart_ready = TRUE;
    g_autoptr(FlValue) first = fl_value_new_string(self->pending ? self->pending : "");
    g_clear_pointer(&self->pending, g_free);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(first));
  } else if (strcmp(method, "present") == 0) {
    set_open(self, TRUE);
    gtk_widget_grab_focus(self->view);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "release") == 0) {
#ifdef HAVE_LAYER_SHELL
    if (self->layered) gtk_layer_set_keyboard_mode(self->window, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
#endif
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "hide") == 0) {
    finish_hide(self);  // an earlier one, if it is still waiting
    set_open(self, FALSE);
    self->hiding = FL_METHOD_CALL(g_object_ref(call));
    // Answered by the drawing at rest; the timeout in case none comes.
    self->hide_timeout = g_timeout_add(self->layered ? 400 : 0, hide_timed_out, self);
    return;
  } else if (strcmp(method, "hasFont") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    g_autoptr(FlValue) found = fl_value_new_bool(fl_value_get_type(args) == FL_VALUE_TYPE_LIST && has_font(self, args));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(found));
  } else if (strcmp(method, "supported") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    g_autoptr(FlValue) out = fl_value_get_type(args) == FL_VALUE_TYPE_LIST ? supported(self, args) : fl_value_new_list();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(out));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void make_clear(GtkWindow* window) {
  GdkScreen* screen = gtk_window_get_screen(window);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(window), visual);
  gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  gtk_window_set_decorated(window, FALSE);
  gtk_window_set_skip_taskbar_hint(window, TRUE);
}

static gboolean draw_nothing(GtkWidget*, cairo_t* cr, gpointer) {
  cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
  cairo_set_source_rgba(cr, 0, 0, 0, 0);
  cairo_paint(cr);
  return TRUE;
}

#ifdef HAVE_LAYER_SHELL
static gboolean clicked_outside(GtkWidget*, GdkEventButton*, gpointer user_data) {
  send_command(MY_APPLICATION(user_data), "hide");
  return TRUE;
}

static void create_catcher(MyApplication* self) {
  GtkWindow* w = GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->catcher = w;
  make_clear(w);
  gtk_layer_init_for_window(w);
  gtk_layer_set_namespace(w, "tongs-outside");
  gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_OVERLAY);
  gtk_layer_set_exclusive_zone(w, -1);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_TOP, TRUE);
  gtk_layer_set_anchor(w, GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
  GtkWidget* child = gtk_drawing_area_new();
  gtk_widget_show(child);
  gtk_container_add(GTK_CONTAINER(w), child);
  gtk_widget_add_events(GTK_WIDGET(w), GDK_BUTTON_PRESS_MASK);
  g_signal_connect(w, "button-press-event", G_CALLBACK(clicked_outside), self);
  g_signal_connect(w, "draw", G_CALLBACK(draw_nothing), nullptr);
}
#endif

// The first drawing at full size: the panel is on the screen.
static gboolean drawn(GtkWidget* widget, cairo_t*, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->open && !self->drawn && gtk_widget_get_allocated_width(widget) == kWidth) {
    self->drawn = TRUE;
    timing("mapped");
  }
  // After this drawing has been committed.
  if (!self->open && self->hiding != nullptr && gtk_widget_get_allocated_width(widget) <= 1) {
    g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, finish_hide, self, nullptr);
  }
  return FALSE;
}

static void create_window(MyApplication* self) {
  GtkWindow* window = GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  gtk_window_set_title(window, "Tongs");
  gtk_window_set_icon_name(window, "org.forgeos.tongs");
  make_clear(window);
  gtk_window_set_resizable(window, FALSE);
#ifdef HAVE_LAYER_SHELL
  if (gtk_layer_is_supported()) {
    self->layered = TRUE;
    create_catcher(self);
    gtk_layer_init_for_window(window);
    gtk_layer_set_namespace(window, "tongs");
    gtk_layer_set_layer(window, GTK_LAYER_SHELL_LAYER_OVERLAY);
    gtk_layer_set_exclusive_zone(window, -1);
  }
#endif
  if (!self->layered) gtk_window_set_position(window, GTK_WIN_POS_CENTER);
  g_signal_connect(window, "delete-event", G_CALLBACK(gtk_widget_hide_on_delete), nullptr);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  FlView* view = fl_view_new(project);
  self->view = GTK_WIDGET(view);
  GdkRGBA transparent = {0, 0, 0, 0};
  fl_view_set_background_color(view, &transparent);
  gtk_widget_set_size_request(GTK_WIDGET(view), self->layered ? 1 : kWidth, self->layered ? 1 : kHeight);
  g_signal_connect_after(view, "draw", G_CALLBACK(drawn), self);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  gtk_widget_realize(GTK_WIDGET(view));
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "forge/tongs",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb, self, nullptr);
  if (self->layered) {
    // Mapped once, the sheet first: the panel then stays above it.
    set_open(self, FALSE);
    gtk_widget_show(GTK_WIDGET(self->catcher));
    gtk_widget_show(GTK_WIDGET(window));
    set_open(self, FALSE);  // now that there is a surface to make click-through
  }
}

static int my_application_command_line(GApplication* application, GApplicationCommandLine* line) {
  MyApplication* self = MY_APPLICATION(application);
  timing("command");
  int argc = 0;
  g_auto(GStrv) argv = g_application_command_line_get_arguments(line, &argc);
  const char* word = argc > 1 ? argv[1] : "toggle";
  const gboolean known = argc <= 2 && (g_str_equal(word, "toggle") || g_str_equal(word, "clipboard") ||
                                       g_str_equal(word, "emoji") || g_str_equal(word, "symbols") ||
                                       g_str_equal(word, "hide") || g_str_equal(word, "quit") ||
                                       g_str_equal(word, "--background"));
  if (!known) {
    g_application_command_line_printerr(
        line, "usage: tongs [clipboard|emoji|symbols|hide|quit|--background]\n");
    if (self->window == nullptr) g_application_quit(application);
    return 2;
  }
  if (g_str_equal(word, "quit") || (self->window == nullptr && g_str_equal(word, "hide"))) {
    g_application_quit(application);
    return 0;
  }
  if (self->window == nullptr) {
    create_window(self);
    g_application_hold(application);
  }
  if (!g_str_equal(word, "--background")) send_command(self, word);
  return 0;
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->pending, g_free);
  g_clear_object(&self->channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->command_line = my_application_command_line;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication*) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(), "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_HANDLES_COMMAND_LINE, nullptr));
}
