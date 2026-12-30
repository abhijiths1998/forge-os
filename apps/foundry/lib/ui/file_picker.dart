// Open and Save As: folders, the files this can read, and a name.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../doc/files.dart';
import 'dialogs.dart';

/// "x.pdf.pdf" as "x.pdf". The box opens with only the stem picked out, so a
/// whole name typed over it keeps our ending too: theirs is the one meant.
String oneExtension(String path, Iterable<String> formats) {
  final parts = path.split('/').last.split('.');
  if (parts.length < 3) return path;
  final last = parts.last.toLowerCase(), before = parts[parts.length - 2].toLowerCase();
  return formats.contains(last) && formats.contains(before) ? path.substring(0, path.length - last.length - 1) : path;
}

/// The chosen path, or null. With [saveFormats] it asks for a name and format.
Future<String?> pickFile(BuildContext context, ForgePalette p,
    {required String title, List<String>? extensions, Map<String, String>? formats, String? name, String? folder}) {
  var dir = folder ?? homeDir;
  if (folder == null) {
    for (final d in ['Documents', 'Pictures']) {
      final candidate = '$homeDir/$d';
      final wanted = d == 'Pictures' ? (extensions?.contains('png') ?? false) : !(extensions?.contains('png') ?? false);
      if (wanted && Directory(candidate).existsSync()) dir = candidate;
    }
  }
  // The name is offered picked without its ending, so that typing replaces it.
  final offered = name ?? '';
  final dot = offered.lastIndexOf('.');
  final nameText = TextEditingController.fromValue(TextEditingValue(
      text: offered, selection: TextSelection(baseOffset: 0, extentOffset: dot > 0 ? dot : offered.length)));
  var format = formats?.keys.first;
  var hidden = false;
  return showForge<String>(context, p,
      title: title,
      width: 620,
      body: StatefulBuilder(builder: (context, set) {
        final folders = <String>[], files = <String>[];
        String? error;
        try {
          for (final e in Directory(dir).listSync(followLinks: true)) {
            final n = e.path.split('/').last;
            if (!hidden && n.startsWith('.')) continue;
            if (e is Directory) {
              folders.add(n);
            } else if (extensions == null || extensions.contains(n.split('.').last.toLowerCase())) {
              files.add(n);
            }
          }
        } on FileSystemException catch (e) {
          error = e.osError?.message ?? e.message;
        }
        folders.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        files.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

        Future<void> accept(String entered) async {
          var path = entered.trim();
          if (path.isEmpty) return;
          if (path.startsWith('~')) path = '$homeDir${path.substring(1)}';
          if (!path.startsWith('/')) path = dir == '/' ? '/$path' : '$dir/$path';
          if (Directory(path).existsSync()) {
            set(() {
              dir = path;
              nameText.text = '';
            });
            return;
          }
          if (formats != null) {
            final ext = path.split('/').last.contains('.') ? path.split('.').last.toLowerCase() : '';
            if (!formats.containsKey(ext)) path = '$path.$format';
            path = oneExtension(path, formats.keys);
            if (File(path).existsSync()) {
              final yes = await ask(context, p, 'Replace the file?', '${path.split('/').last} is already there.', ['Cancel', 'Replace']);
              if (yes != 'Replace') return;
            }
          } else if (!File(path).existsSync()) {
            return;
          }
          if (context.mounted) Navigator.pop(context, path);
        }

        Widget row(String n, IconData icon, VoidCallback onTap) => InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(children: [
                  Icon(icon, size: 17, color: icon == Icons.folder_rounded ? p.accent : p.dimText),
                  const SizedBox(width: 10),
                  Expanded(child: Text(n, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, color: p.text))),
                ]),
              ),
            );

        return SizedBox(
          // Its path and buttons stay in view in a small window.
          height: (MediaQuery.sizeOf(context).height - 150).clamp(160, 440),
          child: Column(children: [
            Row(children: [
              IconButton(
                  tooltip: 'Up a folder',
                  icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                  onPressed: dir == '/' ? null : () => set(() => dir = Directory(dir).parent.path)),
              IconButton(tooltip: 'Home', icon: const Icon(Icons.home_rounded, size: 18), onPressed: () => set(() => dir = homeDir)),
              Expanded(child: Text(dir, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: p.dimText))),
              IconButton(
                  tooltip: hidden ? 'Hide hidden files' : 'Show hidden files',
                  icon: Icon(hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded, size: 17),
                  onPressed: () => set(() => hidden = !hidden)),
            ]),
            Expanded(
              child: error != null
                  ? Center(child: Text(error, style: TextStyle(color: p.dimText)))
                  : ListView(children: [
                      for (final f in folders)
                        row(f, Icons.folder_rounded, () => set(() => dir = dir == '/' ? '/$f' : '$dir/$f')),
                      for (final f in files)
                        row(f, Icons.description_outlined, () {
                          if (formats == null) {
                            accept(f);
                          } else {
                            set(() => nameText.text = f);
                          }
                        }),
                    ]),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: nameText,
                  autofocus: true,
                  onSubmitted: accept,
                  style: TextStyle(fontSize: 14, color: p.text),
                  decoration: InputDecoration(labelText: formats == null ? 'Name or path' : 'Save as', isDense: true),
                ),
              ),
              if (formats != null) ...[
                const SizedBox(width: 10),
                // Long names of formats must not squeeze the file's name.
                Expanded(
                  flex: 2,
                  child: DropdownButton<String>(
                  isExpanded: true,
                  value: format,
                  dropdownColor: p.surface,
                  style: TextStyle(fontSize: 13, color: p.text),
                  items: [for (final f in formats.entries) DropdownMenuItem(value: f.key, child: Text('.${f.key} · ${f.value}', overflow: TextOverflow.ellipsis))],
                  onChanged: (v) => set(() {
                    format = v;
                    final n = nameText.text;
                    final dot = n.lastIndexOf('.');
                    if (dot > 0 && formats.containsKey(n.substring(dot + 1).toLowerCase())) nameText.text = '${n.substring(0, dot)}.$v';
                  }),
                  ),
                ),
              ],
              const SizedBox(width: 10),
              PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(context)),
              const SizedBox(width: 8),
              PillButton(palette: p, label: formats == null ? 'Open' : 'Save', filled: true, onTap: () => accept(nameText.text)),
            ]),
          ]),
        );
      }));
}
