// Captions read off the screen (Windows): a "Captions" recording films only
// the area where a meeting app shows its live captions (Teams, Zoom, Meet,
// Windows Live Captions...). After the recording, frames of that film go
// through Windows' text recognition (windows/scripts/fn-ocr.ps1), and this
// turns what it read into who said what.
//
// Per frame: a speaker's name is a short line in smaller letters than the
// caption text under it ("Name: text" on one line works too). Across frames:
// a caption stays on screen while it grows, gets corrected and scrolls up, so
// each one is followed until it's gone and kept in its last, fullest form.
import 'dart:convert';

import 'captions.dart';

class OcrLine {
  OcrLine(this.text, this.x, this.y, this.w, this.h);
  final String text;
  final int x, y, w, h;
}

class OcrFrame {
  OcrFrame(this.at, this.lines);
  final Duration at; // into the recording
  final List<OcrLine> lines;
}

/// fn-ocr.ps1's output; [times] gives each frame file's time.
List<OcrFrame> parseOcr(String jsonl, Map<String, Duration> times) {
  final out = <OcrFrame>[];
  for (final l in const LineSplitter().convert(jsonl)) {
    try {
      final m = jsonDecode(l.startsWith('﻿') ? l.substring(1) : l) as Map<String, dynamic>;
      final at = times[m['frame']];
      if (at == null) continue;
      out.add(OcrFrame(at, [
        for (final e in (m['lines'] as List? ?? const []))
          if (e is Map && e['text'] is String)
            OcrLine((e['text'] as String).trim(), (e['x'] as num?)?.toInt() ?? 0, (e['y'] as num?)?.toInt() ?? 0,
                (e['w'] as num?)?.toInt() ?? 0, (e['h'] as num?)?.toInt() ?? 0),
      ]));
    } catch (_) {}
  }
  out.sort((a, b) => a.at.compareTo(b.at));
  return out;
}

/// "Ravi Kumar (Guest)" -> "Ravi Kumar".
String cleanName(String s) => s.replaceAll(RegExp(r'\s*\((guest|external|unverified|you|organi[sz]er|host)\)\s*$', caseSensitive: false), '').trim();

const _shortReplies = {'ok', 'no', 'hi', 'so', 'oh', 'ya', 'ah', 'um', 'hm', 'go', 'yo'};

final _colon = RegExp(r"^([A-Z][\w.'\-]*(?: [A-Z][\w.'\-]*){0,3}(?: \([^)]*\))?):\s+(.+)$");

bool _nameLike(String s) {
  final t = s.trim();
  if (t.isEmpty || t.length > 40 || !RegExp(r'[A-Za-z]').hasMatch(t)) return false;
  if (RegExp(r'[.?!,;:]$').hasMatch(t)) return false;
  final words = t.split(RegExp(r'\s+'));
  if (words.length > 5) return false;
  // Names are capitalised; a caption fragment usually isn't, word for word.
  final caps = words.where((w) => RegExp(r'^[A-Z(]').hasMatch(w)).length;
  return caps >= (words.length + 1) ~/ 2;
}

