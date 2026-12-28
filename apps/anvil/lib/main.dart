// Anvil: developer toolchains from Arch's own repositories, new projects and
// a health page. `anvil` (core/) does the work; this is only the window.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core.dart';
import 'health.dart';
import 'projects.dart';
import 'toolchains.dart';
import 'widgets.dart';

void main(List<String> args) => runApp(AnvilApp(start: args.isEmpty ? null : args.first));

const pages = [('Toolchains', Icons.handyman_outlined), ('New project', Icons.add_box_outlined), ('Open a project', Icons.folder_open_outlined), ('Health', Icons.monitor_heart_outlined)];

class AnvilApp extends StatefulWidget {
  const AnvilApp({super.key, this.core, this.start});

  final Core? core;

  /// A page to begin on: toolchains, new, open, open:FOLDER or health; or a
  /// set's id.
  final String? start;

  @override
  State<AnvilApp> createState() => _AnvilAppState();
}

class _AnvilAppState extends State<AnvilApp> {
  late final _core = widget.core ?? ProcessCore();
  ForgePalette _p = ForgePalette.current();
  late int _page = switch (widget.start?.split(':').first) { 'new' => 1, 'open' => 2, 'health' => 3, _ => 0 };
  late final _folder = (widget.start?.startsWith('open:') ?? false) ? widget.start!.substring(5) : null;
  late final _lifecycle = AppLifecycleListener(onResume: () => setState(() => _p = ForgePalette.current()));

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    final set = _page != 0 || widget.start == 'toolchains' ? null : widget.start;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Anvil',
      color: Colors.transparent,
      theme: p.materialTheme(),
      home: CallbackShortcuts(
        bindings: {
          for (var i = 0; i < pages.length; i++)
            SingleActivator(LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i), control: true): () => setState(() => _page = i),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: p.window,
            body: Row(children: [
              _sidebar(p),
              Expanded(
                child: Column(children: [
                  const SizedBox(height: 40, child: WindowDragArea()),
                  Expanded(
                    child: switch (_page) {
                      1 => NewProject(core: _core, palette: p, home: Platform.environment['HOME'] ?? ''),
                      2 => OpenProject(core: _core, palette: p, folder: _folder),
                      3 => Health(core: _core, palette: p),
                      _ => Toolchains(core: _core, palette: p, open: set),
                    },
                  ),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _sidebar(ForgePalette p) => Container(
        width: 200,
        color: p.card,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SidebarHead(palette: p),
          for (final (i, (name, icon)) in pages.indexed)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
              child: Semantics(
                selected: i == _page,
                child: Material(
                  color: i == _page ? p.selected : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    hoverColor: p.hover,
                    onTap: () => setState(() => _page = i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Row(children: [
                        Icon(icon, size: 17, color: i == _page ? p.accent : p.dimText),
                        const SizedBox(width: 10),
                        Expanded(child: Text(name, style: strong(p, 13), overflow: TextOverflow.ellipsis)),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          const Spacer(),
          Padding(padding: const EdgeInsets.all(14), child: Text('Ctrl+1 to 4 switches pages', style: dim(p, 11))),
        ]),
      );
}
