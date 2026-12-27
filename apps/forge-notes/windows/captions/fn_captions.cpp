// fn-captions: reads Microsoft Teams' live captions, with who said what, for
// Forge Notes (started by forge-notes-rec.exe next to fn-capture for the
// whole recording, pauses included; the engine drops what was said while
// paused).
//
// Teams (new Teams is a WebView2 app) shows its captions panel to UI
// Automation like any other window content. This polls that panel twice a
// second and appends each caption to a JSON-lines file:
//
//   {"id":"<entry>","t":<first seen, ms since 1970>,"u":<last change>,"speaker":"…","text":"…"}
//
// A caption is written again each time Teams revises it (it refines the words
// as the person keeps talking); the last line with an id is the final one.
// The engine (lib/engine.dart, captions) turns the file into the transcript.
//
//   fn-captions.exe <spec-file>     spec: out, stop, log (paths), key=value UTF-8
//   fn-captions.exe --dump <file>   the Teams windows' UI tree, to see how the
//                                   captions panel is laid out (for fixing this
//                                   after a Teams update)
//
// The panel is found by name: the element whose name or automation id says
// "caption" and that holds the most text. Each entry under it is the speaker's
// name followed by what they said; an entry with only text continues the
// previous speaker.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <oleauto.h>
#include <tlhelp32.h>
#include <uiautomation.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstdio>
#include <cwctype>
#include <fstream>
#include <map>
#include <set>
#include <string>
#include <vector>

using Microsoft::WRL::ComPtr;

namespace {

std::wstring Widen(const std::string& s) {
  if (s.empty()) return {};
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), n);
  return w;
}

std::string Narrow(const std::wstring& w) {
  if (w.empty()) return {};
  int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), nullptr, 0, nullptr, nullptr);
  std::string s(n, '\0');
  WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), s.data(), n, nullptr, nullptr);
  return s;
}

std::string Json(const std::wstring& w) {
  std::string out = "\"";
  for (unsigned char c : Narrow(w)) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (c < 0x20) {
          char b[8];
          snprintf(b, sizeof b, "\\u%04x", c);
          out += b;
        } else {
          out += (char)c;
        }
    }
  }
  return out + "\"";
}

std::wstring Trim(const std::wstring& s) {
  size_t a = 0, b = s.size();
  while (a < b && iswspace(s[a])) a++;
  while (b > a && iswspace(s[b - 1])) b--;
  return s.substr(a, b - a);
}

std::wstring Lower(std::wstring s) {
  for (auto& c : s) c = (wchar_t)towlower(c);
  return s;
}

long long NowMs() {
  FILETIME ft;
  GetSystemTimeAsFileTime(&ft);
  ULARGE_INTEGER u;
  u.LowPart = ft.dwLowDateTime;
  u.HighPart = ft.dwHighDateTime;
  return (long long)((u.QuadPart - 116444736000000000ULL) / 10000ULL);
}

HANDLE g_log = INVALID_HANDLE_VALUE;

void Log(const std::string& s) {
  if (g_log == INVALID_HANDLE_VALUE) return;
  std::string line = "fn-captions: " + s + "\r\n";
  DWORD n;
  WriteFile(g_log, line.data(), (DWORD)line.size(), &n, nullptr);
}

bool Exists(const std::wstring& path) { return !path.empty() && GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES; }

std::set<DWORD> TeamsPids() {
  std::set<DWORD> out;
  HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return out;
  PROCESSENTRY32W pe{sizeof pe};
  for (BOOL ok = Process32FirstW(snap, &pe); ok; ok = Process32NextW(snap, &pe)) {
    // ms-teams.exe: new Teams; Teams.exe: classic Teams.
    if (_wcsicmp(pe.szExeFile, L"ms-teams.exe") == 0 || _wcsicmp(pe.szExeFile, L"Teams.exe") == 0)
      out.insert(pe.th32ProcessID);
  }
  CloseHandle(snap);
  return out;
}

// ---------------- UI Automation ----------------

ComPtr<IUIAutomation> g_uia;
ComPtr<IUIAutomationTreeWalker> g_walker;

std::wstring Bstr(BSTR b) {
  std::wstring s = b ? std::wstring(b, SysStringLen(b)) : std::wstring();
  if (b) SysFreeString(b);
  return s;
}

struct Info {
  CONTROLTYPEID type = 0;
  std::wstring name, id, cls;
};

bool Get(IUIAutomationElement* e, Info& i) {
  BSTR b = nullptr;
  if (FAILED(e->get_CurrentControlType(&i.type))) return false;
  if (SUCCEEDED(e->get_CurrentName(&b))) i.name = Bstr(b);
  b = nullptr;
  if (SUCCEEDED(e->get_CurrentAutomationId(&b))) i.id = Bstr(b);
  b = nullptr;
  if (SUCCEEDED(e->get_CurrentClassName(&b))) i.cls = Bstr(b);
  return true;
}

