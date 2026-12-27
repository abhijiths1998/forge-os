// fn-transcribe: mixed-language transcription for Forge Notes, on the
// whisper.cpp library (built next to whisper-cli in CI; see CMakeLists.txt).
//
// whisper-cli picks one language per file. In a meeting where people switch
// between Malayalam, Tamil and English, that garbles most of it. This splits
// the audio into stretches of speech (Silero VAD), detects the language of
// each stretch -- choosing only among the languages the user said are spoken
// -- and transcribes it in that language, with a model fine-tuned for it when
// there is one (IndicWhisper for Malayalam and Tamil). Models load once.
//
//   fn-transcribe --wav <16 kHz mono s16 wav> --model <multilingual model>
//                 --out <file.jsonl> [--vad <silero model>] [--langs ml,ta,en]
//                 [--lang-model ml=<path>]... [--threads N] [--no-gpu]
//
// Output: one JSON line per segment, in order:
//   {"t0": ms, "t1": ms, "lang": "ml", "p": 0.93, "text": "..."}
// Progress on stderr as "progress = N%" (the app reads it from whisper.log).
#include "ggml-backend.h"
#include "whisper.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace {

struct Args {
  std::string wav, model, vad, out;
  std::vector<std::string> langs;
  std::map<std::string, std::string> langModels;
  int threads = 4;
  bool gpu = true;
};

std::vector<std::string> Split(const std::string& s, char sep) {
  std::vector<std::string> out;
  size_t a = 0;
  while (a <= s.size()) {
    size_t b = s.find(sep, a);
    if (b == std::string::npos) b = s.size();
    if (b > a) out.push_back(s.substr(a, b - a));
    a = b + 1;
  }
  return out;
}

bool ParseArgs(int argc, char** argv, Args& a) {
  for (int i = 1; i < argc; i++) {
    std::string k = argv[i];
    auto next = [&]() -> std::string { return i + 1 < argc ? argv[++i] : ""; };
    if (k == "--wav") a.wav = next();
    else if (k == "--model") a.model = next();
    else if (k == "--vad") a.vad = next();
    else if (k == "--out") a.out = next();
    else if (k == "--langs") a.langs = Split(next(), ',');
    else if (k == "--lang-model") {
      std::string v = next();
      size_t eq = v.find('=');
      if (eq != std::string::npos) a.langModels[v.substr(0, eq)] = v.substr(eq + 1);
    } else if (k == "--threads") a.threads = std::max(1, atoi(next().c_str()));
    else if (k == "--no-gpu") a.gpu = false;
    else {
      fprintf(stderr, "fn-transcribe: unknown option %s\n", k.c_str());
      return false;
    }
  }
  return !a.wav.empty() && !a.model.empty() && !a.out.empty();
}

// 16-bit PCM mono WAV (what the engine's ffmpeg writes) to floats.
bool ReadWav(const std::string& path, std::vector<float>& out) {
  std::ifstream f(path, std::ios::binary);
  if (!f) return false;
  char riff[12];
  if (!f.read(riff, 12) || memcmp(riff, "RIFF", 4) != 0 || memcmp(riff + 8, "WAVE", 4) != 0) return false;
  uint16_t channels = 1, bits = 16;
  for (;;) {
    char id[4];
    uint32_t size;
    if (!f.read(id, 4) || !f.read(reinterpret_cast<char*>(&size), 4)) return false;
    if (memcmp(id, "fmt ", 4) == 0) {
      std::vector<char> fmt(size);
      f.read(fmt.data(), size);
      memcpy(&channels, fmt.data() + 2, 2);
      memcpy(&bits, fmt.data() + 14, 2);
    } else if (memcmp(id, "data", 4) == 0) {
      if (bits != 16 || channels < 1) return false;
      std::vector<int16_t> pcm(size / 2);
      f.read(reinterpret_cast<char*>(pcm.data()), pcm.size() * 2);
      pcm.resize(f.gcount() / 2);
      out.resize(pcm.size() / channels);
      for (size_t i = 0; i < out.size(); i++) out[i] = pcm[i * channels] / 32768.0f;
      return true;
    } else {
      f.seekg(size + (size & 1), std::ios::cur);
    }
  }
}

std::string Json(const std::string& s) {
  std::string o = "\"";
  for (unsigned char c : s) {
    if (c == '"') o += "\\\"";
    else if (c == '\\') o += "\\\\";
    else if (c == '\n') o += "\\n";
    else if (c == '\r') o += "\\r";
    else if (c == '\t') o += "\\t";
    else if (c < 0x20) {
      char b[8];
      snprintf(b, sizeof b, "\\u%04x", c);
      o += b;
    } else o += (char)c;
  }
  return o + "\"";
}

