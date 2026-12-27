#define _GNU_SOURCE
/* Checks Meniscus theme palettes (contrast and required colours), the branch
 * reader, and, where there is a display, the pill beside the clock. */
#include "../src/meniscus.h"
#include "../src/meniscus-gl.h"
#include "../src/meniscus-logos.h"

#include <glib/gstdio.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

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

static void test_logos(void)
{
    float pal[4][3];
    meniscus_theme_raw_palette("reef", pal);
    const int sz = 128;
    guint8 *buf = g_malloc((size_t)sz * sz * 4);
    for (int i = 0; i < MENISCUS_LOGO_COUNT; i++) {
        g_assert_true(meniscus_logo_render_rgba(meniscus_logo_names[i], sz, pal, buf));
        int opaque = 0;
        for (int k = 0; k < sz * sz; k++)
            if (buf[k * 4 + 3] > 200)
                opaque++;
        g_assert_cmpint(opaque, >, sz * sz / 8);
        /* Top-left corner must be transparent. */
        g_assert_cmpint(buf[3], ==, 0);
        g_print("ok logo %s: %d opaque px\n", meniscus_logo_names[i], opaque);
    }
    g_assert_false(meniscus_logo_render_rgba("unknown", sz, pal, buf));
    g_free(buf);
}

static void test_forge_theme(void)
{
    const GdkRGBA glass = { 0x26 / 255.0, 0x26 / 255.0, 0x2a / 255.0, 1.0 };
    GdkRGBA acc = { 0.498, 0.557, 0.961, 1.0 };
    meniscus_set_forge_accent(&acc);
    ForgePalette p;
    meniscus_theme_palette("forge", &p);
    assert_near(p.bg.alpha, 0.0, "forge.bg.alpha");
    for (int i = 0; i < 16; i++) {
        double cr = contrast(p.ansi[i], glass);
        double min_cr = (i == 8) ? 3.0 : 4.5;
        g_assert_cmpfloat(cr, >=, min_cr);
    }
    g_print("ok forge theme contrast\n");
}

/* ---- git branch ---------------------------------------------------------- */

static char *mkrepo(const char *root, const char *name, const char *head)
{
    char *dir = g_build_filename(root, name, NULL);
    g_autofree char *git = g_build_filename(dir, ".git", NULL);
    g_autofree char *path = g_build_filename(git, "HEAD", NULL);
    g_assert_cmpint(g_mkdir_with_parents(git, 0755), ==, 0);
    if (head)
        g_assert_true(g_file_set_contents(path, head, -1, NULL));
    return dir;
}

static void expect_branch(const char *dir, const char *want)
{
    g_autofree char *got = meniscus_git_branch(dir, NULL);
    g_assert_cmpstr(got, ==, want);
}

