/* Meniscus desk: a flowing-light GtkGLArea with two glass panes floating over
 * it. The numbers, springs and easing are ported from
 * docs/design/still-water/meniscus/meniscus.html. */
#include "meniscus.h"
#include "meniscus-gl.h"

#include <gdk/gdkglcontext.h>
#include <epoxy/gl.h>
#include <json-glib/json-glib.h>
#include <math.h>
#include <pango/pangocairo.h>
#include <stdio.h>
#include <string.h>

#ifndef FORGE_TERMINAL_DATADIR
#define FORGE_TERMINAL_DATADIR ""
#endif

#define FONT_FILE "MartianMono.ttf"
#define T_START 8.0
#define POKE_IDLE_S 20.0
#define POKE_EASE_S 2.0

/* ---- private font -------------------------------------------------------- */

static gboolean font_loaded = FALSE;
static gboolean font_tried = FALSE;

void meniscus_load_font(void)
{
    if (font_tried)
        return;
    font_tried = TRUE;

    const char *dir = g_getenv("FORGE_TERMINAL_DATADIR");
    if (!dir || !*dir)
        dir = FORGE_TERMINAL_DATADIR;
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

/* Sixth theme: "forge", derived from the desktop's accent colour. */
static char forge_hex[4][8] = { "#0e1226", "#7f8ef5", "#c3b7ee", "#f0f2ff" };
static MeniscusTheme forge_theme_entry = {
    "forge",
    { forge_hex[0], forge_hex[1], forge_hex[2], forge_hex[3] }
};

static void rgb_to_hex(Rgb c, char out[8])
{
    int r = (int)CLAMP(floor(c.r * 255.0 + 0.5), 0, 255);
    int g = (int)CLAMP(floor(c.g * 255.0 + 0.5), 0, 255);
    int b = (int)CLAMP(floor(c.b * 255.0 + 0.5), 0, 255);
    g_snprintf(out, 8, "#%02x%02x%02x", r, g, b);
}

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

    /* Base hues: red, green and yellow stay in their recognisable bands;
     * the others lean toward the theme's two brightest colours. */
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
        /* c3 is the highlight: bright yellow (index 11) uses it verbatim. */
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

/* ---- state --------------------------------------------------------------- */

typedef struct {
    double x, y, tx, ty, vx, vy;
    double b[4], r[4], rv[4];
    gboolean has_b;
} Pane;

typedef struct {
    double x, y, amp, t;
} Ripple;

struct _MeniscusDesk {
    GtkWidget parent_instance;

    GtkWidget *gl, *term, *bar, *header, *header_start, *where, *header_end, *content, *content_pad;
    GtkWidget *content_child, *clock, *day;
    GtkWidget *swatches[5];
    GtkCssProvider *css;
    GdkDisplay *display;
    GtkWindow *bound_win;
    MeniscusGl *mgl;
    gboolean gl_failed;
    char *theme;
    char *last_clock, *last_day;

    double T;
    float scale;
    int slow;
    double clock_now;
    gint64 last_poke;
    guint tick_id;
    guint clock_id, debug_id;
    int ticks, draws;
    gint64 debug_stamp;
    gboolean debug, reduced;
    Pane panes[2];
    Ripple ripples[8];
    float pal[4][3], target[4][3];
    gint64 prev_tc;
    gboolean compact;
    guint active_id, suspended_id;
    GFileMonitor *state_mon;
};

G_DEFINE_TYPE(MeniscusDesk, meniscus_desk, GTK_TYPE_WIDGET)

struct _MeniscusContent { GtkBox parent_instance; };

enum { SIGNAL_THEME_CHANGED, N_SIGNALS };
static guint signals[N_SIGNALS];

/* The content container fades its top 22 px with an alpha mask, as #out does. */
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

/* ---- CSS ----------------------------------------------------------------- */

static char *make_css(const MeniscusTheme *t)
{
    GString *s = g_string_new(NULL);
    g_string_append(s,
        "meniscus-desk, meniscus-desk * { font-family: \"Martian Mono\", monospace; }\n");
    if (!font_loaded)
        g_string_append(s, "meniscus-desk, meniscus-desk * { font-family: monospace; }\n");
    g_string_append(s,
        "meniscus-desk { color: #fff; font-size: 13px; line-height: 1.7;"
        " font-variation-settings: \"wdth\" 87.5; }\n"
        ".meniscus-term, .meniscus-bar { color: #fff; text-shadow: 0 1px 3px rgba(0,0,0,0.4667); }\n"
        ".meniscus-term { padding: 18px 24px 22px; }\n"
        ".meniscus-header { min-height: 44px; margin-bottom: 6px; }\n"
        ".meniscus-title { font-size: 15px; font-weight: 600; }\n"
        ".meniscus-where { color: rgba(255,255,255,0.79); }\n"
        ".meniscus-content { padding-top: 0; }\n"
        ".meniscus-content-pad { padding-top: 18px; }\n"
        ".meniscus-bar { padding: 6px 12px 6px 26px; }\n"
        ".meniscus-bar.compact { padding-left: 20px; }\n"
        ".meniscus-clock { font-size: 20px; font-weight: 300; font-variant-numeric: tabular-nums; line-height: 1.2; }\n"
        ".meniscus-day { color: rgba(255,255,255,0.79); }\n"
        ".meniscus-swatch { background: none; background-image: none; border: none; outline: none;"
        " box-shadow: none; margin: 0; padding: 11px; min-width: 0; min-height: 0; border-radius: 999px; }\n"
        ".meniscus-disc { border-radius: 999px; box-shadow: inset 0 0 0 1px rgba(255,255,255,0.4); }\n"
        ".meniscus-swatch.selected .meniscus-disc { box-shadow: 0 0 0 2px rgba(0,0,0,0.4), 0 0 0 4px #fff; }\n"
        ".meniscus-swatch:focus-visible { outline: 2px solid #ffe6c8; outline-offset: 2px; }\n"
        "meniscus-desk .forge-dots { opacity: 1; }\n"
        "meniscus-desk .forge-dot { min-width: 12px; min-height: 12px; padding: 0; margin: 8px 4px;"
        " border: none; border-radius: 999px;"
        " background-image: none; outline: none;"
        " box-shadow: inset 0 0 0 0.5px rgba(0,0,0,0.28);"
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
        "meniscus-desk .forge-tab { padding: 3px 6px 3px 10px; border-radius: 9px;"
        " color: rgba(255,255,255,0.68); font-size: 12px; line-height: 1.2;"
        " transition: background-color 140ms, color 140ms; }\n"
        "meniscus-desk .forge-tab:hover { background-color: rgba(255,255,255,0.09); color: #fff; }\n"
        "meniscus-desk .forge-tab.active { background-color: rgba(255,255,255,0.16); color: #fff;"
        " box-shadow: inset 0 0 0 1px rgba(255,255,255,0.18); }\n"
        "meniscus-desk .forge-tab label { min-width: 3em; }\n"
        "meniscus-desk .forge-tab button { min-width: 16px; min-height: 16px; padding: 0; margin-left: 2px;"
        " border-radius: 999px; background: none; background-image: none; border: none;"
        " box-shadow: none; color: rgba(255,255,255,0.60); font-size: 12px; line-height: 1; }\n"
        "meniscus-desk .forge-tab button:hover { background-color: rgba(255,255,255,0.18); color: #fff; }\n"
        "meniscus-desk .meniscus-hdr-btn { min-width: 26px; min-height: 26px; padding: 0 5px; margin: 0;"
        " border-radius: 8px; background: none; background-image: none; border: none;"
        " box-shadow: none; outline: none; color: rgba(255,255,255,0.78);"
        " font-size: 14px; line-height: 1; transition: background-color 140ms, color 140ms; }\n"
        "meniscus-desk .meniscus-hdr-btn:hover { background-color: rgba(255,255,255,0.14); color: #fff; }\n"
        "meniscus-desk .meniscus-hdr-sep { min-width: 1px; min-height: 16px; margin: 0 3px;"
        " background-color: rgba(255,255,255,0.18); }\n"
        "meniscus-desk .meniscus-plus { min-width: 0; min-height: 0; padding: 0 4px;"
        " background: none; border: none; box-shadow: none; color: rgba(255,255,255,0.79);"
        " font-size: 15px; }\n"
        "meniscus-desk paned > separator { min-width: 1px; min-height: 1px; padding: 0; margin: 0;"
        " background-image: none; background-color: rgba(255,255,255,0.20); }\n");

    g_string_append_printf(s,
        "meniscus-desk.nogl { background: linear-gradient(130deg, %s, %s 45%%, %s 75%%, %s); }\n"
        "meniscus-desk.nogl .meniscus-term {"
        " border-radius: 30px; background: rgba(0,0,0,0.4);"
        " box-shadow: inset 0 1px 1px rgba(255,255,255,0.6),"
        " inset 0 0 0 1px rgba(255,255,255,0.2), 0 20px 50px rgba(0,0,0,0.4); }\n"
        "meniscus-desk.nogl .meniscus-bar {"
        " border-radius: 29px; background: rgba(0,0,0,0.4);"
        " box-shadow: inset 0 1px 1px rgba(255,255,255,0.6),"
        " inset 0 0 0 1px rgba(255,255,255,0.2), 0 20px 50px rgba(0,0,0,0.4); }\n",
        t->colours[0], t->colours[1], t->colours[2], t->colours[3]);

    for (int i = 0; i < (int)G_N_ELEMENTS(meniscus_themes); i++) {
        const MeniscusTheme *m = &meniscus_themes[i];
        g_string_append_printf(s,
            "meniscus-desk .meniscus-swatch.%s .meniscus-disc {"
            " background: linear-gradient(135deg, %s 8%%, %s 40%%, %s 70%%, %s); }\n",
            m->name, m->colours[0], m->colours[1], m->colours[2], m->colours[3]);
    }
    return g_string_free(s, FALSE);
}

static void load_css(MeniscusDesk *self)
{
    if (!self->display)
        return;
    const MeniscusTheme *t = find_theme(self->theme);
    if (!t)
        t = &meniscus_themes[0];
    g_autofree char *text = make_css(t);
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
    MeniscusDesk *self = data;
    update_clock(self);
    return G_SOURCE_CONTINUE;
}

/* ---- live state helpers ------------------------------------------------- */

static gboolean reduced_motion(void)
{
    GtkSettings *s = gtk_settings_get_default();
    gboolean v = FALSE;
    if (s)
        g_object_get(s, "gtk-enable-animations", &v, NULL);
    return !v;
}

static gint64 now_us(void)
{
    return g_get_monotonic_time();
}

static gboolean desk_live(MeniscusDesk *self)
{
    GtkRoot *root = gtk_widget_get_root(GTK_WIDGET(self));
    if (!root || !GTK_IS_WINDOW(root) || !gtk_widget_get_mapped(GTK_WIDGET(self)))
        return FALSE;
    return !gtk_window_is_suspended(GTK_WINDOW(root));
}

static gboolean tick_cb(GtkWidget *widget, GdkFrameClock *clock, gpointer data);
static void settings_changed(GtkSettings *settings, GParamSpec *pspec, gpointer data);

static gboolean desk_active(MeniscusDesk *self)
{
    GtkRoot *root = gtk_widget_get_root(GTK_WIDGET(self));
    return desk_live(self) && gtk_window_is_active(GTK_WINDOW(root));
}

static void ensure_tick(MeniscusDesk *self)
{
    if (!self->tick_id && desk_live(self))
        self->tick_id = gtk_widget_add_tick_callback(GTK_WIDGET(self), tick_cb, self, NULL);
    self->prev_tc = 0;
}

void meniscus_desk_poke(MeniscusDesk *self)
{
    g_return_if_fail(MENISCUS_IS_DESK(self));
    self->last_poke = now_us();
    ensure_tick(self);
}

void meniscus_desk_ripple(MeniscusDesk *self, double x, double y, double amp)
{
    g_return_if_fail(MENISCUS_IS_DESK(self));
    if (self->reduced || self->gl_failed || amp <= 0)
        return;
    self->ripples[7] = (Ripple){ x, y, amp, self->clock_now };
    memmove(self->ripples, self->ripples + 1, sizeof(Ripple) * 7);
    meniscus_desk_poke(self);
}

static void pane_limits(MeniscusDesk *self, int i, double *minx, double *maxx,
                        double *miny, double *maxy)
{
    double W = gtk_widget_get_width(GTK_WIDGET(self));
    double H = gtk_widget_get_height(GTK_WIDGET(self));
    const Pane *p = &self->panes[i];
    /* Page: max(60 - cx - hw, min(W - 60 - cx + hw, ...)), same for y. */
    *minx = 60 - p->b[0] - p->b[2];
    *maxx = W - 60 - p->b[0] + p->b[2];
    *miny = 8 - p->b[1] + p->b[3];
    *maxy = H - 60 - p->b[1] + p->b[3];
}

static gboolean over_button(GtkWidget *host, double x, double y)
{
    GtkWidget *hit = gtk_widget_pick(host, x, y, GTK_PICK_DEFAULT);
    for (GtkWidget *w = hit; w && w != host; w = gtk_widget_get_parent(w)) {
        if (GTK_IS_BUTTON(w) || gtk_widget_has_css_class(w, "meniscus-no-drag"))
            return TRUE;
    }
    return FALSE;
}

typedef struct { MeniscusDesk *desk; int pane; double sx, sy, desk_sx, desk_sy, tx, ty; } DragCtx;

static void drag_begin(GtkGestureDrag *g, double x, double y, gpointer data)
{
    DragCtx *d = data;
    GtkWidget *host = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(g));
    if (over_button(host, x, y)) {
        gtk_gesture_set_state(GTK_GESTURE(g), GTK_EVENT_SEQUENCE_DENIED);
        return;
    }
    graphene_point_t pt = GRAPHENE_POINT_INIT((float)x, (float)y), out = GRAPHENE_POINT_INIT(0, 0);
    if (!gtk_widget_compute_point(host, GTK_WIDGET(d->desk), &pt, &out))
        return;
    d->sx = x;
    d->sy = y;
    d->desk_sx = out.x;
    d->desk_sy = out.y;
    d->tx = d->desk->panes[d->pane].tx;
    d->ty = d->desk->panes[d->pane].ty;
    meniscus_desk_poke(d->desk);
}

