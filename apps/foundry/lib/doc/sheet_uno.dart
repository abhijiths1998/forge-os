// What needs LibreOffice's objects and has no command: number formats, names,
// protection, page setup, validation, conditional formats, and writing cells.
// Each request is fixed code; what a person typed goes in as a value only.
// No Flutter here, so tool/coverage.dart does it the way the app does.
import '../engine/engine.dart';
import 'sheet_ops.dart';

typedef Op = Map<String, Object?>;

/// The one place that knows how a request gives back what it keeps; every
/// other string is only ever text.
Map<String, Object?> _ref(String name) => {'\$ref': name};
Op _call(String target, String method, {List<Object?> args = const [], String? let}) => {'call': [target, method, ...args], 'let': ?let};
Op _get(String target, String property, String let) => {'get': [target, property], 'let': let};
Op _set(String target, String property, Object? value) => {'set': [target, property, value]};
Op _out(String name) => {'out': _ref(name)};
Map<String, Object?> _struct(String type, Map<String, Object?> fields) => {'\$struct': type, ...fields};

Future<List<Object?>> _api(Engine e, List<Op> ops, [String? undo]) => e.api(ops, undo: undo);

final Op _sheet = _call('controller', 'getActiveSheet', let: 'sheet');
List<Op> _cells(CellRange r) => [_sheet, _call('sheet', 'getCellRangeByName', args: ['$r'], let: 'cells')];

Map<String, Object?> _area(int sheet, CellRange r) =>
    _struct('com.sun.star.table.CellRangeAddress', {'Sheet': sheet, 'StartColumn': r.c1 - 1, 'StartRow': r.r1 - 1, 'EndColumn': r.c2 - 1, 'EndRow': r.r2 - 1});

/// Which sheet is being looked at, counted from 0, and its name.
Future<(int, String)> currentSheet(Engine e) async {
  final v = await _api(e, [_sheet, _call('sheet', 'getRangeAddress', let: 'at'), _call('sheet', 'getName', let: 'name'), _out('at'), _out('name')]);
  return ((v[0] as Map)['Sheet'] as int, v[1] as String);
}

// ---------------------------------------------------------------- numbers

final Map<String, Object?> _locale = _struct('com.sun.star.lang.Locale', {'Language': 'en', 'Country': 'US'});

/// The format code of the first cell of [range].
Future<String> numberFormat(Engine e, CellRange range) async {
  final first = CellRange(range.c1, range.r1, range.c1, range.r1);
  final v = await _api(e, [
    ..._cells(first),
    _get('cells', 'NumberFormat', 'key'),
    _call('doc', 'getNumberFormats', let: 'formats'),
    _call('formats', 'getByKey', args: [_ref('key')], let: 'format'),
    _get('format', 'FormatString', 'code'),
    _out('code'),
  ]);
  return v.first as String;
}

/// Shows [range] by [code]; throws [StepError] if it is not a format.
Future<void> setNumberFormat(Engine e, CellRange range, String code) async {
  final formats = _call('doc', 'getNumberFormats', let: 'formats');
  final known = await _api(e, [formats, _call('formats', 'queryKey', args: [code, _locale, false], let: 'key'), _out('key')]);
  await _api(e, [
    ..._cells(range),
    if (known.first == -1) ...[formats, _call('formats', 'addNew', args: [code, _locale], let: 'key')],
    _set('cells', 'NumberFormat', known.first == -1 ? _ref('key') : known.first),
  ], 'Number format');
}

// ---------------------------------------------------------------- cells

/// A part as typing it would take it, except that words beginning like a
/// formula stay words.
String asTyped(String text) {
  final t = text.trim();
  return RegExp(r"^[='+@-]").hasMatch(t) && double.tryParse(t) == null ? "'$t" : t;
}

/// Puts [rows] into the cells of [range] as typed: numbers and dates become
/// numbers, how the cells look stays. Cells past a row's end are emptied.
/// Cell by cell: LibreOffice's undo of setFormulaArray leaves behind what went
/// into cells that were empty.
Future<void> writeCells(Engine e, CellRange range, List<List<String>> rows, {String undo = 'Text to columns'}) => _api(e, [
      ..._cells(range),
      for (var r = 0; r < range.rows; r++)
        for (var c = 0; c < range.columns; c++) ...[
          _call('cells', 'getCellByPosition', args: [c, r], let: 'cell'),
          _call('cell', 'setFormula', args: [r < rows.length && c < rows[r].length ? asTyped(rows[r][c]) : '']),
        ],
    ], undo);

// ---------------------------------------------------------------- names

/// A name a range can have: not one that reads as a cell.
bool goodName(String name) =>
    RegExp(r'^[A-Za-z_\\][A-Za-z0-9_.]{0,254}$').hasMatch(name) && !RegExp(r'^([A-Za-z]{1,3}\d+|[Rr]\d*[Cc]\d*|[RrCc])$').hasMatch(name);