std::string Trim(const std::string& s) {
  size_t a = s.find_first_not_of(" \t\r\n"), b = s.find_last_not_of(" \t\r\n");
  return a == std::string::npos ? "" : s.substr(a, b - a + 1);
}

void Quiet(enum ggml_log_level level, const char* text, void*) {
  if (level >= GGML_LOG_LEVEL_WARN) fputs(text, stderr);
}

struct Span {
  int64_t s0, s1;  // samples
};

constexpr int kRate = WHISPER_SAMPLE_RATE;  // 16000

}  // namespace

int main(int argc, char** argv) {
  Args a;
  if (!ParseArgs(argc, argv, a)) {
    fprintf(stderr,
            "usage: fn-transcribe --wav F --model M --out F.jsonl [--vad V] [--langs ml,ta,en] "
            "[--lang-model ml=P]... [--threads N] [--no-gpu]\n");
    return 2;
  }
  whisper_log_set(Quiet, nullptr);
  // whisper.cpp is built with GGML_BACKEND_DL: the CPU and GPU backends are
  // DLLs next to this exe, loaded here (as whisper-cli does). Without this
  // there is no device at all.
  ggml_backend_load_all();

  std::vector<float> pcm;
  if (!ReadWav(a.wav, pcm)) {
    fprintf(stderr, "fn-transcribe: could not read %s (16-bit PCM WAV expected)\n", a.wav.c_str());
    return 1;
  }

  auto cparams = whisper_context_default_params();
  cparams.use_gpu = a.gpu;
  whisper_context* base = whisper_init_from_file_with_params(a.model.c_str(), cparams);
  if (!base) {
    fprintf(stderr, "fn-transcribe: could not load %s\n", a.model.c_str());
    return 1;
  }
  if (!whisper_is_multilingual(base)) {
    fprintf(stderr, "fn-transcribe: %s is English-only; a multilingual model is needed\n", a.model.c_str());
    return 1;
  }

  // The languages to choose from (none given or "auto": all of them).
  std::vector<int> allowed;
  for (auto& l : a.langs) {
    if (l == "auto") {
      allowed.clear();
      break;
    }
    int id = whisper_lang_id(l.c_str());
    if (id >= 0) allowed.push_back(id);
    else fprintf(stderr, "fn-transcribe: unknown language %s, ignored\n", l.c_str());
  }

  // Stretches of speech, at most ~28 s each (one whisper window).
  std::vector<Span> spans;
  if (!a.vad.empty()) {
    auto vp = whisper_vad_default_context_params();
    vp.n_threads = a.threads;
    vp.use_gpu = false;
    whisper_vad_context* vctx = whisper_vad_init_from_file_with_params(a.vad.c_str(), vp);
    if (vctx) {
      auto sp = whisper_vad_default_params();
      sp.min_silence_duration_ms = 400;
      sp.max_speech_duration_s = 28.0f;
      sp.speech_pad_ms = 200;
      whisper_vad_segments* segs = whisper_vad_segments_from_samples(vctx, sp, pcm.data(), (int)pcm.size());
      if (segs) {
        for (int i = 0; i < whisper_vad_segments_n_segments(segs); i++) {
          // Centiseconds.
          int64_t s0 = (int64_t)(whisper_vad_segments_get_segment_t0(segs, i) * kRate / 100);
          int64_t s1 = (int64_t)(whisper_vad_segments_get_segment_t1(segs, i) * kRate / 100);
          s0 = std::max<int64_t>(0, s0);
          s1 = std::min<int64_t>((int64_t)pcm.size(), s1);
          if (s1 > s0) spans.push_back({s0, s1});
        }
        whisper_vad_free_segments(segs);
      }
      whisper_vad_free(vctx);
    } else {
      fprintf(stderr, "fn-transcribe: VAD model did not load; using fixed windows\n");
    }
  }
  if (spans.empty()) {
    for (int64_t s = 0; s < (int64_t)pcm.size(); s += 28 * kRate)
      spans.push_back({s, std::min<int64_t>((int64_t)pcm.size(), s + 28 * kRate)});
  }
  // Join very short stretches to the next one (they are too short to tell the
  // language, and a word on its own transcribes badly).
  std::vector<Span> merged;
  for (auto& s : spans) {
    if (!merged.empty()) {
      Span& m = merged.back();
      bool shortPrev = m.s1 - m.s0 < 2 * kRate;
      bool fits = s.s1 - m.s0 <= 28 * kRate;
      bool close = s.s0 - m.s1 < kRate;
      if (shortPrev && fits && close) {
        m.s1 = s.s1;
        continue;
      }
    }
    merged.push_back(s);
  }
  spans.swap(merged);

  std::map<std::string, whisper_context*> special;  // language -> fine-tuned model, loaded when first needed
  auto modelFor = [&](const std::string& lang) -> whisper_context* {
    auto path = a.langModels.find(lang);
    if (path == a.langModels.end()) return base;
    auto it = special.find(lang);
    if (it != special.end()) return it->second ? it->second : base;
    whisper_context* c = whisper_init_from_file_with_params(path->second.c_str(), cparams);
    if (!c) fprintf(stderr, "fn-transcribe: could not load %s; using the main model for %s\n", path->second.c_str(), lang.c_str());
    special[lang] = c;
    return c ? c : base;
  };

  FILE* out = fopen(a.out.c_str(), "wb");
  if (!out) {
    fprintf(stderr, "fn-transcribe: cannot write %s\n", a.out.c_str());
    return 1;
  }

  std::vector<float> probs(whisper_lang_max_id() + 1);
  std::map<std::string, int> counts;
  int prevLang = -1, lastPct = -1;
  int64_t done = 0, total = 0;
  for (auto& s : spans) total += s.s1 - s.s0;

  for (size_t i = 0; i < spans.size(); i++) {
    const Span& s = spans[i];
    const float* samples = pcm.data() + s.s0;
    const int n = (int)(s.s1 - s.s0);

    // Language of this stretch, among the allowed ones.
    int lang = -1;
    float p = 0;
    if (whisper_pcm_to_mel(base, samples, n, a.threads) == 0 &&
        whisper_lang_auto_detect(base, 0, a.threads, probs.data()) >= 0) {
      if (allowed.empty()) {
        for (int k = 0; k < (int)probs.size(); k++)
          if (lang < 0 || probs[k] > probs[lang]) lang = k;
      } else {
        for (int k : allowed)
          if (lang < 0 || probs[k] > probs[lang]) lang = k;
      }
      float sum = 0;
      if (allowed.empty()) sum = 1;
      else
        for (int k : allowed) sum += probs[k];
      p = sum > 0 ? probs[lang] / sum : 0;
      // Unsure (short or noisy): stay with the language just spoken.
      if (prevLang >= 0 && lang != prevLang && p < 0.55f) {
        lang = prevLang;
        p = sum > 0 ? probs[lang] / sum : 0;
      }
    }
    if (lang < 0) lang = prevLang >= 0 ? prevLang : (allowed.empty() ? whisper_lang_id("en") : allowed[0]);
    prevLang = lang;
    const std::string code = whisper_lang_str(lang);

    whisper_context* ctx = modelFor(code);
    auto wp = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
    wp.beam_search.beam_size = 5;
    wp.greedy.best_of = 5;
    wp.n_threads = a.threads;
    wp.language = code.c_str();
    wp.detect_language = false;
    wp.translate = false;
    wp.no_context = true;
    wp.print_progress = false;
    wp.print_realtime = false;
    wp.print_timestamps = false;
    wp.suppress_blank = true;
    wp.suppress_nst = true;
    if (whisper_full(ctx, wp, samples, n) != 0) {
      fprintf(stderr, "fn-transcribe: failed at %.1f s\n", s.s0 / (double)kRate);
      fclose(out);
      return 1;
    }
    for (int k = 0; k < whisper_full_n_segments(ctx); k++) {
      std::string text = Trim(whisper_full_get_segment_text(ctx, k));
      if (text.empty()) continue;
      // Segment times are in 10 ms units, relative to this stretch.
      int64_t t0 = s.s0 * 1000 / kRate + whisper_full_get_segment_t0(ctx, k) * 10;
      int64_t t1 = s.s0 * 1000 / kRate + whisper_full_get_segment_t1(ctx, k) * 10;
      t1 = std::min<int64_t>(t1, s.s1 * 1000 / kRate);
      fprintf(out, "{\"t0\":%lld,\"t1\":%lld,\"lang\":%s,\"p\":%.2f,\"text\":%s}\n", (long long)t0,
              (long long)std::max(t0, t1), Json(code).c_str(), p, Json(text).c_str());
      counts[code]++;
    }
    fflush(out);

    done += n;
    int pct = total > 0 ? (int)(done * 100 / total) : 100;
    if (pct != lastPct) {
      fprintf(stderr, "progress = %d%%\n", pct);
      lastPct = pct;
    }
  }
  fclose(out);

  fprintf(stderr, "fn-transcribe: %zu stretches;", spans.size());
  for (auto& [l, c] : counts) fprintf(stderr, " %s=%d", l.c_str(), c);
  fprintf(stderr, "\n");

  for (auto& [l, c] : special)
    if (c) whisper_free(c);
  whisper_free(base);
  return 0;
}
