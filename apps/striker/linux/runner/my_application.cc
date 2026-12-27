// The panel's GTK side: a layer-shell surface down the right edge of the
// screen. One at a time: starting it again closes it, which is how `striker`
// toggles. The method channel "forge/striker" hides it for a screenshot.
#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef HAVE_LAYER_SHELL
#include <gtk-layer-shell.h>
#endif

#include <cstring>
#include <initializer_list>

#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr int kWidth = 420;
constexpr int kMargin = 10;
}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  GtkWindow* window;
  FlMethodChannel* channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Out of the picture for a screenshot. A layer surface is slid off the screen,
// not hidden: the Flutter view comes back empty after being unmapped.
static void set_away(MyApplication* self, gboolean away) {
#ifdef HAVE_LAYER_SHELL
  if (gtk_layer_is_supported()) {
    gtk_layer_set_margin(self->window, GTK_LAYER_SHELL_EDGE_RIGHT,
                         away ? -(kWidth + 4 * kMargin) : kMargin);
    gtk_widget_queue_draw(GTK_WIDGET(self->window));
    return;
  }
#endif
  gtk_widget_set_visible(GTK_WIDGET(self->window), !away);
}

// The surface goes while the process is still there, so the compositor can
// fade out what it showed.
static void close_panel(MyApplication* self) {
  if (self->window != nullptr) gtk_widget_destroy(GTK_WIDGET(self->window));
  self->window = nullptr;
  gdk_display_flush(gdk_display_get_default());
  g_application_quit(G_APPLICATION(self));
}

static void method_call_cb(FlMethodChannel*, FlMethodCall* call,
                           gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response =
      FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  if (strcmp(method, "hide") == 0) {
    set_away(self, TRUE);
  } else if (strcmp(method, "show") == 0) {
    set_away(self, FALSE);
  } else if (strcmp(method, "quit") == 0) {
    fl_method_call_respond(call, response, nullptr);
    close_panel(self);
    return;
  } else {
    g_clear_object(&response);
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void first_frame_cb(MyApplication* self, FlView*) {
  gtk_widget_show(GTK_WIDGET(self->window));
}

static void create_window(MyApplication* self) {
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  gtk_window_set_title(window, "Striker");
  gtk_window_set_icon_name(window, "org.forgeos.striker");
  gtk_window_set_decorated(window, FALSE);
  gtk_window_set_default_size(window, kWidth, 760);

#ifdef HAVE_LAYER_SHELL
  if (gtk_layer_is_supported()) {
    gtk_layer_init_for_window(window);
    // hearth-comp draws glass under panels by this name.
    gtk_layer_set_namespace(window, "striker");
    gtk_layer_set_layer(window, GTK_LAYER_SHELL_LAYER_TOP);
    for (auto edge : {GTK_LAYER_SHELL_EDGE_TOP, GTK_LAYER_SHELL_EDGE_BOTTOM,
                      GTK_LAYER_SHELL_EDGE_RIGHT}) {
      gtk_layer_set_anchor(window, edge, TRUE);
      gtk_layer_set_margin(window, edge, kMargin);
    }
    gtk_layer_set_keyboard_mode(window,
                                GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE);
    gtk_widget_set_size_request(GTK_WIDGET(window), kWidth, -1);
  }
#endif

  GdkScreen* screen = gtk_window_get_screen(window);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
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
  gtk_widget_realize(GTK_WIDGET(view));
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "forge/striker", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb,
                                            self, nullptr);
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window != nullptr) {
    close_panel(self);  // toggled off
    return;
  }
  create_window(self);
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
                                     "application-id", APPLICATION_ID, nullptr));
}
