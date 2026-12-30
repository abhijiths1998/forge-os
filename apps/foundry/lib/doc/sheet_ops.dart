// What Lattice does to cells with LibreOffice's plain commands, no dialog:
// text to columns, duplicates, hidden rows and columns, print area, values
// only. No Flutter here, so tool/coverage.dart does it the way the app does.
import 'dart:convert';

import '../engine/engine.dart';

/// Cells from ([c1],[r1]) to ([c2],[r2]), counted from 1.
class CellRange {
  const CellRange(this.c1, this.r1, this.c2, this.r2);
  final int c1, r1, c2, r2;

  int get columns => c2 - c1 + 1;
  int get rows => r2 - r1 + 1;
  bool get single => columns == 1 && rows == 1;

  /// "A1", "a1:b3", "$A$1:$B$3"; null if it is not a range of cells.
  static CellRange? parse(String text) {
    final m = RegExp(r'^\$?([A-Z]{1,3})\$?(\d{1,7})(?::\$?([A-Z]{1,3})\$?(\d{1,7}))?$').firstMatch(text.trim().toUpperCase());
    if (m == null) return null;
    final a = columnNumber(m[1]!), b = m[3] == null ? a : columnNumber(m[3]!);
    final x = int.parse(m[2]!), y = m[4] == null ? x : int.parse(m[4]!);
    if (x < 1 || y < 1 || x > 1048576 || y > 1048576 || a > 16384 || b > 16384) return null;
    return CellRange(a < b ? a : b, x < y ? x : y, a < b ? b : a, x < y ? y : x);
  }

  @override
  String toString() => single ? '${columnName(c1)}$r1' : '${columnName(c1)}$r1:${columnName(c2)}$r2';
}

int columnNumber(String letters) => letters.codeUnits.fold(0, (n, c) => n * 26 + c - 64);

String columnName(int column) {
  var s = '';
  while (column > 0) {
    s = String.fromCharCode(65 + (column - 1) % 26) + s;
    column = (column - 1) ~/ 26;
  }
  return s;
}

void _go(Engine e, Object at) => e.uno('.uno:GoToCell', {'ToPoint': ('string', '$at')});

/// What the cells of [range] show, row by row. Fewer rows than the range has
/// means the rest are empty.
Future<List<List<String>>> readCells(Engine e, CellRange range) async {
  _go(e, range);
  final text = (await e.copy())['text/plain;charset=utf-8'] ?? '';
  final lines = text.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  return [for (final l in lines) l.split('\t')];
}

/// [line] cut at any of [marks]; a part in double quotes is one part, and with
/// [merge] several marks in a row count as one.
List<String> splitText(String line, Set<String> marks, {bool merge = false}) {
  final out = <String>[];
  final part = StringBuffer();
  var quoted = false, cut = false;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (c == '"' && (quoted || part.isEmpty)) {
      if (quoted && i + 1 < line.length && line[i + 1] == '"') {
        part.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
      cut = false;
    } else if (!quoted && marks.contains(c)) {
      if (!(merge && cut)) out.add(part.toString());
      part.clear();
      cut = true;
    } else {
      part.write(c);
      cut = false;
    }
  }
  out.add(part.toString());
  return out;
}

final _number = RegExp(r'^-?(0|[1-9]\d{0,14})(\.\d+)?$');

/// The parts as LibreOffice reads a table: plain numbers as numbers, a part
/// that begins with "=" as text and never as a formula.
String htmlTable(List<List<String>> rows) {
  const escape = HtmlEscape(HtmlEscapeMode.element);
  final width = rows.fold(0, (n, r) => r.length > n ? r.length : n);
  String cell(String s) {
    final t = s.trim();
    if (_number.hasMatch(t)) return '<td sdval="$t" sdnum="1033;">$t</td>';
    final body = escape.convert(t).replaceAll('\n', '<br>');
    return t.startsWith('=') ? '<td sdnum="1033;0;@">$body</td>' : '<td>$body</td>';
  }

  return '<html><head><meta charset="utf-8"></head><body><table>${[
    for (final r in rows) '<tr>${[for (var i = 0; i < width; i++) cell(i < r.length ? r[i] : '')].join()}</tr>'
  ].join()}</table></body></html>';
}

