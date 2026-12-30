// A workbook cell by cell: what each holds, how it is shown, and which rows,
// columns and sheets are hidden. A number that comes back different is worse
// than a lost chart, so it is compared here and not left to a count.
import 'dart:convert';
import 'dart:typed_data';

class Cell {
  Cell(this.value, this.formula, this.format);

  /// A [double], or text ("b:1" for TRUE, "e:#N/A" for an error, "s:…"),
  /// or null where the file stores none.
  final Object? value;
  final String? formula;
  final String format;
}

class Sheet {
  Sheet(this.name, this.hidden);
  final String name;
  final bool hidden;
  final cells = <String, Cell>{};
  final hiddenColumns = <int>{}, hiddenRows = <int>{};

  /// Widths someone set, in characters.
  final widths = <int, double>{};
}

String _text(Map<String, Uint8List> parts, String name) => utf8.decode(parts[name] ?? Uint8List(0), allowMalformed: true);

String? _attribute(String tag, String name) {
  final at = tag.indexOf(' $name="');
  if (at < 0) return null;
  final start = at + name.length + 3;
  return tag.substring(start, tag.indexOf('"', start));
}

String unescape(String s) => !s.contains('&')
    ? s
    : s.replaceAllMapped(RegExp(r'&(#x?[0-9a-fA-F]+|lt|gt|quot|apos|amp);'), (m) {
        final e = m[1]!;
        return switch (e) {
          'lt' => '<',
          'gt' => '>',
          'quot' => '"',
          'apos' => "'",
          'amp' => '&',
          _ => String.fromCharCode(int.parse(e.substring(e[1] == 'x' ? 2 : 1), radix: e[1] == 'x' ? 16 : 10)),
        };
      });

/// The words of a string item, without the sounds written beside them.
String _runs(String xml) => [
      for (final m in RegExp(r'<t(?: [^>]*)?>([^<]*)</t>').allMatches(xml.replaceAll(RegExp(r'<rPh .*?</rPh>', dotAll: true), ''))) unescape(m[1]!)
    ].join().replaceAll('\r', '');

const _builtin = {
  1: '0', 2: '0.00', 3: '#,##0', 4: '#,##0.00', 9: '0%', 10: '0.00%', 11: '0.00E+00', 12: '# ?/?', 13: '# ??/??',
  14: 'm/d/yyyy', 15: 'd-mmm-yy', 16: 'd-mmm', 17: 'mmm-yy', 18: 'h:mm AM/PM', 19: 'h:mm:ss AM/PM', 20: 'h:mm',
  21: 'h:mm:ss', 22: 'm/d/yyyy h:mm', 37: '#,##0 ;(#,##0)', 38: '#,##0 ;[Red](#,##0)', 39: '#,##0.00;(#,##0.00)',
  40: '#,##0.00;[Red](#,##0.00)', 45: 'mm:ss', 46: '[h]:mm:ss', 47: 'mmss.0', 48: '##0.0E+0', 49: '@',
};

/// A format code without the differences that show nothing.
String _format(String code) {
  final c = unescape(code).replaceAll(RegExp(r'\[\$-[0-9A-Fa-f]+\]'), '').replaceAll(RegExp(r'[\\"]'), '').replaceAll(RegExp(r';@$'), '').toLowerCase();
  return c == 'general' ? '' : c;
}

