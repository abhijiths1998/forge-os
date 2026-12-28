// Striker's panel. The thinking is `striker serve` (core/); this shows it.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'assistant.dart';
import 'core.dart';
import 'panel.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  final assistant = args.contains('--assistant');
  // A caret that blinks would redraw an idle window twice a second.
  if (assistant) EditableText.debugDeterministicCursor = true;
  runApp(StrikerApp(core: ProcessCore(assistant ? 'chat' : 'serve'), assistant: assistant));
}

class StrikerApp extends StatefulWidget {
  const StrikerApp({super.key, required this.core, this.assistant = false});

  final Core core;
  final bool assistant;

  @override
  State<StrikerApp> createState() => _StrikerAppState();
}

class _StrikerAppState extends State<StrikerApp> {
  var _palette = ForgePalette.current();
  StreamSubscription<FileSystemEvent>? _theme;

  @override
  void initState() {
    super.initState();
    // Asked for light mode, the panel turns light with everything else.
    final folder = ForgeTheme.currentFile.parent;
    if (folder.existsSync()) {
      _theme = folder.watch().where(ForgeTheme.isThemeChange).listen((_) {
        final theme = ForgeTheme.current();
        if (theme != null && mounted) setState(() => _palette = ForgePalette.of(theme));
      });
    }
  }

  @override
  void dispose() {
    _theme?.cancel();
    widget.core.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Striker',
        debugShowCheckedModeBanner: false,
        theme: _palette.materialTheme(),
        color: Colors.transparent,
        home: Scaffold(
            body: widget.assistant ? Assistant(core: widget.core, palette: _palette) : Panel(core: widget.core, palette: _palette)),
      );
}
