/* Meniscus: a liquid glass terminal on GTK4 + VTE. Tabs and splits in the
 * glass header, and a drop-down mode on a layer-shell surface. The words
 * theme, fetch, chart and calc go to meniscus-cli.c. See README.md. */
#include <errno.h>
#include <gtk/gtk.h>
#include <gtk4-layer-shell.h>
#include <pwd.h>
#include <math.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>
#include <vte/vte.h>

#include "theme.h"
#include "meniscus.h"
#include "meniscus-cli.h"
#include "meniscus-logos.h"

#define APP_ID "org.forgeos.meniscus"
#define DROPDOWN_ID "org.forgeos.meniscus.dropdown"
/* PCRE2 flags, so we needn't include pcre2.h for two constants. */
#define RX_CASELESS 0x00000008u
#define RX_MULTILINE 0x00000400u
#define URL_REGEX "(?:https?|ftp|file)://[^\\s<>\"'`]+[^\\s<>\"'`.,;:!?)\\]}]"

static const char HELP[] =
    "MENISCUS(1)\n"
    "\n"
    "NAME\n"
    "    meniscus - a liquid glass terminal\n"
    "\n"
    "SYNOPSIS\n"
    "    meniscus [--workdir DIR] [--hold] [-e COMMAND [ARG...]]\n"
    "    meniscus [DIR]\n"
    "    meniscus --dropdown\n"
    "    meniscus theme|fetch|chart|calc [ARG...]\n"
    "    meniscus --help | --version\n"
    "\n"
    "COMMANDS\n"
    "    theme [reef|ember|glacier|kelp|ink|forge]  change or cycle the light\n"
    "    fetch [planet|knot|drop|gem|helix|all]     device details beside a lit logo\n"
    "    chart [numbers... | file]                  draw bars from numbers or a CSV\n"
    "    calc EXPRESSION                            evaluate + - * / % ^ and brackets\n"
    "    A folder with one of these names opens as ./theme and so on.\n"
    "\n"
    "OPTIONS\n"
    "    -w, --workdir DIR   start in DIR (a lone DIR argument does the same)\n"
    "    -e, -x COMMAND...   run COMMAND instead of the login shell; the rest\n"
    "                        of the line is its arguments\n"
    "        --hold          keep the tab open after the command exits\n"
    "        --dropdown      toggle the drop-down terminal: a layer-shell surface,\n"
    "                        60% of the screen high, sliding in from the top. The\n"
    "                        first call starts it, later calls hide and show it\n"
    "    -h, --help          show this text\n"
    "    -V, --version       show the version and what VTE was built with\n"
    "\n"
    "KEYS\n"
    "    Ctrl+Shift+T / W        new tab / close tab\n"
    "    Ctrl+PgUp / PgDn        previous / next tab\n"
    "    Ctrl+Shift+PgUp / PgDn  move the tab left / right\n"
    "    Ctrl+Shift+E / O        split side by side / stacked\n"
    "    Alt+arrows              move focus between panes\n"
    "    Ctrl+Shift+C / V        copy / paste\n"
    "    Ctrl+Shift+F            search (Enter next, Shift+Enter previous, Esc closes)\n"
    "    Ctrl+plus / minus / 0   zoom in / out / reset\n"
    "    Ctrl+click              open a link\n"
    "\n"
    "FILES\n"
    "    ~/.config/forge/theme.json     accent, for the forge light (watched)\n"
    "    ~/.config/forge/terminal.json  scrollback, fetchOnStart (optional)\n";

typedef struct _Win Win;
typedef struct {
    Win *win;
    GtkWidget *page; /* a box holding the pane tree */
    GtkWidget *button;
    GtkWidget *label;
    VteTerminal *focus; /* the pane that had focus last */
} Tab;

struct _Win {
    GtkWindow *window;
    GtkWidget *tabbox, *stack, *search_bar, *search_entry;
    GPtrArray *tabs;
    Tab *current;
    gboolean dropdown, hold;
    MeniscusDesk *desk;
    gboolean closing; /* the user confirmed; skip the prompt */
    char *workdir;
    /* drop-down slide */
    int dd_height, dd_margin;
    gint64 dd_start;
    gboolean dd_showing;
    guint dd_tick;
};

static ForgeTheme the_theme;
static ForgeSettings the_settings;
static GtkCssProvider *css;
static GApplication *the_app;
static Win *dropdown_win;
static VteRegex *url_regex;

/* ---- theme and settings ------------------------------------------------ */

static char *css_rgba(GdkRGBA c, double alpha)
{
    c.alpha = alpha;
    return gdk_rgba_to_string(&c);
}

static void apply_css(void)
{
    GdkRGBA a = the_theme.accent;
    g_autofree char *line = css_rgba(a, 0.30);
    g_autofree char *close = css_rgba(a, 1.0);
    g_autofree char *close_away = css_rgba(a, 0.5);
    /* forge_ui's onAccent: a dark ink on a light accent, else white. */
    double c[3] = { a.red, a.green, a.blue };
    for (int i = 0; i < 3; i++)
        c[i] = c[i] <= 0.03928 ? c[i] / 12.92 : pow((c[i] + 0.055) / 1.055, 2.4);
    const char *on_close = 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] > 0.35 ? "#2a1a22" : "#fff";
    g_autofree char *text = g_strdup_printf(
        /* The glass is translucent: ask the compositor to blur what's behind
         * (GTK 4.22 and later send ext-background-effect for this; older ones
         * ignore it). */
        "window.meniscus { backdrop-filter: blur(18px); box-shadow: none; color: #fff; }\n"
        /* The GTK theme gives the terminal widget an opaque view colour; VTE
         * draws its own (clear) background, so the theme's goes. */
        "vte-terminal { background-color: transparent; padding: 0; }\n"
        ".meniscus-search { background-color: rgba(255,255,255,0.10); padding: 5px; margin-top: 8px; border-radius: 12px; }\n"
        ".meniscus-search entry, .meniscus-search button { min-height: 28px; border: none; border-radius: 8px; box-shadow: none;"
        " background: rgba(255,255,255,0.10); color: #f3f1f6; }\n"
        ".meniscus-search button:hover { background: rgba(255,255,255,0.18); }\n"
        ".meniscus-search entry:focus-within { outline: 1.5px solid %s; outline-offset: -1px; }\n"
        "paned > separator { min-width: 1px; min-height: 1px; background-color: %s; background-clip: border-box; }\n"
        /* The dots every Forge window has: close in the accent, the others
         * faint, their symbols only under the pointer. */
        "meniscus-desk .forge-dot { background-color: rgba(255,255,255,0.18); }\n"
        "meniscus-desk .forge-dot.close { background-color: %s; }\n"
        "window:backdrop meniscus-desk .forge-dots:not(:hover) .forge-dot { background-color: rgba(255,255,255,0.126); }\n"
        "window:backdrop meniscus-desk .forge-dots:not(:hover) .forge-dot.close { background-color: %s; }\n"
        "meniscus-desk .forge-dots:hover .forge-dot { color: #f3f1f6; }\n"
        "meniscus-desk .forge-dots:hover .forge-dot.close { color: %s; }\n"
        /* Small light text over any wallpaper: a little more of the glass's
         * navy than other windows have, and much more on light glass. */
        "window.meniscus { background: rgba(24,28,52,%s); border-radius: 18px; }\n",
        close, line, close, close_away, on_close,
        the_theme.dark ? "0.24" : "0.62");
    gtk_css_provider_load_from_string(css, text);

    GtkSettings *gs = gtk_settings_get_default();
    if (gs) {
#if GTK_CHECK_VERSION(4, 20, 0)
        g_object_set(gs, "gtk-interface-color-scheme",
                     the_theme.dark ? GTK_INTERFACE_COLOR_SCHEME_DARK : GTK_INTERFACE_COLOR_SCHEME_LIGHT, NULL);
#else
        g_object_set(gs, "gtk-application-prefer-dark-theme", the_theme.dark, NULL);
#endif
    }
}

static void style_meniscus_terminal(Win *w, VteTerminal *t)
{
    ForgePalette p;
    meniscus_theme_palette(w->desk ? meniscus_desk_get_theme(w->desk) : "reef", &p);
    vte_terminal_set_colors(t, &p.fg, &p.bg, p.ansi, 16);
    vte_terminal_set_color_cursor(t, &p.cursor);
    vte_terminal_set_color_cursor_foreground(t, &p.cursor_fg);
    vte_terminal_set_color_highlight(t, &p.selection);
    vte_terminal_set_color_highlight_foreground(t, NULL);
    vte_terminal_set_cursor_shape(t, VTE_CURSOR_SHAPE_BLOCK);

    PangoFontDescription *fd = meniscus_font_description();
    vte_terminal_set_font(t, fd);
    double scale = 1.0;
    PangoContext *pc = gtk_widget_get_pango_context(GTK_WIDGET(t));
    if (pc) {
        PangoFontMetrics *m = pango_context_get_metrics(pc, fd, NULL);
        if (m) {
            double h = (pango_font_metrics_get_ascent(m) + pango_font_metrics_get_descent(m)) / (double)PANGO_SCALE;
            if (h > 1.0)
                scale = CLAMP(22.1 / h, 1.0, 2.0);
            pango_font_metrics_unref(m);
        }
    }
    vte_terminal_set_cell_height_scale(t, scale);
    pango_font_description_free(fd);
    vte_terminal_set_scrollback_lines(t, the_settings.scrollback);
    GtkWidget *layer = g_object_get_data(G_OBJECT(t), "meniscus-logo-layer");
    if (layer)
        gtk_widget_queue_draw(layer);
}

static void for_each_term(GtkWidget *w, void (*fn)(VteTerminal *, gpointer), gpointer data)
{
    if (VTE_IS_TERMINAL(w)) {
        fn(VTE_TERMINAL(w), data);
    } else if (GTK_IS_OVERLAY(w)) {
        GtkWidget *c = gtk_overlay_get_child(GTK_OVERLAY(w));
        if (c)
            for_each_term(c, fn, data);
    } else if (GTK_IS_PANED(w)) {
        for_each_term(gtk_paned_get_start_child(GTK_PANED(w)), fn, data);
        for_each_term(gtk_paned_get_end_child(GTK_PANED(w)), fn, data);
    } else if (GTK_IS_BOX(w)) {
        for (GtkWidget *c = gtk_widget_get_first_child(w); c; c = gtk_widget_get_next_sibling(c))
            for_each_term(c, fn, data);
    }
}

static void style_cb(VteTerminal *t, gpointer data)
{
    style_meniscus_terminal(data, t);
}

static void restyle_window(Win *w)
{
    for (guint i = 0; i < w->tabs->len; i++)
        for_each_term(((Tab *)g_ptr_array_index(w->tabs, i))->page, style_cb, w);
}