/// The sheets of a workbook, in order.
List<Sheet> sheets(Map<String, Uint8List> parts) {
  final rels = {
    for (final m in RegExp(r'<Relationship [^>]*>').allMatches(_text(parts, 'xl/_rels/workbook.xml.rels')))
      _attribute(m[0]!, 'Id'): _attribute(m[0]!, 'Target')?.replaceFirst('/xl/', ''),
  };
  final shared = [
    for (final m in RegExp(r'<si>(.*?)</si>|<si/>', dotAll: true).allMatches(_text(parts, 'xl/sharedStrings.xml'))) _runs(m[1] ?? '')
  ];
  final styles = _text(parts, 'xl/styles.xml');
  final custom = {
    for (final m in RegExp(r'<numFmt [^>]*>').allMatches(styles)) int.tryParse(_attribute(m[0]!, 'numFmtId') ?? ''): _attribute(m[0]!, 'formatCode') ?? '',
  };
  final xfs = RegExp(r'<cellXfs[^>]*>(.*?)</cellXfs>', dotAll: true).firstMatch(styles)?[1] ?? '';
  final formats = [
    for (final m in RegExp(r'<xf\b[^>]*>').allMatches(xfs))
      () {
        final id = int.tryParse(_attribute(m[0]!, 'numFmtId') ?? '') ?? 0;
        return _format(custom[id] ?? _builtin[id] ?? '');
      }(),
  ];
  final workbook = _text(parts, 'xl/workbook.xml');
  // Dates counted from 1904 are the same days under other numbers.
  final late1904 = RegExp(r'<workbookPr [^>]*date1904="(1|true)"').hasMatch(workbook);

  final out = <Sheet>[];
  for (final m in RegExp(r'<sheet [^>]*>').allMatches(workbook)) {
    final state = _attribute(m[0]!, 'state');
    final sheet = Sheet(unescape(_attribute(m[0]!, 'name') ?? ''), state == 'hidden' || state == 'veryHidden');
    out.add(sheet);
    final xml = _text(parts, 'xl/${rels[_attribute(m[0]!, 'r:id')]}');
    for (final c in RegExp(r'<col [^>]*>').allMatches(xml)) {
      final from = int.tryParse(_attribute(c[0]!, 'min') ?? '') ?? 0;
      final to = (int.tryParse(_attribute(c[0]!, 'max') ?? '') ?? 0).clamp(0, 16384);
      final hidden = const {'1', 'true'}.contains(_attribute(c[0]!, 'hidden'));
      final width = const {'1', 'true'}.contains(_attribute(c[0]!, 'customWidth')) ? double.tryParse(_attribute(c[0]!, 'width') ?? '') : null;
      for (var i = from; i <= to && i > 0; i++) {
        if (hidden) sheet.hiddenColumns.add(i);
        // A width given to every column to the end is the sheet's usual one.
        if (width != null && to - from < 1024) sheet.widths[i] = width;
      }
    }
    for (final r in RegExp(r'<row [^>]*>').allMatches(xml)) {
      if (const {'1', 'true'}.contains(_attribute(r[0]!, 'hidden'))) sheet.hiddenRows.add(int.tryParse(_attribute(r[0]!, 'r') ?? '') ?? 0);
    }
    final masters = <String, (int, int, String)>{};
    for (final c in RegExp(r'<c (?:[^>]*?/>|[^>]*>.*?</c>)', dotAll: true).allMatches(xml)) {
      final all = c[0]!;
      final open = all.substring(0, all.indexOf('>') + 1);
      final at = _attribute(open, 'r');
      if (at == null) continue;
      final type = _attribute(open, 't') ?? 'n';
      final style = int.tryParse(_attribute(open, 's') ?? '') ?? 0;
      final format = style < formats.length ? formats[style] : '';

      String? formula;
      final f = all.contains('<f') ? RegExp(r'<f\b([^>]*?)(?:/>|>([^<]*)</f>)').firstMatch(all) : null;
      if (f != null) {
        final tag = '<f${f[1]}>';
        var body = unescape(f[2] ?? '');
        final kind = _attribute(tag, 't');
        if (kind == 'shared') {
          final id = _attribute(tag, 'si') ?? '';
          final (column, row) = _split(at);
          if (body.isNotEmpty) {
            masters[id] = (column, row, body);
          } else if (masters[id] case final master?) {
            body = _shift(master.$3, column - master.$1, row - master.$2);
          }
        }
        formula = normal(body);
        if (kind == 'array') formula = '{${_attribute(tag, 'ref')}}$formula';
        if (kind == 'dataTable') formula = 'table ${_attribute(tag, 'ref')} ${_attribute(tag, 'r1')}';
      }

      final v = RegExp(r'<v(?: [^>]*)?>([^<]*)</v>').firstMatch(all)?[1];
      Object? value;
      if (type == 'inlineStr') {
        value = 's:${_runs(all)}';
      } else if (v != null) {
        value = switch (type) {
          's' => 's:${shared.elementAtOrNull(int.tryParse(v) ?? -1) ?? ''}',
          'str' => 's:${unescape(v).replaceAll('\r', '')}',
          'b' => 'b:${v == 'true' ? '1' : v == 'false' ? '0' : v}',
          'e' => 'e:${unescape(v)}',
          _ => double.tryParse(v) ?? 's:$v',
        };
        if (late1904 && value is double && RegExp(r'[dy]|mmm').hasMatch(format)) value += 1462;
      }
      if (value == 's:' && formula == null) continue;
      if (value == null && formula == null) continue;
      sheet.cells[at] = Cell(value, formula, format);
    }
  }
  return out;
}

