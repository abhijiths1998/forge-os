/* Meniscus logos: exact C port of the five lit 960x960 shapes from
 * docs/design/still-water/meniscus/meniscus.html. */
#include "meniscus-logos.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define LOGO_N 960
#define LOGO_TAU 6.28318530717958647692

const char *const meniscus_logo_names[MENISCUS_LOGO_COUNT] = {
    "planet", "knot", "drop", "gem", "helix"
};

static float *logo_cache[MENISCUS_LOGO_COUNT];

static int logo_index(const char *name)
{
    if (!name)
        return -1;
    for (int i = 0; i < MENISCUS_LOGO_COUNT; i++)
        if (!strcmp(meniscus_logo_names[i], name))
            return i;
    return -1;
}

gboolean meniscus_logo_is_valid(const char *name)
{
    return logo_index(name) >= 0;
}

static inline double lit_val(double x, double y, double z)
{
    double d = -0.5 * x + 0.6 * y + 0.62 * z;
    double s = -0.29 * x + 0.34 * y + 0.895 * z;
    double dpos = d > 0.0 ? d : 0.0;
    double spos = s > 0.0 ? s : 0.0;
    double iz = 1.0 - z;
    return 0.07 + 0.8 * dpos + 0.95 * pow(spos, 46.0) + 0.3 * iz * iz * iz * (0.5 + 0.5 * y);
}

static double logo_planet(double x, double y)
{
    const double c = 0.93, k = 0.36;
    double u = x * c + y * k;
    double v = y * c - x * k;
    double q = hypot(u, v / 0.27);
    const double b = 0.56;
    double d = x * x + y * y;
    if (q > 0.72 && q < 1.03 && !(q > 0.885 && q < 0.91) && (v < 0.0 || d > b * b)) {
        double p = (x - 0.42) / 0.2;
        double shade = v > 0.0 ? 1.0 - 0.5 * exp(-(p * p * p * p)) : 1.0;
        double nu = -u > 0.0 ? -u : 0.0;
        return (0.5 + 0.16 * sin(q * 95.0) + 0.12 * sin(q * 41.0)
                - 0.35 * (q > 0.91 ? (q - 0.91) / 0.12 : 0.0)
                + 0.35 * nu * nu) * shade;
    }
    if (d > b * b)
        return -1.0;
    double z = sqrt(1.0 - d / (b * b));
    double w = v / b + 0.05 * sin(u * 9.0);
    double o = lit_val(x / b, y / b, z) * (0.86 + 0.13 * sin(w * 13.0) + 0.07 * sin(w * 31.0 + 1.0));
    double sh = hypot(u, (v + 0.1) / 0.27);
    if (v < 0.06 && sh > 0.72 && sh < 1.03)
        o *= 0.5;
    return o;
}

static double logo_drop(double x, double y)
{
    double t = (y + 0.95) / 1.9;
    if (t <= 0.0 || t >= 1.0)
        return -1.0;
    double w = 1.62 * sqrt(t) * pow(1.0 - t, 0.95);
    double n = x / w;
    double a = fabs(n);
    if (a > 1.0)
        return -1.0;
    double m = (y + 0.3) / 0.75;
    double gx = (x + 0.23) / 0.075, gy = (y + 0.12) / 0.2;
    double g = exp(-(gx * gx) - (gy * gy));
    double g2x = (x + 0.2) / 0.045, g2y = (y + 0.46) / 0.05;
    double g2 = exp(-(g2x * g2x) - (g2y * g2y));
    double p1 = n * 0.55 - m * 0.6;
    double p2 = 1.0 - hypot(x - 0.14, (y + 0.62) * 1.5) / 0.45;
    return 0.12 + 0.42 * (p1 > 0.0 ? p1 : 0.0) + 0.22 * (p2 > 0.0 ? p2 : 0.0)
           + 0.55 * pow(a, 7.0) + 1.5 * g + 0.8 * g2;
}