/// The workbook's names and what each stands for.
Future<Map<String, String>> namedRanges(Engine e) async {
  final names = _get('doc', 'NamedRanges', 'names');
  final list = (await _api(e, [names, _call('names', 'getElementNames', let: 'all'), _out('all')])).first as List;
  if (list.isEmpty) return {};
  final contents = await _api(e, [
    names,
    for (final n in list) ...[
      _call('names', 'getByName', args: [n], let: 'one'),
      _call('one', 'getContent', let: 'content'),
      _out('content'),
    ],
  ]);
  return {for (var i = 0; i < list.length; i++) list[i] as String: contents[i] as String};
}

/// `$'My sheet'.$A$1:$B$3`
String reference(String sheet, CellRange r) =>
    "\$'${sheet.replaceAll("'", "''")}'.\$${columnName(r.c1)}\$${r.r1}${r.single ? '' : ':\$${columnName(r.c2)}\$${r.r2}'}";

/// Gives [range] of the sheet in view the name [name], in place of any it had.
Future<void> defineName(Engine e, String name, CellRange range) async {
  final (index, sheet) = await currentSheet(e);
  final there = (await namedRanges(e)).keys.any((n) => n.toLowerCase() == name.toLowerCase());
  await _api(e, [
    _get('doc', 'NamedRanges', 'names'),
    if (there) _call('names', 'removeByName', args: [name]),
    _call('names', 'addNewByName',
        args: [name, reference(sheet, range), _struct('com.sun.star.table.CellAddress', {'Sheet': index, 'Column': range.c1 - 1, 'Row': range.r1 - 1}), 0]),
  ], 'Define name');
}

Future<void> removeName(Engine e, String name) => _api(e, [_get('doc', 'NamedRanges', 'names'), _call('names', 'removeByName', args: [name])], 'Delete name');

// ---------------------------------------------------------------- protection

Future<bool> isProtected(Engine e) async => (await _api(e, [_sheet, _call('sheet', 'isProtected', let: 'on'), _out('on')])).first == true;

/// Protects the sheet in view, or takes the protection off; false when the
/// password is not the one it was protected with. Neither it nor LibreOffice's
/// words about it are kept or written anywhere.
Future<bool> setProtected(Engine e, bool on, String password) async {
  try {
    await _api(e, [_sheet, _call('sheet', on ? 'protect' : 'unprotect', args: [password])]);
  } on StepError {
    if (on) rethrow;
  }
  return await isProtected(e) == on;
}

// ---------------------------------------------------------------- page

/// How the sheet in view is printed. Lengths are hundredths of a millimetre.
class PageSetup {
  PageSetup({
    this.width = 21000,
    this.height = 29700,
    this.left = 1800,
    this.right = 1800,
    this.top = 1900,
    this.bottom = 1900,
    this.scale = 100,
    this.fitWide = 0,
    this.fitTall = 0,
    this.grid = false,
    this.headings = false,
    this.centre = false,
    this.repeatFrom = 0,
    this.repeatTo = 0,
    this.area,
  });

  int width, height, left, right, top, bottom;

  /// Per cent, used when the pages to fit on are both 0.
  int scale, fitWide, fitTall;
  bool grid, headings, centre;

  /// Rows printed at the top of every page; 0 for none.
  int repeatFrom, repeatTo;
  CellRange? area;

  bool get landscape => width > height;
}

const _page = {
  'width': 'Width',
  'height': 'Height',
  'left': 'LeftMargin',
  'right': 'RightMargin',
  'top': 'TopMargin',
  'bottom': 'BottomMargin',
  'scale': 'PageScale',
  'fitWide': 'ScaleToPagesX',
  'fitTall': 'ScaleToPagesY',
  'grid': 'PrintGrid',
  'headings': 'PrintHeaders',
  'centre': 'CenterHorizontally',
};

List<Op> _style() => [
      _sheet,
      _get('sheet', 'PageStyle', 'styleName'),
      _call('doc', 'getStyleFamilies', let: 'families'),
      _call('families', 'getByName', args: ['PageStyles'], let: 'pages'),
      _call('pages', 'getByName', args: [_ref('styleName')], let: 'style'),
    ];

