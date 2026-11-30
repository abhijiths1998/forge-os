// forge-shell: ForgeDE's desktop chrome, all in one Flutter engine with three
// views (see linux/runner/my_application.cc): the panel along the top,
// the overlay for everything that pops up, and the desktop widgets (on the
// wallpaper, under the windows). Talks to forge-comp and
// forge-daemon through forge_bridge (Rust).

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart';

import 'forge_widgets/desktop.dart';
import 'forge_widgets/gate.dart';
import 'forge_widgets/kinds/all.dart';
import 'forge_widgets/store.dart';
import 'services/shell_state.dart';
import 'surfaces/overlay.dart';
import 'surfaces/panel.dart';

const _surfaces = MethodChannel('forge/surfaces');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  final roles = <int, String>{};
  try {
    final r = await _surfaces.invokeMapMethod<int, String>('roles');
    roles.addAll(r ?? const {});
  } catch (_) {
    // Not under the ForgeDE runner (flutter test, a plain window): the one
    // view is the panel.
  }
  registerWidgets();
  await WidgetsStore.instance.load();
  await ShellState.instance.start();
  runWidget(ShellViews(roles: roles));
}

/// One View per native surface, rebuilt as views come and go.
class ShellViews extends StatefulWidget {
  const ShellViews({super.key, required this.roles});
  final Map<int, String> roles;

  @override
  State<ShellViews> createState() => _ShellViewsState();
}

class _ShellViewsState extends State<ShellViews> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => setState(() {});

  Widget _surface(ui.FlutterView view) {
    final role = widget.roles[view.viewId] ?? 'panel';
    return ListenableBuilder(
      listenable: _listenable(role),
      builder: (context, _) {
        final s = ShellState.instance;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: s.palette.materialTheme(),
          color: Colors.transparent,
          home: _Live(role: role),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    return ViewCollection(views: [for (final v in views) View(view: v, child: _surface(v))]);
  }
}

/// The surface, rebuilt on every state change (MaterialApp builds its home
/// route once, so the listening has to happen inside it).
class _Live extends StatelessWidget {
  const _Live({required this.role});
  final String role;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _listenable(role),
      // ignore: prefer_const_constructors
      builder: (context, _) => switch (role) {
        'overlay' => OverlaySurface(),
        'widgets' => DesktopWidgets(),
        _ => PanelSurface(),
      },
    );
  }
}

/// What a surface rebuilds on: the shell's state, or for the desktop
/// widgets the same held back while they're covered (forge_widgets/gate.dart).
Listenable _listenable(String role) => role == 'widgets' ? DesktopGate.instance : ShellState.instance;
