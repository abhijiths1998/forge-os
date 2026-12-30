// What a .csv file is written in: its separator, encoding and line ends. It is
// read off the file when it is opened and kept when it is saved. No Flutter.
import 'dart:convert';
import 'dart:typed_data';

enum CsvEncoding { utf8, utf16le, utf16be, windows1252 }

/// Windows-1252's characters for 0x80 to 0x9F; 0 where it has none.
const _high = [
  0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0, //
  0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178,
];

class Csv {
  const Csv({
    this.separator = ',',
    this.encoding = CsvEncoding.utf8,
    this.bom = false,
    this.crlf = false,
    this.decimalComma = false,
    this.separatorLine = false,
  });

  final String separator;
  final CsvEncoding encoding;
  final bool bom, crlf, decimalComma;

  /// Excel's own first line, "sep=;".
  final bool separatorLine;

  static Csv read(List<int> bytes) {
    var encoding = CsvEncoding.utf8;
    var bom = false;
    if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
      bom = true;
    } else if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      (encoding, bom) = (CsvEncoding.utf16le, true);
    } else if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      (encoding, bom) = (CsvEncoding.utf16be, true);
    } else {
      try {
        utf8.decode(bytes);
      } on FormatException {
        encoding = CsvEncoding.windows1252;
      }
    }
    var text = Csv(encoding: encoding).decode(bytes);
    final crlf = text.contains('\r\n');
    final declared = RegExp(r'^sep=(.)\r?\n').firstMatch(text);
    if (declared != null) text = text.substring(declared.end);
    final rows = _sample(text);
    var separator = declared?[1];
    if (separator == null || !',;\t|'.contains(separator)) {
      // The one that splits the most lines into the same number of fields.
      separator = ',';
      var best = (0, 0);
      for (final s in [',', ';', '\t', '|']) {
        final counts = <int, int>{};
        for (final row in rows) {
          final n = _split(row, s).length - 1;
          if (n > 0) counts[n] = (counts[n] ?? 0) + 1;
        }
        for (final e in counts.entries) {
          if (e.value > best.$1 || e.value == best.$1 && e.key > best.$2) {
            best = (e.value, e.key);
            separator = s;
          }
        }
      }
    }
    var comma = false, point = false;
    if (separator != ',') {
      for (final row in rows) {
        for (final field in _split(row, separator!)) {
          if (RegExp(r'^\s*-?(\d{1,3}(\.\d{3})+|\d+),\d+\s*$').hasMatch(field)) comma = true;
          if (RegExp(r'^\s*-?\d+\.\d{1,2}\s*$').hasMatch(field)) point = true;
        }
      }
    }
    return Csv(separator: separator!, encoding: encoding, bom: bom, crlf: crlf, decimalComma: comma && !point, separatorLine: declared != null);
  }

  /// The first lines, a quoted field's new lines being part of its line.
  static List<String> _sample(String text) {
    final rows = <String>[];
    var quoted = false, from = 0;
    for (var i = 0; i < text.length && rows.length < 100; i++) {
      final c = text[i];
      if (c == '"') quoted = !quoted;
      if (c == '\n' && !quoted) {
        rows.add(text.substring(from, i).replaceAll('\r', ''));
        from = i + 1;
      }
    }
    if (rows.length < 100 && from < text.length) rows.add(text.substring(from));
    return rows;
  }

  static List<String> _split(String row, String separator) {
    final out = <String>[];
    var quoted = false, from = 0;
    for (var i = 0; i < row.length; i++) {
      if (row[i] == '"') quoted = !quoted;
      if (row[i] == separator && !quoted) {
        out.add(row.substring(from, i));
        from = i + 1;
      }
    }
    return out..add(row.substring(from));
  }

  /// The file's words, without its mark.
  String decode(List<int> bytes) {
    switch (encoding) {
      case CsvEncoding.utf8:
        var s = utf8.decode(bytes, allowMalformed: true);
        if (s.startsWith('\uFEFF')) s = s.substring(1);
        return s;
      case CsvEncoding.windows1252:
        return String.fromCharCodes([for (final b in bytes) b >= 0x80 && b < 0xA0 && _high[b - 0x80] != 0 ? _high[b - 0x80] : b]);
      case CsvEncoding.utf16le || CsvEncoding.utf16be:
        final little = encoding == CsvEncoding.utf16le;
        final marked = bytes.length >= 2 && (bytes[0] == 0xFF || bytes[0] == 0xFE);
        return String.fromCharCodes([
          for (var i = marked ? 2 : 0; i + 1 < bytes.length; i += 2) little ? bytes[i] | bytes[i + 1] << 8 : bytes[i] << 8 | bytes[i + 1],
        ]);
    }
  }

  /// What LibreOffice is given to read: UTF-8, without the "sep=" line.
  Uint8List forEngine(List<int> bytes) {
    var text = decode(bytes);
    if (separatorLine) text = text.substring(text.indexOf('\n') + 1);
    return utf8.encode(text);
  }

  int get _language => decimalComma ? 1031 : 1033;

  /// Numbers are read, dates and formulas stay the words they are. The
  /// columns in [text], counted from 1, are not read at all: taken as they are.
  String importOptions([Iterable<int> text = const []]) =>
      '${separator.codeUnitAt(0)},34,76,1,${text.map((c) => '$c/2').join('/')},$_language,false,false,false,false,false,0,false';

  /// What a number would lose of [value]: leading zeros or "+", digits past
  /// fifteen, its look as a code; or a date guessed from half of one.
  bool mustStayText(String value) {
    final v = value.trim();
    if (v.isEmpty) return false;
    if (RegExp(r'^(\d{4}-\d\d-\d\d|\d{1,2}([-/.])\d{1,2}\2\d{4})$').hasMatch(v)) return false;
    if (v.startsWith('+') || RegExp(r'^-?0\d').hasMatch(v) && !v.contains(':')) return true;
    if (RegExp(r'^-?[\d.,]+$').hasMatch(v) && v.replaceAll(RegExp(r'[^0-9]'), '').replaceFirst(RegExp('^0+'), '').length > 15) return true;
    if (RegExp(r'^-?\d+([.,]\d+)?[eE][-+]?\d+$').hasMatch(v)) return true;
    if (RegExp(r'^\d{1,4}([-/]\d{1,4}){1,2}$|^\d+ \d+/\d+$').hasMatch(v)) return true;
    if (decimalComma && RegExp(r'^\d{1,2}\.\d{1,2}\.(\d\d)?$|^\d{1,2}\.\d{1,2}$').hasMatch(v)) return true;
    const month = '(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.?';
    return RegExp('^(\\d{1,2}[- ]?$month([- ]?\\d{1,4})?|$month[- ]?\\d{1,4}(,? \\d{4})?)\$', caseSensitive: false).hasMatch(v);
  }

  /// What of [bytes] needs telling to LibreOffice: the columns (from 1) to be
  /// taken as text, and the runs of numbers whose closing zeros only a number
  /// format keeps, as (column, first row, last row, decimals).
  /// [kept] has, for each column kept as text though a number could be read
  /// from it, the first value that would have changed.
  ({List<int> text, List<(int, int, int, int)> decimals, Map<int, String> kept}) look(List<int> bytes) {
    var content = decode(bytes);
    if (separatorLine) content = content.substring(content.indexOf('\n') + 1);
    final number = RegExp('^-?\\d+${decimalComma ? ',' : r'\.'}(\\d+)\$');
    final text = <int>{}, zeros = <int>{};
    final kept = <int, String>{};
    final columns = <int, List<(int, int)>>{};
    var row = 0;
    for (final record in records(content, separator)) {
      row++;
      for (var c = 0; c < record.fields.length; c++) {
        final v = _value(record.fields[c]);
        if (mustStayText(v)) {
          text.add(c + 1);
          if (asNumber(v) != null) kept[c + 1] ??= v.trim();
        }
        final m = number.firstMatch(v);
        if (m != null) {
          (columns[c + 1] ??= []).add((row, m[1]!.length));
          if (v.endsWith('0')) zeros.add(c + 1);
        }
      }
    }
    final runs = <(int, int, int, int)>[];
    for (final c in zeros.difference(text)) {
      for (final (at, places) in columns[c]!) {
        if (runs.isNotEmpty && runs.last.$1 == c && runs.last.$3 == at - 1 && runs.last.$4 == places) {
          runs.last = (c, runs.last.$2, at, places);
        } else {
          runs.add((c, at, at, places));
        }
      }
    }
    return (text: text.toList()..sort(), decimals: runs, kept: kept);
  }

  /// The number [value] would be, or null if it is not one.
  double? asNumber(String value) {
    final v = value.trim();
    final point = decimalComma ? ',' : r'\.';
    if (!RegExp('^[-+]?\\d+($point\\d+)?([eE][-+]?\\d+)?\$').hasMatch(v)) return null;
    return double.tryParse(v.replaceFirst(',', '.'));
  }

  static String _value(String raw) => raw.length > 1 && raw.startsWith('"') && raw.endsWith('"') ? raw.substring(1, raw.length - 1).replaceAll('""', '"') : raw;

  /// Each line's fields as they are written, quotes and all, and its line end.
  static List<({List<String> fields, String end})> records(String text, String separator) {
    final out = <({List<String> fields, String end})>[];
    final sep = separator.codeUnitAt(0);
    var fields = <String>[];
    var i = 0, from = 0;
    while (i < text.length) {
      var c = text.codeUnitAt(i);
      if (c == 34 && i == from) {
        for (i++; i < text.length; i++) {
          if (text.codeUnitAt(i) != 34) continue;
          if (i + 1 < text.length && text.codeUnitAt(i + 1) == 34) {
            i++;
          } else {
            i++;
            break;
          }
        }
        continue;
      }
      if (c == sep) {
        fields.add(text.substring(from, i));
        from = ++i;
      } else if (c == 10 || c == 13) {
        fields.add(text.substring(from, i));
        final end = c == 13 && i + 1 < text.length && text.codeUnitAt(i + 1) == 10 ? '\r\n' : text[i];
        out.add((fields: fields, end: end));
        fields = [];
        from = i += end.length;
      } else {
        i++;
      }
    }
    if (from < text.length || fields.isNotEmpty) out.add((fields: fields..add(text.substring(from)), end: ''));
    return out;
  }

  String get exportOptions => '${separator.codeUnitAt(0)},34,76,1,,$_language,false,false,true';

  /// What LibreOffice wrote (UTF-8, one new line a row) as this file is
  /// written. With [original], the file as it was opened, and [base], what
  /// LibreOffice wrote of it before anything was changed, every field nobody
  /// changed is written byte for byte as it was. [changed]: the encoding
  /// cannot hold some character, so it is UTF-8 instead.
  (Uint8List, {bool changed}) write(List<int> made, {List<int>? original, List<int>? base}) {
    String words(List<int> b) {
      final t = utf8.decode(b);
      return t.startsWith('\uFEFF') ? t.substring(1) : t;
    }

    String? text;
    if (original != null && base != null) {
      var was = decode(original), first = '';
      if (separatorLine) {
        first = was.substring(0, was.indexOf('\n') + 1);
        was = was.substring(first.length);
      }
      final merged = _merge(records(was, separator), records(words(base), separator), records(words(made), separator));
      if (merged != null) text = first + merged;
    }
    if (text == null) {
      // A quoted field is words and keeps its points.
      text = words(made);
      if (decimalComma) {
        final s = RegExp.escape(separator);
        text = text.replaceAllMapped(RegExp('"(?:[^"]|"")*"|(?<=^|$s|\\n)-?\\d+\\.\\d+(?=$s|\\n|\$)'),
            (m) => m[0]!.startsWith('"') ? m[0]! : m[0]!.replaceFirst('.', ','));
      }
      if (separatorLine) text = 'sep=$separator\n$text';
      if (crlf) text = text.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
    }
    switch (encoding) {
      case CsvEncoding.utf8:
        return (Uint8List.fromList([if (bom) ...[0xEF, 0xBB, 0xBF], ...utf8.encode(text)]), changed: false);
      case CsvEncoding.windows1252:
        final out = <int>[];
        for (final c in text.runes) {
          final at = _high.indexOf(c);
          if (at >= 0 && c != 0) {
            out.add(0x80 + at);
          } else if (c < 0x80 || c >= 0xA0 && c < 0x100 || c < 0xA0 && _high[c - 0x80] == 0) {
            out.add(c);
          } else {
            return (Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(text)]), changed: true);
          }
        }
        return (Uint8List.fromList(out), changed: false);
      case CsvEncoding.utf16le || CsvEncoding.utf16be:
        final little = encoding == CsvEncoding.utf16le;
        final out = Uint8List(2 + text.length * 2);
        var i = 0;
        for (final u in [0xFEFF, ...text.codeUnits]) {
          out[i++] = little ? u & 0xFF : u >> 8;
          out[i++] = little ? u >> 8 : u & 0xFF;
        }
        return (out, changed: false);
    }
  }

  /// [was] with what differs between [base] and [made] put in, or null when
  /// the lines of [base] cannot be those of [was].
  String? _merge(List<({List<String> fields, String end})> was, List<({List<String> fields, String end})> base,
      List<({List<String> fields, String end})> made) {
    if (base.length > was.length) return null;
    final b = [for (final r in base) r.fields], n = [for (final r in made) r.fields];
    // LibreOffice leaves off the empty lines a file ends in.
    if (n.length >= b.length) {
      while (n.length < was.length) {
        n.add(const []);
      }
    }
    while (b.length < was.length) {
      b.add(const []);
    }
    String key(List<String> f) {
      var length = f.length;
      while (length > 0 && f[length - 1].isEmpty) {
        length--;
      }
      return f.take(length).join('\u0000');
    }

    final usual = crlf ? '\r\n' : '\n';
    final out = <String>[], ends = <String>[];
    void put(int? i, int j) {
      final old = i == null ? const <String>[] : was[i].fields;
      final before = i == null ? const <String>[] : b[i];
      final now = n[j];
      var length = old.length;
      final fields = <String>[];
      for (var c = 0; c < old.length || c < now.length; c++) {
        final a = c < before.length ? before[c] : '', z = c < now.length ? now[c] : '';
        final kept = c < old.length ? old[c] : '';
        if (i != null && a == z) {
          fields.add(kept);
          continue;
        }
        var field = z;
        if (decimalComma && RegExp(r'^-?\d+\.\d+$').hasMatch(field)) field = field.replaceFirst('.', ',');
        if (crlf) field = field.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
        if (kept.startsWith('"') && !field.startsWith('"') && field.isNotEmpty) field = '"${field.replaceAll('"', '""')}"';
        fields.add(field);
        if (field.isNotEmpty && c >= length) length = c + 1;
      }
      out.add(fields.take(length).join(separator));
      ends.add(i == null ? usual : was[i].end);
    }

    for (final (i, j) in pairs([for (final f in b) key(f)], [for (final f in n) key(f)])) {
      if (j != null) put(i, j);
    }
    final text = StringBuffer();
    for (var i = 0; i < out.length; i++) {
      text.write(out[i]);
      text.write(i == out.length - 1 ? (was.isEmpty ? usual : was.last.end) : (ends[i].isEmpty ? usual : ends[i]));
    }
    return text.toString();
  }

  /// The lines of [a] beside those of [b], in order: the same line, a changed
  /// one, or (null on one side) one taken out or put in. The shortest such
  /// account (Myers); past a few thousand differences, line by line.
  static List<(int?, int?)> pairs(List<String> a, List<String> b) {
    var head = 0;
    while (head < a.length && head < b.length && a[head] == b[head]) {
      head++;
    }
    var tail = 0;
    while (tail < a.length - head && tail < b.length - head && a[a.length - 1 - tail] == b[b.length - 1 - tail]) {
      tail++;
    }
    final n = a.length - head - tail, m = b.length - head - tail;
    final same = <(int, int)>[];
    final trace = <Int32List>[];
    var found = false;
    for (var d = 0; d <= n + m && d <= 3000 && !found; d++) {
      final v = Int32List(2 * d + 1);
      trace.add(v);
      for (var k = -d; k <= d; k += 2) {
        var x = 0;
        if (d > 0) {
          final p = trace[d - 1];
          x = k == -d || k != d && p[k - 1 + d - 1] < p[k + 1 + d - 1] ? p[k + 1 + d - 1] : p[k - 1 + d - 1] + 1;
        }
        while (x < n && x - k < m && a[head + x] == b[head + x - k]) {
          x++;
        }
        v[k + d] = x;
        if (x >= n && x - k >= m) {
          found = true;
          break;
        }
      }
    }
    if (found) {
      var x = n, y = m;
      for (var d = trace.length - 1; d >= 0; d--) {
        final k = x - y;
        var px = 0, py = 0, sx = 0;
        if (d > 0) {
          final p = trace[d - 1];
          final down = k == -d || k != d && p[k - 1 + d - 1] < p[k + 1 + d - 1];
          px = down ? p[k + 1 + d - 1] : p[k - 1 + d - 1];
          py = px - (down ? k + 1 : k - 1);
          sx = down ? px : px + 1;
        }
        while (x > sx && y > sx - k) {
          same.add((head + --x, head + --y));
        }
        x = px;
        y = py;
      }
    }
    final out = <(int?, int?)>[for (var i = 0; i < head; i++) (i, i)];
    var x = head, y = head;
    void gap(int toX, int toY) {
      while (x < toX || y < toY) {
        out.add((x < toX ? x++ : null, y < toY ? y++ : null));
      }
    }

    for (final (i, j) in same.reversed) {
      gap(i, j);
      out.add((x++, y++));
    }
    gap(a.length - tail, b.length - tail);
    for (var i = 0; i < tail; i++) {
      out.add((x++, y++));
    }
    return out;
  }
}