static gboolean over_pane(MeniscusDesk *self, double x, double y)
{
    GtkWidget *panes[2] = { self->term, self->bar };
    for (int i = 0; i < 2; i++) {
        graphene_rect_t r;
        if (gtk_widget_compute_bounds(panes[i], GTK_WIDGET(self), &r)
            && x >= r.origin.x && x <= r.origin.x + r.size.width
            && y >= r.origin.y && y <= r.origin.y + r.size.height)
            return TRUE;
    }
    return FALSE;
}

static void drag_update(GtkGestureDrag *g, double offset_x, double offset_y, gpointer data)
{
    DragCtx *d = data;
    if (!gtk_gesture_is_active(GTK_GESTURE(g)))
        return;
    if (fabs(offset_x) + fabs(offset_y) < 1.0)
        return;
    GtkWidget *host = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(g));
    graphene_point_t pt = GRAPHENE_POINT_INIT((float)(d->sx + offset_x), (float)(d->sy + offset_y));
    graphene_point_t out = GRAPHENE_POINT_INIT(0, 0);
    if (!gtk_widget_compute_point(host, GTK_WIDGET(d->desk), &pt, &out))
        return;
    double minx, maxx, miny, maxy;
    pane_limits(d->desk, d->pane, &minx, &maxx, &miny, &maxy);
    Pane *p = &d->desk->panes[d->pane];
    p->tx = CLAMP(d->tx + (out.x - d->desk_sx), minx, maxx);
    p->ty = CLAMP(d->ty + (out.y - d->desk_sy), miny, maxy);
    meniscus_desk_poke(d->desk);
}

