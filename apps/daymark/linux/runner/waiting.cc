// Daymark with its window closed: a timer for the moment the app wrote down
// (lib/wake.dart), and watches on what could change it. Only GLib and GIO; a
// few MB where the app is well over a hundred.
//
// The app is started again, hidden unless someone asked for the window:
//   - at the written moment (a timer on the wall clock, so it is right after
//     suspend; setting the clock wakes it too), and at least daily
//   - when a calendar file or the time zone changes
//   - at once, if there is no written moment
#include "waiting.h"

#include <gio/gio.h>
#include <glib-unix.h>

#include <fcntl.h>
#include <linux/close_range.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/timerfd.h>
#include <sys/un.h>
#include <unistd.h>

#include <cerrno>
#include <cstring>

namespace {

constexpr const char* kLockEnv = "DAYMARK_LOCK_FD";
constexpr gint64 kDayMs = 24 * 60 * 60 * 1000;

// One per session bus, as the name on it is.
gchar* lock_path() {
  const gchar* bus = g_getenv("DBUS_SESSION_BUS_ADDRESS");
  g_autofree gchar* name =
      g_strdup_printf("daymark-%08x.lock", g_str_hash(bus ? bus : ""));
  return g_build_filename(g_get_user_runtime_dir(), name, nullptr);
}

struct Waiting {
  GMainLoop* loop;
  gboolean show;  // someone asked for the window
  gboolean gone;  // the session ended
  guint soon;
};

void wake(Waiting* w) { g_main_loop_quit(w->loop); }

gboolean soon_cb(gpointer data) {
  Waiting* w = static_cast<Waiting*>(data);
  w->soon = 0;
  wake(w);
  return G_SOURCE_REMOVE;
}

// A file is often written in several steps: let them finish.
void wake_soon(Waiting* w) {
  if (w->soon == 0) w->soon = g_timeout_add(1000, soon_cb, w);
}

bool is_calendar(GFile* file) {
  if (file == nullptr) return false;
  g_autofree gchar* name = g_file_get_basename(file);
  return g_str_has_suffix(name, ".ics") || g_str_has_suffix(name, ".json");
}

void calendar_changed(GFileMonitor*, GFile* file, GFile* other,
                      GFileMonitorEvent, gpointer data) {
  if (is_calendar(file) || is_calendar(other)) {
    wake_soon(static_cast<Waiting*>(data));
  }
}

void zone_changed(GFileMonitor*, GFile*, GFile*, GFileMonitorEvent,
                  gpointer data) {
  wake_soon(static_cast<Waiting*>(data));
}

gboolean timer_cb(gint fd, GIOCondition, gpointer data) {
  guint64 times;
  // Expired, or (ECANCELED) the clock was set.
  if (read(fd, &times, sizeof times) < 0 && errno == EAGAIN) {
    return G_SOURCE_CONTINUE;
  }
  wake(static_cast<Waiting*>(data));
  return G_SOURCE_REMOVE;
}

// Nothing else here knows the session is over: a connection to the compositor
// that says nothing does.
gboolean session_cb(gint fd, GIOCondition, gpointer data) {
  char byte;
  if (recv(fd, &byte, 1, MSG_DONTWAIT) < 0 && errno == EAGAIN) {
    return G_SOURCE_CONTINUE;
  }
  Waiting* w = static_cast<Waiting*>(data);
  w->gone = TRUE;
  wake(w);
  return G_SOURCE_REMOVE;
}

void watch_session(Waiting* w) {
  const gchar* display = g_getenv("WAYLAND_DISPLAY");
  if (display == nullptr) return;
  g_autofree gchar* path =
      g_path_is_absolute(display)
          ? g_strdup(display)
          : g_build_filename(g_get_user_runtime_dir(), display, nullptr);
  sockaddr_un address = {};
  address.sun_family = AF_UNIX;
  if (strlen(path) >= sizeof address.sun_path) return;
  strcpy(address.sun_path, path);
  int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (fd < 0) return;
  if (connect(fd, reinterpret_cast<sockaddr*>(&address), sizeof address) != 0) {
    close(fd);
    return;
  }
  g_unix_fd_add(fd, static_cast<GIOCondition>(G_IO_IN | G_IO_HUP | G_IO_ERR),
                session_cb, w);
}

// Nanoseconds since 1970.
gint64 nanoseconds(const struct timespec& t) {
  return static_cast<gint64>(t.tv_sec) * 1000000000 + t.tv_nsec;
}

// Whether `path` changed after `since` and not after `now`: for changes made
// while nothing watched. A time in the future (the clock was ahead when it was
// written) says nothing, and would start the app again every minute until the
// clock got there; the daily wake reads such a file.
bool newer(const gchar* path, gint64 since, gint64 now) {
  struct stat s;
  if (lstat(path, &s) != 0) return false;
  const gint64 changed = nanoseconds(s.st_mtim);
  return changed > since && changed <= now;
}

bool changed_since(const gchar* dir, const struct timespec& written) {
  struct timespec clock;
  clock_gettime(CLOCK_REALTIME, &clock);
  const gint64 now = nanoseconds(clock);
  // A state file from the future is as good as written now.
  const gint64 since = MIN(nanoseconds(written), now);
  if (newer("/etc/localtime", since, now) || newer(dir, since, now)) {
    return true;
  }
  g_autoptr(GDir) entries = g_dir_open(dir, 0, nullptr);
  if (entries == nullptr) return false;
  while (const gchar* name = g_dir_read_name(entries)) {
    if (!g_str_has_suffix(name, ".ics") && !g_str_has_suffix(name, ".json")) {
      continue;
    }
    g_autofree gchar* path = g_build_filename(dir, name, nullptr);
    if (newer(path, since, now)) return true;
  }
  return false;
}

// The moment to wake (ms since 1970), or 0 to run the app now.
gint64 wake_at(const gchar* calendars) {
  g_autofree gchar* path =
      g_build_filename(g_get_user_data_dir(), "daymark", "wake", nullptr);
  struct stat state;
  g_autoptr(GKeyFile) file = g_key_file_new();
  if (stat(path, &state) != 0 ||
      !g_key_file_load_from_file(file, path, G_KEY_FILE_NONE, nullptr)) {
    return 0;
  }
  g_autoptr(GError) error = nullptr;
  const gint64 next = g_key_file_get_int64(file, "wake", "next", &error);
  if (error != nullptr || changed_since(calendars, state.st_mtim)) return 0;
  const gint64 now = g_get_real_time() / 1000;
  if (next == 0) return now + kDayMs;
  if (next <= now) return 0;
  return MIN(next, now + kDayMs);
}

// A GApplication with the app's name, so that other starts reach it.
struct DaymarkWaiting {
  GApplication parent_instance;
};
struct DaymarkWaitingClass {
  GApplicationClass parent_class;
};
G_DEFINE_TYPE(DaymarkWaiting, daymark_waiting, G_TYPE_APPLICATION)

// Passes the asker's right to come to the front on to the app.
void before_emit(GApplication*, GVariant* platform) {
  const gchar* value;
  if (g_variant_lookup(platform, "activation-token", "&s", &value)) {
    g_setenv("XDG_ACTIVATION_TOKEN", value, TRUE);
  }
  if (g_variant_lookup(platform, "desktop-startup-id", "&s", &value)) {
    g_setenv("DESKTOP_STARTUP_ID", value, TRUE);
  }
}

void daymark_waiting_class_init(DaymarkWaitingClass* klass) {
  G_APPLICATION_CLASS(klass)->before_emit = before_emit;
}
void daymark_waiting_init(DaymarkWaiting*) {}

void activate_cb(GApplication*, gpointer data) {
  Waiting* w = static_cast<Waiting*>(data);
  w->show = TRUE;
  g_idle_add(soon_cb, w);  // after the reply has been queued
}

}  // namespace

