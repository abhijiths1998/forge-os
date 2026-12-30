// Spelling, in all three apps: every misspelt word once, with what is offered
// in its place. A choice changes each such word.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../engine/engine.dart';
import 'actions.dart';
import 'dialogs.dart';

extension SpellingTools on Doer {
  Future<void> spellingPanel() async {
    final List<String> found;
    try {
      found = await session.step('spelling', const [], false);
    } on StepError catch (e) {
      await say('Spelling', e.message);
      return;
    }
    if (!context.mounted) return;
    final words = [for (final line in found) line.split('\t')];
    if (words.isEmpty) {
      await say('Spelling', session.kind == DocKind.sheet ? 'No misspelt words in this sheet.' : 'No misspelt words.');
      return;
    }
    await showForge<void>(context, palette,
        title: 'Spelling',
        width: 480,
        body: StatefulBuilder(builder: (context, set) {
          Future<void> change(List<String> word, String to) async {
            await session.step('respell', [word.first, to]);
            if (context.mounted) set(() => words.remove(word));
          }

          if (words.isEmpty) return Text('That was the last one.', style: TextStyle(color: palette.text));
          return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            for (final word in words.take(40))
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(word.first, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: palette.text)),
                  const SizedBox(height: 4),
                  Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    for (final offer in word.skip(1)) PillButton(palette: palette, label: offer, onTap: () => change(word, offer)),
                    TextButton(
                        onPressed: () async {
                          final v = await prompt(context, palette, 'Change "${word.first}"', ['To'], initial: [word.first], ok: 'Change all');
                          if (v != null && v[0].isNotEmpty && v[0] != word.first) await change(word, v[0]);
                        },
                        child: Text('Other…', style: TextStyle(color: palette.accent))),
                    TextButton(onPressed: () => set(() => words.remove(word)), child: Text('Ignore', style: TextStyle(color: palette.dimText))),
                  ]),
                ]),
              ),
          ]);
        }),
        actions: (c) => [PillButton(palette: palette, label: 'Close', filled: true, onTap: () => Navigator.pop(c))]);
  }
}
