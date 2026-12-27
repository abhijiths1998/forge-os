// Who sees the virtual keyboard: connects plainly, then through a security
// context as a Flatpak would, and prints what each sees.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <wayland-client.h>

#include "security-context-client.h"

struct seen {
  int keyboard, context;
  struct wp_security_context_manager_v1* manager;
};

static void global(void* data, struct wl_registry* registry, uint32_t name,
                   const char* interface, uint32_t version) {
  struct seen* s = data;
  (void)version;
  if (strcmp(interface, "zwp_virtual_keyboard_manager_v1") == 0) s->keyboard = 1;
  if (strcmp(interface, wp_security_context_manager_v1_interface.name) == 0) {
    s->context = 1;
    s->manager = wl_registry_bind(registry, name,
                                  &wp_security_context_manager_v1_interface, 1);
  }
}

static void global_remove(void* data, struct wl_registry* registry,
                          uint32_t name) {
  (void)data;
  (void)registry;
  (void)name;
}

static const struct wl_registry_listener listener = {global, global_remove};

static struct wl_display* look(const char* name, struct seen* s) {
  struct wl_display* d = wl_display_connect(name);
  if (!d) return NULL;
  wl_registry_add_listener(wl_display_get_registry(d), &listener, s);
  wl_display_roundtrip(d);
  return d;
}

int main(void) {
  struct seen plain = {0}, inside = {0};
  struct wl_display* d = look(NULL, &plain);
  if (!d || !plain.manager) return 1;
  printf("plain: keyboard=%d context=%d\n", plain.keyboard, plain.context);

  struct sockaddr_un addr = {.sun_family = AF_UNIX};
  snprintf(addr.sun_path, sizeof addr.sun_path, "%s/sandbox-test",
           getenv("XDG_RUNTIME_DIR"));
  unlink(addr.sun_path);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  int alive[2];
  if (bind(fd, (struct sockaddr*)&addr, sizeof addr) || listen(fd, 4) ||
      pipe(alive))
    return 1;
  struct wp_security_context_v1* context =
      wp_security_context_manager_v1_create_listener(plain.manager, fd,
                                                     alive[0]);
  wp_security_context_v1_set_sandbox_engine(context, "org.flatpak");
  wp_security_context_v1_set_app_id(context, "test.sandbox");
  wp_security_context_v1_commit(context);
  wl_display_roundtrip(d);
  if (!look(addr.sun_path, &inside)) return 1;
  printf("sandboxed: keyboard=%d context=%d\n", inside.keyboard,
         inside.context);
  return 0;
}
