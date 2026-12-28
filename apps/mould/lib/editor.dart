// Making and changing a mould without writing toml.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'main.dart';
import 'widgets.dart';
import 'words.dart';

/// Installed apps: desktop id and name.
Map<String, String> installedApps() {
  final env = Platform.environment;
  final dirs = [env['XDG_DATA_HOME'] ?? '${env['HOME']}/.local/share', ...(env['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share').split(':')];
  final apps = <String, String>{};
  for (final d in dirs) {
    try {
      for (final f in Directory('$d/applications').listSync().whereType<File>()) {
        if (!f.path.endsWith('.desktop')) continue;
        final lines = f.readAsLinesSync();
        final main = lines.skipWhile((l) => l != '[Desktop Entry]').skip(1).takeWhile((l) => !l.startsWith('['));
        if (main.any((l) => l == 'NoDisplay=true' || l == 'Hidden=true')) continue;
        final name = main.where((l) => l.startsWith('Name=')).firstOrNull;
        final id = f.uri.pathSegments.last.replaceFirst(RegExp(r'\.desktop$'), '');
        if (name != null) apps.putIfAbsent(id, () => name.substring(5));
      }
    } on FileSystemException {
      // No such folder, or a file that can't be read.
    }
  }
  return apps;
}

const _switches = [
  'dock.enabled', 'dock.autohide', 'panel.show_system_stats', 'panel.show_temperature', 'panel.clock_24h', 'panel.clock_seconds',
  'effects.animations', 'effects.blur', 'effects.shadows', 'general.hot_corner', 'general.focus_follows_mouse',
];
const _accents = ['#7F8EF5', '#5CC8FF', '#4FE3C1', '#22A884', '#FF8A4C', '#FF7AA8', '#CBA6F7'];
const _sets = ['web', 'python', 'rust', 'cpp', 'java', 'android', 'go', 'gamedev', 'devops', 'embedded'];
const _styles = ['still-water', 'classic', 'floating', 'islands', 'pills', 'minimal'];

class Editor extends StatefulWidget {
  const Editor({super.key, required this.palette, required this.mould, required this.features, required this.onSave, required this.onCancel, this.apps});

  final ForgePalette palette;
  final Json mould;
  final Map<String, dynamic> features;
  final void Function(String json) onSave;
  final VoidCallback onCancel;
  final Map<String, String>? apps;

  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> {
  /// A copy of the mould that the controls change.
  late final Json m = jsonDecode(jsonEncode(widget.mould)) as Json;
  late final _apps = widget.apps ?? installedApps();
  late final _name = TextEditingController(text: m['name'] as String);
  late final _description = TextEditingController(text: m['description'] as String? ?? '');
  late final _packages = TextEditingController(text: _strings('packages').join(' '));
  late final _focus = TextEditingController(text: m['focus'] as String? ?? '');
  late final _names = TextEditingController(text: ((_setting('workspaces.names') as List?) ?? []).join(', '));
  late final _keys = [for (final e in ((m['shortcuts'] as Map?) ?? {}).entries) (TextEditingController(text: '${e.key}'), TextEditingController(text: '${e.value}'))];
  late final _commands = [for (final c in ((m['command'] as List?) ?? [])) (TextEditingController(text: '${c['run']}'), TextEditingController(text: '${c['why']}'))];

  List<String> _strings(String key) => ((m[key] as List?) ?? []).cast<String>().toList();

  dynamic _setting(String key) {
    final [section, name] = key.split('.');
    return ((m['forge'] as Map?)?[section] as Map?)?[name];
  }

  /// Null leaves the user's own value alone.
  void _set(String key, Object? v) {
    final [section, name] = key.split('.');
    final forge = (m['forge'] ??= <String, dynamic>{}) as Map;
    final s = (forge[section] ??= <String, dynamic>{}) as Map;
    v == null ? s.remove(name) : s[name] = v;
    if (s.isEmpty) forge.remove(section);
  }

  Map get _theme => (m['theme'] ??= <String, dynamic>{}) as Map;

  void _toggle(String key, String item, bool on) => setState(() {
        final l = _strings(key)..remove(item);
        m[key] = on ? [...l, item] : l;
      });

  void _save() {
    m['name'] = _name.text.trim();
    m['description'] = _description.text.trim();
    m['packages'] = _packages.text.split(RegExp(r'[\s,]+')).where((s) => s.isNotEmpty).toList();
    m['focus'] = _focus.text.trim().isEmpty ? null : _focus.text.trim();
    final names = _names.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    _set('workspaces.names', names.isEmpty ? null : names);
    m['shortcuts'] = {for (final (k, a) in _keys) if (k.text.trim().isNotEmpty) k.text.trim(): a.text.trim()};
    m['command'] = [for (final (r, w) in _commands) if (r.text.trim().isNotEmpty) {'run': r.text.trim(), 'why': w.text.trim()}];
    m.removeWhere((_, v) => v == null);
    _theme.removeWhere((_, v) => v == null);
    widget.onSave(jsonEncode(m));
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final apps = _strings('apps');
    final count = _setting('workspaces.count') as int?;
    return ListView(padding: const EdgeInsets.fromLTRB(28, 0, 28, 28), children: [
      Row(children: [
        Expanded(child: PageTitle('Edit mould', 'What is left alone stays as you have it.', palette: p)),
        PillButton(palette: p, label: 'Cancel', onTap: widget.onCancel),
        const SizedBox(width: 8),
        PillButton(key: const ValueKey('save'), palette: p, label: 'Save', filled: true, onTap: _save),
      ]),
      Field(palette: p, label: 'Name', controller: _name),
      const SizedBox(height: 10),
      Field(palette: p, label: 'Description', controller: _description),
      const SizedBox(height: 10),
      Wrap(spacing: 6, children: [
        for (final e in mouldIcons.entries)
          IconButton(
            tooltip: 'Icon: ${e.key}',
            isSelected: m['icon'] == e.key,
            style: IconButton.styleFrom(backgroundColor: m['icon'] == e.key ? p.selected : null),
            icon: Icon(e.value, size: 19, color: m['icon'] == e.key ? p.accent : p.dimText),
            onPressed: () => setState(() => m['icon'] = e.key),
          ),
      ]),
      SectionLabel('Look', palette: p),
      _choice('Colours', {null: 'Leave', true: 'Dark', false: 'Light'}, _theme['dark'] as bool?, (v) => _theme['dark'] = v),
      const SizedBox(height: 8),
      Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(width: 140, child: Text('Accent', style: strong(p, 13))),
        Toggle('Leave', _theme['accent'] == null, (_) => setState(() => _theme['accent'] = null), palette: p),
        for (final a in _accents)
          IconButton(
            tooltip: 'Accent $a',
            onPressed: () => setState(() => _theme['accent'] = a),
            icon: Icon(_theme['accent'] == a ? Icons.check_circle : Icons.circle, color: Color(0xFF000000 | int.parse(a.substring(1), radix: 16))),
          ),
      ]),
      const SizedBox(height: 8),
      _choice('Panel style', {null: 'Leave', for (final s in _styles) s: s}, _setting('panel.style') as String?, (v) => _set('panel.style', v)),
      const SizedBox(height: 8),
      _choice('Workspaces', {null: 'Leave', for (var i = 1; i <= 8; i++) i: '$i'}, count, (v) => _set('workspaces.count', v)),
      const SizedBox(height: 8),
      Field(palette: p, label: 'Workspace names, with commas', controller: _names),
      SectionLabel('Desktop switches', palette: p),
      GlassCard(
        palette: p,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final k in _switches) _choice(keyName(k), {null: 'Leave', true: 'On', false: 'Off'}, _setting(k) as bool?, (v) => _set(k, v), wide: true),
        ]),
      ),
      for (final (key, title) in [('dock.pinned', 'Dock pins'), ('panel.pinned', 'Panel pins')]) ...[
        SectionLabel(title, palette: p),
        _appList(((_setting(key) as List?) ?? []).cast<String>(), (l) => _set(key, l.isEmpty ? null : l)),
      ],
      SectionLabel('Apps to open', palette: p),
      _appList(apps, (l) => m['apps'] = l),
      SectionLabel('Features', palette: p),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final f in widget.features.entries)
          Toggle(f.value['name'] as String, _strings('features').contains(f.key), (v) => _toggle('features', f.key, v), palette: p),
      ]),
      SectionLabel('Anvil toolchains', palette: p),
      Wrap(spacing: 8, runSpacing: 8, children: [for (final s in _sets) Toggle(s, _strings('anvil').contains(s), (v) => _toggle('anvil', s, v), palette: p)]),
      const SizedBox(height: 10),
      Field(palette: p, label: 'Packages it wants (Arch names)', controller: _packages),
      const SizedBox(height: 10),
      Field(palette: p, label: 'Focus profile, like Study or Deep work (empty: leave Focus alone)', controller: _focus),
      SectionLabel('Shortcuts', palette: p),
      _pairs(_keys, 'Keys, like Super+F9', 'Action, like spawn smithy or toggle-tiling'),
      SectionLabel('Commands, each asked for when switching', palette: p),
      _pairs(_commands, 'Command', 'What it is for'),
    ]);
  }

  Widget _choice<T>(String label, Map<T, String> options, T value, ValueChanged<T> changed, {bool wide = false}) {
    final p = widget.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(width: wide ? 260 : 140, child: Text(label, style: strong(p, 13))),
        for (final o in options.entries)
          ChoiceChip(
            label: Text(o.value),
            selected: value == o.key,
            showCheckmark: false,
            side: BorderSide.none,
            backgroundColor: p.card,
            selectedColor: p.selected,
            labelStyle: TextStyle(fontSize: 12, color: p.text),
            onSelected: (_) => setState(() => changed(o.key)),
          ),
      ]),
    );
  }

  Widget _appList(List<String> chosen, ValueChanged<List<String>> changed) {
    final p = widget.palette;
    final sorted = _apps.entries.where((e) => !chosen.contains(e.key)).toList()..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      for (final id in chosen)
        InputChip(
          label: Text(_apps[id] ?? shortApp(id)),
          backgroundColor: p.card,
          side: BorderSide.none,
          labelStyle: TextStyle(fontSize: 12.5, color: p.text),
          deleteButtonTooltipMessage: 'Take out',
          onDeleted: () => setState(() => changed([...chosen]..remove(id))),
        ),
      PopupMenuButton<String>(
        tooltip: 'Add an app',
        itemBuilder: (_) => [for (final e in sorted) PopupMenuItem(value: e.key, child: Text(e.value, style: const TextStyle(fontSize: 13)))],
        onSelected: (id) => setState(() => changed([...chosen, id])),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.add, size: 16, color: p.accent), Text(' Add an app', style: strong(p, 12.5))]),
        ),
      ),
    ]);
  }

  Widget _pairs(List<(TextEditingController, TextEditingController)> rows, String a, String b) {
    final p = widget.palette;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final (i, (first, second)) in rows.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            Expanded(child: Field(palette: p, label: a, controller: first)),
            const SizedBox(width: 8),
            Expanded(child: Field(palette: p, label: b, controller: second)),
            IconButton(tooltip: 'Remove', icon: Icon(Icons.close, size: 17, color: p.dimText), onPressed: () => setState(() => rows.removeAt(i))),
          ]),
        ),
      PillButton(palette: p, label: 'Add', icon: Icons.add, onTap: () => setState(() => rows.add((TextEditingController(), TextEditingController())))),
    ]);
  }
}
