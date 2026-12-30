// Changing a chart, in all three apps: its type, and the cells it shows (a
// sheet's) or its numbers (elsewhere).
import 'package:flutter/material.dart';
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
    final cells = TextEditingController(text: now[1]);
    final grid = [
      for (final line in now.sublist(2)) [for (final v in line.split('\t')) TextEditingController(text: v)],
    ];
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
              Text('Names across the top and down the side, numbers between. Tab moves along.', style: TextStyle(fontSize: 12.5, color: palette.dimText)),
              const SizedBox(height: 8),
              _Grid(palette: palette, cells: grid),
            ],
          ]),
        ),
        actions: (c) => [
              PillButton(palette: palette, label: 'Cancel', onTap: () => Navigator.pop(c)),
              PillButton(palette: palette, label: 'Apply', filled: true, onTap: () => Navigator.pop(c, true)),
            ]);
    if (go != true) return;
    final numbers = [for (final row in grid) row.map((c) => c.text.replaceAll('\t', ' ').trim()).join('\t')].join('\n');
    try {
      await session.step('chart.set', [type, sheet && cells.text.trim() != now[1] ? cells.text.trim() : '', !sheet && numbers != table ? numbers : '']);
      if (session.kind == DocKind.slides) session.engine.send(['repaint']);
    } on StepError catch (e) {
      await say('The chart could not be changed', e.message);
    }
  }
}

/// The chart's table, a box for each cell; the corner has nothing to hold.
class _Grid extends StatelessWidget {
  const _Grid({required this.palette, required this.cells});

  final ForgePalette palette;
  final List<List<TextEditingController>> cells;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 260),
        child: SingleChildScrollView(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final (y, row) in cells.indexed)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final (x, cell) in row.indexed)
                    Container(
                      width: x == 0 ? 104 : 88,
                      height: 32,
                      margin: const EdgeInsets.only(right: 4, bottom: 4),
                      child: x == 0 && y == 0
                          ? null
                          : TextField(
                              controller: cell,
                              textAlign: x > 0 && y > 0 ? TextAlign.end : TextAlign.start,
                              style: TextStyle(fontSize: 13, color: palette.text, fontWeight: x == 0 || y == 0 ? FontWeight.w700 : FontWeight.w400),
                              decoration: InputDecoration(
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                filled: true,
                                fillColor: palette.text.withValues(alpha: 0.06),
                                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: palette.accent)),
                              ),
                            ),
                    ),
                ]),
            ]),
          ),
        ),
      );
}
