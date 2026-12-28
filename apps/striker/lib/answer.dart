// A model's answer as widgets: paragraphs, headings, lists, code blocks and
// tables. Text only: nothing in it is run, loaded or linked.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

sealed class Block {}

class Words extends Block {
  Words(this.text, {this.heading = 0});
  final String text;
  final int heading;
}

class Code extends Block {
  Code(this.text, this.language);
  final String text;
  final String language;
}

class Grid extends Block {
  Grid(this.rows);

  /// The first is the head.
  final List<List<String>> rows;
}

final _rule = RegExp(r'^\s*\|?(\s*:?-+:?\s*\|)+\s*(:?-+:?)?\s*$');
final _heading = RegExp(r'^(#{1,4})\s+(.*)$');

List<String> _cells(String line) {
  var t = line.trim();
  if (t.startsWith('|')) t = t.substring(1);
  if (t.endsWith('|') && !t.endsWith(r'\|')) t = t.substring(0, t.length - 1);
  return t.split(RegExp(r'(?<!\\)\|')).map((c) => c.trim().replaceAll(r'\|', '|')).toList();
}

List<Block> blocks(String text) {
  final lines = text.split('\n');
  final out = <Block>[];
  final words = <String>[];
  void flush() {
    final t = words.join('\n').trim();
    if (t.isNotEmpty) out.add(Words(t));
    words.clear();
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final fence = line.trimLeft();
    if (fence.startsWith('```')) {
      flush();
      final code = <String>[];
      // One still being written has no end yet.
      for (i++; i < lines.length && !lines[i].trimLeft().startsWith('```'); i++) {
        code.add(lines[i]);
      }
      out.add(Code(code.join('\n'), fence.substring(3).trim()));
    } else if (line.contains('|') && i + 1 < lines.length && _rule.hasMatch(lines[i + 1])) {
      flush();
      final rows = [_cells(line)];
      for (i += 2; i < lines.length && lines[i].contains('|'); i++) {
        rows.add(_cells(lines[i]));
      }
      i--;
      out.add(Grid(rows));
    } else if (_heading.firstMatch(line) case final h?) {
      flush();
      out.add(Words(h[2]!, heading: h[1]!.length));
    } else if (line.trim().isEmpty) {
      flush();
    } else {
      words.add(line.replaceFirst(RegExp(r'^(\s*)[-*]\s+'), '${RegExp(r'^\s*').stringMatch(line)}•  '));
    }
  }
  flush();
  return out;
}

/// `code` and **bold** within a line.
TextSpan inline(String text, TextStyle style, ForgePalette p) {
  final spans = <InlineSpan>[];
  var from = 0;
  for (final m in RegExp(r'`([^`\n]+)`|\*\*([^\n]+?)\*\*').allMatches(text)) {
    if (m.start > from) spans.add(TextSpan(text: text.substring(from, m.start)));
    spans.add(m[1] != null
        ? TextSpan(text: m[1], style: TextStyle(fontFamily: 'monospace', backgroundColor: p.card))
        : TextSpan(text: m[2], style: const TextStyle(fontWeight: FontWeight.w700)));
    from = m.end;
  }
  spans.add(TextSpan(text: text.substring(from)));
  return TextSpan(style: style, children: spans);
}

void copy(String text) => Clipboard.setData(ClipboardData(text: text));

class Answer extends StatelessWidget {
  const Answer(this.text, {super.key, required this.palette});

  final String text;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final style = weighted(500, size: 14, color: p.text, height: 1.5);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, b) in blocks(text).indexed)
        Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
          child: switch (b) {
            Words(:final text, :final heading) => SelectableText.rich(
                inline(text, heading == 0 ? style : weighted(700, size: 19.0 - 1.5 * heading, color: p.text, height: 1.4), p)),
            Code() => _code(b, p),
            Grid(:final rows) => _table(rows, style, p),
          },
        ),
    ]);
  }

  Widget _code(Code code, ForgePalette p) => Container(
        decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(12)),
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(code.language, style: weighted(600, size: 11.5, color: p.dimText))),
            IconButton(tooltip: 'Copy the code', visualDensity: VisualDensity.compact, icon: Icon(Icons.copy_rounded, size: 15, color: p.dimText), onPressed: () => copy(code.text)),
          ]),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SelectableText(code.text, style: TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.45, color: p.text)),
          ),
        ]),
      );

  Widget _table(List<List<String>> rows, TextStyle style, ForgePalette p) {
    final width = rows.first.length;
    return Align(
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          children: [
            for (final (i, row) in rows.indexed)
              TableRow(
                decoration: BoxDecoration(color: i == 0 ? p.selected : (i.isOdd ? p.card : null)),
                children: [
                  for (var c = 0; c < width; c++)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: Text.rich(inline(c < row.length ? row[c] : '', i == 0 ? style.copyWith(fontWeight: FontWeight.w700) : style, p)),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
