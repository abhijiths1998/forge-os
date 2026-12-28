// Mould: environments to switch between, each undone completely. `mould`
// (core/) does the work; this is only the window.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core.dart';
import 'detail.dart';
import 'editor.dart';
import 'widgets.dart';

void main(List<String> args) => runApp(MouldApp(start: args.isEmpty ? null : args.first));

typedef Json = Map<String, dynamic>;

class MouldApp extends StatefulWidget {
  const MouldApp({super.key, this.core, this.start});

  final Core? core;

  /// A mould to begin on; `edit:ID` opens its editor, `switch:ID` the sheet.
  final String? start;

  @override
  State<MouldApp> createState() => _MouldAppState();
}

class _MouldAppState extends State<MouldApp> {
  late final _core = widget.core ?? ProcessCore();
  ForgePalette _p = ForgePalette.current();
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
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Mould',
        color: Colors.transparent,
        theme: _p.materialTheme(),
        home: Home(core: _core, palette: _p, start: widget.start),
      );
}

class Home extends StatefulWidget {
  const Home({super.key, required this.core, required this.palette, this.start});
  final Core core;
  final ForgePalette palette;
  final String? start;

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  Json? _all;
  String? _selected, _message;
  bool _bad = false, _editing = false;
  late var _pending = widget.start?.startsWith('switch:') ?? false;

  @override
  void initState() {
    super.initState();
    final s = widget.start;
    if (s != null) {
      _editing = s.startsWith('edit:');
      _selected = s.split(':').last;
    }
    _load();
  }

  Future<void> _load() async {
    try {
      final l = await widget.core.run(['list']) as Json;
      if (!mounted) return;
      setState(() {
        _all = l;
        final list = _list;
        if (!list.any((m) => m['id'] == _selected)) {
          _selected = (l['active'] ?? list.firstOrNull?['id']) as String?;
          _editing = false;
        }
      });
    } on MouldError catch (e) {
      if (mounted) setState(() { _all = {'moulds': [], 'errors': [], 'features': {}, 'icons': []}; _message = e.message; _bad = true; });
    }
  }

  List<Json> get _list => (_all?['moulds'] as List?)?.cast<Json>() ?? [];

  void _say(String? text, {bool bad = false}) => setState(() { _message = text; _bad = bad; });

  /// Runs one change, then reads everything again.
  Future<bool> _do(Future<String?> Function() work) async {
    _say(null);
    var ok = true;
    String? text;
    try {
      text = await work();
    } on MouldError catch (e) {
      (ok, text) = (false, e.message);
    }
    await _load();
    if (mounted) _say(text, bad: !ok);
    return ok;
  }

