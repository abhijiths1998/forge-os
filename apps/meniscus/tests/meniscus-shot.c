/* Draws one Meniscus scene to a PNG without a display (surfaceless EGL).
 * Used for unit checks and picture comparison. */
#include "../src/meniscus-gl.h"

#include <epoxy/egl.h>
#include <epoxy/gl.h>
#include <gdk-pixbuf/gdk-pixbuf.h>

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifndef EGL_PLATFORM_DEVICE_EXT
#define EGL_PLATFORM_DEVICE_EXT 0x313F
#endif

typedef struct {
    int w, h;
    float scale;
    const char *theme;
    float time;
    MeniscusPane panes[4];
    int pane_count;
    MeniscusRipple ripples[8];
    int ripple_count;
    const char *out;
    int bench;
    gboolean check;
} Opts;

static void usage(const char *argv0)
{
    fprintf(stderr,
            "Usage: %s [--size WxH] [--scale S] [--theme NAME] [--time T]\n"
            "  [--pane cx,cy,hw,hh,r]... [--ripple x,y,age,amp]... [--out FILE]\n"
            "  [--bench N] [--check]\n", argv0);
}

static gboolean parse_size(const char *s, int *w, int *h)
{
    const char *x = strchr(s, 'x');
    if (!x) x = strchr(s, 'X');
    if (!x) return FALSE;
    *w = atoi(s);
    *h = atoi(x + 1);
    return *w > 0 && *h > 0;
}

static gboolean parse_pane(const char *s, MeniscusPane *p)
{
    float a, b, c, d, e;
    if (sscanf(s, "%f,%f,%f,%f,%f", &a, &b, &c, &d, &e) != 5)
        return FALSE;
    p->cx = a; p->cy = b; p->hw = c; p->hh = d; p->radius = e;
    return TRUE;
}

static gboolean parse_ripple(const char *s, MeniscusRipple *r)
{
    float a, b, c, d;
    if (sscanf(s, "%f,%f,%f,%f", &a, &b, &c, &d) != 4)
        return FALSE;
    r->x = a; r->y = b; r->age = c; r->amp = d;
    return TRUE;
}

static int cmp_double(const void *a, const void *b)
{
    double da = *(const double *)a, db = *(const double *)b;
    if (da < db) return -1;
    if (da > db) return 1;
    return 0;
}

static gboolean is_software_renderer(const char *r)
{
    return r && (strstr(r, "llvmpipe") || strstr(r, "swrast") || strstr(r, "softpipe"));
}

/* Make a GLES 3 context on one EGLDeviceEXT, leaving it current. */
static gboolean try_device(EGLDeviceEXT dev, PFNEGLGETPLATFORMDISPLAYEXTPROC gpd)
{
    EGLDisplay dpy = gpd(EGL_PLATFORM_DEVICE_EXT, dev, NULL);
    if (dpy == EGL_NO_DISPLAY)
        return FALSE;
    if (!eglInitialize(dpy, NULL, NULL))
        return FALSE;
    EGLint cfg_attribs[] = { EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
                             EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_NONE };
    EGLConfig cfg;
    EGLint num = 0;
    if (!eglChooseConfig(dpy, cfg_attribs, &cfg, 1, &num) || num < 1) {
        eglTerminate(dpy);
        return FALSE;
    }
    EGLint ctx_attribs[] = { EGL_CONTEXT_MAJOR_VERSION, 3, EGL_NONE };
    EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctx_attribs);
    if (ctx == EGL_NO_CONTEXT) {
        eglTerminate(dpy);
        return FALSE;
    }
    EGLint pb_attribs[] = { EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE };
    EGLSurface surf = eglCreatePbufferSurface(dpy, cfg, pb_attribs);
    if (surf == EGL_NO_SURFACE) {
        eglDestroyContext(dpy, ctx);
        eglTerminate(dpy);
        return FALSE;
    }
    if (!eglMakeCurrent(dpy, surf, surf, ctx)) {
        eglDestroySurface(dpy, surf);
        eglDestroyContext(dpy, ctx);
        eglTerminate(dpy);
        return FALSE;
    }
    return TRUE;
}

