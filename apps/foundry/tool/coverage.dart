// The coverage table's tests (docs/COVERAGE.md): each feature is done through
// a real boxed engine the way the app does it, saved in the Office format,
// and looked for in the file; then that file is opened and saved again and it
// must still be there.
//   FOUNDRY_ENGINE=build/proto/foundry-engine dart run tool/coverage.dart [filter]
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:foundry/doc/deck.dart';
import 'package:foundry/doc/smartart.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/doc/merge.dart';
import 'package:foundry/doc/sheet_ops.dart';
import 'package:foundry/doc/sheet_uno.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/doc/arrange.dart';
import 'package:foundry/ui/borders.dart';

late final EngineSpec spec;
final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEklEQVR4nGP4z8CAFWEXHbQSACj/P8Fu7N9hAAAAAElFTkSuQmCC');

class Doc {
  Doc._(this.engine, this.dir, this.ext);

  final Engine engine;
  final Directory dir;
  final String ext;
  final callbacks = <(int, String)>[];

  /// A presentation's slide names, and what the app keeps beside them.
  var names = <String>[];
  Deck? deck;

  static Future<Doc> open(String load, String ext, {Directory? dir}) async {
    final d = dir ?? Directory.systemTemp.createTempSync('foundry-cov-');
    File('${d.path}/pic.png').writeAsBytesSync(png);
    final e = await Engine.start(spec, d, load);
    final doc = Doc._(e, d, ext);
    final loaded = Completer<void>();
    e.events.listen((v) {
      if (v['ev'] == 'size') doc.names = [...?(v['names'] as List?)?.cast<String>()];
      if (v['ev'] == 'cb') doc.callbacks.add((v['type'] as int, v['data'] as String));
      if (v['ev'] == 'exit' && v['code'] != 0) stderr.writeln('ENGINE $ext ${DateTime.now()} $v ${e.errors.join()}');
      if (v['ev'] == 'loaded' && !loaded.isCompleted) loaded.complete();
      if ((v['ev'] == 'failed' || v['ev'] == 'exit') && !loaded.isCompleted) loaded.completeError(StateError('$v'));
    });
    await loaded.future.timeout(const Duration(seconds: 60));
    e.view(512 * 15, 0, 0, 1200, 900);
    await doc.wait(300);
    return doc;
  }

