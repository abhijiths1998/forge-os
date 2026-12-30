// Lattice's own panels for cells: paste values, text to columns, duplicates,
// hiding, and the print area. What they do is in doc/sheet_ops.dart.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/session.dart';
import '../doc/sheet_ops.dart';
import '../doc/sheet_paste.dart';
import '../doc/sheet_uno.dart';
import '../engine/engine.dart';
import 'actions.dart';
import 'dialogs.dart';

/// The selection, as cells. With several ranges held down, the first.
CellRange? selectedCells(Doer d) => CellRange.parse(d.session.cellAddress);

/// A tick box with its words; Space toggles it.
Widget tickBox(ForgePalette p, String label, bool value, ValueChanged<bool> onChanged) => CheckboxListTile(
      value: value,
      dense: true,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      activeColor: p.accent,
      checkColor: p.onAccent,
      title: Text(label, style: TextStyle(fontSize: 13.5, color: p.text)),
      onChanged: (v) => onChanged(v ?? false),
    );

/// A small heading above a group of choices.
Widget panelLabel(ForgePalette p, String text) => Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 6),
      child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.dimText)),
    );

List<Widget> panelActions(BuildContext c, ForgePalette p, String ok) => [
      PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(c)),
      PillButton(palette: p, label: ok, filled: true, onTap: () => Navigator.pop(c, true)),
    ];

/// The first rows of what is being worked on, in columns.
Widget previewTable(ForgePalette p, List<List<String>> rows) {
  final width = rows.fold(0, (n, r) => r.length > n ? r.length : n);
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(8),
    decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(12)),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        defaultColumnWidth: const IntrinsicColumnWidth(),
        children: [
          for (final r in rows)
            TableRow(children: [
              for (var i = 0; i < width; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 16, top: 2, bottom: 2),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Text(i < r.length ? r[i] : '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: p.text)),
                  ),
                ),
            ]),
        ],
      ),
    ),
  );
}

/// Pastes only what was copied shows: no formulas, the cells keep their looks.
Future<void> pasteValues(Doer d) async {
  final s = d.session;
  final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
  if (s.closed || text.isEmpty) return;
  if (s.held == text) {
    pasteCopiedValues(s.engine);
  } else {
    // Copied elsewhere: only its words and numbers can be had anyway.
    await pasteTable(s, tableOfText(text), formulas: false);
    return;
  }
  s.touched();
}

/// Said, once, where a protected cell was to be changed.
const lockedNote = 'This sheet is protected. Review, Protect sheet takes the protection off.';

/// Puts [rows] at the selected cell, as Excel does with a table from outside:
/// with [formulas], words that are a safe formula become one.
Future<void> pasteTable(DocSession s, List<List<String>> rows, {bool formulas = true}) async {
  final at = CellRange.parse(s.cellAddress);
  if (at == null || rows.isEmpty) return;
  // What runs off the sheet is left out.
  final width = rows.fold(0, (n, r) => r.length > n ? r.length : n).clamp(0, 16385 - at.c1);
  final height = rows.length.clamp(0, 1048577 - at.r1);
  if (width == 0 || height == 0) return;
  final range = CellRange(at.c1, at.r1, at.c1 + width - 1, at.r1 + height - 1);
  try {
    if (await isLocked(s.engine, range)) {
      s.tell(lockedNote);
      return;
    }
  } on StepError {
    return;
  }
  if (s.closed) return;
  final found = <(int, int), String>{
    if (formulas)
      for (var r = 0; r < height; r++)
        for (var c = 0; c < rows[r].length && c < width; c++)
          if (safeFormula(rows[r][c])) (at.c1 + c, at.r1 + r): rows[r][c],
  };
  if (width == 1 && height == 1 && found.length == 1) {
    // As if typed: one step to undo.
    s.engine.uno('.uno:EnterString', {'StringName': ('string', rows.first.first)});
  } else {
    writeCells(s.engine, range, rows);
    if (found.isNotEmpty) {
      try {
        // The paste is only queued; a copy is answered once it has been done,
        // and would otherwise land on the formulas.
        await s.engine.copy();
        await setFormulas(s.engine, found);
      } on StepError {
        s.tell('The formulas could not be read; they are there as text.');
      }
    }
  }
  s.touched();
}

