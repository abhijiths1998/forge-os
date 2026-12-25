// The Arcade's title bar: the Still Water dots and its name (forge_ui).
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

class TitleStrip extends StatelessWidget {
  const TitleStrip({super.key, required this.palette, this.onClose});

  final ForgePalette palette;

  /// Defaults to closing the window through the runner.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => WindowBar(palette: palette, title: 'Forge Arcade', onClose: onClose);
}
