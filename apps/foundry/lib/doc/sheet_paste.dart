// Tables that go into cells: tab separated text and HTML from other programs,
// and what is handed to LibreOffice to paste. No Flutter, no engine.
//
// Cells are pasted as SYLK: LibreOffice reads it without asking anything, keeps
// how the cells look, undoes the whole block in one step, and takes a formula
// written as text for text.

const sylkType = 'application/x-openoffice-sylk;windows_formatname="Sylk"';

/// Tab separated text as rows. A field in quotes may hold tabs and new lines.
List<List<String>> tableOfText(String text) {
  final t = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final rows = <List<String>>[];
  var row = <String>[];
  var i = 0;
  while (i < t.length) {
    String? field;
    if (t[i] == '"') {
      // Quoted only if the closing quote ends the field: 6" nails is not.
      final quoted = RegExp(r'"((?:[^"]|"")*)"(?=\t|\n|$)').matchAsPrefix(t, i);
      if (quoted != null) {
        field = quoted[1]!.replaceAll('""', '"');
        i = quoted.end;
      }
    }
    if (field == null) {
      var end = i;
      while (end < t.length && t[end] != '\t' && t[end] != '\n') {
        end++;
      }
      field = t.substring(i, end);
      i = end;
    }
    row.add(field);
    if (i >= t.length) break;
    if (t[i] == '\n') {
      rows.add(row);
      row = [];
    } else if (i == t.length - 1) {
      row.add('');
    }
    i++;
  }
  if (row.isNotEmpty) rows.add(row);
  return rows;
}

/// Whether [text] is more than one cell's worth.
bool isTable(String text) => text.contains('\t') || text.trimRight().contains('\n');

const _entities = {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' '};

String _cellText(String html) {
  var s = html
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'<br\b[^>]*>|</(p|div|li)>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAllMapped(RegExp(r'&(#x[0-9a-fA-F]{1,6}|#\d{1,7}|[a-zA-Z]+);'), (m) {
    final e = m[1]!;
    if (!e.startsWith('#')) return _entities[e] ?? m[0]!;
    final n = e.startsWith('#x') ? int.parse(e.substring(2), radix: 16) : int.parse(e.substring(1));
    return n > 0x10FFFF ? '' : String.fromCharCode(n == 160 ? 32 : n);
  });
  return s.split('\n').map((l) => l.trim()).join('\n').trim();
}

/// The first table of an HTML page as rows, or null if it has none. A merged
/// cell's words are in its first cell, the rest are left empty.
List<List<String>>? tableOfHtml(String html) {
  final clean = html.replaceAll(RegExp(r'<!--.*?-->|<(script|style)\b[^>]*>.*?</\1>', dotAll: true, caseSensitive: false), '');
  final rows = <List<String>>[];
  final taken = <int, Set<int>>{}; // cells a merge from above covers
  final tags = RegExp(r'<(/?)(table|tr|td|th)\b([^>]*)>', caseSensitive: false);
  var depth = 0, column = 0;
  int? start;
  var rowSpan = 1, columnSpan = 1;
  int span(String attributes, String name) =>
      (int.tryParse(RegExp('\\b$name\\s*=\\s*["\']?(\\d+)', caseSensitive: false).firstMatch(attributes)?[1] ?? '') ?? 1).clamp(1, 1000);
  void close(int at) {
    if (start == null) return;
    final row = rows.last, r = rows.length - 1;
    while (taken[r]?.contains(column) ?? false) {
      row.add('');
      column++;
    }
    row.add(_cellText(clean.substring(start!, at)));
    for (var i = 1; i < columnSpan; i++) {
      row.add('');
    }
    for (var down = 1; down < rowSpan; down++) {
      (taken[r + down] ??= {}).addAll([for (var i = 0; i < columnSpan; i++) column + i]);
    }
    column += columnSpan;
    start = null;
  }

  for (final m in tags.allMatches(clean)) {
    final end = m[1] == '/', tag = m[2]!.toLowerCase();
    if (tag == 'table') {
      if (end && depth == 1) {
        close(m.start);
        break;
      }
      depth += end ? -1 : 1;
    } else if (depth != 1) {
      continue; // a table inside a cell is that cell's words
    } else if (tag == 'tr') {
      close(m.start);
      if (!end) {
        rows.add([]);
        column = 0;
      }
    } else {
      close(m.start);
      if (!end && rows.isNotEmpty) {
        start = m.end;
        rowSpan = span(m[3]!, 'rowspan');
        columnSpan = span(m[3]!, 'colspan');
      }
    }
  }
  rows.removeWhere((r) => r.isEmpty);
  return rows.isEmpty ? null : rows;
}