std::vector<ComPtr<IUIAutomationElement>> Children(IUIAutomationElement* e) {
  std::vector<ComPtr<IUIAutomationElement>> out;
  ComPtr<IUIAutomationElement> c;
  if (FAILED(g_walker->GetFirstChildElement(e, &c))) return out;
  while (c && out.size() < 5000) {
    out.push_back(c);
    ComPtr<IUIAutomationElement> next;
    if (FAILED(g_walker->GetNextSiblingElement(c.Get(), &next))) break;
    c = next;
  }
  return out;
}

std::vector<ComPtr<IUIAutomationElement>> TeamsWindows() {
  std::vector<ComPtr<IUIAutomationElement>> out;
  auto pids = TeamsPids();
  if (pids.empty()) return out;
  ComPtr<IUIAutomationElement> root;
  if (FAILED(g_uia->GetRootElement(&root))) return out;
  for (auto& w : Children(root.Get())) {
    int pid = 0;
    if (SUCCEEDED(w->get_CurrentProcessId(&pid)) && pids.count((DWORD)pid)) out.push_back(w);
  }
  return out;
}

const wchar_t* TypeName(CONTROLTYPEID t) {
  switch (t) {
    case UIA_ButtonControlTypeId: return L"Button";
    case UIA_TextControlTypeId: return L"Text";
    case UIA_GroupControlTypeId: return L"Group";
    case UIA_ListControlTypeId: return L"List";
    case UIA_ListItemControlTypeId: return L"ListItem";
    case UIA_PaneControlTypeId: return L"Pane";
    case UIA_DocumentControlTypeId: return L"Document";
    case UIA_CustomControlTypeId: return L"Custom";
    case UIA_ImageControlTypeId: return L"Image";
    case UIA_MenuItemControlTypeId: return L"MenuItem";
    case UIA_WindowControlTypeId: return L"Window";
    case UIA_DataItemControlTypeId: return L"DataItem";
    case UIA_HyperlinkControlTypeId: return L"Hyperlink";
    case UIA_ToolBarControlTypeId: return L"ToolBar";
    case UIA_CheckBoxControlTypeId: return L"CheckBox";
    default: return L"Other";
  }
}

// Texts in reading order: Text elements without Text inside them.
void Texts(IUIAutomationElement* e, std::vector<std::wstring>& out, int depth = 0) {
  if (depth > 40 || out.size() > 2000) return;
  Info i;
  if (!Get(e, i)) return;
  size_t before = out.size();
  for (auto& c : Children(e)) Texts(c.Get(), out, depth + 1);
  if (i.type == UIA_TextControlTypeId && out.size() == before) {
    std::wstring t = Trim(i.name);
    if (!t.empty()) out.push_back(t);
  }
}

bool LooksLikeCaptions(const Info& i) {
  if (Lower(i.name + L" " + i.id).find(L"caption") == std::wstring::npos) return false;
  // The "Turn on live captions" button and menu entries also say "caption".
  switch (i.type) {
    case UIA_ButtonControlTypeId:
    case UIA_MenuItemControlTypeId:
    case UIA_CheckBoxControlTypeId:
    case UIA_HyperlinkControlTypeId:
    case UIA_TextControlTypeId:
    case UIA_ImageControlTypeId:
      return false;
  }
  return true;
}

// Visits a window's elements, depth first (capped: Teams has thousands).
template <class F>
void Walk(IUIAutomationElement* root, F visit) {
  struct Item {
    ComPtr<IUIAutomationElement> e;
    int depth;
  };
  std::vector<Item> stack{{root, 0}};
  int n = 0;
  while (!stack.empty() && n++ < 40000) {
    Item it = stack.back();
    stack.pop_back();
    Info i;
    if (!Get(it.e.Get(), i)) continue;
    visit(it.e.Get(), i, it.depth);
    if (it.depth >= 90) continue;
    auto kids = Children(it.e.Get());
    for (auto k = kids.rbegin(); k != kids.rend(); ++k) stack.push_back({*k, it.depth + 1});
  }
}

ComPtr<IUIAutomationElement> FindPanel() {
  ComPtr<IUIAutomationElement> best;
  size_t bestTexts = 0;
  for (auto& w : TeamsWindows()) {
    Walk(w.Get(), [&](IUIAutomationElement* e, const Info& i, int) {
      if (!LooksLikeCaptions(i)) return;
      std::vector<std::wstring> t;
      Texts(e, t);
      if (t.size() > bestTexts) {
        bestTexts = t.size();
        best = e;
      }
    });
  }
  return best;
}

