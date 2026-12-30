// The small tools shown over the page while a picture or shape is selected.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/objects.dart';
import '../doc/session.dart';
import '../engine/engine.dart';
import 'dialogs.dart';

/// The right-click entries that do their job on a picture or shape; the rest
/// of LibreOffice's menu for one (external tools, its own file boxes) does not.
const _keep = {
  '.uno:Cut', '.uno:Copy', '.uno:Paste', '.uno:Delete', '.uno:BringToFront', '.uno:SendToBack', '.uno:ObjectForwardOne', //
  '.uno:ObjectBackOne', '.uno:FlipVertical', '.uno:FlipHorizontal', '.uno:RotateLeft', '.uno:RotateRight',
};

/// [menu] with only those, and the submenus that still hold one.
List<Object?> objectMenu(List<Object?> menu) => [
      for (final raw in menu)
        if (raw case final Map m)
          if (m['type'] == 'separator' || _keep.contains(m['command']))
            m
          else if (m['type'] == 'menu' && objectMenu(m['menu'] as List<Object?>? ?? []).any((x) => (x as Map)['type'] != 'separator'))
            {...m, 'menu': objectMenu(m['menu'] as List<Object?>)},
    ];

class ObjectTools extends StatelessWidget {
  const ObjectTools({super.key, required this.palette, required this.session, required this.page});

  final ForgePalette palette;
  final DocSession session;
  final FocusNode page;

  @override
  Widget build(BuildContext context) {
    final p = palette, s = session;
    Widget button(String label, Future<void> Function() job) => PillButton(
        palette: p,
        label: label,
        onTap: () async {
          await job();
          page.requestFocus();
        });
    Widget icon(String tip, IconData i, Side side) => IconButton(
        tooltip: tip,
        icon: Icon(i, size: 17, color: p.text),
        onPressed: () async {
          await alignObject(s, side);
          page.requestFocus();
        });
    Widget word(String text) => Text(text, style: TextStyle(fontSize: 12.5, color: p.dimText));
    return Material(
      color: p.surface.withValues(alpha: 1),
      elevation: 6,
      borderRadius: BorderRadius.circular(22),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (s.kind == DocKind.text) ...[
            word('Wrap'),
            for (final w in Wrapping.values) button(w.label, () => wrapObject(s, w)),
          ],
          if (s.kind != DocKind.sheet) ...[
            icon('Align left', Icons.align_horizontal_left_rounded, Side.left),
            icon('Align centre', Icons.align_horizontal_center_rounded, Side.centre),
            icon('Align right', Icons.align_horizontal_right_rounded, Side.right),
          ],
          button('Size…', () async {
            final now = await objectSize(s);
            if (now == null || !context.mounted) return;
            String cm(int v) => (v / 1000).toStringAsFixed(2);
            final v = await prompt(context, p, 'Size', ['Width (cm)', 'Height (cm)'], initial: [cm(now.$1), cm(now.$2)], ok: 'Resize');
            if (v == null) return;
            double? read(String t) => double.tryParse(t.trim().replaceAll(',', '.'));
            final w = read(v[0]), h = read(v[1]);
            if (w != null && h != null && w > 0 && h > 0 && w < 200 && h < 200) await resizeObject(s, (w * 1000).round(), (h * 1000).round());
          }),
          button('Alt text…', () async {
            final now = await objectText(s);
            if (now == null || !context.mounted) return;
            final v = await prompt(context, p, 'Alt text', ['What the picture shows'], initial: [now], ok: 'Save', lines: 3);
            if (v != null) await describeObject(s, v[0].trim());
          }),
        ]),
      ),
    );
  }
}
