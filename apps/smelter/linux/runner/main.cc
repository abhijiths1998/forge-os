#include <glib.h>
#include <unistd.h>

#include <cstdio>
#include <cstring>

#include "my_application.h"

int main(int argc, char** argv) {
  // The commands without a window are the Dart program beside this one.
  const char* commands[] = {"list", "remove", "inspect", "help", "--help"};
  for (const char* command : commands) {
    if (argc < 2 || strcmp(argv[1], command) != 0) continue;
    g_autofree gchar* self = g_file_read_link("/proc/self/exe", nullptr);
    g_autofree gchar* dir = g_path_get_dirname(self);
    g_autofree gchar* cli = g_build_filename(dir, "smelter-cli", nullptr);
    execv(cli, argv);
    perror(cli);
    return 1;
  }
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
