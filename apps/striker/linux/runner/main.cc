#include "my_application.h"

#include <cstring>

int main(int argc, char** argv) {
  gboolean assistant = argc > 1 && std::strcmp(argv[1], "--assistant") == 0;
  g_autoptr(MyApplication) app = my_application_new(assistant);
  // --assistant is ours: GApplication would refuse it.
  return g_application_run(G_APPLICATION(app), 1, argv);
}
