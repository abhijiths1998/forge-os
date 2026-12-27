/* meniscus: companion CLI helper for the Meniscus glass terminal look.
 * Subcommands: theme | calc | chart | fetch | help */
#include "meniscus-cli.h"
#include "meniscus-gl.h"
#include "meniscus-logos.h"

#include <ctype.h>
#include <errno.h>
#include <json-glib/json-glib.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/utsname.h>
#include <unistd.h>

static const char *const ALL_THEMES[] = {
    "reef", "ember", "glacier", "kelp", "ink", "forge"
};
#define N_THEMES ((int)G_N_ELEMENTS(ALL_THEMES))

typedef struct { guint8 r, g, b; } Rgb8;

static Rgb8 hex_rgb(const char *s)
{
    unsigned int r = 0, g = 0, b = 0;
    if (s && s[0] == '#' && strlen(s) == 7)
        sscanf(s + 1, "%02x%02x%02x", &r, &g, &b);
    return (Rgb8){ (guint8)r, (guint8)g, (guint8)b };
}

static double chan_h(double p, double q, double t)
{
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1.0 / 6) return p + (q - p) * 6 * t;
    if (t < 1.0 / 2) return q;
    if (t < 2.0 / 3) return p + (q - p) * (2.0 / 3 - t) * 6;
    return p;
}

static Rgb8 hsl_rgb(double h, double s, double l)
{
    s /= 100.0; l /= 100.0;
    double r, g, b;
    if (s == 0) {
        r = g = b = l;
    } else {
        double q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q, k = h / 360.0;
        r = chan_h(p, q, k + 1.0 / 3);
        g = chan_h(p, q, k);
        b = chan_h(p, q, k - 1.0 / 3);
    }
    return (Rgb8){
        (guint8)CLAMP((int)lrint(r * 255.0), 0, 255),
        (guint8)CLAMP((int)lrint(g * 255.0), 0, 255),
        (guint8)CLAMP((int)lrint(b * 255.0), 0, 255)
    };
}

static void theme_palette_rgb(const char *name, Rgb8 out[4])
{
    if (!g_strcmp0(name, "forge")) {
        g_autofree char *tp = g_build_filename(g_get_user_config_dir(), "forge", "theme.json", NULL);
        g_autofree char *data = NULL;
        Rgb8 acc = hex_rgb("#7f8ef5");
        if (g_file_get_contents(tp, &data, NULL, NULL)) {
            g_autoptr(JsonParser) p = json_parser_new();
            if (json_parser_load_from_data(p, data, -1, NULL)) {
                JsonNode *root = json_parser_get_root(p);
                if (root && JSON_NODE_HOLDS_OBJECT(root)) {
                    JsonObject *o = json_node_get_object(root);
                    if (json_object_has_member(o, "accent")) {
                        const char *av = json_object_get_string_member(o, "accent");
                        if (av && av[0] == '#' && strlen(av) == 7)
                            acc = hex_rgb(av);
                    }
                }
            }
        }
        double r = acc.r / 255.0, g = acc.g / 255.0, b = acc.b / 255.0;
        double hi = MAX(r, MAX(g, b)), lo = MIN(r, MIN(g, b)), h = 0, s = 0, l = (hi + lo) * 0.5;
        if (hi != lo) {
            double d = hi - lo;
            s = (l > 0.5 ? d / (2.0 - hi - lo) : d / (hi + lo)) * 100.0;
            if (hi == r) h = fmod((g - b) / d + (g < b ? 6 : 0), 6) * 60;
            else if (hi == g) h = ((b - r) / d + 2) * 60;
            else h = ((r - g) / d + 4) * 60;
        }
        double sat = CLAMP(s, 20.0, 90.0);
        out[0] = hsl_rgb(h, MIN(sat, 55.0), 10.0);
        out[1] = hsl_rgb(h, sat, 44.0);
        out[2] = hsl_rgb(fmod(h + 38.0, 360.0), MIN(95.0, sat + 10.0), 66.0);
        out[3] = hsl_rgb(fmod(h + 24.0, 360.0), MIN(60.0, sat * 0.55), 92.0);
        return;
    }
    for (int i = 0; i < (int)G_N_ELEMENTS(meniscus_themes); i++) {
        if (!g_strcmp0(meniscus_themes[i].name, name)) {
            for (int k = 0; k < 4; k++)
                out[k] = hex_rgb(meniscus_themes[i].colours[k]);
            return;
        }
    }
    for (int k = 0; k < 4; k++)
        out[k] = hex_rgb(meniscus_themes[0].colours[k]);
}

