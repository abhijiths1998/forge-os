import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:rekindle_page/updates.dart';

void main() => runApp(const UpdatesApp());

class UpdatesApp extends StatefulWidget {
  const UpdatesApp({super.key});

  @override
  State<UpdatesApp> createState() => _UpdatesAppState();
}

class _UpdatesAppState extends State<UpdatesApp> {
  ForgePalette _p = ForgePalette.current();
  late final Timer _theme;

  @override
  void initState() {
    super.initState();
    // The desktop's theme, followed while the window is open.
    _theme = Timer.periodic(const Duration(seconds: 2), (_) {
      final p = ForgePalette.current();
      if (p.theme.toJson().toString() != _p.theme.toJson().toString()) setState(() => _p = p);
    });
  }

  @override
  void dispose() {
    _theme.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Updates',
        debugShowCheckedModeBanner: false,
        theme: _p.materialTheme(),
        home: Scaffold(
          backgroundColor: _p.surface,
          body: SingleChildScrollView(padding: const EdgeInsets.all(24), child: UpdatesPage(palette: _p)),
        ),
      );
}
