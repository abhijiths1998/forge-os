// Lattice's panels for number formats, names, protection, page setup,
// validation and conditional formatting. What they do is in doc/sheet_uno.dart.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/sheet_ops.dart';
import '../doc/sheet_uno.dart';
import '../engine/engine.dart';
import 'actions.dart';
import 'dialogs.dart';
import 'sheet_tools.dart';

/// Runs [job]; what LibreOffice turns down is said, under [title].
Future<bool> _attempt(Doer d, String title, Future<void> Function() job, {String? failed}) async {
  try {
    await job();
    return true;
  } on StepError catch (e) {
    await d.say(title, failed ?? e.message);
    return false;
  }
}

/// One of several, as chips.
Widget _oneOf<T>(Map<T, String> items, T value, ValueChanged<T> onChanged, {bool autofocus = false}) => Wrap(spacing: 6, runSpacing: 6, children: [
      for (final e in items.entries)
        ChoiceChip(
          visualDensity: VisualDensity.compact,
          autofocus: autofocus && e.key == value,
          label: Text(e.value),
          selected: e.key == value,
          onSelected: (_) => onChanged(e.key)),
    ]);

Widget _note(ForgePalette p, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(text, style: TextStyle(fontSize: 12.5, height: 1.35, color: p.dimText)),
    );

Widget _pair(Widget a, Widget b) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: a), const SizedBox(width: 8), Expanded(child: b)]);

// ---------------------------------------------------------------- numbers

/// Codes people ask for, with what each makes of a number.
const numberFormats = [
  ('General', 'General', '1234.5'),
  ('Number', '#,##0.00', '1,234.50'),
  ('Whole', '#,##0', '1,235'),
  ('Negative in red', '#,##0.00;[RED]-#,##0.00', '-1,234.50'),
  ('Percent', '0.00%', '12.50%'),
  ('Dollar', r'$#,##0.00', r'$1,234.50'),
  ('Rupee', '"₹"#,##0.00', '₹1,234.50'),
  ('Euro', '"€"#,##0.00', '€1,234.50'),
  ('Scientific', '0.00E+00', '1.23E+03'),
  ('Date', 'YYYY-MM-DD', '2026-03-04'),
  ('Long date', 'D MMMM YYYY', '4 March 2026'),
  ('Time', 'HH:MM', '14:30'),
  ('Leading zeros', '00000', '00042'),
  ('Text', '@', 'as typed'),
];

