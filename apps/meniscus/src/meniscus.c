/* Meniscus: a frameless liquid glass terminal shell over the desktop's live
 * blurred/bent backdrop. Renders a real SDF optical meniscus bezel (curved
 * Fresnel rim, prismatic chromatic dispersion, inner refraction trough,
 * caustic bounce, glossy wet dome sheen, and matching 3D glass pill bar) with
 * a crystal-clear center so the desktop shows through instead of matte frost.
 * Rebuilt only on resize, scale, or theme change (0 idle frames). */
#include "meniscus.h"
#include "meniscus-gl.h"

#include <cairo.h>
#include <json-glib/json-glib.h>
#include <math.h>
#include <pango/pangocairo.h>
#include <stdio.h>
#include <string.h>

#ifndef MENISCUS_DATADIR
#define MENISCUS_DATADIR ""
#endif

#define FONT_FILE "MartianMono.ttf"

/* ---- private font -------------------------------------------------------- */

static gboolean font_loaded = FALSE;
static gboolean font_tried = FALSE;

void meniscus_load_font(void)
{
    if (font_tried)
        return;
    font_tried = TRUE;

    const char *dir = g_getenv("MENISCUS_DATADIR");
    if (!dir || !*dir)
        dir = MENISCUS_DATADIR;
    g_autofree char *path = g_build_filename(dir, "fonts", FONT_FILE, NULL);
    if (!g_file_test(path, G_FILE_TEST_IS_REGULAR)) {
        g_warning("meniscus: font %s not found; using monospace", path);
        return;
    }
    PangoFontMap *map = pango_cairo_font_map_get_default();
    GError *err = NULL;
    if (!map || !pango_font_map_add_font_file(map, path, &err)) {
        g_warning("meniscus: could not load %s: %s; using monospace",
                  path, err ? err->message : "unknown error");
        g_clear_error(&err);
        return;
    }
    font_loaded = TRUE;
}

PangoFontDescription *meniscus_font_description(void)
{
    PangoFontDescription *fd = pango_font_description_new();
    pango_font_description_set_family(fd, font_loaded ? "Martian Mono" : "monospace");
    pango_font_description_set_absolute_size(fd, 13.0 * PANGO_SCALE);
    if (font_loaded)
        pango_font_description_set_variations(fd, "wdth=87.5");
    return fd;
}

/* ---- theme palette ------------------------------------------------------- */

typedef struct { double h, s, l; } Hsl;
typedef struct { double r, g, b; } Rgb;

static Rgb rgb_hex(const char *h)
{
    unsigned int r = 0, g = 0, b = 0;
    if (h && h[0] == '#' && strlen(h) == 7)
        sscanf(h + 1, "%02x%02x%02x", &r, &g, &b);
    return (Rgb){ r / 255.0, g / 255.0, b / 255.0 };
}

static void rgb_to_hex(Rgb c, char out[8])
{
    int r = (int)CLAMP(floor(c.r * 255.0 + 0.5), 0, 255);
    int g = (int)CLAMP(floor(c.g * 255.0 + 0.5), 0, 255);
    int b = (int)CLAMP(floor(c.b * 255.0 + 0.5), 0, 255);
    g_snprintf(out, 8, "#%02x%02x%02x", r, g, b);
}

static double chan(double p, double q, double t)
{
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1.0 / 6) return p + (q - p) * 6 * t;
    if (t < 1.0 / 2) return q;
    if (t < 2.0 / 3) return p + (q - p) * (2.0 / 3 - t) * 6;
    return p;
}

static Rgb hsl(double h, double s, double l)
{
    s /= 100; l /= 100;
    if (s == 0)
        return (Rgb){ l, l, l };
    double q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q, k = h / 360;
    return (Rgb){ chan(p, q, k + 1.0 / 3), chan(p, q, k), chan(p, q, k - 1.0 / 3) };
}

static double hue_of(Rgb c)
{
    double hi = MAX(c.r, MAX(c.g, c.b)), lo = MIN(c.r, MIN(c.g, c.b));
    if (hi == lo)
        return 0;
    double d = hi - lo;
    if (hi == c.r) return fmod((c.g - c.b) / d + (c.g < c.b ? 6 : 0), 6) * 60;
    if (hi == c.g) return ((c.b - c.r) / d + 2) * 60;
    return ((c.r - c.g) / d + 4) * 60;
}

/* Sixth theme: "forge", derived from the desktop's accent colour. */
static char forge_hex[4][8] = { "#0e1226", "#7f8ef5", "#c3b7ee", "#f0f2ff" };
static MeniscusTheme forge_theme_entry = {
    "forge",
    { forge_hex[0], forge_hex[1], forge_hex[2], forge_hex[3] }
};

void meniscus_set_forge_accent(const GdkRGBA *accent)
{
    if (!accent)
        return;
    Rgb acc = { accent->red, accent->green, accent->blue };
    double h = hue_of(acc);
    double hi = MAX(acc.r, MAX(acc.g, acc.b)), lo = MIN(acc.r, MIN(acc.g, acc.b));
    double l = (hi + lo) * 0.5;
    double s = (hi == lo) ? 0.0 : ((l > 0.5 ? (hi - lo) / (2.0 - hi - lo) : (hi - lo) / (hi + lo)) * 100.0);
    double sat = CLAMP(s, 20.0, 90.0);
    rgb_to_hex(hsl(h, MIN(sat, 55.0), 10.0), forge_hex[0]);
    rgb_to_hex(hsl(h, sat, 44.0), forge_hex[1]);
    rgb_to_hex(hsl(fmod(h + 38.0, 360.0), MIN(95.0, sat + 10.0), 66.0), forge_hex[2]);
    rgb_to_hex(hsl(fmod(h + 24.0, 360.0), MIN(60.0, sat * 0.55), 92.0), forge_hex[3]);
}

/* Worst-case glass background for contrast: #26262a. */
#define GLASS_DARK (Rgb){ 0x26 / 255.0, 0x26 / 255.0, 0x2a / 255.0 }

