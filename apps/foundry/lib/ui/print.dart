// Printing: the document as a PDF (LibreOffice writes it), sent to CUPS.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/session.dart';
import '../doc/sheet_uno.dart';
import '../engine/engine.dart';
import 'dialogs.dart';

/// The arguments `lp` gets; [pages] such as "1-3,5", empty for all.
List<String>? lpArguments(String printer, String copies, String pages, bool duplex, String file) {
  final n = int.tryParse(copies.trim());
  final ranges = pages.replaceAll(' ', '');
  if (n == null || n < 1 || n > 999) return null;
  if (ranges.isNotEmpty && !RegExp(r'^\d+(-\d+)?(,\d+(-\d+)?)*$').hasMatch(ranges)) return null;
  return ['-d', printer, '-n', '$n', if (ranges.isNotEmpty) ...['-P', ranges], if (duplex) ...['-o', 'sides=two-sided-long-edge'], '--', file];
}

Future<List<String>> _printers() async {
  try {
    final r = await Process.run('lpstat', ['-e']);
    return r.exitCode == 0 ? [for (final l in '${r.stdout}'.split('\n')) if (l.trim().isNotEmpty) l.trim()] : [];
  } on ProcessException {
    return [];
  }
}

Future<bool> _wide(DocSession s) async {
  try {
    return await tooWide(s.engine);
  } catch (_) {
    return false;
  }
}

Future<void> printDocument(BuildContext context, ForgePalette p, DocSession s) async {
  final printers = await _printers();
  if (!context.mounted) return;
  if (printers.isEmpty) {
    await ask(context, p, 'No printer', 'No printer is set up on this computer. File > Export as PDF makes a file to print elsewhere.', ['Close']);
    return;
  }
  var printer = printers.first;
  var duplex = false, fit = false;
  final wide = s.kind == DocKind.sheet && await _wide(s);
  if (!context.mounted) return;
  final copies = TextEditingController(text: '1'), pages = TextEditingController();
  final go = await showForge<bool>(context, p,
      title: 'Print',
      body: StatefulBuilder(
        builder: (context, set) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          DropdownButton<String>(
            value: printer,
            isExpanded: true,
            dropdownColor: p.surface,
            items: [for (final n in printers) DropdownMenuItem(value: n, child: Text(n, style: TextStyle(color: p.text)))],
            onChanged: (v) => set(() => printer = v!),
          ),
          forgeField(p, copies, label: 'Copies'),
          forgeField(p, pages, label: 'Pages (all, or such as 1-3,5)'),
          CheckboxListTile(value: duplex, dense: true, contentPadding: EdgeInsets.zero, title: Text('Both sides', style: TextStyle(color: p.text)), onChanged: (v) => set(() => duplex = v!)),
          if (wide)
            CheckboxListTile(value: fit, dense: true, contentPadding: EdgeInsets.zero, title: Text('Fit each sheet to one page wide', style: TextStyle(color: p.text)), onChanged: (v) => set(() => fit = v!)),
        ]),
      ),
      actions: (c) => [
            PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(c)),
            PillButton(palette: p, label: 'Print', filled: true, onTap: () => Navigator.pop(c, true)),
          ]);
  if (go != true || !context.mounted) return;
  final file = '${s.recovery.directory.path}/print-job.pdf';
  final failed = await s.exportPdf(file, fitWide: fit);
  String? error = failed;
  if (error == null) {
    final args = lpArguments(printer, copies.text, pages.text, duplex, file);
    if (args == null) {
      error = 'Check the number of copies and the pages.';
    } else {
      final r = await Process.run('lp', args);
      if (r.exitCode != 0) error = '${r.stderr}';
    }
  }
  if (File(file).existsSync()) File(file).deleteSync();
  if (error != null && context.mounted) await ask(context, p, 'It was not printed', error, ['Close']);
}