Future<PageSetup> pageSetup(Engine e) async {
  final v = await _api(e, [
    ..._style(),
    for (final name in _page.values) ...[_get('style', name, 'p'), _out('p')],
    _call('sheet', 'getPrintTitleRows', let: 'repeats'),
    _out('repeats'),
    _call('sheet', 'getTitleRows', let: 'titles'),
    _out('titles'),
    _call('sheet', 'getPrintAreas', let: 'areas'),
    _out('areas'),
  ]);
  int n(int i) => (v[i] as num?)?.toInt() ?? 0;
  final titles = v[13] as Map, areas = v[14] as List;
  final area = areas.isEmpty ? null : areas.first as Map;
  return PageSetup(
    width: n(0),
    height: n(1),
    left: n(2),
    right: n(3),
    top: n(4),
    bottom: n(5),
    scale: n(6),
    fitWide: n(7),
    fitTall: n(8),
    grid: v[9] == true,
    headings: v[10] == true,
    centre: v[11] == true,
    repeatFrom: v[12] == true ? (titles['StartRow'] as int) + 1 : 0,
    repeatTo: v[12] == true ? (titles['EndRow'] as int) + 1 : 0,
    area: area == null
        ? null
        : CellRange((area['StartColumn'] as int) + 1, (area['StartRow'] as int) + 1, (area['EndColumn'] as int) + 1, (area['EndRow'] as int) + 1),
  );
}

Future<void> setPageSetup(Engine e, PageSetup s) async {
  final (index, _) = await currentSheet(e);
  await _api(e, [
    ..._style(),
    _set('style', 'IsLandscape', s.landscape),
    _set('style', 'Width', s.width),
    _set('style', 'Height', s.height),
    _set('style', 'LeftMargin', s.left),
    _set('style', 'RightMargin', s.right),
    _set('style', 'TopMargin', s.top),
    _set('style', 'BottomMargin', s.bottom),
    _set('style', 'ScaleToPagesX', s.fitWide),
    _set('style', 'ScaleToPagesY', s.fitTall),
    if (s.fitWide == 0 && s.fitTall == 0) _set('style', 'PageScale', s.scale),
    _set('style', 'PrintGrid', s.grid),
    _set('style', 'PrintHeaders', s.headings),
    _set('style', 'CenterHorizontally', s.centre),
    _call('sheet', 'setPrintTitleRows', args: [s.repeatFrom > 0]),
    if (s.repeatFrom > 0) _call('sheet', 'setTitleRows', args: [_area(index, CellRange(1, s.repeatFrom, 1, s.repeatTo))]),
    _call('sheet', 'setPrintAreas', args: [
      {
        '\$any': 'com.sun.star.table.CellRangeAddress',
        'of': [if (s.area != null) _area(index, s.area!)]
      }
    ]),
  ], 'Page setup');
}

// ---------------------------------------------------------------- validation

/// What cells may hold. [type] and [operator] are LibreOffice's numbers.
class Validation {
  Validation({
    this.type = 0,
    this.operator = 7,
    this.first = '',
    this.second = '',
    this.inputTitle = '',
    this.input = '',
    this.errorTitle = '',
    this.error = '',
    this.style = 0,
  });

  static const any = 0, whole = 1, decimal = 2, date = 3, time = 4, length = 5, list = 6;

  /// 0 stops, 1 warns, 2 only says.
  int type, operator, style;
  String first, second, inputTitle, input, errorTitle, error;
}

/// The entries of a typed list as LibreOffice writes them: `"a";"b"`.
String listFormula(String entries) => [
      for (final e in entries.split(','))
        if (e.trim().isNotEmpty) '"${e.trim().replaceAll('"', '""')}"'
    ].join(';');

/// And back, for showing; a reference to cells is left as it is.
String listEntries(String formula) => formula.startsWith('"')
    ? [for (final m in RegExp(r'"((?:[^"]|"")*)"').allMatches(formula)) m[1]!.replaceAll('""', '"')].join(', ')
    : formula;

Future<Validation> validationOf(Engine e, CellRange range) async {
  final v = await _api(e, [
    ..._cells(CellRange(range.c1, range.r1, range.c1, range.r1)),
    _get('cells', 'Validation', 'v'),
    for (final p in const ['Type', 'InputTitle', 'InputMessage', 'ErrorTitle', 'ErrorMessage', 'ErrorAlertStyle']) ...[_get('v', p, 'p'), _out('p')],
    _call('v', 'getOperator', let: 'o'),
    _out('o'),
    _call('v', 'getFormula1', let: 'a'),
    _out('a'),
    _call('v', 'getFormula2', let: 'b'),
    _out('b'),
  ]);
  final type = v[0] as int;
  return Validation(
    type: type,
    inputTitle: '${v[1]}',
    input: '${v[2]}',
    errorTitle: '${v[3]}',
    error: '${v[4]}',
    style: v[5] as int,
    operator: type == 0 ? 7 : v[6] as int,
    first: type == Validation.list ? listEntries('${v[7]}') : '${v[7]}',
    second: '${v[8]}',
  );
}

