// Smelter: opens a downloaded package, says what it is and installs it the
// right way.
//
//   smelter [FILE]                  the window
//   smelter list | remove | inspect  no window (bin/smelter_cli.dart)
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:forge_ui/forge_ui.dart';

import 'core/base.dart';
import 'ui/app.dart';
import 'ui/controller.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = Controller(Env.system());
  runApp(SmelterApp(controller: controller, palette: ForgePalette.current()));
  // A menu entry's "--open ID". A file of that name comes after "--".
  if (args.length == 2 && args.first == '--open') {
    controller.openInstalled(args[1]);
    return;
  }
  final files = args.where((a) => a != '--');
  if (files.isNotEmpty) controller.openFile(files.first);
}
