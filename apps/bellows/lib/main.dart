// Bellows: voice typing anywhere, recognised on this computer. The runner
// (linux/runner/main.cc) starts this either as the listener with its pill or
// as the settings window.
// As every Forge app: material_ui isn't used here yet.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'pill.dart';
import 'settings_page.dart';

void main(List<String> args) {
  if (args.isNotEmpty && args.first == 'daemon') {
    runApp(PillApp(command: args.length > 1 ? args[1] : 'toggle'));
  } else {
    runApp(const SettingsApp());
  }
}