/// One frame's captions in reading order: (speaker or null, text). [known]
/// is the names seen so far (it grows); a line equal to one is a name
/// whatever its size.
List<(String?, String)> frameEntries(List<OcrLine> lines0, Set<String> known) {
  final nonEmpty = lines0.where((l) => l.text.isNotEmpty).toList();
  // Avatars: a picture or initials in a circle left of the text, which the
  // recognizer reads as "O" or "AT" -- short, about square, and entirely
  // left of every longer line.
  final textLeft = nonEmpty.where((l) => l.text.length > 3).fold<int?>(null, (m, l) => m == null || l.x < m ? l.x : m);
  bool avatar(OcrLine l) => l.text.replaceAll(' ', '').length <= 3 && l.h > 0 && l.w <= l.h * 1.6 && textLeft != null && l.x + l.w <= textLeft;
  // Specks: a letter or two in much smaller type than the rest, misread from
  // a frame caught mid-scroll. (A real "OK" is in caption-sized letters.)
  final heights = [for (final l in nonEmpty) l.h]..sort();
  final median = heights.isEmpty ? 0 : heights[heights.length ~/ 2];
  // Also buttons read as text ("x" to close, "9" on a badge): one or two
  // characters that aren't a real short reply.
  bool speck(OcrLine l) {
    final t = l.text.replaceAll(' ', '');
    return t.length <= 2 && (l.h < median * 0.7 || !_shortReplies.contains(t.toLowerCase()));
  }
  // Notes, not captions: Forge Notes' own window over the box (it is in
  // front when Captions is clicked) shows Markdown headings and bullets.
  bool notes(OcrLine l) => RegExp(r'^(#{1,6}\s|[-*•]\s)').hasMatch(l.text);
  final lines = [...nonEmpty.where((l) => !avatar(l) && !speck(l) && !notes(l))]
    ..sort((a, b) => a.y != b.y ? a.y.compareTo(b.y) : a.x.compareTo(b.x));
  // Pieces of one row (the recognizer sometimes splits a row at a gap).
  final rows = <OcrLine>[];
  for (final l in lines) {
    final last = rows.isEmpty ? null : rows.last;
    // Pieces of one line are a few spaces apart; something far off to the
    // side at the same height (a menu, a button) is not part of it.
    final near = last != null &&
        (l.x >= last.x ? l.x - (last.x + last.w) : last.x - (l.x + l.w)) < 3 * (last.h > l.h ? last.h : l.h);
    if (last != null && near && (l.y - last.y).abs() < (last.h / 2).clamp(3, 40)) {
      final r = rows.removeLast();
      final (a, b) = r.x <= l.x ? (r, l) : (l, r);
      rows.add(OcrLine('${a.text} ${b.text}', a.x, r.y, (b.x + b.w) - a.x, r.h > l.h ? r.h : l.h));
    } else {
      rows.add(l);
    }
  }
  // Caption text height: most rows are caption text, the tallest of them
  // have letters that go below the line.
  final hs = [for (final r in rows) r.h]..sort();
  final textH = hs.isEmpty ? 0 : hs[(hs.length * 3) ~/ 4];
  // The captions column: names and captions start at one left edge; pop-ups,
  // menus and badges elsewhere in the box don't. Only used when most rows
  // share an edge (centred subtitles don't).
  final tol = textH > 20 ? textH * 1.2 : 24;
  int? column;
  var best = 0;
  for (final r in rows) {
    final n = rows.where((o) => (o.x - r.x).abs() <= tol).length;
    if (n > best) {
      best = n;
      column = r.x;
    }
  }
  if (column != null && best >= 2 && best >= rows.length * 0.6) {
    rows.removeWhere((r) => (r.x - column!).abs() > tol);
  }
  final out = <(String?, String)>[];
  String? speaker;
  final text = StringBuffer();
  var open = false;
  void flush() {
    if (open && text.isNotEmpty) out.add((speaker, text.toString()));
    text.clear();
    open = false;
  }

  for (var i = 0; i < rows.length; i++) {
    final r = rows[i];
    final m = _colon.firstMatch(r.text);
    if (m != null && _nameLike(m[1]!)) {
      flush();
      speaker = cleanName(m[1]!);
      known.add(speaker);
      text.write(m[2]!.trim());
      open = true;
      continue;
    }
    final next = i + 1 < rows.length ? rows[i + 1] : null;
    // Smaller than caption text: than the next line, or than caption lines
    // in general (a line without g, p or y is as short as a name).
    final ref = next == null ? 0 : (next.h > textH ? next.h : textH);
    final isName = known.contains(cleanName(r.text)) || (_nameLike(r.text) && next != null && ref > 0 && r.h <= ref * 0.85);
    if (isName) {
      flush();
      speaker = cleanName(r.text);
      known.add(speaker);
      open = true;
      continue;
    }
    // A wider gap than between the lines of one caption: the next caption of
    // the same person (Teams shows the name once for a run of them).
    final prev = i > 0 ? rows[i - 1] : null;
    if (open && text.isNotEmpty && prev != null && textH > 0 && r.y - (prev.y + prev.h) > textH * 0.9) {
      final who = speaker;
      flush();
      speaker = who;
      open = true;
    }
    if (!open) {
      // Text at the top whose name has scrolled out of the area.
      speaker = null;
      open = true;
    }
    if (text.isNotEmpty) text.write(' ');
    text.write(r.text);
  }
  flush();
  return out;
}