static void drag_end(GtkGestureDrag *g, double x, double y, gpointer data)
{
    (void)g; (void)x; (void)y; (void)data;
}

static void pane_dblclick(GtkGestureClick *g, int n, double x, double y, gpointer data)
{
    (void)n;
    if (n != 2 || over_button(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(g)), x, y))
        return;
    DragCtx *d = data;
    d->desk->panes[d->pane].tx = 0;
    d->desk->panes[d->pane].ty = 0;
    meniscus_desk_poke(d->desk);
}

static void light_drag_begin(GtkGestureDrag *g, double x, double y, gpointer data)
{
    MeniscusDesk *self = data;
    if (over_pane(self, x, y)) {
        gtk_gesture_set_state(GTK_GESTURE(g), GTK_EVENT_SEQUENCE_DENIED);
        return;
    }
    GdkEvent *ev = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(g));
    if (!ev)
        return;
    GtkWidget *desk = GTK_WIDGET(self);
    GtkNative *native = gtk_widget_get_native(desk);
    GdkSurface *surf = native ? gtk_native_get_surface(native) : NULL;
    if (!surf || !GDK_IS_TOPLEVEL(surf))
        return;
    graphene_point_t pt = GRAPHENE_POINT_INIT(x, y);
    graphene_point_t out;
    if (!gtk_widget_compute_point(desk, GTK_WIDGET(native), &pt, &out))
        return;
    double tx, ty;
    gtk_native_get_surface_transform(native, &tx, &ty);
    GdkDevice *dev = gdk_event_get_device(ev);
    gdk_toplevel_begin_move(GDK_TOPLEVEL(surf), dev, GDK_BUTTON_PRIMARY,
                            out.x + tx, out.y + ty, gdk_event_get_time(ev));
}