static double lin(double c)
{
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

static double lum(Rgb c)
{
    return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
}

static double contrast(Rgb a, Rgb b)
{
    double la = lum(a), lb = lum(b);
    return (MAX(la, lb) + 0.05) / (MIN(la, lb) + 0.05);
}

static Rgb readable(Hsl c, double target)
{
    for (int i = 0; i < 100 && contrast(hsl(c.h, c.s, c.l), GLASS_DARK) < target; i++)
        c.l = MIN(96, c.l + 1);
    return hsl(c.h, c.s, c.l);
}

static GdkRGBA to_rgba(Rgb c, double alpha)
{
    return (GdkRGBA){ c.r, c.g, c.b, alpha };
}

static const MeniscusTheme *find_theme(const char *name)
{
    if (!name)
        return NULL;
    for (int i = 0; i < (int)G_N_ELEMENTS(meniscus_themes); i++)
        if (!g_strcmp0(meniscus_themes[i].name, name))
            return &meniscus_themes[i];
    if (!g_strcmp0(name, "forge"))
        return &forge_theme_entry;
    return NULL;
}

void meniscus_theme_raw_palette(const char *name, float out[4][3])
{
    const MeniscusTheme *t = find_theme(name);
    if (!t)
        t = &meniscus_themes[0];
    for (int i = 0; i < 4; i++) {
        Rgb c = rgb_hex(t->colours[i]);
        out[i][0] = (float)c.r;
        out[i][1] = (float)c.g;
        out[i][2] = (float)c.b;
    }
}

void meniscus_theme_palette(const char *name, ForgePalette *out)
{
    const MeniscusTheme *t = find_theme(name);
    if (!t)
        t = &meniscus_themes[0];
    Rgb c[4];
    for (int i = 0; i < 4; i++)
        c[i] = rgb_hex(t->colours[i]);

    static const double base_h[8] = { 220, 2, 132, 45, 218, 292, 185, 220 };
    static const double base_s[8] = { 14, 84, 64, 86, 78, 66, 68, 12 };
    static const double base_l[8] = { 50, 62, 58, 64, 66, 68, 62, 88 };
    double hues[2] = { hue_of(c[1]), hue_of(c[2]) };

    for (int i = 0; i < 16; i++) {
        int k = i & 7;
        double h = base_h[k], s = base_s[k], l = base_l[k];
        double shift = (k == 1 || k == 2 || k == 3) ? 10.0 : 22.0;
        double d0 = fabs(fmod(h - hues[0] + 540, 360) - 180);
        double d1 = fabs(fmod(h - hues[1] + 540, 360) - 180);
        double d = MIN(d0, d1) / 180.0;
        double target_h = d0 < d1 ? hues[0] : hues[1];
        double delta = fmod(target_h - h + 540, 360) - 180;
        h = fmod(h + CLAMP(delta, -shift, shift) * (1.0 - 0.6 * d) + 360, 360);
        if (i >= 8)
            l = MIN(93, l + 9);
        double target = i == 8 ? 3.0 : 4.5;
        Rgb v = readable((Hsl){ h, s, l }, target);
        if (i == 11)
            v = c[3];
        out->ansi[i] = to_rgba(v, 1.0);
    }

    out->bg = to_rgba(c[0], 0.0);
    out->fg = to_rgba((Rgb){ 1, 1, 1 }, 1.0);
    out->cursor = to_rgba(c[3], 1.0);
    out->cursor_fg = to_rgba(c[0], 1.0);
    out->selection = to_rgba(c[3], 0.30);
}

/* ---- SDF optical liquid glass renderer (pure math, cached per size) ----- */

static inline double sd_rbox(double px, double py, double hw, double hh, double r)
{
    double qx = fabs(px) - hw + r;
    double qy = fabs(py) - hh + r;
    double ox = qx > 0.0 ? qx : 0.0;
    double oy = qy > 0.0 ? qy : 0.0;
    double inside = fmin(fmax(qx, qy), 0.0);
    return inside + hypot(ox, oy) - r;
}

static inline double smoothstep(double e0, double e1, double x)
{
    double t = (x - e0) / (e1 - e0);
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    return t * t * (3.0 - 2.0 * t);
}

static inline void blend_over(double *dr, double *dg, double *db, double *da,
                              double sr, double sg, double sb, double sa)
{
    if (sa <= 0.0)
        return;
    if (sa > 1.0)
        sa = 1.0;
    double inv = 1.0 - sa;
    *dr = sr * sa + *dr * inv;
    *dg = sg * sa + *dg * inv;
    *db = sb * sa + *db * inv;
    *da = sa + *da * inv;
}

/* Renders a sculpted curved liquid-glass slab (clear optical center, thick
 * curved meniscus bevel, chromatic prismatic edge dispersion from the theme,
 * internal refraction dark trough, opposite caustic bounce, and glossy curved
 * top-edge specular reflection). */
static cairo_surface_t *render_liquid_glass(int lw, int lh, int dpr,
                                            double radius, double bevel_w,
                                            const Rgb pal[4], gboolean is_pill)
{
    if (lw <= 0 || lh <= 0)
        return NULL;
    dpr = MAX(1, dpr);
    int pw = lw * dpr, ph = lh * dpr;
    cairo_surface_t *surf = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, pw, ph);
    cairo_surface_set_device_scale(surf, dpr, dpr);
    unsigned char *data = cairo_image_surface_get_data(surf);
    int stride = cairo_image_surface_get_stride(surf);

    double hw = lw * 0.5, hh = lh * 0.5;
    double r = fmin(radius, fmin(hw, hh));
    double Lx = -0.55, Ly = -0.83;
    double invL = 1.0 / hypot(Lx, Ly);
    Lx *= invL; Ly *= invL;

    /* Prismatic dispersion colours leaning into the active theme's hues. */
    Rgb cool = {
        pal[1].r * 0.72 + 0.28 * 0.45,
        pal[1].g * 0.72 + 0.28 * 0.90,
        pal[1].b * 0.72 + 0.28 * 1.00
    };
    Rgb warm = {
        pal[2].r * 0.72 + 0.28 * 1.00,
        pal[2].g * 0.72 + 0.28 * 0.78,
        pal[2].b * 0.72 + 0.28 * 0.65
    };
    Rgb hi = pal[3];

    double center_tint_a = is_pill ? 0.24 : 0.22;
    double rim_scale = is_pill ? 1.05 : 1.10;

    for (int py = 0; py < ph; py++) {
        double y = (py + 0.5) / dpr;
        double oy = y - hh;
        double ny_dome = oy / fmax(hh, 1.0); /* -1 top .. +1 bottom */
        guint32 *row = (guint32 *)(data + py * stride);

        for (int px = 0; px < pw; px++) {
            double x = (px + 0.5) / dpr;
            double ox = x - hw;
            double d = sd_rbox(ox, oy, hw, hh, r);
            if (d > 1.2) {
                row[px] = 0;
                continue;
            }
            double cov = CLAMP(0.5 - d, 0.0, 1.0);

            /* Surface normal from SDF gradient. */
            double gx = sd_rbox(ox + 1.0, oy, hw, hh, r) - sd_rbox(ox - 1.0, oy, hw, hh, r);
            double gy = sd_rbox(ox, oy + 1.0, hw, hh, r) - sd_rbox(ox, oy - 1.0, hw, hh, r);
            double glen = hypot(gx, gy);
            double nx = glen > 1e-4 ? gx / glen : 0.0;
            double ny = glen > 1e-4 ? gy / glen : -1.0;
            double a = nx * Lx + ny * Ly; /* +1 facing light, -1 opposite */

            /* Depth into the curved meniscus lip: t=0 at rim, t=1 past bevel. */
            double t = CLAMP(-d / bevel_w, 0.0, 1.0);
            double u = 1.0 - t;
            double curve = u * u * (1.6 - 0.6 * u);

            /* 1. Crystal-clear faint theme tint in the body (premultiplied Porter-Duff). */
            double ca = center_tint_a;
            double cr = pal[0].r * ca, cg = pal[0].g * ca, cb = pal[0].b * ca;

            /* 2. Tight glossy wet-dome specular reflection (not milky frost). */
            double nx_dome = ox / fmax(hw, 1.0);
            double diag = (-0.55 * nx_dome - 0.83 * ny_dome) * 0.5 + 0.5;
            double dome_sheen = pow(CLAMP(diag, 0.0, 1.0), is_pill ? 3.0 : 4.2) * (is_pill ? 0.16 : 0.11);
            double arc_y = is_pill ? (ny_dome + 0.48) : (ny_dome + 0.86 - 0.05 * nx_dome * nx_dome);
            double gloss_band = exp(-(arc_y * arc_y) / (is_pill ? 0.10 : 0.020))
                                * (1.0 - 0.55 * nx_dome * nx_dome)
                                * (is_pill ? 0.22 : 0.14);
            blend_over(&cr, &cg, &cb, &ca, 1.0, 1.0, 1.0, dome_sheen + gloss_band);

            /* 3. Curved meniscus edge thickening & subtle dark refraction trough. */
            double dark_pos = is_pill ? 4.2 : 8.5;
            double dark_w = is_pill ? 2.4 : 4.2;
            double dark_trough = exp(-pow((d + dark_pos) / dark_w, 2.0))
                                 * (0.45 + 0.55 * fmax(a, 0.0))
                                 * (is_pill ? 0.20 : 0.24);
            blend_over(&cr, &cg, &cb, &ca, 0.0, 0.0, 0.02, dark_trough);

            /* 4. Chromatic prismatic dispersion inside the curved bevel lip. */
            if (u > 0.01) {
                double disp = curve * smoothstep(0.0, 0.58, u);
                double prism_phase = 0.5 + 0.5 * sin(atan2(ny, nx) * 2.0 + 0.85);
                double pr = cool.r + (warm.r - cool.r) * prism_phase;
                double pg = cool.g + (warm.g - cool.g) * prism_phase;
                double pb = cool.b + (warm.b - cool.b) * prism_phase;
                double prism_a = disp * (0.14 + 0.24 * fabs(a)) * rim_scale;
                blend_over(&cr, &cg, &cb, &ca, pr, pg, pb, prism_a);

                /* Specular Fresnel body highlight along the curved lip. */
                double spec = pow(fmax(a, 0.0), 2.1) + 0.72 * pow(fmax(-a, 0.0), 2.8);
                blend_over(&cr, &cg, &cb, &ca, 1.0, 1.0, 1.0,
                           disp * u * (0.06 + 0.34 * spec) * rim_scale);
            }

            /* 5. Opposite inner caustic bounce glow where refracted light gathers. */
            double caustic_pos = is_pill ? 7.5 : 15.0;
            double caustic_w = is_pill ? 2.8 : 4.6;
            double caustic = exp(-pow((d + caustic_pos) / caustic_w, 2.0))
                             * pow(fmax(-a, 0.0), 1.7)
                             * (is_pill ? 0.26 : 0.28);
            double c_r = 0.65 + 0.35 * hi.r;
            double c_g = 0.65 + 0.35 * hi.g;
            double c_b = 0.65 + 0.35 * hi.b;
            blend_over(&cr, &cg, &cb, &ca, c_r, c_g, c_b, caustic);

            /* 6. Razor-sharp outer liquid specular rim (like Meniscus FG rim). */
            double rim_edge = smoothstep(2.1, 0.25, fabs(d + 1.15));
            if (rim_edge > 0.001) {
                double spec = pow(fmax(a, 0.0), 2.0) + 0.78 * pow(fmax(-a, 0.0), 2.6);
                double rim_a = rim_edge * (0.14 + 0.80 * spec) * rim_scale;
                /* Slight prismatic tint on mid-angles of the rim edge. */
                double wt = CLAMP(0.45 + 0.55 * spec, 0.0, 1.0);
                double rr = warm.r + (1.0 - warm.r) * wt;
                double rg = warm.g + (1.0 - warm.g) * wt;
                double rb = warm.b + (1.0 - warm.b) * wt;
                if (a > 0.15) {
                    rr = cool.r + (1.0 - cool.r) * wt;
                    rg = cool.g + (1.0 - cool.g) * wt;
                    rb = cool.b + (1.0 - cool.b) * wt;
                }
                blend_over(&cr, &cg, &cb, &ca, rr, rg, rb, rim_a);
            }

            /* Premultiplied ARGB32 clamped to coverage. */
            double fa = CLAMP(ca, 0.0, 1.0) * cov;
            if (fa <= 1e-4) {
                row[px] = 0;
            } else {
                /* Porter-Duff premultiplied ARGB32 scaled by SDF edge coverage. */
                guint8 A = (guint8)CLAMP((int)lrint(fa * 255.0), 0, 255);
                guint8 R = (guint8)CLAMP((int)lrint(CLAMP(cr, 0.0, 1.0) * cov * 255.0), 0, A);
                guint8 G = (guint8)CLAMP((int)lrint(CLAMP(cg, 0.0, 1.0) * cov * 255.0), 0, A);
                guint8 B = (guint8)CLAMP((int)lrint(CLAMP(cb, 0.0, 1.0) * cov * 255.0), 0, A);
                row[px] = ((guint32)A << 24) | ((guint32)R << 16) | ((guint32)G << 8) | B;
            }
        }
    }

    cairo_surface_mark_dirty(surf);
    return surf;
}