List<String> _words(String s) =>
    s.toLowerCase().replaceAll(RegExp(r"[^\p{L}\p{N}' ]", unicode: true), ' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

/// The same caption seen again: grown, corrected or cut off at the top.
bool _same(List<String> a, List<String> b) {
  final n = a.length < b.length ? a.length : b.length;
  if (n == 0) return false;
  if (n <= 2) {
    final (s, l) = a.length <= b.length ? (a, b) : (b, a);
    // Too short to compare words loosely: one must start or end the other.
    return l.take(s.length).join(' ') == s.join(' ') || l.skip(l.length - s.length).join(' ') == s.join(' ');
  }
  final counts = <String, int>{};
  for (final w in a) {
    counts[w] = (counts[w] ?? 0) + 1;
  }
  var common = 0;
  for (final w in b) {
    final c = counts[w] ?? 0;
    if (c > 0) {
      common++;
      counts[w] = c - 1;
    }
  }
  return common / n >= 0.6;
}

/// How many words at the end of [a] start [b] (at least 2, else 0).
int _overlap(List<String> a, List<String> b) {
  final max = a.length < b.length ? a.length : b.length;
  for (var k = max; k >= 2; k--) {
    var ok = true;
    for (var i = 0; i < k && ok; i++) {
      ok = a[a.length - k + i] == b[i];
    }
    if (ok) return k;
  }
  return 0;
}

class _Turn {
  _Turn(this.speaker, this.text, this.start) : words = _words(text);
  String? speaker;
  String text;
  List<String> words;
  final Duration start;
}

/// Who said what, in order, from the frames of a captions recording.
List<CaptionLine> captionsFromFrames(List<OcrFrame> frames) {
  final known = <String>{};
  final turns = <_Turn>[];
  for (final f in frames) {
    final entries = frameEntries(f.lines, known);
    for (final (speaker, text) in entries) {
      final words = _words(text);
      if (words.isEmpty) continue;
      _Turn? match;
      var stitched = false;
      for (var j = turns.length - 1; j >= 0 && j >= turns.length - 12; j--) {
        final t = turns[j];
        if (speaker != null && t.speaker != null && t.speaker != speaker) continue;
        if (_same(words, t.words)) {
          match = t;
          break;
        }
        // Scrolled: the top of the caption left the area as more came in at
        // the bottom, so only the end of what was seen is still there.
        final k = speaker == null ? _overlap(t.words, words) : 0;
        if (k > 0) {
          final tail = text.split(RegExp(r'\s+')).skip(k).join(' ');
          t.text = '${t.text} $tail'.trim();
          t.words = _words(t.text);
          match = t;
          stitched = true;
          break;
        }
      }
      if (stitched) continue;
      if (match != null) {
        // Keep the fullest version: longer, or a correction of a whole caption
        // (one with its name, so not cut off at the top).
        if (words.length > match.words.length || (speaker != null && words.length >= match.words.length * 0.8)) {
          match.text = text;
          match.words = words;
        }
        match.speaker ??= speaker;
      } else {
        turns.add(_Turn(speaker ?? (turns.isEmpty ? null : turns.last.speaker), text, f.at));
      }
    }
  }
  return [for (final t in turns) CaptionLine(t.start, t.speaker ?? '', t.text)];
}

/// captions-ocr.jsonl: {"t": ms, "speaker", "text"} per caption.
String captionLinesToJsonl(List<CaptionLine> l) =>
    l.map((c) => '${jsonEncode({'t': c.start.inMilliseconds, 'speaker': c.speaker, 'text': c.text})}\n').join();

List<CaptionLine> captionLinesFromJsonl(String s) => [
      for (final line in const LineSplitter().convert(s))
        if (_tryDecode(line) case {'t': final int t, 'text': final String text} && final m)
          CaptionLine(Duration(milliseconds: t), '${m['speaker'] ?? ''}', text),
    ];

Object? _tryDecode(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {
    return null;
  }
}

/// Frame times from ffmpeg's showinfo filter (stderr), in output order:
/// "... n:   3 pts: 6 pts_time:3 ..." -> [3 s, ...].
List<Duration> showinfoTimes(String stderr) => [
      for (final m in RegExp(r'\bn:\s*\d+\s+pts:\s*-?\d+\s+pts_time:([\d.]+)').allMatches(stderr))
        Duration(microseconds: (double.parse(m[1]!) * 1e6).round()),
    ];
