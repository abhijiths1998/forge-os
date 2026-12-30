// Whether the compositor gives back the buffers a synchronized subsurface has
// replaced before its parent commits. Flutter's windows wait for that while
// they are resized; a compositor that keeps them hangs every one of them.
//   cc -o /tmp/sr subsurface-release.c -lwayland-client && WAYLAND_DISPLAY=… /tmp/sr
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>

static struct wl_compositor *comp;
static struct wl_subcompositor *sub;
static struct wl_shm *shm;
static int released[4];

static void global(void *d, struct wl_registry *r, uint32_t n, const char *i, uint32_t v) {
    if (!strcmp(i, "wl_compositor")) comp = wl_registry_bind(r, n, &wl_compositor_interface, 4);
    if (!strcmp(i, "wl_subcompositor")) sub = wl_registry_bind(r, n, &wl_subcompositor_interface, 1);
    if (!strcmp(i, "wl_shm")) shm = wl_registry_bind(r, n, &wl_shm_interface, 1);
}
static void gone(void *d, struct wl_registry *r, uint32_t n) {}
static const struct wl_registry_listener registry = {global, gone};
static void release(void *d, struct wl_buffer *b) { ++*(int *)d; }
static const struct wl_buffer_listener buffer = {release};

static int is(const char *what, int ok) { printf("%s: %s\n", ok ? "ok" : "FAIL", what); return !ok; }

int main(void) {
    struct wl_display *dpy = wl_display_connect(NULL);
    if (!dpy) return 2;
    wl_registry_add_listener(wl_display_get_registry(dpy), &registry, NULL);
    wl_display_roundtrip(dpy);
    struct wl_surface *parent = wl_compositor_create_surface(comp), *child = wl_compositor_create_surface(comp);
    wl_subcompositor_get_subsurface(sub, child, parent); // synchronized from the start
    int fd = memfd_create("b", 0);
    if (ftruncate(fd, 4 * 64 * 64 * 4)) return 2;
    struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, 4 * 64 * 64 * 4);
    struct wl_buffer *b[4];
    for (int i = 0; i < 4; i++) {
        b[i] = wl_shm_pool_create_buffer(pool, i * 64 * 64 * 4, 64, 64, 256, WL_SHM_FORMAT_XRGB8888);
        wl_buffer_add_listener(b[i], &buffer, &released[i]);
    }
    for (int i = 0; i < 4; i++) {
        wl_surface_attach(child, b[i], 0, 0);
        wl_surface_damage(child, 0, 0, 64, 64);
        wl_surface_commit(child);
        wl_display_roundtrip(dpy);
    }
    int bad = is("replaced buffers come back before the parent commits", released[0] == 1 && released[1] == 1 && released[2] == 1);
    bad += is("the last one is kept", released[3] == 0);
    wl_surface_commit(parent);
    wl_display_roundtrip(dpy);
    bad += is("none is given back twice", released[0] == 1 && released[1] == 1 && released[2] == 1);
    wl_surface_attach(child, b[0], 0, 0); // and again after the parent took one
    wl_surface_commit(child);
    wl_surface_attach(child, b[1], 0, 0);
    wl_surface_commit(child);
    wl_display_roundtrip(dpy);
    bad += is("also after the parent's commit", released[0] == 2 && released[1] == 1);
    return bad ? 1 : 0;
}