static void header_motion(GtkEventControllerMotion *c, double x, double y, gpointer data)
{
    (void)c; (void)x; (void)y;
    MeniscusDesk *self = data;
    gtk_widget_add_css_class(self->header, "header-hover");
    meniscus_desk_poke(self);
}

static void header_leave(GtkEventControllerMotion *c, gpointer data)
{
    (void)c;
    MeniscusDesk *self = data;
    gtk_widget_remove_css_class(self->header, "header-hover");
    meniscus_desk_poke(self);
}

static void desk_motion(GtkEventControllerMotion *c, double x, double y, gpointer data)
{
    (void)c; (void)x; (void)y;
    meniscus_desk_poke(data);
}

static void swatch_clicked(GtkButton *b, gpointer data)
{
    MeniscusDesk *self = data;
    const char *name = g_object_get_data(G_OBJECT(b), "meniscus-theme");
    if (!name || !meniscus_desk_set_theme(self, name))
        return;
    graphene_rect_t r;
    if (gtk_widget_compute_bounds(GTK_WIDGET(b), GTK_WIDGET(self), &r))
        meniscus_desk_ripple(self, r.origin.x + r.size.width / 2,
                             r.origin.y + r.size.height / 2, 1.3);
    else
        meniscus_desk_poke(self);
    if (self->content_child)
        gtk_widget_grab_focus(self->content_child);
}

/* ---- GL ----------------------------------------------------------------- */

static void fail_gl(MeniscusDesk *self, const char *why)
{
    if (self->gl_failed)
        return;
    self->gl_failed = TRUE;
    g_clear_pointer(&self->mgl, meniscus_gl_free);
    gtk_widget_add_css_class(GTK_WIDGET(self), "nogl");
    gtk_widget_set_visible(self->gl, FALSE);
    g_warning("meniscus: GL unavailable (%s); using the plain fallback", why ? why : "unknown");
}

static void gl_realize(GtkGLArea *area, gpointer data)
{
    MeniscusDesk *self = data;
    GError *err = NULL;
    gtk_gl_area_make_current(area);
    self->mgl = meniscus_gl_new(&err);
    if (!self->mgl) {
        fail_gl(self, err ? err->message : "no context");
        g_clear_error(&err);
        return;
    }
    gtk_widget_queue_draw(GTK_WIDGET(self));
    /* The page's step-down: scale starts at MIN(surface scale, 1.5). */
    GdkSurface *surf = gtk_native_get_surface(GTK_NATIVE(gtk_widget_get_root(GTK_WIDGET(self))));
    double ss = surf ? gdk_surface_get_scale(surf) : 1.0;
    if (ss <= 0)
        ss = 1.0;
    self->scale = MIN((float)ss, 1.5f);
}

static void fill_scene(MeniscusDesk *self, MeniscusScene *scene)
{
    memset(scene, 0, sizeof(*scene));
    scene->width = (float)gtk_widget_get_width(GTK_WIDGET(self));
    scene->height = (float)gtk_widget_get_height(GTK_WIDGET(self));
    scene->scale = self->scale;
    scene->time = (float)self->T;
    memcpy(scene->palette, self->pal, sizeof(self->pal));

    for (int i = 0; i < 2; i++) {
        const Pane *p = &self->panes[i];
        double vx = self->reduced ? 0 : p->vx, vy = self->reduced ? 0 : p->vy;
        double sv = CLAMP(vx * 0.012, -16, 16), sh = CLAMP(vy * 0.012, -16, 16);
        double ax = fabs(sv), ay = fabs(sh);
        scene->panes[i] = (MeniscusPane){
            (float)(p->r[0] + p->x), (float)(p->r[1] + p->y),
            (float)(p->r[2] + ax - ay * 0.5), (float)(p->r[3] + ay - ax * 0.5),
            (float)(i ? 29 : 30)
        };
    }
    for (int i = 0; i < 8; i++) {
        const Ripple *r = &self->ripples[i];
        double age = self->clock_now - r->t;
        if (r->amp > 0 && age >= 0 && age < 3.0)
            scene->ripples[i] = (MeniscusRipple){ (float)r->x, (float)r->y, (float)age, (float)r->amp };
    }
}

static gboolean gl_render(GtkGLArea *area, GdkGLContext *ctx, gpointer data)
{
    (void)ctx;
    MeniscusDesk *self = data;
    self->draws++;
    if (!self->mgl) {
        fail_gl(self, "no renderer");
        return TRUE;
    }
    const GError *e = gtk_gl_area_get_error(area);
    if (e) {
        fail_gl(self, e->message);
        return TRUE;
    }
    gtk_gl_area_make_current(area);
    gtk_gl_area_attach_buffers(area);
    GLint fbo = 0;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &fbo);
    GdkSurface *surf = gtk_native_get_surface(GTK_NATIVE(gtk_widget_get_root(GTK_WIDGET(self))));
    double ss = surf ? gdk_surface_get_scale(surf) : 1.0;
    if (ss <= 0)
        ss = 1.0;
    int w = gtk_widget_get_width(GTK_WIDGET(area)), h = gtk_widget_get_height(GTK_WIDGET(area));
    int tw = MAX(1, (int)lround(w * ss)), th = MAX(1, (int)lround(h * ss));
    MeniscusScene scene;
    fill_scene(self, &scene);
    meniscus_gl_draw(self->mgl, &scene, (unsigned)fbo, tw, th);
    return TRUE;
}

static void gl_unrealize(GtkGLArea *area, gpointer data)
{
    MeniscusDesk *self = data;
    gtk_gl_area_make_current(area);
    g_clear_pointer(&self->mgl, meniscus_gl_free);
}

