// Crucible's GTK side: one maximised window with the app's own dots. While the
// disk is being written ("forge/setup", busy) the window can't be closed.
#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "../../../forge_ui/linux/forge_titlebar.h"
#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  GtkWindow* window;
  FlMethodChannel* channel;
  gboolean busy;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void setup_method_cb(FlMethodChannel*, FlMethodCall* call,
                            gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(call), "busy") == 0) {
    FlValue* v = fl_method_call_get_args(call);
    self->busy = v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_BOOL &&
                 fl_value_get_bool(v);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static gboolean delete_cb(GtkWidget*, GdkEvent*, gpointer user_data) {
  return MY_APPLICATION(user_data)->busy;  // TRUE keeps the window
}

static void first_frame_cb(MyApplication* self, FlView*) {
  gtk_widget_show(GTK_WIDGET(self->window));
}

static void create_window(MyApplication* self) {
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  gtk_window_set_title(window, "Crucible");
  forge_add_titlebar(window, "Crucible");
  gtk_window_set_icon_name(window, "org.forgeos.crucible");
  gtk_window_set_default_size(window, 1280, 800);
  gtk_window_maximize(window);
  g_signal_connect(window, "delete-event", G_CALLBACK(delete_cb), self);

  // See-through, so that under Hearth the window is its glass.
  GdkVisual* visual = gdk_screen_get_rgba_visual(gtk_window_get_screen(window));
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(window), visual);
  gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  FlView* view = fl_view_new(project);
  GdkRGBA background = {0, 0, 0, 0};
  fl_view_set_background_color(view, &background);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));
  forge_window_channel(window, view);
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "forge/setup",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, setup_method_cb,
                                            self, nullptr);
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window == nullptr) {
    create_window(self);
  } else {
    gtk_window_present(self->window);
  }
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_object(&self->channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication*) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_DEFAULT_FLAGS, nullptr));
}