static void test_git_branch(void)
{
    g_autofree char *root = g_dir_make_tmp("meniscus-git-XXXXXX", NULL);
    g_autofree char *plain = mkrepo(root, "plain", "ref: refs/heads/main\n");
    expect_branch(plain, "main");
    g_autofree char *deep = g_build_filename(plain, "a", "b", NULL);
    g_mkdir_with_parents(deep, 0755);
    expect_branch(deep, "main");
    g_autofree char *slash = mkrepo(root, "slash", "ref: refs/heads/still-water/12-icons\r\n");
    expect_branch(slash, "still-water/12-icons");
    g_autofree char *detached = mkrepo(root, "detached", "0123456789abcdef0123456789abcdef01234567\n");
    expect_branch(detached, "0123456");

    /* Worktrees and submodules: .git is a file, absolute or relative. */
    for (int rel = 0; rel < 2; rel++) {
        g_autofree char *name = g_strdup_printf("wt%d", rel);
        g_autofree char *wt = g_build_filename(root, name, NULL);
        g_autofree char *dot = g_build_filename(wt, ".git", NULL);
        g_autofree char *to = rel ? g_strdup("gitdir: ../plain/.git\n")
                                  : g_strdup_printf("gitdir: %s/.git\n", slash);
        g_mkdir_with_parents(wt, 0755);
        g_assert_true(g_file_set_contents(dot, to, -1, NULL));
        expect_branch(wt, rel ? "main" : "still-water/12-icons");
    }

    /* Old style: HEAD is a link. */
    g_autofree char *linked = mkrepo(root, "linked", NULL);
    g_autofree char *lh = g_build_filename(linked, ".git", "HEAD", NULL);
    g_assert_cmpint(symlink("refs/heads/old", lh), ==, 0);
    expect_branch(linked, "old");

    static const char *bad[] = { "", "garbage\n", "ref: \n", "0123456789\n",
                                 "zz23456789abcdef0123456789abcdef01234567\n" };
    for (guint i = 0; i < G_N_ELEMENTS(bad); i++) {
        g_autofree char *name = g_strdup_printf("bad%u", i);
        g_autofree char *d = mkrepo(root, name, bad[i]);
        expect_branch(d, NULL);
    }
    g_autofree char *utf = mkrepo(root, "utf", "ref: refs/heads/a\xff\xfe" "b\xe2\x80\xae" "c\x1b\n");
    g_autofree char *got = meniscus_git_branch(utf, NULL);
    g_assert_nonnull(got);
    g_assert_true(g_utf8_validate(got, -1, NULL));
    g_assert_null(strstr(got, "\xe2\x80\xae"));
    g_assert_null(strchr(got, '\x1b'));

    g_autofree char *huge = g_malloc(1 << 20);
    memset(huge, 'x', (1 << 20) - 1);
    huge[(1 << 20) - 1] = '\0';
    memcpy(huge, "ref: refs/heads/", 16);
    g_autofree char *big = mkrepo(root, "big", huge);
    g_autofree char *cut = meniscus_git_branch(big, NULL);
    g_assert_cmpuint(strlen(cut), <, 4096);

    /* FIFOs and devices neither block nor count. */
    g_autofree char *fifo = mkrepo(root, "fifo", NULL);
    g_autofree char *fh = g_build_filename(fifo, ".git", "HEAD", NULL);
    g_assert_cmpint(mkfifo(fh, 0600), ==, 0);
    expect_branch(fifo, NULL);
    g_autofree char *fdot = g_build_filename(root, "fifodot", NULL);
    g_autofree char *fd = g_build_filename(fdot, ".git", NULL);
    g_mkdir_with_parents(fdot, 0755);
    g_assert_cmpint(mkfifo(fd, 0600), ==, 0);
    expect_branch(fdot, NULL);
    g_autofree char *zero = mkrepo(root, "zero", NULL);
    g_autofree char *zh = g_build_filename(zero, ".git", "HEAD", NULL);
    g_assert_cmpint(symlink("/dev/zero", zh), ==, 0);
    expect_branch(zero, NULL);

    expect_branch(root, NULL);
    expect_branch(NULL, NULL);
    expect_branch("relative/path", NULL);
}

/* ---- the pill (needs a display) ------------------------------------------ */

static gboolean have_display;

static GtkWidget *find_class(GtkWidget *w, const char *cls)
{
    if (gtk_widget_has_css_class(w, cls))
        return w;
    for (GtkWidget *c = gtk_widget_get_first_child(w); c; c = gtk_widget_get_next_sibling(c)) {
        GtkWidget *f = find_class(c, cls);
        if (f)
            return f;
    }
    return NULL;
}

static gboolean quit_loop(gpointer loop)
{
    g_main_loop_quit(loop);
    return G_SOURCE_REMOVE;
}

static void spin(int ms)
{
    GMainLoop *loop = g_main_loop_new(NULL, FALSE);
    g_timeout_add(ms, quit_loop, loop);
    g_main_loop_run(loop);
    g_main_loop_unref(loop);
}

static GtkWidget *show_desk(int width, GtkWidget **window)
{
    GtkWidget *win = gtk_window_new(), *desk = meniscus_desk_new();
    gtk_window_set_decorated(GTK_WINDOW(win), FALSE);
    gtk_window_set_default_size(GTK_WINDOW(win), width, 500);
    gtk_window_set_child(GTK_WINDOW(win), desk);
    gtk_window_present(GTK_WINDOW(win));
    spin(500);
    *window = win;
    return desk;
}

static int width_of(GtkWidget *desk, const char *cls)
{
    graphene_rect_t r;
    g_assert_true(gtk_widget_compute_bounds(find_class(desk, cls), desk, &r));
    return (int)lrintf(r.size.width);
}

