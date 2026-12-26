#include "../src/theme.h"

#include <json-glib/json-glib.h>
#include <math.h>

static gboolean same(GdkRGBA c, const char *spec)
{
    GdkRGBA e;
    gdk_rgba_parse(&e, spec);
    return fabs(c.red - e.red) < 0.002 && fabs(c.green - e.green) < 0.002
        && fabs(c.blue - e.blue) < 0.002;
}

static void test_theme_defaults(void)
{
    ForgeTheme t;
    g_assert_true(forge_theme_parse("{}", &t, NULL));
    g_assert_true(t.dark);
    g_assert_true(same(t.accent, "#7F8EF5"));
    g_assert_cmpint(t.opacity, ==, 64);
}

static void test_theme_values(void)
{
    ForgeTheme t;
    g_assert_true(forge_theme_parse(
        "{\"dark\": false, \"accent\": \"#12ab9c\", \"terminalOpacity\": 80, \"other\": 1}", &t, NULL));
    g_assert_false(t.dark);
    g_assert_true(same(t.accent, "#12ab9c"));
    g_assert_cmpint(t.opacity, ==, 80);
}

static void test_theme_bad_values(void)
{
    ForgeTheme t;
    /* Wrong types, a named colour and an out-of-range opacity. */
    g_assert_true(forge_theme_parse(
        "{\"dark\": \"yes\", \"accent\": \"red\", \"terminalOpacity\": 250.0}", &t, NULL));
    g_assert_true(t.dark);
    g_assert_true(same(t.accent, "#7F8EF5"));
    g_assert_cmpint(t.opacity, ==, 100);

    GError *err = NULL;
    g_assert_false(forge_theme_parse("{nope", &t, &err));
    g_assert_nonnull(err);
    g_clear_error(&err);
    g_assert_false(forge_theme_parse("[1]", &t, NULL));
    g_assert_true(t.dark); /* defaults after a failure */
}

static void test_theme_missing_file(void)
{
    ForgeTheme t;
    g_assert_false(forge_theme_load("/nonexistent/theme.json", &t));
    g_assert_cmpint(t.opacity, ==, 64);
}

static void test_palette_classic(void)
{
    ForgeTheme t;
    ForgePalette p;
    g_assert_true(forge_theme_parse("{\"terminalPalette\": \"classic\"}", &t, NULL));
    g_assert_true(t.classic);
    forge_palette_for(&t, &p);
    g_assert_true(same(p.bg, "#1b1d2b"));
    g_assert_cmpfloat_with_epsilon(p.bg.alpha, 0.64, 0.001);
    g_assert_true(same(p.cursor, "#7F8EF5"));
    g_assert_true(same(p.ansi[4], "#8a9bf7"));
    g_assert_true(same(p.ansi[15], "#ffffff"));
    g_assert_cmpfloat(p.cursor_fg.alpha, ==, 1.0);

    t.dark = FALSE;
    t.opacity = 100;
    forge_palette_for(&t, &p);
    g_assert_true(same(p.bg, "#f4f5fb"));
    g_assert_true(same(p.fg, "#23263a"));
}

/* WCAG contrast, written out again here so the test doesn't trust theme.c. */
static double lum(GdkRGBA c)
{
    double v[3] = { c.red, c.green, c.blue }, out = 0, w[3] = { 0.2126, 0.7152, 0.0722 };
    for (int i = 0; i < 3; i++) {
        double x = floor(v[i] * 255 + 0.5) / 255;
        out += w[i] * (x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4));
    }
    return out;
}

static double ratio(GdkRGBA a, GdkRGBA b)
{
    double la = lum(a), lb = lum(b);
    return (MAX(la, lb) + 0.05) / (MIN(la, lb) + 0.05);
}

static void test_palette_accent(void)
{
    ForgeTheme t;
    ForgePalette p;
    forge_theme_defaults(&t);
    g_assert_false(t.classic); /* "accent" is the default */
    forge_palette_for(&t, &p);
    /* Forge's own accent keeps Forge Glass's background. */
    g_assert_true(same(p.bg, "#1b1d2b"));
    g_assert_cmpfloat_with_epsilon(p.bg.alpha, 0.64, 0.001);
    g_assert_true(same(p.cursor, "#7F8EF5"));

    /* Every hue, both modes: everything reads, except the one colour meant
     * to sit near the background. */
    for (int hue = 0; hue < 360; hue += 15) {
        for (int dark = 0; dark < 2; dark++) {
            GdkRGBA accent, bg, fg, ansi[16];
            g_autofree char *spec = g_strdup_printf("hsl(%d, 70%%, 60%%)", hue);
            g_assert_true(gdk_rgba_parse(&accent, spec));
            forge_ansi_for(&accent, dark, &bg, &fg, ansi);
            g_assert_cmpfloat(ratio(fg, bg), >=, 7.0);
            for (int i = 0; i < 16; i++) {
                if (i == (dark ? 0 : 15))
                    continue;
                g_assert_cmpfloat(ratio(ansi[i], bg), >=, i == 8 ? 3.0 : 4.5);
                if (i >= 9 && i <= 14) /* bright differs from normal */
                    g_assert_false(gdk_rgba_equal(&ansi[i], &ansi[i - 8]));
            }
        }
    }
}