static gboolean init_egl(void)
{
    PFNEGLQUERYDEVICESEXTPROC qdev = (void *)eglGetProcAddress("eglQueryDevicesEXT");
    PFNEGLGETPLATFORMDISPLAYEXTPROC gpd = (void *)eglGetProcAddress("eglGetPlatformDisplayEXT");

    if (qdev && gpd) {
        EGLDeviceEXT devs[32];
        EGLint n = 0;
        if (qdev(32, devs, &n) && n > 0) {
            EGLDeviceEXT sw = EGL_NO_DEVICE_EXT;
            for (EGLint i = 0; i < n; i++) {
                const char *ext = eglQueryDeviceStringEXT(devs[i], EGL_EXTENSIONS);
                if (ext && strstr(ext, "EGL_MESA_device_software"))
                    continue; /* try hardware first */
                if (!try_device(devs[i], gpd))
                    continue;
                const char *renderer = (const char *)glGetString(GL_RENDERER);
                if (!is_software_renderer(renderer))
                    return TRUE;
                if (sw == EGL_NO_DEVICE_EXT)
                    sw = devs[i];
                eglMakeCurrent(eglGetCurrentDisplay(), EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
            }
            if (sw != EGL_NO_DEVICE_EXT && try_device(sw, gpd)) {
                fprintf(stderr, "meniscus-shot: warning: falling back to software renderer\n");
                return TRUE;
            }
        }
    }

    /* Last resort: the default display, still surfaceless (pbuffer). */
    EGLDisplay dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (dpy == EGL_NO_DISPLAY || !eglInitialize(dpy, NULL, NULL))
        return FALSE;
    EGLint cfg_attribs[] = { EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
                             EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_NONE };
    EGLConfig cfg;
    EGLint num = 0;
    if (!eglChooseConfig(dpy, cfg_attribs, &cfg, 1, &num) || num < 1)
        return FALSE;
    EGLint ctx_attribs[] = { EGL_CONTEXT_MAJOR_VERSION, 3, EGL_NONE };
    EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctx_attribs);
    if (ctx == EGL_NO_CONTEXT)
        return FALSE;
    EGLint pb[] = { EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE };
    EGLSurface surf = eglCreatePbufferSurface(dpy, cfg, pb);
    if (surf == EGL_NO_SURFACE || !eglMakeCurrent(dpy, surf, surf, ctx))
        return FALSE;
    if (is_software_renderer((const char *)glGetString(GL_RENDERER)))
        fprintf(stderr, "meniscus-shot: warning: falling back to software renderer\n");
    return TRUE;
}

static void fill_palette(const char *name, float pal[4][3])
{
    const MeniscusTheme *t = &meniscus_themes[0];
    for (int i = 0; i < 5; i++) {
        if (g_strcmp0(meniscus_themes[i].name, name) == 0) { t = &meniscus_themes[i]; break; }
    }
    for (int i = 0; i < 4; i++) {
        const char *hcol = t->colours[i];
        unsigned r = 0, g = 0, b = 0;
        if (hcol && hcol[0] == '#' && strlen(hcol) == 7)
            sscanf(hcol + 1, "%02x%02x%02x", &r, &g, &b);
        pal[i][0] = r / 255.f;
        pal[i][1] = g / 255.f;
        pal[i][2] = b / 255.f;
    }
}

static void free_pixels(guchar *pixels, gpointer data)
{
    (void)data;
    g_free(pixels);
}

static gboolean save_png(const char *path, const unsigned char *rgba, int w, int h)
{
    /* Flip vertically (GL bottom-up -> PNG top-down) and save via gdk-pixbuf. */
    gsize stride = (gsize)w * 4;
    guchar *flipped = g_malloc(stride * (gsize)h);
    for (int y = 0; y < h; y++) {
        memcpy(flipped + (gsize)y * stride,
               rgba + (gsize)(h - 1 - y) * stride,
               stride);
    }
    GdkPixbuf *pb = gdk_pixbuf_new_from_data(flipped, GDK_COLORSPACE_RGB, TRUE, 8,
                                             w, h, (int)stride, free_pixels, NULL);
    if (!pb) {
        g_free(flipped);
        return FALSE;
    }
    GError *err = NULL;
    gboolean ok = gdk_pixbuf_save(pb, path, "png", &err, NULL);
    if (!ok) {
        fprintf(stderr, "meniscus-shot: save %s: %s\n", path, err ? err->message : "unknown");
        g_clear_error(&err);
    }
    g_object_unref(pb);
    return ok;
}