static void restyle_all(void)
{
    if (!the_app)
        return;
    for (GList *l = gtk_application_get_windows(GTK_APPLICATION(the_app)); l; l = l->next) {
        Win *w = g_object_get_data(G_OBJECT(l->data), "forge-win");
        if (!w)
            continue;
        restyle_window(w);
    }
}

static void on_meniscus_theme_changed(MeniscusDesk *desk, const char *name, gpointer data)
{
    (void)desk; (void)name;
    Win *w = data;
    restyle_window(w);
    if (w->current && w->current->focus)
        gtk_widget_grab_focus(GTK_WIDGET(w->current->focus));
}

/* ---- Meniscus logo overlay (draws lit 960px-downscaled logos over VTE) -- */

typedef struct {
    Win *win;
    VteTerminal *term;
    char theme[32];
    int surf_size;
    cairo_surface_t *surf[MENISCUS_LOGO_COUNT];
    /* What the pill was last told about this terminal. */
    long columns, rows, line;
    guint info_idle;
} LogoLayer;

static void logo_layer_free(gpointer data)
{
    LogoLayer *ll = data;
    if (ll->info_idle)
        g_source_remove(ll->info_idle);
    for (int i = 0; i < MENISCUS_LOGO_COUNT; i++)
        if (ll->surf[i])
            cairo_surface_destroy(ll->surf[i]);
    g_free(ll);
}

static cairo_surface_t *logo_layer_get(LogoLayer *ll, const char *name, int px_size)
{
    int idx = -1;
    for (int i = 0; i < MENISCUS_LOGO_COUNT; i++)
        if (!strcmp(meniscus_logo_names[i], name))
            idx = i;
    if (idx < 0 || px_size <= 0)
        return NULL;
    const char *theme = (ll->win && ll->win->desk) ? meniscus_desk_get_theme(ll->win->desk) : "reef";
    int sz = CLAMP(px_size, 64, 512);
    if (strcmp(ll->theme, theme) != 0 || ll->surf_size != sz) {
        for (int i = 0; i < MENISCUS_LOGO_COUNT; i++) {
            if (ll->surf[i]) {
                cairo_surface_destroy(ll->surf[i]);
                ll->surf[i] = NULL;
            }
        }
        g_strlcpy(ll->theme, theme, sizeof(ll->theme));
        ll->surf_size = sz;
    }
    if (!ll->surf[idx]) {
        float pal[4][3];
        meniscus_theme_raw_palette(theme, pal);
        guint8 *rgba = g_malloc((size_t)sz * sz * 4);
        if (meniscus_logo_render_rgba(name, sz, pal, rgba)) {
            cairo_surface_t *s = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, sz, sz);
            unsigned char *dst = cairo_image_surface_get_data(s);
            int stride = cairo_image_surface_get_stride(s);
            for (int y = 0; y < sz; y++) {
                guint32 *row = (guint32 *)(dst + y * stride);
                const guint8 *src = rgba + (size_t)y * sz * 4;
                for (int x = 0; x < sz; x++) {
                    guint8 r = src[x * 4 + 0], g = src[x * 4 + 1];
                    guint8 b = src[x * 4 + 2], a = src[x * 4 + 3];
                    guint8 pr = (guint8)((r * a + 127) / 255);
                    guint8 pg = (guint8)((g * a + 127) / 255);
                    guint8 pb = (guint8)((b * a + 127) / 255);
                    row[x] = ((guint32)a << 24) | ((guint32)pr << 16) | ((guint32)pg << 8) | pb;
                }
            }
            cairo_surface_mark_dirty(s);
            ll->surf[idx] = s;
        }
        g_free(rgba);
    }
    return ll->surf[idx];
}

static void update_info(Win *w);
static gboolean has_running_child(VteTerminal *t);

static gboolean info_idle(gpointer data)
{
    LogoLayer *ll = data;
    ll->info_idle = 0;
    Tab *tab = g_object_get_data(G_OBJECT(ll->term), "forge-tab");
    if (tab && tab == ll->win->current && tab->focus == ll->term)
        update_info(ll->win);
    return G_SOURCE_REMOVE;
}

/* This layer is redrawn when the terminal's size or text changes, which is
 * when the pill may be out of date: a new grid, or the shell waiting on a new
 * line (a command such as git checkout has finished). No timer. */
static void watch_info(LogoLayer *ll)
{
    long columns = vte_terminal_get_column_count(ll->term), rows = vte_terminal_get_row_count(ll->term);
    long col = 0, line = 0;
    vte_terminal_get_cursor_position(ll->term, &col, &line);
    if (line != ll->line && has_running_child(ll->term))
        line = ll->line;
    if (columns == ll->columns && rows == ll->rows && line == ll->line)
        return;
    ll->columns = columns;
    ll->rows = rows;
    ll->line = line;
    if (!ll->info_idle)
        ll->info_idle = g_idle_add(info_idle, ll);
}

static void logo_layer_draw(GtkDrawingArea *area, cairo_t *cr, int width, int height, gpointer data)
{
    (void)area; (void)width;
    LogoLayer *ll = data;
    if (!ll || !ll->term)
        return;
    watch_info(ll);
    double cw = (double)vte_terminal_get_char_width(ll->term);
    double ch = (double)vte_terminal_get_char_height(ll->term);
    if (cw < 1.0 || ch < 1.0)
        return;
    int vis_rows = MIN((int)ceil(height / ch), (int)vte_terminal_get_row_count(ll->term));
    int dpr = MAX(1, gtk_widget_get_scale_factor(GTK_WIDGET(area)));

    typedef struct { char name[16]; int col; int origin_row; char mode; gboolean broken; } Hit;
    Hit hits[16];
    int nhits = 0;

    static const int scan_cols[] = { 0, 20, 40, 60, 80 };
    for (int ci = 0; ci < 5; ci++) {
        int col = scan_cols[ci];
        if (col * cw > width)
            break;
        /* A logo's rows stand under each other. If a narrower pane wrapped the
         * lines beside it, they don't any more and the picture would cover
         * text: then it is left out (it comes back with the width). */
        int prev_row = -2, prev_lrow = -1, prev_hit = -1;
        for (int r = 0; r < vis_rows; r++) {
            g_autofree char *uri = vte_terminal_check_hyperlink_at(
                ll->term, col * cw + cw * 0.5, r * ch + ch * 0.5);
            if (!uri || !g_str_has_prefix(uri, "meniscus-logo://"))
                continue;
            const char *rest = uri + strlen("meniscus-logo://");
            char name[16] = { 0 };
            int lrow = 0;
            char mode = 'm';
            if (sscanf(rest, "%15[^/]/%d/%c", name, &lrow, &mode) < 2)
                continue;
            int origin = r - lrow;
            int last = prev_hit;
            gboolean same = last >= 0 && lrow == prev_lrow + 1
                            && !strcmp(hits[last].name, name) && hits[last].mode == mode;
            gboolean below = same && r == prev_row + 1;
            prev_row = r;
            prev_lrow = lrow;
            if (same) {
                if (!below)
                    hits[last].broken = TRUE;
                continue;
            }
            prev_hit = -1;
            if (nhits < 16) {
                /* Its first rows may be scrolled off, but not be missing. */
                hits[nhits].broken = lrow > 0 && r > 0;
                prev_hit = nhits;
                g_strlcpy(hits[nhits].name, name, sizeof(hits[nhits].name));
                hits[nhits].col = col;
                hits[nhits].origin_row = origin;
                hits[nhits].mode = mode;
                nhits++;
            }
        }
    }

    for (int k = 0; k < nhits; k++) {
        if (hits[k].broken)
            continue;
        double draw_sz = (hits[k].mode == 's') ? floor(6.2 * ch) : floor(10.6 * ch);
        cairo_surface_t *s = logo_layer_get(ll, hits[k].name, (int)lrint(draw_sz * dpr));
        if (!s)
            continue;
        double x = hits[k].col * cw;
        double y = hits[k].origin_row * ch;
        double sc = draw_sz / (double)cairo_image_surface_get_width(s);
        cairo_save(cr);
        cairo_translate(cr, x, y);
        cairo_scale(cr, sc, sc);
        cairo_set_source_surface(cr, s, 0, 0);
        cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_GOOD);
        cairo_paint(cr);
        cairo_restore(cr);
    }
}

static void queue_logo_draw(gpointer unused, gpointer data)
{
    (void)unused;
    if (GTK_IS_WIDGET(data))
        gtk_widget_queue_draw(GTK_WIDGET(data));
}

static GtkWidget *wrap_with_logo_layer(Win *w, VteTerminal *t)
{
    GtkWidget *ov = gtk_overlay_new();
    gtk_widget_set_hexpand(ov, TRUE);
    gtk_widget_set_vexpand(ov, TRUE);
    gtk_overlay_set_child(GTK_OVERLAY(ov), GTK_WIDGET(t));

    GtkWidget *da = gtk_drawing_area_new();
    gtk_widget_set_hexpand(da, TRUE);
    gtk_widget_set_vexpand(da, TRUE);
    gtk_widget_set_can_target(da, FALSE);
    LogoLayer *ll = g_new0(LogoLayer, 1);
    ll->win = w;
    ll->term = t;
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(da), logo_layer_draw, ll, logo_layer_free);
    gtk_overlay_add_overlay(GTK_OVERLAY(ov), da);
    g_object_set_data(G_OBJECT(t), "meniscus-logo-layer", da);

    g_signal_connect_swapped(t, "contents-changed", G_CALLBACK(gtk_widget_queue_draw), da);
    g_signal_connect_swapped(t, "char-size-changed", G_CALLBACK(gtk_widget_queue_draw), da);
    GtkAdjustment *vadj = gtk_scrollable_get_vadjustment(GTK_SCROLLABLE(t));
    if (vadj)
        g_signal_connect(vadj, "value-changed", G_CALLBACK(queue_logo_draw), da);
    return ov;
}

static void reload_config(void)
{
    g_autofree char *tp = forge_config_path("theme.json");
    g_autofree char *sp = forge_config_path("terminal.json");
    forge_theme_load(tp, &the_theme);
    forge_settings_load(sp, &the_settings);
    meniscus_set_forge_accent(&the_theme.accent);
    apply_css();
    restyle_all();
    if (the_app) {
        for (GList *l = gtk_application_get_windows(GTK_APPLICATION(the_app)); l; l = l->next) {
            Win *w = g_object_get_data(G_OBJECT(l->data), "forge-win");
            if (w && w->desk)
                meniscus_desk_refresh_forge_accent(w->desk);
        }
    }
}

static void on_config_changed(GFileMonitor *m, GFile *f, GFile *o, GFileMonitorEvent ev, gpointer d)
{
    (void)m; (void)f; (void)o; (void)d;
    /* Writers usually rename a temp file over it, so any of these will do. */
    if (ev == G_FILE_MONITOR_EVENT_CHANGED || ev == G_FILE_MONITOR_EVENT_CREATED
        || ev == G_FILE_MONITOR_EVENT_RENAMED || ev == G_FILE_MONITOR_EVENT_MOVED_IN
        || ev == G_FILE_MONITOR_EVENT_CHANGES_DONE_HINT || ev == G_FILE_MONITOR_EVENT_DELETED)
        reload_config();
}

