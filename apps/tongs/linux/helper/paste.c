// tongs-paste [--shift | --probe]: presses Ctrl+V (Ctrl+Shift+V) in whatever
// window has the keyboard. --probe only says whether it could. Exits 0 on
// success, 2 if the compositor has no virtual keyboard, 1 on anything else.
// It never sees what is pasted.
#include <linux/input-event-codes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "virtual-keyboard-unstable-v1-client-protocol.h"

static struct wl_seat* seat;
static struct zwp_virtual_keyboard_manager_v1* manager;

static void global(void* data, struct wl_registry* registry, uint32_t name,
                   const char* interface, uint32_t version) {
  if (!seat && strcmp(interface, wl_seat_interface.name) == 0) {
    seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
  } else if (strcmp(interface, zwp_virtual_keyboard_manager_v1_interface.name) == 0) {
    manager = wl_registry_bind(registry, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
  }
}

static void global_remove(void* data, struct wl_registry* registry, uint32_t name) {}

static const struct wl_registry_listener listener = {global, global_remove};

// A plain US layout, so that the V key is V whatever yours is.
static int send_keymap(struct zwp_virtual_keyboard_v1* keyboard, uint32_t* ctrl, uint32_t* shift) {
  struct xkb_context* context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
  struct xkb_rule_names names = {.rules = "evdev", .model = "pc105", .layout = "us"};
  struct xkb_keymap* keymap =
      context ? xkb_keymap_new_from_names(context, &names, XKB_KEYMAP_COMPILE_NO_FLAGS) : NULL;
  if (!keymap) return 0;
  *ctrl = 1u << xkb_keymap_mod_get_index(keymap, XKB_MOD_NAME_CTRL);
  *shift = 1u << xkb_keymap_mod_get_index(keymap, XKB_MOD_NAME_SHIFT);
  char* text = xkb_keymap_get_as_string(keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
  if (!text) return 0;
  size_t size = strlen(text) + 1;
  int fd = memfd_create("tongs-keymap", MFD_CLOEXEC);
  if (fd < 0 || write(fd, text, size) != (ssize_t)size) return 0;
  zwp_virtual_keyboard_v1_keymap(keyboard, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, size);
  return 1;  // the process ends soon; nothing to free
}

static uint32_t now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (uint32_t)(t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

int main(int argc, char** argv) {
  const int probe = argc == 2 && strcmp(argv[1], "--probe") == 0;
  const int with_shift = argc == 2 && strcmp(argv[1], "--shift") == 0;
  if (argc > 1 && !probe && !with_shift) return 1;
  alarm(1);  // whatever happens

  struct wl_display* display = wl_display_connect(NULL);
  if (!display) return 1;
  struct wl_registry* registry = wl_display_get_registry(display);
  wl_registry_add_listener(registry, &listener, NULL);
  if (wl_display_roundtrip(display) < 0) return 1;
  if (!manager || !seat) return 2;
  if (probe) return 0;

  struct zwp_virtual_keyboard_v1* keyboard =
      zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(manager, seat);
  uint32_t ctrl = 0, shift = 0;
  if (!send_keymap(keyboard, &ctrl, &shift)) return 1;
  const uint32_t mods = ctrl | (with_shift ? shift : 0);

  zwp_virtual_keyboard_v1_key(keyboard, now_ms(), KEY_LEFTCTRL, WL_KEYBOARD_KEY_STATE_PRESSED);
  if (with_shift) {
    zwp_virtual_keyboard_v1_key(keyboard, now_ms(), KEY_LEFTSHIFT, WL_KEYBOARD_KEY_STATE_PRESSED);
  }
  zwp_virtual_keyboard_v1_modifiers(keyboard, mods, 0, 0, 0);
  zwp_virtual_keyboard_v1_key(keyboard, now_ms(), KEY_V, WL_KEYBOARD_KEY_STATE_PRESSED);
  zwp_virtual_keyboard_v1_key(keyboard, now_ms(), KEY_V, WL_KEYBOARD_KEY_STATE_RELEASED);
  if (with_shift) {
    zwp_virtual_keyboard_v1_key(keyboard, now_ms(), KEY_LEFTSHIFT, WL_KEYBOARD_KEY_STATE_RELEASED);
  }
  zwp_virtual_keyboard_v1_key(keyboard, now_ms(), KEY_LEFTCTRL, WL_KEYBOARD_KEY_STATE_RELEASED);
  zwp_virtual_keyboard_v1_modifiers(keyboard, 0, 0, 0, 0);
  if (wl_display_roundtrip(display) < 0) return 1;
  zwp_virtual_keyboard_v1_destroy(keyboard);
  wl_display_roundtrip(display);
  wl_display_disconnect(display);
  return 0;
}