int daymark_lock() {
  g_autofree gchar* path = lock_path();
  // Handed on by the program this one replaced.
  if (const gchar* passed = g_getenv(kLockEnv)) {
    const int fd = static_cast<int>(g_ascii_strtoll(passed, nullptr, 10));
    g_unsetenv(kLockEnv);
    struct stat held, named;
    if (fd > 2 && fstat(fd, &held) == 0 && stat(path, &named) == 0 &&
        held.st_ino == named.st_ino && held.st_dev == named.st_dev) {
      fcntl(fd, F_SETFD, FD_CLOEXEC);
      return fd;
    }
  }
  const int fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (fd < 0) return -1;
  if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
    close(fd);
    return -1;
  }
  return fd;
}

bool daymark_show_running(int* lock) {
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
  if (bus == nullptr) return false;
  // It may be starting, or changing over: try for a while.
  for (int i = 0; i < 300; i++) {
    GVariantBuilder platform;
    g_variant_builder_init(&platform, G_VARIANT_TYPE_VARDICT);
    if (const gchar* token = g_getenv("XDG_ACTIVATION_TOKEN")) {
      g_variant_builder_add(&platform, "{sv}", "activation-token",
                            g_variant_new_string(token));
    }
    if (const gchar* id = g_getenv("DESKTOP_STARTUP_ID")) {
      g_variant_builder_add(&platform, "{sv}", "desktop-startup-id",
                            g_variant_new_string(id));
    }
    g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
        bus, APPLICATION_ID, "/org/forgeos/daymark",
        "org.freedesktop.Application", "Activate",
        g_variant_new("(a{sv})", &platform), nullptr,
        G_DBUS_CALL_FLAGS_NO_AUTO_START, 10000, nullptr, nullptr);
    if (reply != nullptr) return true;
    g_usleep(100 * 1000);
    *lock = daymark_lock();
    if (*lock >= 0) return false;
  }
  return false;
}

