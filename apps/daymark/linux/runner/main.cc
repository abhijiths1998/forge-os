// Daymark's one program, in two states:
//   the app      the window and its Flutter engine (lib/libdaymark_ui.so,
//                loaded only then: my_application.cc)
//   waiting      no window, no Flutter, no GTK: it sleeps until a reminder or
//                a fetch is due (waiting.cc)
// Each becomes the other by running the program afresh, which is the only way
// to give an engine's memory back.
//
//   daymark               opens (or shows) the window
//   daymark --background  waits (autostart at login)
//   daymark --wait        the same, after the app (even if autostart is off)
//   daymark --hidden      the app with no window, for what is due
//
// Only one runs per session. A lock file, kept open from one state into the
// next, says so: the bus name is briefly free while the program is replaced.
#include <gio/gio.h>

#include <dlfcn.h>

#include "../../../common/old_autostart.h"
#include "waiting.h"

int main(int argc, char** argv) {
  gboolean background = FALSE, wait = FALSE, hidden = FALSE;
  const GOptionEntry entries[] = {
      {"background", 0, 0, G_OPTION_ARG_NONE, &background,
       "Wait with no window, for reminders", nullptr},
      {"wait", 0, G_OPTION_FLAG_HIDDEN, G_OPTION_ARG_NONE, &wait, nullptr,
       nullptr},
      {"hidden", 0, G_OPTION_FLAG_HIDDEN, G_OPTION_ARG_NONE, &hidden, nullptr,
       nullptr},
      {nullptr}};
  g_autoptr(GOptionContext) options = g_option_context_new(nullptr);
  g_option_context_add_main_entries(options, entries, nullptr);
  g_autoptr(GError) error = nullptr;
  if (!g_option_context_parse(options, &argc, &argv, &error)) {
    g_printerr("%s\n", error->message);
    return 1;
  }
  if (background && forge_autostart_was_off(
                        "org.forgeos.calendar-autostart.desktop",
                        "org.forgeos.daymark-autostart.desktop")) {
    return 0;
  }

  const gboolean unasked = background || wait || hidden;
  int lock = daymark_lock();
  if (lock < 0) {
    // One is running already: ask it for the window, and nothing else.
    if (unasked || daymark_show_running(&lock)) return 0;
    if (lock < 0) return 1;
  }
  if (background || wait) return daymark_wait(lock);

  void* ui = dlopen("libdaymark_ui.so", RTLD_NOW | RTLD_GLOBAL);
  auto run = ui == nullptr
                 ? nullptr
                 : reinterpret_cast<gboolean (*)(gboolean)>(
                       dlsym(ui, "daymark_run"));
  if (run == nullptr) {
    g_printerr("daymark: %s\n", dlerror());
    return 1;
  }
  // True: the window has been closed long enough, wait from here.
  if (run(hidden)) return daymark_become(lock, "--wait");
  return 0;
}
