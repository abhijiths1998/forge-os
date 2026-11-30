// Mixed-language transcripts (Windows): people switching between Malayalam,
// Tamil, English and so on in one recording.
//
// fn-transcribe (windows/transcribe) detects the language of each stretch of
// speech, choosing only among the languages the user said are spoken, and
// transcribes it with the best model it has for that language. It writes
// JSON lines {t0, t1 (ms), lang, p, text}. Here they become the recording's
// transcript.jsonl/.srt/.txt; with Teams captions from the same call, each
// line also gets the speaker's name (Teams' words may be poor in Malayalam,
// but it always knows who is talking).
import 'dart:convert';

import 'captions.dart';

/// Where the fine-tuned models are published (forge-notes-models.yml makes
/// them from AI4Bharat's IndicWhisper, MIT licensed).
const modelRelease = 'https://github.com/abhijiths1998/forge-os/releases/download/forge-notes-models';

class LangModel {
  const LangModel(this.file, this.label, this.mb);
  final String file;
  final String label;
  final int mb;
  String get url => '$modelRelease/$file';
}

/// Languages with a better model than the multilingual one.
const langModels = {
  'ml': LangModel('ggml-indicwhisper-medium-ml-q5_0.bin', 'IndicWhisper Malayalam', 540),
  'ta': LangModel('ggml-indicwhisper-medium-ta-q5_0.bin', 'IndicWhisper Tamil', 540),
};

/// "ml,ta,en" -> [ml, ta, en]; empty -> [en].
List<String> parseLangs(String? s) {
  final l = (s ?? '').split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList();
  return l.isEmpty ? ['en'] : l;
}

/// Needs fn-transcribe rather than whisper-cli: more than one language, or
/// one with its own model.
bool needsMultilang(List<String> langs) => langs.length > 1 || langs.any(langModels.containsKey);

class TSeg {
  TSeg(this.start, this.end, this.lang, this.text, [this.speaker]);
  final Duration start, end;
  final String lang;
  final String text;
  String? speaker;

  Map<String, Object?> toJson() => {
        't0': start.inMilliseconds,
        't1': end.inMilliseconds,
        'lang': lang,
        'text': text,
        if (speaker != null) 'speaker': speaker,
      };
}

List<TSeg> parseSegments(String jsonl) {
  final out = <TSeg>[];
  for (final line in const LineSplitter().convert(jsonl)) {
    try {
      final m = jsonDecode(line);
      if (m is! Map || m['t0'] is! int || m['text'] is! String) continue;
      final text = (m['text'] as String).trim();
      if (text.isEmpty) continue;
      final t0 = m['t0'] as int;
      final t1 = m['t1'] is int ? m['t1'] as int : t0;
      out.add(TSeg(Duration(milliseconds: t0), Duration(milliseconds: t1 < t0 ? t0 : t1), '${m['lang'] ?? ''}', text,
          m['speaker'] is String ? m['speaker'] as String : null));
    } catch (_) {} // a line cut off
  }
  return out;
}

String segmentsToJsonl(List<TSeg> s) => s.map((e) => '${jsonEncode(e.toJson())}\n').join();

/// Names each segment after the Teams caption being shown when it was said.
/// A caption appears a second or two after the words start, so a segment
/// belongs to the last caption that appeared before its middle + 2 s.
void attachSpeakers(List<TSeg> segs, List<CaptionLine> caps) {
  if (caps.isEmpty) return;
  for (final s in segs) {
    final at = s.start + (s.end - s.start) ~/ 2 + const Duration(seconds: 2);
    CaptionLine? who;
    for (final c in caps) {
      if (c.start > at) break;
      if (c.speaker.isNotEmpty) who = c;
    }
    who ??= caps.firstWhere((c) => c.speaker.isNotEmpty, orElse: () => caps.first);
    if (who.speaker.isNotEmpty) s.speaker = who.speaker;
  }
}

String _two(int n) => n.toString().padLeft(2, '0');
String _srtTime(Duration d) {
  final ms = d.inMilliseconds;
  return '${_two(ms ~/ 3600000)}:${_two(ms ~/ 60000 % 60)}:${_two(ms ~/ 1000 % 60)},${(ms % 1000).toString().padLeft(3, '0')}';
}

String _line(TSeg s) => s.speaker == null ? s.text : '${s.speaker}: ${s.text}';

String segmentsToSrt(List<TSeg> segs) {
  final b = StringBuffer();
  for (var i = 0; i < segs.length; i++) {
    final s = segs[i];
    final end = s.end > s.start ? s.end : s.start + const Duration(milliseconds: 500);
    b.write('${i + 1}\n${_srtTime(s.start)} --> ${_srtTime(end)}\n${_line(s)}\n\n');
  }
  return b.toString();
}

/// One line per speaker turn when names are known, else per segment.
String segmentsToText(List<TSeg> segs) {
  final b = StringBuffer();
  String? who;
  for (final s in segs) {
    if (s.speaker != null && s.speaker == who) {
      b.write(' ${s.text}');
      continue;
    }
    if (b.isNotEmpty) b.writeln();
    b.write(_line(s));
    who = s.speaker;
  }
  if (b.isNotEmpty) b.writeln();
  return b.toString();
}

/// Languages heard, most first: {ml: 40, en: 12}.
Map<String, int> languagesHeard(List<TSeg> segs) {
  final m = <String, int>{};
  for (final s in segs) {
    m[s.lang] = (m[s.lang] ?? 0) + 1;
  }
  return Map.fromEntries(m.entries.toList()..sort((a, b) => b.value.compareTo(a.value)));
}

const languageNames = {
  'en': 'English', 'ml': 'Malayalam', 'ta': 'Tamil', 'hi': 'Hindi', 'te': 'Telugu', 'kn': 'Kannada',
  'mr': 'Marathi', 'bn': 'Bengali', 'ur': 'Urdu', 'ar': 'Arabic', 'es': 'Spanish', 'fr': 'French',
  'de': 'German', 'ja': 'Japanese', 'zh': 'Chinese',
};

String languageName(String code) => languageNames[code] ?? code;