static double logo_gem(double x, double y)
{
    static const double tri[9][7] = {
        /* ax, ay, bx, by, cx, cy, k */
        { -0.52, 0.56, -0.95, 0.20, -0.42, 0.20, 0.72 },
        { -0.52, 0.56, -0.42, 0.20,  0.00, 0.56, 0.98 },
        {  0.00, 0.56, -0.42, 0.20,  0.42, 0.20, 0.62 },
        {  0.00, 0.56,  0.42, 0.20,  0.52, 0.56, 0.80 },
        {  0.52, 0.56,  0.42, 0.20,  0.95, 0.20, 0.36 },
        { -0.95, 0.20, -0.42, 0.20,  0.00,-0.86, 0.56 },
        { -0.42, 0.20,  0.00, 0.20,  0.00,-0.86, 0.86 },
        {  0.00, 0.20,  0.42, 0.20,  0.00,-0.86, 0.42 },
        {  0.42, 0.20,  0.95, 0.20,  0.00,-0.86, 0.20 },
    };
    for (int i = 0; i < 9; i++) {
        double ax = tri[i][0], ay = tri[i][1];
        double bx = tri[i][2], by = tri[i][3];
        double cx = tri[i][4], cy = tri[i][5];
        double k = tri[i][6];
        double D = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy);
        double a = ((by - cy) * (x - cx) + (cx - bx) * (y - cy)) / D;
        double b = ((cy - ay) * (x - cx) + (ax - cx) * (y - cy)) / D;
        double c = 1.0 - a - b;
        if (a < 0.0 || b < 0.0 || c < 0.0)
            continue;
        double L = fabs(D);
        double ea = a * L / hypot(bx - cx, by - cy);
        double eb = b * L / hypot(ax - cx, ay - cy);
        double ec = c * L / hypot(ax - bx, ay - by);
        double e = fmin(ea, fmin(eb, ec));
        double er = e / 0.009;
        return k * (0.72 + 0.4 * a - 0.22 * b) + 0.75 * exp(-(er * er));
    }
    return -1.0;
}

static void splat_sphere(float *out, float *zbuf, double a, double b, double c, double r)
{
    double r2 = r * r;
    int j0 = (int)floor((-b - r + 1.0) * LOGO_N * 0.5);
    int j1 = (int)ceil((r - b + 1.0) * LOGO_N * 0.5);
    int i0 = (int)floor((a - r + 1.0) * LOGO_N * 0.5);
    int i1 = (int)ceil((a + r + 1.0) * LOGO_N * 0.5);
    if (j0 < 0) j0 = 0;
    if (j1 > LOGO_N) j1 = LOGO_N;
    if (i0 < 0) i0 = 0;
    if (i1 > LOGO_N) i1 = LOGO_N;
    for (int j = j0; j < j1; j++) {
        double py = -((j + 0.5) / LOGO_N * 2.0 - 1.0);
        double dy = py - b;
        double dy2 = dy * dy;
        int row = j * LOGO_N;
        for (int i = i0; i < i1; i++) {
            double px = (i + 0.5) / LOGO_N * 2.0 - 1.0;
            double dx = px - a;
            double q = r2 - dx * dx - dy2;
            if (q <= 0.0)
                continue;
            double h = sqrt(q);
            int k = row + i;
            if (c + h > zbuf[k]) {
                zbuf[k] = (float)(c + h);
                out[k] = (float)(lit_val(dx / r, dy / r, h / r) * (0.82 + 0.4 * c));
            }
        }
    }
}

static void twist_pt(double y, double o, double out[3])
{
    out[0] = sin(y * 4.4 + o) * 0.5;
    out[1] = y * 0.84;
    out[2] = cos(y * 4.4 + o) * 0.5;
}

static const float *get_logo_field(int idx)
{
    if (logo_cache[idx])
        return logo_cache[idx];
    float *out = g_malloc(sizeof(float) * LOGO_N * LOGO_N);
    for (int k = 0; k < LOGO_N * LOGO_N; k++)
        out[k] = -1.0f;

    if (idx == 0 || idx == 2 || idx == 3) {
        double (*fn)(double, double) = idx == 0 ? logo_planet : (idx == 2 ? logo_drop : logo_gem);
        for (int j = 0; j < LOGO_N; j++) {
            double py = -((j + 0.5) / LOGO_N * 2.0 - 1.0);
            int row = j * LOGO_N;
            for (int i = 0; i < LOGO_N; i++) {
                double px = (i + 0.5) / LOGO_N * 2.0 - 1.0;
                out[row + i] = (float)fn(px, py);
            }
        }
    } else {
        float *zbuf = g_malloc(sizeof(float) * LOGO_N * LOGO_N);
        for (int k = 0; k < LOGO_N * LOGO_N; k++)
            zbuf[k] = -9.0f;
        if (idx == 1) {
            /* knot */
            for (int s = 0; s < 1400; s++) {
                double t = (double)s / 1400.0 * LOGO_TAU;
                double a = (sin(t) + 2.0 * sin(2.0 * t)) * 0.285;
                double b = (cos(t) - 2.0 * cos(2.0 * t)) * 0.285 + 0.05;
                double c = -sin(3.0 * t) * 0.3;
                splat_sphere(out, zbuf, a, b, c, 0.2);
            }
        } else {
            /* helix */
            for (int strand = 0; strand < 2; strand++) {
                double o = strand ? G_PI : 0.0;
                for (int s = 0; s < 900; s++) {
                    double p[3];
                    twist_pt((double)s / 900.0 * 2.0 - 1.0, o, p);
                    splat_sphere(out, zbuf, p[0], p[1], p[2], 0.1);
                }
            }
            for (int r = 0; r < 11; r++) {
                double y = (r - 5) / 5.6;
                double p[3], q[3];
                twist_pt(y, 0.0, p);
                twist_pt(y, G_PI, q);
                for (int s = 0; s < 320; s++) {
                    double f = (double)s / 320.0;
                    splat_sphere(out, zbuf,
                                 p[0] + (q[0] - p[0]) * f,
                                 p[1] + (q[1] - p[1]) * f,
                                 p[2] + (q[2] - p[2]) * f, 0.034);
                }
            }
        }
        g_free(zbuf);
    }
    logo_cache[idx] = out;
    return out;
}

