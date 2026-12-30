// A pivot table from the selected block: which column makes the rows, which
// the columns, and what is summed.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../engine/engine.dart';
import 'actions.dart';
import 'dialogs.dart';

extension PivotTools on Doer {
  Future<void> pivotTable() async {
    final List<String> block;
    try {
      block = await session.step('pivot.fields', const [], false);
    } on StepError catch (e) {
      await say('Pivot table', e.message);
      return;
    }
    if (!context.mounted) return;
    final names = block.sublist(1);
    if (names.length < 2 || names.any((n) => n.trim().isEmpty)) {
      await say('Pivot table', 'Select data with a heading over each column (at least two columns), or click one cell inside it.');
      return;
    }
    var row = 0, column = -1, value = names.length - 1, how = 'Sum';
    const hows = ['Sum', 'Count', 'Average', 'Max', 'Min'];
    final go = await showForge<bool>(context, palette,
        title: 'Pivot table of ${block.first}',
        width: 460,
        body: StatefulBuilder(builder: (context, set) {
          Widget choose(String label, List<String> options, int now, void Function(int) take) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: TextStyle(fontSize: 12.5, color: palette.dimText)),
                  const SizedBox(height: 4),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final (i, o) in options.indexed) PillButton(palette: palette, label: o, filled: i == now, onTap: () => set(() => take(i))),
                  ]),
                ]),
              );
          return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            choose('A row for each', names, row, (i) => row = i),
            choose('A column for each', ['(none)', ...names], column + 1, (i) => column = i - 1),
            choose('Of the numbers in', names, value, (i) => value = i),
            choose('Show the', hows, hows.indexOf(how), (i) => how = hows[i]),
          ]);
        }),
        actions: (c) => [
              PillButton(palette: palette, label: 'Cancel', onTap: () => Navigator.pop(c)),
              PillButton(palette: palette, label: 'Make it', filled: true, onTap: () => Navigator.pop(c, true)),
            ]);
    if (go != true) return;
    try {
      await session.step('pivot.make', [row, column, value, how]);
      session.engine.send(['state']);
    } on StepError catch (e) {
      await say('The pivot table could not be made', e.message);
    }
  }
}