static gboolean valid_theme(const char *name)
{
    if (!name)
        return FALSE;
    for (int i = 0; i < N_THEMES; i++)
        if (!strcmp(ALL_THEMES[i], name))
            return TRUE;
    return FALSE;
}

static char *state_path(void)
{
    return g_build_filename(g_get_user_state_dir(), "forge", "meniscus.json", NULL);
}

static void load_state(char **theme_out, char **logo_out)
{
    char *theme = g_strdup("reef");
    char *logo = g_strdup("planet");
    g_autofree char *path = state_path();
    g_autofree char *data = NULL;
    if (g_file_get_contents(path, &data, NULL, NULL)) {
        g_autoptr(JsonParser) p = json_parser_new();
        if (json_parser_load_from_data(p, data, -1, NULL)) {
            JsonNode *root = json_parser_get_root(p);
            if (root && JSON_NODE_HOLDS_OBJECT(root)) {
                JsonObject *o = json_node_get_object(root);
                if (json_object_has_member(o, "theme")) {
                    const char *v = json_object_get_string_member(o, "theme");
                    if (valid_theme(v)) {
                        g_free(theme);
                        theme = g_strdup(v);
                    }
                }
                if (json_object_has_member(o, "logo")) {
                    const char *v = json_object_get_string_member(o, "logo");
                    if (meniscus_logo_is_valid(v)) {
                        g_free(logo);
                        logo = g_strdup(v);
                    }
                }
            }
        }
    }
    if (theme_out) *theme_out = theme; else g_free(theme);
    if (logo_out) *logo_out = logo; else g_free(logo);
}

static gboolean save_state(const char *theme, const char *logo)
{
    g_autofree char *path = state_path();
    g_autofree char *dir = g_path_get_dirname(path);
    if (g_mkdir_with_parents(dir, 0755) != 0)
        return FALSE;
    g_autofree char *json = g_strdup_printf("{\"theme\":\"%s\",\"logo\":\"%s\"}\n", theme, logo);
    return g_file_set_contents(path, json, -1, NULL);
}

/* ---- calc --------------------------------------------------------------- */

typedef struct { const char *s; size_t i; gboolean ok; } Calc;

static double calc_add(Calc *c);

static void calc_skip(Calc *c)
{
    while (c->s[c->i] && isspace((unsigned char)c->s[c->i]))
        c->i++;
}

static double calc_pow(Calc *c);

static double calc_atom(Calc *c)
{
    calc_skip(c);
    if (c->s[c->i] == '-') {
        c->i++;
        return -calc_pow(c);
    }
    if (c->s[c->i] == '+') {
        c->i++;
        return calc_pow(c);
    }
    if (c->s[c->i] == '(') {
        c->i++;
        double v = calc_add(c);
        calc_skip(c);
        if (c->s[c->i] != ')') {
            c->ok = FALSE;
            return 0;
        }
        c->i++;
        return v;
    }
    const char *start = c->s + c->i;
    char *end = NULL;
    if (!isdigit((unsigned char)*start) && *start != '.') {
        c->ok = FALSE;
        return 0;
    }
    double v = g_ascii_strtod(start, &end);
    if (end == start) {
        c->ok = FALSE;
        return 0;
    }
    c->i = (size_t)(end - c->s);
    return v;
}

static double calc_pow(Calc *c)
{
    double b = calc_atom(c);
    calc_skip(c);
    if (c->ok && c->s[c->i] == '^') {
        c->i++;
        double e = calc_pow(c);
        return pow(b, e);
    }
    return b;
}

static double calc_mul(Calc *c)
{
    double v = calc_pow(c);
    while (c->ok) {
        calc_skip(c);
        char op = c->s[c->i];
        if (op != '*' && op != '/' && op != '%')
            break;
        c->i++;
        double r = calc_pow(c);
        if (op == '*') v *= r;
        else if (op == '/') v /= r;
        else v = fmod(v, r);
    }
    return v;
}

static double calc_add(Calc *c)
{
    double v = calc_mul(c);
    while (c->ok) {
        calc_skip(c);
        char op = c->s[c->i];
        if (op != '+' && op != '-')
            break;
        c->i++;
        double r = calc_mul(c);
        v = op == '+' ? v + r : v - r;
    }
    return v;
}