/* ---- content fade mask -------------------------------------------------- */

struct _MeniscusContent { GtkBox parent_instance; };

#define MENISCUS_TYPE_CONTENT (meniscus_content_get_type())
G_DECLARE_FINAL_TYPE(MeniscusContent, meniscus_content, MENISCUS, CONTENT, GtkBox)
G_DEFINE_TYPE(MeniscusContent, meniscus_content, GTK_TYPE_BOX)

static void meniscus_content_snapshot(GtkWidget *widget, GtkSnapshot *snapshot)
{
    int w = gtk_widget_get_width(widget), h = gtk_widget_get_height(widget);
    if (w <= 0 || h <= 0)
        return;
    gtk_snapshot_push_mask(snapshot, GSK_MASK_MODE_ALPHA);
    graphene_rect_t top = GRAPHENE_RECT_INIT(0, 0, w, MIN(22.0, (double)h));
    graphene_point_t start = GRAPHENE_POINT_INIT(0, 0), end = GRAPHENE_POINT_INIT(0, 22);
    GskColorStop stops[2] = { { 0.0, { 0, 0, 0, 0 } }, { 1.0, { 0, 0, 0, 1 } } };
    gtk_snapshot_append_linear_gradient(snapshot, &top, &start, &end, stops, 2);
    if (h > 22) {
        GdkRGBA opaque = { 0, 0, 0, 1 };
        graphene_rect_t rest = GRAPHENE_RECT_INIT(0, 22, w, h - 22);
        gtk_snapshot_append_color(snapshot, &opaque, &rest);
    }
    gtk_snapshot_pop(snapshot);
    for (GtkWidget *c = gtk_widget_get_first_child(widget); c; c = gtk_widget_get_next_sibling(c))
        gtk_widget_snapshot_child(widget, c, snapshot);
    gtk_snapshot_pop(snapshot);
}