Future<void> textToColumns(Doer d) async {
  final s = d.session, p = d.palette;
  final source = selectedCells(d);
  if (source == null || source.columns != 1) {
    await d.say('Text to columns', 'Select the cells of one column first.');
    return;
  }
  s.held = null;
  final sample = await readCells(s.engine, source);
  if (!d.context.mounted) return;
  if (sample.every((r) => r.first.isEmpty)) {
    await d.say('Text to columns', 'The selected cells are empty.');
    return;
  }
  const names = {',': 'Comma', ';': 'Semicolon', '\t': 'Tab', ' ': 'Space'};
  // The mark most of the first cells have is offered already.
  final first = sample.firstWhere((r) => r.first.isNotEmpty).first;
  final marks = {names.keys.firstWhere(first.contains, orElse: () => ',')};
  var merge = false;
  final other = TextEditingController(), to = TextEditingController(text: '${columnName(source.c1)}${source.r1}');
  Set<String> all() => {...marks, if (other.text.isNotEmpty) other.text.characters.first};
  final go = await showForge<bool>(d.context, p,
      title: 'Text to columns',
      body: StatefulBuilder(
        builder: (context, set) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          panelLabel(p, 'Split at'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in names.entries)
              FilterChip(
                  autofocus: marks.contains(e.key),
                  label: Text(e.value),
                  selected: marks.contains(e.key),
                  onSelected: (on) => set(() => on ? marks.add(e.key) : marks.remove(e.key))),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: forgeField(p, other, label: 'Another mark', onSubmitted: (_) => Navigator.pop(context, true))),
            const SizedBox(width: 8),
            Expanded(child: _Listen(to: other, onChanged: () => set(() {}), child: forgeField(p, to, label: 'Put the columns at', onSubmitted: (_) => Navigator.pop(context, true)))),
          ]),
          tickBox(p, 'Count several marks in a row as one', merge, (v) => set(() => merge = v)),
          panelLabel(p, 'Preview'),
          previewTable(p, [for (final r in sample.take(5)) splitText(r.first, all(), merge: merge)]),
        ]),
      ),
      actions: (c) => panelActions(c, p, 'Split'));
  if (go != true || s.closed) return;
  final target = CellRange.parse(to.text);
  if (target == null || all().isEmpty) {
    await d.say('Text to columns', target == null ? '"${to.text}" is not a cell.' : 'Choose at least one mark to split at.');
    return;
  }
  var problem = await splitColumn(s.engine, source, target, all(), merge: merge);
  if (problem == SplitProblem.occupied) {
    if (!d.context.mounted || await ask(d.context, p, 'Replace what is there?', 'Some of the cells the columns would go into are not empty.', ['Cancel', 'Replace']) != 'Replace') return;
    problem = await splitColumn(s.engine, source, target, all(), merge: merge, overwrite: true);
  }
  if (problem == SplitProblem.hidden) {
    await d.say('Text to columns', 'Show all rows first: with hidden or filtered rows, or line breaks inside cells, the columns could land beside the wrong ones.');
    return;
  }
  s.touched();
}

/// Rebuilds when [to] is typed into.
class _Listen extends StatefulWidget {
  const _Listen({required this.to, required this.onChanged, required this.child});
  final TextEditingController to;
  final VoidCallback onChanged;
  final Widget child;

  @override
  State<_Listen> createState() => _ListenState();
}

class _ListenState extends State<_Listen> {
  @override
  void initState() {
    super.initState();
    widget.to.addListener(_changed);
  }

  void _changed() => widget.onChanged();

