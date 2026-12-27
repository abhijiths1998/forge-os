/* Meniscus: the glass desk widget, its palette and its private font. */
#pragma once

#include <gdk/gdk.h>
#include <gtk/gtk.h>
#include <pango/pango.h>

#include "theme.h"

G_BEGIN_DECLS

#define MENISCUS_TYPE_DESK (meniscus_desk_get_type())
G_DECLARE_FINAL_TYPE(MeniscusDesk, meniscus_desk, MENISCUS, DESK, GtkWidget)

GtkWidget *meniscus_desk_new(void);
void meniscus_desk_set_content(MeniscusDesk *desk, GtkWidget *child);
GtkWidget *meniscus_desk_get_header_start(MeniscusDesk *desk);
GtkWidget *meniscus_desk_get_header_end(MeniscusDesk *desk);
void meniscus_desk_set_where(MeniscusDesk *desk, const char *folder);
/* What the pill says beside the clock: the folder's git branch (folder: an
 * absolute local path, or NULL for none or a remote one), the active
 * terminal's size and, outside a repository, the number of tabs. */
void meniscus_desk_set_info(MeniscusDesk *desk, const char *folder, int columns, int rows, int tabs);
/* The branch (or short hash) checked out around folder, or NULL; head_path,
 * if given, gets the HEAD file that was looked at. */
char *meniscus_git_branch(const char *folder, char **head_path);
void meniscus_desk_ripple(MeniscusDesk *desk, double x, double y, double amp);
void meniscus_desk_poke(MeniscusDesk *desk);
const char *meniscus_desk_get_theme(MeniscusDesk *desk);
gboolean meniscus_desk_set_theme(MeniscusDesk *desk, const char *name);
/* signal "theme-changed": void callback(MeniscusDesk *, const char *name, gpointer) */

void meniscus_load_font(void);
PangoFontDescription *meniscus_font_description(void);
void meniscus_theme_palette(const char *name, ForgePalette *out);
void meniscus_theme_raw_palette(const char *name, float out[4][3]);
void meniscus_set_forge_accent(const GdkRGBA *accent);
void meniscus_desk_refresh_forge_accent(MeniscusDesk *desk);

G_END_DECLS