static void meniscus_content_class_init(MeniscusContentClass *klass)
{
    GtkWidgetClass *wc = GTK_WIDGET_CLASS(klass);
    wc->snapshot = meniscus_content_snapshot;
}

static void meniscus_content_init(MeniscusContent *self)
{
    (void)self;
}

/* ---- MeniscusDesk ------------------------------------------------------- */

struct _MeniscusDesk {
    GtkWidget parent_instance;

    GtkWidget *term, *header, *header_start, *where, *header_end;
    GtkWidget *content, *content_pad, *content_child;
    GtkWidget *bar_wrap, *bar, *clock, *day;
    GtkWidget *info, *branch_mark, *branch, *size, *count;
    GFileMonitor *head_mon;
    char *folder, *head_path;
    GtkCssProvider *css;
    GdkDisplay *display;
    GFileMonitor *state_mon;
    char *theme;
    char *last_clock, *last_day;
    guint clock_id;
    gboolean compact;

    /* Cached liquid glass bezel surfaces (rebuilt only on size/scale/theme). */
    cairo_surface_t *shell_surf;
    int shell_w, shell_h, shell_dpr;
    cairo_surface_t *pill_surf;
    int pill_w, pill_h, pill_dpr;
    gboolean glass_dirty;
};

G_DEFINE_TYPE(MeniscusDesk, meniscus_desk, GTK_TYPE_WIDGET)

enum { SIGNAL_THEME_CHANGED, N_SIGNALS };
static guint signals[N_SIGNALS];

static void clear_glass_cache(MeniscusDesk *self)
{
    g_clear_pointer(&self->shell_surf, cairo_surface_destroy);
    g_clear_pointer(&self->pill_surf, cairo_surface_destroy);
    self->glass_dirty = TRUE;
}

static char *make_css(void)
{
    GString *s = g_string_new(NULL);
    g_string_append(s,
        "meniscus-desk, meniscus-desk * { font-family: \"Martian Mono\", monospace; }\n");
    if (!font_loaded)
        g_string_append(s, "meniscus-desk, meniscus-desk * { font-family: monospace; }\n");
    g_string_append_printf(s,
        "meniscus-desk { background: transparent; color: #fff; font-size: 13px; line-height: 1.7;"
        " font-variation-settings: \"wdth\" 87.5; }\n"
        /* Optical glass itself is rendered by render_liquid_glass() behind
         * both panes; CSS stays completely clear with crisp text shadows. */
        ".meniscus-term {"
        "  border-radius: 18px;"
        "  padding: 12px 22px 14px;"
        "  background: transparent;"
        "  color: #fff;"
        "  text-shadow: 0 1px 3px rgba(0,0,0,0.62), 0 0 10px rgba(0,0,0,0.28);\n"
        "}\n"
        ".meniscus-header { min-height: 36px; margin-bottom: 4px; }\n"
        ".meniscus-title { font-size: 14px; font-weight: 600; }\n"
        ".meniscus-where { color: rgba(255,255,255,0.78); font-size: 12px; }\n"
        ".meniscus-content { padding-top: 0; }\n"
        ".meniscus-content-pad { padding-top: 18px; }\n"
        ".meniscus-bar-wrap { margin-top: 8px; }\n"
        ".meniscus-bar {"
        "  padding: 4px 10px 4px 20px;"
        "  border-radius: 999px;"
        "  background: transparent;"
        "  color: #fff;"
        "  text-shadow: 0 1px 3px rgba(0,0,0,0.58);\n"
        "}\n"
        ".meniscus-bar.compact { padding-left: 16px; }\n"
        ".meniscus-clock { font-size: 16px; font-weight: 300; font-variant-numeric: tabular-nums; line-height: 1.2; }\n"
        ".meniscus-day { color: rgba(255,255,255,0.80); font-size: 12px; font-variant-numeric: tabular-nums; }\n"
        /* Top-left Mac-style traffic light buttons. */
        "meniscus-desk .forge-dots { opacity: 1; }\n"
        "meniscus-desk .forge-dot { min-width: 12px; min-height: 12px; padding: 0; margin: 8px 4px;"
        " border: none; border-radius: 999px;"
        " background-image: none; outline: none;"
        " box-shadow: inset 0 0 0 0.5px rgba(0,0,0,0.30), 0 1px 2px rgba(0,0,0,0.28);"
        " color: transparent; font-size: 9px; font-weight: 700; line-height: 12px; text-shadow: none; }\n"
        "meniscus-desk .forge-dot.close { background-color: #ff5f57; }\n"
        "meniscus-desk .forge-dot.minimise { background-color: #febc2e; }\n"
        "meniscus-desk .forge-dot.maximise { background-color: #28c840; }\n"
        "meniscus-desk .forge-dot.close:hover { background-color: #ff6e66; }\n"
        "meniscus-desk .forge-dot.minimise:hover { background-color: #ffc84a; }\n"
        "meniscus-desk .forge-dot.maximise:hover { background-color: #36d44e; }\n"
        "meniscus-desk .forge-dots:hover .forge-dot.close { color: #4d0000; }\n"
        "meniscus-desk .forge-dots:hover .forge-dot.minimise { color: #6e4500; }\n"
        "meniscus-desk .forge-dots:hover .forge-dot.maximise { color: #005200; }\n"
        "window:backdrop meniscus-desk .forge-dot { background-color: rgba(255,255,255,0.24);"
        " box-shadow: none; }\n"
        /* Tabs & header action buttons. */
        "meniscus-desk .forge-tab { padding: 3px 6px 3px 10px; border-radius: 9px;"
        " color: rgba(255,255,255,0.72); font-size: 12px; line-height: 1.2;"
        " transition: background-color 140ms, color 140ms; }\n"
        "meniscus-desk .forge-tab:hover { background-color: rgba(255,255,255,0.12); color: #fff; }\n"
        "meniscus-desk .forge-tab.active { background-color: rgba(255,255,255,0.16); color: #fff;"
        " box-shadow: inset 0 1px 0 rgba(255,255,255,0.42), inset 0 -1px 0 rgba(255,255,255,0.14),"
        " inset 0 0 0 1px rgba(255,255,255,0.16); }\n"
        "meniscus-desk .forge-tab label { min-width: 3em; }\n"
        "meniscus-desk .forge-tab button { min-width: 16px; min-height: 16px; padding: 0; margin-left: 2px;"
        " border-radius: 999px; background: none; background-image: none; border: none;"
        " box-shadow: none; color: rgba(255,255,255,0.65); font-size: 12px; line-height: 1; }\n"
        "meniscus-desk .forge-tab button:hover { background-color: rgba(255,255,255,0.22); color: #fff; }\n"
        "meniscus-desk .meniscus-hdr-btn { min-width: 26px; min-height: 26px; padding: 0 5px; margin: 0;"
        " border-radius: 8px; background: none; background-image: none; border: none;"
        " box-shadow: none; outline: none; color: rgba(255,255,255,0.82);"
        " font-size: 14px; line-height: 1; transition: background-color 140ms, color 140ms; }\n"
        "meniscus-desk .meniscus-hdr-btn:hover { background-color: rgba(255,255,255,0.16); color: #fff; }\n"
        "meniscus-desk .meniscus-hdr-sep { min-width: 1px; min-height: 16px; margin: 0 3px;"
        " background-color: rgba(255,255,255,0.22); }\n"
        "meniscus-desk paned > separator { min-width: 1px; min-height: 1px; padding: 0; margin: 0;"
        " background-image: none; background-color: rgba(255,255,255,0.22); }\n");
    return g_string_free(s, FALSE);
}

