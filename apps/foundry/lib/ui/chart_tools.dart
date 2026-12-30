// Changing a chart, in all three apps: its type, and the cells it shows (a
// sheet's) or its numbers (elsewhere).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../engine/engine.dart';
import 'actions.dart';
import 'dialogs.dart';

const chartTypes = ['Column', 'Bar', 'Line', 'Area', 'Pie', 'Scatter'];

extension ChartTools on Doer {
  Future<void> changeChart() async {
    final List<String> now;
    try {
      now = await session.step('chart.get', const [], false);
    } on StepError catch (e) {
      await say('Change chart', '${e.message}. Insert a chart first, or click the one to change.');
      return;
    }
    if (!context.mounted) return;
    var type = chartTypes.contains(now[0]) ? now[0] : '';
    final sheet = session.kind == DocKind.sheet;
    final table = now.sublist(2).join('\n');
    final cells = TextEditingController(text: now[1]), numbers = TextEditingController(text: table);
    final go = await showForge<bool>(context, palette,
        title: 'Change chart',
        width: 520,
        body: StatefulBuilder(
          builder: (context, set) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final t in chartTypes) PillButton(palette: palette, label: t, filled: t == type, onTap: () => set(() => type = t)),
            ]),
            const SizedBox(height: 14),
            if (sheet)
              forgeField(palette, cells, label: 'Cells shown, such as A1:C5')
            else ...[
              Text('The numbers: names across the top and down the side. Tab moves to the next column.', style: TextStyle(fontSize: 12.5, color: palette.dimText)),
              const SizedBox(height: 8),
              _TableField(controller: numbers, child: forgeField(palette, numbers, lines: 7)),
            ],
          ]),
        ),
        actions: (c) => [
              PillButton(palette: palette, label: 'Cancel', onTap: () => Navigator.pop(c)),
              PillButton(palette: palette, label: 'Apply', filled: true, onTap: () => Navigator.pop(c, true)),
            ]);
    if (go != true) return;
    try {
      await session.step('chart.set', [type, sheet && cells.text.trim() != now[1] ? cells.text.trim() : '', !sheet && numbers.text != table ? numbers.text : '']);
    } on StepError catch (e) {
      await say('The chart could not be changed', e.message);
    }
  }
}

/// Tab writes a tab between columns instead of leaving the field.
class _TableField extends StatelessWidget {
  const _TableField({required this.controller, required this.child});

  final TextEditingController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.tab): () {
            final v = controller.value;
            if (!v.selection.isValid) return;
            controller.value = TextEditingValue(
              text: v.text.replaceRange(v.selection.start, v.selection.end, '\t'),
              selection: TextSelection.collapsed(offset: v.selection.start + 1),
            );
          },
        },
        child: child,
      );
}
