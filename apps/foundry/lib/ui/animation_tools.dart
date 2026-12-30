// Entrances for what is on a slide: the picked shape appears or fades in on a
// click.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../engine/engine.dart';
import 'actions.dart';
import 'dialogs.dart';

extension AnimationTools on Doer {
  Future<void> animations() async {
    var entrances = <String>[];
    Future<void> read() async => entrances = await session.step('anim.list', const [], false);
    try {
      await read();
    } on StepError catch (e) {
      await say('Animations', e.message);
      return;
    }
    if (!context.mounted) return;
    var note = '';
    await showForge<void>(context, palette,
        title: 'Animations on this slide',
        width: 440,
        body: StatefulBuilder(builder: (context, set) {
          Future<void> apply(String step, [List<Object> args = const []]) async {
            try {
              await session.step(step, args);
              await read();
              note = '';
            } on StepError catch (e) {
              note = e.message;
            }
            if (context.mounted) set(() {});
          }

          final dim = TextStyle(fontSize: 12.5, color: palette.dimText);
          return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('The shape or box picked on the slide is the one that gets the entrance: pick it before opening this. Each comes on its own click, in this order.', style: dim),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              PillButton(palette: palette, label: 'Appear', onTap: () => apply('anim.add', ['appear'])),
              PillButton(palette: palette, label: 'Fade in', onTap: () => apply('anim.add', ['fade'])),
              if (entrances.isNotEmpty) PillButton(palette: palette, label: 'Remove all', onTap: () => apply('anim.clear')),
            ]),
            const SizedBox(height: 10),
            for (final (i, preset) in entrances.indexed)
              Text('${i + 1}.  ${preset.endsWith('fade-in') ? 'Fade in' : (preset.endsWith('appear') ? 'Appear' : 'Other')}', style: TextStyle(fontSize: 13.5, color: palette.text)),
            if (note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(note, style: dim)),
          ]);
        }),
        actions: (c) => [PillButton(palette: palette, label: 'Done', filled: true, onTap: () => Navigator.pop(c))]);
  }
}
