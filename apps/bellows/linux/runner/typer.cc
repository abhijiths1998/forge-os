// Types text with a virtual keyboard of its own, so the user's layout never
// matters: the keymap sent to the compositor holds exactly the characters
// about to be typed, on ordinary printable keys (some programs read the key
// codes of Escape, Tab, Backspace and Enter rather than the keymap).
//
// stdin: frames "<bytes>\n<UTF-8>"; stdout: "ready\n" once, then "ok\n" for
// each frame typed, so the caller can look at the focus between them.
// Exit 3: the compositor has no virtual keyboard protocol.
//
// A newline is Shift+Enter, which starts a new line without sending in chat
// programs. No text ever appears on a command line or in a log.
#include "typer.h"

#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <string>
#include <vector>

#include "virtual-keyboard-client.h"

namespace {

// evdev codes of the digit, letter and punctuation keys.
constexpr uint32_t kSlots[] = {
    2,  3,  4,  5,  6,  7,  8,  9,  10, 11, 12, 13, 16, 17, 18, 19,
    20, 21, 22, 23, 24, 25, 26, 27, 30, 31, 32, 33, 34, 35, 36, 37,
    38, 39, 40, 41, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 86};
constexpr size_t kSlotCount = sizeof(kSlots) / sizeof(kSlots[0]);
constexpr uint32_t kEnter = 28;
constexpr uint32_t kShift = 42;
constexpr uint32_t kShiftMask = 1;
constexpr size_t kMaxFrame = 64 * 1024;

struct Globals {
  wl_seat* seat = nullptr;
  zwp_virtual_keyboard_manager_v1* manager = nullptr;
};

void on_global(void* data, wl_registry* registry, uint32_t name,
               const char* interface, uint32_t) {
  auto* g = static_cast<Globals*>(data);
  if (strcmp(interface, wl_seat_interface.name) == 0 && g->seat == nullptr) {
    g->seat = static_cast<wl_seat*>(
        wl_registry_bind(registry, name, &wl_seat_interface, 1));
  } else if (strcmp(interface,
                    zwp_virtual_keyboard_manager_v1_interface.name) == 0) {
    g->manager = static_cast<zwp_virtual_keyboard_manager_v1*>(wl_registry_bind(
        registry, name, &zwp_virtual_keyboard_manager_v1_interface, 1));
  }
}

void on_global_remove(void*, wl_registry*, uint32_t) {}

const wl_registry_listener kRegistry = {on_global, on_global_remove};

// The next code point; a malformed byte is skipped.
bool next_codepoint(const std::string& s, size_t* i, uint32_t* out) {
  while (*i < s.size()) {
    const auto c = static_cast<unsigned char>(s[*i]);
    int more = 0;
    uint32_t v = 0;
    if (c < 0x80) {
      v = c;
    } else if ((c & 0xe0) == 0xc0) {
      more = 1;
      v = c & 0x1f;
    } else if ((c & 0xf0) == 0xe0) {
      more = 2;
      v = c & 0x0f;
    } else if ((c & 0xf8) == 0xf0) {
      more = 3;
      v = c & 0x07;
    } else {
      ++*i;
      continue;
    }
    if (*i + more >= s.size()) return false;
    int k = 1;
    for (; k <= more; k++) {
      const auto n = static_cast<unsigned char>(s[*i + k]);
      if ((n & 0xc0) != 0x80) break;
      v = (v << 6) | (n & 0x3f);
    }
    *i += k;
    if (k <= more) continue;
    *out = v;
    return true;
  }
  return false;
}

// Text only: no control characters (which a terminal would obey), no
// surrogates.
bool typeable(uint32_t c) {
  return c == '\n' ||
         (c >= 0x20 && !(c >= 0x7f && c <= 0x9f) &&
          !(c >= 0xd800 && c <= 0xdfff) && c <= 0x10ffff);
}

std::string keymap_for(const std::vector<uint32_t>& chars) {
  std::string codes, symbols;
  char line[96];
  auto key = [&](uint32_t evdev, const std::string& sym) {
    snprintf(line, sizeof line, "<I%u> = %u;\n", evdev + 8, evdev + 8);
    codes += line;
    snprintf(line, sizeof line, "key <I%u> { [ %s ] };\n", evdev + 8,
             sym.c_str());
    symbols += line;
  };
  for (size_t i = 0; i < chars.size(); i++) {
    char sym[16];
    snprintf(sym, sizeof sym, "U%04X", chars[i]);
    key(kSlots[i], sym);
  }
  key(kEnter, "Return");
  key(kShift, "Shift_L");
  snprintf(line, sizeof line, "modifier_map Shift { <I%u> };\n", kShift + 8);
  symbols += line;
  return "xkb_keymap {\n"
         "xkb_keycodes \"bellows\" { minimum = 8; maximum = 255;\n" +
         codes +
         "};\n"
         "xkb_types \"bellows\" { include \"complete\" };\n"
         "xkb_compatibility \"bellows\" { include \"complete\" };\n"
         "xkb_symbols \"bellows\" {\n" +
         symbols + "};\n};\n";
}

class Keyboard {
 public:
  Keyboard(wl_display* display, zwp_virtual_keyboard_v1* vk)
      : display_(display), vk_(vk) {}