  Future<String?> _askName(String title, String initial) async {
    final p = widget.palette;
    final name = TextEditingController(text: initial);
    final yes = await ask(context, p, title: title, yes: 'OK', body: Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Field(palette: p, label: 'Name', controller: name),
    ));
    return yes && name.text.trim().isNotEmpty ? name.text.trim() : null;
  }

  Future<void> _new() async {
    final name = await _askName('A new mould', '');
    if (name == null) return;
    await _do(() async {
      final r = await widget.core.run(['new', name]) as Json;
      _selected = r['id'] as String; _editing = true;
      return null;
    });
  }

  Future<void> _copy(Json m) async {
    final name = await _askName('Copy ${m['name']}', '${m['name']} copy');
    if (name == null) return;
    await _do(() async {
      final r = await widget.core.run(['copy', m['id'] as String, name]) as Json;
      _selected = r['id'] as String;
      return null;
    });
  }

  String get _homeDir => Platform.environment['HOME'] ?? '';

  Future<String?> _askPath(String title, String initial, String yes) async {
    final p = widget.palette;
    final path = TextEditingController(text: initial);
    final ok = await ask(context, p, title: title, yes: yes, body: Padding(
      padding: const EdgeInsets.only(top: 6),
      child: SizedBox(width: 480, child: Field(palette: p, label: 'File', controller: path)),
    ));
    var t = path.text.trim();
    if (t.startsWith('~/')) t = '$_homeDir${t.substring(1)}';
    return ok && t.isNotEmpty ? t : null;
  }

  Future<void> _export(Json m) async {
    final path = await _askPath('Export ${m['name']}', '~/${m['id']}.mould', 'Export');
    if (path == null) return;
    await _do(() async {
      await widget.core.run(['export', m['id'] as String, path]);
      return 'Saved to $path';
    });
  }

  Future<void> _import() async {
    final path = await _askPath('Import a mould', '~/', 'Look inside');
    if (path == null) return;
    await _do(() async {
      final shown = await widget.core.run(['inspect', path]) as Json;
      if (!mounted) return null;
      final p = widget.palette;
      final yes = await ask(context, p, title: 'Import "${shown['name']}"?', yes: 'Import', body: Imported(palette: p, mould: shown));
      if (!yes) return null;
      final r = await widget.core.run(['import', path]) as Json;
      _selected = r['id'] as String;
      return 'Imported. Nothing has been switched or run.';
    });
  }

  Future<void> _delete(Json m) async {
    final p = widget.palette;
    final yes = await ask(context, p,
        title: 'Delete ${m['name']}?', yes: 'Delete', body: Text('Your copy of this mould is removed. A shipped mould of the same name comes back.', style: dim(p, 13)));
    if (!yes) return;
    await _do(() async {
      await widget.core.run(['delete', m['id'] as String]);
      return 'Deleted.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final m = _list.where((m) => m['id'] == _selected).firstOrNull;
    if (m != null && _pending) {
      _pending = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _switch(m));
    }
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): _new,
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): _import,
        const SingleActivator(LogicalKeyboardKey.escape): () => setState(() => _editing = false),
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
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Notice(_message!, palette: p, colour: _bad ? bad(p) : good(p), icon: _bad ? Icons.error_outline : Icons.check_circle_outline),
                  ),
                Expanded(
                  child: _all == null
                      ? Center(child: Text('Reading moulds…', style: dim(p, 13)))
                      : m == null
                          ? Center(child: Text('No moulds yet. Make one with Ctrl+N.', style: dim(p, 13)))
                          : _editing
                              ? Editor(
                                  key: ValueKey('edit-${m['id']}'),
                                  palette: p,
                                  mould: m,
                                  features: (_all!['features'] as Map).cast<String, dynamic>(),
                                  onCancel: () => setState(() => _editing = false),
                                  onSave: (edited) async {
                                    final ok = await _do(() async {
                                      await widget.core.run(['save', m['id'] as String], input: edited);
                                      return 'Saved.';
                                    });
                                    if (ok && mounted) setState(() => _editing = false);
                                  },
                                )
                              : Detail(
                                  key: ValueKey('show-${m['id']}'),
                                  palette: p,
                                  mould: m,
                                  active: _all!['active'] == m['id'],
                                  features: (_all!['features'] as Map).cast<String, dynamic>(),
                                  onSwitch: () => _switch(m),
                                  onUndo: _undo,
                                  onEdit: () => setState(() => _editing = true),
                                  onCopy: () => _copy(m),
                                  onExport: () => _export(m),
                                  onDelete: () => _delete(m),
                                  onFeature: (id, on) => _do(() async {
                                    await widget.core.run(['feature', on ? 'add' : 'remove', m['id'] as String, id]);
                                    return null;
                                  }),
                                ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _undo() => _do(() async {
        final r = await widget.core.run(['undo']) as Json;
        return ['Your desktop is back as it was.', ...(r['notes'] as List).cast<String>()].join('\n');
      });

  Future<void> _switch(Json m) => _do(() async {
        final id = m['id'] as String;
        final plan = await widget.core.run(['plan', id]) as Json;
        if (!mounted) return null;
        final allowed = <String>{};
        final choice = SwitchChoice();
        final p = widget.palette;
        final yes = await ask(context, p,
            title: 'Switch to ${m['name']}?', yes: 'Switch', body: SwitchSheet(palette: p, plan: plan, allowed: allowed, choice: choice));
        if (!yes) return null;
        final said = <String>[];
        if (choice.install) {
          try {
            final missing = (plan['missing_packages'] as List).cast<String>();
            final steps = <List<String>>[
              if (missing.isNotEmpty) ['add', '--packages', missing.join(',')],
              for (final set in (plan['anvil'] as List).cast<String>()) ['add', set],
            ];
            final plans = [for (final step in steps) await widget.core.anvilPlan(step)];
            final gone = {for (final a in plans) ...(a['unavailable'] as List).cast<String>()};
            if (gone.isNotEmpty) said.add('Not in the repositories, left out: ${gone.join(', ')}');
            // What each step adds that no step before it already has.
            final seen = <String>{};
            final each = [
              for (final a in plans) [for (final i in (a['install'] as List).cast<Json>()) if (seen.add(i['name'] as String)) i]
            ];
            if (seen.isNotEmpty) {
              if (!mounted) return null;
              final go = await ask(context, p,
                  title: 'Install these?',
                  yes: 'Install and switch',
                  body: InstallList(
                      palette: p, items: [for (final step in each) ...step], partial: plans.any((a) => a['partial'] == true), gone: gone.toList()));
              if (!go) return null;
              for (var n = 0; n < steps.length; n++) {
                if (each[n].isEmpty) continue;
                await widget.core.anvil([...steps[n], '--expect', each[n].map((i) => '${i['name']}=${i['version']}').join(',')]);
              }
            }
          } on MouldError catch (e) {
            // The desktop can still be switched.
            said.add('Not installed: ${e.message}');
          }
        }
        final r = await widget.core.run(['apply', id, if (!choice.open) '--no-open', for (final c in allowed) ...['--allow-command', c]]) as Json;
        final failed = (r['failed'] as List).cast<String>();
        final text = ['Switched to ${m['name']}.', ...said, ...(r['notes'] as List).cast<String>(), ...failed].join('\n');
        if (failed.isNotEmpty) throw MouldError(text);
        return text;
      });

  Widget _sidebar(ForgePalette p) => Container(
        width: 232,
        color: p.card,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SidebarHead(palette: p),
          Expanded(
            child: ListView(children: [
              for (final m in _list)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
                  child: Semantics(
                    selected: m['id'] == _selected,
                    child: Material(
                      color: m['id'] == _selected ? p.selected : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        key: ValueKey('mould-${m['id']}'),
                        borderRadius: BorderRadius.circular(10),
                        hoverColor: p.hover,
                        onTap: () => setState(() { _selected = m['id'] as String; _editing = false; _message = null; }),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          child: Row(children: [
                            Icon(mouldIcons[m['icon']] ?? Icons.star_outline, size: 17, color: m['id'] == _selected ? p.accent : p.dimText),
                            const SizedBox(width: 10),
                            Expanded(child: Text(m['name'] as String, style: strong(p, 13), overflow: TextOverflow.ellipsis)),
                            if (m['id'] == _all?['active']) Tag('On', good(p), palette: p),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
              for (final e in (_all?['errors'] as List?) ?? const [])
                Padding(padding: const EdgeInsets.all(12), child: Text('Skipped $e', style: TextStyle(fontSize: 11, color: bad(p)))),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              PillButton(palette: p, label: 'New', icon: Icons.add, onTap: _new),
              PillButton(palette: p, label: 'Import', icon: Icons.upload_file_outlined, onTap: _import),
            ]),
          ),
        ]),
      );
}
