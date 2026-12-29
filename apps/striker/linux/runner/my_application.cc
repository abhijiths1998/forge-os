// Striker's GTK side. The panel is a layer-shell surface down the right edge of
// the screen. One at a time: starting it again closes it, which is how
// `striker` toggles. The method channel "forge/striker" hides it for a
// screenshot.
// With --assistant it is the assistant: an ordinary window, one as well, shown
// again when started again. "forge/assistant" picks files and takes drops.
#include "my_application.h"

#include "../../../forge_ui/linux/forge_titlebar.h"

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
  gboolean assistant;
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

// Files dropped on the assistant, as paths.
static void drop_cb(GtkWidget*, GdkDragContext* context, gint, gint,
                    GtkSelectionData* data, guint, guint time,
                    gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_auto(GStrv) uris = gtk_selection_data_get_uris(data);
  g_autoptr(FlValue) files = fl_value_new_list();
  for (int i = 0; uris != nullptr && uris[i] != nullptr; i++) {
    g_autofree gchar* path = g_filename_from_uri(uris[i], nullptr, nullptr);
    if (path != nullptr) fl_value_append_take(files, fl_value_new_string(path));
  }
  fl_method_channel_invoke_method(self->channel, "drop", files, nullptr,
                                  nullptr, nullptr);
  gtk_drag_finish(context, TRUE, FALSE, time);
}

// chooseFiles and chooseFolder: the paths picked, none if cancelled.
static void choose_cb(FlMethodChannel*, FlMethodCall* call,
                      gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  gboolean folder = strcmp(method, "chooseFolder") == 0;
  g_autoptr(FlMethodResponse) response = nullptr;
  if (folder || strcmp(method, "chooseFiles") == 0) {
    g_autoptr(GtkFileChooserNative) dialog = gtk_file_chooser_native_new(
        folder ? "Let the assistant read a folder" : "Attach files",
        self->window,
        folder ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER
               : GTK_FILE_CHOOSER_ACTION_OPEN,
        folder ? "Allow" : "Attach", "Cancel");
    gtk_file_chooser_set_select_multiple(GTK_FILE_CHOOSER(dialog), !folder);
    g_autoptr(FlValue) files = fl_value_new_list();
    if (gtk_native_dialog_run(GTK_NATIVE_DIALOG(dialog)) ==
        GTK_RESPONSE_ACCEPT) {
      GSList* names =
          gtk_file_chooser_get_filenames(GTK_FILE_CHOOSER(dialog));
      for (GSList* n = names; n != nullptr; n = n->next) {
        fl_value_append_take(files, fl_value_new_string((const gchar*)n->data));
      }
      g_slist_free_full(names, g_free);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(files));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void create_assistant(MyApplication* self) {
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(self)));
  self->window = window;
  forge_add_titlebar(window, "Striker");
  gtk_window_set_icon_name(window, "org.forgeos.striker");
  gtk_window_set_default_size(window, 1040, 720);
  gtk_widget_set_size_request(GTK_WIDGET(window), 640, 440);
  GdkVisual* visual = gdk_screen_get_rgba_visual(gtk_window_get_screen(window));
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(window), visual);
  gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  char* arguments[] = {const_cast<char*>("--assistant"), nullptr};
  fl_dart_project_set_dart_entrypoint_arguments(project, arguments);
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
      "forge/assistant", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, choose_cb, self,
                                            nullptr);
  gtk_drag_dest_set(GTK_WIDGET(view), GTK_DEST_DEFAULT_ALL, nullptr, 0,
                    GDK_ACTION_COPY);
  gtk_drag_dest_add_uri_targets(GTK_WIDGET(view));
  g_signal_connect(view, "drag-data-received", G_CALLBACK(drop_cb), self);
  gtk_widget_grab_focus(GTK_WIDGET(view));
}

#ifdef HAVE_LAYER_SHELL
// The panel asks for the keyboard outright only to be typed into as it opens.
// Once it has it, on demand: a click on a window gives that window the
// keyboard, a click on the panel takes it back. Held for good, nothing else
// could be typed into while the panel is open.
static gboolean focused_cb(GtkWidget* window, GdkEventFocus*, gpointer) {
  if (gtk_layer_get_keyboard_mode(GTK_WINDOW(window)) ==
      GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE) {
    gtk_layer_set_keyboard_mode(GTK_WINDOW(window),
                                GTK_LAYER_SHELL_KEYBOARD_MODE_ON_DEMAND);
  }
  return FALSE;
}
#endif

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
    g_signal_connect(window, "focus-in-event", G_CALLBACK(focused_cb), nullptr);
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
  if (self->assistant) {
    // Closed by the window's own button, it is gone; started again, shown.
    if (self->window != nullptr) {
      gtk_window_present(self->window);
    } else {
      create_assistant(self);
    }
    return;
  }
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

MyApplication* my_application_new(gboolean assistant) {
  const char* id =
      assistant ? APPLICATION_ID ".assistant" : APPLICATION_ID;
  g_set_prgname(id);
  MyApplication* self = MY_APPLICATION(g_object_new(
      my_application_get_type(), "application-id", id, nullptr));
  self->assistant = assistant;
  return self;
}
