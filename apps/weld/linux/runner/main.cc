#include <unistd.h>

#include <climits>
#include <cstdio>
#include <cstring>

#include "my_application.h"

// `weld status|send|ring|clipboard` is the command-line program beside this
// one: no window, no engine, and it works without a display.
int main(int argc, char** argv) {
  const char* verbs[] = {"status", "send", "ring", "clipboard", "help", "--help"};
  for (const char* verb : verbs) {
    if (argc < 2 || strcmp(argv[1], verb) != 0) continue;
    char self[PATH_MAX];
    const ssize_t n = readlink("/proc/self/exe", self, sizeof(self) - 1);
    if (n > 0) {
      self[n] = '\0';
      g_autofree gchar* dir = g_path_get_dirname(self);
      g_autofree gchar* cli = g_build_filename(dir, "weld-cli", nullptr);
      execv(cli, argv);
    }
    fprintf(stderr, "weld: the command-line program (weld-cli) is missing\n");
    return 1;
  }
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
