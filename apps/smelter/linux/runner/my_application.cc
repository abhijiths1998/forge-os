// Smelter's GTK side: the window, files dropped on it, and the file chooser.
// Each file opened gets its own window.
#include "my_application.h"

#include "../../../forge_ui/linux/forge_titlebar.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"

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

// Files dropped on the window go to Dart as paths ("drop").
static void drop_cb(GtkWidget* widget, GdkDragContext* context, gint x, gint y,
                    GtkSelectionData* data, guint info, guint time,
                    gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_auto(GStrv) uris = gtk_selection_data_get_uris(data);
  g_autoptr(FlValue) files = fl_value_new_list();
  for (int i = 0; uris != nullptr && uris[i] != nullptr; i++) {
    g_autofree gchar* path = g_filename_from_uri(uris[i], nullptr, nullptr);
    if (path != nullptr && g_utf8_validate(path, -1, nullptr)) {
      fl_value_append_take(files, fl_value_new_string(path));
    }
  }
  fl_method_channel_invoke_method(self->channel, "drop", files, nullptr,
                                  nullptr, nullptr);
  gtk_drag_finish(context, TRUE, FALSE, time);
}

// "smelter/native": chooseFile.
static void native_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(call), "chooseFile") == 0) {
    g_autoptr(GtkFileChooserNative) dialog = gtk_file_chooser_native_new(
        "Open a package", self->window, GTK_FILE_CHOOSER_ACTION_OPEN, "_Open",
        "_Cancel");
    g_autoptr(FlValue) result = nullptr;
    if (gtk_native_dialog_run(GTK_NATIVE_DIALOG(dialog)) == GTK_RESPONSE_ACCEPT) {
      g_autofree gchar* path =
          gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(dialog));
      if (path != nullptr && g_utf8_validate(path, -1, nullptr)) {
        result = fl_value_new_string(path);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void create_window(MyApplication* self) {
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  gtk_window_set_title(window, "Smelter");
  forge_add_titlebar(window, "Smelter");
  gtk_window_set_icon_name(window, "org.forgeos.smelter");
  gtk_window_set_default_size(window, 980, 720);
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
  gtk_widget_realize(GTK_WIDGET(view));
  forge_window_channel(window, view);
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "smelter/native", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, native_method_cb,
                                            self, nullptr);
  gtk_drag_dest_set(GTK_WIDGET(view), GTK_DEST_DEFAULT_ALL, nullptr, 0,
                    GDK_ACTION_COPY);
  gtk_drag_dest_add_uri_targets(GTK_WIDGET(view));
  g_signal_connect(view, "drag-data-received", G_CALLBACK(drop_cb), self);
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static void my_application_activate(GApplication* application) {
  create_window(MY_APPLICATION(application));
}

// The arguments (a file) go to Dart.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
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