Future<void> numberFormatPanel(Doer d) async {
  final s = d.session, p = d.palette;
  final range = selectedCells(d);
  if (range == null) return;
  var now = 'General';
  if (!await _attempt(d, 'Number format', () async => now = await numberFormat(s.engine, range))) return;
  if (!d.context.mounted) return;
  final code = TextEditingController(text: now);
  final go = await showForge<bool>(d.context, p,
      title: 'Number format',
      width: 460,
      body: StatefulBuilder(
        builder: (context, set) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (var i = 0; i < numberFormats.length; i += 2)
            Row(children: [
              for (final (name, format, sample) in numberFormats.skip(i).take(2))
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Material(
                      color: code.text == format ? p.selected : p.card,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => set(() => code.text = format),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          child: Row(children: [
                            Expanded(child: Text(name, style: TextStyle(fontSize: 13, color: p.text))),
                            Text(sample, style: TextStyle(fontSize: 12, color: p.dimText)),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          const SizedBox(height: 10),
          forgeField(p, code, label: 'Format code', autofocus: true, onSubmitted: (_) => Navigator.pop(context, true)),
        ]),
      ),
      actions: (c) => panelActions(c, p, 'Apply'));
  if (go != true || s.closed || code.text.isEmpty) return;
  if (await _attempt(d, 'Number format', () => setNumberFormat(s.engine, range, code.text), failed: '"${code.text}" is not a number format.')) s.touched();
}

// ---------------------------------------------------------------- names

Future<void> namesPanel(Doer d) async {
  final s = d.session, p = d.palette;
  var names = <String, String>{};
  if (!await _attempt(d, 'Names', () async => names = await namedRanges(s.engine))) return;
  if (!d.context.mounted) return;
  final name = TextEditingController(), cells = TextEditingController(text: s.cellAddress);
  var problem = '';
  await showForge<void>(d.context, p,
      title: 'Named ranges',
      width: 460,
      body: StatefulBuilder(builder: (context, set) {
        Future<void> add() async {
          final range = CellRange.parse(cells.text);
          if (!goodName(name.text.trim())) {
            set(() => problem = 'A name starts with a letter, has no spaces and does not read as a cell.');
          } else if (range == null) {
            set(() => problem = '"${cells.text}" is not a range of cells.');
          } else if (await _attempt(d, 'Named ranges', () => defineName(s.engine, name.text.trim(), range))) {
            s.touched();
            final now = await namedRanges(s.engine);
            if (context.mounted) {
              set(() {
                names = now;
                name.clear();
                problem = '';
              });
            }
          }
        }

        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          _pair(forgeField(p, name, label: 'New name', autofocus: true, onSubmitted: (_) => add()),
              forgeField(p, cells, label: 'For the cells', onSubmitted: (_) => add())),
          Row(children: [
            Expanded(child: Text(problem, style: TextStyle(fontSize: 12.5, color: p.negative))),
            PillButton(palette: p, label: 'Add', filled: true, onTap: add),
          ]),
          panelLabel(p, 'In this workbook'),
          if (names.isEmpty) _note(p, 'No names yet. A name can be used in formulas, as in =SUM(Prices).'),
          for (final e in names.entries)
            Row(children: [
              Expanded(child: Text(e.key, style: TextStyle(fontSize: 13.5, color: p.text))),
              Expanded(child: Text(shownReference(e.value), overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: p.dimText))),
              IconButton(
                  tooltip: 'Go to ${e.key}',
                  icon: Icon(Icons.arrow_forward_rounded, size: 16, color: p.text),
                  onPressed: () {
                    s.look('.uno:GoToCell', {'ToPoint': ('string', e.key)});
                    Navigator.pop(context);
                  }),
              IconButton(
                  tooltip: 'Delete ${e.key}',
                  icon: Icon(Icons.delete_outline_rounded, size: 16, color: p.text),
                  onPressed: () async {
                    if (!await _attempt(d, 'Named ranges', () => removeName(s.engine, e.key))) return;
                    s.touched();
                    if (context.mounted) set(() => names.remove(e.key));
                  }),
            ]),
        ]);
      }),
      actions: (c) => [PillButton(palette: p, label: 'Close', onTap: () => Navigator.pop(c))]);
}

/// "$Sheet1.$A$1:$B$3" as Excel writes it, "Sheet1!A1:B3".
String shownReference(String content) {
  final plain = content.replaceAll(r'$', '');
  final dot = plain.lastIndexOf(RegExp(r'\.(?=[A-Z]+\d+(:[A-Z]+\d+)?$)'));
  return dot < 0 ? plain : '${plain.substring(0, dot)}!${plain.substring(dot + 1)}';
}

// ---------------------------------------------------------------- protection

/// Said wherever a password is asked for.
const protectNote = 'Protection stops accidents: cells cannot be changed until it is taken off. It is not encryption, and the file can still be read.';

Future<void> protectPanel(Doer d) async {
  final s = d.session, p = d.palette;
  var on = false;
  if (!await _attempt(d, 'Protect sheet', () async => on = await isProtected(s.engine))) return;
  if (!d.context.mounted) return;
  final password = TextEditingController(), again = TextEditingController();
  var problem = '';
  final title = on ? 'Unprotect sheet' : 'Protect sheet';
  final go = await showForge<bool>(d.context, p,
      title: title,
      body: StatefulBuilder(builder: (context, set) {
        void done() {
          if (!on && password.text != again.text) {
            set(() => problem = 'The two passwords are not the same.');
          } else {
            Navigator.pop(context, true);
          }
        }

        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          _note(p, on ? 'This sheet is protected.' : protectNote),
          forgeField(p, password, label: on ? 'Password, if one was set' : 'Password (may be left empty)', obscure: true, autofocus: true, onSubmitted: (_) => done()),
          if (!on) forgeField(p, again, label: 'The same again', obscure: true, onSubmitted: (_) => done()),
          if (problem.isNotEmpty) Text(problem, style: TextStyle(fontSize: 12.5, color: p.negative)),
          Align(alignment: Alignment.centerRight, child: Wrap(spacing: 8, children: [
            PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(context)),
            PillButton(palette: p, label: on ? 'Unprotect' : 'Protect', filled: true, onTap: done),
          ])),
        ]);
      }));
  if (go != true || s.closed) return;
  var taken = false;
  // Never LibreOffice's own words here: they could quote what was typed.
  if (!await _attempt(d, title, () async => taken = await setProtected(s.engine, !on, password.text), failed: 'The sheet could not be changed.')) return;
  if (!taken) {
    await d.say(title, 'That password did not open it.');
    return;
  }
  s.protectedSheets.clear();
  s.toldProtected = false;
  s.touched();
}

