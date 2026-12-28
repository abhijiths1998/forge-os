// Mettle: the models of Forge's AI assistant. forge-assistant does the work,
// Striker runs the model; this shows both (README).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'home.dart';
import 'mettle.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(MettleApp(programs: Programs()));
}

class MettleApp extends StatefulWidget {
  const MettleApp({super.key, required this.programs});
  final Programs programs;

  @override
  State<MettleApp> createState() => _MettleAppState();
}

class _MettleAppState extends State<MettleApp> {
  var _palette = ForgePalette.current();
  StreamSubscription<FileSystemEvent>? _theme;
  late final _mettle = Mettle(widget.programs)..start();

  @override
  void initState() {
    super.initState();
    final folder = ForgeTheme.currentFile.parent;
    if (folder.existsSync()) {
      _theme = folder.watch().where(ForgeTheme.isThemeChange).listen((_) {
        if (mounted) setState(() => _palette = ForgePalette.current());
      });
    }
  }

  @override
  void dispose() {
    _theme?.cancel();
    _mettle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Mettle',
    debugShowCheckedModeBanner: false,
    theme: _palette.materialTheme(),
    color: Colors.transparent,
    home: Home(mettle: _mettle, palette: _palette),
  );
}
