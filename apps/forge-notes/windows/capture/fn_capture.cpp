// fn-capture: the Windows recorder behind Forge Notes (started by
// forge-notes-rec.exe, one run per recording segment).
//
// It records what the speakers play (WASAPI loopback), mixes in the default
// microphone if asked, and pipes it as raw float PCM into an ffmpeg it starts.
// For a screen recording that same ffmpeg also captures the screen, so picture
// and sound share one clock. A heartbeat thread rewrites the "alive" file
// every 100 ms with the current loudness (0..1), which the app shows as the
// level meter, until this process exits; "alive" is then removed. It stops
// when the "stop" file appears: ffmpeg gets end-of-input and finishes its file.
//
//   fn-capture.exe <spec-file>
//
// The spec file is UTF-8 key=value lines: alive, stop, log (paths), mic (0/1),
// cmd (the ffmpeg command line, with {fmt} {rate} {ch} filled in here from the
// device's format).
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <audioclient.h>
#include <ks.h>
#include <ksmedia.h>
#include <mmdeviceapi.h>
#include <mmreg.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <deque>
#include <fstream>
#include <map>
#include <string>
#include <vector>

namespace {

std::wstring Widen(const std::string& s) {
  if (s.empty()) return {};
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
  std::wstring w(n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), n);
  return w;
}

HANDLE g_log = INVALID_HANDLE_VALUE;
std::wstring g_alive, g_stop;
HANDLE g_mainThread = nullptr;
std::atomic<float> g_peak{0};
std::atomic<bool> g_stopRequested{false}, g_quit{false};
std::atomic<ULONGLONG> g_progress{0};  // last time the main loop got round

void Log(const std::string& s) {
  if (g_log == INVALID_HANDLE_VALUE) return;
  std::string line = "fn-capture: " + s + "\r\n";
  DWORD n;
  WriteFile(g_log, line.data(), (DWORD)line.size(), &n, nullptr);
}

void LogHr(const char* what, HRESULT hr) {
  char buf[200];
  snprintf(buf, sizeof buf, "%s (error 0x%08lx)", what, (unsigned long)hr);
  Log(buf);
}

void Replace(std::wstring& s, const std::wstring& from, const std::wstring& to) {
  for (size_t at = s.find(from); at != std::wstring::npos; at = s.find(from, at + to.size()))
    s.replace(at, from.size(), to);
}

bool Exists(const std::wstring& path) { return GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES; }