static void watch_config(void)
{
    /* Watch the folder, not the files: they get replaced, and may not exist yet. */
    g_autofree char *dir = g_build_filename(g_get_user_config_dir(), "forge", NULL);
    g_mkdir_with_parents(dir, 0755);
    g_autoptr(GFile) f = g_file_new_for_path(dir);
    GFileMonitor *mon = g_file_monitor_directory(f, G_FILE_MONITOR_WATCH_MOVES, NULL, NULL);
    if (mon)
        g_signal_connect(mon, "changed", G_CALLBACK(on_config_changed), NULL);
}

/* ---- helpers ------------------------------------------------------------ */

static const char *user_shell(void)
{
    const char *s = g_getenv("SHELL");
    if (s && *s)
        return s;
    struct passwd *pw = getpwuid(getuid());
    if (pw && pw->pw_shell && *pw->pw_shell)
        return pw->pw_shell;
    return "/bin/sh";
}

static char *dir_of(VteTerminal *t)
{
    /* The termprop is a URI object with its own getter; this old one still
     * gives the OSC 7 string, which is all we want. */
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    const char *uri = t ? vte_terminal_get_current_directory_uri(t) : NULL;
    G_GNUC_END_IGNORE_DEPRECATIONS
    return uri ? g_filename_from_uri(uri, NULL, NULL) : NULL;
}

static gboolean has_running_child(VteTerminal *t)
{
    VtePty *pty = vte_terminal_get_pty(t);
    GPid pid = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(t), "forge-pid"));
    if (!pty || pid <= 0)
        return FALSE;
    pid_t fg = tcgetpgrp(vte_pty_get_fd(pty));
    return fg > 0 && fg != pid;
}

static void running_cb(VteTerminal *t, gpointer data)
{
    if (has_running_child(t))
        *(gboolean *)data = TRUE;
}

static gboolean tab_running(Tab *tab)
{
    gboolean r = FALSE;
    for_each_term(tab->page, running_cb, &r);
    return r;
}

typedef struct { void (*yes)(gpointer); gpointer data; } AskCtx;

static void ask_done(GObject *src, GAsyncResult *res, gpointer ud)
{
    AskCtx *cx = ud;
    int r = gtk_alert_dialog_choose_finish(GTK_ALERT_DIALOG(src), res, NULL);
    if (r == 1)
        cx->yes(cx->data);
    g_free(cx);
}

static void ask(Win *w, const char *message, void (*yes)(gpointer), gpointer data)
{
    GtkAlertDialog *d = gtk_alert_dialog_new("%s", message);
    const char *buttons[] = { "Cancel", "Close anyway", NULL };
    gtk_alert_dialog_set_buttons(d, buttons);
    gtk_alert_dialog_set_cancel_button(d, 0);
    gtk_alert_dialog_set_default_button(d, 0);
    AskCtx *c = g_new(AskCtx, 1);
    c->yes = yes;
    c->data = data;
    gtk_alert_dialog_choose(d, w->window, NULL, ask_done, c);
    g_object_unref(d);
}

/* ---- tabs and panes ------------------------------------------------------ */

static void tab_select(Win *w, Tab *tab);
static VteTerminal *new_pane(Win *w, Tab *tab, const char *workdir, char **command, gboolean fetch);
static void tab_close_now(Tab *tab);

static char *format_where(const char *dir)
{
    if (!dir || !*dir)
        return g_strdup("~");
    const char *home = g_get_home_dir();
    if (home && *home) {
        size_t len = strlen(home);
        if (!strcmp(dir, home))
            return g_strdup("~");
        if (!strncmp(dir, home, len) && dir[len] == '/')
            return g_strdup_printf("~%s", dir + len);
    }
    return g_strdup(dir);
}

/* The folder whose branch the pill shows: the shell's, if it is on this
 * machine. Shells that don't say (no vte.sh) are asked through /proc. */
static char *local_folder(VteTerminal *t)
{
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    const char *uri = vte_terminal_get_current_directory_uri(t);
    G_GNUC_END_IGNORE_DEPRECATIONS
    if (uri) {
        g_autofree char *host = NULL;
        char *dir = g_filename_from_uri(uri, &host, NULL);
        if (host && *host && g_ascii_strcasecmp(host, "localhost")
            && g_ascii_strcasecmp(host, g_get_host_name()))
            g_clear_pointer(&dir, g_free);
        return dir;
    }
    int pid = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(t), "forge-pid"));
    if (pid <= 0)
        return NULL;
    g_autofree char *link = g_strdup_printf("/proc/%d/cwd", pid);
    return g_file_read_link(link, NULL);
}

static void update_info(Win *w)
{
    Tab *tab = w->current;
    if (!w->desk || w->closing || !tab || !tab->focus)
        return;
    g_autofree char *folder = local_folder(tab->focus);
    meniscus_desk_set_info(w->desk, folder, (int)vte_terminal_get_column_count(tab->focus),
                           (int)vte_terminal_get_row_count(tab->focus), (int)w->tabs->len);
}

static void on_window_active(GObject *window, GParamSpec *pspec, gpointer data)
{
    (void)pspec;
    if (gtk_window_is_active(GTK_WINDOW(window)))
        update_info(data);
}

static void update_title(Tab *tab)
{
    const char *t = tab->focus ? vte_terminal_get_termprop_string_by_id(
                                     tab->focus, VTE_PROPERTY_ID_XTERM_TITLE, NULL)
                                : NULL;
    g_autofree char *dir = dir_of(tab->focus);
    g_autofree char *base = dir ? g_path_get_basename(dir) : NULL;
    gtk_label_set_text(GTK_LABEL(tab->label), (t && *t) ? t : (base ? base : "Terminal"));
    if (tab->win->desk && tab == tab->win->current) {
        g_autofree char *pretty = format_where(dir ? dir : tab->win->workdir);
        meniscus_desk_set_where(tab->win->desk, pretty);
        update_info(tab->win);
    }
}

static void on_termprop(VteTerminal *t, const char *prop, gpointer data)
{
    (void)t;
    if (!strcmp(prop, VTE_TERMPROP_XTERM_TITLE) || !strcmp(prop, VTE_TERMPROP_CURRENT_DIRECTORY_URI)
        || !strcmp(prop, VTE_TERMPROP_SHELL_PRECMD))
        update_title(data);
}

static void on_focus_enter(GtkEventControllerFocus *c, gpointer data)
{
    Tab *tab = data;
    tab->focus = VTE_TERMINAL(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(c)));
    update_title(tab);
}

static VteTerminal *first_term(GtkWidget *w)
{
    if (VTE_IS_TERMINAL(w))
        return VTE_TERMINAL(w);
    if (GTK_IS_OVERLAY(w)) {
        GtkWidget *c = gtk_overlay_get_child(GTK_OVERLAY(w));
        return c ? first_term(c) : NULL;
    }
    if (GTK_IS_PANED(w)) {
        VteTerminal *t = first_term(gtk_paned_get_start_child(GTK_PANED(w)));
        return t ? t : first_term(gtk_paned_get_end_child(GTK_PANED(w)));
    }
    if (GTK_IS_BOX(w) && gtk_widget_get_first_child(w))
        return first_term(gtk_widget_get_first_child(w));
    return NULL;
}

/* Replace a pane (or a paned) by another widget in its parent. */
static void replace_child(GtkWidget *old, GtkWidget *repl)
{
    GtkWidget *parent = gtk_widget_get_parent(old);
    g_object_ref(old);
    if (GTK_IS_PANED(parent)) {
        gboolean start = gtk_paned_get_start_child(GTK_PANED(parent)) == old;
        if (start)
            gtk_paned_set_start_child(GTK_PANED(parent), repl);
        else
            gtk_paned_set_end_child(GTK_PANED(parent), repl);
    } else {
        gtk_box_remove(GTK_BOX(parent), old);
        gtk_box_append(GTK_BOX(parent), repl);
    }
    g_object_unref(old);
}

static void on_child_exited(VteTerminal *t, int status, gpointer data);

static void detach_exit_cb(VteTerminal *t, gpointer data)
{
    g_signal_handlers_disconnect_by_func(t, on_child_exited, data);
}

static void close_pane(VteTerminal *t)
{
    Tab *tab = g_object_get_data(G_OBJECT(t), "forge-tab");
    if (!tab || !tab->win || tab->win->closing)
        return;
    GtkWidget *node = GTK_WIDGET(t);
    GtkWidget *parent = gtk_widget_get_parent(node);
    if (GTK_IS_OVERLAY(parent)) {
        node = parent;
        parent = gtk_widget_get_parent(node);
    }
    if (!GTK_IS_PANED(parent)) {
        tab_close_now(tab);
        return;
    }
    g_signal_handlers_disconnect_by_func(t, on_child_exited, tab->win);
    GtkPaned *p = GTK_PANED(parent);
    GtkWidget *sib = gtk_paned_get_start_child(p) == node ? gtk_paned_get_end_child(p)
                                                          : gtk_paned_get_start_child(p);
    g_object_ref(sib);
    gtk_paned_set_start_child(p, NULL);
    gtk_paned_set_end_child(p, NULL);
    replace_child(GTK_WIDGET(p), sib);
    g_object_unref(sib);
    VteTerminal *next = first_term(sib);
    if (tab->focus == t)
        tab->focus = next;
    if (next)
        gtk_widget_grab_focus(GTK_WIDGET(next));
}

static void on_child_exited(VteTerminal *t, int status, gpointer data)
{
    Win *w = data;
    (void)status;
    if (w->hold || w->closing)
        return;
    close_pane(t);
}

static void on_spawned(VteTerminal *t, GPid pid, GError *err, gpointer data)
{
    (void)data;
    if (err) {
        g_autofree char *m = g_strdup_printf("\r\nCould not start the shell: %s\r\n", err->message);
        vte_terminal_feed(t, m, -1);
        return;
    }
    g_object_set_data(G_OBJECT(t), "forge-pid", GINT_TO_POINTER(pid));
}

static void open_link(GtkWidget *w, const char *uri)
{
    GtkUriLauncher *l = gtk_uri_launcher_new(uri);
    gtk_uri_launcher_launch(l, GTK_WINDOW(gtk_widget_get_root(w)), NULL, NULL, NULL);
    g_object_unref(l);
}

