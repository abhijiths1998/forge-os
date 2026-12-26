#include "theme.h"

#include <json-glib/json-glib.h>
#include <math.h>
#include <string.h>

char *forge_config_path(const char *name)
{
    return g_build_filename(g_get_user_config_dir(), "forge", name, NULL);
}

static gboolean parse_hex(const char *s, GdkRGBA *out)
{
    /* Only "#rrggbb": gdk_rgba_parse would also take names and rgb(). */
    if (!s || s[0] != '#' || strlen(s) != 7)
        return FALSE;
    return gdk_rgba_parse(out, s);
}

static GdkRGBA hex(const char *s)
{
    GdkRGBA c;
    gdk_rgba_parse(&c, s);
    return c;
}

static JsonObject *parse_object(const char *json, GError **error)
{
    g_autoptr(JsonParser) parser = json_parser_new();
    if (!json_parser_load_from_data(parser, json, -1, error))
        return NULL;
    JsonNode *root = json_parser_get_root(parser);
    if (!root || !JSON_NODE_HOLDS_OBJECT(root)) {
        g_set_error_literal(error, JSON_PARSER_ERROR, JSON_PARSER_ERROR_INVALID_DATA,
                            "expected a JSON object");
        return NULL;
    }
    return json_object_ref(json_node_get_object(root));
}

static gboolean get_number(JsonObject *o, const char *key, double *out)
{
    JsonNode *n = json_object_get_member(o, key);
    if (!n || !JSON_NODE_HOLDS_VALUE(n))
        return FALSE;
    GType t = json_node_get_value_type(n);
    if (t != G_TYPE_INT64 && t != G_TYPE_DOUBLE)
        return FALSE;
    *out = json_node_get_double(n);
    return TRUE;
}

void forge_theme_defaults(ForgeTheme *theme)
{
    theme->dark = TRUE;
    gdk_rgba_parse(&theme->accent, FORGE_DEFAULT_ACCENT);
    theme->opacity = FORGE_DEFAULT_OPACITY;
    theme->classic = FALSE;
}

gboolean forge_theme_parse(const char *json, ForgeTheme *theme, GError **error)
{
    forge_theme_defaults(theme);
    g_autoptr(JsonObject) o = parse_object(json, error);
    if (!o)
        return FALSE;

    JsonNode *dark = json_object_get_member(o, "dark");
    if (dark && JSON_NODE_HOLDS_VALUE(dark) && json_node_get_value_type(dark) == G_TYPE_BOOLEAN)
        theme->dark = json_node_get_boolean(dark);

    JsonNode *accent = json_object_get_member(o, "accent");
    if (accent && JSON_NODE_HOLDS_VALUE(accent) && json_node_get_value_type(accent) == G_TYPE_STRING) {
        GdkRGBA c;
        if (parse_hex(json_node_get_string(accent), &c))
            theme->accent = c;
    }

    double op;
    if (get_number(o, "terminalOpacity", &op))
        theme->opacity = (int)CLAMP(op + 0.5, 0, 100);

    JsonNode *pal = json_object_get_member(o, "terminalPalette");
    if (pal && JSON_NODE_HOLDS_VALUE(pal) && json_node_get_value_type(pal) == G_TYPE_STRING)
        theme->classic = !g_strcmp0(json_node_get_string(pal), "classic");
    return TRUE;
}

gboolean forge_theme_load(const char *path, ForgeTheme *theme)
{
    g_autofree char *data = NULL;
    if (!g_file_get_contents(path, &data, NULL, NULL) || !forge_theme_parse(data, theme, NULL)) {
        forge_theme_defaults(theme);
        return FALSE;
    }
    return TRUE;
}

static GdkRGBA mix(GdkRGBA a, GdkRGBA b, double t)
{
    GdkRGBA c = { a.red + (b.red - a.red) * t, a.green + (b.green - a.green) * t,
                  a.blue + (b.blue - a.blue) * t, 1.0 };
    return c;
}

/* --- The palette from the accent (docs/terminal-palette.md) ------------ */

typedef struct {
    int r, g, b;
} Rgb8;

static int to_byte(double v)
{
    return (int)CLAMP(floor(v * 255.0 + 0.5), 0, 255);
}

static double hsl_channel(double p, double q, double t)
{
    if (t < 0)
        t += 1;
    if (t > 1)
        t -= 1;
    if (t < 1.0 / 6)
        return p + (q - p) * 6 * t;
    if (t < 1.0 / 2)
        return q;
    if (t < 2.0 / 3)
        return p + (q - p) * (2.0 / 3 - t) * 6;
    return p;
}

/* HSL (degrees, percent, percent) to 8-bit RGB, as CSS does it. */
static Rgb8 hsl_bytes(double h, double s, double l)
{
    s /= 100;
    l /= 100;
    if (s == 0)
        return (Rgb8){ to_byte(l), to_byte(l), to_byte(l) };
    double q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    double p = 2 * l - q, k = h / 360;
    return (Rgb8){ to_byte(hsl_channel(p, q, k + 1.0 / 3)), to_byte(hsl_channel(p, q, k)),
                   to_byte(hsl_channel(p, q, k - 1.0 / 3)) };
}