static void load_css(MeniscusDesk *self)
{
    if (!self->display)
        return;
    g_autofree char *text = make_css();
    gtk_css_provider_load_from_string(self->css, text);
}

/* ---- state file --------------------------------------------------------- */

static char *state_path(void)
{
    return g_build_filename(g_get_user_state_dir(), "forge", "meniscus.json", NULL);
}

static char *load_saved_theme(void)
{
    g_autofree char *path = state_path();
    g_autofree char *data = NULL;
    if (!g_file_get_contents(path, &data, NULL, NULL))
        return NULL;
    g_autoptr(JsonParser) p = json_parser_new();
    if (!json_parser_load_from_data(p, data, -1, NULL))
        return NULL;
    JsonNode *root = json_parser_get_root(p);
    if (!root || !JSON_NODE_HOLDS_OBJECT(root))
        return NULL;
    JsonObject *o = json_node_get_object(root);
    if (!json_object_has_member(o, "theme"))
        return NULL;
    JsonNode *n = json_object_get_member(o, "theme");
    if (!JSON_NODE_HOLDS_VALUE(n) || json_node_get_value_type(n) != G_TYPE_STRING)
        return NULL;
    const char *v = json_node_get_string(n);
    return find_theme(v) ? g_strdup(v) : NULL;
}

static void save_theme(const char *name)
{
    g_autofree char *path = state_path();
    g_autofree char *dir = g_path_get_dirname(path);
    if (g_mkdir_with_parents(dir, 0755) != 0) {
        g_warning("meniscus: could not create %s", dir);
        return;
    }
    g_autofree char *logo = NULL;
    g_autofree char *existing = NULL;
    if (g_file_get_contents(path, &existing, NULL, NULL)) {
        g_autoptr(JsonParser) p = json_parser_new();
        if (json_parser_load_from_data(p, existing, -1, NULL)) {
            JsonNode *root = json_parser_get_root(p);
            if (root && JSON_NODE_HOLDS_OBJECT(root)) {
                JsonObject *o = json_node_get_object(root);
                if (json_object_has_member(o, "logo")) {
                    const char *lv = json_object_get_string_member(o, "logo");
                    if (lv && *lv)
                        logo = g_strdup(lv);
                }
            }
        }
    }
    g_autofree char *json = logo
        ? g_strdup_printf("{\"theme\":\"%s\",\"logo\":\"%s\"}\n", name, logo)
        : g_strdup_printf("{\"theme\":\"%s\"}\n", name);
    GError *err = NULL;
    if (!g_file_set_contents(path, json, -1, &err)) {
        g_warning("meniscus: could not save %s: %s", path, err ? err->message : "unknown");
        g_clear_error(&err);
    }
}

/* ---- clock -------------------------------------------------------------- */

static void update_clock(MeniscusDesk *self)
{
    g_autoptr(GDateTime) dt = g_date_time_new_now_local();
    g_autofree char *hm = g_date_time_format(dt, "%H:%M");
    g_autofree char *wd = g_date_time_format(dt, "%a");
    g_autofree char *mo = g_date_time_format(dt, "%b");
    g_autofree char *day = g_strdup_printf("%s %d %s", wd, g_date_time_get_day_of_month(dt), mo);
    if (g_strcmp0(self->last_day, day) != 0) {
        g_free(self->last_day);
        self->last_day = g_strdup(day);
        gtk_label_set_text(GTK_LABEL(self->day), day);
    }
    if (g_strcmp0(self->last_clock, hm) != 0) {
        g_free(self->last_clock);
        self->last_clock = g_strdup(hm);
        gtk_label_set_text(GTK_LABEL(self->clock), hm);
    }
}

static gboolean clock_cb(gpointer data)
{
    update_clock(data);
    return G_SOURCE_CONTINUE;
}

/* ---- gestures (drag header to move window; double-click to maximise) ---- */

static gboolean over_interactive(GtkWidget *host, double x, double y)
{
    GtkWidget *hit = gtk_widget_pick(host, x, y, GTK_PICK_DEFAULT);
    for (GtkWidget *w = hit; w && w != host; w = gtk_widget_get_parent(w)) {
        if (GTK_IS_BUTTON(w) || gtk_widget_has_css_class(w, "meniscus-no-drag"))
            return TRUE;
    }
    return FALSE;
}

static void header_drag_begin(GtkGestureDrag *g, double x, double y, gpointer data)
{
    MeniscusDesk *self = data;
    if (over_interactive(self->header, x, y)) {
        gtk_gesture_set_state(GTK_GESTURE(g), GTK_EVENT_SEQUENCE_DENIED);
        return;
    }
    GdkEvent *ev = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(g));
    if (!ev)
        return;
    GtkNative *native = gtk_widget_get_native(self->header);
    GdkSurface *surf = native ? gtk_native_get_surface(native) : NULL;
    if (!surf || !GDK_IS_TOPLEVEL(surf))
        return;
    graphene_point_t pt = GRAPHENE_POINT_INIT((float)x, (float)y), out = GRAPHENE_POINT_INIT(0, 0);
    if (!gtk_widget_compute_point(self->header, GTK_WIDGET(native), &pt, &out))
        return;
    double tx = 0, ty = 0;
    gtk_native_get_surface_transform(native, &tx, &ty);
    gdk_toplevel_begin_move(GDK_TOPLEVEL(surf), gdk_event_get_device(ev),
                            GDK_BUTTON_PRIMARY, out.x + tx, out.y + ty,
                            gdk_event_get_time(ev));
}

static void header_dblclick(GtkGestureClick *g, int n, double x, double y, gpointer data)
{
    (void)g;
    MeniscusDesk *self = data;
    if (n != 2 || over_interactive(self->header, x, y))
        return;
    GtkRoot *root = gtk_widget_get_root(GTK_WIDGET(self));
    if (!root || !GTK_IS_WINDOW(root))
        return;
    GtkWindow *win = GTK_WINDOW(root);
    if (gtk_window_is_maximized(win))
        gtk_window_unmaximize(win);
    else
        gtk_window_maximize(win);
}

/* ---- branch and size, beside the clock ---------------------------------- */

/* As wide as the theme dots that used to be here, whatever it says: the pill
 * must not move with a branch name. */
#define INFO_W 160
#define INFO_H 32
#define INFO_MARGIN 3

