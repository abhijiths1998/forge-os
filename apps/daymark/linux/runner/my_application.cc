// Daymark's GTK side, the app with its window (main.cc says how the program
// comes to be here). The application is unique on the session bus, so another
// `daymark` only shows the window. Closing the window hides it; after a minute
// the app quits to the waiting process, unless the Dart side says that
// something would be lost (a dialog open, a fetch or a notification under way,
// a reminder shown in the window and not answered). "Quit" in the dock or
// `pkill daymark` ends it.
#include "my_application.h"

#include "../../../forge_ui/linux/forge_titlebar.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr guint kRestAfterSeconds = 60;
constexpr guint kAskAgainSeconds = 10;
}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  GtkWindow* window;
  FlMethodChannel* channel;
  gboolean start_hidden;
  gboolean first_frame_done;
  guint rest_timer;
  gboolean asking;  // whether the Dart side lets it rest
  gboolean rest;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void rest_later(MyApplication* self, guint seconds);

static void stay(MyApplication* self) {
  if (self->rest_timer != 0) g_source_remove(self->rest_timer);
  self->rest_timer = 0;
  self->asking = FALSE;
}

static void may_rest_cb(GObject* channel, GAsyncResult* result,
                        gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = fl_method_channel_invoke_method_finish(
      FL_METHOD_CHANNEL(channel), result, nullptr);
  if (!self->asking) return;  // the window was asked for meanwhile
  self->asking = FALSE;
  FlValue* value = response == nullptr
                       ? nullptr
                       : fl_method_response_get_result(response, nullptr);
  if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL &&
      fl_value_get_bool(value)) {
    self->rest = TRUE;
    g_application_quit(G_APPLICATION(self));
  } else {
    rest_later(self, kAskAgainSeconds);
  }
}

static gboolean rest_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->rest_timer = 0;
  self->asking = TRUE;
  fl_method_channel_invoke_method(self->channel, "mayRest", nullptr, nullptr,
                                  may_rest_cb, self);
  return G_SOURCE_REMOVE;
}

static void rest_later(MyApplication* self, guint seconds) {
  stay(self);
  self->rest_timer = g_timeout_add_seconds(seconds, rest_cb, self);
}

static void hidden_cb(MyApplication* self) {
  rest_later(self, kRestAfterSeconds);
}

static void first_frame_cb(MyApplication* self, FlView* view) {
  self->first_frame_done = TRUE;
  if (!self->start_hidden) gtk_window_present(self->window);
}

static void show_window(MyApplication* self) {
  self->start_hidden = FALSE;
  stay(self);
  if (self->first_frame_done) gtk_window_present(self->window);
}

// "forge/window": present (a reminder the desktop couldn't show).
static void window_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(call), "present") == 0) {
    self->start_hidden = FALSE;
    stay(self);
    gtk_window_present(self->window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void create_window(MyApplication* self) {
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  gtk_window_set_title(window, "Daymark");
  // A glass title bar: Hyprland draws none.
  forge_add_titlebar(window, "Daymark");
  gtk_window_set_icon_name(window, "org.forgeos.daymark");
  gtk_window_set_default_size(window, 1180, 760);
  GdkVisual* visual = gdk_screen_get_rgba_visual(gtk_window_get_screen(window));
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(window), visual);
  gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);

  g_autoptr(FlDartProject) project = fl_dart_project_new();

  FlView* view = fl_view_new(project);
  GdkRGBA transparent = {0, 0, 0, 0};
  fl_view_set_background_color(view, &transparent);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  // Closing hides, and starts the minute.
  g_signal_connect(window, "delete-event", G_CALLBACK(gtk_widget_hide_on_delete),
                   nullptr);
  g_signal_connect_swapped(window, "hide", G_CALLBACK(hidden_cb), self);
  gtk_widget_realize(GTK_WIDGET(view));
  forge_window_channel(window, view);
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "forge/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, window_method_cb,
                                            self, nullptr);
  gtk_widget_grab_focus(GTK_WIDGET(view));
  if (self->start_hidden) rest_later(self, kRestAfterSeconds);
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window == nullptr) {
    create_window(self);  // first_frame_cb shows it, unless --hidden
    return;
  }
  show_window(self);
}

static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  g_application_hold(application);
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  stay(self);
  g_clear_object(&self->channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

gboolean daymark_run(gboolean hidden) {
  g_set_prgname(APPLICATION_ID);
  MyApplication* app = MY_APPLICATION(
      g_object_new(my_application_get_type(), "application-id", APPLICATION_ID,
                   "flags", G_APPLICATION_DEFAULT_FLAGS, nullptr));
  app->start_hidden = hidden;
  char name[] = "daymark";
  char* argv[] = {name, nullptr};
  g_application_run(G_APPLICATION(app), 1, argv);
  // Resting, the engine goes with the process: taking it apart is no use.
  if (app->rest) return TRUE;
  g_object_unref(app);
  return FALSE;
}