  @override
  void dispose() {
    widget.to.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Future<void> removeDuplicatesPanel(Doer d) async {
  final s = d.session, p = d.palette;
  var range = selectedCells(d);
  if (range != null && range.single) {
    // As Excel does: one cell stands for the table around it.
    s.look('.uno:SelectData');
    await s.engine.copy();
    range = selectedCells(d);
  }
  if (range == null || range.rows < 2) {
    await d.say('Remove duplicates', 'Select the rows to compare first, or one cell of a table.');
    return;
  }
  s.held = null;
  final sample = await readCells(s.engine, range);
  if (!d.context.mounted) return;
  if (sample.length < 2) {
    await d.say('Remove duplicates', 'There is only one row with anything in it.');
    return;
  }
  bool number(String v) => double.tryParse(v.replaceAll(RegExp(r'[,%$€£₹ ]'), '')) != null;
  // Words over numbers look like headings.
  var headings = sample.first.any((v) => v.isNotEmpty) && !sample.first.any(number) && sample.skip(1).any((r) => r.any(number));
  final chosen = {for (var i = 0; i < range.columns; i++) i};
  final cells = range;
  final go = await showForge<bool>(d.context, p,
      title: 'Remove duplicates',
      body: StatefulBuilder(builder: (context, set) {
        final repeats = chosen.isEmpty ? 0 : duplicateRows(sample, chosen.toList(), skip: headings ? 1 : 0).length;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text('In $cells. The first of each is kept.', style: TextStyle(fontSize: 13.5, color: p.text)),
          tickBox(p, 'The first row is headings', headings, (v) => set(() => headings = v)),
          panelLabel(p, 'Rows are the same when these columns are'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (var i = 0; i < cells.columns && i < 64; i++)
              FilterChip(
                  autofocus: i == 0,
                  label: Text(headings && i < sample.first.length && sample.first[i].isNotEmpty ? sample.first[i] : 'Column ${columnName(cells.c1 + i)}'),
                  selected: chosen.contains(i),
                  onSelected: (on) => set(() => on ? chosen.add(i) : chosen.remove(i))),
          ]),
          const SizedBox(height: 10),
          Text(repeats == 1 ? '1 row repeats an earlier one.' : '$repeats rows repeat an earlier one.', style: TextStyle(fontSize: 13, color: repeats > 0 ? p.accent : p.dimText)),
        ]);
      }),
      actions: (c) => panelActions(c, p, 'Remove'));
  if (go != true || s.closed || chosen.isEmpty) return;
  final done = await removeDuplicates(s.engine, cells, chosen.toList()..sort(), headings: headings);
  if (done == null) {
    await d.say('Remove duplicates', 'Show all rows first: hidden or filtered rows cannot be compared.');
    return;
  }
  if (done.$1 > 0) s.touched();
  await d.say('Remove duplicates', done.$1 == 0 ? 'No duplicates were found.' : '${done.$1} removed; ${done.$2} left.');
}

/// A short menu in the middle of the window: arrows or Tab, then Enter.
Future<String?> choose(Doer d, String title, List<String> items) => showForge<String>(d.context, d.palette,
    title: title,
    width: 320,
    body: Builder(
      builder: (context) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, item) in items.indexed)
          TextButton(
            autofocus: i == 0,
            style: TextButton.styleFrom(alignment: Alignment.centerLeft, foregroundColor: d.palette.text, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10)),
            onPressed: () => Navigator.pop(context, item),
            child: Text(item),
          ),
      ]),
    ));

Future<void> hideOrShow(Doer d) async {
  const choices = ['Hide rows', 'Hide columns', 'Show rows', 'Show columns', 'Show all rows', 'Show all columns'];
  final c = await choose(d, 'Hide or show', choices);
  if (c == null || d.session.closed) return;
  final columns = c.endsWith('columns');
  if (c.contains('all')) {
    showAll(d.session.engine, columns: columns, back: d.session.cellAddress);
  } else {
    hideBands(d.session.engine, columns: columns, hide: c.startsWith('Hide'));
  }
  d.session.touched();
}

Future<void> printAreaMenu(Doer d) async {
  final set = 'Print only ${d.session.cellAddress}';
  const clear = 'Print everything (clear the print area)';
  final c = await choose(d, 'Print area', [set, clear]);
  if (c == null || d.session.closed) return;
  printArea(d.session.engine, set: c == set);
  d.session.touched();
}