std::wstring RuntimeId(IUIAutomationElement* e) {
  SAFEARRAY* sa = nullptr;
  std::wstring out;
  if (FAILED(e->GetRuntimeId(&sa)) || !sa) return out;
  LONG lo = 0, hi = -1;
  SafeArrayGetLBound(sa, 1, &lo);
  SafeArrayGetUBound(sa, 1, &hi);
  for (LONG k = lo; k <= hi; k++) {
    int v = 0;
    SafeArrayGetElement(sa, &k, &v);
    out += std::to_wstring(v) + L".";
  }
  SafeArrayDestroy(sa);
  return out;
}

struct Caption {
  std::wstring speaker, text;
  long long first = 0;
};

// The caption list under the panel: the element with the most children that
// each look like a caption (a name and some text: two texts or more). Teams
// wraps its list a few levels down beside other parts of the panel, so the
// first branch isn't it. On a tie the outer one wins: with one caption
// showing, its wrapper reads the same as the list, while inside the caption
// there is nothing caption-like.
ComPtr<IUIAutomationElement> FindList(IUIAutomationElement* panel) {
  struct Item {
    ComPtr<IUIAutomationElement> e;
    int depth;
  };
  ComPtr<IUIAutomationElement> best = panel;
  int bestScore = -1, visited = 0;
  std::vector<Item> queue{{panel, 0}};
  for (size_t q = 0; q < queue.size() && visited < 300; q++, visited++) {
    Item it = queue[q];
    auto kids = Children(it.e.Get());
    int score = 0;
    for (auto& k : kids) {
      std::vector<std::wstring> t;
      Texts(k.Get(), t);
      t.erase(std::unique(t.begin(), t.end()), t.end());
      if (t.size() >= 2) score++;
    }
    if (score > bestScore) {
      bestScore = score;
      best = it.e;
    }
    if (it.depth < 10)
      for (auto& k : kids) queue.push_back({k, it.depth + 1});
  }
  return best;
}

// Texts of one caption, as name then words. If it still holds several
// captions (name, text, name, text...: a list read as one), it is cut at the
// names, which are the short texts that come back more than once.
std::vector<std::pair<std::wstring, std::wstring>> SplitCaption(const std::vector<std::wstring>& t) {
  std::vector<std::pair<std::wstring, std::wstring>> out;
  if (t.empty()) return out;
  std::map<std::wstring, int> seen;
  for (auto& s : t) seen[s]++;
  auto isName = [&](size_t k) { return k + 1 < t.size() && t[k].size() <= 40 && seen[t[k]] >= 2; };
  const bool several = t.size() >= 4 && isName(0);
  if (!several) {
    std::wstring text;
    for (size_t n = 1; n < t.size(); n++) text += (n > 1 ? L" " : L"") + t[n];
    out.push_back(t.size() == 1 ? std::make_pair(std::wstring(), t[0]) : std::make_pair(t[0], text));
    return out;
  }
  for (size_t k = 0; k < t.size(); k++) {
    if (isName(k)) {
      out.push_back({t[k], L""});
    } else if (!out.empty()) {
      out.back().second += (out.back().second.empty() ? L"" : L" ") + t[k];
    }
  }
  out.erase(std::remove_if(out.begin(), out.end(), [](auto& p) { return p.second.empty(); }), out.end());
  return out;
}

bool ReadPanel(IUIAutomationElement* panel, std::vector<std::pair<std::wstring, Caption>>& out) {
  Info i;
  if (!Get(panel, i)) return false;  // gone (captions turned off, call ended)
  ComPtr<IUIAutomationElement> list = FindList(panel);
  std::wstring speaker;
  for (auto& k : Children(list.Get())) {
    std::vector<std::wstring> t;
    Texts(k.Get(), t);
    // An avatar's label and the name next to it say the same thing.
    t.erase(std::unique(t.begin(), t.end()), t.end());
    const std::wstring id = RuntimeId(k.Get());
    auto parts = SplitCaption(t);
    for (size_t n = 0; n < parts.size(); n++) {
      Caption c;
      if (!parts[n].first.empty()) speaker = parts[n].first;
      c.speaker = speaker;
      c.text = parts[n].second;
      // Several captions in one element: an id each from who and how it
      // starts (positions shift as old ones scroll away; the start of a
      // caption stays while it grows).
      std::wstring key = id;
      if (parts.size() > 1) {
        size_t cut = 0;
        for (int words = 0; words < 6 && cut != std::wstring::npos; words++) cut = c.text.find(L' ', cut + 1);
        key += L"#" + c.speaker + L"|" + c.text.substr(0, cut);
      }
      out.push_back({key, c});
    }
  }
  return true;
}

