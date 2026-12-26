/* Forge Terminal: the desktop theme (theme.json), the terminal's own
 * settings (terminal.json) and the colour palette made from them. No
 * widgets here, so the tests can run without a display. */
#pragma once

#include <gdk/gdk.h>
#include <glib.h>

typedef struct {
    gboolean dark;
    GdkRGBA accent;
    int opacity; /* percent, 0-100 */
    gboolean classic; /* terminalPalette "classic": the fixed sets, not the accent's */
} ForgeTheme;

typedef struct {
    GdkRGBA bg, fg, cursor, cursor_fg, selection;
    GdkRGBA ansi[16];
} ForgePalette;

typedef struct {
    double font_size;
    int scrollback;
    char *font; /* family override, or NULL for fontconfig's monospace */
    int padding; /* px around the text */
    gboolean fetch_on_start; /* run forge-fetch in new tabs */
    char *look; /* optional: "meniscus" or NULL for default Forge look */
} ForgeSettings;

#define FORGE_DEFAULT_ACCENT "#7F8EF5"
#define FORGE_DEFAULT_OPACITY 64
#define FORGE_DEFAULT_FONT_SIZE 11.0
#define FORGE_DEFAULT_SCROLLBACK 10000
#define FORGE_DEFAULT_PADDING 10

void forge_theme_defaults(ForgeTheme *theme);
/* Missing or invalid keys keep their defaults; only broken JSON fails. */
gboolean forge_theme_parse(const char *json, ForgeTheme *theme, GError **error);
/* A missing or unreadable file gives the defaults and returns FALSE. */
gboolean forge_theme_load(const char *path, ForgeTheme *theme);
void forge_palette_for(const ForgeTheme *theme, ForgePalette *palette);
/* The 16 ANSI colours, background and foreground made from the accent
 * (docs/terminal-palette.md; the same in forge-theme-sync and Forge Code). */
void forge_ansi_for(const GdkRGBA *accent, gboolean dark, GdkRGBA *bg, GdkRGBA *fg, GdkRGBA ansi[16]);

void forge_settings_defaults(ForgeSettings *s);
gboolean forge_settings_parse(const char *json, ForgeSettings *s, GError **error);
gboolean forge_settings_load(const char *path, ForgeSettings *s);
char *forge_settings_to_json(const ForgeSettings *s);
void forge_settings_clear(ForgeSettings *s);

char *forge_config_path(const char *name);