/* ---- tick --------------------------------------------------------------- */

static gboolean tick_cb(GtkWidget *widget, GdkFrameClock *clock, gpointer data)
{
    (void)clock;
    MeniscusDesk *self = data;
    self->ticks++;
    if (!desk_live(self)) {
        self->tick_id = 0;
        return G_SOURCE_REMOVE;
    }

    gint64 us = now_us();
    double raw = self->last_poke ? 0 : 0; /* frame interval below */
    /* Keep the frame interval in clock_now: last frame's timestamp is derived
     * from the tick callback's frame clock when available. */
    gint64 tc = gtk_widget_get_frame_clock(widget) ?
                gdk_frame_clock_get_frame_time(gtk_widget_get_frame_clock(widget)) : us;
    raw = self->prev_tc ? (tc - self->prev_tc) / 1000.0 : 16.7;
    self->prev_tc = tc;
    if (raw < 0)
        raw = 16.7;
    double dt = CLAMP(raw / 1000.0, 0.001, 0.033);
    self->clock_now += MIN(raw, 100) / 1000.0;

    const MeniscusTheme *t = find_theme(self->theme);
    if (!t)
        t = &meniscus_themes[0];
    Rgb want[4];
    for (int i = 0; i < 4; i++)
        want[i] = rgb_hex(t->colours[i]);
    double fade = self->reduced ? 1.0 : MIN(1.0, dt * 4.0);
    gboolean fading = FALSE;
    for (int i = 0; i < 4; i++)
        for (int j = 0; j < 3; j++) {
            float v = (float)want[i].r, g = (float)want[i].g, b = (float)want[i].b;
            float target[3] = { v, g, b };
            self->pal[i][j] += (target[j] - self->pal[i][j]) * (float)fade;
            if (fabs(target[j] - self->pal[i][j]) > 0.001f)
                fading = TRUE;
        }

    double idle = (us - self->last_poke) / 1000000.0;
    double speed = 0;
    if (!self->reduced && !self->gl_failed && desk_active(self) && idle < POKE_IDLE_S + POKE_EASE_S) {
        if (idle <= POKE_IDLE_S)
            speed = 1.0;
        else
            speed = 1.0 - (idle - POKE_IDLE_S) / POKE_EASE_S;
    }
    if (!self->reduced && !self->gl_failed)
        self->T += dt * speed;

    gboolean moving = FALSE;
    for (int i = 0; i < 2; i++) {
        Pane *p = &self->panes[i];
        if (self->reduced) {
            p->x = p->tx; p->y = p->ty; p->vx = p->vy = 0;
            for (int k = 0; k < 4; k++) { p->r[k] = p->b[k]; p->rv[k] = 0; }
        } else {
            p->vx += ((p->tx - p->x) * 260 - p->vx * 21) * dt;
            p->vy += ((p->ty - p->y) * 260 - p->vy * 21) * dt;
            p->x += p->vx * dt;
            p->y += p->vy * dt;
            for (int k = 0; k < 4; k++) {
                p->rv[k] += ((p->b[k] - p->r[k]) * 300 - p->rv[k] * 25) * dt;
                p->r[k] += p->rv[k] * dt;
            }
            if (fabs(p->tx - p->x) > 0.002 || fabs(p->ty - p->y) > 0.002
                || fabs(p->vx) > 0.002 || fabs(p->vy) > 0.002
                || fabs(p->rv[0]) > 0.002 || fabs(p->rv[1]) > 0.002
                || fabs(p->rv[2]) > 0.002 || fabs(p->rv[3]) > 0.002)
                moving = TRUE;
            else {
                p->x = p->tx; p->y = p->ty; p->vx = p->vy = 0;
                for (int k = 0; k < 4; k++) { p->r[k] = p->b[k]; p->rv[k] = 0; }
            }
        }
    }

    gboolean rippling = FALSE;
    for (int i = 0; i < 8; i++)
        if (self->ripples[i].amp > 0 && self->clock_now - self->ripples[i].t < 3.0)
            rippling = TRUE;
        else
            self->ripples[i].amp = 0;

    if (!self->gl_failed) {
        if (raw < 250) {
            self->slow = raw > 26 ? self->slow + 1 : MAX(0, self->slow - 2);
            if (self->slow > 50 && self->scale > 0.6f) {
                self->scale = MAX(0.6f, self->scale * 0.8f);
                self->slow = 0;
            }
        }
        gtk_gl_area_queue_render(GTK_GL_AREA(self->gl));
    }
    if (moving)
        gtk_widget_queue_allocate(GTK_WIDGET(self));

    if (speed <= 0 && !moving && !fading && !rippling) {
        self->tick_id = 0;
        return G_SOURCE_REMOVE;
    }
    return G_SOURCE_CONTINUE;
}

static gboolean debug_cb(gpointer data)
{
    MeniscusDesk *self = data;
    g_print("MENISCUS_DEBUG ticks=%d draws=%d T=%.2f scale=%.2f "
            "term=(%.1f,%.1f,%.1f,%.1f) bar=(%.1f,%.1f,%.1f,%.1f) theme=%s active=%d tick=%d\n",
            self->ticks, self->draws, self->T, self->scale,
            self->panes[0].r[0] + self->panes[0].x,
            self->panes[0].r[1] + self->panes[0].y,
            self->panes[0].r[2], self->panes[0].r[3],
            self->panes[1].r[0] + self->panes[1].x,
            self->panes[1].r[1] + self->panes[1].y,
            self->panes[1].r[2], self->panes[1].r[3],
            self->theme, desk_active(self), self->tick_id != 0);
    fflush(stdout);
    self->ticks = self->draws = 0;
    return G_SOURCE_CONTINUE;
}

/* ---- widget ------------------------------------------------------------- */