static void on_click(GtkGestureClick *g, int n, double x, double y, gpointer data)
{
    (void)n; (void)data;
    GdkModifierType st = gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(g));
    if (!(st & GDK_CONTROL_MASK))
        return;
    VteTerminal *t = VTE_TERMINAL(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(g)));
    g_autofree char *uri = vte_terminal_check_hyperlink_at(t, x, y);
    if (!uri) {
        int tag;
        uri = vte_terminal_check_match_at(t, x, y, &tag);
    }
    if (uri && !g_str_has_prefix(uri, "meniscus-logo://")) {
        gtk_gesture_set_state(GTK_GESTURE(g), GTK_EVENT_SEQUENCE_CLAIMED);
        open_link(GTK_WIDGET(t), uri);
    }
}

/* --- Starting a pane's shell, after the fetch screen ------------------
 * A new tab can show forge-fetch's screen first (terminal.json
 * fetchOnStart): forge-fetch runs on a pipe, its output goes into the
 * terminal, then the shell starts below it. Done here rather than in the
 * shell's rc file, so it works with any shell and never runs for
 * non-interactive ones. If forge-fetch is missing, fails or is slow, the
 * shell starts anyway. */

#define FETCH_WAIT_MS 1500

typedef struct {
    VteTerminal *t;
    char **argv, **env, *dir;
    GSubprocess *fetch;
    guint timeout;
    gboolean waiting_for_map; /* the fetch hasn't started yet */
    gboolean started;         /* the shell */
    int refs;                 /* the timeout's and the fetch's */
    char *fetch_cmd;
} Start;

static void start_unref(Start *st)
{
    if (--st->refs > 0)
        return;
    g_clear_object(&st->fetch);
    g_object_unref(st->t);
    g_strfreev(st->argv);
    g_strfreev(st->env);
    g_free(st->dir);
    g_free(st->fetch_cmd);
    g_free(st);
}

/* GSK_RENDERER was set by this process, not by the user: not for the shell. */
static gboolean renderer_is_ours;

static void start_shell(Start *st)
{
    if (st->started)
        return;
    st->started = TRUE;
    /* VTE adds this process's environment to st->env, and with it a
     * GSK_RENDERER that is only meant for us. st->env is already complete. */
    int flags = G_SPAWN_SEARCH_PATH | (renderer_is_ours ? (int)VTE_SPAWN_NO_PARENT_ENVV : 0);
    vte_terminal_spawn_async(st->t, VTE_PTY_DEFAULT, st->dir, st->argv, st->env, (GSpawnFlags)flags, NULL,
                             NULL, NULL, -1, NULL, on_spawned, NULL);
}

static void fetch_on_map(GtkWidget *widget, gpointer data);

/* The fetch is over (or never ran): the timeout isn't needed any more. */
static void drop_timeout(Start *st)
{
    if (st->timeout) {
        g_source_remove(st->timeout);
        st->timeout = 0;
        start_unref(st);
    }
}

/* A shell started after waiting: not if the tab was closed meanwhile. */
static void start_shell_later(Start *st)
{
    if (gtk_widget_get_root(GTK_WIDGET(st->t)))
        start_shell(st);
    else
        st->started = TRUE;
}

static gboolean fetch_timed_out(gpointer data)
{
    Start *st = data;
    st->timeout = 0;
    start_shell_later(st);
    if (st->waiting_for_map) {
        /* Never shown: the fetch won't run, so its share goes too. */
        st->waiting_for_map = FALSE;
        g_signal_handlers_disconnect_by_func(st->t, fetch_on_map, st);
        start_unref(st);
    } else if (st->fetch) {
        g_subprocess_force_exit(st->fetch); /* fetch_done lets go of it */
    }
    start_unref(st);
    return G_SOURCE_REMOVE;
}

static void fetch_done(GObject *src, GAsyncResult *res, gpointer data)
{
    Start *st = data;
    g_autofree char *out = NULL;
    g_autoptr(GError) err = NULL;
    if (g_subprocess_communicate_utf8_finish(G_SUBPROCESS(src), res, &out, NULL, &err) && out && !st->started
        && g_subprocess_get_successful(G_SUBPROCESS(src))) {
        /* The terminal wants CR LF; the fetch writes LF. */
        g_auto(GStrv) lines = g_strsplit(out, "\n", -1);
        g_autofree char *crlf = g_strjoinv("\r\n", lines);
        vte_terminal_feed(st->t, crlf, -1);
    }
    start_shell_later(st);
    drop_timeout(st);
    start_unref(st);
}

static gboolean fetch_begin(gpointer data);

/* A new split has VTE's default 80 columns until it has been laid out, which
 * is a frame or two after it is mapped. */
typedef struct { Start *st; int frames; } FetchWait;

static gboolean fetch_wait_tick(GtkWidget *widget, GdkFrameClock *clock, gpointer data)
{
    (void)widget; (void)clock;
    FetchWait *fw = data;
    if (++fw->frames < 3)
        return G_SOURCE_CONTINUE;
    fetch_begin(g_steal_pointer(&fw->st));
    return G_SOURCE_REMOVE;
}

static void fetch_wait_free(gpointer data)
{
    FetchWait *fw = data;
    if (fw->st)
        start_unref(fw->st); /* closed before it was laid out */
    g_free(fw);
}

static void fetch_on_map(GtkWidget *widget, gpointer data)
{
    Start *st = data;
    g_signal_handlers_disconnect_by_func(widget, fetch_on_map, data);
    st->waiting_for_map = FALSE;
    if (st->fetch_cmd) {
        FetchWait *fw = g_new0(FetchWait, 1);
        fw->st = st;
        gtk_widget_add_tick_callback(widget, fetch_wait_tick, fw, fetch_wait_free);
        return;
    }
    /* After this frame's layout (idle runs below GTK's redraw priority), so
     * the terminal knows its real width rather than VTE's default 80. */
    g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, fetch_begin, st, NULL);
}

static gboolean fetch_begin(gpointer data)
{
    Start *st = data;
    if (st->started) {
        /* Timed out meanwhile: the fetch's share goes. */
        start_unref(st);
        return G_SOURCE_REMOVE;
    }
    g_autofree char *cols = g_strdup_printf("%ld", vte_terminal_get_column_count(st->t));
    g_autoptr(GSubprocessLauncher) l = g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_STDOUT_PIPE
                                                                 | G_SUBPROCESS_FLAGS_STDERR_SILENCE);
    g_subprocess_launcher_set_environ(l, st->env);
    g_subprocess_launcher_setenv(l, "COLUMNS", cols, TRUE);
    g_subprocess_launcher_set_cwd(l, st->dir);
    const char *argv[] = { st->fetch_cmd, "fetch", NULL };
    st->fetch = g_subprocess_launcher_spawnv(l, argv, NULL);
    if (!st->fetch) {
        start_shell(st);
        drop_timeout(st);
        start_unref(st);
        return G_SOURCE_REMOVE;
    }
    g_subprocess_communicate_utf8_async(st->fetch, NULL, NULL, fetch_done, st);
    return G_SOURCE_REMOVE;
}

static void meniscus_ripple_at_cursor(Win *w, VteTerminal *t, double amp)
{
    if (!w || !w->desk)
        return;
    glong col = 0, row = 0;
    vte_terminal_get_cursor_position(t, &col, &row);
    GtkAdjustment *vadj = gtk_scrollable_get_vadjustment(GTK_SCROLLABLE(t));
    double vrow = vadj ? (double)row - gtk_adjustment_get_value(vadj) : (double)row;
    double cw = (double)vte_terminal_get_char_width(t);
    double ch = (double)vte_terminal_get_char_height(t);
    graphene_point_t pt = GRAPHENE_POINT_INIT((float)(col * cw + cw * 0.5),
                                              (float)(vrow * ch + ch * 0.5));
    graphene_point_t out;
    if (gtk_widget_compute_point(GTK_WIDGET(t), GTK_WIDGET(w->desk), &pt, &out))
        meniscus_desk_ripple(w->desk, out.x, out.y, amp);
    else
        meniscus_desk_poke(w->desk);
}

static gboolean on_meniscus_key_pressed(GtkEventControllerKey *c, guint keyval,
                                        guint keycode, GdkModifierType state, gpointer data)
{
    (void)keycode;
    Win *w = data;
    VteTerminal *t = VTE_TERMINAL(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(c)));
    if (!w || !w->desk)
        return FALSE;
    meniscus_desk_poke(w->desk);
    if (keyval == GDK_KEY_Return || keyval == GDK_KEY_KP_Enter) {
        meniscus_ripple_at_cursor(w, t, 1.3);
    } else if (!(state & (GDK_CONTROL_MASK | GDK_ALT_MASK | GDK_SUPER_MASK))) {
        gunichar ch = gdk_keyval_to_unicode(keyval);
        if ((ch >= 0x20 && ch != 0x7f) || keyval == GDK_KEY_BackSpace
            || keyval == GDK_KEY_Delete || keyval == GDK_KEY_Tab)
            meniscus_ripple_at_cursor(w, t, 0.4);
    }
    return FALSE;
}

static void on_meniscus_contents_changed(VteTerminal *t, gpointer data)
{
    (void)t;
    Win *w = data;
    if (w && w->desk)
        meniscus_desk_poke(w->desk);
}

