// foundry-engine: one process per open document, holding LibreOffice (through
// LibreOfficeKit). It speaks to the app over its stdin and stdout only, so it
// can be boxed with no network and nothing of the user's but its work folder,
// and a crash takes one document's view with it and nothing else.
//
//   foundry-engine <work-dir> <file-in-work-dir | private:factory/…>
// The first command on stdin is ["password", <the document's, or empty>].
//
// In:  [u32 length][fields separated by NUL]; the first field is the command.
// Out: [u32 length]['J'][JSON]  or  [u32 length]['T'][7 x i32][RGBA pixels].
// LibreOffice's own prints go to stderr.

#define LOK_USE_UNSTABLE_API
#include <LibreOfficeKit/LibreOfficeKit.h>
#include <LibreOfficeKit/LibreOfficeKitEnums.h>
#include <LibreOfficeKit/LibreOfficeKitInit.h>

#include "steps.h"

#include <rtl/ustring.hxx>

#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

namespace {

constexpr int kTile = 512;       // pixels
constexpr int kMargin = 1;       // tiles kept ready around the view
constexpr int kKeepMargin = 3;   // tiles further than this are dropped

int g_out = 1;
// LibreOffice runs its own loop on a thread of its own and calls back from
// there. g_state guards what both threads touch and is never held across a
// call into LibreOffice (which takes its own lock); g_write keeps messages
// whole.
std::mutex g_state, g_write;
// When LibreOffice last had something to say.
std::atomic<long long> g_heard{0};
// Whether LibreOffice has an object (picture, shape, equation) picked.
std::atomic<bool> g_object{false};
int g_wake[2] = {-1, -1};
LibreOfficeKit* g_office = nullptr;
LibreOfficeKitDocument* g_doc = nullptr;
std::string g_work, g_file, g_url, g_password, g_program, g_filter;
std::string g_input;
bool g_eof = false;
int g_type = 0;

long long now() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

// Keys, clicks and commands are only queued for LibreOffice's thread. Before
// reading the document (copy, save) it is given until it has been quiet for a
// moment, so what was just typed is in what is read.
void settle() {
  long long from = now();
  while (now() - from < 1500) {
    usleep(5000);
    if (now() - from >= 40 && now() - g_heard >= 40) break;
  }
}

// ---------------------------------------------------------------- output

void writeAll(const void* data, size_t n) {
  const char* p = static_cast<const char*>(data);
  while (n) {
    ssize_t w = write(g_out, p, n);
    if (w <= 0) _exit(0);  // the app is gone
    p += w;
    n -= w;
  }
}

void send(char type, const void* a, size_t an, const void* b = nullptr, size_t bn = 0) {
  uint32_t len = 1 + an + bn;
  std::lock_guard<std::mutex> hold(g_write);
  writeAll(&len, 4);
  writeAll(&type, 1);
  writeAll(a, an);
  if (bn) writeAll(b, bn);
}

void json(const std::string& s) { send('J', s.data(), s.size()); }

std::string quote(const char* s) {
  std::string o = "\"";
  for (const unsigned char* p = reinterpret_cast<const unsigned char*>(s ? s : ""); *p; ++p) {
    switch (*p) {
      case '"': o += "\\\""; break;
      case '\\': o += "\\\\"; break;
      case '\n': o += "\\n"; break;
      case '\r': o += "\\r"; break;
      case '\t': o += "\\t"; break;
      default:
        if (*p < 0x20) {
          char b[8];
          snprintf(b, sizeof b, "\\u%04x", *p);
          o += b;
        } else {
          o += static_cast<char>(*p);
        }
    }
  }
  return o + "\"";
}

std::string take(char* p) {
  std::string s = p ? p : "";
  if (p) free(p);
  return s;
}

// ---------------------------------------------------------------- tiles

using Key = std::tuple<int, int, int, int>;  // part (+mode), tile twips, col, row
struct Tile {
  int slot;
  bool dirty;
};
std::map<Key, Tile> g_tiles;
int g_nextSlot = 1;

// What the app is looking at, in pixels of the document at `g_twips` per tile.
struct View {
  int twips = 0, x = 0, y = 0, w = 0, h = 0;
  int fw = 0, fh = 0;  // the frozen columns' width and rows' height
} g_view;
int g_part = 0, g_mode = 0;

int partKey() { return g_part * 2 + g_mode; }

void docSize(long& w, long& h) {
  w = h = 0;
  if (g_doc) g_doc->pClass->getDocumentSize(g_doc, &w, &h);
}

struct Span {
  int c0, c1, r0, r1;
  bool has(int c, int r) const { return c >= c0 && c <= c1 && r >= r0 && r <= r1; }
};

/// The tiles that cover what is on screen, plus `margin` around it: the view,
/// and, over it, a sheet's frozen rows and columns, which do not scroll. [dw,
/// dh] is the document's size.
std::vector<Span> spans(int margin, long dw, long dh) {
  Span v{std::max(0, g_view.x / kTile - margin), (g_view.x + std::max(1, g_view.w) - 1) / kTile + margin,
         std::max(0, g_view.y / kTile - margin), (g_view.y + std::max(1, g_view.h) - 1) / kTile + margin};
  // Beyond a text document or a slide there is nothing to draw; a sheet goes on.
  if (g_type != LOK_DOCTYPE_SPREADSHEET) {
    v.c1 = std::min<long>(v.c1, std::max<long>(0, (dw - 1) / std::max(1, g_view.twips)));
    v.r1 = std::min<long>(v.r1, std::max<long>(0, (dh - 1) / std::max(1, g_view.twips)));
    return {v};
  }
  std::vector<Span> out{v};
  int left = (g_view.fw - 1) / kTile, top = (g_view.fh - 1) / kTile;
  if (g_view.fh > 0) out.push_back({v.c0, v.c1, 0, top});
  if (g_view.fw > 0) out.push_back({0, left, v.r0, v.r1});
  if (g_view.fw > 0 && g_view.fh > 0) out.push_back({0, left, 0, top});
  return out;
}

bool covered(const std::vector<Span>& list, int c, int r) {
  for (const Span& s : list)
    if (s.has(c, r)) return true;
  return false;
}

void sendSlot(const char* ev, int slot) {
  json("{\"ev\":\"" + std::string(ev) + "\",\"slot\":" + std::to_string(slot) + "}");
}

void wantTiles() {
  if (!g_doc || !g_view.twips) return;
  long dw, dh;
  docSize(dw, dh);
  std::lock_guard<std::mutex> hold(g_state);
  for (const Span& s : spans(kMargin, dw, dh))
    for (int r = s.r0; r <= s.r1; ++r)
      for (int c = s.c0; c <= s.c1; ++c) {
        Key k{partKey(), g_view.twips, c, r};
        if (!g_tiles.count(k)) g_tiles[k] = {g_nextSlot++, true};
      }
  // Drop what is far away. Another zoom's or slide's tiles go once this
  // view's are drawn (see dropStale), so zooming never flashes empty.
  auto keep = spans(kKeepMargin, dw, dh);
  for (auto it = g_tiles.begin(); it != g_tiles.end();) {
    auto [part, twips, c, r] = it->first;
    if (part == partKey() && twips == g_view.twips && !covered(keep, c, r)) {
      sendSlot("drop", it->second.slot);
      it = g_tiles.erase(it);
    } else {
      ++it;
    }
  }
}

void dropStale() {
  for (auto it = g_tiles.begin(); it != g_tiles.end();) {
    auto [part, twips, c, r] = it->first;
    if (part != partKey() || twips != g_view.twips) {
      sendSlot("drop", it->second.slot);
      it = g_tiles.erase(it);
    } else {
      ++it;
    }
  }
}

/// Draws the most wanted dirty tile; false when none is left.
bool renderOne() {
  if (!g_doc || !g_view.twips) return false;
  long dw, dh;
  docSize(dw, dh);
  std::unique_lock<std::mutex> hold(g_state);
  auto seen = spans(0, dw, dh), near = spans(kMargin, dw, dh);
  int c0 = seen[0].c0, r0 = seen[0].r0;
  auto best = g_tiles.end();
  int bestScore = 0;
  bool visibleDirty = false, stale = false;
  for (auto it = g_tiles.begin(); it != g_tiles.end(); ++it) {
    auto [part, twips, c, r] = it->first;
    if (part != partKey() || twips != g_view.twips) {
      stale = true;
      continue;
    }
    if (!it->second.dirty || !covered(near, c, r)) continue;
    bool visible = covered(seen, c, r);
    visibleDirty |= visible;
    int score = (visible ? 0 : 100000) + (r - r0) * 100 + (c - c0);
    if (best == g_tiles.end() || score < bestScore) best = it, bestScore = score;
  }
  if (stale && !visibleDirty) dropStale();
  if (best == g_tiles.end()) return false;

  auto [part, twips, c, r] = best->first;
  best->second.dirty = false;
  int slot = best->second.slot;
  hold.unlock();
  static std::vector<unsigned char> pixels(kTile * kTile * 4);
  std::fill(pixels.begin(), pixels.end(), 0);
  g_doc->pClass->paintPartTile(g_doc, pixels.data(), g_part, g_mode, kTile, kTile, c * twips,
                               r * twips, twips, twips);
  if (g_doc->pClass->getTileMode(g_doc) == LOK_TILEMODE_BGRA)
    for (size_t i = 0; i < pixels.size(); i += 4) std::swap(pixels[i], pixels[i + 2]);
  int32_t head[7] = {slot, kTile, kTile, c, r, twips, g_part};
  send('T', head, sizeof head, pixels.data(), pixels.size());
  return true;
}

void invalidate(const char* payload) {
  long x = 0, y = 0, w = 0, h = 0;
  int part = -1, mode = 0;
  bool all = strncmp(payload, "EMPTY", 5) == 0;
  if (all) {
    sscanf(payload, "EMPTY, %d, %d", &part, &mode);
  } else {
    int n = sscanf(payload, "%ld, %ld, %ld, %ld, %d, %d", &x, &y, &w, &h, &part, &mode);
    if (n < 4) return;
  }
  std::lock_guard<std::mutex> hold(g_state);
  for (auto it = g_tiles.begin(); it != g_tiles.end();) {
    auto [pk, twips, c, r] = it->first;
    bool samePart = g_type == LOK_DOCTYPE_TEXT || part < 0 || pk == part * 2 + mode;
    bool hit = samePart && (all || (static_cast<long>(c) * twips < x + w && static_cast<long>(c + 1) * twips > x &&
                                    static_cast<long>(r) * twips < y + h && static_cast<long>(r + 1) * twips > y));
    if (hit) it->second.dirty = true;
    ++it;
  }
  char one = 1;
  if (write(g_wake[1], &one, 1) < 0) {
  }
}

// ---------------------------------------------------------------- callbacks

/// Adding or deleting a sheet or slide moves LibreOffice to another part
/// without the app asking: tiles must follow, and what was drawn under a part's
/// number may now belong to a different one.
void followParts(const std::string& names) {
  static std::string last;
  if (g_type == LOK_DOCTYPE_TEXT) return;
  int current = g_doc->pClass->getPart(g_doc);
  bool moved = current != g_part, renumbered = !last.empty() && names != last;
  last = names;
  if (!moved && !renumbered) return;
  g_part = current;
  if (renumbered) {
    std::lock_guard<std::mutex> hold(g_state);
    for (auto& tile : g_tiles) tile.second.dirty = true;
  }
  wantTiles();
  char one = 1;
  if (write(g_wake[1], &one, 1) < 0) {
  }
}

void sendSize() {
  long w, h;
  docSize(w, h);
  std::string names;
  std::string s = "{\"ev\":\"size\",\"w\":" + std::to_string(w) + ",\"h\":" + std::to_string(h) +
                  ",\"part\":" + std::to_string(g_doc->pClass->getPart(g_doc)) + ",\"names\":[";
  int parts = g_doc->pClass->getParts(g_doc);
  std::string ids;
  for (int i = 0; i < parts; ++i) {
    if (i) names += ",", ids += ",";
    names += quote(take(g_doc->pClass->getPartName(g_doc, i)).c_str());
    // A slide's own, whatever it is called and wherever it is moved.
    if (g_type == LOK_DOCTYPE_PRESENTATION || g_type == LOK_DOCTYPE_DRAWING)
      ids += quote(take(g_doc->pClass->getPartHash(g_doc, i)).c_str());
    else
      ids += "\"\"";
  }
  json(s + names + "],\"ids\":[" + ids + "]}");
  followParts(names);
}

bool g_saving_csv = false;

/// Saving as OpenDocument (the recovery copy too) leaves Calc reading formulas
/// with the locale's ";" again, so that a typed "=IF(1,2,3)" turns into an
/// error. The commas of the profile (writeProfile) are put back.
void keepSeparators() {
  void* set = dlsym(RTLD_DEFAULT, "_ZN7formula15FormulaCompiler22UpdateSeparatorsNativeERKN3rtl8OUStringES4_S4_");
  if (!set) return;
  const rtl::OUString comma(","), row(";");
  reinterpret_cast<void (*)(const rtl::OUString&, const rtl::OUString&, const rtl::OUString&)>(set)(comma, comma, row);
}

/// The unsigned number after `"id"` in a window callback.
unsigned windowId(const char* payload) {
  const char* id = strstr(payload, "\"id\"");
  if (!id) return 0;
  id += 4;
  while (*id && !isdigit(static_cast<unsigned char>(*id))) ++id;
  return strtoul(id, nullptr, 10);
}

void windowKey(unsigned window, int character, int code) {
  for (int type : {LOK_KEYEVENT_KEYINPUT, LOK_KEYEVENT_KEYUP})
    g_doc->pClass->postWindowKeyEvent(g_doc, window, type, character, code);
}

// Open ones that are the engine's to answer, each with what its cell held
// before (the rule's step).
std::map<unsigned, std::vector<std::string>> g_boxes;
// The entry rule of the cell the cursor was on when an entry could last have
// been committed. By the time a rule's box is heard of, the cursor has moved.
std::vector<std::string> g_rule;

void rememberRule() {
  if (g_type != LOK_DOCTYPE_SPREADSHEET || !g_boxes.empty()) return;
  std::vector<std::string> rule;
  try {
    rule = runStep(g_program, {"box"});
  } catch (const std::exception&) {
  }
  std::lock_guard<std::mutex> hold(g_state);
  g_rule = rule;
}

/// Enter, Tab and the keys that move the cursor, modifiers aside.
bool commits(long code) {
  code &= 0xfff;
  return code == 1280 || code == 1282 || (code >= 1024 && code <= 1031);
}

/// Ends the box with OK or Cancel. Where this LibreOffice cannot be told so,
/// by its default button or Escape.
void answer(unsigned window, bool ok, std::function<void()> then = nullptr) {
  if (endBox(g_program, window, ok ? 1 : 0, then)) return;
  windowKey(window, ok ? 13 : 27, ok ? 1280 : 1281);
}

/// Saving a workbook of several sheets as CSV opens a "only this sheet is
/// saved" box inside saveAs, which would wait for ever: the app has asked that
/// already, so it is answered OK.
void confirmCsvBox(const char* payload) {
  if (strstr(payload, "\"created\"")) answer(windowId(payload), true);
}

/// A spreadsheet's dialogs are let open (see load): in LibreOffice's silent
/// mode a refused cell entry never finishes, and the formula bar stays dead.
/// Its message boxes are taken here and never reach the app as windows. A validation
/// rule's box is told to the app in the rule's own words and answered as its
/// style says; a warning's answer is the person's. Any other message box is turned
/// down, as silent mode did. True if the callback was such a box's.
bool sheetBox(const char* payload) {
  unsigned window = windowId(payload);
  if (g_boxes.count(window)) {
    if (strstr(payload, "\"close\"")) g_boxes.erase(window);
    return true;
  }
  if (!strstr(payload, "\"created\"") || !strstr(payload, "\"dialog\"")) return false;
  // The wizard a new chart opens: silent mode kept the chart, so it is
  // finished (Enter); turning it down would take the chart away again.
  const bool wizard = strstr(payload, "\"Chart Wizard\"") != nullptr;
  // A window built from a layout names itself; the message boxes this is for
  // do not. Any other such window is the app's to show, as it was before.
  if (!wizard && strstr(payload, "\"unique_id\"")) return false;
  std::vector<std::string> rule;
  {
    std::lock_guard<std::mutex> hold(g_state);
    rule = g_rule;
  }
  g_boxes[window] = wizard ? std::vector<std::string>() : rule;
  if (wizard || rule.size() != 7) {
    answer(window, wizard);
    return true;
  }
  json("{\"ev\":\"box\",\"window\":" + std::to_string(window) + ",\"style\":" + quote(rule[0].c_str()) +
       ",\"title\":" + quote(rule[1].c_str()) + ",\"text\":" + quote(rule[2].c_str()) + "}");
  // A warning waits for the person ("box" command). A stop is ended as
  // cancelled (its OK would keep the value), an information's as OK.
  if (rule[0] != "warning") answer(window, rule[0] == "information");
  return true;
}

/// Whether a cell (or a shape's words) is being typed into.
bool g_entering = false;
/// What the formula bar was last told.
std::string g_formula;

void documentCallback(int type, const char* payload, void*) {
  g_heard = now();
  if (type == LOK_CALLBACK_CURSOR_VISIBLE && payload) g_entering = strcmp(payload, "true") == 0;
  if (type == LOK_CALLBACK_CELL_FORMULA && payload) g_formula = payload;
  if (type == LOK_CALLBACK_GRAPHIC_SELECTION && payload) g_object = *payload && strncmp(payload, "EMPTY", 5) != 0;
  if (type == LOK_CALLBACK_INVALIDATE_TILES) {
    invalidate(payload ? payload : "EMPTY");
    return;
  }
  if (g_saving_csv && type == LOK_CALLBACK_WINDOW && payload) {
    confirmCsvBox(payload);
    return;
  }
  if (type == LOK_CALLBACK_WINDOW && payload && g_type == LOK_DOCTYPE_SPREADSHEET && sheetBox(payload)) return;
  json("{\"ev\":\"cb\",\"type\":" + std::to_string(type) + ",\"data\":" + quote(payload) + "}");
  if (type == LOK_CALLBACK_DOCUMENT_SIZE_CHANGED && g_doc) sendSize();
}

void officeCallback(int type, const char* payload, void*) {
  if (type == LOK_CALLBACK_DOCUMENT_PASSWORD || type == LOK_CALLBACK_DOCUMENT_PASSWORD_TO_MODIFY) {
    if (g_password.empty()) json("{\"ev\":\"password\"}");
    g_office->pClass->setDocumentPassword(g_office, payload, g_password.empty() ? nullptr : g_password.c_str());
    g_password.clear();  // a wrong one is not offered twice
  }
}

// ---------------------------------------------------------------- commands

long num(const std::vector<std::string>& a, size_t i) { return i < a.size() ? strtol(a[i].c_str(), nullptr, 10) : 0; }
const char* str(const std::vector<std::string>& a, size_t i) { return i < a.size() ? a[i].c_str() : ""; }

// Keys and clicks reach LibreOffice by another queue than commands do, and a
// command run from here goes past both: without waiting, a save could run in
// the middle of what was typed before it, or a key overtake the command before.
bool g_typed = false, g_told = false;

/// Before a command: all input sent before it has been taken.
void afterInput() {
  if (g_typed) caughtUp(g_program);
  g_typed = false;
}

/// Before input: all commands sent before it have been run, including what
/// they queued for later (the second wait).
void afterCommands() {
  if (!g_told) return;
  caughtUp(g_program);
  caughtUp(g_program);
  g_told = false;
}

// Saving a sheet ends the entry being typed. So it is ended here, saved,
// taken back, and begun again with the same words and cursor: typing goes on,
// and Escape still gives the cell what it held before.

/// A key for LibreOffice from here.
void press(int code) {
  g_doc->pClass->postKeyEvent(g_doc, LOK_KEYEVENT_KEYINPUT, 0, code);
  g_doc->pClass->postKeyEvent(g_doc, LOK_KEYEVENT_KEYUP, 0, code);
}

/// Words put in at the cursor as they are, with no correcting; begins an
/// entry if there is none.
void insert(const std::string& words) {
  g_doc->pClass->postWindowExtTextInputEvent(g_doc, 0, LOK_EXT_TEXTINPUT, words.c_str());
  g_doc->pClass->postWindowExtTextInputEvent(g_doc, 0, LOK_EXT_TEXTINPUT_END, words.c_str());
}

void done() {
  caughtUp(g_program);
  settle();
}

struct Entry {
  bool open = false;  // begun again after the save
  bool taken = false;  // there is something to take back
  std::string words;
  size_t after = 0;  // characters after the cursor
};

/// Ends the entry for a save. [draft] is what stands in the formula bar, not
/// yet given to LibreOffice: it is what is saved, and the bar keeps it.
Entry suspendEntry(const char* draft) {
  Entry e;
  if (g_type != LOK_DOCTYPE_SPREADSHEET || g_object || (!draft && !g_entering)) return e;
  if (!draft) {
    // Where the cursor is, and the words: a mark put in there shows both.
    const std::string mark = "\xee\x80\x80";
    g_formula.clear();
    insert(mark);
    done();
    const size_t at = g_formula.find(mark);
    if (at != std::string::npos) e.words = g_formula.substr(0, at) + g_formula.substr(at + mark.size());
    press(1283);  // Backspace
    done();
    if (at == std::string::npos) return e;  // not a cell's entry: a note's
    for (size_t i = at; i < e.words.size(); ++i)
      if ((e.words[i] & 0xC0) != 0x80) ++e.after;
    e.open = true;
  } else if (g_entering) {
    g_doc->pClass->postUnoCommand(g_doc, ".uno:Cancel", nullptr, false);
    done();
  }
  markUndo(g_program, "Saving");
  e.taken = true;
  if (draft)
    g_doc->pClass->postUnoCommand(
        g_doc, ".uno:EnterString",
        ("{\"StringName\":{\"type\":\"string\",\"value\":" + quote(draft) + "}}").c_str(), false);
  else
    g_doc->pClass->postUnoCommand(g_doc, ".uno:AcceptFormula", nullptr, false);
  caughtUp(g_program);
  done();
  return e;
}

void resumeEntry(const Entry& e) {
  if (e.taken) {
    takeBack(g_program, "Saving");
    done();
  }
  if (!e.open) return;
  if (e.after) {
    // The cursor was inside the words: the entry is one the arrows move about
    // in (F2), over what the cell held, all of it picked and typed over.
    press(769);
    done();
    press(1028 | 0x3000);  // Ctrl+Shift+Home
    done();
  }
  insert(e.words);
  done();
  if (e.after) {
    for (size_t i = 0; i < e.after; ++i) press(1026);
    done();
  }
}

/// Undo and Redo leave a restored object picked, where the next letter typed
/// goes into it (into a formula, unseen) and the page is not repainted. Let
/// go of it and paint afresh. Slides have their own way back.
void letGo() {
  settle();
  if (!g_object || g_type == LOK_DOCTYPE_PRESENTATION || g_type == LOK_DOCTYPE_DRAWING) return;
  for (int i = 0; i < 2 && g_object; ++i) {  // out of editing it, then off it
    g_doc->pClass->postKeyEvent(g_doc, LOK_KEYEVENT_KEYINPUT, 0, 1281);  // Escape
    g_doc->pClass->postKeyEvent(g_doc, LOK_KEYEVENT_KEYUP, 0, 1281);
    settle();
  }
  invalidate("EMPTY");
}

/// A step on a presentation's Undo list (steps_slides.cpp).
void undoStep(const char* step) {
  if (g_type != LOK_DOCTYPE_PRESENTATION && g_type != LOK_DOCTYPE_DRAWING) return;
  try {
    runStep(g_program, {step});
  } catch (const std::exception& e) {
    fprintf(stderr, "%s: %s\n", step, e.what());
  }
}

void signAs(const std::string& name);
void hideComments();

void command(const std::vector<std::string>& a) {
  if (a.empty()) return;
  const std::string& c = a[0];
  if (c == "quit") _exit(0);
  if (!g_doc) return;
  auto* k = g_doc->pClass;
  const bool input = c == "key" || c == "mouse" || c == "text" || c == "wkey" || c == "wmouse";
  if (input)
    afterCommands();
  else if (c != "view" && c != "repaint" && c != "wpaint" && c != "state")
    afterInput();
  if (c == "view") {
    std::unique_lock<std::mutex> hold(g_state);
    g_view = {static_cast<int>(num(a, 1)), static_cast<int>(num(a, 2)), static_cast<int>(num(a, 3)),
              static_cast<int>(num(a, 4)), static_cast<int>(num(a, 5)), static_cast<int>(num(a, 6)),
              static_cast<int>(num(a, 7))};
    if (g_view.twips <= 0) return;
    hold.unlock();
    k->setClientZoom(g_doc, kTile, kTile, g_view.twips, g_view.twips);
    double t = static_cast<double>(g_view.twips) / kTile;
    k->setClientVisibleArea(g_doc, g_view.x * t, g_view.y * t, g_view.w * t, g_view.h * t);
    wantTiles();
  } else if (c == "key") {
    if (num(a, 1) == LOK_KEYEVENT_KEYINPUT && commits(num(a, 3))) {
      afterInput();  // the cell it commits, not one typed past
      rememberRule();
    }
    g_typed = true;
    k->postKeyEvent(g_doc, num(a, 1), num(a, 2), num(a, 3));
  } else if (c == "author") {
    signAs(str(a, 1));
    // Telling the view who is writing starts it afresh, comment boxes and all.
    hideComments();
    try {
      runStep(g_program, {"author", str(a, 1)});
    } catch (const std::exception&) {  // the view has it all the same
    }
  } else if (c == "text") {
    g_typed = true;
    k->postWindowExtTextInputEvent(g_doc, 0, num(a, 1), str(a, 2));
  } else if (c == "mouse") {
    if (num(a, 1) == LOK_MOUSEEVENT_MOUSEBUTTONDOWN) {
      afterInput();
      rememberRule();
    }
    g_typed = true;
    k->postMouseEvent(g_doc, num(a, 1), num(a, 2), num(a, 3), num(a, 4), num(a, 5), num(a, 6));
  } else if (c == "sel") {
    g_told = true;
    k->setTextSelection(g_doc, num(a, 1), num(a, 2), num(a, 3));
  } else if (c == "gsel") {
    g_told = true;
    k->setGraphicSelection(g_doc, num(a, 1), num(a, 2), num(a, 3));
  } else if (c == "reset") {
    g_told = true;
    k->resetSelection(g_doc);
  } else if (c == "uno") {
    rememberRule();
    g_told = true;
    k->postUnoCommand(g_doc, str(a, 1), a.size() > 2 && !a[2].empty() ? a[2].c_str() : nullptr, num(a, 3) != 0);
    if (strcmp(str(a, 1), ".uno:Undo") == 0 || strcmp(str(a, 1), ".uno:Redo") == 0) letGo();
    // The page's width changes with the comments beside it, unannounced.
    if (strcmp(str(a, 1), ".uno:ShowAnnotations") == 0) {
      settle();
      sendSize();
    }
  } else if (c == "repaint") {
    // A shape moved or changed through UNO may leave its old picture behind.
    invalidate("EMPTY");
  } else if (c == "values") {
    settle();
    std::string v = take(k->getCommandValues(g_doc, str(a, 2)));
    json("{\"ev\":\"values\",\"id\":" + std::to_string(num(a, 1)) + ",\"data\":" + quote(v.c_str()) + "}");
  } else if (c == "box") {
    // The person's answer to a warning: keep what was typed, or not. What was
    // taken is then read from the cell and told back.
    unsigned window = num(a, 1);
    auto box = g_boxes.find(window);
    if (box == g_boxes.end() || box->second.size() != 7) return;
    const std::vector<std::string> rule = box->second;
    const bool keep = num(a, 2) != 0;
    answer(window, keep, [window, rule] {
      std::vector<std::string> now;
      try {
        now = runStep(g_program, {"box.cell", rule[3], rule[4], rule[5]});
      } catch (const std::exception&) {
        return;
      }
      if (now.size() == 1)
        json("{\"ev\":\"answered\",\"window\":" + std::to_string(window) +
             ",\"kept\":" + (now[0] != rule[6] ? "true" : "false") + "}");
    });
  } else if (c == "part") {
    if (g_type == LOK_DOCTYPE_TEXT) return;  // its parts are pages
    g_part = num(a, 1);
    g_mode = num(a, 2);
    k->setPartMode(g_doc, g_mode);
    k->setPart(g_doc, g_part);
    // That slide alone: Undo can leave several picked, and Duplicate and
    // Delete would then take them all.
    if (g_mode == 0 && (g_type == LOK_DOCTYPE_PRESENTATION || g_type == LOK_DOCTYPE_DRAWING))
      for (int i = 0, n = k->getParts(g_doc); i < n; ++i) k->selectPart(g_doc, i, i == g_part);
    g_told = true;
    wantTiles();
    sendSize();
  } else if (c == "copy") {
    // getClipboard reads what was last copied, not what is selected.
    k->postUnoCommand(g_doc, ".uno:Copy", nullptr, false);
    settle();
    const char* mimes[] = {"text/plain;charset=utf-8", "text/html", "text/rtf", nullptr};
    size_t count = 0;
    char** types = nullptr;
    size_t* sizes = nullptr;
    char** streams = nullptr;
    std::string s = "{\"ev\":\"copy\",\"id\":" + std::to_string(num(a, 1)) + ",\"data\":{";
    if (k->getClipboard(g_doc, mimes, &count, &types, &sizes, &streams)) {
      bool first = true;
      for (size_t i = 0; i < count; ++i) {
        if (streams[i]) {
          std::string data(streams[i], sizes[i]);
          if (!first) s += ",";
          first = false;
          s += quote(types[i]) + ":" + quote(data.c_str());
          free(streams[i]);
        }
        free(types[i]);
      }
      free(types);
      free(sizes);
      free(streams);
    }
    json(s + "}}");
  } else if (c == "paste") {
    g_told = true;
    settle();
    std::vector<const char*> types, datas;
    std::vector<size_t> sizes;
    for (size_t i = 1; i + 1 < a.size(); i += 2) {
      types.push_back(a[i].c_str());
      datas.push_back(a[i + 1].c_str());
      sizes.push_back(a[i + 1].size());
    }
    if (!types.empty() && k->setClipboard(g_doc, types.size(), types.data(), sizes.data(), datas.data()))
      k->postUnoCommand(g_doc, ".uno:Paste", nullptr, false);
  } else if (c == "save") {
    // save <id> <name in the work folder> <format> <filter options>
    settle();
    std::string name = str(a, 2);
    bool ok = false, resumed = false;
    std::string error;
    g_told = true;
    // Saving a sheet ends the entry being typed, so that what is typed next
    // replaces it: the copy kept against a crash waits instead.
    if (name.rfind("new-autosave", 0) == 0 && g_type == LOK_DOCTYPE_SPREADSHEET && g_entering) {
      error = "a cell is being typed in";
    } else if (name.find('/') == std::string::npos && !name.empty()) {
      std::string url = "file://" + g_work + "/" + name;
      const char* options = a.size() > 4 && !a[4].empty() ? a[4].c_str() : nullptr;
      const Entry entry = suspendEntry(a.size() > 5 ? a[5].c_str() : nullptr);
      g_saving_csv = strcmp(str(a, 3), "csv") == 0;
      undoStep("save.begin");
      ok = k->saveAs(g_doc, url.c_str(), str(a, 3), options);
      undoStep("save.end");
      g_saving_csv = false;
      if (!ok) error = take(g_office->pClass->getError(g_office));
      if (g_type == LOK_DOCTYPE_SPREADSHEET) keepSeparators();
      resumeEntry(entry);
      resumed = entry.taken;
    }
    json("{\"ev\":\"saved\",\"id\":" + std::to_string(num(a, 1)) + ",\"ok\":" + (ok ? "true" : "false") +
         ",\"resumed\":" + (resumed ? "true" : "false") + ",\"error\":" + quote(error.c_str()) + "}");
  } else if (c == "step") {
    // step <id> <name> <arguments…>: one of Foundry's own (steps.h).
    g_told = true;
    settle();
    std::string data, error;
    try {
      std::vector<std::string> step(a.begin() + std::min<size_t>(2, a.size()), a.end());
      // A slide named by its own id ("#…", as in "ids") rather than its place,
      // which may be another's by the time this is read.
      if (step.size() > 1 && step[0].rfind("notes.", 0) == 0 && step[1].rfind('#', 0) == 0) {
        int at = -1;
        for (int i = 0, n = g_doc->pClass->getParts(g_doc); i < n && at < 0; ++i)
          if (take(g_doc->pClass->getPartHash(g_doc, i)) == step[1].substr(1)) at = i;
        if (at < 0) throw std::runtime_error("that slide is not there any more");
        step[1] = std::to_string(at);
      }
      for (const std::string& line : runStep(g_program, step))
        data += (data.empty() ? "" : ",") + quote(line.c_str());
    } catch (const std::exception& e) {
      error = e.what();
    }
    settle();
    json("{\"ev\":\"step\",\"id\":" + std::to_string(num(a, 1)) + ",\"error\":" + quote(error.c_str()) +
         ",\"data\":[" + data + "]}");
    sendSize();
  } else if (c == "state") {
    sendSize();
  } else if (c == "wpaint") {
    // A LibreOffice dialog we have none of our own for, drawn for the app.
    unsigned id = num(a, 1);
    int w = std::clamp<long>(num(a, 2), 1, 2000), h = std::clamp<long>(num(a, 3), 1, 2000);
    double dpr = a.size() > 4 ? atof(a[4].c_str()) : 1.0;
    std::vector<unsigned char> px(static_cast<size_t>(w) * h * 4, 0);
    k->paintWindowDPI(g_doc, id, px.data(), 0, 0, w, h, dpr);
    if (k->getTileMode(g_doc) == LOK_TILEMODE_BGRA)
      for (size_t i = 0; i < px.size(); i += 4) std::swap(px[i], px[i + 2]);
    int32_t head[7] = {-static_cast<int32_t>(id), w, h, 0, 0, 0, 0};
    send('T', head, sizeof head, px.data(), px.size());
  } else if (c == "wmouse") {
    k->postWindowMouseEvent(g_doc, num(a, 1), num(a, 2), num(a, 3), num(a, 4), num(a, 5), num(a, 6), num(a, 7));
  } else if (c == "wkey") {
    k->postWindowKeyEvent(g_doc, num(a, 1), num(a, 2), num(a, 3), num(a, 4));
  } else if (c == "wclose") {
    g_told = true;
    k->postWindow(g_doc, num(a, 1), LOK_WINDOW_CLOSE, nullptr);
  }
}

/// The next whole command in the input buffer, if there is one.
bool takeCommand(std::vector<std::string>& fields) {
  if (g_input.size() < 4) return false;
  uint32_t len;
  memcpy(&len, g_input.data(), 4);
  if (len > (64u << 20)) _exit(1);
  if (g_input.size() < 4 + static_cast<size_t>(len)) return false;
  fields.clear();
  size_t start = 4, end = 4 + len;
  for (size_t i = start; i <= end; ++i)
    if (i == end || g_input[i] == '\0') {
      fields.emplace_back(g_input, start, i - start);
      start = i + 1;
    }
  g_input.erase(0, end);
  return true;
}

/// Whole commands waiting in the input buffer.
bool dispatch() {
  bool any = false;
  std::vector<std::string> fields;
  while (takeCommand(fields)) {
    command(fields);
    any = true;
  }
  return any;
}

bool readInput(int timeoutMs) {
  pollfd p{0, POLLIN, 0};
  if (::poll(&p, 1, timeoutMs) <= 0) return false;
  char buf[1 << 16];
  ssize_t n = read(0, buf, sizeof buf);
  if (n <= 0) {
    g_eof = true;
    return false;
  }
  g_input.append(buf, n);
  return true;
}

// ---------------------------------------------------------------- loading

/// The settings every document opens under: no macros, no active content,
/// and links to anything outside are never followed.
/// Names of Microsoft's (and the old printer fonts') that LibreOffice would
/// otherwise draw in the default font. Each is only preferred after the named
/// font itself; the document keeps the name.
void useAliases(const std::string& dir) {
  const std::string path = dir + "/fonts.conf";
  FILE* f = fopen(path.c_str(), "w");
  if (!f) return;
  const char* system = getenv("FONTCONFIG_FILE");
  fprintf(f, "<?xml version=\"1.0\"?>\n<fontconfig>\n<include>%s</include>\n",
          system ? system : "/etc/fonts/fonts.conf");
  for (const auto& [name, open] : {std::pair<const char*, const char*>{"Calibri Light", "Carlito"},
                                   {"Cambria Math", "DejaVu Math TeX Gyre</family><family>Noto Sans Math"},
                                   {"Helvetica", "Liberation Sans"},
                                   {"Times", "Liberation Serif"},
                                   {"Courier", "Liberation Mono"}})
    fprintf(f, "<alias binding=\"same\"><family>%s</family><accept><family>%s</family></accept></alias>\n", name, open);
  fputs("</fontconfig>\n", f);
  fclose(f);
  setenv("FONTCONFIG_FILE", path.c_str(), 1);
}

void writeProfile(const std::string& dir) {
  mkdir(dir.c_str(), 0700);
  mkdir((dir + "/user").c_str(), 0700);
  std::string path = dir + "/user/registrymodifications.xcu";
  if (access(path.c_str(), F_OK) == 0) return;
  FILE* f = fopen(path.c_str(), "w");
  if (!f) return;
  auto item = [f](const char* node, const char* prop, const char* value) {
    fprintf(f,
            "<item oor:path=\"%s\"><prop oor:name=\"%s\" oor:op=\"fuse\"><value>%s</value></prop></item>\n",
            node, prop, value);
  };
  fputs("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<oor:items xmlns:oor=\"http://openoffice.org/2001/registry\">\n", f);
  const char* sec = "/org.openoffice.Office.Common/Security/Scripting";
  item(sec, "MacroSecurityLevel", "3");
  item(sec, "DisableMacrosExecution", "true");
  // Not DisableActiveContent: it also stops charts and other embedded objects
  // from loading, so that saving a file silently dropped them. Macros are off
  // above, and the box has no network and no other programs' files.
  item(sec, "BlockUntrustedRefererLinks", "true");
  item(sec, "DisableOLEAutomation", "true");
  item("/org.openoffice.Office.Writer/Content/Update", "Link", "0");
  item("/org.openoffice.Office.Calc/Content/Update", "Link", "1");
  // Formulas are typed and shown as in Excel: Sheet1!A1, commas between
  // arguments. Files keep their own notation either way.
  const char* syntax = "/org.openoffice.Office.Calc/Formula/Syntax";
  item(syntax, "Grammar", "1");
  item(syntax, "EnglishFunctionName", "true");
  item(syntax, "SeparatorArg", ",");
  item(syntax, "SeparatorArrayColumn", ",");
  item(syntax, "SeparatorArrayRow", ";");
  item("/org.openoffice.Office.Common/Misc", "FirstRun", "false");
  item("/org.openoffice.Setup/Office", "ooSetupInstCompleted", "true");
  // New documents are written in the person's own language.
  if (const char* language = getenv("FOUNDRY_LANGUAGE"))
    if (strspn(language, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-") == strlen(language)) {
      item("/org.openoffice.Office.Linguistic/General", "DefaultLocale", language);
      item("/org.openoffice.Setup/L10N", "ooSetupSystemLocale", language);
    }
  fputs("</oor:items>\n", f);
  fclose(f);
}

/// The name new comments and tracked changes carry.
void signAs(const std::string& name) {
  g_doc->pClass->initializeForRendering(
      g_doc, ("{\".uno:Author\":{\"type\":\"string\",\"value\":" + quote(name.c_str()) +
              "},\".uno:SpellOnline\":{\"type\":\"boolean\",\"value\":true}}")
                 .c_str());
}

/// LibreOffice draws a text's comments beside the page, badly: the app has a
/// panel for them. The page is narrower once they are gone, so that is waited
/// for before the size is told.
void hideComments() {
  if (g_type != LOK_DOCTYPE_TEXT) return;
  g_doc->pClass->postUnoCommand(g_doc, ".uno:ShowAnnotations",
                                "{\"ShowAnnotations\":{\"type\":\"boolean\",\"value\":false}}", false);
  settle();
  sendSize();
}

void load() {
  g_office->pClass->registerCallback(g_office, officeCallback, nullptr);
  g_office->pClass->setOptionalFeatures(
      // Without the part in them LibreOffice sends no invalidations at all to
      // a client that paints by part.
      g_office, LOK_FEATURE_DOCUMENT_PASSWORD | LOK_FEATURE_DOCUMENT_PASSWORD_TO_MODIFY |
                    LOK_FEATURE_PART_IN_INVALIDATION_CALLBACK);
  const std::string how = g_filter.empty() ? "" : "," + g_filter;
  g_doc = g_office->pClass->documentLoadWithOptions(g_office, g_url.c_str(), ("Batch=true" + how).c_str());
  // "Batch" loads in silence, which also means a locked Office file is turned
  // down without the password being asked for: once more, not silent. Macros
  // stay off either way (LibreOfficeKit never runs them unless told to).
  if (!g_doc) g_doc = g_office->pClass->documentLoadWithOptions(g_office, g_url.c_str(), g_filter.c_str());
  if (!g_doc) {
    std::string e = take(g_office->pClass->getError(g_office));
    json("{\"ev\":\"failed\",\"error\":" + quote(e.c_str()) + "}");
    _exit(2);
  }
  g_type = g_doc->pClass->getDocumentType(g_doc);
  signAs("Author");
  // Undo stops at the file as it was opened, not in what reading it did.
  undoStep("undo.clear");
  g_doc->pClass->registerCallback(g_doc, documentCallback, nullptr);
  // "Batch" also turns every dialog down unseen, for the whole process.
  if (g_type == LOK_DOCTYPE_SPREADSHEET)
    if (void* set = dlsym(RTLD_DEFAULT, "_ZN11Application19SetDialogCancelModeE16DialogCancelMode"))
      reinterpret_cast<void (*)(int)>(set)(0);
  hideComments();
  // A text document opened on its second page is still painted as one.
  g_part = g_type == LOK_DOCTYPE_TEXT ? 0 : g_doc->pClass->getPart(g_doc);
  json("{\"ev\":\"loaded\",\"type\":" + std::to_string(g_type) + "}");
  sendSize();
}

// ---------------------------------------------------------------- the loop

bool pending() {
  std::lock_guard<std::mutex> hold(g_state);
  for (auto& [k, t] : g_tiles)
    if (t.dirty && std::get<0>(k) == partKey() && std::get<1>(k) == g_view.twips) return true;
  return false;
}

void serve() {
  while (!g_eof) {
    pollfd p[2] = {{0, POLLIN, 0}, {g_wake[0], POLLIN, 0}};
    bool dirty = pending();
    ::poll(p, 2, dirty ? 0 : -1);
    if (p[1].revents) {
      char drain[256];
      if (read(g_wake[0], drain, sizeof drain) < 0) {
      }
    }
    if (p[0].revents) {
      // Drain, so a burst of keys costs one redraw.
      while (readInput(0)) {
      }
      dispatch();
      continue;
    }
    // Draw until new input arrives.
    for (int i = 0; i < 64 && renderOne(); ++i) {
      pollfd in{0, POLLIN, 0};
      if (::poll(&in, 1, 0) > 0) break;
    }
  }
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: foundry-engine <work-dir> <file|private:factory/…>\n");
    return 64;
  }
  // The app gone (or done with this engine) closes its end of the input. Its
  // own thread, so that a long LibreOffice call cannot outlive the app.
  std::thread([] {
    pollfd in{0, 0, 0};
    for (;;)
      if (::poll(&in, 1, -1) > 0 && (in.revents & (POLLHUP | POLLERR))) {
        sleep(2);  // what was sent before closing is still being handled
        _exit(0);
      }
  }).detach();
  g_work = argv[1];
  g_file = argv[2];
  // The password, empty if none, is the first command: a command line can be
  // read by any program in /proc.
  std::vector<std::string> first;
  while (!takeCommand(first) && !g_eof) readInput(-1);
  if (first.size() > 1 && first[0] == "password") g_password = first[1];
  if (first.size() > 2 && first[0] == "password") g_filter = first[2];
  g_url = g_file.rfind("private:", 0) == 0 ? g_file : "file://" + g_work + "/" + g_file;

  // Keep the channel to the app clean of anything LibreOffice prints.
  g_out = dup(1);
  dup2(2, 1);

  if (pipe2(g_wake, O_NONBLOCK | O_CLOEXEC) != 0) return 3;
  writeProfile(g_work + "/profile");
  useAliases(g_work);
  setenv("SAL_USE_VCLPLUGIN", "svp", 1);
  const char* program = getenv("FOUNDRY_LO_PROGRAM");
  if (!program) program = "/usr/lib/libreoffice/program";
  g_program = program;
  g_office = lok_init_2(program, ("file://" + g_work + "/profile").c_str());
  if (!g_office) {
    json("{\"ev\":\"failed\",\"error\":\"LibreOffice could not be started\"}");
    return 3;
  }
  load();
  serve();
  _exit(0);
}
