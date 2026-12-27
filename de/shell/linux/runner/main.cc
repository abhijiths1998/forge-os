#include <sys/prctl.h>

#include "my_application.h"

int main(int argc, char** argv) {
  // A restart goes through /proc/self/exe, which would leave the process
  // named "exe".
  prctl(PR_SET_NAME, "hearth-shell");
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
