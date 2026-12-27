// Bellows's GTK side. Two windows, one per run:
//
//   daemon    the pill: a layer-shell surface at the bottom centre that never
//             takes the keyboard, hidden until Dart shows it
//   settings  an ordinary window
//
// Dart is told which through its first argument. Method channel "bellows":
// show, hide, busy (the marker hearth-comp reads for Esc), settings (opens the other window), quit.
#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef HAVE_LAYER_SHELL
#include <gtk-layer-shell.h>
#endif

#include <cstring>

#include "../../../forge_ui/linux/forge_titlebar.h"
#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr int kPillWidth = 364;  // the pill itself: hearth-comp puts glass under
constexpr int kPillHeight = 56;  // the whole surface (pill.dart)
constexpr int kBottomMargin = 96;
}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* channel;
  gboolean daemon;
  GtkWindow* marker;  // mapped while listening or thinking
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static gboolean draw_nothing(GtkWidget*, cairo_t* cr, gpointer) {
  cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
  cairo_set_source_rgba(cr, 0, 0, 0, 0);
  cairo_paint(cr);
  return TRUE;
}

// One clear, click-through pixel while Bellows listens or thinks. hearth-comp
// takes Esc as "cancel" exactly while a surface of this name is mapped, so it
// stops doing so by itself if Bellows dies.
static void set_busy(MyApplication* self, gboolean busy) {
#ifdef HAVE_LAYER_SHELL
  if (!busy) {
    if (self->marker != nullptr) gtk_widget_destroy(GTK_WIDGET(self->marker));
    self->marker = nullptr;
    return;
  }
  if (self->marker != nullptr || !gtk_layer_is_supported()) return;
  GtkWindow* w = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
  self->marker = w;
  GdkVisual* visual = gdk_screen_get_rgba_visual(gtk_window_get_screen(w));
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(w), visual);
  gtk_widget_set_app_paintable(GTK_WIDGET(w), TRUE);
  g_signal_connect(w, "draw", G_CALLBACK(draw_nothing), nullptr);
  gtk_widget_set_size_request(GTK_WIDGET(w), 1, 1);
  gtk_layer_init_for_window(w);
  gtk_layer_set_namespace(w, "bellows-listening");
  gtk_layer_set_layer(w, GTK_LAYER_SHELL_LAYER_BOTTOM);
  gtk_layer_set_keyboard_mode(w, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
  gtk_widget_realize(GTK_WIDGET(w));
  cairo_region_t* nothing = cairo_region_create();
  gtk_widget_input_shape_combine_region(GTK_WIDGET(w), nothing);
  cairo_region_destroy(nothing);
  gtk_widget_show(GTK_WIDGET(w));
#endif
}

static void method_call_cb(FlMethodChannel*, FlMethodCall* call,
                           gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  if (strcmp(method, "show") == 0) {
    gtk_widget_show(GTK_WIDGET(self->window));
  } else if (strcmp(method, "hide") == 0) {
    gtk_widget_hide(GTK_WIDGET(self->window));
  } else if (strcmp(method, "busy") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    set_busy(self, fl_value_get_type(args) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(args));
  } else if (strcmp(method, "settings") == 0) {
    g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
    if (exe != nullptr) {
      const gchar* argv[] = {exe, "settings", nullptr};
      g_spawn_async(nullptr, const_cast<gchar**>(argv), nullptr,
                    G_SPAWN_DEFAULT, nullptr, nullptr, nullptr, nullptr);
    }
  } else if (strcmp(method, "quit") == 0) {
    fl_method_call_respond(call, response, nullptr);
    g_application_quit(G_APPLICATION(self));
    return;
  } else {
    g_clear_object(&response);
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void first_frame_cb(MyApplication* self, FlView*) {
  if (!self->daemon) gtk_widget_show(GTK_WIDGET(self->window));
}

static void create_window(MyApplication* self) {
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  gtk_window_set_title(window, "Bellows");
  gtk_window_set_icon_name(window, "org.forgeos.bellows");

  if (self->daemon) {
    gtk_window_set_decorated(window, FALSE);
    gtk_window_set_skip_taskbar_hint(window, TRUE);
    gtk_window_set_accept_focus(window, FALSE);
    gtk_window_set_focus_on_map(window, FALSE);
    gtk_widget_set_size_request(GTK_WIDGET(window), kPillWidth, kPillHeight);
    gtk_window_set_resizable(window, FALSE);
#ifdef HAVE_LAYER_SHELL
    if (gtk_layer_is_supported()) {
      gtk_layer_init_for_window(window);
      gtk_layer_set_namespace(window, "bellows");
      gtk_layer_set_layer(window, GTK_LAYER_SHELL_LAYER_OVERLAY);
      gtk_layer_set_anchor(window, GTK_LAYER_SHELL_EDGE_BOTTOM, TRUE);
      gtk_layer_set_margin(window, GTK_LAYER_SHELL_EDGE_BOTTOM, kBottomMargin);
      // Never the keyboard: the words go to the window that has it.
      gtk_layer_set_keyboard_mode(window, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
    }
#endif
  } else {
    forge_add_titlebar(window, "Bellows");
    gtk_window_set_default_size(window, 640, 900);
  }

  GdkScreen* screen = gtk_window_get_screen(window);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(window), visual);
  gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);
  FlView* view = fl_view_new(project);
  GdkRGBA transparent = {0, 0, 0, 0};
  fl_view_set_background_color(view, &transparent);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));
  forge_window_channel(window, view);
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "bellows",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb,
                                            self, nullptr);
  if (!self->daemon) gtk_widget_grab_focus(GTK_WIDGET(view));
}

static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  gchar** argv = *arguments;
  const char* command = argv[1] != nullptr ? argv[1] : "settings";
  self->daemon = g_strcmp0(command, "settings") != 0;
  const gchar* dart_args[] = {self->daemon ? "daemon" : "settings", command,
                              nullptr};
  self->dart_entrypoint_arguments = g_strdupv(const_cast<gchar**>(dart_args));

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }
  create_window(self);
  *exit_status = 0;
  return TRUE;
}

static void my_application_activate(GApplication*) {}

static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  g_application_hold(application);  // until Dart says quit
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void on_window_destroyed(GtkApplication* app, GtkWindow*) {
  // Closing the settings window ends that run.
  if (!MY_APPLICATION(app)->daemon) g_application_quit(G_APPLICATION(app));
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  g_signal_connect(self, "window-removed", G_CALLBACK(on_window_destroyed),
                   nullptr);
}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