static void meniscus_desk_snapshot(GtkWidget *widget, GtkSnapshot *snapshot)
{
    MeniscusDesk *self = MENISCUS_DESK(widget);
    gtk_widget_snapshot_child(widget, self->gl, snapshot);
    gtk_widget_snapshot_child(widget, self->term, snapshot);
    gtk_widget_snapshot_child(widget, self->bar, snapshot);
}

static void meniscus_desk_size_allocate(GtkWidget *widget, int width, int height, int baseline)
{
    MeniscusDesk *self = MENISCUS_DESK(widget);
    GTK_WIDGET_CLASS(meniscus_desk_parent_class)->size_allocate(widget, width, height, baseline);

    gtk_widget_allocate(self->gl, width, height, baseline, NULL);

    double pad = CLAMP(width * 0.032, 16.0, 40.0);
    double avail_w = MAX(0.0, width - 2 * pad);
    double avail_h = MAX(0.0, height - 2 * pad);

    gboolean compact = width <= 560;
    if (compact != self->compact) {
        self->compact = compact;
        gtk_widget_set_visible(self->day, !compact);
        gtk_box_set_spacing(GTK_BOX(self->bar), compact ? 10 : 20);
        if (compact)
            gtk_widget_add_css_class(self->bar, "compact");
        else
            gtk_widget_remove_css_class(self->bar, "compact");
    }

    int bmin = 0, bnat = 0, hmin = 0, hnat = 0;
    gtk_widget_measure(self->bar, GTK_ORIENTATION_HORIZONTAL, -1, &bmin, &bnat, NULL, NULL);
    gtk_widget_measure(self->bar, GTK_ORIENTATION_VERTICAL, -1, &hmin, &hnat, NULL, NULL);
    double bar_w = MAX(1.0, (double)bnat);
    double bar_h = MAX(1.0, (double)hnat);

    /* The page stops at 920x600; a terminal grows with its window, from the
     * page's own rectangles at 1000x720. */
    double term_w = MAX(1.0, MAX(MIN(920.0, avail_w), width - 80.0));
    double term_h = MAX(1.0, avail_h - 20.0 - bar_h);
    double group_y = (height - (term_h + 20.0 + bar_h)) / 2.0;
    double term_x = (width - term_w) / 2.0;
    double bar_x = (width - bar_w) / 2.0;
    double bar_y = group_y + term_h + 20.0;

    double base[2][4] = {
        { term_x + term_w / 2, group_y + term_h / 2, term_w / 2, term_h / 2 },
        { bar_x + bar_w / 2, bar_y + bar_h / 2, bar_w / 2, bar_h / 2 }
    };
    for (int i = 0; i < 2; i++) {
        Pane *p = &self->panes[i];
        for (int k = 0; k < 4; k++)
            p->b[k] = base[i][k];
        if (!p->has_b) {
            p->has_b = TRUE;
            for (int k = 0; k < 4; k++)
                p->r[k] = p->b[k];
        }
        double minx, maxx, miny, maxy;
        pane_limits(self, i, &minx, &maxx, &miny, &maxy);
        p->tx = CLAMP(p->tx, MIN(minx, maxx), MAX(minx, maxx));
        p->ty = CLAMP(p->ty, MIN(miny, maxy), MAX(miny, maxy));
    }

    gtk_widget_allocate(self->term, (int)lround(term_w), (int)lround(term_h), baseline,
                        gsk_transform_translate(NULL,
                            &GRAPHENE_POINT_INIT((float)(term_x + self->panes[0].x),
                                                 (float)(group_y + self->panes[0].y))));
    gtk_widget_allocate(self->bar, (int)lround(bar_w), (int)lround(bar_h), baseline,
                        gsk_transform_translate(NULL,
                            &GRAPHENE_POINT_INIT((float)(bar_x + self->panes[1].x),
                                                 (float)(bar_y + self->panes[1].y))));
}

static void active_changed(GtkWindow *win, GParamSpec *pspec, gpointer data)
{
    (void)win; (void)pspec;
    meniscus_desk_poke(data);
}

static void disconnect_window_signals(MeniscusDesk *self)
{
    if (self->bound_win) {
        if (self->active_id) {
            g_signal_handler_disconnect(self->bound_win, self->active_id);
            self->active_id = 0;
        }
        if (self->suspended_id) {
            g_signal_handler_disconnect(self->bound_win, self->suspended_id);
            self->suspended_id = 0;
        }
        g_object_remove_weak_pointer(G_OBJECT(self->bound_win), (gpointer *)&self->bound_win);
        self->bound_win = NULL;
    }
}

static void meniscus_desk_map(GtkWidget *widget)
{
    MeniscusDesk *self = MENISCUS_DESK(widget);
    GTK_WIDGET_CLASS(meniscus_desk_parent_class)->map(widget);
    GtkRoot *root = gtk_widget_get_root(widget);
    if (root && GTK_IS_WINDOW(root) && self->bound_win != GTK_WINDOW(root)) {
        disconnect_window_signals(self);
        self->bound_win = GTK_WINDOW(root);
        g_object_add_weak_pointer(G_OBJECT(self->bound_win), (gpointer *)&self->bound_win);
        self->active_id = g_signal_connect(self->bound_win, "notify::is-active",
                                           G_CALLBACK(active_changed), self);
        self->suspended_id = g_signal_connect(self->bound_win, "notify::suspended",
                                              G_CALLBACK(active_changed), self);
    }
    self->last_poke = now_us();
    ensure_tick(self);
}

static void meniscus_desk_unmap(GtkWidget *widget)
{
    MeniscusDesk *self = MENISCUS_DESK(widget);
    disconnect_window_signals(self);
    if (self->tick_id) {
        gtk_widget_remove_tick_callback(widget, self->tick_id);
        self->tick_id = 0;
    }
    GTK_WIDGET_CLASS(meniscus_desk_parent_class)->unmap(widget);
}

