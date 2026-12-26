/* Checks Meniscus theme palettes (contrast and required colours) without a display. */
#include "../src/meniscus.h"
#include "../src/meniscus-gl.h"

#include <math.h>
#include <stdio.h>
#include <string.h>

static double lin(double c)
{
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

static double lum(GdkRGBA c)
{
    return 0.2126 * lin(c.red) + 0.7152 * lin(c.green) + 0.0722 * lin(c.blue);
}

static double contrast(GdkRGBA a, GdkRGBA b)
{
    double la = lum(a), lb = lum(b);
    return (MAX(la, lb) + 0.05) / (MIN(la, lb) + 0.05);
}

static GdkRGBA hex_rgba(const char *s, double a)
{
    unsigned int r = 0, g = 0, b = 0;
    sscanf(s + 1, "%02x%02x%02x", &r, &g, &b);
    return (GdkRGBA){ r / 255.0, g / 255.0, b / 255.0, a };
}

static void assert_near(double a, double b, const char *what)
{
    if (fabs(a - b) > 0.005) {
        g_printerr("FAIL: %s: got %.4f, want %.4f\n", what, a, b);
        g_test_fail();
    }
}

static void test_palettes(void)
{
    const GdkRGBA glass = { 0x26 / 255.0, 0x26 / 255.0, 0x2a / 255.0, 1.0 };

    for (size_t ti = 0; ti < G_N_ELEMENTS(meniscus_themes); ti++) {
        const MeniscusTheme *t = &meniscus_themes[ti];
        ForgePalette p;
        meniscus_theme_palette(t->name, &p);

        GdkRGBA c0 = hex_rgba(t->colours[0], 0.0);
        GdkRGBA c3 = hex_rgba(t->colours[3], 1.0);

        assert_near(p.bg.red, c0.red, "bg.red");
        assert_near(p.bg.green, c0.green, "bg.green");
        assert_near(p.bg.blue, c0.blue, "bg.blue");
        assert_near(p.bg.alpha, 0.0, "bg.alpha");

        assert_near(p.fg.red, 1.0, "fg.red");
        assert_near(p.fg.green, 1.0, "fg.green");
        assert_near(p.fg.blue, 1.0, "fg.blue");

        assert_near(p.cursor.red, c3.red, "cursor.red");
        assert_near(p.cursor.green, c3.green, "cursor.green");
        assert_near(p.cursor.blue, c3.blue, "cursor.blue");

        assert_near(p.ansi[11].red, c3.red, "ansi[11].red");
        assert_near(p.ansi[11].green, c3.green, "ansi[11].green");
        assert_near(p.ansi[11].blue, c3.blue, "ansi[11].blue");

        assert_near(p.selection.red, c3.red, "selection.red");
        assert_near(p.selection.green, c3.green, "selection.green");
        assert_near(p.selection.blue, c3.blue, "selection.blue");
        assert_near(p.selection.alpha, 0.30, "selection.alpha");

        for (int i = 0; i < 16; i++) {
            double cr = contrast(p.ansi[i], glass);
            double min_cr = (i == 8) ? 3.0 : 4.5;
            if (cr < min_cr) {
                g_printerr("FAIL: theme %s ansi[%d] contrast %.2f < %.2f\n",
                           t->name, i, cr, min_cr);
                g_test_fail();
            }
        }
        g_print("ok %s: min contrast = %.2f (bright black %.2f)\n",
                t->name, contrast(p.ansi[0], glass), contrast(p.ansi[8], glass));
    }
}

int main(int argc, char **argv)
{
    g_test_init(&argc, &argv, NULL);
    g_test_add_func("/meniscus/palettes", test_palettes);
    return g_test_run();
}