/// What a pasted word stands for: a number and the format that shows it as it
/// was written, or itself. Read as Excel reads it in the engine's language.
(num?, String?) cellValue(String word) {
  final t = word.trim();
  num? number(String s) {
    // More digits than a number holds: an account or card number, kept as text.
    if (s.replaceAll(RegExp(r'[^0-9]'), '').length > 15) return null;
    return num.tryParse(s);
  }

  if (RegExp(r'^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?$').hasMatch(t)) {
    return (number(t), null);
  }
  var m = RegExp(r'^([+-]?)([$€£₹]?)(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?(%?)$').firstMatch(t);
  if (m != null) {
    final sign = m[2]!, percent = m[5]!.isNotEmpty, decimals = m[4] == null ? '' : '.00';
    if (sign.isNotEmpty && percent) return (null, null);
    final n = number('${m[1]}${m[3]!.replaceAll(',', '')}${m[4] ?? ''}');
    if (n == null) return (null, null);
    if (percent) return (n / 100, '0$decimals%');
    if (sign.isNotEmpty) return (n, '${sign == r'$' ? r'$' : '"$sign"'}#,##0$decimals');
    return (n, '#,##0$decimals');
  }
  (num?, String?) date(int y, int month, int day, String format) {
    final d = DateTime.utc(y, month, day);
    if (d.month != month || d.day != day || y < 1900) return (null, null);
    return (d.difference(DateTime.utc(1899, 12, 30)).inDays, format);
  }

  m = RegExp(r'^(\d{4})-(\d\d)-(\d\d)$').firstMatch(t);
  if (m != null) return date(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), 'YYYY-MM-DD');
  m = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(t);
  if (m != null) return date(int.parse(m[3]!), int.parse(m[1]!), int.parse(m[2]!), 'M/D/YYYY');
  m = RegExp(r'^([01]?\d|2[0-3]):([0-5]\d)(:[0-5]\d)?$').firstMatch(t);
  if (m != null) {
    final seconds = int.parse(m[1]!) * 3600 + int.parse(m[2]!) * 60 + int.parse(m[3]?.substring(1) ?? '0');
    return (seconds / 86400, m[3] == null ? 'HH:MM' : 'HH:MM:SS');
  }
  return (null, null);
}

/// Whether pasted words may be made a formula, as Excel makes them: one that
/// reaches outside the workbook (another file, the network, another program)
/// stays the words it is.
bool safeFormula(String word) =>
    word.length > 1 &&
    word.length <= 8192 &&
    word.startsWith('=') &&
    !RegExp(r'''(DDE|WEBSERVICE|HYPERLINK|FILTERXML|RTD|CALL|REGISTER|EXEC|INDIRECT)\s*\(|://|\||\[|file:|\\\\|\.(xlsx?m?|od[st]|csv)\b''', caseSensitive: false).hasMatch(word);

/// [rows] as a block of [columns] by [height] cells: a cell with nothing for it
/// is emptied.
String sylk(List<List<String>> rows, int columns, int height) {
  final formats = <String>[];
  final cells = StringBuffer();
  for (var r = 0; r < height; r++) {
    for (var c = 0; c < columns; c++) {
      final word = r < rows.length && c < rows[r].length ? rows[r][c] : '';
      final (number, format) = cellValue(word);
      final at = 'C;Y${r + 1};X${c + 1};K';
      if (number == null) {
        // Nothing in a cell's words may end a field or a record.
        final text = word
            .replaceAll(RegExp(r'[\x00-\x08\x0B-\x1F\x7F]'), '')
            .replaceAll(';', ';;')
            .replaceAll('\n', '\x1b :');
        cells.write('$at"$text"\r\n');
      } else {
        if (format != null) {
          var i = formats.indexOf(format);
          if (i < 0) {
            formats.add(format);
            i = formats.length - 1;
          }
          cells.write('F;P${i + 1};FG0G;X${c + 1};Y${r + 1}\r\n');
        }
        cells.write('$at$number\r\n');
      }
    }
  }
  return 'ID;PCALCOOO32\r\nP;PGeneral\r\n${[for (final f in formats) 'P;P$f\r\n'].join()}${cells}E\r\n';
}