static void setup_meniscus_shell_env(Win *w, GStrv *envp, const char *shell)
{
    *envp = g_environ_setenv(*envp, "MENISCUS", "1", TRUE);
    if (renderer_is_ours)
        *envp = g_environ_unsetenv(*envp, "GSK_RENDERER");
    g_autofree char *self_exe = g_file_read_link("/proc/self/exe", NULL);
    g_autofree char *exe_dir = self_exe ? g_path_get_dirname(self_exe) : NULL;
    const char *helper_dir = g_getenv("MENISCUS_HELPERDIR");
    const char *add_dir = (helper_dir && *helper_dir) ? helper_dir : exe_dir;
    if (add_dir && *add_dir) {
        const char *old_path = g_environ_getenv(*envp, "PATH");
        g_autofree char *new_path = old_path ? g_strdup_printf("%s:%s", add_dir, old_path)
                                             : g_strdup(add_dir);
        *envp = g_environ_setenv(*envp, "PATH", new_path, TRUE);
    }

    ForgePalette p;
    meniscus_theme_palette(w->desk ? meniscus_desk_get_theme(w->desk) : "reef", &p);
    int hr = (int)CLAMP(floor(p.cursor.red * 255.0 + 0.5), 0, 255);
    int hg = (int)CLAMP(floor(p.cursor.green * 255.0 + 0.5), 0, 255);
    int hb = (int)CLAMP(floor(p.cursor.blue * 255.0 + 0.5), 0, 255);

    g_autofree char *base = g_path_get_basename(shell);
    if (!g_strcmp0(base, "zsh")) {
        const char *orig_zdot = g_getenv("ZDOTDIR");
        if (!orig_zdot || !*orig_zdot)
            orig_zdot = g_get_home_dir();
        g_autofree char *shim = g_build_filename(g_get_user_runtime_dir(),
                                                 "forge-meniscus-zdot", NULL);
        if (g_mkdir_with_parents(shim, 0700) == 0) {
            g_autofree char *zshenv = g_strdup_printf(
                "ZDOTDIR='%s'\n[ -f \"$ZDOTDIR/.zshenv\" ] && source \"$ZDOTDIR/.zshenv\"\n"
                "ZDOTDIR='%s'\n", orig_zdot, shim);
            g_autofree char *zprofile = g_strdup_printf(
                "ZDOTDIR='%s'\n[ -f \"$ZDOTDIR/.zprofile\" ] && source \"$ZDOTDIR/.zprofile\"\n"
                "ZDOTDIR='%s'\n", orig_zdot, shim);
            g_autofree char *zshrc = g_strdup_printf(
                "ZDOTDIR='%s'\n[ -f \"$ZDOTDIR/.zshrc\" ] && source \"$ZDOTDIR/.zshrc\"\n"
                "PROMPT=$'%%{\\e[38;2;%d;%d;%dm%%}❯%%{\\e[0m%%} '\n"
                "_meniscus_osc7() { printf '\\e]7;file://%%s%%s\\a' \"$HOST\" \"$PWD\"; }\n"
                "autoload -Uz add-zsh-hook 2>/dev/null && add-zsh-hook precmd _meniscus_osc7\n",
                orig_zdot, hr, hg, hb);
            g_autofree char *p1 = g_build_filename(shim, ".zshenv", NULL);
            g_autofree char *p2 = g_build_filename(shim, ".zprofile", NULL);
            g_autofree char *p3 = g_build_filename(shim, ".zshrc", NULL);
            g_file_set_contents(p1, zshenv, -1, NULL);
            g_file_set_contents(p2, zprofile, -1, NULL);
            g_file_set_contents(p3, zshrc, -1, NULL);
            *envp = g_environ_setenv(*envp, "ZDOTDIR", shim, TRUE);
        }
    } else {
        g_autofree char *ps1 = g_strdup_printf("\\[\\e[38;2;%d;%d;%dm\\]❯\\[\\e[0m\\] ", hr, hg, hb);
        *envp = g_environ_setenv(*envp, "PS1", ps1, TRUE);
        *envp = g_environ_setenv(*envp, "PROMPT_COMMAND",
                                 "printf '\\033]7;file://%s%s\\007' \"${HOSTNAME:-localhost}\" \"$PWD\"",
                                 TRUE);
    }
}

/* The fetch screen is this same program run as "meniscus fetch". */
static char *own_path(void)
{
    char *self = g_file_read_link("/proc/self/exe", NULL);
    /* "... (deleted)" after an update under a running terminal. */
    if (self && g_file_test(self, G_FILE_TEST_IS_EXECUTABLE))
        return self;
    g_free(self);
    return g_find_program_in_path("meniscus");
}

static VteTerminal *new_pane(Win *w, Tab *tab, const char *workdir, char **command, gboolean fetch)
{
    GtkWidget *w_t = vte_terminal_new();
    VteTerminal *t = VTE_TERMINAL(w_t);
    gtk_widget_set_hexpand(w_t, TRUE);
    gtk_widget_set_vexpand(w_t, TRUE);
    g_object_set_data(G_OBJECT(t), "forge-tab", tab);
    style_meniscus_terminal(w, t);

    vte_terminal_set_allow_hyperlink(t, TRUE);
    vte_terminal_set_audible_bell(t, FALSE);
    vte_terminal_set_scroll_on_keystroke(t, TRUE);
    vte_terminal_set_mouse_autohide(t, TRUE);
    vte_terminal_set_enable_sixel(t, !!(vte_get_feature_flags() & VTE_FEATURE_FLAG_SIXEL));
    if (url_regex) {
        int tag = vte_terminal_match_add_regex(t, url_regex, 0);
        vte_terminal_match_set_cursor_name(t, tag, "pointer");
    }

    GtkEventController *fc = gtk_event_controller_focus_new();
    g_signal_connect(fc, "enter", G_CALLBACK(on_focus_enter), tab);
    gtk_widget_add_controller(w_t, fc);
    GtkGesture *click = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(click), 1);
    gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(click), GTK_PHASE_CAPTURE);
    g_signal_connect(click, "pressed", G_CALLBACK(on_click), NULL);
    gtk_widget_add_controller(w_t, GTK_EVENT_CONTROLLER(click));

    GtkEventController *kc = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(kc, GTK_PHASE_CAPTURE);
    g_signal_connect(kc, "key-pressed", G_CALLBACK(on_meniscus_key_pressed), w);
    gtk_widget_add_controller(w_t, kc);
    g_signal_connect(t, "contents-changed", G_CALLBACK(on_meniscus_contents_changed), w);

    g_signal_connect(t, "termprop-changed", G_CALLBACK(on_termprop), tab);
    g_signal_connect(t, "child-exited", G_CALLBACK(on_child_exited), w);

    /* A login shell, as other terminals do; or the command we were given. */
    const char *shell = user_shell();
    char *shell_argv[] = { (char *)shell, "-l", NULL };
    char **argv = command ? command : shell_argv;
    g_auto(GStrv) env = g_get_environ();
    env = g_environ_setenv(env, "TERM", "xterm-256color", TRUE);
    env = g_environ_setenv(env, "COLORTERM", "truecolor", TRUE);
    env = g_environ_unsetenv(env, "TERM_PROGRAM");
    /* So forge-fetch (and anything else) can tell which terminal it's in. */
    env = g_environ_setenv(env, "FORGE_TERMINAL", FORGE_VERSION, TRUE);
    env = g_environ_setenv(env, "FORGE_TERMINAL_FONT", "Martian Mono", TRUE);
    setup_meniscus_shell_env(w, &env, shell);
    const char *dir = (workdir && g_file_test(workdir, G_FILE_TEST_IS_DIR)) ? workdir : g_get_home_dir();

    Start *st = g_new0(Start, 1);
    st->t = g_object_ref(t);
    st->argv = g_strdupv(argv);
    st->env = g_strdupv(env);
    st->dir = g_strdup(dir);
    g_autofree char *fetch_path = fetch ? own_path() : NULL;
    if (fetch_path) {
        /* Once the tab is on screen (so its width is known); and never
         * longer than FETCH_WAIT_MS before the shell starts. */
        st->fetch_cmd = g_strdup(fetch_path);
        st->waiting_for_map = TRUE;
        g_signal_connect_data(t, "map", G_CALLBACK(fetch_on_map), st, NULL, G_CONNECT_AFTER);
        st->timeout = g_timeout_add(FETCH_WAIT_MS, fetch_timed_out, st);
        st->refs = 2; /* the timeout and the fetch */
    } else {
        st->refs = 1;
        start_shell(st);
        start_unref(st);
    }
    return t;
}

static void split(Win *w, GtkOrientation o)
{
    Tab *tab = w->current;
    if (!tab || !tab->focus)
        return;
    VteTerminal *cur = tab->focus;
    g_autofree char *dir = dir_of(cur);
    GtkWidget *paned = gtk_paned_new(o);
    gtk_widget_set_hexpand(paned, TRUE);
    gtk_widget_set_vexpand(paned, TRUE);
    gtk_paned_set_wide_handle(GTK_PANED(paned), FALSE);
    gtk_paned_set_resize_start_child(GTK_PANED(paned), TRUE);
    gtk_paned_set_resize_end_child(GTK_PANED(paned), TRUE);
    gtk_paned_set_shrink_start_child(GTK_PANED(paned), FALSE);
    gtk_paned_set_shrink_end_child(GTK_PANED(paned), FALSE);

    GtkWidget *old = GTK_WIDGET(cur);
    if (GTK_IS_OVERLAY(gtk_widget_get_parent(old)))
        old = gtk_widget_get_parent(old);
    g_object_ref(old);
    replace_child(old, paned);
    gtk_paned_set_start_child(GTK_PANED(paned), old);
    g_object_unref(old);
    VteTerminal *nt = new_pane(w, tab, dir, NULL, !w->dropdown && the_settings.fetch_on_start);
    GtkWidget *nw = wrap_with_logo_layer(w, nt);
    gtk_paned_set_end_child(GTK_PANED(paned), nw);
    gtk_widget_grab_focus(GTK_WIDGET(nt));
}

/* The chips, from two tabs on: the header already names a lone one's folder. */
static void show_tabs(Win *w)
{
    gtk_widget_set_visible(w->tabbox, w->tabs->len > 1);
}

static void tab_select(Win *w, Tab *tab)
{
    if (w->current && w->current->button)
        gtk_widget_remove_css_class(w->current->button, "active");
    w->current = tab;
    gtk_widget_add_css_class(tab->button, "active");
    show_tabs(w);
    gtk_stack_set_visible_child(GTK_STACK(w->stack), tab->page);
    update_title(tab);
    VteTerminal *t = tab->focus ? tab->focus : first_term(tab->page);
    if (t)
        gtk_widget_grab_focus(GTK_WIDGET(t));
}

static int tab_index(Win *w, Tab *tab)
{
    for (guint i = 0; i < w->tabs->len; i++)
        if (g_ptr_array_index(w->tabs, i) == tab)
            return (int)i;
    return -1;
}

static void dropdown_hide(Win *w);

static void tab_close_now(Tab *tab)
{
    Win *w = tab->win;
    int i = tab_index(w, tab);
    if (i < 0)
        return;
    g_ptr_array_remove_index(w->tabs, i);
    for_each_term(tab->page, detach_exit_cb, w);
    gtk_box_remove(GTK_BOX(w->tabbox), tab->button);
    gtk_stack_remove(GTK_STACK(w->stack), tab->page);
    if (w->current == tab)
        w->current = NULL;
    g_free(tab);
    show_tabs(w);
    if (w->tabs->len == 0) {
        if (w->dropdown)
            dropdown_hide(w); /* a fresh tab opens next time it's shown */
        else
            gtk_window_destroy(w->window);
        return;
    }
    if (!w->current)
        tab_select(w, g_ptr_array_index(w->tabs, MIN(i, (int)w->tabs->len - 1)));
    else
        update_info(w); /* one tab fewer */
}

static void tab_close_confirmed(gpointer data)
{
    tab_close_now(data);
}

static void tab_close(Win *w, Tab *tab)
{
    if (tab_running(tab))
        ask(w, "This tab is running a program. Close it anyway?", tab_close_confirmed, tab);
    else
        tab_close_now(tab);
}

static void on_tab_pressed(GtkGestureClick *g, int n, double x, double y, gpointer data)
{
    (void)n; (void)x; (void)y;
    Tab *tab = data;
    guint button = gtk_gesture_single_get_current_button(GTK_GESTURE_SINGLE(g));
    if (button == 2)
        tab_close(tab->win, tab);
    else
        tab_select(tab->win, tab);
}

static void on_tab_close_clicked(GtkButton *b, gpointer data)
{
    (void)b;
    Tab *tab = data;
    tab_close(tab->win, tab);
}

