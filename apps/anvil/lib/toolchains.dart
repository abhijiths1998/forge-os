// The sets, and one set with its parts.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core.dart';
import 'widgets.dart';

typedef Json = Map<String, dynamic>;

class Toolchains extends StatefulWidget {
  const Toolchains({super.key, required this.core, required this.palette, this.open});
  final Core core;
  final ForgePalette palette;
  final String? open;

  @override
  State<Toolchains> createState() => _ToolchainsState();
}

class _ToolchainsState extends State<Toolchains> {
  List<Json>? _sets;
  List<String> _errors = [];
  bool _extras = false;
  late String? _open = widget.open;
  final _picked = <String>{};
  String? _busy;
  String? _message;
  bool _bad = false;

  @override
  void initState() {
    super.initState();
    _load().then((_) => _pickDefaults());
  }

  Future<void> _load() async {
    try {
      final l = await widget.core.run(['list']) as Json;
      if (!mounted) return;
      setState(() {
        _sets = (l['sets'] as List).cast<Json>();
        _errors = (l['errors'] as List).cast<String>();
        _extras = l['extras'] == true;
      });
    } on AnvilError catch (e) {
      if (mounted) setState(() { _sets = []; _message = e.message; _bad = true; });
    }
  }

  Json? get _set => _sets?.where((s) => s['id'] == _open).firstOrNull;

  List<Json> _parts(Json s) => (s['parts'] as List).cast<Json>();

  bool _canAdd(Json part) => part['present'] != true && part['aur'] == null;

  void _pickDefaults() {
    final s = _set;
    if (s == null || !mounted) return;
    setState(() => _picked
      ..clear()
      ..addAll([for (final p in _parts(s)) if (_canAdd(p) && p['default'] == true) p['id'] as String]));
  }

