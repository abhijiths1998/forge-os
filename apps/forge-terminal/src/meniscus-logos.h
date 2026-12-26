/* Meniscus logos: exact C port of the five lit 960x960 logos from
 * docs/design/still-water/meniscus/meniscus.html. */
#pragma once

#include <glib.h>

G_BEGIN_DECLS

#define MENISCUS_LOGO_COUNT 5
extern const char *const meniscus_logo_names[MENISCUS_LOGO_COUNT];

gboolean meniscus_logo_is_valid(const char *name);
/* Computes (and caches) the 960x960 brightness field for `name` and writes a
 * downscaled `size x size` straight RGBA8 image coloured with `palette` (c0..c3,
 * 0..1). Returns FALSE if `name` is unknown or `size <= 0`. */
gboolean meniscus_logo_render_rgba(const char *name, int size,
                                   const float palette[4][3],
                                   guint8 *out_rgba);

G_END_DECLS
