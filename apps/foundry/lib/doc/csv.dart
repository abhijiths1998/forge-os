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

  /// Numbers are read, dates and formulas stay the words they are.
  String get importOptions => '${separator.codeUnitAt(0)},34,76,1,,$_language,false,false,false,false,false,0,false';

  String get exportOptions => '${separator.codeUnitAt(0)},34,76,1,,$_language,false,false,true';

  /// What LibreOffice wrote (UTF-8, one new line a row) as this file is
  /// written. [changed]: the encoding cannot hold some character, so it is
  /// UTF-8 instead.
  (Uint8List, {bool changed}) write(List<int> made) {
    var text = utf8.decode(made);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    // LibreOffice writes a number as it shows it, with a point: it goes back
    // with the comma it came with. A quoted field is words and stays.
    if (decimalComma) {
      final s = RegExp.escape(separator);
      text = text.replaceAllMapped(RegExp('"(?:[^"]|"")*"|(?<=^|$s|\\n)-?\\d+\\.\\d+(?=$s|\\n|\$)'),
          (m) => m[0]!.startsWith('"') ? m[0]! : m[0]!.replaceFirst('.', ','));
    }
    if (separatorLine) text = 'sep=$separator\n$text';
    if (crlf) text = text.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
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
}
