// The start menu's pins, in a small file of their own beside forge.toml
// (start-menu.json): the compositor and Settings have no use for them.

import 'dart:convert';
import 'dart:io';

import 'package:forge_ui/forge_ui.dart';

File defaultStartPinsFile() => File('${ForgeTheme.currentFile.parent.path}/start-menu.json');

Map<String, dynamic> _read(File file) {
  try {
    final j = jsonDecode(file.readAsStringSync());
    if (j is Map<String, dynamic>) return j;
  } catch (_) {
    // None yet, or broken: the defaults.
  }
  return {};
}

/// Null: nothing was pinned or unpinned yet.
List<String>? loadStartPins(File file) {
  final pinned = _read(file)['pinned'];
  return pinned is List ? [...pinned.whereType<String>()] : null;
}

/// Written whole and moved into place; other keys stay.
void saveStartPins(File file, List<String> pinned) {
  try {
    file.parent.createSync(recursive: true);
    final next = File('${file.path}.new')..writeAsStringSync('${jsonEncode({..._read(file), 'pinned': pinned})}\n');
    next.renameSync(file.path);
  } on FileSystemException catch (e) {
    stderr.writeln('start menu pins: $e');
  }
}