int daymark_become(int lock, const char* flag) {
  g_autofree gchar* self = g_file_read_link("/proc/self/exe", nullptr);
  if (self == nullptr) return 1;
  // An update replaced the file: run the new one.
  if (g_str_has_suffix(self, " (deleted)")) {
    self[strlen(self) - strlen(" (deleted)")] = '\0';
  }
  // Nothing of the engine's stays open but the lock.
  close_range(3, ~0U, CLOSE_RANGE_CLOEXEC);
  fcntl(lock, F_SETFD, 0);
  g_autofree gchar* number = g_strdup_printf("%d", lock);
  g_setenv(kLockEnv, number, TRUE);
  char* argv[] = {self, const_cast<char*>(flag), nullptr};
  execv(self, argv);
  g_printerr("daymark: %s\n", g_strerror(errno));
  return 1;
}

int daymark_wait(int lock) {
  g_set_prgname(APPLICATION_ID);
  Waiting w = {g_main_loop_new(nullptr, FALSE), FALSE, FALSE, 0};
  g_autoptr(GApplication) app = G_APPLICATION(
      g_object_new(daymark_waiting_get_type(), "application-id",
                   APPLICATION_ID, nullptr));
  g_signal_connect(app, "activate", G_CALLBACK(activate_cb), &w);
  g_autoptr(GError) error = nullptr;
  if (!g_application_register(app, nullptr, &error)) {
    g_printerr("daymark: %s\n", error->message);
    return 1;
  }
  if (g_application_get_is_remote(app)) return 0;  // an older one is running

  // Watch first, then look: nothing is missed between.
  g_autofree gchar* calendars = g_build_filename(
      g_get_user_data_dir(), "forgeos", "calendar", nullptr);
  g_autoptr(GFile) calendar_dir = g_file_new_for_path(calendars);
  g_autoptr(GFile) zone = g_file_new_for_path("/etc/localtime");
  g_autoptr(GFileMonitor) calendar_monitor = g_file_monitor_directory(
      calendar_dir, G_FILE_MONITOR_WATCH_MOVES, nullptr, nullptr);
  g_autoptr(GFileMonitor) zone_monitor =
      g_file_monitor_file(zone, G_FILE_MONITOR_NONE, nullptr, nullptr);
  if (calendar_monitor != nullptr) {
    g_signal_connect(calendar_monitor, "changed", G_CALLBACK(calendar_changed),
                     &w);
  }
  if (zone_monitor != nullptr) {
    g_signal_connect(zone_monitor, "changed", G_CALLBACK(zone_changed), &w);
  }

  const gint64 at = wake_at(calendars);
  if (at != 0) {
    const int timer = timerfd_create(CLOCK_REALTIME, TFD_CLOEXEC | TFD_NONBLOCK);
    itimerspec when = {};
    when.it_value.tv_sec = at / 1000;
    when.it_value.tv_nsec = (at % 1000) * 1000000;
    if (timer >= 0 &&
        timerfd_settime(timer, TFD_TIMER_ABSTIME | TFD_TIMER_CANCEL_ON_SET,
                        &when, nullptr) == 0) {
      g_unix_fd_add(timer, G_IO_IN, timer_cb, &w);
      watch_session(&w);
      g_main_loop_run(w.loop);
    }
  }
  if (w.gone) return 0;
  // The answer to whoever asked for the window must be on its way.
  if (GDBusConnection* bus = g_application_get_dbus_connection(app)) {
    g_dbus_connection_flush_sync(bus, nullptr, nullptr);
  }
  return daymark_become(lock, w.show ? nullptr : "--hidden");
}