static double lin(int v)
{
    double c = v / 255.0;
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

static double luminance(Rgb8 c)
{
    return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
}

static double contrast(Rgb8 a, Rgb8 b)
{
    double la = luminance(a), lb = luminance(b);
    return (MAX(la, lb) + 0.05) / (MIN(la, lb) + 0.05);
}

typedef struct {
    double h, s, l;
} Hsl;

/* Moves the lightness away from the background until the colour reads. */
static Hsl readable(Hsl c, Rgb8 back, gboolean dark, double target)
{
    for (int steps = 0; steps < 100 && contrast(hsl_bytes(c.h, c.s, c.l), back) < target; steps++)
        c.l = dark ? MIN(100, c.l + 1) : MAX(0, c.l - 1);
    return c;
}

static GdkRGBA rgba(Rgb8 c)
{
    return (GdkRGBA){ c.r / 255.0, c.g / 255.0, c.b / 255.0, 1.0 };
}

void forge_ansi_for(const GdkRGBA *accent, gboolean dark, GdkRGBA *bg_out, GdkRGBA *fg_out, GdkRGBA ansi[16])
{
    /* The accent's HSL hue and saturation, from its 8-bit values. */
    double r = to_byte(accent->red) / 255.0, g = to_byte(accent->green) / 255.0,
           b = to_byte(accent->blue) / 255.0;
    double hi = MAX(r, MAX(g, b)), lo = MIN(r, MIN(g, b)), H = 0, S = 0;
    if (hi != lo) {
        double d = hi - lo, l = (hi + lo) / 2;
        S = (l > 0.5 ? d / (2 - hi - lo) : d / (hi + lo)) * 100;
        if (hi == r)
            H = (g - b) / d + (g < b ? 6 : 0);
        else if (hi == g)
            H = (b - r) / d + 2;
        else
            H = (r - g) / d + 4;
        H *= 60;
    }
    double k = S < 10 ? 0 : 1; /* a grey accent: neutral surfaces */
#define TOWARD(base) (k == 0 ? (base) : fmod((base) + CLAMP((fmod(H - (base) + 540, 360) - 180) / 2, -25, 25), 360))

    Hsl bg, fg, start[9], white;
    if (dark) {
        bg = (Hsl){ H, 23 * k, 13.7 };
        fg = (Hsl){ H, 30 * k, 93 };
        Hsl s[9] = { { H, 20 * k, 22 }, { 355, 80, 70 }, { 140, 50, 66 }, { 40, 80, 70 },
                     { TOWARD(222), 85, 74 }, { TOWARD(295), 65, 76 }, { TOWARD(185), 60, 68 },
                     { H, 18 * k, 82 }, { H, 14 * k, 46 } };
        memcpy(start, s, sizeof s);
        white = (Hsl){ H, 30 * k, 97 };
    } else {
        bg = (Hsl){ H, 30 * k, 96 };
        fg = (Hsl){ H, 25 * k, 18 };
        Hsl s[9] = { { H, 25 * k, 20 }, { 355, 70, 44 }, { 140, 55, 30 }, { 38, 85, 34 },
                     { TOWARD(222), 70, 46 }, { TOWARD(295), 50, 44 }, { TOWARD(185), 75, 30 },
                     { H, 15 * k, 40 }, { H, 12 * k, 56 } };
        memcpy(start, s, sizeof s);
        white = (Hsl){ H, 30 * k, 99 };
    }
#undef TOWARD
    int exempt = dark ? 0 : 15;
    Rgb8 back = hsl_bytes(bg.h, bg.s, bg.l);
#define TARGET(i) ((i) == exempt ? 0.0 : ((i) == 8 ? 3.0 : 4.5))
    Hsl out[16];
    for (int i = 0; i < 9; i++)
        out[i] = readable(start[i], back, dark, TARGET(i));
    /* The bright colours start from the normal ones' final lightness, so the
     * two never come out the same. */
    for (int i = 1; i < 7; i++) {
        Hsl c = out[i];
        c.l = dark ? MIN(95, c.l + 8) : MAX(5, c.l - 6);
        out[i + 8] = readable(c, back, dark, TARGET(i + 8));
    }
    out[15] = readable(white, back, dark, TARGET(15));
#undef TARGET

    for (int i = 0; i < 16; i++)
        ansi[i] = rgba(hsl_bytes(out[i].h, out[i].s, out[i].l));
    *bg_out = rgba(back);
    *fg_out = rgba(hsl_bytes(fg.h, fg.s, fg.l));
}

void forge_palette_for(const ForgeTheme *theme, ForgePalette *p)
{
    if (!theme->classic) {
        forge_ansi_for(&theme->accent, theme->dark, &p->bg, &p->fg, p->ansi);
        p->cursor_fg = p->bg;
        p->cursor = theme->accent;
        p->selection = mix(p->bg, theme->accent, 0.38);
        p->bg.alpha = theme->opacity / 100.0;
        return;
    }
    /* "classic": the navy glass palette the Theming Kit used for Konsole,
     * with the background and foreground moved to Forge Glass's own. */
    static const char *dark[16] = {
        "#2e3254", "#f28b9b", "#8fd3a8", "#f6cfa8", "#8a9bf7", "#c3b7ee", "#9dbef0", "#d8dbee",
        "#5a5f86", "#f7a9b6", "#a9e2bf", "#f9ddbf", "#a3b0fa", "#d6cdf5", "#b9d2f5", "#ffffff",
    };
    /* Darker, more saturated colours that read on a pale background. */
    static const char *light[16] = {
        "#23263a", "#c0334f", "#2a7d4f", "#9a6a1c", "#3b4fd0", "#7a5bc0", "#2a73a8", "#b8bbd0",
        "#5a5f86", "#d94f6b", "#3a9a64", "#b88226", "#5568e8", "#9374d6", "#3d8fc4", "#8e92ad",
    };
    const char **src = theme->dark ? dark : light;
    for (int i = 0; i < 16; i++)
        p->ansi[i] = hex(src[i]);

    p->bg = hex(theme->dark ? "#1b1d2b" : "#f4f5fb");
    p->fg = hex(theme->dark ? "#e4e6f4" : "#23263a");
    p->cursor_fg = p->bg;
    p->cursor_fg.alpha = 1.0;
    p->cursor = theme->accent;
    /* Opaque, so the selection doesn't vary with the window's alpha. */
    p->selection = mix(p->bg, theme->accent, 0.38);
    p->bg.alpha = theme->opacity / 100.0;
}

void forge_settings_defaults(ForgeSettings *s)
{
    s->font_size = FORGE_DEFAULT_FONT_SIZE;
    s->scrollback = FORGE_DEFAULT_SCROLLBACK;
    s->font = NULL;
    s->padding = FORGE_DEFAULT_PADDING;
    s->fetch_on_start = TRUE;
    s->look = NULL;
}

void forge_settings_clear(ForgeSettings *s)
{
    g_clear_pointer(&s->font, g_free);
    g_clear_pointer(&s->look, g_free);
}

gboolean forge_settings_parse(const char *json, ForgeSettings *s, GError **error)
{
    forge_settings_clear(s);
    forge_settings_defaults(s);
    g_autoptr(JsonObject) o = parse_object(json, error);
    if (!o)
        return FALSE;

    double v;
    if (get_number(o, "fontSize", &v))
        s->font_size = CLAMP(v, 6.0, 48.0);
    if (get_number(o, "scrollback", &v))
        s->scrollback = (int)CLAMP(v, 0, 1000000);
    if (get_number(o, "padding", &v))
        s->padding = (int)CLAMP(v, 0, 64);
    JsonNode *fetch = json_object_get_member(o, "fetchOnStart");
    if (fetch && JSON_NODE_HOLDS_VALUE(fetch) && json_node_get_value_type(fetch) == G_TYPE_BOOLEAN)
        s->fetch_on_start = json_node_get_boolean(fetch);

    JsonNode *font = json_object_get_member(o, "font");
    if (font && JSON_NODE_HOLDS_VALUE(font) && json_node_get_value_type(font) == G_TYPE_STRING) {
        const char *f = json_node_get_string(font);
        if (f && *f)
            s->font = g_strdup(f);
    }
    JsonNode *look = json_object_get_member(o, "look");
    if (look && JSON_NODE_HOLDS_VALUE(look) && json_node_get_value_type(look) == G_TYPE_STRING) {
        const char *l = json_node_get_string(look);
        if (l && *l)
            s->look = g_strdup(l);
    }
    return TRUE;
}

gboolean forge_settings_load(const char *path, ForgeSettings *s)
{
    g_autofree char *data = NULL;
    if (!g_file_get_contents(path, &data, NULL, NULL) || !forge_settings_parse(data, s, NULL)) {
        forge_settings_clear(s);
        forge_settings_defaults(s);
        return FALSE;
    }
    return TRUE;
}

char *forge_settings_to_json(const ForgeSettings *s)
{
    g_autoptr(JsonBuilder) b = json_builder_new();
    json_builder_begin_object(b);
    json_builder_set_member_name(b, "fontSize");
    json_builder_add_double_value(b, s->font_size);
    json_builder_set_member_name(b, "scrollback");
    json_builder_add_int_value(b, s->scrollback);
    json_builder_set_member_name(b, "padding");
    json_builder_add_int_value(b, s->padding);
    json_builder_set_member_name(b, "fetchOnStart");
    json_builder_add_boolean_value(b, s->fetch_on_start);
    if (s->font) {
        json_builder_set_member_name(b, "font");
        json_builder_add_string_value(b, s->font);
    }
    if (s->look) {
        json_builder_set_member_name(b, "look");
        json_builder_add_string_value(b, s->look);
    }
    json_builder_end_object(b);
    g_autoptr(JsonGenerator) g = json_generator_new();
    g_autoptr(JsonNode) root = json_builder_get_root(b);
    json_generator_set_root(g, root);
    json_generator_set_pretty(g, TRUE);
    return json_generator_to_data(g, NULL);
}