int Dump(const std::wstring& file) {
  std::ofstream out(file, std::ios::binary);
  if (!out) return 1;
  auto wins = TeamsWindows();
  out << "Teams windows: " << wins.size() << "\n";
  for (auto& w : wins) {
    Walk(w.Get(), [&](IUIAutomationElement* e, const Info& i, int depth) {
      out << std::string(depth * 2, ' ') << Narrow(std::wstring(L"[") + TypeName(i.type) + L"] name='" + i.name +
                                                   L"' id='" + i.id + L"' class='" + i.cls + L"'")
          << (LooksLikeCaptions(i) ? "   <-- caption?" : "") << "\n";
    });
  }
  auto panel = FindPanel();
  out << "\ncaptions panel: " << (panel ? "found" : "not found") << "\n";
  if (panel) {
    std::vector<std::pair<std::wstring, Caption>> caps;
    ReadPanel(panel.Get(), caps);
    for (auto& [id, c] : caps) out << Narrow(L"  " + c.speaker + L": " + c.text) << "\n";
  }
  printf("%s\n", panel ? "captions panel found" : "captions panel not found");
  return 0;
}

int Run(const std::map<std::string, std::string>& spec) {
  auto get = [&](const char* k) {
    auto it = spec.find(k);
    return it == spec.end() ? std::wstring() : Widen(it->second);
  };
  const std::wstring outPath = get("out"), stop = get("stop");
  if (outPath.empty()) return 1;
  HANDLE out = CreateFileW(outPath.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (out == INVALID_HANDLE_VALUE) return 1;

  std::map<std::wstring, Caption> seen;  // by entry id
  ComPtr<IUIAutomationElement> panel;
  ULONGLONG nextSearch = 0;
  bool announced = false;
  // A panel just found already shows what was said before the recording:
  // skip those captions, except the last one (it may still be going on).
  bool baseline = false;
  while (!Exists(stop)) {
    const ULONGLONG tick = GetTickCount64();
    if (!panel && tick >= nextSearch) {
      panel = FindPanel();
      nextSearch = tick + 3000;
      if (panel) {
        Log("reading Teams live captions");
        announced = false;
        baseline = true;
      } else if (!announced) {
        Log("no Teams captions panel yet (turn on live captions in the meeting to get speaker names)");
        announced = true;
      }
    }
    if (panel) {
      std::vector<std::pair<std::wstring, Caption>> caps;
      if (!ReadPanel(panel.Get(), caps)) {
        Log("Teams captions panel closed; looking for it again");
        panel.Reset();
        announced = true;
      }
      const long long now = NowMs();
      if (baseline && panel) {
        for (size_t k = 0; k + 1 < caps.size(); k++) seen[caps[k].first] = caps[k].second;
        baseline = false;
      }
      for (auto& [id, c] : caps) {
        if (id.empty()) continue;
        auto it = seen.find(id);
        if (it != seen.end() && it->second.text == c.text && it->second.speaker == c.speaker) continue;
        c.first = it == seen.end() ? now : it->second.first;
        seen[id] = c;
        std::string line = "{\"id\":" + Json(id) + ",\"t\":" + std::to_string(c.first) + ",\"u\":" + std::to_string(now) +
                           ",\"speaker\":" + Json(c.speaker) + ",\"text\":" + Json(c.text) + "}\n";
        DWORD n;
        WriteFile(out, line.data(), (DWORD)line.size(), &n, nullptr);
      }
    }
    Sleep(500);
  }
  CloseHandle(out);
  return 0;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: fn-captions <spec-file> | --dump <file>\n");
    return 1;
  }
  if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED)) ||
      FAILED(CoCreateInstance(__uuidof(CUIAutomation), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&g_uia))) ||
      FAILED(g_uia->get_RawViewWalker(&g_walker))) {
    fprintf(stderr, "fn-captions: UI Automation is not available\n");
    return 1;
  }
  int code;
  if (wcscmp(argv[1], L"--dump") == 0) {
    code = argc < 3 ? 1 : Dump(argv[2]);
  } else {
    std::map<std::string, std::string> spec;
    std::ifstream in(argv[1], std::ios::binary);
    std::string line;
    while (std::getline(in, line)) {
      if (!line.empty() && line.back() == '\r') line.pop_back();
      size_t eq = line.find('=');
      if (eq != std::string::npos) spec[line.substr(0, eq)] = line.substr(eq + 1);
    }
    const std::wstring log = Widen(spec["log"]);
    if (!log.empty())
      g_log = CreateFileW(log.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                          OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    code = Run(spec);
    if (g_log != INVALID_HANDLE_VALUE) CloseHandle(g_log);
  }
  g_walker.Reset();
  g_uia.Reset();
  CoUninitialize();
  return code;
}
