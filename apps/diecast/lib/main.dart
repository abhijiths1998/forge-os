// Diecast: turns a website into an app with its own window, icon and
// launcher entry, run by the installed Chromium-family browser.
//   diecast [--new URL] [--show ID]
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core/browser.dart';
import 'core/store.dart';
import 'core/urls.dart';
import 'form.dart';
import 'parts.dart';

void main(List<String> args) => runApp(DiecastApp(store: Store(Platform.environment), args: args));

class DiecastApp extends StatefulWidget {
  const DiecastApp({super.key, required this.store, this.args = const [], this.palette});

  final Store store;
  final List<String> args;

  /// For tests; else the desktop's theme.
  final ForgePalette? palette;

  @override
  State<DiecastApp> createState() => _DiecastAppState();
}

class _DiecastAppState extends State<DiecastApp> {
  late ForgePalette _p = widget.palette ?? ForgePalette.current();
  Timer? _themePoll;
  final _navigator = GlobalKey<NavigatorState>();

  List<WebApp> _apps = [];

  /// The app shown; null is the form for a new one.
  String? _selected;
  bool _editing = false;

  /// Grows with each new form, so it starts empty.
  int _form = 0;
  String? _startUrl;
  String? _message;
  late final Browser? _browser = findBrowser(widget.store.env);

  Store get store => widget.store;
  WebApp? get _app => _apps.where((a) => a.id == _selected).firstOrNull;

  @override
  void initState() {
    super.initState();
    _apps = store.apps();
    final args = widget.args;
    String? value(String flag) {
      final i = args.indexOf(flag);
      return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
    }

    _startUrl = value('--new');
    _selected = value('--show');
    if (_startUrl == null && _selected == null && _apps.isNotEmpty) _selected = _apps.first.id;
    if (widget.palette == null) {
      _themePoll = Timer.periodic(const Duration(seconds: 3), (_) {
        final p = ForgePalette.current();
        if (p.theme.toJson().toString() != _p.theme.toJson().toString()) setState(() => _p = p);
        // The command line may have changed the list.
        final apps = store.apps();
        if (apps.map((a) => '${a.toJson()}').join() != _apps.map((a) => '${a.toJson()}').join()) {
          setState(() => _apps = apps);
        }
      });
    }
  }

  @override
  void dispose() {
    _themePoll?.cancel();
    super.dispose();
  }

  void _new() => setState(() {
        _selected = null;
        _editing = false;
        _startUrl = null;
        _message = null;
        _form++;
      });

  void _show(String id) => setState(() {
        _selected = id;
        _editing = false;
        _message = null;
      });

  void _saved(WebApp app) => setState(() {
        _apps = store.apps();
        final added = !_editing;
        _selected = app.id;
        _editing = false;
        _message = added ? '${app.name} is in the launcher now.' : 'Saved.';
      });

  Future<void> _open(WebApp app) async {
    try {
      await store.open(app.id);
      setState(() => _message = null);
    } on Refused catch (e) {
      setState(() => _message = e.message);
    } on Exception catch (e) {
      setState(() => _message = 'Could not open ${app.name}: $e');
    }
  }