static int cmd_calc(int argc, char **argv)
{
    if (argc < 1) {
        fprintf(stderr, "Use numbers with + - * / %% ^ and brackets, like meniscus calc (3+4)*2.\n");
        return 1;
    }
    g_autofree char *expr = g_strjoinv("", argv);
    Calc c = { expr, 0, TRUE };
    double v = calc_add(&c);
    calc_skip(&c);
    if (!c.ok || expr[c.i] != '\0' || !isfinite(v)) {
        fprintf(stderr, "Use numbers with + - * / %% ^ and brackets, like meniscus calc (3+4)*2.\n");
        return 1;
    }
    if (v == 0.0)
        v = 0.0; /* avoid -0 */
    char buf[64];
    g_ascii_formatd(buf, sizeof(buf), "%.12g", v);
    puts(buf);
    return 0;
}

/* ---- theme -------------------------------------------------------------- */

static int cmd_theme(int argc, char **argv)
{
    g_autofree char *theme = NULL;
    g_autofree char *logo = NULL;
    load_state(&theme, &logo);
    const char *want = NULL;
    if (argc < 1) {
        int idx = 0;
        for (int i = 0; i < N_THEMES; i++)
            if (!strcmp(ALL_THEMES[i], theme))
                idx = i;
        want = ALL_THEMES[(idx + 1) % N_THEMES];
    } else if (valid_theme(argv[0])) {
        want = argv[0];
    } else {
        fprintf(stderr, "Themes are reef, ember, glacier, kelp, ink, forge.\n");
        return 1;
    }
    if (!save_state(want, logo)) {
        fprintf(stderr, "Could not save theme state.\n");
        return 1;
    }
    printf("Light set to %s.\n", want);
    return 0;
}

/* ---- chart -------------------------------------------------------------- */

typedef struct { char *label; double val; char *raw; } BarRow;

static gboolean is_num(const char *s, double *out)
{
    if (!s || !*s)
        return FALSE;
    char *end = NULL;
    double v = g_ascii_strtod(s, &end);
    if (end == s || *end != '\0' || !isfinite(v))
        return FALSE;
    if (out) *out = v;
    return TRUE;
}

static Rgb8 mix_rgb(Rgb8 a, Rgb8 b, double t)
{
    return (Rgb8){
        (guint8)CLAMP((int)lrint(a.r + (b.r - a.r) * t), 0, 255),
        (guint8)CLAMP((int)lrint(a.g + (b.g - a.g) * t), 0, 255),
        (guint8)CLAMP((int)lrint(a.b + (b.b - a.b) * t), 0, 255)
    };
}