final _letters = RegExp(r'^[A-Z]+');

(int, int) _split(String at) {
  final letters = _letters.firstMatch(at)?[0] ?? '';
  return (_column(letters), int.tryParse(at.substring(letters.length)) ?? 0);
}

int _column(String letters) => letters.codeUnits.fold(0, (n, c) => n * 26 + c - 64);

String _letter(int column) {
  var s = '';
  while (column > 0) {
    s = String.fromCharCode(65 + (column - 1) % 26) + s;
    column = (column - 1) ~/ 26;
  }
  return s;
}

/// Text in quotes, sheet names in apostrophes, or a cell reference.
final _piece = RegExp(r'''"(?:[^"]|"")*"|'(?:[^']|'')*'|(?<![A-Za-z0-9_.])(\$?)([A-Z]{1,3})(\$?)(\d+)(?![A-Za-z0-9_(!])''');

/// A shared formula as it reads [columns] and [rows] further on.
String _shift(String formula, int columns, int rows) => formula.replaceAllMapped(_piece, (m) {
      if (m[2] == null) return m[0]!;
      final column = m[1]!.isEmpty ? _letter(_column(m[2]!) + columns) : m[2]!;
      final row = m[3]!.isEmpty ? '${int.parse(m[4]!) + rows}' : m[4]!;
      return '${m[1]}$column${m[3]}$row';
    });

/// A formula without the differences that mean nothing: spacing, the case of
/// names, needless quotes about a sheet's name, TRUE() for TRUE.
String normal(String formula) {
  final out = StringBuffer();
  var at = 0;
  String plain(String s) => s
      .toUpperCase()
      .replaceAll(RegExp(r'(?<=[-+*/^&=<>,;:(){}])\s+|\s+(?=[-+*/^&=<>,;:(){}])'), '')
      .replaceAll('_XLWS.', '')
      .replaceAll('TRUE()', 'TRUE')
      .replaceAll('FALSE()', 'FALSE');
  for (final m in RegExp(r'''"(?:[^"]|"")*"|'(?:[^']|'')*'(?=!)''').allMatches(formula)) {
    out.write(plain(formula.substring(at, m.start)));
    final s = m[0]!;
    out.write(s.startsWith('"')
        ? s
        : RegExp(r"^'[A-Za-z_]\w*'$").hasMatch(s)
            ? s.substring(1, s.length - 1).toUpperCase()
            : s.toUpperCase());
    at = m.end;
  }
  out.write(plain(formula.substring(at)));
  return out.toString();
}

final _volatile = RegExp(r'(?<![A-Z_.])(NOW|TODAY|RAND|RANDBETWEEN|(_XLFN\.)?RANDARRAY)\(');

