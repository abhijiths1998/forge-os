#include "../src/theme.h"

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
}

static void test_theme_values(void)
{
    ForgeTheme t;
    g_assert_true(forge_theme_parse(
        "{\"dark\": false, \"accent\": \"#12ab9c\", \"other\": 1}", &t, NULL));
    g_assert_false(t.dark);
    g_assert_true(same(t.accent, "#12ab9c"));
}

static void test_theme_bad_values(void)
{
    ForgeTheme t;
    /* A wrong type and a named colour. */
    g_assert_true(forge_theme_parse(
        "{\"dark\": \"yes\", \"accent\": \"red\"}", &t, NULL));
    g_assert_true(t.dark);
    g_assert_true(same(t.accent, "#7F8EF5"));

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
}

static void test_settings(void)
{
    ForgeSettings s;
    g_assert_true(forge_settings_parse("{}", &s, NULL));
    g_assert_cmpint(s.scrollback, ==, 10000);
    g_assert_true(s.fetch_on_start);

    /* Keys of the older Forge Terminal are ignored, not errors. */
    g_assert_true(forge_settings_parse(
        "{\"scrollback\": 500, \"fetchOnStart\": false, \"font\": \"Iosevka\", \"look\": \"meniscus\"}", &s, NULL));
    g_assert_cmpint(s.scrollback, ==, 500);
    g_assert_false(s.fetch_on_start);

    g_assert_true(forge_settings_parse("{\"scrollback\": -4, \"fetchOnStart\": 3}", &s, NULL));
    g_assert_cmpint(s.scrollback, ==, 0);
    g_assert_true(s.fetch_on_start);

    g_assert_false(forge_settings_load("/nonexistent/terminal.json", &s));
    g_assert_cmpint(s.scrollback, ==, 10000);
}

int main(int argc, char **argv)
{
    g_test_init(&argc, &argv, NULL);
    g_test_add_func("/theme/defaults", test_theme_defaults);
    g_test_add_func("/theme/values", test_theme_values);
    g_test_add_func("/theme/bad-values", test_theme_bad_values);
    g_test_add_func("/theme/missing-file", test_theme_missing_file);
    g_test_add_func("/settings/all", test_settings);
    return g_test_run();
}