  bool type(const std::string& text) {
    std::vector<uint32_t> run, chars;
    size_t i = 0;
    uint32_t c = 0;
    while (next_codepoint(text, &i, &c)) {
      if (c == '\t') c = ' ';
      if (!typeable(c)) continue;
      if (c != '\n' &&
          std::find(chars.begin(), chars.end(), c) == chars.end()) {
        if (chars.size() == kSlotCount) {
          if (!flush_run(&run, &chars)) return false;
        }
        chars.push_back(c);
      }
      run.push_back(c);
    }
    return flush_run(&run, &chars);
  }

 private:
  bool flush_run(std::vector<uint32_t>* run, std::vector<uint32_t>* chars) {
    if (run->empty()) return true;
    if (!send_keymap(keymap_for(*chars))) return false;
    zwp_virtual_keyboard_v1_modifiers(vk_, 0, 0, 0, 0);
    for (uint32_t c : *run) {
      if (c == '\n') {
        zwp_virtual_keyboard_v1_modifiers(vk_, kShiftMask, 0, 0, 0);
        tap(kEnter);
        zwp_virtual_keyboard_v1_modifiers(vk_, 0, 0, 0, 0);
      } else {
        const auto at = std::find(chars->begin(), chars->end(), c);
        tap(kSlots[at - chars->begin()]);
      }
    }
    run->clear();
    chars->clear();
    return wl_display_roundtrip(display_) >= 0;
  }

  bool send_keymap(const std::string& keymap) {
    const size_t size = keymap.size() + 1;
    const int fd = memfd_create("bellows-keymap", MFD_CLOEXEC);
    if (fd < 0) return false;
    const bool ok =
        write(fd, keymap.c_str(), size) == static_cast<ssize_t>(size);
    if (ok) {
      zwp_virtual_keyboard_v1_keymap(vk_, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd,
                                     size);
      wl_display_roundtrip(display_);
    }
    close(fd);
    return ok;
  }

  // Slow enough for programs that read one key per frame's events.
  void tap(uint32_t key) {
    zwp_virtual_keyboard_v1_key(vk_, ++time_, key, WL_KEYBOARD_KEY_STATE_PRESSED);
    zwp_virtual_keyboard_v1_key(vk_, ++time_, key, WL_KEYBOARD_KEY_STATE_RELEASED);
    wl_display_flush(display_);
    const timespec pause = {0, 2 * 1000 * 1000};
    nanosleep(&pause, nullptr);
  }

  wl_display* display_;
  zwp_virtual_keyboard_v1* vk_;
  uint32_t time_ = 0;
};

bool read_frame(std::string* out) {
  size_t length = 0;
  if (scanf("%zu", &length) != 1 || getchar() != '\n' || length > kMaxFrame) {
    return false;
  }
  out->assign(length, '\0');
  return fread(&(*out)[0], 1, length, stdin) == length;
}

}  // namespace

int bellows_type_main() {
  wl_display* display = wl_display_connect(nullptr);
  if (display == nullptr) return 1;
  Globals globals;
  wl_registry* registry = wl_display_get_registry(display);
  wl_registry_add_listener(registry, &kRegistry, &globals);
  if (wl_display_roundtrip(display) < 0) return 1;
  if (globals.manager == nullptr || globals.seat == nullptr) return 3;
  zwp_virtual_keyboard_v1* vk =
      zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(globals.manager,
                                                              globals.seat);
  Keyboard keyboard(display, vk);
  puts("ready");
  fflush(stdout);
  std::string frame;
  int status = 0;
  while (read_frame(&frame)) {
    if (!keyboard.type(frame)) {
      status = 1;
      break;
    }
    puts("ok");
    fflush(stdout);
  }
  zwp_virtual_keyboard_v1_destroy(vk);
  wl_display_roundtrip(display);
  wl_display_disconnect(display);
  return status;
}