// ---------------------------------------------------------------- page

const _papers = {'A4': (21000, 29700), 'A3': (29700, 42000), 'A5': (14800, 21000), 'Letter': (21590, 27940), 'Legal': (21590, 35560)};

/// Excel's own three, in hundredths of a millimetre: left and right, top and bottom.
const _margins = {'Normal': (1778, 1905), 'Narrow': (635, 1905), 'Wide': (2540, 2540)};

/// "2" or "1:3" as rows; (0, 0) for nothing, null if it is neither.
(int, int)? repeatRows(String text) {
  if (text.trim().isEmpty) return (0, 0);
  final m = RegExp(r'^\s*\$?(\d{1,7})(?:\s*:\s*\$?(\d{1,7}))?\s*$').firstMatch(text);
  if (m == null) return null;
  final a = int.parse(m[1]!), b = m[2] == null ? a : int.parse(m[2]!);
  return a < 1 || b < a || b > 1048576 ? null : (a, b);
}

String _cm(int v) => (v / 1000).toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');

Future<void> pageSetupPanel(Doer d) async {
  final s = d.session, p = d.palette;
  PageSetup? setup;
  if (!await _attempt(d, 'Page setup', () async => setup = await pageSetup(s.engine))) return;
  final now = setup!;
  if (!d.context.mounted) return;
  var landscape = now.landscape;
  final short = landscape ? now.height : now.width, long = landscape ? now.width : now.height;
  var paper = _papers.entries.where((e) => (e.value.$1 - short).abs() < 50 && (e.value.$2 - long).abs() < 50).firstOrNull?.key ?? '';
  var fit = now.fitWide == 1 && now.fitTall == 1
      ? 'page'
      : now.fitWide == 1
          ? 'columns'
          : now.fitTall == 1
              ? 'rows'
              : 'scale';
  var grid = now.grid, headings = now.headings, centre = now.centre;
  final left = TextEditingController(text: _cm(now.left)),
      right = TextEditingController(text: _cm(now.right)),
      top = TextEditingController(text: _cm(now.top)),
      bottom = TextEditingController(text: _cm(now.bottom)),
      scale = TextEditingController(text: '${now.scale == 0 ? 100 : now.scale}'),
      area = TextEditingController(text: now.area?.toString() ?? ''),
      repeat = TextEditingController(text: now.repeatFrom == 0 ? '' : '${now.repeatFrom}:${now.repeatTo}');
  var problem = '';
  PageSetup? result;
  StateSetter? redraw;
  void done(BuildContext context) {
    final m = [for (final c in [left, right, top, bottom]) centimetres(c.text)];
    final per = int.tryParse(scale.text.trim());
    final rows = repeatRows(repeat.text);
    final cells = area.text.trim().isEmpty ? null : CellRange.parse(area.text);
    final wrong = m.contains(null)
        ? 'Margins are in centimetres, from 0 to 20.'
        : fit == 'scale' && (per == null || per < 10 || per > 400)
            ? 'The scale is from 10 to 400 per cent.'
            : rows == null
                ? 'Rows to repeat are written as 1 or 1:3.'
                : area.text.trim().isNotEmpty && cells == null
                    ? '"${area.text}" is not a range of cells.'
                    : '';
    if (wrong.isNotEmpty) {
      redraw?.call(() => problem = wrong);
      return;
    }
    final size = _papers[paper] ?? (short, long);
    result = PageSetup(
      width: landscape ? size.$2 : size.$1,
      height: landscape ? size.$1 : size.$2,
      left: m[0]!,
      right: m[1]!,
      top: m[2]!,
      bottom: m[3]!,
      scale: per ?? 100,
      fitWide: fit == 'page' || fit == 'columns' ? 1 : 0,
      fitTall: fit == 'page' || fit == 'rows' ? 1 : 0,
      grid: grid,
      headings: headings,
      centre: centre,
      repeatFrom: rows!.$1,
      repeatTo: rows.$2,
      area: cells,
    );
    Navigator.pop(context);
  }

  await showForge<void>(d.context, p,
      title: 'Page setup',
      width: 600,
      body: StatefulBuilder(builder: (context, set) {
        redraw = set;
        Widget field(TextEditingController c, String label) => forgeField(p, c, label: label, onSubmitted: (_) => done(context));
        Widget tick(String label, bool value, ValueChanged<bool> to) => FilterChip(
            visualDensity: VisualDensity.compact, label: Text(label), selected: value, onSelected: (v) => set(() => to(v)));
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          panelLabel(p, 'Paper'),
          Wrap(spacing: 18, runSpacing: 6, children: [
            _oneOf({for (final k in _papers.keys) k: k}, paper, (v) => set(() => paper = v), autofocus: true),
            _oneOf(const {false: 'Portrait', true: 'Landscape'}, landscape, (v) => set(() => landscape = v)),
          ]),
          panelLabel(p, 'Margins in centimetres: left, right, top, bottom'),
          const SizedBox(height: 4),
          Row(children: [
            for (final (c, label) in [(left, 'Left'), (right, 'Right'), (top, 'Top'), (bottom, 'Bottom')]) ...[
              Expanded(child: field(c, label)),
              const SizedBox(width: 8),
            ],
            for (final e in _margins.entries)
              Padding(
                padding: const EdgeInsets.only(left: 4, bottom: 10),
                child: ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(e.key),
                    onPressed: () {
                      left.text = right.text = _cm(e.value.$1);
                      top.text = bottom.text = _cm(e.value.$2);
                    }),
              ),
          ]),
          panelLabel(p, 'Scaling'),
          _oneOf(const {'scale': 'Percent', 'page': 'One page', 'columns': 'Columns on one page', 'rows': 'Rows on one page'}, fit, (v) => set(() => fit = v)),
          if (fit == 'scale') Padding(padding: const EdgeInsets.only(top: 8), child: SizedBox(width: 140, child: field(scale, 'Scale (%)'))),
          panelLabel(p, 'Sheet'),
          _pair(field(area, 'Print area (empty: all)'), field(repeat, 'Rows to repeat, as 1:2')),
          Wrap(spacing: 6, runSpacing: 6, children: [
            tick('Gridlines', grid, (v) => grid = v),
            tick('Headings', headings, (v) => headings = v),
            tick('Centred', centre, (v) => centre = v),
          ]),
          if (problem.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(problem, style: TextStyle(fontSize: 12.5, color: p.negative))),
        ]);
      }),
      actions: (c) => [
            PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(c)),
            PillButton(palette: p, label: 'Apply', filled: true, onTap: () => done(c)),
          ]);
  if (result == null || s.closed) return;
  if (await _attempt(d, 'Page setup', () => setPageSetup(s.engine, result!))) s.touched();
}