/* The shared test vectors (docs/terminal-palette.md): the same colours as
 * forge-theme-sync and Forge Code make. */
static void test_palette_vectors(void)
{
    const char *path = g_getenv("FORGE_PALETTE_VECTORS");
    if (!path) {
        g_test_skip("FORGE_PALETTE_VECTORS not set");
        return;
    }
    g_autoptr(JsonParser) parser = json_parser_new();
    g_assert_true(json_parser_load_from_file(parser, path, NULL));
    JsonArray *cases = json_node_get_array(json_parser_get_root(parser));
    g_assert_cmpuint(json_array_get_length(cases), >=, 6);
    for (guint n = 0; n < json_array_get_length(cases); n++) {
        JsonObject *c = json_array_get_object_element(cases, n);
        GdkRGBA accent, bg, fg, ansi[16];
        gdk_rgba_parse(&accent, json_object_get_string_member(c, "accent"));
        forge_ansi_for(&accent, json_object_get_boolean_member(c, "dark"), &bg, &fg, ansi);
        g_assert_true(same(bg, json_object_get_string_member(c, "background")));
        g_assert_true(same(fg, json_object_get_string_member(c, "foreground")));
        JsonArray *want = json_object_get_array_member(c, "ansi");
        for (guint i = 0; i < 16; i++) {
            const char *w = json_array_get_string_element(want, i);
            if (!same(ansi[i], w))
                g_error("%s %s ansi %u: got %s, want %s", json_object_get_string_member(c, "accent"),
                        json_object_get_boolean_member(c, "dark") ? "dark" : "light", i,
                        gdk_rgba_to_string(&ansi[i]), w);
        }
    }
}

static void test_palette_light(void)
{
    ForgeTheme t;
    ForgePalette p;
    forge_theme_defaults(&t);
    t.dark = FALSE;
    t.opacity = 100;
    forge_palette_for(&t, &p);
    g_assert_true(same(p.bg, "#f2f3f8"));
    g_assert_true(same(p.fg, "#222539"));
    g_assert_cmpfloat(p.bg.alpha, ==, 1.0);
    /* Light text on the light background would be unreadable. */
    g_assert_cmpfloat(p.fg.red, <, p.bg.red);
}

static void test_settings(void)
{
    ForgeSettings s = { 0 };
    g_assert_true(forge_settings_parse("{}", &s, NULL));
    g_assert_cmpfloat(s.font_size, ==, 11.0);
    g_assert_cmpint(s.scrollback, ==, 10000);
    g_assert_null(s.font);

    g_assert_true(forge_settings_parse(
        "{\"fontSize\": 13.5, \"scrollback\": 500, \"font\": \"Iosevka\"}", &s, NULL));
    g_assert_cmpfloat(s.font_size, ==, 13.5);
    g_assert_cmpint(s.scrollback, ==, 500);
    g_assert_cmpstr(s.font, ==, "Iosevka");

    g_assert_true(forge_settings_parse("{\"fontSize\": 1, \"scrollback\": -4}", &s, NULL));
    g_assert_cmpfloat(s.font_size, ==, 6.0);
    g_assert_cmpint(s.scrollback, ==, 0);
    g_assert_null(s.font);

    g_assert_cmpint(s.padding, ==, 10);
    g_assert_true(s.fetch_on_start);
    g_assert_true(forge_settings_parse("{\"padding\": 99, \"fetchOnStart\": false}", &s, NULL));
    g_assert_cmpint(s.padding, ==, 64);
    g_assert_false(s.fetch_on_start);

    /* Round trip. */
    ForgeSettings a = { 12.0, 2000, g_strdup("Mono"), 4, FALSE, g_strdup("meniscus") }, b = { 0 };
    char *json = forge_settings_to_json(&a);
    g_assert_true(forge_settings_parse(json, &b, NULL));
    g_assert_cmpfloat(b.font_size, ==, 12.0);
    g_assert_cmpint(b.scrollback, ==, 2000);
    g_assert_cmpstr(b.font, ==, "Mono");
    g_assert_cmpint(b.padding, ==, 4);
    g_assert_false(b.fetch_on_start);
    g_assert_cmpstr(b.look, ==, "meniscus");
    g_free(json);
    forge_settings_clear(&a);
    forge_settings_clear(&b);
    forge_settings_clear(&s);

    ForgeSettings m = { 0 };
    g_assert_false(forge_settings_load("/nonexistent/terminal.json", &m));
    g_assert_cmpint(m.scrollback, ==, 10000);
    forge_settings_clear(&m);
}

int main(int argc, char **argv)
{
    g_test_init(&argc, &argv, NULL);
    g_test_add_func("/theme/defaults", test_theme_defaults);
    g_test_add_func("/theme/values", test_theme_values);
    g_test_add_func("/theme/bad-values", test_theme_bad_values);
    g_test_add_func("/theme/missing-file", test_theme_missing_file);
    g_test_add_func("/theme/palette-classic", test_palette_classic);
    g_test_add_func("/theme/palette-accent", test_palette_accent);
    g_test_add_func("/theme/palette-light", test_palette_light);
    g_test_add_func("/theme/palette-vectors", test_palette_vectors);
    g_test_add_func("/settings/all", test_settings);
    return g_test_run();
}