static void meniscus_desk_dispose(GObject *obj)
{
    MeniscusDesk *self = MENISCUS_DESK(obj);
    disconnect_window_signals(self);
    GtkSettings *settings = gtk_settings_get_default();
    if (settings)
        g_signal_handlers_disconnect_by_func(settings, settings_changed, self);
    if (self->tick_id) {
        gtk_widget_remove_tick_callback(GTK_WIDGET(self), self->tick_id);
        self->tick_id = 0;
    }
    g_clear_handle_id(&self->clock_id, g_source_remove);
    g_clear_handle_id(&self->debug_id, g_source_remove);
    g_clear_object(&self->state_mon);
    g_clear_pointer(&self->gl, gtk_widget_unparent);
    g_clear_pointer(&self->term, gtk_widget_unparent);
    g_clear_pointer(&self->bar, gtk_widget_unparent);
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
    wc->map = meniscus_desk_map;
    wc->unmap = meniscus_desk_unmap;
    gtk_widget_class_set_css_name(wc, "meniscus-desk");

    signals[SIGNAL_THEME_CHANGED] = g_signal_new("theme-changed",
        G_TYPE_FROM_CLASS(klass), G_SIGNAL_RUN_LAST, 0, NULL, NULL, NULL,
        G_TYPE_NONE, 1, G_TYPE_STRING);
}

static void settings_changed(GtkSettings *settings, GParamSpec *pspec, gpointer data)
{
    (void)settings; (void)pspec;
    MeniscusDesk *self = data;
    self->reduced = reduced_motion();
    meniscus_desk_poke(self);
}

static void attach_pane_gestures(MeniscusDesk *self, GtkWidget *host, int pane)
{
    DragCtx *d = g_new0(DragCtx, 1);
    d->desk = self;
    d->pane = pane;
    g_object_set_data_full(G_OBJECT(host), "meniscus-drag", d, g_free);

    GtkGesture *drag = gtk_gesture_drag_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(drag), GDK_BUTTON_PRIMARY);
    g_signal_connect(drag, "drag-begin", G_CALLBACK(drag_begin), d);
    g_signal_connect(drag, "drag-update", G_CALLBACK(drag_update), d);
    g_signal_connect(drag, "drag-end", G_CALLBACK(drag_end), d);
    gtk_widget_add_controller(host, GTK_EVENT_CONTROLLER(drag));

    GtkGesture *click = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), GDK_BUTTON_PRIMARY);
    g_signal_connect(click, "pressed", G_CALLBACK(pane_dblclick), d);
    gtk_widget_add_controller(host, GTK_EVENT_CONTROLLER(click));
}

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
    if (saved && g_strcmp0(saved, self->theme) != 0) {
        if (meniscus_desk_set_theme(self, saved)) {
            int w = gtk_widget_get_width(GTK_WIDGET(self));
            int h = gtk_widget_get_height(GTK_WIDGET(self));
            meniscus_desk_ripple(self, w * 0.5, h * 0.5, 1.3);
        }
    }
}

