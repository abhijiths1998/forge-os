// The window itself, through the runner (linux/runner/my_application.cc):
// Hyprland draws no titlebar, so the app drags, closes and goes full screen
// by asking GTK.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

const _channel = MethodChannel('org.forgeos.firebrand/window');

Future<void> windowCall(String method, [Object? args]) async {
  try {
    await _channel.invokeMethod<void>(method, args);
  } on MissingPluginException {
    // Tests, or a runner without the channel.
  }
}

/// Brings the window forward over a running game. GTK's present is only a
/// hint on Wayland, so on Hyprland ask the compositor too.
Future<void> bringToFront() async {
  await windowCall('present');
  if (Platform.environment['HYPRLAND_INSTANCE_SIGNATURE'] == null) return;
  try {
    await Process.run('hyprctl', ['dispatch', 'focuswindow', 'class:org.forgeos.firebrand']);
  } on ProcessException {
    // No hyprctl; the GTK hint is all we have.
  }
}

/// Hands the screen back to the game. Hyprland has no minimising, so there
/// focus the window that had it before; elsewhere minimise.
Future<void> returnToGame() async {
  if (Platform.environment['HYPRLAND_INSTANCE_SIGNATURE'] != null) {
    try {
      await Process.run('hyprctl', ['dispatch', 'focuscurrentorlast']);
      return;
    } on ProcessException {
      // Fall through to the GTK way.
    }
  }
  await windowCall('minimize');
}

class TitleStrip extends StatelessWidget {
  const TitleStrip({super.key, required this.palette, this.trailing = const []});

  final ForgePalette palette;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) => WindowBar(palette: palette, title: 'Firebrand', trailing: trailing);
}