void WriteAlive(float level) {
  HANDLE f = CreateFileW(g_alive.c_str(), GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                         nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (f == INVALID_HANDLE_VALUE) return;
  char buf[32];
  int n = snprintf(buf, sizeof buf, "%.3f\n", level);
  DWORD w;
  WriteFile(f, buf, n, &w, nullptr);
  CloseHandle(f);
}

// Runs until the process is done: the app and engine see "alive" stay fresh
// while ffmpeg finishes its file, and a write to a stuck ffmpeg can't keep the
// stop request from being noticed.
DWORD WINAPI Heartbeat(void*) {
  while (!g_quit) {
    WriteAlive(g_peak.exchange(0));
    if (!g_stopRequested && Exists(g_stop)) g_stopRequested = true;
    if (g_stopRequested && GetTickCount64() - g_progress > 3000 && g_mainThread)
      CancelSynchronousIo(g_mainThread);  // unblock a WriteFile to a stalled ffmpeg
    Sleep(100);
  }
  return 0;
}

struct Child {
  HANDLE proc = nullptr;
  HANDLE in = nullptr;  // our end of its stdin
  bool Running() const { return proc && WaitForSingleObject(proc, 0) == WAIT_TIMEOUT; }
};

// Starts a command line with stdin from a pipe and stdout/stderr to the log.
bool Spawn(const std::wstring& cmdline, Child& c) {
  SECURITY_ATTRIBUTES sa{sizeof sa, nullptr, TRUE};
  HANDLE rd, wr;
  if (!CreatePipe(&rd, &wr, &sa, 1 << 20)) return false;
  SetHandleInformation(wr, HANDLE_FLAG_INHERIT, 0);
  STARTUPINFOW si{};
  si.cb = sizeof si;
  si.dwFlags = STARTF_USESTDHANDLES;
  si.hStdInput = rd;
  si.hStdOutput = g_log;
  si.hStdError = g_log;
  PROCESS_INFORMATION pi{};
  std::vector<wchar_t> buf(cmdline.begin(), cmdline.end());
  buf.push_back(L'\0');
  BOOL ok = CreateProcessW(nullptr, buf.data(), nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi);
  CloseHandle(rd);
  if (!ok) {
    CloseHandle(wr);
    return false;
  }
  CloseHandle(pi.hThread);
  c.proc = pi.hProcess;
  c.in = wr;
  return true;
}

// End of input, then wait for ffmpeg to finish the file.
void Finish(Child& c) {
  if (!c.proc) return;
  if (c.in) CloseHandle(c.in), c.in = nullptr;
  if (WaitForSingleObject(c.proc, 20000) == WAIT_TIMEOUT) {
    Log("ffmpeg did not finish in time; stopping it");
    TerminateProcess(c.proc, 1);
  }
  CloseHandle(c.proc);
  c.proc = nullptr;
}

enum class Fmt { F32, S16, S32 };

bool FormatOf(const WAVEFORMATEX* wf, Fmt& f) {
  WORD tag = wf->wFormatTag;
  if (tag == WAVE_FORMAT_EXTENSIBLE) {
    GUID sub = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(wf)->SubFormat;
    if (IsEqualGUID(sub, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT)) tag = WAVE_FORMAT_IEEE_FLOAT;
    else if (IsEqualGUID(sub, KSDATAFORMAT_SUBTYPE_PCM)) tag = WAVE_FORMAT_PCM;
  }
  if (tag == WAVE_FORMAT_IEEE_FLOAT && wf->wBitsPerSample == 32) return f = Fmt::F32, true;
  if (tag == WAVE_FORMAT_PCM && wf->wBitsPerSample == 16) return f = Fmt::S16, true;
  if (tag == WAVE_FORMAT_PCM && wf->wBitsPerSample == 32) return f = Fmt::S32, true;
  return false;
}

// Device samples to float.
void ToFloat(const BYTE* data, size_t samples, Fmt f, std::vector<float>& out) {
  out.resize(samples);
  for (size_t i = 0; i < samples; i++) {
    switch (f) {
      case Fmt::F32: out[i] = reinterpret_cast<const float*>(data)[i]; break;
      case Fmt::S16: out[i] = reinterpret_cast<const int16_t*>(data)[i] / 32768.0f; break;
      case Fmt::S32: out[i] = (float)(reinterpret_cast<const int32_t*>(data)[i] / 2147483648.0); break;
    }
  }
}

template <class T>
void Release(T*& p) {
  if (p) p->Release();
  p = nullptr;
}

int Run(const std::map<std::string, std::string>& spec) {
  auto get = [&](const char* k) {
    auto it = spec.find(k);
    return it == spec.end() ? std::wstring() : Widen(it->second);
  };
  std::wstring cmd = get("cmd");
  const bool wantMic = get("mic") == L"1";
  if (cmd.empty() || g_stop.empty() || g_alive.empty()) {
    Log("the spec has no cmd, stop or alive");
    return 2;
  }

  HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(hr)) return LogHr("COM did not start", hr), 2;

  IMMDeviceEnumerator* en = nullptr;
  IMMDevice* outDev = nullptr;
  IAudioClient* loop = nullptr;
  IAudioClient* keep = nullptr;  // plays silence, so loopback never stalls
  IAudioClient* mic = nullptr;
  IAudioCaptureClient* loopCap = nullptr;
  IAudioCaptureClient* micCap = nullptr;
  IAudioRenderClient* keepRen = nullptr;
  WAVEFORMATEX* wf = nullptr;
  HANDLE beat = nullptr;
  int code = 0;
  Child ff;
  Fmt fmt = Fmt::F32;
  UINT32 keepFrames = 0;
  std::deque<float> micBuf;
  std::vector<float> a, b;
  size_t micCap_ = 0;

  const REFERENCE_TIME second = 10000000;
  hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator), (void**)&en);
  if (FAILED(hr)) { LogHr("could not list sound devices", hr); code = 2; goto done; }
  hr = en->GetDefaultAudioEndpoint(eRender, eConsole, &outDev);
  if (FAILED(hr)) { LogHr("no speakers or headphones found", hr); code = 2; goto done; }
  hr = outDev->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, (void**)&loop);
  if (FAILED(hr)) { LogHr("could not open the speakers", hr); code = 2; goto done; }
  hr = loop->GetMixFormat(&wf);
  if (FAILED(hr) || !FormatOf(wf, fmt)) { Log("the speakers use a sound format this can't read"); code = 2; goto done; }
  hr = loop->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK, second, 0, wf, nullptr);
  if (FAILED(hr)) { LogHr("could not record the speakers", hr); code = 2; goto done; }
  hr = loop->GetService(__uuidof(IAudioCaptureClient), (void**)&loopCap);
  if (FAILED(hr)) { LogHr("could not record the speakers", hr); code = 2; goto done; }

  // Without anything playing, loopback delivers nothing and the recording
  // would skip the quiet parts; a silent stream keeps the clock running.
  if (SUCCEEDED(outDev->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, (void**)&keep)) &&
      SUCCEEDED(keep->Initialize(AUDCLNT_SHAREMODE_SHARED, 0, second, 0, wf, nullptr)) &&
      SUCCEEDED(keep->GetBufferSize(&keepFrames)) &&
      SUCCEEDED(keep->GetService(__uuidof(IAudioRenderClient), (void**)&keepRen))) {
    BYTE* d;
    if (SUCCEEDED(keepRen->GetBuffer(keepFrames, &d))) keepRen->ReleaseBuffer(keepFrames, AUDCLNT_BUFFERFLAGS_SILENT);
    keep->Start();
  } else {
    Log("could not start the silent stream; quiet parts may be shortened");
    Release(keepRen);
    Release(keep);
  }

  if (wantMic) {
    IMMDevice* inDev = nullptr;
    // The microphone, converted to the speakers' format so they can be mixed.
    if (SUCCEEDED(en->GetDefaultAudioEndpoint(eCapture, eConsole, &inDev)) &&
        SUCCEEDED(inDev->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, (void**)&mic)) &&
        SUCCEEDED(mic->Initialize(AUDCLNT_SHAREMODE_SHARED,
                                  AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY, second, 0,
                                  wf, nullptr)) &&
        SUCCEEDED(mic->GetService(__uuidof(IAudioCaptureClient), (void**)&micCap))) {
      // started together with the speakers, below
    } else {
      Log("no microphone available; recording without it");
      Release(micCap);
      Release(mic);
    }
    Release(inDev);
  }

  Replace(cmd, L"{fmt}", L"f32le");  // always sent as float, after mixing
  Replace(cmd, L"{rate}", std::to_wstring(wf->nSamplesPerSec));
  Replace(cmd, L"{ch}", std::to_wstring(wf->nChannels));
  if (!Spawn(cmd, ff)) { Log("could not start ffmpeg"); code = 2; goto done; }
  hr = loop->Start();
  if (FAILED(hr)) { LogHr("could not start recording the speakers", hr); code = 2; goto done; }
  if (mic) mic->Start();
  // The two devices' clocks drift apart; the microphone never lags more than this.
  micCap_ = (size_t)wf->nSamplesPerSec * wf->nChannels / 5;

  // Keep the PC awake while recording a long class.
  SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED);
  g_progress = GetTickCount64();
  beat = CreateThread(nullptr, 0, Heartbeat, nullptr, 0, nullptr);

  while (!g_stopRequested) {
    Sleep(10);
    g_progress = GetTickCount64();
    if (keep) {
      UINT32 pad = 0;
      if (SUCCEEDED(keep->GetCurrentPadding(&pad)) && keepFrames > pad) {
        BYTE* d;
        if (SUCCEEDED(keepRen->GetBuffer(keepFrames - pad, &d))) keepRen->ReleaseBuffer(keepFrames - pad, AUDCLNT_BUFFERFLAGS_SILENT);
      }
    }
    if (micCap) {
      UINT32 n;
      while (micCap->GetNextPacketSize(&n) == S_OK && n > 0) {
        BYTE* d;
        UINT32 frames;
        DWORD flags;
        if (FAILED(micCap->GetBuffer(&d, &frames, &flags, nullptr, nullptr))) break;
        size_t samples = (size_t)frames * wf->nChannels;
        if (flags & AUDCLNT_BUFFERFLAGS_SILENT) b.assign(samples, 0.0f);
        else ToFloat(d, samples, fmt, b);
        micCap->ReleaseBuffer(frames);
        micBuf.insert(micBuf.end(), b.begin(), b.end());
      }
      while (micBuf.size() > micCap_) micBuf.pop_front();
    }
    UINT32 n = 0;
    bool broken = false;
    while ((hr = loopCap->GetNextPacketSize(&n)) == S_OK && n > 0) {
      BYTE* d;
      UINT32 frames;
      DWORD flags;
      hr = loopCap->GetBuffer(&d, &frames, &flags, nullptr, nullptr);
      if (FAILED(hr)) break;
      size_t samples = (size_t)frames * wf->nChannels;
      if (flags & AUDCLNT_BUFFERFLAGS_SILENT) a.assign(samples, 0.0f);
      else ToFloat(d, samples, fmt, a);
      loopCap->ReleaseBuffer(frames);
      float peak = 0;
      for (float& s : a) {
        if (!micBuf.empty()) {
          s += micBuf.front();
          micBuf.pop_front();
        }
        s = s > 1.0f ? 1.0f : (s < -1.0f ? -1.0f : s);
        peak = std::max(peak, std::fabs(s));
      }
      if (peak > g_peak) g_peak = peak;
      DWORD w;
      if (!WriteFile(ff.in, a.data(), (DWORD)(a.size() * sizeof(float)), &w, nullptr)) {
        broken = !g_stopRequested;  // cancelled on purpose when stopping
        break;
      }
    }
    if (hr == AUDCLNT_E_DEVICE_INVALIDATED) {
      // Headphones plugged in or out: keep what was recorded (the app finishes it).
      Log("the speakers changed (headphones?), so the recording stopped");
      code = 4;
      break;
    }
    if (FAILED(hr)) { LogHr("recording the speakers failed", hr); code = 4; break; }
    if (broken || !ff.Running()) { Log("ffmpeg stopped unexpectedly"); code = 3; break; }
  }

