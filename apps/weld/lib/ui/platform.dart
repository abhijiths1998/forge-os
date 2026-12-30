// What the window needs from the desktop: the file chooser and drops (both in
// linux/runner, with GTK), the clipboard and the file manager.
import 'dart:io';

import 'package:flutter/services.dart';

class Desktop {
  Desktop() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'dropped':
          onDrop?.call([...(call.arguments as List).whereType<String>()]);
        case 'dragging':
          onDragging?.call(call.arguments == true);
      }
      return null;
    });
  }

  static const _channel = MethodChannel('weld/files');

  void Function(List<String> paths)? onDrop;
  void Function(bool over)? onDragging;

  Future<List<String>> pickFiles() async {
    final r = await _channel.invokeListMethod<String>('pick');
    return r ?? const [];
  }

  /// Lets phones through Forge's firewall; the system asks for the password.
  Future<bool> allowPhones() async {
    try {
      final r = await Process.run('pkexec', ['/usr/bin/forge-firewall', 'allow', 'phones']);
      return r.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  /// Opens a folder or file the user asked for, in their own app for it.
  Future<bool> open(String path) async {
    for (final command in ['ingot', 'forge-files', 'xdg-open']) {
      try {
        await Process.start(command, [path], mode: ProcessStartMode.detached);
        return true;
      } on ProcessException {
        continue;
      }
    }
    return false;
  }
}