static int cmd_chart(int argc, char **argv)
{
    GArray *rows = g_array_new(FALSE, TRUE, sizeof(BarRow));
    gboolean all_nums = argc > 0;
    for (int i = 0; i < argc; i++) {
        if (!is_num(argv[i], NULL)) {
            all_nums = FALSE;
            break;
        }
    }
    if (all_nums) {
        for (int i = 0; i < argc; i++) {
            double v = 0;
            is_num(argv[i], &v);
            BarRow r = { g_strdup_printf("%d", i + 1), v, g_strdup(argv[i]) };
            g_array_append_val(rows, r);
        }
    } else {
        g_autofree char *content = NULL;
        if (argc > 0) {
            if (!g_file_get_contents(argv[0], &content, NULL, NULL)) {
                fprintf(stderr, "Cannot read %s: %s\n", argv[0], g_strerror(errno));
                g_array_free(rows, TRUE);
                return 1;
            }
        } else if (!isatty(STDIN_FILENO)) {
            GString *buf = g_string_new(NULL);
            char tmp[4096];
            size_t n;
            while ((n = fread(tmp, 1, sizeof(tmp), stdin)) > 0)
                g_string_append_len(buf, tmp, n);
            content = g_string_free(buf, FALSE);
        } else {
            fprintf(stderr, "No numbers found. Try meniscus chart data.csv or meniscus chart 2 5 3.\n");
            g_array_free(rows, TRUE);
            return 1;
        }
        g_auto(GStrv) lines = g_strsplit(content, "\n", -1);
        for (int i = 0; lines[i]; i++) {
            char *line = g_strstrip(lines[i]);
            if (!*line)
                continue;
            char *comma = strrchr(line, ',');
            double v = 0;
            if (comma) {
                char *vs = g_strstrip(comma + 1);
                if (!is_num(vs, &v))
                    continue;
                *comma = '\0';
                char *ls = g_strstrip(line);
                BarRow r = { g_strdup(ls), v, g_strdup(vs) };
                g_array_append_val(rows, r);
            } else if (is_num(line, &v)) {
                BarRow r = { g_strdup_printf("%u", rows->len + 1), v, g_strdup(line) };
                g_array_append_val(rows, r);
            }
        }
    }
    if (rows->len == 0) {
        fprintf(stderr, "No numbers found. Try meniscus chart data.csv or meniscus chart 2 5 3.\n");
        g_array_free(rows, TRUE);
        return 1;
    }

    g_autofree char *theme = NULL;
    load_state(&theme, NULL);
    Rgb8 pal[4];
    theme_palette_rgb(theme, pal);

    double max_abs = 0;
    size_t label_w = 0;
    for (guint i = 0; i < rows->len; i++) {
        BarRow *r = &g_array_index(rows, BarRow, i);
        max_abs = MAX(max_abs, fabs(r->val));
        label_w = MAX(label_w, strlen(r->label));
    }
    if (max_abs <= 0)
        max_abs = 1;

    const char *cols_env = g_getenv("COLUMNS");
    int cols = cols_env ? atoi(cols_env) : 72;
    if (cols < 30) cols = 72;
    int bar_max = CLAMP(cols - (int)label_w - 14, 12, 46);
    gboolean color = isatty(STDOUT_FILENO) || g_getenv("MENISCUS") != NULL;

    for (guint i = 0; i < rows->len; i++) {
        BarRow *r = &g_array_index(rows, BarRow, i);
        int len = MAX(1, (int)lrint(fabs(r->val) / max_abs * bar_max));
        printf("%*s  ", (int)label_w, r->label);
        for (int b = 0; b < len; b++) {
            if (color) {
                double t = len > 1 ? (double)b / (len - 1) : 1.0;
                Rgb8 c = t < 0.6 ? mix_rgb(pal[1], pal[2], t / 0.6)
                                 : mix_rgb(pal[2], pal[3], (t - 0.6) / 0.4);
                printf("\x1b[38;2;%u;%u;%um█", c.r, c.g, c.b);
            } else {
                putchar('#');
            }
        }
        if (color)
            printf("\x1b[0m");
        printf("  %s\n", r->raw);
        g_free(r->label);
        g_free(r->raw);
    }
    g_array_free(rows, TRUE);
    return 0;
}

/* ---- fetch -------------------------------------------------------------- */

static char *read_os_name(void)
{
    g_autofree char *data = NULL;
    if (g_file_get_contents("/etc/os-release", &data, NULL, NULL)) {
        g_auto(GStrv) lines = g_strsplit(data, "\n", -1);
        for (int i = 0; lines[i]; i++) {
            if (g_str_has_prefix(lines[i], "PRETTY_NAME=")) {
                char *v = g_strdup(lines[i] + 12);
                size_t l = strlen(v);
                if (l >= 2 && (v[0] == '"' || v[0] == '\'') && v[l - 1] == v[0]) {
                    v[l - 1] = '\0';
                    memmove(v, v + 1, l - 1);
                }
                return v;
            }
        }
    }
    struct utsname u;
    if (uname(&u) == 0)
        return g_strdup(u.sysname);
    return g_strdup("Linux");
}

static char *read_uptime(void)
{
    g_autofree char *data = NULL;
    if (!g_file_get_contents("/proc/uptime", &data, NULL, NULL))
        return g_strdup("Unknown");
    long up = (long)g_ascii_strtod(data, NULL);
    long h = up / 3600, m = (up / 60) % 60, s = up % 60;
    if (h > 0)
        return g_strdup_printf("%ld h %ld min", h, m);
    if (m > 0)
        return g_strdup_printf("%ld min %ld s", m, s);
    return g_strdup_printf("%ld s", s);
}

static char *read_cpu(void)
{
    g_autofree char *data = NULL;
    long nproc = sysconf(_SC_NPROCESSORS_ONLN);
    if (g_file_get_contents("/proc/cpuinfo", &data, NULL, NULL)) {
        g_auto(GStrv) lines = g_strsplit(data, "\n", -1);
        for (int i = 0; lines[i]; i++) {
            if (g_str_has_prefix(lines[i], "model name")) {
                char *colon = strchr(lines[i], ':');
                if (colon) {
                    char *name = g_strstrip(colon + 1);
                    return g_strdup_printf("%s (%ld)", name, nproc > 0 ? nproc : 1);
                }
            }
        }
    }
    return g_strdup_printf("%ld threads", nproc > 0 ? nproc : 1);
}