/* Line icons in the label colour, as thin as the other apps'. */
static void draw_icon(GtkDrawingArea *area, cairo_t *cr, int w, int h, gpointer data)
{
    GdkRGBA c;
    gtk_widget_get_color(GTK_WIDGET(area), &c);
    gdk_cairo_set_source_rgba(cr, &c);
    cairo_translate(cr, w / 2.0, h / 2.0);
    cairo_set_line_width(cr, 1.4);
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    char kind = *(const char *)data;
    if (kind == '+' || kind == 'x') {
        double r = kind == 'x' ? 3.0 : 5.0;
        if (kind == 'x')
            cairo_rotate(cr, G_PI / 4);
        cairo_move_to(cr, -r, 0);
        cairo_line_to(cr, r, 0);
        cairo_move_to(cr, 0, -r);
        cairo_line_to(cr, 0, r);
    } else {
        const double x = 6, y = 5, r = 2;
        cairo_new_sub_path(cr);
        cairo_arc(cr, x - r, -y + r, r, -G_PI / 2, 0);
        cairo_arc(cr, x - r, y - r, r, 0, G_PI / 2);
        cairo_arc(cr, -x + r, y - r, r, G_PI / 2, G_PI);
        cairo_arc(cr, -x + r, -y + r, r, G_PI, 1.5 * G_PI);
        cairo_close_path(cr);
        cairo_move_to(cr, kind == '|' ? 0 : -x, kind == '|' ? -y : 0);
        cairo_line_to(cr, kind == '|' ? 0 : x, kind == '|' ? y : 0);
    }
    cairo_stroke(cr);
}

/* kind: "+", "x", "|" (side by side) or "-" (stacked). */
static GtkWidget *icon_button(const char *kind, const char *tip)
{
    GtkWidget *b = gtk_button_new(), *icon = gtk_drawing_area_new();
    gtk_drawing_area_set_content_width(GTK_DRAWING_AREA(icon), 16);
    gtk_drawing_area_set_content_height(GTK_DRAWING_AREA(icon), 16);
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(icon), draw_icon, (gpointer)kind, NULL);
    gtk_widget_set_halign(icon, GTK_ALIGN_CENTER);
    gtk_widget_set_valign(icon, GTK_ALIGN_CENTER);
    gtk_button_set_child(GTK_BUTTON(b), icon);
    gtk_widget_set_focusable(b, FALSE);
    gtk_widget_set_valign(b, GTK_ALIGN_CENTER);
    gtk_widget_set_tooltip_text(b, tip);
    gtk_accessible_update_property(GTK_ACCESSIBLE(b), GTK_ACCESSIBLE_PROPERTY_LABEL, tip, -1);
    return b;
}

static Tab *new_tab(Win *w, const char *workdir, char **command)
{
    Tab *tab = g_new0(Tab, 1);
    tab->win = w;
    tab->page = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_set_hexpand(tab->page, TRUE);
    gtk_widget_set_vexpand(tab->page, TRUE);

    tab->button = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 2);
    gtk_widget_add_css_class(tab->button, "forge-tab");
    tab->label = gtk_label_new("Terminal");
    gtk_label_set_ellipsize(GTK_LABEL(tab->label), PANGO_ELLIPSIZE_END);
    gtk_label_set_max_width_chars(GTK_LABEL(tab->label), 22);
    GtkWidget *x = icon_button("x", "Close tab");
    gtk_widget_set_focus_on_click(x, FALSE);
    g_signal_connect(x, "clicked", G_CALLBACK(on_tab_close_clicked), tab);
    gtk_box_append(GTK_BOX(tab->button), tab->label);
    gtk_box_append(GTK_BOX(tab->button), x);
    GtkGesture *g = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(g), 0);
    g_signal_connect(g, "pressed", G_CALLBACK(on_tab_pressed), tab);
    gtk_widget_add_controller(tab->button, GTK_EVENT_CONTROLLER(g));

    /* After the current tab, as most terminals do. */
    int at = w->current ? tab_index(w, w->current) + 1 : (int)w->tabs->len;
    g_ptr_array_insert(w->tabs, at, tab);
    gtk_box_append(GTK_BOX(w->tabbox), tab->button);
    if (at > 0)
        gtk_box_reorder_child_after(GTK_BOX(w->tabbox), tab->button,
                                    ((Tab *)g_ptr_array_index(w->tabs, at - 1))->button);
    else
        gtk_box_reorder_child_after(GTK_BOX(w->tabbox), tab->button, NULL);
    gtk_stack_add_child(GTK_STACK(w->stack), tab->page);

    /* The fetch screen in an ordinary new tab: not the drop-down, nor a
     * command given with -e. */
    VteTerminal *t = new_pane(w, tab, workdir, command, !command && !w->dropdown && the_settings.fetch_on_start);
    tab->focus = t;
    gtk_box_append(GTK_BOX(tab->page), wrap_with_logo_layer(w, t));
    tab_select(w, tab);
    return tab;
}

static void new_tab_here(Win *w)
{
    g_autofree char *dir = (w->current) ? dir_of(w->current->focus) : NULL;
    new_tab(w, dir ? dir : w->workdir, NULL);
}

static void tab_step(Win *w, int delta)
{
    if (!w->current || w->tabs->len < 2)
        return;
    int n = (int)w->tabs->len;
    tab_select(w, g_ptr_array_index(w->tabs, (tab_index(w, w->current) + delta + n) % n));
}

static void tab_move(Win *w, int delta)
{
    if (!w->current)
        return;
    int i = tab_index(w, w->current), j = i + delta;
    if (j < 0 || j >= (int)w->tabs->len)
        return;
    Tab *other = g_ptr_array_index(w->tabs, j);
    g_ptr_array_remove_index(w->tabs, i);
    g_ptr_array_insert(w->tabs, j, w->current);
    gtk_box_reorder_child_after(GTK_BOX(w->tabbox), w->current->button,
                                delta > 0 ? other->button
                                          : (j > 0 ? ((Tab *)g_ptr_array_index(w->tabs, j - 1))->button
                                                   : NULL));
}

/* ---- shortcuts ----------------------------------------------------------- */

typedef struct {
    VteTerminal *best;
    double best_d;
    graphene_rect_t cur;
    GtkWidget *page;
    int dx, dy;
} FocusSearch;

static void focus_cb(VteTerminal *t, gpointer data)
{
    FocusSearch *s = data;
    graphene_rect_t r;
    if (!gtk_widget_compute_bounds(GTK_WIDGET(t), s->page, &r))
        return;
    double cx = s->cur.origin.x + s->cur.size.width / 2, cy = s->cur.origin.y + s->cur.size.height / 2;
    double rx = r.origin.x + r.size.width / 2, ry = r.origin.y + r.size.height / 2;
    double ddx = rx - cx, ddy = ry - cy;
    /* Along the direction; the cross axis counts double so a pane straight
     * across beats one that's merely nearer. */
    double along = ddx * s->dx + ddy * s->dy;
    double across = s->dx ? ddy : ddx;
    if (along < 1.0)
        return;
    double d = along + 2 * (across < 0 ? -across : across);
    if (!s->best || d < s->best_d) {
        s->best = t;
        s->best_d = d;
    }
}

static void focus_dir(Win *w, int dx, int dy)
{
    if (!w->current || !w->current->focus)
        return;
    FocusSearch s = { NULL, 0, { { 0, 0 }, { 0, 0 } }, w->current->page, dx, dy };
    if (!gtk_widget_compute_bounds(GTK_WIDGET(w->current->focus), s.page, &s.cur))
        return;
    for_each_term(s.page, focus_cb, &s);
    if (s.best)
        gtk_widget_grab_focus(GTK_WIDGET(s.best));
}

static void zoom(Win *w, double factor)
{
    if (!w->current || !w->current->focus)
        return;
    VteTerminal *t = w->current->focus;
    double s = factor == 0 ? 1.0 : CLAMP(vte_terminal_get_font_scale(t) * factor, 0.4, 5.0);
    vte_terminal_set_font_scale(t, s);
}

static void search_show(Win *w)
{
    gtk_widget_set_visible(w->search_bar, TRUE);
    gtk_widget_grab_focus(w->search_entry);
    gtk_editable_select_region(GTK_EDITABLE(w->search_entry), 0, -1);
}

static void search_hide(Win *w)
{
    gtk_widget_set_visible(w->search_bar, FALSE);
    if (w->current && w->current->focus) {
        vte_terminal_search_set_regex(w->current->focus, NULL, 0);
        gtk_widget_grab_focus(GTK_WIDGET(w->current->focus));
    }
}

static void search_changed(GtkSearchEntry *e, gpointer data)
{
    Win *w = data;
    if (!w->current || !w->current->focus)
        return;
    VteTerminal *t = w->current->focus;
    const char *text = gtk_editable_get_text(GTK_EDITABLE(e));
    if (!*text) {
        vte_terminal_search_set_regex(t, NULL, 0);
        return;
    }
    g_autofree char *esc = g_regex_escape_string(text, -1);
    g_autoptr(GError) err = NULL;
    VteRegex *rx = vte_regex_new_for_search(esc, -1, RX_CASELESS | RX_MULTILINE, &err);
    if (!rx)
        return;
    vte_terminal_search_set_regex(t, rx, 0);
    vte_terminal_search_set_wrap_around(t, TRUE);
    vte_terminal_search_find_next(t);
    vte_regex_unref(rx);
}

static void search_next(GtkWidget *e, gpointer data)
{
    (void)e;
    Win *w = data;
    if (w->current && w->current->focus)
        vte_terminal_search_find_next(w->current->focus);
}

static void search_prev(GtkWidget *e, gpointer data)
{
    (void)e;
    Win *w = data;
    if (w->current && w->current->focus)
        vte_terminal_search_find_previous(w->current->focus);
}

static void search_stop(GtkSearchEntry *e, gpointer data)
{
    (void)e;
    search_hide(data);
}

typedef enum {
    A_NEW_TAB, A_CLOSE_TAB, A_PREV, A_NEXT, A_MOVE_L, A_MOVE_R, A_SPLIT_H, A_SPLIT_V,
    A_LEFT, A_RIGHT, A_UP, A_DOWN, A_COPY, A_PASTE, A_FIND, A_ZIN, A_ZOUT, A_ZRESET
} Action;