static void info_measure(GtkWidget *w, GtkOrientation o, int for_size,
                         int *min, int *nat, int *min_b, int *nat_b)
{
    (void)for_size;
    GtkWidget *child = gtk_widget_get_first_child(w);
    int cmin = 0, cnat = 0;
    gtk_widget_measure(child, o, -1, &cmin, &cnat, NULL, NULL);
    *min = *nat = o == GTK_ORIENTATION_HORIZONTAL ? INFO_W : MAX(INFO_H, cnat);
    *min_b = *nat_b = -1;
}

static void info_allocate(GtkWidget *w, int width, int height, int baseline)
{
    (void)baseline;
    GtkWidget *child = gtk_widget_get_first_child(w);
    int min = 0, nat = 0;
    gtk_widget_measure(child, GTK_ORIENTATION_HORIZONTAL, -1, &min, &nat, NULL, NULL);
    int cw = MAX(min, MIN(nat, width - 2 * INFO_MARGIN));
    GtkAllocation a = { (width - cw) / 2, 0, cw, height };
    gtk_widget_size_allocate(child, &a, -1);
}

/* Two branches of a line, in the label's own colour. */
static void draw_branch_mark(GtkDrawingArea *area, cairo_t *cr, int w, int h, gpointer data)
{
    (void)w; (void)h; (void)data;
    GdkRGBA c;
    gtk_widget_get_color(GTK_WIDGET(area), &c);
    gdk_cairo_set_source_rgba(cr, &c);
    cairo_set_line_width(cr, 1.2);
    cairo_move_to(cr, 2.5, 4);
    cairo_line_to(cr, 2.5, 8);
    cairo_move_to(cr, 7.5, 5);
    cairo_curve_to(cr, 7.5, 8, 2.5, 6, 2.5, 8);
    cairo_stroke(cr);
    static const double dots[3][2] = { { 2.5, 2.5 }, { 2.5, 9.5 }, { 7.5, 3.5 } };
    for (int i = 0; i < 3; i++) {
        cairo_new_sub_path(cr);
        cairo_arc(cr, dots[i][0], dots[i][1], 1.6, 0, 2 * G_PI);
        cairo_stroke(cr);
    }
}

static void set_text(GtkWidget *label, const char *text)
{
    if (strcmp(gtk_label_get_text(GTK_LABEL(label)), text) != 0)
        gtk_label_set_text(GTK_LABEL(label), text);
}

static void on_head_changed(GFileMonitor *m, GFile *f, GFile *o, GFileMonitorEvent ev, gpointer data);

/* Reads the folder's HEAD again and watches the one that was read. Nothing is
 * touched unless it says something new: an idle terminal draws no frames. */
static void refresh_branch(MeniscusDesk *self)
{
    char *head = NULL;
    g_autofree char *branch = meniscus_git_branch(self->folder, &head);
    if (g_strcmp0(head, self->head_path) != 0) {
        g_clear_object(&self->head_mon);
        g_free(self->head_path);
        self->head_path = head;
        if (head) {
            g_autoptr(GFile) f = g_file_new_for_path(head);
            self->head_mon = g_file_monitor_file(f, G_FILE_MONITOR_WATCH_MOVES, NULL, NULL);
            if (self->head_mon)
                g_signal_connect(self->head_mon, "changed", G_CALLBACK(on_head_changed), self);
        }
    } else {
        g_free(head);
    }
    set_text(self->branch, branch ? branch : "");
    if (g_strcmp0(gtk_widget_get_tooltip_text(self->info), branch) != 0)
        gtk_widget_set_tooltip_text(self->info, branch);
    gtk_widget_set_visible(self->branch_mark, branch != NULL);
    gtk_widget_set_visible(self->branch, branch != NULL);
    gtk_widget_set_visible(self->count, branch == NULL);
}

static void on_head_changed(GFileMonitor *m, GFile *f, GFile *o, GFileMonitorEvent ev, gpointer data)
{
    (void)m; (void)f; (void)o; (void)ev;
    refresh_branch(data);
}

void meniscus_desk_set_info(MeniscusDesk *desk, const char *folder, int columns, int rows, int tabs)
{
    g_return_if_fail(MENISCUS_IS_DESK(desk));
    g_autofree char *size = g_strdup_printf("%d\u00d7%d", columns, rows);
    g_autofree char *count = g_strdup_printf("%d %s", tabs, tabs == 1 ? "tab" : "tabs");
    set_text(desk->size, size);
    set_text(desk->count, count);
    if (folder != desk->folder) {
        g_free(desk->folder);
        desk->folder = g_strdup(folder);
    }
    refresh_branch(desk);
}

static GtkWidget *info_label(void)
{
    GtkWidget *l = gtk_label_new("");
    gtk_widget_add_css_class(l, "meniscus-day");
    gtk_label_set_single_line_mode(GTK_LABEL(l), TRUE);
    return l;
}

static GtkWidget *build_info(MeniscusDesk *self)
{
    self->info = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_widget_add_css_class(self->info, "meniscus-info");
    gtk_widget_set_layout_manager(self->info, gtk_custom_layout_new(NULL, info_measure, info_allocate));
    gtk_widget_set_valign(self->info, GTK_ALIGN_CENTER);

    GtkWidget *row = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    self->branch_mark = gtk_drawing_area_new();
    gtk_widget_add_css_class(self->branch_mark, "meniscus-day");
    gtk_drawing_area_set_content_width(GTK_DRAWING_AREA(self->branch_mark), 10);
    gtk_drawing_area_set_content_height(GTK_DRAWING_AREA(self->branch_mark), 12);
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(self->branch_mark), draw_branch_mark, NULL, NULL);
    gtk_widget_set_valign(self->branch_mark, GTK_ALIGN_CENTER);
    gtk_widget_set_margin_end(self->branch_mark, 4);
    self->branch = info_label();
    gtk_widget_add_css_class(self->branch, "meniscus-branch");
    gtk_label_set_ellipsize(GTK_LABEL(self->branch), PANGO_ELLIPSIZE_MIDDLE);
    gtk_widget_set_margin_end(self->branch, 8);
    self->size = info_label();
    gtk_widget_add_css_class(self->size, "meniscus-size");
    self->count = info_label();
    gtk_widget_add_css_class(self->count, "meniscus-tabs");
    gtk_widget_set_margin_start(self->count, 10);
    gtk_box_append(GTK_BOX(row), self->branch_mark);
    gtk_box_append(GTK_BOX(row), self->branch);
    gtk_box_append(GTK_BOX(row), self->size);
    gtk_box_append(GTK_BOX(row), self->count);
    gtk_box_append(GTK_BOX(self->info), row);
    meniscus_desk_set_info(self, NULL, 80, 24, 1);
    return self->info;
}

/* ---- widget ------------------------------------------------------------- */

static void meniscus_desk_size_allocate(GtkWidget *widget, int width, int height, int baseline)
{
    MeniscusDesk *self = MENISCUS_DESK(widget);
    GTK_WIDGET_CLASS(meniscus_desk_parent_class)->size_allocate(widget, width, height, baseline);

    gboolean compact = width <= 560;
    if (compact != self->compact) {
        self->compact = compact;
        gtk_widget_set_visible(self->day, !compact);
        gtk_box_set_spacing(GTK_BOX(self->bar), compact ? 10 : 16);
        if (compact)
            gtk_widget_add_css_class(self->bar, "compact");
        else
            gtk_widget_remove_css_class(self->bar, "compact");
        self->glass_dirty = TRUE;
    }

    gtk_widget_allocate(self->term, width, height, baseline, NULL);
}