static void test_pill_width(void)
{
    if (!have_display) {
        g_test_skip("no display");
        return;
    }
    g_autofree char *root = g_dir_make_tmp("meniscus-pill-XXXXXX", NULL);
    g_autofree char *none = g_build_filename(root, "none", NULL);
    g_mkdir_with_parents(none, 0755);
    g_autofree char *shortname = mkrepo(root, "short", "ref: refs/heads/main\n");
    g_autoptr(GString) l = g_string_new("ref: refs/heads/feature/");
    for (int i = 0; i < 60; i++)
        g_string_append(l, "very-long-");
    g_autofree char *longname = mkrepo(root, "long", l->str);
    g_autofree char *markup = mkrepo(root, "markup", "ref: refs/heads/<b>bold</b>&amp;<span\n");
    const char *dirs[] = { none, shortname, longname, markup, NULL };

    static const int widths[] = { 960, 520 };
    for (int w = 0; w < 2; w++) {
        GtkWidget *win, *desk = show_desk(widths[w], &win);
        int pill = width_of(desk, "meniscus-bar");
        g_assert_null(find_class(desk, "meniscus-swatch"));
        g_assert_cmpint(gtk_widget_get_visible(find_class(desk, "meniscus-day")), ==, widths[w] > 560);
        for (guint i = 0; i < G_N_ELEMENTS(dirs); i++) {
            meniscus_desk_set_info(MENISCUS_DESK(desk), dirs[i], i == 2 ? 1000 : 96, 28, i ? 2 : 12);
            spin(100);
            g_assert_cmpint(width_of(desk, "meniscus-bar"), ==, pill);
            g_assert_cmpint(width_of(desk, "meniscus-info"), ==, 160);
            GtkWidget *branch = find_class(desk, "meniscus-branch");
            GtkWidget *tabs = find_class(desk, "meniscus-tabs");
            gboolean repo = i >= 1 && i <= 3;
            g_assert_cmpint(gtk_widget_get_visible(branch), ==, repo);
            g_assert_cmpint(gtk_widget_get_visible(tabs), ==, !repo);
            const char *tip = gtk_widget_get_tooltip_text(find_class(desk, "meniscus-info"));
            g_assert_cmpstr(tip, ==, repo ? gtk_label_get_text(GTK_LABEL(branch)) : NULL);
            if (i == 2) {
                PangoLayout *layout = gtk_label_get_layout(GTK_LABEL(branch));
                g_assert_true(pango_layout_is_ellipsized(layout));
            }
            if (i == 3)
                g_assert_cmpstr(gtk_label_get_text(GTK_LABEL(branch)), ==, "<b>bold</b>&amp;<span");
        }
        g_print("ok pill at %d px: %d px wide\n", widths[w], pill);

        /* A checkout shows without anyone asking. */
        meniscus_desk_set_info(MENISCUS_DESK(desk), shortname, 96, 28, 1);
        g_autofree char *head = g_build_filename(shortname, ".git", "HEAD", NULL);
        g_autofree char *lock = g_build_filename(shortname, ".git", "HEAD.lock", NULL);
        g_assert_true(g_file_set_contents(lock, "ref: refs/heads/other\n", -1, NULL));
        g_assert_cmpint(g_rename(lock, head), ==, 0);
        GtkWidget *branch = find_class(desk, "meniscus-branch");
        for (int i = 0; i < 40 && strcmp(gtk_label_get_text(GTK_LABEL(branch)), "other"); i++)
            spin(100);
        g_assert_cmpstr(gtk_label_get_text(GTK_LABEL(branch)), ==, "other");
        g_assert_true(g_file_set_contents(head, "ref: refs/heads/main\n", -1, NULL));
        gtk_window_destroy(GTK_WINDOW(win));
        spin(50);
    }
}

static void test_state_file(void)
{
    if (!have_display) {
        g_test_skip("no display");
        return;
    }
    g_autofree char *path = g_build_filename(g_get_user_state_dir(), "forge", "meniscus.json", NULL);
    GtkWidget *win, *desk = show_desk(960, &win);
    MeniscusDesk *d = MENISCUS_DESK(desk);
    /* As `meniscus theme ember` and Forge Themes write it. */
    g_assert_true(g_file_set_contents(path, "{\"theme\":\"ember\",\"logo\":\"knot\",\"extra\":1}\n", -1, NULL));
    for (int i = 0; i < 40 && strcmp(meniscus_desk_get_theme(d), "ember"); i++)
        spin(100);
    g_assert_cmpstr(meniscus_desk_get_theme(d), ==, "ember");
    g_autofree char *after = NULL;
    g_assert_true(g_file_get_contents(path, &after, NULL, NULL));
    g_assert_nonnull(strstr(after, "\"logo\":\"knot\""));
    g_assert_nonnull(strstr(after, "\"extra\":1"));
    gtk_window_destroy(GTK_WINDOW(win));
}

int main(int argc, char **argv)
{
    /* Never the real state file. */
    g_autofree char *state = g_dir_make_tmp("meniscus-state-XXXXXX", NULL);
    g_setenv("XDG_STATE_HOME", state, TRUE);
    have_display = gtk_init_check();
    g_test_init(&argc, &argv, NULL);
    g_test_add_func("/meniscus/palettes", test_palettes);
    g_test_add_func("/meniscus/forge-theme", test_forge_theme);
    g_test_add_func("/meniscus/logos", test_logos);
    g_test_add_func("/meniscus/git-branch", test_git_branch);
    g_test_add_func("/meniscus/pill-width", test_pill_width);
    g_test_add_func("/meniscus/state-file", test_state_file);
    return g_test_run();
}