static void meniscus_desk_init(MeniscusDesk *self)
{
    meniscus_load_font();
    self->T = T_START;
    self->scale = 1.0f;
    self->debug = g_getenv("FORGE_MENISCUS_DEBUG") != NULL;
    self->reduced = reduced_motion();
    self->last_poke = now_us();
    GdkDisplay *dpy = gdk_display_get_default();
    self->display = dpy ? g_object_ref(dpy) : NULL;
    self->css = gtk_css_provider_new();
    if (self->display)
        gtk_style_context_add_provider_for_display(self->display, GTK_STYLE_PROVIDER(self->css),
                                                   GTK_STYLE_PROVIDER_PRIORITY_APPLICATION + 1);
    char *saved = load_saved_theme();
    self->theme = saved ? saved : g_strdup("reef");
    const MeniscusTheme *t = find_theme(self->theme);
    for (int i = 0; i < 4; i++) {
        Rgb c = rgb_hex(t->colours[i]);
        self->pal[i][0] = self->target[i][0] = (float)c.r;
        self->pal[i][1] = self->target[i][1] = (float)c.g;
        self->pal[i][2] = self->target[i][2] = (float)c.b;
    }
    load_css(self);

    /* The flowing light fills the whole desk. */
    self->gl = gtk_gl_area_new();
    gtk_gl_area_set_allowed_apis(GTK_GL_AREA(self->gl), GDK_GL_API_GLES);
    gtk_gl_area_set_has_depth_buffer(GTK_GL_AREA(self->gl), FALSE);
    gtk_gl_area_set_auto_render(GTK_GL_AREA(self->gl), FALSE);
    gtk_widget_set_hexpand(self->gl, TRUE);
    gtk_widget_set_vexpand(self->gl, TRUE);
    gtk_widget_set_parent(self->gl, GTK_WIDGET(self));
    if (g_getenv("FORGE_MENISCUS_NOGL")) {
        fail_gl(self, "FORGE_MENISCUS_NOGL");
    } else {
        g_signal_connect(self->gl, "realize", G_CALLBACK(gl_realize), self);
        g_signal_connect(self->gl, "render", G_CALLBACK(gl_render), self);
        g_signal_connect(self->gl, "unrealize", G_CALLBACK(gl_unrealize), self);
    }

    /* Upper piece: the terminal glass. */
    self->term = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_add_css_class(self->term, "meniscus-term");
    gtk_widget_set_parent(self->term, GTK_WIDGET(self));

    self->header = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12);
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

    /* Lower piece: clock, date and five theme discs. */
    self->bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 20);
    gtk_widget_add_css_class(self->bar, "meniscus-bar");
    gtk_widget_set_parent(self->bar, GTK_WIDGET(self));
    self->clock = gtk_label_new("00:00");
    gtk_widget_add_css_class(self->clock, "meniscus-clock");
    gtk_widget_set_valign(self->clock, GTK_ALIGN_CENTER);
    self->day = gtk_label_new("");
    gtk_widget_add_css_class(self->day, "meniscus-day");
    gtk_widget_set_valign(self->day, GTK_ALIGN_CENTER);
    GtkWidget *sw = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_widget_set_valign(sw, GTK_ALIGN_CENTER);
    gtk_box_append(GTK_BOX(self->bar), self->clock);
    gtk_box_append(GTK_BOX(self->bar), self->day);
    gtk_box_append(GTK_BOX(self->bar), sw);
    for (int i = 0; i < (int)G_N_ELEMENTS(meniscus_themes); i++) {
        const MeniscusTheme *m = &meniscus_themes[i];
        GtkWidget *b = gtk_button_new();
        gtk_widget_add_css_class(b, "meniscus-swatch");
        gtk_widget_add_css_class(b, m->name);
        if (g_strcmp0(m->name, self->theme) == 0)
            gtk_widget_add_css_class(b, "selected");
        gtk_widget_set_size_request(b, 44, 44);
        gtk_widget_set_valign(b, GTK_ALIGN_CENTER);
        gtk_widget_set_focus_on_click(b, FALSE);
        gtk_widget_set_tooltip_text(b, m->name);
        g_object_set_data(G_OBJECT(b), "meniscus-theme", (gpointer)m->name);
        GtkWidget *disc = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
        gtk_widget_add_css_class(disc, "meniscus-disc");
        gtk_widget_set_size_request(disc, 22, 22);
        gtk_button_set_child(GTK_BUTTON(b), disc);
        g_signal_connect(b, "clicked", G_CALLBACK(swatch_clicked), self);
        gtk_box_append(GTK_BOX(sw), b);
        self->swatches[i] = b;
    }
    update_clock(self);

    attach_pane_gestures(self, self->header, 0);
    attach_pane_gestures(self, self->bar, 1);

    GtkEventController *motion = gtk_event_controller_motion_new();
    g_signal_connect(motion, "enter", G_CALLBACK(header_motion), self);
    g_signal_connect(motion, "motion", G_CALLBACK(header_motion), self);
    g_signal_connect(motion, "leave", G_CALLBACK(header_leave), self);
    gtk_widget_add_controller(self->header, motion);

    motion = gtk_event_controller_motion_new();
    g_signal_connect(motion, "motion", G_CALLBACK(desk_motion), self);
    gtk_widget_add_controller(GTK_WIDGET(self), motion);

    GtkGesture *light = gtk_gesture_drag_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(light), GDK_BUTTON_PRIMARY);
    g_signal_connect(light, "drag-begin", G_CALLBACK(light_drag_begin), self);
    gtk_widget_add_controller(GTK_WIDGET(self), GTK_EVENT_CONTROLLER(light));

    GtkSettings *settings = gtk_settings_get_default();
    if (settings) {
        g_signal_connect(settings, "notify::gtk-enable-animations",
                         G_CALLBACK(settings_changed), self);
    }
    self->clock_id = g_timeout_add_seconds(1, clock_cb, self);
    {
        g_autofree char *dir = g_build_filename(g_get_user_state_dir(), "forge", NULL);
        g_mkdir_with_parents(dir, 0755);
        g_autoptr(GFile) df = g_file_new_for_path(dir);
        self->state_mon = g_file_monitor_directory(df, G_FILE_MONITOR_WATCH_MOVES, NULL, NULL);
        if (self->state_mon)
            g_signal_connect(self->state_mon, "changed", G_CALLBACK(on_state_changed), self);
    }
    if (self->debug) {
        self->debug_stamp = now_us();
        self->debug_id = g_timeout_add_seconds(1, debug_cb, self);
        debug_cb(self);
    }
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

const char *meniscus_desk_get_theme(MeniscusDesk *desk)
{
    g_return_val_if_fail(MENISCUS_IS_DESK(desk), "reef");
    return desk->theme;
}

gboolean meniscus_desk_set_theme(MeniscusDesk *desk, const char *name)
{
    g_return_val_if_fail(MENISCUS_IS_DESK(desk), FALSE);
    const MeniscusTheme *t = find_theme(name);
    if (!t)
        return FALSE;
    g_free(desk->theme);
    desk->theme = g_strdup(t->name);
    load_css(desk);
    for (int i = 0; i < (int)G_N_ELEMENTS(meniscus_themes); i++) {
        gboolean selected = g_strcmp0(meniscus_themes[i].name, desk->theme) == 0;
        if (selected)
            gtk_widget_add_css_class(desk->swatches[i], "selected");
        else
            gtk_widget_remove_css_class(desk->swatches[i], "selected");
    }
    save_theme(desk->theme);
    if (desk->reduced) {
        for (int i = 0; i < 4; i++) {
            Rgb c = rgb_hex(t->colours[i]);
            desk->pal[i][0] = (float)c.r;
            desk->pal[i][1] = (float)c.g;
            desk->pal[i][2] = (float)c.b;
        }
        if (!desk->gl_failed)
            gtk_gl_area_queue_render(GTK_GL_AREA(desk->gl));
    }
    meniscus_desk_poke(desk);
    g_signal_emit(desk, signals[SIGNAL_THEME_CHANGED], 0, desk->theme);
    return TRUE;
}

void meniscus_desk_refresh_forge_accent(MeniscusDesk *desk)
{
    g_return_if_fail(MENISCUS_IS_DESK(desk));
    if (g_strcmp0(desk->theme, "forge") != 0)
        return;
    load_css(desk);
    if (desk->reduced) {
        meniscus_theme_raw_palette("forge", desk->pal);
        if (!desk->gl_failed)
            gtk_gl_area_queue_render(GTK_GL_AREA(desk->gl));
    }
    meniscus_desk_poke(desk);
    g_signal_emit(desk, signals[SIGNAL_THEME_CHANGED], 0, desk->theme);
}
