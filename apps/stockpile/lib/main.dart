// Stockpile: back up, and clean up without losing anything. The work is done
// by stockpile-core (core/); this window asks, shows and confirms.
import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'backend.dart';
import 'dialogs.dart';
import 'model.dart';
import 'screens.dart' as screens;
import 'ui.dart';
import 'words.dart';

void main() => runApp(StockpileApp(backend: CoreBackend()));

class StockpileApp extends StatefulWidget {
  const StockpileApp({super.key, required this.backend, this.model});

  final Backend backend;
  final Model? model;

  @override
  State<StockpileApp> createState() => _StockpileAppState();
}

class _StockpileAppState extends State<StockpileApp> {
  late final Model m = widget.model ?? Model(widget.backend);
  ForgePalette _p = ForgePalette.current();
  Timer? _theme;
  Timer? _drives;
  late final _exit = AppLifecycleListener(
    onExitRequested: () async {
      widget.backend.dispose();
      return AppExitResponse.exit;
    },
  );

  @override
  void initState() {
    super.initState();
    _exit;
    // The desktop's theme, followed while the window is open.
    _theme = Timer.periodic(const Duration(seconds: 2), (_) {
      final p = ForgePalette.current();
      if (p.theme.toJson().toString() != _p.theme.toJson().toString()) setState(() => _p = p);
    });
    // A drive plugged in while the window is open shows up by itself.
    _drives = Timer.periodic(const Duration(seconds: 4), (_) {
      if (m.screen != Screen.choose && m.screen != Screen.restore) return;
      if (m.working || m.ask != null) return;
      m.detect();
    });
    if (widget.model == null) m.start();
  }

  @override
  void dispose() {
    _theme?.cancel();
    _drives?.cancel();
    _exit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = Look(_p);
    return MaterialApp(
      title: 'Stockpile',
      debugShowCheckedModeBanner: false,
      theme: _p.materialTheme(),
      themeAnimationDuration: look.moves ? kThemeAnimationDuration : Duration.zero,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: !look.moves || MediaQuery.disableAnimationsOf(context)),
        child: Style(look: look, child: child!),
      ),
      home: Window(m),
    );
  }
}

class Window extends StatelessWidget {
  const Window(this.m, {super.key});

  final Model m;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        final page = switch (m.screen) {
          Screen.choose => screens.choose(m),
          Screen.review => screens.review(m),
          Screen.check => screens.check(m),
          Screen.running => screens.running(m),
          Screen.done => screens.done(m),
          Screen.restore => screens.restore(m),
          Screen.settings => screens.settings(m),
        };
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (m.ask == null && !m.working) page.back?.call();
            },
            const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
              if (m.ask == null && !m.working) page.back?.call();
            },
          },
          // A scope of its own, so that keys still arrive when the focused
          // button's screen has gone.
          child: FocusScope(
            autofocus: true,
            child: Scaffold(
              backgroundColor: l.p.window,
              body: Stack(
                children: [
                  ExcludeFocus(
                    excluding: m.ask != null,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Sidebar(m),
                        Expanded(child: _Content(m, page)),
                      ],
                    ),
                  ),
                  if (m.ask != null) ...[
                    const ModalBarrier(dismissible: false),
                    Positioned.fill(
                      child: FocusScope(
                        autofocus: true,
                        child: CallbackShortcuts(
                          bindings: {
                            // Escape is always the harmless way out.
                            const SingleActivator(LogicalKeyboardKey.escape): () => m.answer(null),
                          },
                          child: Focus(
                            autofocus: true,
                            child: ColoredBox(
                              color: l.p.surface.withValues(alpha: 0.6),
                              child: AskDialog(key: ValueKey(m.ask), q: m.ask!, answer: m.answer),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar(this.m);

  final Model m;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    final locked = m.screen == Screen.running || m.working;
    Widget item(String name, IconData icon, bool on, VoidCallback go) => Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: on ? l.s.selected : Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          hoverColor: l.p.hover,
          focusColor: l.s.selected,
          onTap: locked || on ? null : go,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Icon(icon, size: 18, color: l.s.ink),
                const SizedBox(width: 10),
                Text(name, style: l.s.strong),
              ],
            ),
          ),
        ),
      ),
    );
    final backing = m.screen != Screen.restore && m.screen != Screen.settings;
    return Container(
      width: 212,
      color: l.p.sidebar,
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SidebarHead(palette: l.p),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                item('Back up', Icons.backup_rounded, backing, () {
                  m.screen = Screen.choose;
                  m.problem = '';
                  m.touch();
                }),
                item('Restore', Icons.settings_backup_restore_rounded, m.screen == Screen.restore, m.openRestore),
                item('Settings', Icons.tune_rounded, m.screen == Screen.settings, () {
                  m.screen = Screen.settings;
                  m.problem = '';
                  m.touch();
                }),
              ],
            ),
          ),
          const Spacer(),
          if (m.settings.dest.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(leaf(m.settings.dest), style: l.s.strong, overflow: TextOverflow.ellipsis),
                  Text(m.free == null ? 'Not there just now' : '${size(m.free!)} free', style: l.s.small),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Content extends StatelessWidget {
  const _Content(this.m, this.page);

  final Model m;
  final screens.Page page;

  @override
  Widget build(BuildContext context) {
    final l = Style.of(context);
    // The footer says what went wrong where the screen has nothing to say.
    final note = page.note.isNotEmpty ? page.note : m.problem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 22, child: WindowDragArea()),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(30, 0, 30, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(page.head, style: weighted(300, size: 30, color: l.s.ink, letterSpacing: -0.6, height: 1.2)),
                ),
                const SizedBox(height: 5),
                Text(page.lead, style: weighted(500, size: 14, color: l.s.dim)),
                const SizedBox(height: 18),
                Expanded(child: page.body),
                const SizedBox(height: 14),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Row(
                    children: [
                      if (page.back != null) ...[Button('Back', m.working ? null : page.back), const SizedBox(width: 10)],
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(note, style: l.s.small, maxLines: 2, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                      for (final a in page.actions) ...[const SizedBox(width: 10), a],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