static int count_unique_colors(const unsigned char *rgba, int w, int h)
{
    GHashTable *set = g_hash_table_new(g_direct_hash, g_direct_equal);
    int n = w * h;
    for (int i = 0; i < n; i++) {
        guint32 key = ((guint32)rgba[i * 4 + 0] << 16) | ((guint32)rgba[i * 4 + 1] << 8) |
                      (guint32)rgba[i * 4 + 2];
        g_hash_table_add(set, GUINT_TO_POINTER(key));
        if (g_hash_table_size(set) > 200000)
            break;
    }
    int count = (int)g_hash_table_size(set);
    g_hash_table_destroy(set);
    return count;
}

int main(int argc, char **argv)
{
    Opts o = {0};
    o.w = 1000; o.h = 720; o.scale = 1.0f; o.theme = "reef"; o.time = 8.0f;

    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (g_strcmp0(a, "--size") == 0 && i + 1 < argc) {
            if (!parse_size(argv[++i], &o.w, &o.h)) { usage(argv[0]); return 2; }
        } else if (g_strcmp0(a, "--scale") == 0 && i + 1 < argc) {
            o.scale = (float)atof(argv[++i]); if (o.scale <= 0) { usage(argv[0]); return 2; }
        } else if (g_strcmp0(a, "--theme") == 0 && i + 1 < argc) {
            o.theme = argv[++i];
        } else if (g_strcmp0(a, "--time") == 0 && i + 1 < argc) {
            o.time = (float)atof(argv[++i]);
        } else if (g_strcmp0(a, "--pane") == 0 && i + 1 < argc) {
            if (o.pane_count >= 4 || !parse_pane(argv[++i], &o.panes[o.pane_count++])) {
                usage(argv[0]); return 2;
            }
        } else if (g_strcmp0(a, "--ripple") == 0 && i + 1 < argc) {
            if (o.ripple_count >= 8 || !parse_ripple(argv[++i], &o.ripples[o.ripple_count++])) {
                usage(argv[0]); return 2;
            }
        } else if (g_strcmp0(a, "--out") == 0 && i + 1 < argc) {
            o.out = argv[++i];
        } else if (g_strcmp0(a, "--bench") == 0 && i + 1 < argc) {
            o.bench = atoi(argv[++i]); if (o.bench <= 0) { usage(argv[0]); return 2; }
        } else if (g_strcmp0(a, "--check") == 0) {
            o.check = TRUE;
        } else if (g_strcmp0(a, "--help") == 0 || g_strcmp0(a, "-h") == 0) {
            usage(argv[0]); return 0;
        } else {
            usage(argv[0]); return 2;
        }
    }

    gboolean theme_ok = FALSE;
    for (int i = 0; i < 5; i++)
        if (g_strcmp0(meniscus_themes[i].name, o.theme) == 0) { theme_ok = TRUE; break; }
    if (!theme_ok) {
        fprintf(stderr, "meniscus-shot: unknown theme '%s'\n", o.theme);
        return 2;
    }

    if (!init_egl()) {
        fprintf(stderr, "meniscus-shot: no GL context available\n");
        return o.check ? 77 : 1;
    }

    const char *renderer = (const char *)glGetString(GL_RENDERER);
    fprintf(stdout, "GL_RENDERER: %s\n", renderer ? renderer : "(null)");
    fflush(stdout);

    GError *err = NULL;
    MeniscusGl *gl = meniscus_gl_new(&err);
    if (!gl) {
        fprintf(stderr, "meniscus-shot: meniscus_gl_new: %s\n", err ? err->message : "unknown");
        g_clear_error(&err);
        return o.check ? 77 : 1;
    }

    int target_w = (int)lroundf(o.w * o.scale);
    int target_h = (int)lroundf(o.h * o.scale);
    if (target_w < 2) target_w = 2;
    if (target_h < 2) target_h = 2;

    GLuint tex = 0, fbo = 0;
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, target_w, target_h, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glGenFramebuffers(1, &fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
    GLenum st = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (st != GL_FRAMEBUFFER_COMPLETE) {
        fprintf(stderr, "meniscus-shot: target framebuffer incomplete: 0x%04x\n", (unsigned)st);
        meniscus_gl_free(gl);
        return o.check ? 77 : 1;
    }

    MeniscusScene scene;
    memset(&scene, 0, sizeof(scene));
    scene.width = (float)o.w;
    scene.height = (float)o.h;
    scene.scale = o.scale;
    scene.time = o.time;
    fill_palette(o.theme, scene.palette);
    for (int i = 0; i < o.pane_count && i < 4; i++) scene.panes[i] = o.panes[i];
    for (int i = 0; i < o.ripple_count && i < 8; i++) scene.ripples[i] = o.ripples[i];

    /* Probe for a working GPU timer query; fall back to glFinish + clock. */
    GLuint tq = 0;
#ifdef GL_TIME_ELAPSED_EXT
    if (o.bench > 0 && epoxy_has_gl_extension("GL_EXT_disjoint_timer_query")) {
        glGenQueriesEXT(1, &tq);
        glBeginQueryEXT(GL_TIME_ELAPSED_EXT, tq);
        glEndQueryEXT(GL_TIME_ELAPSED_EXT);
        glFinish();
        GLint avail = 0;
        glGetQueryObjectivEXT(tq, GL_QUERY_RESULT_AVAILABLE_EXT, &avail);
        if (!avail) {
            glDeleteQueriesEXT(1, &tq);
            tq = 0;
            fprintf(stderr, "meniscus-shot: warning: no GPU timer query; using glFinish + clock\n");
        }
    }
#endif

    int frames = o.bench > 0 ? o.bench : 1;
    double *times_ms = g_new0(double, frames);

    for (int i = 0; i < frames; i++) {
        struct timespec t0 = {0}, t1 = {0};
        gboolean timed_gpu = FALSE;
#ifdef GL_TIME_ELAPSED_EXT
        if (tq)
            glBeginQueryEXT(GL_TIME_ELAPSED_EXT, tq);
#endif
        if (!tq)
            clock_gettime(CLOCK_MONOTONIC, &t0);

        meniscus_gl_draw(gl, &scene, fbo, target_w, target_h);

#ifdef GL_TIME_ELAPSED_EXT
        if (tq) {
            glEndQueryEXT(GL_TIME_ELAPSED_EXT);
            glFinish();
            GLint avail = 0;
            glGetQueryObjectivEXT(tq, GL_QUERY_RESULT_AVAILABLE_EXT, &avail);
            if (avail) {
                GLuint64 ns = 0;
                glGetQueryObjectui64vEXT(tq, GL_QUERY_RESULT_EXT, &ns);
                times_ms[i] = (double)ns / 1000000.0;
                timed_gpu = TRUE;
            } else {
                fprintf(stderr, "meniscus-shot: warning: timer query stalled; using clock\n");
                glDeleteQueriesEXT(1, &tq);
                tq = 0;
            }
        }
#endif
        if (!timed_gpu) {
            glFinish();
            clock_gettime(CLOCK_MONOTONIC, &t1);
            times_ms[i] = (t1.tv_sec - t0.tv_sec) * 1000.0 +
                          (t1.tv_nsec - t0.tv_nsec) / 1000000.0;
        }
    }

    if (o.bench > 0) {
        qsort(times_ms, frames, sizeof(double), cmp_double);
        double median = times_ms[frames / 2];
        double p95 = times_ms[(int)((frames - 1) * 0.95)];
        fprintf(stdout, "bench: frames=%d median_ms=%.3f p95_ms=%.3f\n", frames, median, p95);
        fflush(stdout);
    }

    unsigned char *pixels = g_malloc((gsize)target_w * (gsize)target_h * 4);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glReadPixels(0, 0, target_w, target_h, GL_RGBA, GL_UNSIGNED_BYTE, pixels);

    if (o.out && !save_png(o.out, pixels, target_w, target_h)) {
        g_free(pixels);
        meniscus_gl_free(gl);
        return 1;
    }

    int rc = 0;
    if (o.check) {
        int uniq = count_unique_colors(pixels, target_w, target_h);
        fprintf(stdout, "unique_colors: %d\n", uniq);
        rc = (uniq > 100) ? 0 : 1;
    }

#ifdef GL_TIME_ELAPSED_EXT
    if (tq) glDeleteQueriesEXT(1, &tq);
#endif
    g_free(times_ms);
    g_free(pixels);
    glDeleteFramebuffers(1, &fbo);
    glDeleteTextures(1, &tex);
    meniscus_gl_free(gl);
    return rc;
}