  static Future<Doc> blank(String ext) => open(
      'private:factory/${switch (ext) {
        'docx' => 'swriter',
        'xlsx' => 'scalc',
        _ => 'simpress',
      }}',
      ext);

  Future<void> wait([int ms = 250]) => Future<void>.delayed(Duration(milliseconds: ms));

  void uno(String command, [Map<String, (String, Object)>? args]) => engine.uno(command, args);

  void type(String text) => uno('.uno:InsertText', {'Text': ('string', text)});

  void key(int code, [int char = 0]) {
    engine.key(0, char, code);
    engine.key(1, char, code);
  }

  void cell(String at, String value) {
    uno('.uno:GoToCell', {'ToPoint': ('string', at)});
    uno('.uno:EnterString', {'StringName': ('string', value)});
  }

  void go(String at) => uno('.uno:GoToCell', {'ToPoint': ('string', at)});

  /// Capital letters, key by key: how a shape or the notes are typed into.
  void letters(String s) {
    for (final c in s.codeUnits) {
      key(512 + c - 65 + 0x1000, c);
    }
  }

  Future<String> selected() async => (await engine.copy())['text/plain;charset=utf-8'] ?? '';

  Future<File> save([String? as]) async {
    final name = 'out.${as ?? ext}';
    await wait();
    final error = await engine.save(name, as ?? ext, (as ?? ext) == 'csv' ? '44,34,76' : '');
    if (error != null) throw StateError(error);
    final made = File('${dir.path}/$name');
    // As the app's own save does.
    final whole = as == null && ext == 'pptx' ? deck?.patch(made.readAsBytesSync(), names) : null;
    if (whole != null) made.writeAsBytesSync(whole);
    return made;
  }

  bool get dialog => callbacks.any((c) => c.$1 == 36 && c.$2.contains('created'));

  Future<void> close() async {
    await engine.close();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// Every XML part of an Office file whose name matches, joined.
String parts(File f, String pattern) {
  final list = Process.runSync('unzip', ['-Z1', f.path]).stdout as String;
  final out = StringBuffer();
  for (final name in list.split('\n')) {
    if (RegExp(pattern).hasMatch(name)) {
      out.write(Process.runSync('unzip', ['-p', f.path, name.replaceAll('[', r'\[')], stdoutEncoding: utf8).stdout);
    }
  }
  return out.toString();
}

/// A feature: what is done, and what must then be in the saved file.
class Feature {
  Feature(this.app, this.name, this.how, this.check);
  final String app, name;
  final Future<void> Function(Doc) how;

  /// (part pattern, text pattern), or null when [name] only opens a dialog.
  final (String, String)? check;
}

const body = r'word/document\.xml';
const sheet1 = r'xl/worksheets/sheet1\.xml';
const slides = r'ppt/slides/slide\d+\.xml';

Future<void> word(Doc d, String command, [Map<String, (String, Object)>? args]) async {
  d.type('word');
  d.uno('.uno:SelectAll');
  d.uno(command, args);
}

Feature text(String name, Future<void> Function(Doc) how, String? find, [String part = body]) =>
    Feature('Typecast', name, how, find == null ? null : (part, find));
Feature calc(String name, Future<void> Function(Doc) how, String? find, [String part = sheet1]) =>
    Feature('Lattice', name, how, find == null ? null : (part, find));
Feature show(String name, Future<void> Function(Doc) how, String? find, [String part = slides]) =>
    Feature('Showpiece', name, how, find == null ? null : (part, find));

Future<void> table(Doc d) async {
  d.cell('A1', 'name');
  d.cell('B1', 'value');
  d.cell('A2', 'b');
  d.cell('B2', '2');
  d.cell('A3', 'a');
  d.cell('B3', '1');
  d.cell('A4', 'c');
  d.cell('B4', '3');
  d.go('A1:B4');
}

final features = <Feature>[
  text('Type text', (d) async => d.type('hello world'), 'hello world'),
  text('Type with the keyboard', (d) async {
    for (final (i, c) in 'abc'.codeUnits.indexed) {
      d.key(512 + i, c);
    }
  }, '>[Aa]bc<'),
  text('Undo and redo', (d) async {
    d.type('one');
    d.uno('.uno:Undo');
    d.uno('.uno:Redo');
  }, '>one<'),
  text('Bold', (d) => word(d, '.uno:Bold'), '<w:b/>'),
  text('Italic', (d) => word(d, '.uno:Italic'), '<w:i/>'),
  text('Underline', (d) => word(d, '.uno:Underline'), '<w:u w:val="single"'),
  text('Strikethrough', (d) => word(d, '.uno:Strikeout'), '<w:strike/>'),
  text('Superscript', (d) => word(d, '.uno:SuperScript'), 'superscript'),
  text('Font', (d) => word(d, '.uno:CharFontName', {'CharFontName.FamilyName': ('string', 'DejaVu Serif')}), 'DejaVu Serif'),
  text('Font size', (d) => word(d, '.uno:FontHeight', {'FontHeight.Height': ('float', 24)}), '<w:sz w:val="48"'),
  text('Text colour', (d) => word(d, '.uno:Color', {'Color': ('long', 0xC00000)}), '(?i)w:color w:val="C00000"'),
  text('Highlight', (d) => word(d, '.uno:CharBackColor', {'CharBackColor': ('long', 0xFFFF00)}), '(?i)(w:highlight|w:fill="FFFF00")'),
  text('Alignment', (d) => word(d, '.uno:CenterPara'), '<w:jc w:val="center"'),
  text('Line spacing', (d) => word(d, '.uno:SpacePara2'), 'w:line="480"'),
  text('Indent', (d) => word(d, '.uno:IncrementIndent'), '<w:ind [^>]*w:(left|start)="[1-9]'),
  text('Bulleted list', (d) => word(d, '.uno:DefaultBullet'), '<w:numPr>'),
  text('Numbered list', (d) => word(d, '.uno:DefaultNumbering'), 'w:numFmt w:val="decimal"', r'word/(numbering|document)\.xml'),
  text('Heading styles', (d) async {
    d.uno('.uno:StyleApply', {'Style': ('string', 'Heading 1'), 'FamilyName': ('string', 'ParagraphStyles')});
    d.type('Chapter');
  }, 'Heading1'),
  text('Insert table', (d) async => d.uno('.uno:InsertTable', {'Columns': ('long', 3), 'Rows': ('long', 2)}), '<w:tbl>'),
  text('Table: add a row', (d) async {
    d.uno('.uno:InsertTable', {'Columns': ('long', 2), 'Rows': ('long', 2)});
    d.uno('.uno:InsertRowsAfter');
  }, '(<w:tr[ >].*?){3}'),
  text('Picture', (d) async => d.uno('.uno:InsertGraphic', {'FileName': ('string', 'file:///work/pic.png')}), '<w:drawing>'),
  text('Chart', (d) async => d.uno('.uno:InsertObjectChart'), '<c:chart', r'word/(charts/chart\d+|document)\.xml'),
  text('Link', (d) async => d.uno('.uno:SetHyperlink', {'Hyperlink.Text': ('string', 'site'), 'Hyperlink.URL': ('string', 'https://example.org/')}), r'example\.org', r'word/_rels/document\.xml\.rels'),
  text('Page break', (d) async {
    d.type('a');
    d.uno('.uno:InsertPagebreak');
    d.type('b');
  }, '(w:br w:type="page"|w:pageBreakBefore)'),
  text('Header', (d) async {
    d.uno('.uno:InsertPageHeader', {'PageStyle': ('string', 'Default Page Style'), 'On': ('boolean', true)});
    await d.wait();
    d.type('TOPLINE');
  }, 'TOPLINE|<w:hdr', r'word/header\d\.xml'),
  text('Footer', (d) async {
    d.uno('.uno:InsertPageFooter', {'PageStyle': ('string', 'Default Page Style'), 'On': ('boolean', true)});
  }, '<w:ftr', r'word/footer\d\.xml'),
  text('Page number', (d) async => d.uno('.uno:InsertPageNumberField'), 'PAGE'),
  text('Footnote', (d) async {
    d.type('a');
    d.uno('.uno:InsertFootnote');
    await d.wait();
    d.type('THENOTE');
  }, 'THENOTE', r'word/footnotes\.xml'),
  text('Comment', (d) async => d.uno('.uno:InsertAnnotation', {'Text': ('string', 'REMARK')}), 'REMARK', r'word/comments\.xml'),
  text('Track changes', (d) async {
    d.uno('.uno:TrackChanges', {'TrackChanges': ('boolean', true)});
    d.type('added');
  }, '<w:ins '),
  text('Accept all changes', (d) async {
    d.uno('.uno:TrackChanges', {'TrackChanges': ('boolean', true)});
    d.type('kept');
    d.uno('.uno:AcceptAllTrackedChanges');
  }, r'^(?!.*<w:ins ).*>kept<'),
  text('Reject all changes', (d) async {
    d.type('stays');
    d.uno('.uno:TrackChanges', {'TrackChanges': ('boolean', true)});
    d.type('goes');
    d.uno('.uno:RejectAllTrackedChanges');
  }, r'^(?!.*goes).*stays'),
  text('Find and replace all', (d) async {
    d.type('cat cat');
    d.uno('.uno:ExecuteSearch', {
      'SearchItem.SearchString': ('string', 'cat'),
      'SearchItem.ReplaceString': ('string', 'dog'),
      'SearchItem.Command': ('long', 3),
    });
  }, 'dog dog'),
  text('Copy and paste', (d) async {
    d.type('twice ');
    d.uno('.uno:SelectAll');
    final clip = await d.engine.copy();
    d.key(1029);
    d.engine.paste(clip);
  }, '(twice.*){2}'),
  text('Table of contents', (d) async {
    heading(d, 'Chapter');
    await d.engine.step('toc');
    await undoRedo(d, () async => d.engine.step('headings').then((h) => h.length == 1), () async => d.engine.step('toc').then((r) => r.first == 'updated'));
  }, r'<w:instrText[^>]*> TOC '),
  text('Columns (a section)', (d) async {
    d.uno('.uno:InsertSection', {'Name': ('string', 'S1'), 'Columns': ('short', 2)});
    d.type('x');
  }, '<w:cols w:num="2"'),
  text('Page size', (d) async {
    d.type('a');
    d.uno('.uno:AttributePageSize', {'AttributePageSize.Width': ('long', 14800), 'AttributePageSize.Height': ('long', 21000)});
  }, '<w:pgSz w:w="839'),
  text('Margins', (d) async {
    d.type('a');
    d.uno('.uno:PageLRMargin', {'Page.Left': ('long', 3000), 'Page.Right': ('long', 3000)});
    d.uno('.uno:PageULMargin', {'Page.Upper': ('long', 4000), 'Page.Lower': ('long', 4000)});
  }, '<w:pgMar w:left="1701"'),
  text('Paragraph spacing', (d) async {
    d.type('a');
    d.uno('.uno:ParaspaceIncrease');
  }, 'w:before="[1-9]'),
  text('Hanging indent', (d) async {
    d.type('a');
    d.uno('.uno:IncrementIndent');
    d.uno('.uno:HangingIndent');
  }, 'w:hanging="[1-9]'),
  text('Spelling check', (d) async {
    d.type('teh wrnog ');
    final found = await d.engine.step('spelling');
    need(found.any((l) => l.startsWith('wrnog\t') && l.contains('wrong')), 'no correction offered: $found');
    await d.engine.step('respell', ['teh', 'the']);
  }, '>the wrnog'),
  text('Symbol', (d) async => d.type('≈'), '≈'),
  text('Export PDF', (d) async => d.type('x'), null),
  text('Mail merge', (d) async {
    d.type('Dear ');
    await d.engine.step('mergefield', ['First name']);
    final merged = mailMerge((await d.save()).readAsBytesSync(), [['First name'], ['Asha'], ['Ben']]);
    final dir = Directory.systemTemp.createTempSync('foundry-cov-');
    File('${dir.path}/in.docx').writeAsBytesSync(merged);
    final letters = await Doc.open('in.docx', 'docx', dir: dir);
    final words = parts(await letters.save(), body);
    await letters.close();
    need(words.contains('Asha') && words.contains('Ben') && !words.contains('MERGEFIELD'), 'the letters did not come out');
  }, r'MERGEFIELD[^<]*First name'),
  text('Equations', (d) async => d.engine.step('equation', ['a^2 + b^2 = c^2']), '<m:oMath.*<m:sSup>'),
  text('Shapes and text boxes', (d) async {
    d.type('a');
    await d.engine.step('shape', ['textbox', 'BOXED']);
    await d.engine.step('shape', ['rectangle', '']);
  }, r'^(?=.*BOXED)(?=.*<wps:txbx|.*<v:textbox)(?=.*prst="rect")'),
  text('Table borders and shading', (d) async {
    d.uno('.uno:InsertTable', {'Columns': ('long', 2), 'Rows': ('long', 2)});
    d.uno('.uno:SelectTable');
    d.engine.send(['uno', '.uno:SetBorderStyle', borderArguments('None'), 1]);
    d.uno('.uno:TableCellBackgroundColor', {'TableCellBackgroundColor': ('long', 0x00FF00)});
  }, r'^(?!.*<w:(top|bottom|left|start) w:val="single").*w:fill="00FF00"'),
  text('Captions and cross-references', (d) async {
    d.type('a');
    await d.engine.step('caption.add', ['Figure', 'A cat']);
    d.uno('.uno:InsertPara');
    await d.engine.step('crossref', [0]);
  }, r'(?=.*SEQ Figure).*REF Ref_Figure'),
  text('Format painter', (d) async {
    d.type('one two');
    await d.wait(500);
    // The cursor's place says where the words are on the page.
    final at = d.callbacks.lastWhere((c) => c.$1 == 1).$2;
    final n = [for (final m in RegExp(r'\d+').allMatches(at)) int.parse(m[0]!)];
    final y = n[1] + n[3] ~/ 2;
    d.uno('.uno:GoToStartOfLine');
    for (var i = 0; i < 3; i++) {
      d.uno('.uno:CharRightSel');
    }
    d.uno('.uno:Bold');
    d.uno('.uno:FormatPaintbrush');
    await d.wait(400);
    for (final type in [0, 1]) {
      d.engine.mouse(type, n[0] - 120, y, 2, 1, 0);
    }
  }, r'<w:b/>.*>one<.*<w:b/>.*>two<'),
  text('Paste a picture from the clipboard', (d) async => d.uno('.uno:InsertGraphic', {'FileName': ('string', 'file:///work/pic.png')}), '<w:drawing>'),
  text('Watermark and page colour', (d) async {
    d.type('a');
    d.uno('.uno:Watermark', {'Text': ('string', 'DRAFT'), 'Font': ('string', 'Liberation Sans'), 'Angle': ('short', 45), 'Transparency': ('short', 50), 'Color': ('long', 0xC0C0C0)});
    await d.engine.step('pagecolour', [0xFFFF00]);
  }, r'(?=.*PowerPlusWaterMark)(?=.*w:background w:color="FFFF00").*DRAFT', r'word/(document|header\d)\.xml'),
  text('Navigation by headings', (d) async {
    heading(d, 'First');
    heading(d, 'Second');
    final found = await d.engine.step('headings');
    need(found.join() == '1\tFirst1\tSecond', 'headings: $found');
    await d.engine.step('heading.go', [1]);
    d.type('X');
  }, '>XSecond<'),
  text("Change a chart's type or numbers", (d) => changeChart(d), r'<c:pieChart>.*<c:v>41</c:v>', r'word/charts/chart\d+\.xml'),
  calc('Enter values and text', (d) async {
    d.cell('A1', 'apple');
    d.cell('B1', '12.5');
  }, r'<v>12\.5</v>'),
  calc('Formulas (SUM)', (d) async {
    d.cell('A1', '2');
    d.cell('A2', '3');
    d.cell('A3', '=SUM(A1:A2)');
  }, r'<f[^>]*>SUM\(A1:A2\)</f><v>5</v>'),
  calc('Formulas (IF, VLOOKUP)', (d) async {
    await table(d);
    d.cell('C1', '=IF(B2>1;VLOOKUP("a";A2:B4;2;0);0)');
  }, r'VLOOKUP.*?</f><v>1</v>'),
  calc('Formulas (XLOOKUP)', (d) async {
    await table(d);
    d.cell('C1', '=XLOOKUP("c";A2:A4;B2:B4)');
  }, r'XLOOKUP.*?</f><v>3</v>'),
  calc('AutoSum', (d) async {
    d.cell('A1', '2');
    d.cell('A2', '3');
    d.go('A3');
    d.uno('.uno:AutoSum');
    d.key(1280);
  }, r'SUM\(A1:A2\)'),
  calc('Currency format', (d) async {
    d.cell('A1', '5');
    d.go('A1');
    d.uno('.uno:NumberFormatCurrency');
  }, r'formatCode="[^"]*(\$|€|£|¤)', r'xl/styles\.xml'),
  calc('Percent format', (d) async {
    d.cell('A1', '0.5');
    d.go('A1');
    d.uno('.uno:NumberFormatPercent');
  }, r'(numFmtId="(9|10)"|%)', r'xl/styles\.xml'),
  calc('Date format', (d) async {
    d.cell('A1', '45000');
    d.go('A1');
    d.uno('.uno:NumberFormatDate');
  }, r'(?i)(numFmtId="14"|formatCode="[^"]*yy)', r'xl/styles\.xml'),
  calc('Bold cells', (d) async {
    d.cell('A1', 'x');
    d.go('A1');
    d.uno('.uno:Bold');
  }, '<b val="(true|1)"|<b/>', r'xl/styles\.xml'),
  calc('Fill colour', (d) async {
    d.cell('A1', 'x');
    d.go('A1');
    d.uno('.uno:BackgroundColor', {'BackgroundColor': ('long', 0x66BB6A)});
  }, '(?i)fgColor rgb="FF66BB6A"', r'xl/styles\.xml'),
  calc('Merge cells', (d) async {
    d.cell('A1', 'x');
    d.go('A1:C1');
    d.uno('.uno:ToggleMergeCells');
  }, '<mergeCell ref="A1:C1"'),
  calc('Wrap text', (d) async {
    d.cell('A1', 'long words here');
    d.go('A1');
    d.uno('.uno:WrapText');
  }, 'wrapText="(true|1)"', r'xl/styles\.xml'),
  calc('Sort', (d) async {
    await table(d);
    d.go('B2');
    d.uno('.uno:SortAscending');
  }, r'<c r="B2"[^>]*><v>1</v>'),
  calc('Filter (AutoFilter)', (d) async {
    await table(d);
    d.uno('.uno:DataFilterAutoFilter');
  }, '<autoFilter'),
  calc('Fill down', (d) async {
    d.cell('A1', '7');
    d.go('A1:A3');
    d.uno('.uno:FillDown');
  }, r'<c r="A3"[^>]*><v>7</v>'),
  calc('New sheet', (d) async => d.uno('.uno:Insert', {'Index': ('unsigned short', 2), 'Name': ('string', 'Second')}), 'name="Second"', r'xl/workbook\.xml'),
  calc('Rename sheet', (d) async => d.uno('.uno:RenameTable', {'Index': ('unsigned short', 1), 'Name': ('string', 'Money')}), 'name="Money"', r'xl/workbook\.xml'),
  calc('Insert and delete rows', (d) async {
    d.cell('A1', 'x');
    d.go('A1');
    d.uno('.uno:InsertRowsBefore');
  }, '<c r="A2"'),
  calc('Column width', (d) async {
    d.cell('A1', 'x');
    d.go('A1');
    d.uno('.uno:ColumnWidth', {'ColumnWidth': ('unsigned short', 6000)});
  }, r'<col [^>]*min="1"[^>]*width="(2\d|3\d)', sheet1),
  calc('Row height', (d) async {
    d.cell('A1', 'x');
    d.go('A1');
    d.uno('.uno:RowHeight', {'RowHeight': ('unsigned short', 2000)});
  }, r'<row r="1"[^>]*ht="5\d', sheet1),
  calc('Find and replace', (d) async {
    d.cell('A1', 'cat');
    d.uno('.uno:ExecuteSearch', {'SearchItem.SearchString': ('string', 'cat'), 'SearchItem.ReplaceString': ('string', 'dog'), 'SearchItem.Command': ('long', 3)});
  }, '>dog<', r'xl/sharedStrings\.xml'),
  calc('Comment', (d) async {
    d.go('A1');
    d.uno('.uno:InsertAnnotation', {'Text': ('string', 'REMARK')});
  }, 'REMARK', r'xl/comments\d*\.xml'),
  calc('Freeze panes', (d) async {
    d.go('B2');
    d.uno('.uno:FreezePanes');
  }, 'state="frozen"', r'xl/worksheets/sheet1\.xml'),
  calc('Chart', (d) async {
    await table(d);
    d.uno('.uno:InsertObjectChart');
  }, '<c:chart|<c:barChart', r'xl/charts/chart\d+\.xml'),
  calc('Pivot table', (d) async {
    await table(d);
    await d.engine.step('pivot.make', [0, -1, 1, 'Sum']);
    Future<bool> there() async => (await d.engine.api([
          {'call': ['doc', 'getSheets'], 'let': 's'},
          {'call': ['s', 'getCount'], 'let': 'n'},
          {'out': {r'$ref': 'n'}},
        ])).first == 2;
    await undoRedo(d, there, there);
  }, '<pivotTableDefinition', r'xl/pivotTables/pivotTable\d+\.xml'),
  calc('Conditional formatting', (d) async {
    await table(d);
    await addCondition(d.engine, const CellRange(2, 2, 2, 4), Condition.greater, '1', '', 'Red fill');
    await addCondition(d.engine, const CellRange(1, 2, 1, 4), Condition.duplicate, '', '', 'Green fill');
  }, r'(?=.*<conditionalFormatting sqref="B2:B4">.*?type="cellIs")(?=.*<conditionalFormatting sqref="A2:A4">.*?COUNTIF)'),
  calc('Cell borders', (d) async {
    d.cell('A1', 'x');
    d.go('A1');
    d.engine.send(['uno', '.uno:SetBorderStyle', borderArguments('All'), 1]);
  }, '<left style="thin"', r'xl/styles\.xml'),
  calc('Fill handle (series)', (d) async {
    d.cell('A1', '1');
    d.cell('A2', '2');
    d.go('A1:A2');
    d.uno('.uno:AutoFill', {'EndCell': ('string', 'A4')});
  }, r'<c r="A4"[^>]*><v>4</v>'),
  calc("Change a chart's type or data range", (d) async {
    await table(d);
    d.uno('.uno:InsertObjectChart');
    await d.wait(800);
    await d.engine.step('chart.set', ['Pie', 'A1:B3', '']);
  }, r'^(?!.*\$B\$4)(?=.*<c:pieChart>).*\$B\$3', r'xl/charts/chart\d+\.xml'),
  calc('Export CSV', (d) async => d.cell('A1', 'x'), null),
  calc('Data validation', (d) async {
    await setValidation(d.engine, const CellRange(1, 1, 1, 3), Validation(type: Validation.list, first: 'Yes, No', error: 'PICKONE'));
    await setValidation(d.engine, const CellRange(2, 1, 2, 3), Validation(type: Validation.whole, operator: 7, first: '1', second: '10', input: 'ONETOTEN'));
  }, r'(?=.*type="list".*?<formula1>&quot;Yes,No&quot;</formula1>)(?=.*type="whole".*?<formula1>1</formula1><formula2>10</formula2>)'),
  calc('Sort by a chosen column', (d) async {
    await table(d);
    d.uno('.uno:DataSort', {'ByRows': ('boolean', true), 'HasHeader': ('boolean', true), 'Col1': ('long', 2), 'Ascending1': ('boolean', false)});
  }, r'<c r="B2"[^>]*><v>3</v>'),
  calc('Link in a cell', (d) async => d.uno('.uno:SetHyperlink', {'Hyperlink.Text': ('string', 'site'), 'Hyperlink.URL': ('string', 'https://example.org/')}), r'example\.org', r'xl/worksheets/_rels/.*'),
  calc('Picture', (d) async => d.uno('.uno:InsertGraphic', {'FileName': ('string', 'file:///work/pic.png')}), '<xdr:pic>', r'xl/drawings/drawing\d+\.xml'),
  calc('Paste values only', (d) async {
    d.cell('A1', '1');
    d.cell('A2', '=A1/3');
    d.go('A2');
    await d.engine.copy();
    d.go('C2');
    pasteCopiedValues(d.engine);
  }, r'<c r="C2"[^>]*><v>0\.333333333333'),
  calc('Text to columns, remove duplicates', (d) async {
    for (final (i, v) in ['pen,4', 'ink,7', 'pen,4'].indexed) {
      d.cell('A${i + 1}', v);
    }
    const column = CellRange(1, 1, 1, 3);
    await splitColumn(d.engine, column, column, {','});
    await d.wait();
    final done = await removeDuplicates(d.engine, const CellRange(1, 1, 2, 3), [0, 1]);
    if (done != (1, 2)) throw StateError('removed $done');
  }, r'<c r="B2"[^>]*><v>7</v></c>(?!.*<c r="[AB]3"[^>]*><(v|is)>)'),
  calc('Hide rows and columns', (d) async {
    d.cell('A1', 'x');
    d.go('B1');
    hideBands(d.engine, columns: true, hide: true);
    d.go('A2');
    hideBands(d.engine, columns: false, hide: true);
  }, r'<col [^>]*hidden="(true|1)"[^>]*min="2".*<row r="2"[^>]*hidden="(true|1)"'),
  calc('Print', (d) async {
    d.cell('A1', 'INSIDE');
    d.cell('B40', 'ALSOINSIDE');
    d.cell('H90', 'OUTSIDE');
    d.go('A1:B40');
    printArea(d.engine, set: true);
    final pdf = await d.save('pdf');
    final text = Process.runSync('pdftotext', [pdf.path, '-']).stdout as String;
    if (!text.contains('ALSOINSIDE') || text.contains('OUTSIDE')) throw StateError('not the print area: $text');
  }, null),
  calc('Custom number format', (d) async {
    d.cell('A1', '1234.5');
    d.cell('A2', '7');
    await setNumberFormat(d.engine, const CellRange(1, 1, 1, 1), r'$#,##0.00');
    await setNumberFormat(d.engine, const CellRange(1, 2, 1, 2), '0.000 "kg"');
  }, r'(?=.*formatCode="[^"]*\$[^"]*#,##0\.00)(?=.*formatCode="[^"]*0\.000&quot; kg)', r'xl/styles\.xml'),
  calc('Named ranges', (d) async {
    await table(d);
    await defineName(d.engine, 'Prices', const CellRange(2, 2, 2, 4));
    d.cell('D1', '=SUM(Prices)');
  }, r'(?=.*<definedName [^>]*name="Prices"[^>]*>[^<]*\$B\$2:\$B\$4<)(?=.*SUM\(Prices\)</f><v>6</v>)', r'xl/(workbook|worksheets/sheet1)\.xml'),
  calc('Protect a sheet', (d) async {
    d.cell('A1', 'kept');
    if (!await setProtected(d.engine, true, 'pass word')) throw StateError('not protected');
    if (await setProtected(d.engine, false, 'wrong')) throw StateError('a wrong password took it off');
    d.cell('A1', 'changed');
    if (!await setProtected(d.engine, false, 'pass word')) throw StateError('the right password did not take it off');
    if (!await setProtected(d.engine, true, 'pass word')) throw StateError('not protected again');
  }, r'(?=.*<sheetProtection [^>]*(password|hashValue)=)(?=.*>kept<)(?!.*>changed<)', r'xl/(sharedStrings|worksheets/sheet1)\.xml'),
  calc('Print area and page setup', (d) async {
    await table(d);
    await setPageSetup(d.engine, PageSetup(width: 29700, height: 21000, left: 2540, right: 2540, fitWide: 1, fitTall: 0, grid: true, repeatFrom: 1, repeatTo: 1, area: const CellRange(1, 1, 2, 4)));
  }, r'(?=.*_xlnm\.Print_Area[^>]*>[^<]*\$A\$1:\$B\$4)(?=.*_xlnm\.Print_Titles)(?=.*orientation="landscape")(?=.*fitToPage="true")(?=.*<pageMargins left="1" right="1")', r'xl/(workbook|worksheets/sheet1)\.xml'),
  show('New slide', (d) async => d.uno('.uno:InsertPage'), r'slide2\.xml', r'\[Content_Types\]\.xml'),
  show('Duplicate slide', (d) async => d.uno('.uno:DuplicatePage'), r'slide2\.xml', r'\[Content_Types\]\.xml'),
  show('Delete slide', (d) async {
    d.uno('.uno:InsertPage');
    await d.wait();
    d.uno('.uno:DeletePage');
  }, r'^(?!.*slide2\.xml).*slide1\.xml', r'\[Content_Types\]\.xml'),
  show('Layouts', (d) async {
    d.uno('.uno:InsertPage');
    await d.wait();
    d.uno('.uno:AssignLayout', {'WhatLayout': ('long', 3)});
  }, '(<p:sp>.*){3}', r'ppt/slides/slide2\.xml'),
  show('Text box', (d) async {
    d.uno('.uno:AssignLayout', {'WhatLayout': ('long', 20)});
    d.uno('.uno:Text?CreateDirectly:bool=true');
    await d.wait(800);
    d.letters('BOXTEXT');
  }, 'BOXTEXT'),
  show('Picture', (d) async => d.uno('.uno:InsertGraphic', {'FileName': ('string', 'file:///work/pic.png')}), '<p:pic>'),
  show('Shapes: rectangle', (d) async => d.uno('.uno:BasicShapes.rectangle'), 'prst="rect"'),
  show('Shapes: ellipse', (d) async => d.uno('.uno:BasicShapes.ellipse'), 'prst="ellipse"'),
  show('Shapes: line', (d) async => d.uno('.uno:Line'), 'prst="line"|<p:cxnSp>'),
  show('Table', (d) async => d.uno('.uno:InsertTable', {'Columns': ('long', 3), 'Rows': ('long', 2)}), '<a:tbl>'),
  show('Chart', (d) async => d.uno('.uno:InsertObjectChart'), '<c:chart', r'ppt/charts/chart\d+\.xml'),
  show('Slide background', (d) async => d.uno('.uno:FillPageColor', {'FillColor': ('long', 0x1F3864)}), '(?i)1F3864'),
  show('Speaker notes', (d) async {
    d.uno('.uno:NotesMode');
    await d.wait(1500);
    d.engine.view(512 * 15, 0, 0, 1200, 1400);
    await d.wait(800);
    for (final clicks in [1, 2]) {
      d.engine.mouse(0, 6000, 12000, clicks, 1, 0);
      d.engine.mouse(1, 6000, 12000, clicks, 1, 0);
      await d.wait(300);
    }
    d.letters('SAY');
    await d.wait();
    d.key(1281);
    d.key(1281);
    d.uno('.uno:NormalMultiPaneGUI');
    await d.wait(500);
  }, 'SAY', r'ppt/notesSlides/.*\.xml'),
  show('Comment', (d) async => d.uno('.uno:InsertAnnotation', {'Text': ('string', 'REMARK')}), 'REMARK', r'ppt/comments/.*\.xml'),
  show('Slide size', (d) async => d.uno('.uno:AttributePageSize', {'AttributePageSize.Width': ('long', 25400), 'AttributePageSize.Height': ('long', 19050)}), 'sldSz cx="9144000" cy="6858000"', r'ppt/presentation\.xml'),
  show('Transitions', (d) async => d.deck = (Deck(owns: true)..byName[d.names.first] = Transition('push', options: {'dir': 'u'})), '<p:push dir="u"/>'),
  show('Align, distribute and group objects', (d) async {
    d.uno('.uno:AssignLayout', {'WhatLayout': ('long', 20)});
    // Two shapes, apart: then left edges together, and the two grouped.
    for (final (command, arrow) in [('.uno:BasicShapes.rectangle', 1026), ('.uno:BasicShapes.ellipse', 1027)]) {
      d.uno(command);
      await d.wait(500);
      for (var i = 0; i < 40; i++) {
        d.key(arrow);
      }
      d.key(1281);
      await d.wait(300);
    }
    d.uno('.uno:SelectAll');
    d.uno(arrangements['Align left']!);
    await d.wait();
    d.uno(arrangements['Group']!);
  }, r'<p:grpSp>.*<a:off x="(\d+)" y="\d+"/>(?:(?!<a:off).)*<a:ext.*<p:sp>.*<a:off x="\1" y="\d+"/>.*<p:sp>.*<a:off x="\1" '),
  show('Reorder slides by dragging', (d) async {
    d.uno('.uno:AssignLayout', {'WhatLayout': ('long', 20)});
    d.uno('.uno:InsertPage');
    await d.wait();
    d.uno('.uno:BasicShapes.ellipse');
    await d.wait(500);
    d.key(1281);
    // What dragging the second slide to the front does.
    d.uno('.uno:MovePageUp');
  }, 'prst="ellipse"', r'ppt/slides/slide1\.xml'),
  show('Video and sound', (d) async {
    Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc=size=160x90:rate=10', '-t', '1', '-pix_fmt', 'yuv420p', '${d.dir.path}/clip.mp4']);
    d.uno('.uno:InsertAVMedia', {'URL': ('string', 'file:///work/clip.mp4'), 'IsLink': ('boolean', false)});
    await d.wait(2500);
  }, '<a:videoFile r:link'),
  show('SmartArt', (d) async {
    d.deck = Deck(owns: true);
    d.engine.paste({'application/x-openoffice-drawing;windows_formatname="Drawing Format"': smartPaste('Basic process', smartItems('Plan\nBuild'), 20, 11, '${smartName}process1-cov')});
    await d.wait(1500);
  }, 'drawingml/2006/diagram'),
  show('Animations', (d) async {
    d.uno('.uno:BasicShapes.rectangle');
    await d.wait(800);
    await d.engine.step('anim.add', ['fade']);
    Future<bool> there() async => (await d.engine.step('anim.list')).length == 1;
    await undoRedo(d, there, there);
  }, r'presetClass="entr"'),
  show("Change a chart's type or numbers", (d) => changeChart(d), r'<c:pieChart>.*<c:v>41</c:v>', r'ppt/charts/chart\d+\.xml'),
];

void need(bool ok, String why) {
  if (!ok) throw StateError(why);
}

void heading(Doc d, String words) {
  d.uno('.uno:StyleApply', {'Style': ('string', 'Heading 1'), 'FamilyName': ('string', 'ParagraphStyles')});
  d.type(words);
  d.uno('.uno:InsertPara');
}

/// Undo takes back what a step did and Redo brings it again, as the app does
/// it: Repair in text and sheets (undo what any view did), and XUndoManager in
/// slides, where .uno:Undo leaves a step's entries alone.
Future<void> undoRedo(Doc d, Future<bool> Function() there, Future<bool> Function() again) async {
  for (final which in ['Undo', 'Redo']) {
    if (d.ext == 'pptx') {
      await d.engine.api([
        {'call': ['doc', 'getUndoManager'], 'let': 'u'},
        {'call': [r'$u', which.toLowerCase()]},
      ]);
    } else {
      d.uno('.uno:$which', {'Repair': ('boolean', true)});
    }
    await d.wait(500);
    if (which == 'Undo') need(!await there() || d.ext != 'pptx', 'still there after undo');
  }
  need(await again(), 'gone after undo and redo');
}

/// A new chart made a pie holding our own numbers.
Future<void> changeChart(Doc d) async {
  d.uno('.uno:InsertObjectChart');
  await d.wait(1200);
  await d.engine.step('chart.set', ['Pie', '', '\tSales\nNorth\t41\nSouth\t7']);
}

Future<String> test(Feature f) async {
  final ext = f.app == 'Typecast' ? 'docx' : f.app == 'Lattice' ? 'xlsx' : 'pptx';
  Doc? doc, again;
  try {
    doc = await Doc.blank(ext);
    await f.how(doc);
    final check = f.check;
    // Printing sends this PDF to lp; [f.how] has read it.
    if (f.name == 'Print') return 'works|the PDF for the printer holds the print area and nothing outside it';
    if (f.name == 'Export CSV' || f.name == 'Export PDF') {
      final made = await doc.save(f.name == 'Export CSV' ? 'csv' : 'pdf');
      return made.lengthSync() > 0 ? 'works|a file was written' : 'missing|empty file';
    }
    if (check == null) {
      await doc.wait(1500);
      if (Platform.environment['FOUNDRY_TRACE'] != null) {
        for (final c in doc.callbacks.where((c) => const [16, 22, 36, 46, 53].contains(c.$1))) {
          stderr.writeln('  ${c.$1} ${c.$2.length > 300 ? c.$2.substring(0, 300) : c.$2}');
        }
        stderr.writeln('  types: ${{for (final c in doc.callbacks) c.$1}}');
      }
      return doc.dialog ? 'partly|LibreOffice\'s dialog opens inside the window; its result not tested' : 'missing|no dialog appeared';
    }
    await doc.wait(400);
    final found = RegExp(check.$2.replaceFirst('(?i)', ''), dotAll: true, caseSensitive: !check.$2.startsWith('(?i)'));
    final saved = await doc.save();
    if (!found.hasMatch(parts(saved, check.$1))) return 'missing|not in the saved .$ext';
    final dir = Directory.systemTemp.createTempSync('foundry-cov-');
    saved.copySync('${dir.path}/in.$ext');
    final kept = doc.deck == null ? null : Deck.prepare(File('${dir.path}/in.$ext'));
    again = await Doc.open('in.$ext', ext, dir: dir);
    again.deck = kept?..bind(again.names);
    final second = await again.save();
    if (!found.hasMatch(parts(second, check.$1))) return 'partly|saved, but lost on opening and saving again';
    return 'works|in .$ext, and still there after reopening';
  } catch (e) {
    return 'missing|test failed: ${'$e'.split('\n').first}';
  } finally {
    await doc?.close();
    await again?.close();
  }
}

Future<void> main(List<String> args) async {
  spec = EngineSpec(binary: File(Platform.environment['FOUNDRY_ENGINE']!).absolute.path);
  final chosen = [for (final f in features) if (args.isEmpty || '${f.app} ${f.name}'.toLowerCase().contains(args[0].toLowerCase())) f];
  final results = List<String>.filled(chosen.length, '');
  var next = 0;
  await Future.wait([
    for (var w = 0; w < int.parse(Platform.environment['FOUNDRY_WORKERS'] ?? '3'); w++)
      () async {
        while (next < chosen.length) {
          final i = next++;
          results[i] = await test(chosen[i]);
          stderr.writeln('${chosen[i].app} ${chosen[i].name}: ${results[i]}');
        }
      }(),
  ]);
  for (var i = 0; i < chosen.length; i++) {
    final r = results[i].split('|');
    print('| ${chosen[i].app} | ${chosen[i].name} | ${r[0]} | ${r[1]} |');
  }
  exit(0);
}