static void build_lut(const float pal[4][3], guint8 lut[256][3])
{
    float stop_pos[5] = { 0.0f, 0.30f, 0.62f, 0.95f, 1.25f };
    float stop_col[5][3];
    for (int j = 0; j < 3; j++) {
        stop_col[0][j] = pal[0][j] + (pal[1][j] - pal[0][j]) * 0.28f;
        stop_col[1][j] = pal[1][j];
        stop_col[2][j] = pal[2][j];
        stop_col[3][j] = pal[3][j];
        stop_col[4][j] = 1.0f;
    }
    for (int i = 0; i < 256; i++) {
        float v = (float)i / 255.0f * 1.25f;
        int k = 1;
        while (k < 4 && v > stop_pos[k])
            k++;
        float t = (v - stop_pos[k - 1]) / (stop_pos[k] - stop_pos[k - 1]);
        if (t < 0.0f) t = 0.0f;
        if (t > 1.0f) t = 1.0f;
        for (int j = 0; j < 3; j++) {
            float c = stop_col[k - 1][j] + (stop_col[k][j] - stop_col[k - 1][j]) * t;
            int iv = (int)lrintf(c * 255.0f);
            lut[i][j] = (guint8)CLAMP(iv, 0, 255);
        }
    }
}

gboolean meniscus_logo_render_rgba(const char *name, int size,
                                   const float palette[4][3],
                                   guint8 *out_rgba)
{
    int idx = logo_index(name);
    if (idx < 0 || size <= 0 || !palette || !out_rgba)
        return FALSE;
    const float *field = get_logo_field(idx);
    guint8 lut[256][3];
    build_lut(palette, lut);

    /* Area-average downscale from LOGO_N x LOGO_N to size x size for smooth edges. */
    double scale = (double)LOGO_N / (double)size;
    for (int dy = 0; dy < size; dy++) {
        double sy0 = dy * scale, sy1 = (dy + 1) * scale;
        int iy0 = (int)floor(sy0), iy1 = (int)ceil(sy1);
        if (iy1 > LOGO_N) iy1 = LOGO_N;
        for (int dx = 0; dx < size; dx++) {
            double sx0 = dx * scale, sx1 = (dx + 1) * scale;
            int ix0 = (int)floor(sx0), ix1 = (int)ceil(sx1);
            if (ix1 > LOGO_N) ix1 = LOGO_N;
            double sr = 0, sg = 0, sb = 0, sa = 0, wt = 0;
            for (int sy = iy0; sy < iy1; sy++) {
                double wy = fmin(sy + 1.0, sy1) - fmax((double)sy, sy0);
                int row = sy * LOGO_N;
                for (int sx = ix0; sx < ix1; sx++) {
                    double wx = fmin(sx + 1.0, sx1) - fmax((double)sx, sx0);
                    double w = wx * wy;
                    wt += w;
                    float v = field[row + sx];
                    if (v >= 0.0f) {
                        int li = (int)(v / 1.25f * 255.0f);
                        if (li < 0) li = 0;
                        if (li > 255) li = 255;
                        sr += w * lut[li][0];
                        sg += w * lut[li][1];
                        sb += w * lut[li][2];
                        sa += w;
                    }
                }
            }
            guint8 *p = out_rgba + ((size_t)dy * size + dx) * 4;
            if (sa <= 1e-6 || wt <= 1e-6) {
                p[0] = p[1] = p[2] = p[3] = 0;
            } else {
                p[0] = (guint8)CLAMP((int)lrint(sr / sa), 0, 255);
                p[1] = (guint8)CLAMP((int)lrint(sg / sa), 0, 255);
                p[2] = (guint8)CLAMP((int)lrint(sb / sa), 0, 255);
                p[3] = (guint8)CLAMP((int)lrint(sa / wt * 255.0), 0, 255);
            }
        }
    }
    return TRUE;
}