static void meniscus_desk_snapshot(GtkWidget *widget, GtkSnapshot *snapshot)
{
    MeniscusDesk *self = MENISCUS_DESK(widget);
    int w = gtk_widget_get_width(widget);
    int h = gtk_widget_get_height(widget);
    int dpr = MAX(1, gtk_widget_get_scale_factor(widget));

    if (w > 0 && h > 0) {
        const MeniscusTheme *t = find_theme(self->theme);
        if (!t)
            t = &meniscus_themes[0];
        Rgb pal[4];
        for (int i = 0; i < 4; i++)
            pal[i] = rgb_hex(t->colours[i]);

        /* 1. Outer liquid glass slab (rebuilt only on resize/scale/theme). */
        if (self->glass_dirty || !self->shell_surf
            || self->shell_w != w || self->shell_h != h || self->shell_dpr != dpr) {
            g_clear_pointer(&self->shell_surf, cairo_surface_destroy);
            self->shell_surf = render_liquid_glass(w, h, dpr, 18.0, 30.0, pal, FALSE);
            self->shell_w = w;
            self->shell_h = h;
            self->shell_dpr = dpr;
        }
        if (self->shell_surf) {
            graphene_rect_t bounds = GRAPHENE_RECT_INIT(0, 0, w, h);
            cairo_t *cr = gtk_snapshot_append_cairo(snapshot, &bounds);
            cairo_set_source_surface(cr, self->shell_surf, 0, 0);
            cairo_paint(cr);
            cairo_destroy(cr);
        }

        /* 2. Floating bottom liquid-glass pill bar capsule. */
        graphene_rect_t br;
        if (gtk_widget_compute_bounds(self->bar, widget, &br)
            && br.size.width > 1.0f && br.size.height > 1.0f) {
            int bw = (int)lrintf(br.size.width);
            int bh = (int)lrintf(br.size.height);
            if (self->glass_dirty || !self->pill_surf
                || self->pill_w != bw || self->pill_h != bh || self->pill_dpr != dpr) {
                g_clear_pointer(&self->pill_surf, cairo_surface_destroy);
                self->pill_surf = render_liquid_glass(bw, bh, dpr, bh * 0.5, 14.0, pal, TRUE);
                self->pill_w = bw;
                self->pill_h = bh;
                self->pill_dpr = dpr;
            }
            if (self->pill_surf) {
                cairo_t *cr = gtk_snapshot_append_cairo(snapshot, &br);
                cairo_set_source_surface(cr, self->pill_surf, br.origin.x, br.origin.y);
                cairo_paint(cr);
                cairo_destroy(cr);
            }
        }
        self->glass_dirty = FALSE;
    }

    gtk_widget_snapshot_child(widget, self->term, snapshot);
}

static void meniscus_desk_measure(GtkWidget *widget, GtkOrientation o, int for_size,
                                  int *min, int *nat, int *min_b, int *nat_b)
{
    MeniscusDesk *self = MENISCUS_DESK(widget);
    gtk_widget_measure(self->term, o, for_size, min, nat, min_b, nat_b);
}

static gboolean apply_theme(MeniscusDesk *desk, const char *name);

static void on_state_changed(GFileMonitor *m, GFile *f, GFile *o,
                             GFileMonitorEvent ev, gpointer data)
{
    (void)m; (void)f; (void)o;
    if (ev != G_FILE_MONITOR_EVENT_CHANGED && ev != G_FILE_MONITOR_EVENT_CREATED
        && ev != G_FILE_MONITOR_EVENT_RENAMED && ev != G_FILE_MONITOR_EVENT_MOVED_IN
        && ev != G_FILE_MONITOR_EVENT_CHANGES_DONE_HINT)
        return;
    MeniscusDesk *self = data;
    g_autofree char *saved = load_saved_theme();
    /* Someone else's write: shown, not written back over what else it holds. */
    if (saved && g_strcmp0(saved, self->theme) != 0)
        apply_theme(self, saved);
}

static void meniscus_desk_dispose(GObject *obj)
{
    MeniscusDesk *self = MENISCUS_DESK(obj);
    g_clear_handle_id(&self->clock_id, g_source_remove);
    g_clear_object(&self->state_mon);
    g_clear_object(&self->head_mon);
    g_clear_pointer(&self->folder, g_free);
    g_clear_pointer(&self->head_path, g_free);
    clear_glass_cache(self);
    g_clear_pointer(&self->term, gtk_widget_unparent);
    if (self->css && self->display)
        gtk_style_context_remove_provider_for_display(self->display, GTK_STYLE_PROVIDER(self->css));
    g_clear_object(&self->css);
    g_clear_object(&self->display);
    g_clear_pointer(&self->theme, g_free);
    g_clear_pointer(&self->last_clock, g_free);
    g_clear_pointer(&self->last_day, g_free);
    G_OBJECT_CLASS(meniscus_desk_parent_class)->dispose(obj);
}

static void meniscus_desk_class_init(MeniscusDeskClass *klass)
{
    GObjectClass *oc = G_OBJECT_CLASS(klass);
    GtkWidgetClass *wc = GTK_WIDGET_CLASS(klass);
    oc->dispose = meniscus_desk_dispose;
    wc->snapshot = meniscus_desk_snapshot;
    wc->size_allocate = meniscus_desk_size_allocate;
    wc->measure = meniscus_desk_measure;
    gtk_widget_class_set_css_name(wc, "meniscus-desk");

    signals[SIGNAL_THEME_CHANGED] = g_signal_new("theme-changed",
        G_TYPE_FROM_CLASS(klass), G_SIGNAL_RUN_LAST, 0, NULL, NULL, NULL,
        G_TYPE_NONE, 1, G_TYPE_STRING);
}

