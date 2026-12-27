// Weld's GTK side: one window, unique on the session bus, plus what Flutter
// can't do by itself: the file chooser and files dropped on the window.
#include "my_application.h"

#include "../../../forge_ui/linux/forge_titlebar.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* files;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_window_present(self->window);
}

static void send_bool(MyApplication* self, const char* method, gboolean value) {
  g_autoptr(FlValue) v = fl_value_new_bool(value);
  fl_method_channel_invoke_method(self->files, method, v, nullptr, nullptr,
                                  nullptr);
}

// Appends a local path; files that are only somewhere else are left out.
static void add_path(FlValue* list, const gchar* uri) {
  g_autofree gchar* path = g_filename_from_uri(uri, nullptr, nullptr);
  if (path != nullptr) fl_value_append_take(list, fl_value_new_string(path));
}

static void drag_data_cb(GtkWidget*, GdkDragContext* context, gint, gint,
                         GtkSelectionData* data, guint, guint time,
                         gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_auto(GStrv) uris = gtk_selection_data_get_uris(data);
  g_autoptr(FlValue) list = fl_value_new_list();
  for (int i = 0; uris != nullptr && uris[i] != nullptr; i++) {
    add_path(list, uris[i]);
  }
  send_bool(self, "dragging", FALSE);
  if (fl_value_get_length(list) > 0) {
    fl_method_channel_invoke_method(self->files, "dropped", list, nullptr,
                                    nullptr, nullptr);
  }
  gtk_drag_finish(context, fl_value_get_length(list) > 0, FALSE, time);
}

static gboolean drag_motion_cb(GtkWidget*, GdkDragContext* context, gint, gint,
                               guint time, gpointer user_data) {
  send_bool(MY_APPLICATION(user_data), "dragging", TRUE);
  gdk_drag_status(context, GDK_ACTION_COPY, time);
  return TRUE;
}

static void drag_leave_cb(GtkWidget*, GdkDragContext*, guint,
                          gpointer user_data) {
  send_bool(MY_APPLICATION(user_data), "dragging", FALSE);
}

static gboolean drag_drop_cb(GtkWidget* widget, GdkDragContext* context, gint,
                             gint, guint time, gpointer) {
  GdkAtom target = gtk_drag_dest_find_target(widget, context, nullptr);
  if (target == GDK_NONE) return FALSE;
  gtk_drag_get_data(widget, context, target, time);
  return TRUE;
}

static void chooser_cb(GtkNativeDialog* dialog, gint response,
                       gpointer user_data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(user_data);
  g_autoptr(FlValue) list = fl_value_new_list();
  if (response == GTK_RESPONSE_ACCEPT) {
    GSList* uris = gtk_file_chooser_get_uris(GTK_FILE_CHOOSER(dialog));
    for (GSList* u = uris; u != nullptr; u = u->next) {
      add_path(list, static_cast<const gchar*>(u->data));
    }
    g_slist_free_full(uris, g_free);
  }
  g_autoptr(FlMethodResponse) response_value =
      FL_METHOD_RESPONSE(fl_method_success_response_new(list));
  fl_method_call_respond(call, response_value, nullptr);
  g_object_unref(dialog);
}

// "weld/files": pick (the file chooser).
static void files_method_cb(FlMethodChannel*, FlMethodCall* call,
                            gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (strcmp(fl_method_call_get_name(call), "pick") != 0) {
    g_autoptr(FlMethodResponse) response =
        FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    fl_method_call_respond(call, response, nullptr);
    return;
  }
  GtkFileChooserNative* dialog = gtk_file_chooser_native_new(
      "Send files", self->window, GTK_FILE_CHOOSER_ACTION_OPEN, "_Send",
      "_Cancel");
  gtk_file_chooser_set_select_multiple(GTK_FILE_CHOOSER(dialog), TRUE);
  gtk_native_dialog_set_modal(GTK_NATIVE_DIALOG(dialog), TRUE);
  g_signal_connect(dialog, "response", G_CALLBACK(chooser_cb),
                   g_object_ref(call));
  gtk_native_dialog_show(GTK_NATIVE_DIALOG(dialog));
}

static void create_window(MyApplication* self) {
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  gtk_window_set_title(window, "Weld");
  forge_add_titlebar(window, "Weld");
  gtk_window_set_icon_name(window, "org.forgeos.weld");
  gtk_window_set_default_size(window, 1100, 760);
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
  self->files = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "weld/files",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->files, files_method_cb, self,
                                            nullptr);
  gtk_drag_dest_set(GTK_WIDGET(view), static_cast<GtkDestDefaults>(0), nullptr,
                    0, GDK_ACTION_COPY);
  gtk_drag_dest_add_uri_targets(GTK_WIDGET(view));
  g_signal_connect(view, "drag-motion", G_CALLBACK(drag_motion_cb), self);
  g_signal_connect(view, "drag-leave", G_CALLBACK(drag_leave_cb), self);
  g_signal_connect(view, "drag-drop", G_CALLBACK(drag_drop_cb), self);
  g_signal_connect(view, "drag-data-received", G_CALLBACK(drag_data_cb), self);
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
  g_clear_object(&self->files);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_DEFAULT_FLAGS, nullptr));
}
