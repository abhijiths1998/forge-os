// Typecast's own panels: equations, shapes, captions, watermark and page
// colour, mail merge. The work is done by the engine's steps (steps_text.cpp).
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/files.dart';
import '../doc/merge.dart';
import '../engine/engine.dart';
import 'actions.dart';
import 'dialogs.dart';
import 'file_picker.dart';

extension WriterTools on Doer {
  /// Runs a step that changes the document; its sentence if it cannot.
  Future<List<String>?> step(String name, [List<Object> args = const [], bool changes = true]) async {
    try {
      return await session.step(name, args, changes);
    } on StepError catch (e) {
      await say('That could not be done', e.message);
      return null;
    }
  }

  /// A few choices, each a button: no list to search.
  Future<String?> choose(String title, List<String> options) => showForge<String>(context, palette,
      title: title,
      body: Builder(
        builder: (context) => Wrap(spacing: 8, runSpacing: 8, children: [
          for (final o in options) PillButton(palette: palette, label: o, onTap: () => Navigator.pop(context, o)),
        ]),
      ),
      actions: (c) => [PillButton(palette: palette, label: 'Cancel', onTap: () => Navigator.pop(c))]);

  Future<void> tableOfContents() => step('toc');

  Future<void> equation() async {
    const note = 'As LibreOffice writes formulas:  a^2 + b^2 = c^2,  x = {-b +- sqrt{b^2 - 4 a c}} over {2 a},  sum from{i=1} to{n} i,  int from 0 to 1 x dx,  alpha, beta, pi';
    final v = await prompt(context, palette, 'Equation', ['Formula'], ok: 'Insert', note: note);
    if (v != null && v[0].trim().isNotEmpty) await step('equation', [v[0].trim()]);
  }

  Future<void> shapeOrBox() async {
    const kinds = {'Text box': 'textbox', 'Rectangle': 'rectangle', 'Ellipse': 'ellipse'};
    final kind = await choose('Shape', kinds.keys.toList());
    if (kind == null || !context.mounted) return;
    final words = await prompt(context, palette, kind, ['Words in it'], ok: 'Insert');
    if (words != null) await step('shape', [kinds[kind]!, words[0]]);
  }

  Future<void> cellShading() async {
    final c = await pickColour(context, palette, 'Cell shading');
    if (c != null) run('.uno:TableCellBackgroundColor', {'TableCellBackgroundColor': ('long', c)});
  }

  Future<void> caption() async {
    final kind = await choose('Caption for', ['Figure', 'Table', 'Equation']);
    if (kind == null || !context.mounted) return;
    final words = await prompt(context, palette, '$kind caption', ['Words'], ok: 'Insert');
    if (words != null) await step('caption.add', [kind, words[0]]);
  }

  Future<void> crossReference() async {
    final all = await step('captions', const [], false);
    if (all == null || !context.mounted) return;
    if (all.isEmpty) {
      await say('Cross-reference', 'There is nothing to point at yet: add a caption first.');
      return;
    }
    final shown = [for (final (i, l) in all.indexed) '${i + 1}.  ${l.split('\t').last}'];
    final s = await pickOne(context, palette, 'Refer to', shown);
    if (s != null) await step('crossref', [shown.indexOf(s)]);
  }

  Future<void> watermark() async {
    final v = await prompt(context, palette, 'Watermark', ['Words (empty takes it away)'], initial: ['DRAFT'], ok: 'Apply');
    if (v == null) return;
    run('.uno:Watermark', {
      'Text': ('string', v[0].trim()),
      'Font': ('string', 'Liberation Sans'),
      'Angle': ('short', 45),
      'Transparency': ('short', 50),
      'Color': ('long', 0xC0C0C0),
    });
  }

  Future<void> pageColour() async {
    final c = await pickColour(context, palette, 'Page colour');
    if (c != null) await step('pagecolour', [c]);
  }

  /// One panel for the whole of a mail merge: the list, its fields, the result.
  Future<void> mailMergePanel() async {
    var table = <List<String>>[];
    var listName = '';
    final choice = await showForge<String>(context, palette,
        title: 'Mail merge',
        width: 460,
        body: StatefulBuilder(builder: (context, set) {
          Future<void> choose() async {
            final path = await pickFile(context, palette, title: 'The list (.csv)', extensions: ['csv', 'tsv', 'txt']);
            if (path == null) return;
            try {
              if (await File(path).length() > 4 << 20) throw const FormatException('too large');
              final read = parseCsv(await File(path).readAsString());
              set(() {
                table = read;
                listName = path.split('/').last;
              });
            } catch (_) {
              set(() => listName = 'That file could not be read as a list.');
            }
          }

          final note = TextStyle(fontSize: 12.5, color: palette.dimText);
          return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('A list is a .csv file (any spreadsheet saves one) with names in its first row.', style: note),
            const SizedBox(height: 10),
            PillButton(palette: palette, label: table.isEmpty ? 'Choose the list…' : 'Choose another…', onTap: choose),
            if (listName.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(table.isEmpty ? listName : '$listName: ${table.length - 1} rows', style: note)),
            if (table.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('Insert a field where the cursor is:', style: note),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final name in table.first)
                  if (name.trim().isNotEmpty) PillButton(palette: palette, label: name.trim(), onTap: () => Navigator.pop(context, 'field:${name.trim()}')),
              ]),
            ],
          ]);
        }),
        actions: (c) => [
              PillButton(palette: palette, label: 'Close', onTap: () => Navigator.pop(c)),
              PillButton(palette: palette, label: 'Make the letters…', filled: true, onTap: () => Navigator.pop(c, 'merge')),
            ]);
    // The list is remembered for the next time the panel opens.
    if (table.isNotEmpty) _lists[session] = (table, listName);
    if (choice == null || !context.mounted) return;
    if (choice.startsWith('field:')) {
      await step('mergefield', [choice.substring(6)]);
    } else {
      await _merge(table.isNotEmpty ? table : _lists[session]?.$1 ?? const []);
    }
  }

  Future<void> _merge(List<List<String>> table) async {
    if (table.isEmpty) {
      await say('Mail merge', 'Choose the list first.');
      return;
    }
    final target = await pickFile(context, palette, title: 'Save the letters as', name: suggestedName(session, 'docx').replaceFirst('.docx', ' (merged).docx'), extensions: ['docx']);
    if (target == null) return;
    final work = '${session.recovery.directory.path}/merge.docx';
    try {
      final error = await session.engine.save('merge.docx', 'docx');
      if (error != null) throw FormatException(error);
      final letter = await File(work).readAsBytes();
      final merged = await Isolate.run(() => mailMerge(letter, table));
      await File(work).writeAsBytes(merged);
      await replaceFile(File(work), target);
      await say('Mail merge', '${table.length - 1} letters are in ${target.split('/').last}.');
    } catch (e) {
      await say('The letters could not be made', e is FormatException ? e.message : '$e');
    } finally {
      if (File(work).existsSync()) File(work).deleteSync();
    }
  }
}

final _lists = Expando<(List<List<String>>, String)>();