done:
  if (loop) loop->Stop();
  if (mic) mic->Stop();
  if (keep) keep->Stop();
  Finish(ff);
  SetThreadExecutionState(ES_CONTINUOUS);
  if (beat) {
    g_quit = true;
    WaitForSingleObject(beat, 2000);
    CloseHandle(beat);
  }
  Release(loopCap);
  Release(micCap);
  Release(keepRen);
  Release(loop);
  Release(mic);
  Release(keep);
  Release(outDev);
  Release(en);
  if (wf) CoTaskMemFree(wf);
  CoUninitialize();
  return code;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: fn-capture <spec-file>\n");
    return 1;
  }
  std::map<std::string, std::string> spec;
  {
    std::ifstream in(argv[1], std::ios::binary);
    std::string line;
    while (std::getline(in, line)) {
      if (!line.empty() && line.back() == '\r') line.pop_back();
      size_t eq = line.find('=');
      if (eq != std::string::npos) spec[line.substr(0, eq)] = line.substr(eq + 1);
    }
  }
  g_alive = Widen(spec["alive"]);
  g_stop = Widen(spec["stop"]);
  DuplicateHandle(GetCurrentProcess(), GetCurrentThread(), GetCurrentProcess(), &g_mainThread, 0, FALSE,
                  DUPLICATE_SAME_ACCESS);
  SECURITY_ATTRIBUTES sa{sizeof sa, nullptr, TRUE};  // ffmpeg writes to it too
  const std::wstring log = Widen(spec["log"]);
  if (!log.empty())
    g_log = CreateFileW(log.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, &sa,
                        OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  int code = Run(spec);
  if (!g_alive.empty()) DeleteFileW(g_alive.c_str());
  if (g_log != INVALID_HANDLE_VALUE) CloseHandle(g_log);
  return code;
}