  Future<void> _remove(WebApp app) async {
    final p = _p;
    final Removal all;
    try {
      all = store.planRemoval(app.id);
    } on Refused catch (e) {
      setState(() => _message = e.message);
      return;
    }
    final keep = await showDialog<bool>(
      context: _navigator.currentContext!,
      barrierColor: Colors.black38,
      builder: (context) => RemoveDialog(palette: p, plan: all, base: store.dataHome, home: store.env['HOME'] ?? ''),
    );
    if (keep == null || !mounted) return;
    try {
      store.remove(store.planRemoval(app.id, keepData: keep));
      setState(() {
        _apps = store.apps();
        _selected = null;
        _form++;
        _message = '${app.name} was removed.';
      });
    } on Refused catch (e) {
      setState(() => _message = e.message);
    } on FileSystemException catch (e) {
      setState(() => _message = 'Could not remove it: ${e.message} (${e.path})');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return MaterialApp(
      navigatorKey: _navigator,
      debugShowCheckedModeBanner: false,
      title: 'Diecast',
      color: Colors.transparent,
      theme: p.materialTheme(),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: !p.motion || MediaQuery.disableAnimationsOf(context)),
        child: child!,
      ),
      home: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyN, control: true): _new,
          const SingleActivator(LogicalKeyboardKey.keyW, control: true): () => windowChrome('close'),
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (_editing) {
              setState(() => _editing = false);
            } else if (_selected == null && _apps.isNotEmpty) {
              _show(_apps.first.id);
            }
          },
        },
        child: Scaffold(
          backgroundColor: p.window,
          body: FocusTraversalGroup(
            child: Row(children: [
              _sidebar(p),
              Expanded(child: _main(p)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _sidebar(ForgePalette p) => Container(
        width: 248,
        color: p.sidebar,
        child: Column(children: [
          SidebarHead(palette: p),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('new'),
                onPressed: _new,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('New app'),
              ),
            ),
          ),
          Expanded(
            child: _apps.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text('The apps you make are listed here.',
                        textAlign: TextAlign.center, style: StillWater.of(p).small),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                    children: [
                      for (final a in _apps)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Material(
                            color: a.id == _selected ? p.selected : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            child: ListTile(
                              key: ValueKey('app-${a.id}'),
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              leading: AppIcon(store: store, id: a.id, size: 30),
                              title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(a.url.host, maxLines: 1, overflow: TextOverflow.ellipsis),
                              onTap: () => _show(a.id),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ]),
      );

  Widget _main(ForgePalette p) {
    final s = StillWater.of(p);
    final app = _app;
    return Column(children: [
      const SizedBox(height: 28, width: double.infinity, child: WindowDragArea()),
      if (_browser == null) Banner2(palette: p, text: noBrowser, error: true),
      if (_message != null) Banner2(palette: p, text: _message!),
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(32, 4, 32, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 580),
              child: app != null && !_editing
                  ? _detail(p, s, app)
                  : AppForm(
                      key: ValueKey(app == null ? 'new-$_form' : 'edit-${app.id}'),
                      palette: p,
                      store: store,
                      editing: app,
                      browser: _browser?.name,
                      startUrl: app == null ? _startUrl : null,
                      onSaved: _saved,
                      onCancel: app == null ? null : () => setState(() => _editing = false),
                    ),
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _detail(ForgePalette p, StillWater s, WebApp app) => Column(children: [
        const SizedBox(height: 28),
        AppIcon(store: store, id: app.id, size: 112),
        const SizedBox(height: 18),
        Text(app.name, textAlign: TextAlign.center, style: weighted(700, size: 24, color: s.ink)),
        const SizedBox(height: 6),
        SelectableText('${app.url}', textAlign: TextAlign.center, style: s.small),
        const SizedBox(height: 22),
        Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
          FilledButton.icon(
            key: const ValueKey('open'),
            autofocus: true,
            onPressed: _browser == null ? null : () => _open(app),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('Open'),
          ),
          PillButton(palette: p, icon: Icons.edit_rounded, label: 'Edit', onTap: () => setState(() => _editing = true)),
          PillButton(palette: p, icon: Icons.delete_outline_rounded, label: 'Remove…', onTap: () => _remove(app)),
        ]),
        const SizedBox(height: 28),
        GlassCard(
          palette: p,
          child: Row(children: [
            Icon(app.shared ? Icons.people_alt_outlined : Icons.lock_outline_rounded, color: s.ink, size: 22),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(app.shared ? 'Shares ${_browser?.name ?? 'the browser'}\'s sign-in' : 'Its own sign-in',
                    style: s.strong),
                Text(
                    app.shared
                        ? 'It opens in your normal browser profile, with the accounts you are signed in to there.'
                        : 'Cookies and sign-in are kept for this app alone, apart from your browser.',
                    style: s.small),
              ]),
            ),
          ]),
        ),
      ]);
}