static gboolean run_action(GtkWidget *widget, GVariant *args, gpointer data)
{
    (void)widget;
    Win *w = g_object_get_data(G_OBJECT(widget), "forge-win");
    Action a = GPOINTER_TO_INT(data);
    (void)args;
    if (!w)
        return FALSE;
    VteTerminal *t = w->current ? w->current->focus : NULL;
    switch (a) {
    case A_NEW_TAB: new_tab_here(w); break;
    case A_CLOSE_TAB: if (w->current) tab_close(w, w->current); break;
    case A_PREV: tab_step(w, -1); break;
    case A_NEXT: tab_step(w, 1); break;
    case A_MOVE_L: tab_move(w, -1); break;
    case A_MOVE_R: tab_move(w, 1); break;
    case A_SPLIT_H: split(w, GTK_ORIENTATION_HORIZONTAL); break;
    case A_SPLIT_V: split(w, GTK_ORIENTATION_VERTICAL); break;
    case A_LEFT: focus_dir(w, -1, 0); break;
    case A_RIGHT: focus_dir(w, 1, 0); break;
    case A_UP: focus_dir(w, 0, -1); break;
    case A_DOWN: focus_dir(w, 0, 1); break;
    case A_COPY: if (t) vte_terminal_copy_clipboard_format(t, VTE_FORMAT_TEXT); break;
    case A_PASTE: if (t) vte_terminal_paste_clipboard(t); break;
    case A_FIND: search_show(w); break;
    case A_ZIN: zoom(w, 1.1); break;
    case A_ZOUT: zoom(w, 1.0 / 1.1); break;
    case A_ZRESET: zoom(w, 0); break;
    }
    return TRUE;
}

static void add_shortcuts(Win *w)
{
    static const struct { const char *keys; Action a; } table[] = {
        { "<Control><Shift>t", A_NEW_TAB }, { "<Control><Shift>w", A_CLOSE_TAB },
        { "<Control>Page_Up", A_PREV }, { "<Control>Page_Down", A_NEXT },
        { "<Control><Shift>Page_Up", A_MOVE_L }, { "<Control><Shift>Page_Down", A_MOVE_R },
        { "<Control><Shift>e", A_SPLIT_H }, { "<Control><Shift>o", A_SPLIT_V },
        { "<Alt>Left", A_LEFT }, { "<Alt>Right", A_RIGHT }, { "<Alt>Up", A_UP }, { "<Alt>Down", A_DOWN },
        { "<Control><Shift>c", A_COPY }, { "<Control><Shift>v", A_PASTE },
        { "<Control><Shift>f", A_FIND },
        { "<Control>plus", A_ZIN }, { "<Control>equal", A_ZIN }, { "<Control>KP_Add", A_ZIN },
        { "<Control><Shift>plus", A_ZIN },
        { "<Control>minus", A_ZOUT }, { "<Control>KP_Subtract", A_ZOUT },
        { "<Control>0", A_ZRESET }, { "<Control>KP_0", A_ZRESET },
    };
    /* Capture phase, so they win over the terminal's own key handling. */
    GtkEventController *sc = gtk_shortcut_controller_new();
    gtk_event_controller_set_propagation_phase(sc, GTK_PHASE_CAPTURE);
    gtk_shortcut_controller_set_scope(GTK_SHORTCUT_CONTROLLER(sc), GTK_SHORTCUT_SCOPE_LOCAL);
    for (guint i = 0; i < G_N_ELEMENTS(table); i++) {
        GtkShortcut *s = gtk_shortcut_new(
            gtk_shortcut_trigger_parse_string(table[i].keys),
            gtk_callback_action_new(run_action, GINT_TO_POINTER(table[i].a), NULL));
        gtk_shortcut_controller_add_shortcut(GTK_SHORTCUT_CONTROLLER(sc), s);
    }
    gtk_widget_add_controller(GTK_WIDGET(w->window), sc);
}

/* ---- windows --------------------------------------------------------------- */

static void close_window_now(gpointer data)
{
    Win *w = data;
    w->closing = TRUE;
    gtk_window_destroy(w->window);
}

static gboolean on_close_request(GtkWindow *window, gpointer data)
{
    Win *w = data;
    if (w->dropdown) {
        dropdown_hide(w);
        return TRUE;
    }
    if (w->closing)
        return FALSE;
    for (guint i = 0; i < w->tabs->len; i++) {
        if (tab_running(g_ptr_array_index(w->tabs, i))) {
            ask(w, "A program is still running in this window. Close it anyway?", close_window_now, w);
            return TRUE;
        }
    }
    (void)window;
    return FALSE;
}

static void on_window_destroy(GtkWidget *widget, gpointer data)
{
    (void)widget;
    Win *w = data;
    w->closing = TRUE;
    for (guint i = 0; i < w->tabs->len; i++)
        for_each_term(((Tab *)g_ptr_array_index(w->tabs, i))->page, detach_exit_cb, w);
    g_ptr_array_free(w->tabs, TRUE); /* tab structs are leaked with the window: it's closing */
    g_free(w->workdir);
    g_free(w);
}

static void on_new_tab_clicked(GtkButton *b, gpointer data)
{
    (void)b;
    new_tab_here(data);
}

static void on_split_h_clicked(GtkButton *b, gpointer data)
{
    (void)b;
    split(data, GTK_ORIENTATION_HORIZONTAL);
}

static void on_split_v_clicked(GtkButton *b, gpointer data)
{
    (void)b;
    split(data, GTK_ORIENTATION_VERTICAL);
}

static void on_minimise_clicked(GtkButton *b, gpointer data)
{
    (void)b;
    gtk_window_minimize(((Win *)data)->window);
}

static void on_maximise_clicked(GtkButton *b, gpointer data)
{
    (void)b;
    GtkWindow *window = ((Win *)data)->window;
    if (gtk_window_is_maximized(window))
        gtk_window_unmaximize(window);
    else
        gtk_window_maximize(window);
}

static void on_close_clicked(GtkButton *b, gpointer data)
{
    (void)b;
    Win *w = data;
    gtk_window_close(w->window);
}

static Win *build_window(GtkApplication *app, gboolean dropdown)
{
    Win *w = g_new0(Win, 1);
    w->tabs = g_ptr_array_new();
    w->dropdown = dropdown;
    w->window = GTK_WINDOW(gtk_window_new());
    gtk_window_set_application(w->window, app);
    gtk_window_set_title(w->window, "Meniscus");
    gtk_window_set_icon_name(w->window, APP_ID);
    gtk_window_set_decorated(w->window, FALSE);
    gtk_widget_add_css_class(GTK_WIDGET(w->window), "meniscus");
    g_object_set_data(G_OBJECT(w->window), "forge-win", w);

    w->tabbox = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 2);

    /* The design's three dots (the drop-down only closes). */
    GtkWidget *dots = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_widget_add_css_class(dots, "forge-dots");
    static const struct { const char *cls, *symbol, *tip; GCallback press; } buttons[] = {
        { "close", "×", "Close window", G_CALLBACK(on_close_clicked) },
        { "minimise", "−", "Minimise", G_CALLBACK(on_minimise_clicked) },
        { "maximise", "+", "Maximise", G_CALLBACK(on_maximise_clicked) },
    };
    for (int i = 0; i < (dropdown ? 1 : 3); i++) {
        GtkWidget *dot = gtk_button_new_with_label(buttons[i].symbol);
        gtk_widget_set_focusable(dot, FALSE);
        gtk_widget_set_valign(dot, GTK_ALIGN_CENTER);
        gtk_widget_set_tooltip_text(dot, dropdown ? "Hide" : buttons[i].tip);
        gtk_widget_add_css_class(dot, "forge-dot");
        gtk_widget_add_css_class(dot, buttons[i].cls);
        g_signal_connect(dot, "clicked", buttons[i].press, w);
        gtk_box_append(GTK_BOX(dots), dot);
    }

    w->stack = gtk_stack_new();
    gtk_widget_set_vexpand(w->stack, TRUE);
    gtk_widget_set_hexpand(w->stack, TRUE);

    w->search_bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6);
    gtk_widget_add_css_class(w->search_bar, "meniscus-search");
    w->search_entry = gtk_search_entry_new();
    gtk_widget_set_hexpand(w->search_entry, TRUE);
    GtkWidget *prev = gtk_button_new_with_label("↑");
    GtkWidget *next = gtk_button_new_with_label("↓");
    gtk_box_append(GTK_BOX(w->search_bar), w->search_entry);
    gtk_box_append(GTK_BOX(w->search_bar), prev);
    gtk_box_append(GTK_BOX(w->search_bar), next);
    gtk_widget_set_visible(w->search_bar, FALSE);
    g_signal_connect(w->search_entry, "search-changed", G_CALLBACK(search_changed), w);
    g_signal_connect(w->search_entry, "activate", G_CALLBACK(search_next), w);
    g_signal_connect(w->search_entry, "next-match", G_CALLBACK(search_next), w);
    g_signal_connect(w->search_entry, "previous-match", G_CALLBACK(search_prev), w);
    g_signal_connect(w->search_entry, "stop-search", G_CALLBACK(search_stop), w);
    g_signal_connect(prev, "clicked", G_CALLBACK(search_prev), w);
    g_signal_connect(next, "clicked", G_CALLBACK(search_next), w);

    /* Compact liquid glass window; tall enough for btop's 24 rows. */
    gtk_window_set_default_size(w->window, 960, 680);
    w->desk = MENISCUS_DESK(meniscus_desk_new());
    g_signal_connect(w->desk, "theme-changed", G_CALLBACK(on_meniscus_theme_changed), w);
    gtk_widget_add_css_class(dots, "meniscus-no-drag");
    gtk_box_append(GTK_BOX(meniscus_desk_get_header_start(w->desk)), dots);

    gtk_widget_add_css_class(w->tabbox, "meniscus-no-drag");

    GtkWidget *plus = icon_button("+", "New tab (Ctrl+Shift+T)");
    gtk_widget_add_css_class(plus, "meniscus-hdr-btn");
    gtk_widget_add_css_class(plus, "meniscus-no-drag");
    g_signal_connect(plus, "clicked", G_CALLBACK(on_new_tab_clicked), w);

    GtkWidget *split_h = icon_button("|", "Split side by side (Ctrl+Shift+E)");
    gtk_widget_add_css_class(split_h, "meniscus-hdr-btn");
    gtk_widget_add_css_class(split_h, "meniscus-no-drag");
    g_signal_connect(split_h, "clicked", G_CALLBACK(on_split_h_clicked), w);

    GtkWidget *split_v = icon_button("-", "Split stacked (Ctrl+Shift+O)");
    gtk_widget_add_css_class(split_v, "meniscus-hdr-btn");
    gtk_widget_add_css_class(split_v, "meniscus-no-drag");
    g_signal_connect(split_v, "clicked", G_CALLBACK(on_split_v_clicked), w);

    GtkWidget *header_end = meniscus_desk_get_header_end(w->desk);
    gtk_box_append(GTK_BOX(header_end), w->tabbox);
    gtk_box_append(GTK_BOX(header_end), plus);
    gtk_box_append(GTK_BOX(header_end), split_h);
    gtk_box_append(GTK_BOX(header_end), split_v);

    GtkWidget *content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_widget_set_hexpand(content, TRUE);
    gtk_widget_set_vexpand(content, TRUE);
    gtk_box_append(GTK_BOX(content), w->stack);
    gtk_box_append(GTK_BOX(content), w->search_bar);
    meniscus_desk_set_content(w->desk, content);
    gtk_window_set_child(w->window, GTK_WIDGET(w->desk));

    add_shortcuts(w);
    g_signal_connect(w->window, "close-request", G_CALLBACK(on_close_request), w);
    g_signal_connect(w->window, "destroy", G_CALLBACK(on_window_destroy), w);
    g_signal_connect(w->window, "notify::is-active", G_CALLBACK(on_window_active), w);
    return w;
}

