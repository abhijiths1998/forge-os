// Writes the slide templates Foundry ships, templates/<id>.pptx, from the
// designs in tool/templates/. No options write all of them.
//
//   dart run tool/templates.dart [id…]
//
// tool/templates/proof.dart draws them and makes the start screen's pictures.
import 'dart:io';

import 'templates/all.dart';

void main(List<String> args) {
  final out = Directory('templates')..createSync();
  for (final e in designs.entries) {
    if (args.isNotEmpty && !args.contains(e.key)) continue;
    final bytes = write(e.value());
    File('${out.path}/${e.key}.pptx').writeAsBytesSync(bytes);
    print('${e.key}.pptx ${bytes.length ~/ 1024} KB');
  }
}