/// Why a column could not be split.
enum SplitProblem { occupied, hidden, nothing }

/// Splits the one column [source] into columns from [to]. Cells already there
/// are only written over with [overwrite].
Future<SplitProblem?> splitColumn(Engine e, CellRange source, CellRange to, Set<String> marks,
    {bool merge = false, bool overwrite = false}) async {
  final text = await readCells(e, source);
  if (text.every((r) => r.first.isEmpty)) return SplitProblem.nothing;
  // Rows that do not come out as rows cannot be put back beside the right ones.
  if (text.length > source.rows) return SplitProblem.hidden;
  final rows = [for (final r in text) splitText(r.first, marks, merge: merge)];
  final width = rows.fold(0, (n, r) => r.length > n ? r.length : n);
  final target = CellRange(to.c1, to.r1, to.c1 + width - 1, to.r1 + rows.length - 1);
  if (!overwrite) {
    final there = await readCells(e, target);
    for (var r = 0; r < there.length; r++) {
      for (var c = 0; c < there[r].length; c++) {
        final own = target.c1 + c == source.c1 && target.r1 + r >= source.r1 && target.r1 + r <= source.r2;
        if (!own && there[r][c].isNotEmpty) return SplitProblem.occupied;
      }
    }
  }
  _go(e, CellRange(to.c1, to.r1, to.c1, to.r1));
  e.paste({'text/html': htmlTable(rows)});
  return null;
}

/// Which of [rows] (counted from 0) repeat an earlier one in [columns], as
/// shown and without regard to case. The first [skip] rows are headings.
List<int> duplicateRows(List<List<String>> rows, List<int> columns, {int skip = 0}) {
  final seen = <String>{};
  return [
    for (var i = skip; i < rows.length; i++)
      if (!seen.add([for (final c in columns) c < rows[i].length ? rows[i][c].toLowerCase() : ''].join('\u0001'))) i
  ];
}

/// Removes the repeats from [range], moving what is below them in it up.
/// Returns (removed, left), or null when rows are hidden or filtered.
Future<(int, int)?> removeDuplicates(Engine e, CellRange range, List<int> columns, {bool headings = false}) async {
  final text = await readCells(e, range);
  if (text.length > range.rows) return null;
  final again = duplicateRows(text, columns, skip: headings ? 1 : 0);
  // From the bottom up, a run at a time, so the rows above keep their numbers.
  for (var end = again.length - 1; end >= 0;) {
    var start = end;
    while (start > 0 && again[start - 1] == again[start] - 1) {
      start--;
    }
    _go(e, CellRange(range.c1, range.r1 + again[start], range.c2, range.r1 + again[end]));
    e.uno('.uno:DeleteCell', {'Flags': ('string', 'U')});
    end = start - 1;
  }
  _go(e, range);
  return (again.length, text.length - (headings ? 1 : 0) - again.length);
}

/// Hides or shows the rows (or columns) of what is selected.
void hideBands(Engine e, {required bool columns, required bool hide}) =>
    e.uno('.uno:${hide ? 'Hide' : 'Show'}${columns ? 'Column' : 'Row'}');

/// Every hidden row or column of the sheet, then back to [back].
void showAll(Engine e, {required bool columns, String back = ''}) {
  e.uno('.uno:SelectAll');
  hideBands(e, columns: columns, hide: false);
  _go(e, back.isEmpty ? 'A1' : back);
}

/// What is selected becomes what is printed, or nothing does.
void printArea(Engine e, {required bool set}) => e.uno('.uno:${set ? 'Define' : 'Delete'}PrintArea');

/// Pastes what LibreOffice last copied as values, without formulas or looks.
void pasteCopiedValues(Engine e) => e.uno('.uno:PasteOnlyValue');