/* ---- drop-down ------------------------------------------------------------- */

static int primary_monitor_height(void)
{
    GListModel *mons = gdk_display_get_monitors(gdk_display_get_default());
    GdkMonitor *m = g_list_model_get_n_items(mons) ? g_list_model_get_item(mons, 0) : NULL;
    int h = 1080;
    if (m) {
        GdkRectangle r;
        gdk_monitor_get_geometry(m, &r);
        h = r.height;
        g_object_unref(m);
    }
    return h;
}

#define DD_GAP 8
#define DD_MS 180

/* A timeout, not a frame-clock tick: the clock is gone while the window is
 * hidden, and the slide has to start again on the next show. */
static gboolean dd_tick(gpointer data)
{
    Win *w = data;
    double t = (g_get_monotonic_time() - w->dd_start) / (DD_MS * 1000.0);
    t = CLAMP(t, 0.0, 1.0);
    double e = 1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t); /* ease out */
    int from = w->dd_showing ? -w->dd_height : DD_GAP;
    int to = w->dd_showing ? DD_GAP : -w->dd_height;
    w->dd_margin = from + (int)((to - from) * e);
    if (gtk_layer_is_layer_window(w->window))
        gtk_layer_set_margin(w->window, GTK_LAYER_SHELL_EDGE_TOP, w->dd_margin);
    /* The margin only reaches the compositor with the next commit. */
    gtk_widget_queue_draw(GTK_WIDGET(w->window));
    if (t >= 1.0) {
        w->dd_tick = 0;
        if (!w->dd_showing) {
            /* A layer surface stays mapped, just off screen: unmapping it and
             * mapping it again leaves it blank on some compositors. The top
             * margin counts from below the bar's exclusive zone, so -height
             * would leave the bottom edge over the bar: it parks a whole
             * height further up. */
            if (gtk_layer_is_layer_window(w->window)) {
                gtk_layer_set_margin(w->window, GTK_LAYER_SHELL_EDGE_TOP, -2 * w->dd_height);
                gtk_layer_set_keyboard_mode(w->window, GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);
            } else
                gtk_widget_set_visible(GTK_WIDGET(w->window), FALSE);
        }
        return G_SOURCE_REMOVE;
    }
    return G_SOURCE_CONTINUE;
}

static void dd_animate(Win *w, gboolean show)
{
    w->dd_showing = show;
    w->dd_start = g_get_monotonic_time();
    if (!w->dd_tick)
        w->dd_tick = g_timeout_add(12, dd_tick, w);
}

static void dd_on_map(GtkWidget *widget, gpointer data)
{
    g_signal_handlers_disconnect_by_func(widget, dd_on_map, data);
    dd_animate(data, TRUE);
}

static void dropdown_show(Win *w)
{
    if (w->tabs->len == 0)
        new_tab(w, g_get_home_dir(), NULL);
    if (gtk_layer_is_layer_window(w->window)) {
        gtk_layer_set_keyboard_mode(w->window, GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE);
        if (!gtk_widget_get_mapped(GTK_WIDGET(w->window)))
            gtk_layer_set_margin(w->window, GTK_LAYER_SHELL_EDGE_TOP, -w->dd_height);
    }
    /* Slide once the surface exists; margins set before that are lost. */
    if (gtk_widget_get_mapped(GTK_WIDGET(w->window)))
        dd_animate(w, TRUE);
    else
        g_signal_connect_data(w->window, "map", G_CALLBACK(dd_on_map), w, NULL, G_CONNECT_AFTER);
    gtk_window_present(w->window);
    if (w->current)
        tab_select(w, w->current);
}

static void dropdown_hide(Win *w)
{
    if (w->dd_showing)
        dd_animate(w, FALSE);
}

static void dropdown_toggle(GtkApplication *app)
{
    if (!dropdown_win) {
        Win *w = build_window(app, TRUE);
        dropdown_win = w;
        w->dd_height = primary_monitor_height() * 60 / 100;
        gtk_window_set_default_size(w->window, -1, w->dd_height);
        if (gtk_layer_is_supported()) {
            gtk_layer_init_for_window(w->window);
            /* The name ForgeDE puts blurred glass behind; it dates from before
             * Meniscus and installed desktops know no other. */
            gtk_layer_set_namespace(w->window, "forge-terminal");
            gtk_layer_set_layer(w->window, GTK_LAYER_SHELL_LAYER_TOP);
            gtk_layer_set_keyboard_mode(w->window, GTK_LAYER_SHELL_KEYBOARD_MODE_ON_DEMAND);
            gtk_layer_set_anchor(w->window, GTK_LAYER_SHELL_EDGE_TOP, TRUE);
            gtk_layer_set_anchor(w->window, GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
            gtk_layer_set_anchor(w->window, GTK_LAYER_SHELL_EDGE_RIGHT, TRUE);
            gtk_layer_set_margin(w->window, GTK_LAYER_SHELL_EDGE_LEFT, 12);
            gtk_layer_set_margin(w->window, GTK_LAYER_SHELL_EDGE_RIGHT, 12);
            gtk_layer_set_margin(w->window, GTK_LAYER_SHELL_EDGE_TOP, -w->dd_height);
        } else {
            /* No layer-shell (not a wlroots-style compositor): a plain window
             * that still toggles. */
            gtk_window_set_default_size(w->window, 1200, w->dd_height);
        }
        g_signal_connect_swapped(w->window, "destroy", G_CALLBACK(g_nullify_pointer), &dropdown_win);
        dropdown_show(w);
        return;
    }
    if (dropdown_win->dd_showing)
        dropdown_hide(dropdown_win);
    else
        dropdown_show(dropdown_win);
}

/* ---- application ------------------------------------------------------------ */

static int on_command_line(GApplication *app, GApplicationCommandLine *cl, gpointer data)
{
    gboolean dropdown = GPOINTER_TO_INT(data) == 2;
    int argc;
    g_auto(GStrv) argv = g_application_command_line_get_arguments(cl, &argc);
    const char *cwd = g_application_command_line_get_cwd(cl);
    char *workdir = NULL;
    gboolean hold = FALSE;
    char **command = NULL;

    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (!strcmp(a, "-e") || !strcmp(a, "-x") || !strcmp(a, "--command")) {
            if (i + 1 < argc)
                command = g_strdupv(&argv[i + 1]);
            break;
        } else if ((!strcmp(a, "-w") || !strcmp(a, "--workdir")) && i + 1 < argc) {
            g_free(workdir);
            workdir = g_strdup(argv[++i]);
        } else if (!strncmp(a, "--workdir=", 10)) {
            g_free(workdir);
            workdir = g_strdup(a + 10);
        } else if (!strcmp(a, "--hold")) {
            hold = TRUE;
        } else if (!strcmp(a, "--dropdown")) {
            /* handled by app id */
        } else if (a[0] != '-' && !workdir) {
            workdir = g_strdup(a);
        }
    }
    if (workdir && !g_path_is_absolute(workdir) && cwd) {
        char *abs = g_build_filename(cwd, workdir, NULL);
        g_free(workdir);
        workdir = abs;
    }
    if (!workdir && cwd)
        workdir = g_strdup(cwd);

    if (dropdown) {
        if (!dropdown_win)
            g_application_hold(app); /* stay alive while it is hidden */
        dropdown_toggle(GTK_APPLICATION(app));
    } else {
        Win *w = build_window(GTK_APPLICATION(app), FALSE);
        w->workdir = workdir;
        workdir = NULL;
        w->hold = hold;
        new_tab(w, w->workdir, command);
        gtk_window_present(w->window);
    }
    g_free(workdir);
    g_strfreev(command);
    return 0;
}

/* Before the first window is realized; the user's own choice wins. */
static void prefer_gl_renderer(void)
{
    if (g_getenv("GSK_RENDERER"))
        return;
    g_setenv("GSK_RENDERER", "gl", TRUE);
    renderer_is_ours = TRUE;
}

static void on_startup(GApplication *app, gpointer data)
{
    (void)app; (void)data;
    GdkDisplay *d = gdk_display_get_default();
    css = gtk_css_provider_new();
    gtk_style_context_add_provider_for_display(d, GTK_STYLE_PROVIDER(css),
                                               GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_autoptr(GError) err = NULL;
    url_regex = vte_regex_new_for_match(URL_REGEX, -1, RX_MULTILINE, &err);
    if (!url_regex)
        g_warning("URL matching is off: %s", err->message);
    reload_config();
    watch_config();
}

int main(int argc, char **argv)
{
    /* "meniscus theme ember" and friends run without a window. */
    if (argc > 1 && meniscus_cli_knows(argv[1]))
        return meniscus_cli_main(argc, argv);

    gboolean dropdown = FALSE;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-e") || !strcmp(argv[i], "-x") || !strcmp(argv[i], "--command"))
            break;
        if (!strcmp(argv[i], "-h") || !strcmp(argv[i], "--help")) {
            fputs(HELP, stdout);
            return 0;
        }
        if (!strcmp(argv[i], "-V") || !strcmp(argv[i], "--version")) {
            printf("meniscus %s\nVTE %u.%u.%u, sixel: %s\n", FORGE_VERSION, vte_get_major_version(),
                   vte_get_minor_version(), vte_get_micro_version(),
                   (vte_get_feature_flags() & VTE_FEATURE_FLAG_SIXEL) ? "yes" : "no");
            return 0;
        }
        if (!strcmp(argv[i], "--dropdown"))
            dropdown = TRUE;
    }

    /* The glass redraws the whole window: GTK's OpenGL renderer keeps 60 frames
     * a second at full size where the default one fell to 40. */
    prefer_gl_renderer();

    /* The drop-down is its own application id, so a second call finds the
     * running one and toggles it, and ordinary windows are left alone. */
    GtkApplication *app = gtk_application_new(dropdown ? DROPDOWN_ID : APP_ID,
                                              G_APPLICATION_HANDLES_COMMAND_LINE);
    the_app = G_APPLICATION(app);
    g_signal_connect(app, "startup", G_CALLBACK(on_startup), NULL);
    g_signal_connect(app, "command-line", G_CALLBACK(on_command_line),
                     GINT_TO_POINTER(dropdown ? 2 : 0));
    int status = g_application_run(the_app, argc, argv);
    g_object_unref(app);
    return status;
}
