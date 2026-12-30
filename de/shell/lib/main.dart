// hearth-shell: Hearth's desktop chrome, all in one Flutter engine with five
// views, and a sixth that is up while Touchstone has a question to ask (see
// linux/runner/my_application.cc): the panel along the top, the
// dock along the bottom, the now-playing card above it, the overlay for
// everything that pops up, and the desktop widgets (on the wallpaper, under
// the windows). Talks to hearth-comp and
// hearth-daemon through forge_bridge (Rust).

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart';

import 'forge_widgets/data.dart';
import 'forge_widgets/desktop.dart';
import 'services/changed_views.dart';
import 'services/icon_warmer.dart';
import 'services/shell_state.dart';
import 'services/surfaces.dart';
import 'surfaces/ask.dart';
import 'surfaces/dock.dart';
import 'surfaces/overlay.dart';
import 'surfaces/panel.dart';
import 'surfaces/playing.dart';

const _surfaces = MethodChannel('forge/surfaces');

Future<void> main() async {
  ShellBinding.ensureInitialized();
  // A steady caret. Each blink was a frame of the whole engine, so every
  // surface committed twice a second and the live glass under an open popup
  // was blurred again for nothing.
  EditableText.debugDeterministicCursor = true;
  await RustLib.init();
  final roles = <int, String>{};
  try {
    final r = await _surfaces.invokeMapMethod<int, String>('roles');
    roles.addAll(r ?? const {});
  } catch (_) {
    // Not under the Hearth runner (flutter test, a plain window): the one
    // view is the panel.
  }
  final data = ShellWidgetData();
  WidgetData.instance = data;
  registerWidgets();
  await WidgetsStore.instance.load();
  await ShellState.instance.start();
  IconWarmer(ShellState.instance).start();
  // The shell is who says a focus phase has ended.
  FocusTimer.instance.arm(data.focusEnded);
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
    ShellState.instance.askView.addListener(didChangeMetrics);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ShellState.instance.askView.removeListener(didChangeMetrics);
    super.dispose();
  }

  @override
  void didChangeMetrics() => setState(() {});

  Widget _surface(ui.FlutterView view) {
    // A view nobody has named (the question's, between questions) stays empty;
    // without the runner the one view is the panel.
    final role = view.viewId == ShellState.instance.askView.value ? 'ask' : widget.roles[view.viewId] ?? (widget.roles.isEmpty ? 'panel' : null);
    if (role == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: surfaceChanges(role),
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

/// The surface, rebuilt when what it shows changes (MaterialApp builds its
/// home route once, so the listening has to happen inside it).
class _Live extends StatelessWidget {
  const _Live({required this.role});
  final String role;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: surfaceChanges(role),
      // ignore: prefer_const_constructors
      builder: (context, _) => switch (role) {
        'ask' => AskSurface(),
        'overlay' => OverlaySurface(),
        'widgets' => DesktopWidgets(),
        'dock' => DockSurface(),
        'playing' => NowPlaying(),
        _ => PanelSurface(),
      },
    );
  }
}