static char *read_mem(void)
{
    g_autofree char *data = NULL;
    if (!g_file_get_contents("/proc/meminfo", &data, NULL, NULL))
        return g_strdup("Unknown");
    long total = 0, avail = 0;
    g_auto(GStrv) lines = g_strsplit(data, "\n", -1);
    for (int i = 0; lines[i]; i++) {
        if (g_str_has_prefix(lines[i], "MemTotal:"))
            total = atol(lines[i] + 9);
        else if (g_str_has_prefix(lines[i], "MemAvailable:"))
            avail = atol(lines[i] + 13);
    }
    if (total <= 0)
        return g_strdup("Unknown");
    double used_g = (total - avail) / (1024.0 * 1024.0);
    double tot_g = total / (1024.0 * 1024.0);
    return g_strdup_printf("%.1f / %.1f GB", used_g, tot_g);
}

static char *read_gpu(void)
{
    g_autofree char *out = NULL;
    g_autoptr(GError) err = NULL;
    const char *env = g_getenv("FORGE_GPU_NAME");
    if (env && *env)
        return g_strdup(env);
    char *argv[] = { "nvidia-smi", "--query-gpu=name", "--format=csv,noheader", NULL };
    if (g_spawn_sync(NULL, argv, NULL, G_SPAWN_SEARCH_PATH | G_SPAWN_STDERR_TO_DEV_NULL,
                     NULL, NULL, &out, NULL, NULL, &err) && out && *out) {
        g_strstrip(out);
        char *nl = strchr(out, '\n');
        if (nl) *nl = '\0';
        if (*out)
            return g_steal_pointer(&out);
    }
    return g_strdup("GPU");
}

/* How wide the output is: the terminal itself, or COLUMNS when the output is a
 * pipe (the first screen of a tab is fetched before its shell starts). */
static int output_columns(void)
{
    struct winsize ws;
    if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0)
        return ws.ws_col;
    const char *env = g_getenv("COLUMNS");
    int n = env ? atoi(env) : 0;
    return n > 0 ? n : 80;
}

/* The text cut to that many characters, the last one an ellipsis. */
static char *fit(const char *s, int cols)
{
    if (!g_utf8_validate(s, -1, NULL) || g_utf8_strlen(s, -1) <= cols)
        return g_strdup(s);
    if (cols < 2)
        return g_strdup("");
    g_autofree char *head = g_utf8_substring(s, 0, cols - 1);
    return g_strconcat(head, "\u2026", NULL);
}