  void _show(String? id) {
    setState(() { _open = id; _message = null; });
    _pickDefaults();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    if (_sets == null) return Center(child: Text('Looking at what is installed…', style: dim(p, 13)));
    final s = _set;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _show(null)},
      child: s == null ? _overview(p) : _detail(p, s),
    );
  }

  Widget _overview(ForgePalette p) => ListView(
        padding: const EdgeInsets.fromLTRB(28, 0, 28, 28),
        children: [
          PageTitle('Toolchains', 'Compilers, language servers, debuggers and build tools from Arch\'s repositories.', palette: p),
          if (_message != null) Notice(_message!, palette: p, colour: _bad ? bad(p) : good(p)),
          for (final e in _errors) Notice('A set file was skipped. $e', palette: p),
          if (_extras)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: PillButton(palette: p, label: 'Remove the single packages Anvil added', onTap: _busy != null ? null : () => _remove({'id': 'extras'})),
              ),
            ),
          LayoutBuilder(builder: (context, box) {
            final columns = (box.maxWidth / 300).floor().clamp(1, 4);
            final width = (box.maxWidth - (columns - 1) * 12) / columns;
            return Wrap(spacing: 12, runSpacing: 12, children: [for (final s in _sets!) SizedBox(width: width, child: _card(p, s))]);
          }),
        ],
      );

  Widget _card(ForgePalette p, Json s) {
    final here = s['present'] as int, wanted = s['wanted'] as int;
    final ready = here == wanted;
    return GlassCard(
      key: ValueKey('set-${s['id']}'),
      palette: p,
      onTap: () => _show(s['id'] as String),
      child: SizedBox(
        height: 92,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(s['name'] as String, style: strong(p, 15), overflow: TextOverflow.ellipsis)),
            if (ready) Tag('Ready', good(p), palette: p) else if (here > 0) Tag('$here of $wanted', warn(p), palette: p),
          ]),
          const SizedBox(height: 6),
          Expanded(child: Text(s['summary'] as String, style: dim(p), maxLines: 2, overflow: TextOverflow.ellipsis)),
          Text(
              ready
                  ? 'All here'
                  : '${human(s['size'] as num)} to add: ${[for (final x in _parts(s)) if (_canAdd(x) && x['default'] == true) x['name']].join(', ')}',
              style: dim(p, 11.5),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
        ]),
      ),
    );
  }

  Widget _detail(ForgePalette p, Json s) {
    final parts = _parts(s);
    final size = parts.where((x) => _picked.contains(x['id'])).fold<num>(0, (a, x) => a + (x['size'] as num));
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 28),
      children: [
        Align(alignment: Alignment.centerLeft, child: PillButton(palette: p, label: 'All sets', icon: Icons.arrow_back, onTap: () => _show(null))),
        const SizedBox(height: 14),
        PageTitle(s['name'] as String, s['summary'] as String, palette: p),
        if (_message != null) Notice(_message!, palette: p, colour: _bad ? bad(p) : good(p), icon: _bad ? Icons.error_outline : Icons.check_circle_outline),
        for (final part in parts) Padding(padding: const EdgeInsets.only(bottom: 8), child: _part(p, part)),
        const SizedBox(height: 10),
        Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          PillButton(
            key: const ValueKey('install'),
            palette: p,
            filled: true,
            icon: Icons.download_outlined,
            label: _busy == 'add' ? 'Installing…' : _picked.isEmpty ? 'Nothing picked' : 'Install ${_picked.length == 1 ? '1 part' : '${_picked.length} parts'}, about ${human(size)}',
            onTap: _busy != null || _picked.isEmpty ? null : () => _install(s),
          ),
          if (s['added'] == true)
            PillButton(palette: p, label: _busy == 'remove' ? 'Removing…' : 'Remove what Anvil added', onTap: _busy != null ? null : () => _remove(s)),
        ]),
      ],
    );
  }

  Widget _part(ForgePalette p, Json part) {
    final id = part['id'] as String;
    final packages = (part['packages'] as List).cast<String>();
    final gone = (part['unavailable'] as List).cast<String>();
    final by = part['satisfied_by'] as String?;
    return GlassCard(
      palette: p,
      padding: const EdgeInsets.fromLTRB(6, 10, 14, 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 40,
          child: _canAdd(part)
              ? Checkbox(
                  key: ValueKey('part-$id'),
                  value: _picked.contains(id),
                  semanticLabel: part['name'] as String,
                  onChanged: _busy != null ? null : (v) => setState(() => v! ? _picked.add(id) : _picked.remove(id)),
                )
              : Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Icon(part['present'] == true ? Icons.check : Icons.block, size: 18, color: part['present'] == true ? good(p) : p.dimText),
                ),
        ),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 4),
            Text(part['name'] as String, style: strong(p, 13.5)),
            Text([part['role'], if (packages.isNotEmpty) packages.join(', ')].join(' · '), style: dim(p, 11.5)),
            if (part['note'] != null && (by == null || packages.contains(by))) Padding(padding: const EdgeInsets.only(top: 3), child: SelectableText(part['note'] as String, style: dim(p, 11.5))),
            if (part['aur'] != null && part['present'] != true) Padding(padding: const EdgeInsets.only(top: 3), child: Text(part['aur'] as String, style: dim(p, 11.5))),
            if (gone.isNotEmpty) Text('Not in the repositories any more: ${gone.join(', ')}', style: TextStyle(fontSize: 11.5, color: bad(p))),
          ]),
        ),
        const SizedBox(width: 10),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: part['present'] == true
              ? Tag(by != null && !packages.contains(by) ? 'Covered by $by' : 'Installed', good(p), palette: p)
              : part['aur'] != null
                  ? Tag('AUR only', warn(p), palette: p)
                  : Text(human(part['size'] as num), style: dim(p, 12)),
        ),
      ]),
    );
  }

  Future<void> _run(String what, Future<String?> Function() work) async {
    setState(() { _busy = what; _message = null; });
    String? done;
    var bad = false;
    try {
      done = await work();
    } on AnvilError catch (e) {
      (done, bad) = (e.message, true);
    }
    await _load();
    if (!mounted) return;
    setState(() { _busy = null; _message = done; _bad = bad; });
    _pickDefaults();
  }

  Future<void> _install(Json s) => _run('add', () async {
        final args = ['add', s['id'] as String, '--parts', _picked.join(',')];
        final plan = await widget.core.run([...args, '--dry-run']) as Json;
        final list = (plan['install'] as List).cast<Json>();
        final gone = (plan['unavailable'] as List).cast<String>();
        if (list.isEmpty) return gone.isEmpty ? 'Everything picked is already installed.' : 'Not in the repositories: ${gone.join(', ')}';
        if (!mounted) return null;
        final p = widget.palette;
        final yes = await ask(context, p,
            title: 'Install ${list.length} packages?',
            yes: 'Install',
            body: PlanList(palette: p, plan: plan));
        if (!yes) return null;
        final r = await widget.core.run([...args, '--yes']) as Json;
        return 'Installed ${(r['added'] as List).length} packages.';
      });

  Future<void> _remove(Json s) => _run('remove', () async {
        final r = await widget.core.run(['remove', s['id'] as String, '--dry-run']) as Json;
        final gone = (r['remove'] as List).cast<String>();
        final keep = (r['keep'] as List).cast<List<dynamic>>();
        if (!mounted) return null;
        final p = widget.palette;
        final yes = await ask(context, p,
            title: gone.isEmpty ? 'Nothing to take away' : 'Remove ${gone.length} packages (${human(r['size'] as num)})?',
            yes: gone.isEmpty ? 'Forget this set' : 'Remove',
            body: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(gone.join('\n'), style: strong(p, 12.5)),
              if (keep.isNotEmpty) ...[
                SectionLabel('Staying', palette: p),
                for (final k in keep) Text('${k[0]}: ${k[1]}', style: dim(p)),
              ],
            ]));
        if (!yes) return null;
        await widget.core.run(['remove', s['id'] as String, '--yes']);
        return gone.isEmpty ? 'Anvil no longer counts this set as its own.' : 'Removed ${gone.length} packages.';
      });
}

/// The whole list of what would be installed, with sizes.
class PlanList extends StatelessWidget {
  const PlanList({super.key, required this.palette, required this.plan});
  final ForgePalette palette;
  final Json plan;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final gone = (plan['unavailable'] as List).cast<String>();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${human(plan['download_size'] as num)} to download, ${human(plan['installed_size'] as num)} on disk. The system asks for your password next.', style: dim(p)),
      if (plan['partial'] == true) Text('The dependencies could not be worked out; pacman may add more.', style: dim(p)),
      if (gone.isNotEmpty) Text('Left out, not in the repositories: ${gone.join(', ')}', style: TextStyle(fontSize: 12.5, color: bad(p))),
      const SizedBox(height: 10),
      if ((plan['install'] as List).any((i) => i['foreign'] != null))
        Text(
            'Not from Arch\'s own repositories: ${[for (final i in (plan['install'] as List)) if (i['foreign'] != null) '${i['name']} (${i['foreign']})'].join(', ')}. These are built by others.',
            style: TextStyle(fontSize: 12.5, color: warn(p))),
      for (final i in (plan['install'] as List).cast<Json>())
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text('${i['name']}', style: i['asked'] == true ? strong(p, 12.5) : dim(p))),
            Text('${i['version']}', style: dim(p, 11)),
            SizedBox(width: 90, child: Text(human(i['installed_size'] as num), textAlign: TextAlign.right, style: dim(p, 11.5))),
          ]),
        ),
    ]);
  }
}
