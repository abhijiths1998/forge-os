// One mould: what it holds, its features, and the sheets that show what
// switching or importing would do.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'main.dart';
import 'widgets.dart';
import 'words.dart';

/// The mould's forge.toml values and theme as dotted keys.
Map<String, dynamic> settingsOf(Json m) => {
      for (final s in ((m['forge'] as Map?) ?? {}).entries)
        if (s.value is Map) for (final e in (s.value as Map).entries) '${s.key}.${e.key}': e.value,
      if ((m['theme'] as Map?)?['dark'] != null) 'appearance.dark': m['theme']['dark'],
      if ((m['theme'] as Map?)?['accent'] != null) 'appearance.accent': m['theme']['accent'],
    };

class Row2 extends StatelessWidget {
  const Row2(this.name, this.text, {super.key, required this.palette});
  final String name, text;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 220, child: Text(name, style: dim(palette))),
          Expanded(child: SelectableText(text, style: TextStyle(fontSize: 12.5, color: palette.text))),
        ]),
      );
}

/// Everything a mould holds, as rows.
List<Widget> contents(ForgePalette p, Json m) {
  String list(String k, [String Function(String)? f]) => ((m[k] as List?) ?? []).map((x) => f == null ? '$x' : f('$x')).join(', ');
  return [
    for (final e in settingsOf(m).entries) Row2(keyName(e.key), value(e.value), palette: p),
    for (final e in ((m['shortcuts'] as Map?) ?? {}).entries) Row2('Key ${e.key}', '${e.value}', palette: p),
    if (list('apps').isNotEmpty) Row2('Opens', list('apps', shortApp), palette: p),
    if (m['focus'] != null) Row2('Focus', '${m['focus']}', palette: p),
    if (list('packages').isNotEmpty) Row2('Packages wanted', list('packages'), palette: p),
    if (list('anvil').isNotEmpty) Row2('Anvil toolchains', list('anvil'), palette: p),
    for (final c in ((m['command'] as List?) ?? [])) Row2('Command (asks first)', '${c['run']}', palette: p),
  ];
}

class Detail extends StatelessWidget {
  const Detail({
    super.key,
    required this.palette,
    required this.mould,
    required this.active,
    required this.features,
    required this.onSwitch,
    required this.onUndo,
    required this.onEdit,
    required this.onCopy,
    required this.onExport,
    required this.onDelete,
    required this.onFeature,
  });

  final ForgePalette palette;
  final Json mould;
  final bool active;
  final Map<String, dynamic> features;
  final VoidCallback onSwitch, onUndo, onEdit, onCopy, onExport, onDelete;
  final void Function(String id, bool on) onFeature;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final on = ((mould['features'] as List?) ?? []).cast<String>();
    final rows = contents(p, mould);
    return ListView(padding: const EdgeInsets.fromLTRB(28, 0, 28, 28), children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 46,
          height: 46,
          margin: const EdgeInsets.only(right: 14, top: 2),
          decoration: BoxDecoration(color: p.selected, borderRadius: BorderRadius.circular(14)),
          child: Icon(mouldIcons[mould['icon']] ?? Icons.star_outline, color: p.accent),
        ),
        Expanded(child: PageTitle(mould['name'] as String, mould['description'] as String? ?? '', palette: p)),
      ]),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (active) PillButton(key: const ValueKey('undo'), palette: p, label: 'Take it off', icon: Icons.undo, filled: true, onTap: onUndo),
        PillButton(key: const ValueKey('switch'), palette: p, label: active ? 'Apply again' : 'Switch to this', filled: !active, onTap: onSwitch),
        PillButton(palette: p, label: 'Edit', icon: Icons.tune, onTap: onEdit),
        PillButton(palette: p, label: 'Copy', onTap: onCopy),
        PillButton(palette: p, label: 'Export', onTap: onExport),
        if (mould['builtin'] != true && !active) PillButton(palette: p, label: 'Delete', onTap: onDelete),
      ]),
      if (mould['imported'] == true)
        Padding(padding: const EdgeInsets.only(top: 12), child: Notice('This mould came from a file. Read what it does below before switching to it.', palette: p, icon: Icons.shield_outlined)),
      SectionLabel('Features', palette: p),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final f in features.entries) Toggle(f.value['name'] as String, on.contains(f.key), (v) => onFeature(f.key, v), palette: p, tooltip: f.value['description'] as String?),
        for (final id in on.where((id) => !features.containsKey(id))) Toggle(id, true, (v) => onFeature(id, v), palette: p, tooltip: 'Its own feature'),
      ]),
      SectionLabel('What it sets', palette: p),
      GlassCard(
        palette: p,
        child: rows.isEmpty ? Text('Nothing yet. Edit it, or add a feature.', style: dim(p)) : Column(children: rows),
      ),
    ]);
  }
}

/// All that a file would do, before it is let in.
class Imported extends StatelessWidget {
  const Imported({super.key, required this.palette, required this.mould});
  final ForgePalette palette;
  final Json mould;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final bundled = (mould['bundled'] as Map?) ?? {};
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('It comes from a file, so treat it as someone else\'s. Importing runs nothing.', style: dim(p)),
      if ((mould['description'] as String?)?.isNotEmpty ?? false) Padding(padding: const EdgeInsets.only(top: 6), child: Text(mould['description'] as String, style: dim(p))),
      const SizedBox(height: 10),
      ...contents(p, mould),
      for (final f in bundled.values) ...[
        SectionLabel('Its feature: ${f['name']}', palette: p),
        ...contents(p, (f as Map).cast<String, dynamic>()),
      ],
      for (final id in ((mould['features'] as List?) ?? []).where((id) => !bundled.containsKey(id))) Row2('Uses your feature', '$id', palette: p),
    ]);
  }
}