// ---------------------------------------------------------------- validation

Future<void> validationPanel(Doer d) async {
  final s = d.session, p = d.palette;
  final range = selectedCells(d);
  if (range == null) return;
  Validation? read;
  if (!await _attempt(d, 'Data validation', () async => read = await validationOf(s.engine, range))) return;
  final now = read!;
  if (!d.context.mounted) return;
  var type = now.type, operator = now.operator, style = now.style;
  final first = TextEditingController(text: now.first),
      second = TextEditingController(text: now.second),
      input = TextEditingController(text: now.input),
      error = TextEditingController(text: now.error);
  final go = await showForge<bool>(d.context, p,
      title: 'Data validation of $range',
      width: 480,
      body: StatefulBuilder(builder: (context, set) {
        void done() => Navigator.pop(context, true);
        Widget field(TextEditingController c, String label) => forgeField(p, c, label: label, onSubmitted: (_) => done());
        final two = operator == 7 || operator == 8;
        final what = switch (type) { Validation.date => 'date', Validation.time => 'time', Validation.length => 'length', _ => 'number' };
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          panelLabel(p, 'Allow'),
          _oneOf(const {0: 'Any value', 6: 'List', 1: 'Whole number', 2: 'Decimal', 3: 'Date', 4: 'Time', 5: 'Text length'}, type, (v) => set(() => type = v), autofocus: true),
          if (type == Validation.list) ...[
            const SizedBox(height: 10),
            field(first, 'Entries with commas between, or cells such as F1:F9'),
          ] else if (type != Validation.any) ...[
            panelLabel(p, 'That is'),
            _oneOf(const {7: 'between', 8: 'not between', 1: 'equal to', 2: 'not equal to', 3: 'greater than', 5: 'less than', 4: 'at least', 6: 'at most'}, operator, (v) => set(() => operator = v)),
            const SizedBox(height: 10),
            if (two) _pair(field(first, 'Smallest $what'), field(second, 'Largest $what')) else field(first, 'The $what'),
          ],
          if (type != Validation.any) ...[
            field(input, 'Message when a cell is picked (optional)'),
            panelLabel(p, 'When something else is typed'),
            _oneOf(const {0: 'Refuse it', 1: 'Ask', 2: 'Only say so'}, style, (v) => set(() => style = v)),
            const SizedBox(height: 10),
            field(error, 'With this message (optional)'),
          ],
        ]);
      }),
      actions: (c) => panelActions(c, p, 'Apply'));
  if (go != true || s.closed) return;
  if (type != Validation.any && first.text.trim().isEmpty) {
    await d.say('Data validation', type == Validation.list ? 'A list needs at least one entry.' : 'Say what the cells are compared with.');
    return;
  }
  final rule = Validation(type: type, operator: operator, style: style, first: first.text, second: second.text, input: input.text, error: error.text);
  if (await _attempt(d, 'Data validation', () => setValidation(s.engine, range, rule))) {
    s.ruleStamp++;
    s.touched();
  }
}

