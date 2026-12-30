// Foundry's GTK side: a window per launch (so one window's trouble stays its
// own), the tile textures, and closing that asks the app first, as it may
// hold unsaved work.
#include "my_application.h"

#include "../../../forge_ui/linux/forge_titlebar.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"
#include "screens.h"
#include "tiles.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_window_present(self->window);
}

// "forge/window": quit (the app has nothing left to lose), fullscreen (a
// presentation; {monitor: n}), unfullscreen, monitors, and clipboardImage
// (the picture on the clipboard as PNG, or nothing).
static void window_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* name = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(name, "present") == 0) {
    gtk_window_present(self->window);
  } else if (strcmp(name, "title") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    if (fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      gtk_window_set_title(self->window, fl_value_get_string(args));
    }
  } else if (strcmp(name, "quit") == 0) {
    g_application_quit(G_APPLICATION(self));
  } else if (strcmp(name, "fullscreen") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    FlValue* v = fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                     ? fl_value_lookup_string(args, "monitor")
                     : nullptr;
    int monitor = v != nullptr ? fl_value_get_int(v) : -1;
    GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(self->window));
    if (monitor >= 0 && monitor < gdk_display_get_n_monitors(display)) {
      gtk_window_fullscreen_on_monitor(
          self->window, gtk_window_get_screen(self->window), monitor);
    } else {
      gtk_window_fullscreen(self->window);
    }
  } else if (strcmp(name, "clipboardHtml") == 0) {
    // Flutter reads plain text only; a table from a web page or another
    // program is better had as HTML.
    g_autoptr(FlValue) html = fl_value_new_null();
    GtkSelectionData* data = gtk_clipboard_wait_for_contents(
        gtk_clipboard_get(GDK_SELECTION_CLIPBOARD),
        gdk_atom_intern_static_string("text/html"));
    if (data != nullptr) {
      gint length = gtk_selection_data_get_length(data);
      if (length > 0 && length < 32 * 1024 * 1024) {
        fl_value_unref(html);
        html = fl_value_new_uint8_list(gtk_selection_data_get_data(data), length);
      }
      gtk_selection_data_free(data);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(html));
  } else if (strcmp(name, "clipboardImage") == 0) {
    g_autoptr(GdkPixbuf) image = gtk_clipboard_wait_for_image(
        gtk_clipboard_get(GDK_SELECTION_CLIPBOARD));
    gchar* data = nullptr;
    gsize size = 0;
    g_autoptr(FlValue) png = nullptr;
    if (image != nullptr &&
        gdk_pixbuf_save_to_buffer(image, &data, &size, "png", nullptr,
                                  nullptr)) {
      png = fl_value_new_uint8_list(reinterpret_cast<const uint8_t*>(data),
                                    size);
      g_free(data);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(png));
  } else if (strcmp(name, "unfullscreen") == 0) {
    gtk_window_unfullscreen(self->window);
  } else if (strcmp(name, "monitors") == 0) {
    GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(self->window));
    g_autoptr(FlValue) n = fl_value_new_int(gdk_display_get_n_monitors(display));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(n));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  if (response == nullptr) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  }
  fl_method_call_respond(call, response, nullptr);
}

static gboolean delete_cb(GtkWidget* widget, GdkEvent* event,
                          gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  fl_method_channel_invoke_method(self->channel, "close", nullptr, nullptr,
                                  nullptr, nullptr);
  return TRUE;
}

static void create_window(MyApplication* self) {
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  forge_add_titlebar(window, "Foundry");
  gtk_window_set_icon_name(window, "org.forgeos.foundry");
  gtk_window_set_default_size(window, 1280, 820);
  GdkVisual* visual = gdk_screen_get_rgba_visual(gtk_window_get_screen(window));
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
  g_signal_connect(window, "delete-event", G_CALLBACK(delete_cb), self);
  gtk_widget_realize(GTK_WIDGET(view));
  forge_window_channel(window, view);
  forge_tiles_channel(view);
  screens_channel(window, view);
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "forge/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, window_method_cb,
                                            self, nullptr);
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window == nullptr) create_window(self);
}

static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    *exit_status = 1;
    return TRUE;
  }
  g_application_activate(application);
  *exit_status = 0;
  return TRUE;
}

static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
