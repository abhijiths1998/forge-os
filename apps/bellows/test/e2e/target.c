// The window typed into: a text view whose contents are written to a file as
// they change. target APP_ID FILE
#include <gtk/gtk.h>

static void changed(GtkTextBuffer* buffer, const char* path) {
  GtkTextIter from, to;
  gtk_text_buffer_get_bounds(buffer, &from, &to);
  g_autofree char* text = gtk_text_buffer_get_text(buffer, &from, &to, FALSE);
  g_file_set_contents(path, text, -1, NULL);
}

int main(int argc, char** argv) {
  g_set_prgname(argv[1]);
  gtk_init(&argc, &argv);
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_window_set_title(GTK_WINDOW(window), argv[1]);
  gtk_window_set_default_size(GTK_WINDOW(window), 760, 420);
  GtkWidget* view = gtk_text_view_new();
  gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(view), GTK_WRAP_WORD_CHAR);
  gtk_text_view_set_left_margin(GTK_TEXT_VIEW(view), 18);
  gtk_text_view_set_top_margin(GTK_TEXT_VIEW(view), 18);
  g_signal_connect(gtk_text_view_get_buffer(GTK_TEXT_VIEW(view)), "changed",
                   G_CALLBACK(changed), argv[2]);
  g_signal_connect(window, "destroy", gtk_main_quit, NULL);
  gtk_container_add(GTK_CONTAINER(window), view);
  gtk_widget_show_all(window);
  gtk_main();
  return 0;
}