static void meniscus_desk_init(MeniscusDesk *self)
{
    meniscus_load_font();
    self->glass_dirty = TRUE;
    GdkDisplay *dpy = gdk_display_get_default();
    self->display = dpy ? g_object_ref(dpy) : NULL;
    self->css = gtk_css_provider_new();
    if (self->display)
        gtk_style_context_add_provider_for_display(self->display, GTK_STYLE_PROVIDER(self->css),
                                                   GTK_STYLE_PROVIDER_PRIORITY_APPLICATION + 1);
    char *saved = load_saved_theme();
    self->theme = saved ? saved : g_strdup("reef");
    load_css(self);

    /* Single liquid glass shell filling the whole window. */
    self->term = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_add_css_class(self->term, "meniscus-term");
    gtk_widget_set_parent(self->term, GTK_WIDGET(self));

    self->header = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 10);
    gtk_widget_add_css_class(self->header, "meniscus-header");
    self->header_start = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_widget_set_valign(self->header_start, GTK_ALIGN_CENTER);
    GtkWidget *title = gtk_label_new("Meniscus");
    gtk_widget_add_css_class(title, "meniscus-title");
    gtk_widget_set_valign(title, GTK_ALIGN_CENTER);
    self->where = gtk_label_new("~");
    gtk_widget_add_css_class(self->where, "meniscus-where");
    gtk_widget_set_hexpand(self->where, TRUE);
    gtk_widget_set_halign(self->where, GTK_ALIGN_START);
    gtk_label_set_ellipsize(GTK_LABEL(self->where), PANGO_ELLIPSIZE_END);
    gtk_label_set_single_line_mode(GTK_LABEL(self->where), TRUE);
    self->header_end = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 4);
    gtk_widget_set_valign(self->header_end, GTK_ALIGN_CENTER);
    gtk_box_append(GTK_BOX(self->header), self->header_start);
    gtk_box_append(GTK_BOX(self->header), title);
    gtk_box_append(GTK_BOX(self->header), self->where);
    gtk_box_append(GTK_BOX(self->header), self->header_end);
    gtk_box_append(GTK_BOX(self->term), self->header);

    self->content = g_object_new(MENISCUS_TYPE_CONTENT,
                                 "orientation", GTK_ORIENTATION_VERTICAL, "spacing", 0, NULL);
    gtk_widget_add_css_class(self->content, "meniscus-content");
    gtk_widget_set_hexpand(self->content, TRUE);
    gtk_widget_set_vexpand(self->content, TRUE);
    self->content_pad = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_add_css_class(self->content_pad, "meniscus-content-pad");
    gtk_widget_set_hexpand(self->content_pad, TRUE);
    gtk_widget_set_vexpand(self->content_pad, TRUE);
    gtk_box_append(GTK_BOX(self->content), self->content_pad);
    gtk_box_append(GTK_BOX(self->term), self->content);

    /* Floating liquid-glass pill bar tucked inside the bottom edge. */
    self->bar_wrap = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_widget_add_css_class(self->bar_wrap, "meniscus-bar-wrap");
    gtk_widget_set_halign(self->bar_wrap, GTK_ALIGN_CENTER);
    self->bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 16);
    gtk_widget_add_css_class(self->bar, "meniscus-bar");
    self->clock = gtk_label_new("00:00");
    gtk_widget_add_css_class(self->clock, "meniscus-clock");
    gtk_widget_set_valign(self->clock, GTK_ALIGN_CENTER);
    self->day = gtk_label_new("");
    gtk_widget_add_css_class(self->day, "meniscus-day");
    gtk_widget_set_valign(self->day, GTK_ALIGN_CENTER);
    gtk_box_append(GTK_BOX(self->bar), self->clock);
    gtk_box_append(GTK_BOX(self->bar), self->day);
    gtk_box_append(GTK_BOX(self->bar), build_info(self));
    gtk_box_append(GTK_BOX(self->bar_wrap), self->bar);
    gtk_box_append(GTK_BOX(self->term), self->bar_wrap);
    update_clock(self);

    GtkGesture *drag = gtk_gesture_drag_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(drag), GDK_BUTTON_PRIMARY);
    g_signal_connect(drag, "drag-begin", G_CALLBACK(header_drag_begin), self);
    gtk_widget_add_controller(self->header, GTK_EVENT_CONTROLLER(drag));

    GtkGesture *dbl = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(dbl), GDK_BUTTON_PRIMARY);
    g_signal_connect(dbl, "pressed", G_CALLBACK(header_dblclick), self);
    gtk_widget_add_controller(self->header, GTK_EVENT_CONTROLLER(dbl));

    self->clock_id = g_timeout_add_seconds(1, clock_cb, self);
    g_autofree char *dir = g_build_filename(g_get_user_state_dir(), "forge", NULL);
    g_mkdir_with_parents(dir, 0755);
    g_autoptr(GFile) df = g_file_new_for_path(dir);
    self->state_mon = g_file_monitor_directory(df, G_FILE_MONITOR_WATCH_MOVES, NULL, NULL);
    if (self->state_mon)
        g_signal_connect(self->state_mon, "changed", G_CALLBACK(on_state_changed), self);
}

/* ---- public API --------------------------------------------------------- */

GtkWidget *meniscus_desk_new(void)
{
    return GTK_WIDGET(g_object_new(MENISCUS_TYPE_DESK, NULL));
}

void meniscus_desk_set_content(MeniscusDesk *desk, GtkWidget *child)
{
    g_return_if_fail(MENISCUS_IS_DESK(desk));
    g_return_if_fail(!child || GTK_IS_WIDGET(child));
    if (desk->content_child == child)
        return;
    if (desk->content_child)
        gtk_box_remove(GTK_BOX(desk->content_pad), desk->content_child);
    desk->content_child = child;
    if (child)
        gtk_box_append(GTK_BOX(desk->content_pad), child);
}

GtkWidget *meniscus_desk_get_header_start(MeniscusDesk *desk)
{
    g_return_val_if_fail(MENISCUS_IS_DESK(desk), NULL);
    return desk->header_start;
}

GtkWidget *meniscus_desk_get_header_end(MeniscusDesk *desk)
{
    g_return_val_if_fail(MENISCUS_IS_DESK(desk), NULL);
    return desk->header_end;
}

void meniscus_desk_set_where(MeniscusDesk *desk, const char *folder)
{
    g_return_if_fail(MENISCUS_IS_DESK(desk));
    gtk_label_set_text(GTK_LABEL(desk->where), folder && *folder ? folder : "~");
}

void meniscus_desk_ripple(MeniscusDesk *desk, double x, double y, double amp)
{
    (void)desk; (void)x; (void)y; (void)amp;
}

void meniscus_desk_poke(MeniscusDesk *desk)
{
    (void)desk;
}

const char *meniscus_desk_get_theme(MeniscusDesk *desk)
{
    g_return_val_if_fail(MENISCUS_IS_DESK(desk), "reef");
    return desk->theme;
}

static gboolean apply_theme(MeniscusDesk *desk, const char *name)
{
    const MeniscusTheme *t = find_theme(name);
    if (!t)
        return FALSE;
    g_free(desk->theme);
    desk->theme = g_strdup(t->name);
    clear_glass_cache(desk);
    gtk_widget_queue_draw(GTK_WIDGET(desk));
    g_signal_emit(desk, signals[SIGNAL_THEME_CHANGED], 0, desk->theme);
    return TRUE;
}

gboolean meniscus_desk_set_theme(MeniscusDesk *desk, const char *name)
{
    g_return_val_if_fail(MENISCUS_IS_DESK(desk), FALSE);
    if (!apply_theme(desk, name))
        return FALSE;
    save_theme(desk->theme);
    return TRUE;
}

void meniscus_desk_refresh_forge_accent(MeniscusDesk *desk)
{
    g_return_if_fail(MENISCUS_IS_DESK(desk));
    if (g_strcmp0(desk->theme, "forge") != 0)
        return;
    clear_glass_cache(desk);
    gtk_widget_queue_draw(GTK_WIDGET(desk));
    g_signal_emit(desk, signals[SIGNAL_THEME_CHANGED], 0, desk->theme);
}