/// Cells whose value is another every time: a volatile formula, or one that
/// reads such a cell. Null when there are too many to follow.
Set<String>? _moving(List<Sheet> book) {
  final moving = <String>{};
  final at = <String, List<(int, int)>>{};
  void mark(Sheet s, String cell) {
    moving.add('${s.name.toUpperCase()}!$cell');
    at.putIfAbsent(s.name.toUpperCase(), () => []).add(_split(cell));
  }

  for (final s in book) {
    for (final e in s.cells.entries) {
      if (e.value.formula case final f? when _volatile.hasMatch(f)) mark(s, e.key);
    }
  }
  if (moving.isEmpty) return moving;
  final reference = RegExp(r"(?:([A-Z0-9_]+|'(?:[^']|'')*')!)?\$?([A-Z]{1,3})\$?(\d+)(?::\$?([A-Z]{1,3})\$?(\d+))?(?![A-Z0-9_(])");
  for (var again = true; again;) {
    again = false;
    if (moving.length > 2000) return null;
    for (final s in book) {
      for (final e in s.cells.entries) {
        final f = e.value.formula;
        if (f == null || moving.contains('${s.name.toUpperCase()}!${e.key}')) continue;
        for (final r in reference.allMatches(f)) {
          final sheet = r[1]?.replaceAll("'", '') ?? s.name.toUpperCase();
          final c1 = _column(r[2]!), r1 = int.parse(r[3]!);
          final c2 = r[4] == null ? c1 : _column(r[4]!), r2 = r[5] == null ? r1 : int.parse(r[5]!);
          if (at[sheet]?.any((m) => m.$1 >= c1 && m.$1 <= c2 && m.$2 >= r1 && m.$2 <= r2) ?? false) {
            mark(s, e.key);
            again = true;
            break;
          }
        }
      }
    }
  }
  return moving;
}

final _constant = RegExp(r'^(TRUE|FALSE|#[A-Z0-9/]+[!?]?)$');

bool _same(Object? a, Object? b) {
  if (a is double && b is double) return a == b || (a - b).abs() <= 1e-9 * (a.abs() > b.abs() ? a.abs() : b.abs());
  return a == b;
}

/// What of [before] is not so in [after], in words for the user; the worst
/// first.
List<String> cellChanges(List<Sheet> before, List<Sheet> after) {
  final changed = <String>[], formatted = <String>[], sized = <String>[], renamed = <String>[], hidden = <String>[];
  final moving = _moving(before);
  for (var i = 0; i < before.length; i++) {
    final a = before[i];
    var b = after.where((s) => s.name == a.name).firstOrNull;
    if (b == null) {
      renamed.add(a.name);
      b = after.elementAtOrNull(i);
      if (b == null) {
        changed.addAll([for (final at in a.cells.keys) '${a.name}!$at']);
        continue;
      }
    }
    if (a.hidden != b.hidden) hidden.add(a.name);
    String where(String at) => before.length > 1 ? '${a.name}!$at' : at;
    for (final MapEntry(key: at, value: was) in a.cells.entries) {
      final is_ = b.cells[at];
      final still = moving == null ? was.formula != null : moving.contains('${a.name.toUpperCase()}!$at');
      // LibreOffice writes a plain TRUE or #N/A as the formula that gives it.
      final spelled = is_ != null && was.formula == null && _constant.hasMatch(is_.formula ?? '') && _same(was.value, is_.value);
      if (is_ == null || (is_.formula != was.formula && !spelled) || (!still && was.value != null && !_same(was.value, is_.value))) {
        changed.add(where(at));
      } else if (is_.format != was.format && !(still && was.format.isEmpty)) {
        formatted.add(where(at));
      }
    }
    if (a.hiddenColumns.difference(b.hiddenColumns).isNotEmpty ||
        b.hiddenColumns.difference(a.hiddenColumns).isNotEmpty ||
        a.hiddenRows.difference(b.hiddenRows).isNotEmpty ||
        b.hiddenRows.difference(a.hiddenRows).isNotEmpty ||
        a.widths.entries.any((w) => ((b!.widths[w.key] ?? -100) - w.value).abs() > 1)) {
      sized.add(a.name);
    }
  }
  String some(List<String> all) => all.take(4).join(', ') + (all.length > 4 ? '…' : '');
  String cells(int n) => n == 1 ? '1 cell' : '$n cells';
  return [
    if (changed.isNotEmpty) '${cells(changed.length)} would change: ${some(changed)}',
    if (formatted.isNotEmpty) 'the number format of ${cells(formatted.length)} (${some(formatted)})',
    if (sized.isNotEmpty) 'column widths or hidden rows and columns on ${some(sized)}',
    if (renamed.isNotEmpty) 'sheet names (${some(renamed)})',
    if (hidden.isNotEmpty) 'which sheets are hidden (${some(hidden)})',
  ];
}