static int cmd_fetch(int argc, char **argv)
{
    g_autofree char *theme = NULL;
    g_autofree char *logo = NULL;
    load_state(&theme, &logo);
    gboolean show_all = FALSE;

    if (argc > 0) {
        if (!strcmp(argv[0], "all")) {
            show_all = TRUE;
        } else if (meniscus_logo_is_valid(argv[0])) {
            g_free(logo);
            logo = g_strdup(argv[0]);
            save_state(theme, logo);
        } else {
            fprintf(stderr, "Logos are planet, knot, drop, gem, helix. Use meniscus fetch all to see them.\n");
            return 1;
        }
    }

    gboolean in_meniscus = g_getenv("MENISCUS") != NULL;
    Rgb8 pal[4];
    theme_palette_rgb(theme, pal);

    if (show_all) {
        if (in_meniscus) {
            /* Reserve 7 rows for the 5 logos across, 1 row for labels. */
            for (int r = 0; r < 7; r++) {
                for (int i = 0; i < MENISCUS_LOGO_COUNT; i++) {
                    printf("\x1b[8;4:0m\x1b]8;;meniscus-logo://%s/%d/s\x07\u200B \x1b]8;;\x07\x1b[0m",
                           meniscus_logo_names[i], r);
                    printf("%*s", 19, "");
                }
                putchar('\n');
            }
            for (int i = 0; i < MENISCUS_LOGO_COUNT; i++) {
                const char *nm = meniscus_logo_names[i];
                int nlen = (int)strlen(nm);
                int pad_l = (18 - nlen) / 2;
                int pad_r = 20 - pad_l - nlen;
                printf("\x1b[38;2;%u;%u;%um%*s%s%*s\x1b[0m",
                       pal[3].r, pal[3].g, pal[3].b, pad_l, "", nm, pad_r, "");
            }
            putchar('\n');
        } else {
            for (int i = 0; i < MENISCUS_LOGO_COUNT; i++)
                puts(meniscus_logo_names[i]);
        }
        return 0;
    }

    const char *user = g_get_user_name();
    const char *host = g_get_host_name();
    g_autofree char *who = g_strdup_printf("%s@%s", user ? user : "user", host ? host : "meniscus");
    g_autofree char *os = read_os_name();
    struct utsname u;
    g_autofree char *kernel = (uname(&u) == 0) ? g_strdup(u.release) : g_strdup("Unknown");
    const char *sh_env = g_getenv("SHELL");
    g_autofree char *shell = sh_env ? g_path_get_basename(sh_env) : g_strdup("sh");
    g_autofree char *up = read_uptime();
    g_autofree char *cpu = read_cpu();
    g_autofree char *mem = read_mem();
    g_autofree char *gpu = read_gpu();
    const char *lang = g_getenv("LANG");
    g_autofree char *loc = g_strdup(lang && *lang ? lang : "C");

    const char *keys[9] = { "OS", "Kernel", "Shell", "Uptime", "CPU", "Memory", "GPU", "Theme", "Locale" };
    const char *vals[9] = { os, kernel, shell, up, cpu, mem, gpu, theme, loc };

    /* 11 reserved rows: row 0 = who, rows 1..9 = specs, row 10 = colour strip. */
    const int logo_rows = 11;
    /* No line may wrap, or the logo loses its place: a narrow pane gets the
     * small logo, a very narrow one none, and long details are cut. */
    const int cols = output_columns();
    const gboolean small = cols < 34 + 26;
    const gboolean with_logo = in_meniscus && cols >= 20 + 20;
    const int marker_rows = small ? 7 : logo_rows;
    const int pad_cols = !with_logo ? 0 : small ? 20 : 34;
    g_autofree char *who_fit = fit(who, cols - pad_cols - 1);

    for (int r = 0; r < logo_rows; r++) {
        if (with_logo && r < marker_rows) {
            printf("\x1b[8;4:0m\x1b]8;;meniscus-logo://%s/%d/%c\x07\u200B \x1b]8;;\x07\x1b[0m",
                   logo, r, small ? 's' : 'm');
            printf("%*s", pad_cols - 1, "");
        } else {
            printf("%*s", pad_cols, "");
        }
        if (r == 0) {
            printf("\x1b[1m%s\x1b[0m", who_fit);
        } else if (r >= 1 && r <= 9) {
            g_autofree char *val = fit(vals[r - 1], cols - pad_cols - 9);
            printf("\x1b[1;38;2;%u;%u;%um%-8s\x1b[0m%s",
                   pal[3].r, pal[3].g, pal[3].b, keys[r - 1], val);
        } else if (r == 10) {
            for (int c = 0; c < 4; c++)
                printf("\x1b[48;2;%u;%u;%um    \x1b[0m", pal[c].r, pal[c].g, pal[c].b);
        }
        putchar('\n');
    }
    return 0;
}

gboolean meniscus_cli_knows(const char *word)
{
    static const char *const words[] = { "theme", "calc", "chart", "fetch", "fastfetch", "help", NULL };
    return word && g_strv_contains(words, word);
}

int meniscus_cli_main(int argc, char **argv)
{
    const char *cmd = argv[1];
    if (!strcmp(cmd, "theme"))
        return cmd_theme(argc - 2, argv + 2);
    if (!strcmp(cmd, "calc"))
        return cmd_calc(argc - 2, argv + 2);
    if (!strcmp(cmd, "chart"))
        return cmd_chart(argc - 2, argv + 2);
    if (!strcmp(cmd, "fetch") || !strcmp(cmd, "fastfetch"))
        return cmd_fetch(argc - 2, argv + 2);
    puts("Usage: meniscus <command> [args]\n"
         "\n"
         "Commands:\n"
         "  theme [reef|ember|glacier|kelp|ink|forge]  change or cycle the light\n"
         "  fetch [planet|knot|drop|gem|helix|all]     device details beside a lit logo\n"
         "  chart [numbers... | file]                  draw bars from numbers or a CSV\n"
         "  calc <expression>                          evaluate + - * / % ^ and brackets\n"
         "  help                                       show this help\n"
         "\n"
         "Without a command, meniscus opens a terminal: see meniscus --help.");
    return 0;
}
