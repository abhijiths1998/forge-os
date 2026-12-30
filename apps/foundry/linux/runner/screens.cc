// The second window of a slide show: another view of the same app, on the
// other screen. "foundry/screens": count, open (answers with the view's
// number), swap, close; it says "lost" when a screen or that window goes.
#include "screens.h"

#include <cstring>

struct Screens {
  GtkWindow* main;
  FlView* view;
  GtkWindow* second;
  FlMethodChannel* channel;
  int second_monitor;
};

// The screen [window] is on, as a number; 0 if it cannot be told.
static int monitor_of(GtkWindow* window) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkWindow* surface = gtk_widget_get_window(GTK_WIDGET(window));
  if (surface == nullptr) return 0;
  GdkMonitor* on = gdk_display_get_monitor_at_window(display, surface);
  for (int i = 0; i < gdk_display_get_n_monitors(display); i++) {
    if (gdk_display_get_monitor(display, i) == on) return i;
  }
  return 0;
}

static void fill(GtkWindow* window, int monitor) {
  gtk_window_fullscreen_on_monitor(window, gtk_window_get_screen(window),
                                   monitor);
}

static void lost(Screens* s) {
  if (s->second != nullptr) {
    fl_method_channel_invoke_method(s->channel, "lost", nullptr, nullptr,
                                    nullptr, nullptr);
  }
}

static gboolean second_closed(GtkWidget*, GdkEvent*, gpointer data) {
  lost(static_cast<Screens*>(data));
  return TRUE;
}

static void monitor_removed(GdkDisplay*, GdkMonitor*, gpointer data) {
  lost(static_cast<Screens*>(data));
}

static void close_second(Screens* s) {
  if (s->second == nullptr) return;
  gtk_widget_destroy(GTK_WIDGET(s->second));
  s->second = nullptr;
}

static void method_cb(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  Screens* s = static_cast<Screens*>(data);
  const gchar* name = fl_method_call_get_name(call);
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(s->main));
  int monitors = gdk_display_get_n_monitors(display);
  g_autoptr(FlMethodResponse) response = nullptr;
  g_autoptr(FlValue) result = nullptr;
  if (strcmp(name, "count") == 0) {
    result = fl_value_new_int(monitors);
  } else if (strcmp(name, "open") == 0 && monitors > 1) {
    close_second(s);
    int here = monitor_of(s->main);
    s->second_monitor = here == 0 ? 1 : 0;
    s->second = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
    gtk_window_set_title(s->second, "Slide show");
    gtk_window_set_decorated(s->second, FALSE);
    gtk_window_set_icon_name(s->second, "org.forgeos.foundry");
    gtk_application_add_window(gtk_window_get_application(s->main), s->second);
    FlView* view = fl_view_new_for_engine(fl_view_get_engine(s->view));
    gtk_widget_show(GTK_WIDGET(view));
    gtk_container_add(GTK_CONTAINER(s->second), GTK_WIDGET(view));
    g_signal_connect(s->second, "delete-event", G_CALLBACK(second_closed), s);
    fill(s->main, here);
    fill(s->second, s->second_monitor);
    gtk_widget_show(GTK_WIDGET(s->second));
    result = fl_value_new_int(fl_view_get_id(view));
  } else if (strcmp(name, "swap") == 0 && s->second != nullptr && monitors > 1) {
    int was = s->second_monitor;
    s->second_monitor = was == 0 ? 1 : 0;
    fill(s->second, s->second_monitor);
    fill(s->main, was);
    gtk_window_present(s->main);
  } else if (strcmp(name, "close") == 0) {
    close_second(s);
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  if (response == nullptr) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  }
  fl_method_call_respond(call, response, nullptr);
}

void screens_channel(GtkWindow* window, FlView* view) {
  Screens* s = g_new0(Screens, 1);
  s->main = window;
  s->view = view;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  s->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "foundry/screens", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(s->channel, method_cb, s, nullptr);
  // For as long as the app runs.
  g_signal_connect(gtk_widget_get_display(GTK_WIDGET(window)),
                   "monitor-removed", G_CALLBACK(monitor_removed), s);
}