class SwitchChoice {
  bool open = true;
  bool install = false;
}

/// What switching will change. Commands are off until ticked, one by one.
class SwitchSheet extends StatefulWidget {
  const SwitchSheet({super.key, required this.palette, required this.plan, required this.allowed, required this.choice});
  final ForgePalette palette;
  final Json plan;
  final Set<String> allowed;
  final SwitchChoice choice;

  @override
  State<SwitchSheet> createState() => _SwitchSheetState();
}

class _SwitchSheetState extends State<SwitchSheet> {
  Widget _check(String label, String? hint, bool value, ValueChanged<bool> changed, {Key? key}) => CheckboxListTile(
        key: key,
        value: value,
        onChanged: (v) => setState(() => changed(v!)),
        contentPadding: EdgeInsets.zero,
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(label, style: TextStyle(fontSize: 12.5, color: widget.palette.text)),
        subtitle: hint == null || hint.isEmpty ? null : Text(hint, style: dim(widget.palette, 11.5)),
      );

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final plan = widget.plan;
    final changes = (plan['changes'] as List).cast<Json>();
    final consents = (plan['consents'] as List).cast<Json>();
    final missing = (plan['missing_packages'] as List).cast<String>();
    final sets = (plan['anvil'] as List).cast<String>();
    final apps = (plan['apps'] as List).cast<String>();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (plan['leaves'] != null) Text('${plan['leaves']} is taken off first.', style: dim(p)),
      if (plan['imported'] == true) Text('This mould came from a file.', style: TextStyle(fontSize: 12.5, color: warn(p))),
      const SizedBox(height: 6),
      if (changes.isEmpty) Text('No desktop setting changes.', style: dim(p)),
      for (final c in changes) Row2(keyName(c['key'] as String), '${value(c['from'])}  →  ${value(c['to'])}', palette: p),
      if (plan['focus'] != null) Row2('Focus', 'on, ${plan['focus']}', palette: p),
      for (final n in (plan['notes'] as List)) Padding(padding: const EdgeInsets.only(top: 6), child: Text('$n', style: TextStyle(fontSize: 12, color: warn(p)))),
      if (apps.isNotEmpty) _check('Open ${apps.map(shortApp).join(', ')}', 'Taking the mould off does not close them.', widget.choice.open, (v) => widget.choice.open = v),
      if (missing.isNotEmpty || sets.isNotEmpty)
        _check(
            'Install what it needs with Anvil',
            [if (missing.isNotEmpty) 'Packages: ${missing.join(', ')}', if (sets.isNotEmpty) 'Toolchains: ${sets.join(', ')}', 'Asks for your password. Stays installed when the mould is taken off.'].join('\n'),
            widget.choice.install,
            (v) => widget.choice.install = v),
      if (consents.isNotEmpty) ...[
        SectionLabel('Commands: tick the ones you want to run', palette: p),
        for (final c in consents)
          _check(c['text'] as String, c['why'] as String?, widget.allowed.contains(c['key']),
              (v) => v ? widget.allowed.add(c['key'] as String) : widget.allowed.remove(c['key']), key: ValueKey('consent-${c['key']}')),
        Text('A command that has run cannot be undone.', style: dim(p, 11.5)),
      ],
    ]);
  }
}

String _size(num bytes) {
  final mib = bytes / 1048576;
  if (mib >= 1024) return '${(mib / 1024).toStringAsFixed(1)} GiB';
  if (mib > 0 && mib < 1) return 'under 1 MiB';
  return '${mib.round()} MiB';
}

/// Everything Anvil's plan would install, dependencies included.
class InstallList extends StatelessWidget {
  const InstallList({super.key, required this.palette, required this.items, required this.partial, required this.gone});
  final ForgePalette palette;
  final List<Json> items;
  final bool partial;
  final List<String> gone;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    num total(String key) => items.fold<num>(0, (sum, i) => sum + (i[key] as num));
    final foreign = [for (final i in items) if (i['foreign'] != null) '${i['name']} (${i['foreign']})'];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
          '${items.length} packages, ${_size(total('download_size'))} to download, ${_size(total('installed_size'))} on disk. '
          'Those in bold were asked for; the rest come with them. The system asks for your password next.',
          style: dim(p)),
      if (partial) Text('The dependencies could not be worked out, so Anvil will not install this from here.', style: TextStyle(fontSize: 12.5, color: bad(p))),
      if (gone.isNotEmpty) Text('Left out, not in the repositories: ${gone.join(', ')}', style: TextStyle(fontSize: 12.5, color: bad(p))),
      if (foreign.isNotEmpty)
        Text('Not from Arch\'s own repositories: ${foreign.join(', ')}. These are built by others.', style: TextStyle(fontSize: 12.5, color: warn(p))),
      const SizedBox(height: 10),
      for (final i in items)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text('${i['name']}', style: i['asked'] == true ? strong(p, 12.5) : dim(p))),
            Text('${i['version']}', style: dim(p, 11)),
            SizedBox(width: 90, child: Text(_size(i['installed_size'] as num), textAlign: TextAlign.right, style: dim(p, 11.5))),
          ]),
        ),
    ]);
  }
}
