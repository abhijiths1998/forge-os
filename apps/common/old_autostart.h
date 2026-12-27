// A user turns an app's autostart off with a file of the same name in
// ~/.config/autostart. One written under the app's name before Forge OS 2.0
// still counts, until there is one under the new name.
#pragma once

#include <glib.h>

static gboolean forge_autostart_was_off(const char* old_file, const char* new_file) {
  g_autofree gchar* now = g_build_filename(g_get_user_config_dir(), "autostart", new_file, nullptr);
  if (g_file_test(now, G_FILE_TEST_EXISTS)) return FALSE;
  g_autofree gchar* old = g_build_filename(g_get_user_config_dir(), "autostart", old_file, nullptr);
  g_autoptr(GKeyFile) entry = g_key_file_new();
  return g_key_file_load_from_file(entry, old, G_KEY_FILE_NONE, nullptr) &&
         g_key_file_get_boolean(entry, "Desktop Entry", "Hidden", nullptr);
}
