// Microsoft Teams live captions (Windows): who said what in a call.
//
// While recording, fn-captions.exe (windows/captions) reads Teams' captions
// panel and appends to <recording>/captions.jsonl, one JSON line each time a
// caption appears or Teams revises it:
//   {"id": entry, "t": first seen (ms since 1970), "u": changed, "speaker", "text"}
// The engine turns that into transcript.srt/.txt with "Speaker: text" lines
// instead of running whisper, and marks the recording's meta transcript=teams.
//
// The app also uses [teamsInCall] to offer recording when a Teams call starts.
import 'dart:convert';
import 'dart:io';

class CaptionLine {
  CaptionLine(this.start, this.speaker, this.text);
  final Duration start; // into the recording (pauses taken out)
  final String speaker;
  String text;
}

/// Pauses in a recording, wall clock ms: "<from> <to>" lines (the
/// recording's `pauses` file).
List<(int, int)> parsePauses(String s) => [
      for (final l in s.split('\n'))
        if (RegExp(r'^\s*(\d+)\s+(\d+)\s*$').firstMatch(l) case final m?) (int.parse(m[1]!), int.parse(m[2]!)),
    ];

/// The final captions, in order, on the recording's timeline. Captions from
/// while it was paused, or before it started / after it ended, are left out.
List<CaptionLine> captionsFrom(String jsonl, {required int startMs, int? endMs, List<(int, int)> pauses = const []}) {
  final last = <String, Map<String, dynamic>>{};
  for (final line in const LineSplitter().convert(jsonl)) {
    try {
      final m = jsonDecode(line);
      if (m is Map<String, dynamic> && m['id'] is String && m['t'] is int) last[m['id'] as String] = m;
    } catch (_) {} // a line cut off when the helper was stopped
  }
  final entries = last.values.toList()..sort((a, b) => (a['t'] as int).compareTo(b['t'] as int));
  final out = <CaptionLine>[];
  for (final e in entries) {
    final t = e['t'] as int;
    final text = '${e['text'] ?? ''}'.trim();
    var speaker = '${e['speaker'] ?? ''}'.trim();
    if (text.isEmpty) continue;
    if (t < startMs - 2000 || (endMs != null && t > endMs)) continue;
    var shift = 0;
    var paused = false;
    for (final (a, b) in pauses) {
      if (t >= a && t < b) paused = true;
      if (b <= t) shift += b - a;
    }
    if (paused) continue;
    if (speaker.isEmpty && out.isNotEmpty) speaker = out.last.speaker;
    final at = Duration(milliseconds: (t - startMs - shift).clamp(0, 1 << 40));
    if (out.isNotEmpty && out.last.speaker == speaker) {
      final prev = out.last.text;
      // Teams sometimes rebuilds an entry: the same caption again, or longer.
      if (prev == text || prev.startsWith(text)) continue;
      if (text.startsWith(prev)) {
        out.last.text = text;
        continue;
      }
    }
    out.add(CaptionLine(at, speaker, text));
  }
  return out;
}

String _line(CaptionLine c) => c.speaker.isEmpty ? c.text : '${c.speaker}: ${c.text}';

String _srtTime(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final ms = d.inMilliseconds;
  return '${two(ms ~/ 3600000)}:${two(ms ~/ 60000 % 60)}:${two(ms ~/ 1000 % 60)},${(ms % 1000).toString().padLeft(3, '0')}';
}

/// SRT: each caption until the next one starts (at most 15 s).
String captionsToSrt(List<CaptionLine> l) {
  final b = StringBuffer();
  for (var i = 0; i < l.length; i++) {
    final start = l[i].start;
    var end = i + 1 < l.length ? l[i + 1].start : start + const Duration(seconds: 5);
    if (end - start > const Duration(seconds: 15)) end = start + const Duration(seconds: 15);
    if (end <= start) end = start + const Duration(milliseconds: 500);
    b.write('${i + 1}\n${_srtTime(start)} --> ${_srtTime(end)}\n${_line(l[i])}\n\n');
  }
  return b.toString();
}

/// Plain transcript: one line per caption, consecutive lines of one speaker
/// joined.
String captionsToText(List<CaptionLine> l) {
  final b = StringBuffer();
  String? who;
  for (final c in l) {
    if (c.speaker == who && c.speaker.isNotEmpty) {
      b.write(' ${c.text}');
    } else {
      if (who != null) b.writeln();
      b.write(_line(c));
      who = c.speaker;
    }
  }
  if (who != null) b.writeln();
  return b.toString();
}

/// "Speaker: text" from a Teams transcript line; (null, line) if there's no name.
(String?, String) splitSpeaker(String line) {
  final m = RegExp(r'^([^:\n]{1,80}): (.*)$', dotAll: true).firstMatch(line);
  return m == null ? (null, line) : (m[1], m[2]!);
}

/// Whether Microsoft Teams is using the microphone now, i.e. is in a call
/// (Windows keeps this per app in the registry, for the privacy indicator).
/// Not Windows: false.
Future<bool> teamsInCall() async {
  if (!Platform.isWindows) return false;
  try {
    final r = await Process.run('reg', [
      'query',
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone',
      '/s',
      '/v',
      'LastUsedTimeStop',
    ]);
    return teamsInCallFrom('${r.stdout}');
  } catch (_) {
    return false;
  }
}

/// [teamsInCall] on `reg query ... /s /v LastUsedTimeStop` output: a Teams key
/// (new Teams: MSTeams_…; classic: …#Teams.exe) whose stop time is 0.
bool teamsInCallFrom(String regOutput) {
  String? key;
  for (final raw in regOutput.split('\n')) {
    final l = raw.trim();
    if (l.startsWith('HKEY_')) {
      key = l;
    } else if (key != null && l.startsWith('LastUsedTimeStop')) {
      final k = key.toLowerCase();
      final teams = k.contains(r'\msteams_') || k.endsWith('#teams.exe') || k.endsWith('#ms-teams.exe');
      if (teams && RegExp(r'REG_QWORD\s+0x0+$').hasMatch(l)) return true;
    }
  }
  return false;
}