// ---------------------------------------------------------------- conditions

Future<void> conditionPanel(Doer d) async {
  final s = d.session, p = d.palette;
  final range = selectedCells(d);
  if (range == null) return;
  var test = Condition.greater;
  var look = highlights.keys.first;
  final a = TextEditingController(), b = TextEditingController();
  final go = await showForge<String>(d.context, p,
      title: 'Conditional formatting of $range',
      width: 480,
      body: StatefulBuilder(builder: (context, set) {
        void done() => Navigator.pop(context, 'add');
        Widget field(TextEditingController c, String label) => forgeField(p, c, label: label, onSubmitted: (_) => done());
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          panelLabel(p, 'Highlight cells that are'),
          _oneOf(const {
            Condition.greater: 'Greater than',
            Condition.less: 'Less than',
            Condition.between: 'Between',
            Condition.equal: 'Equal to',
            Condition.contains: 'Text containing',
            Condition.duplicate: 'Duplicates',
            Condition.top: 'Top values',
          }, test, (v) => set(() => test = v), autofocus: true),
          const SizedBox(height: 10),
          if (test == Condition.between)
            _pair(field(a, 'From'), field(b, 'To'))
          else if (test == Condition.top)
            field(a, 'How many (10 if empty)')
          else if (test != Condition.duplicate)
            field(a, test == Condition.contains ? 'Words' : 'Value'),
          panelLabel(p, 'With'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in highlights.entries)
              ChoiceChip(
                  avatar: DecoratedBox(
                      decoration: BoxDecoration(color: Color(0xFF000000 | e.value.$1), borderRadius: BorderRadius.circular(4)),
                      child: const SizedBox.square(dimension: 14)),
                  showCheckmark: false,
                  label: Text(e.key),
                  selected: look == e.key,
                  onSelected: (_) => set(() => look = e.key)),
          ]),
        ]);
      }),
      actions: (c) => [
            PillButton(palette: p, label: 'Clear rules', onTap: () => Navigator.pop(c, 'clear')),
            PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(c)),
            PillButton(palette: p, label: 'Add rule', filled: true, onTap: () => Navigator.pop(c, 'add')),
          ]);
  if (go == null || s.closed) return;
  if (go == 'clear') {
    if (await _attempt(d, 'Conditional formatting', () => clearConditions(s.engine, range))) s.touched();
    return;
  }
  final needsA = test != Condition.duplicate && test != Condition.top;
  if ((needsA && a.text.isEmpty) || (test == Condition.between && b.text.isEmpty)) {
    await d.say('Conditional formatting', 'Say what the cells are compared with.');
    return;
  }
  if (await _attempt(d, 'Conditional formatting', () => addCondition(s.engine, range, test, a.text, b.text, look))) s.touched();
}
