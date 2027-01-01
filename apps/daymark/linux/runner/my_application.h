#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication, my_application, MY, APPLICATION,
                     GtkApplication)

// Runs the app with its window (or, `hidden`, without showing it) until it
// ends. TRUE if it ended to go and wait (main.cc). Found by dlsym.
extern "C" __attribute__((visibility("default"))) gboolean daymark_run(
    gboolean hidden);

#endif  // FLUTTER_MY_APPLICATION_H_