Future<void> setValidation(Engine e, CellRange range, Validation r) {
  final off = r.type == Validation.any;
  final first = r.type != Validation.list
      ? r.first.trim()
      : CellRange.parse(r.first) == null
          ? listFormula(r.first)
          : reference2(CellRange.parse(r.first)!);
  return _api(e, [
    ..._cells(range),
    _get('cells', 'Validation', 'v'),
    _set('v', 'Type', r.type),
    if (!off) ...[
      _call('v', 'setOperator', args: [r.type == Validation.list ? 1 : r.operator]),
      _call('v', 'setFormula1', args: [first]),
      _call('v', 'setFormula2', args: [r.second.trim()]),
      // Shown in the order typed.
      _set('v', 'ShowList', 1),
      _set('v', 'IgnoreBlankCells', true),
    ],
    _set('v', 'ShowInputMessage', r.input.isNotEmpty || r.inputTitle.isNotEmpty),
    _set('v', 'InputTitle', r.inputTitle),
    _set('v', 'InputMessage', r.input),
    _set('v', 'ShowErrorMessage', !off),
    _set('v', 'ErrorTitle', r.errorTitle),
    _set('v', 'ErrorMessage', r.error),
    _set('v', 'ErrorAlertStyle', r.style),
    _set('cells', 'Validation', _ref('v')),
  ], 'Data validation');
}

/// `$A$1:$A$5`, for a formula of the same sheet.
String reference2(CellRange r) => '\$${columnName(r.c1)}\$${r.r1}:\$${columnName(r.c2)}\$${r.r2}';

// ---------------------------------------------------------------- conditions

/// The looks a condition can give, by name: fill and text as 0xRRGGBB.
const highlights = {
  'Red fill': (0xFFC7CE, 0x9C0006),
  'Yellow fill': (0xFFEB9C, 0x9C5700),
  'Green fill': (0xC6EFCE, 0x006100),
  'Blue fill': (0xBDD7EE, 0x1F3864),
};

enum Condition { greater, less, between, equal, contains, duplicate, top }

/// The test as LibreOffice takes it: (operator, first, second), written for
/// the top left cell of [range].
(int, String, String) conditionFormula(Condition c, CellRange range, String a, String b) {
  final at = '${columnName(range.c1)}${range.r1}', all = reference2(range);
  String value(String v) => double.tryParse(v.trim()) != null || v.startsWith('=') ? v.replaceFirst('=', '') : '"${v.replaceAll('"', '""')}"';
  return switch (c) {
    Condition.greater => (3, value(a), ''),
    Condition.less => (5, value(a), ''),
    Condition.between => (7, value(a), value(b)),
    Condition.equal => (1, value(a), ''),
    Condition.contains => (9, 'ISNUMBER(SEARCH("${a.replaceAll('"', '""')}";$at))', ''),
    Condition.duplicate => (9, 'COUNTIF($all;$at)>1', ''),
    Condition.top => (9, '$at>=LARGE($all;${int.tryParse(a.trim()) ?? 10})', ''),
  };
}

/// Cells of [range] that pass the test get the look [highlight].
Future<void> addCondition(Engine e, CellRange range, Condition c, String a, String b, String highlight) async {
  final (index, _) = await currentSheet(e);
  final (fill, ink) = highlights[highlight]!;
  final name = 'Foundry $highlight';
  final families = [
    _call('doc', 'getStyleFamilies', let: 'families'),
    _call('families', 'getByName', args: ['CellStyles'], let: 'styles'),
  ];
  final there = (await _api(e, [...families, _call('styles', 'hasByName', args: [name], let: 'on'), _out('on')])).first == true;
  final (op, first, second) = conditionFormula(c, range, a, b);
  await _api(e, [
    if (!there) ...[
      ...families,
      {'new': 'com.sun.star.style.CellStyle', 'let': 'style'},
      _call('styles', 'insertByName', args: [name, _ref('style')]),
      _set('style', 'CellBackColor', fill),
      _set('style', 'CharColor', ink),
    ],
    ..._cells(range),
    _get('cells', 'ConditionalFormat', 'conditions'),
    _call('conditions', 'addNew', args: [
      {
        '\$props': {
          'Operator': op,
          'Formula1': first,
          'Formula2': second,
          'SourcePosition': _struct('com.sun.star.table.CellAddress', {'Sheet': index, 'Column': range.c1 - 1, 'Row': range.r1 - 1}),
          'StyleName': name,
        }
      }
    ]),
    _set('cells', 'ConditionalFormat', _ref('conditions')),
  ], 'Conditional formatting');
}

/// Takes every condition off [range].
Future<void> clearConditions(Engine e, CellRange range) => _api(e, [
      ..._cells(range),
      _get('cells', 'ConditionalFormat', 'conditions'),
      _call('conditions', 'clear'),
      _set('cells', 'ConditionalFormat', _ref('conditions')),
    ], 'Clear rules');
