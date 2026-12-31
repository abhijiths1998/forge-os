// The settings pages. Each edits SettingsModel.config in place and calls
// changed() (saved a moment later), or asks hearth-daemon to act now.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

import 'firewall.dart';
import 'focus.dart';
import 'main.dart';
import 'permissions.dart';
import 'updates.dart';

class PageDef {
  const PageDef(this.id, this.title, this.icon, this.build, {this.fills = false});
  final String id;
  final String title;
  final IconData icon;
  final Widget Function(SettingsModel m) build;
  /// The page has the whole height and scrolls by itself; nothing of it goes
  /// to forge.toml.
  final bool fills;
}

final pages = <PageDef>[
  PageDef('displays', 'Displays', Icons.monitor_rounded, (m) => DisplaysPage(m: m)),
  PageDef('appearance', 'Appearance', Icons.palette_rounded, (m) => AppearancePage(m: m)),
  PageDef('windows', 'Windows & workspaces', Icons.grid_view_rounded, (m) => WindowsPage(m: m)),
  PageDef('shortcuts', 'Shortcuts', Icons.keyboard_rounded, (m) => ShortcutsPage(m: m)),
  PageDef('input', 'Keyboard & mouse', Icons.mouse_rounded, (m) => InputPage(m: m)),
  PageDef('panel', 'Panel', Icons.view_day_rounded, (m) => PanelPage(m: m)),
  PageDef('focus', 'Focus', Icons.center_focus_strong_rounded, (m) => FocusPage(m: m)),
  PageDef('search', 'Search & Ask', Icons.search_rounded, (m) => SearchPage(m: m)),
  PageDef('apps', 'Default apps', Icons.apps_rounded, (m) => AppsPage(m: m)),
  PageDef('permissions', 'Permissions', Icons.shield_rounded, (m) => PermissionsPage(model: m.permissions, palette: m.palette), fills: true),
  PageDef('network', 'Network', Icons.wifi_rounded, (m) => NetworkPage(m: m)),
  PageDef('firewall', 'Firewall', Icons.fence_rounded, (m) => FirewallPage(palette: m.palette)),
  PageDef('bluetooth', 'Bluetooth', Icons.bluetooth_rounded, (m) => BluetoothPage(m: m)),
  PageDef('sound', 'Sound', Icons.volume_up_rounded, (m) => SoundPage(m: m)),
  PageDef('power', 'Power & battery', Icons.bolt_rounded, (m) => PowerPage(m: m)),
  PageDef('updates', 'Updates', Icons.system_update_alt_rounded, (m) => UpdatesPage(palette: m.palette)),
  PageDef('about', 'About', Icons.info_rounded, (m) => AboutPage(m: m)),
];

// ---- building blocks -----------------------------------------------------------------

class Section extends StatelessWidget {
  const Section({super.key, required this.m, required this.title, required this.children, this.trailing});
  final SettingsModel m;
  final String title;
  final List<Widget> children;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = m.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          SectionLabel(title, palette: p),
          const Spacer(),
          if (trailing != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: trailing),
        ]),
        // A Material of its own, so the rows' hover shows on the fill.
        Material(
          color: p.card,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Column(children: children),
        ),
      ]),
    );
  }
}

Widget toggle(SettingsModel m, String title, String? subtitle, bool value, void Function(bool) set) => SwitchListTile(
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle, style: TextStyle(color: m.palette.dimText, fontSize: 12)),
      value: value,
      onChanged: (v) {
        set(v);
        m.changed();
      },
    );

Widget slider(SettingsModel m, String title, double value, double min, double max, void Function(double) set,
        {int? divisions, String Function(double)? label}) =>
    ListTile(
      title: Text(title),
      subtitle: Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        divisions: divisions,
        label: label?.call(value) ?? value.round().toString(),
        onChanged: (v) {
          set(v);
          m.changed();
        },
      ),
      trailing: SizedBox(width: 64, child: Text(label?.call(value) ?? value.round().toString(), textAlign: TextAlign.right)),
    );

class TextSetting extends StatefulWidget {
  const TextSetting({super.key, required this.m, required this.title, required this.value, required this.set, this.hint});
  final SettingsModel m;
  final String title;
  final String value;
  final void Function(String) set;
  final String? hint;

  @override
  State<TextSetting> createState() => _TextSettingState();
}

class _TextSettingState extends State<TextSetting> {
  late final _c = TextEditingController(text: widget.value);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(widget.title),
      trailing: SizedBox(
        width: 320,
        child: TextField(
          controller: _c,
          style: const TextStyle(fontSize: 13.5),
          decoration: InputDecoration(hintText: widget.hint),
          onChanged: (v) {
            widget.set(v);
            widget.m.changed();
          },
        ),
      ),
    );
  }
}

Widget choice<T>(SettingsModel m, String title, T value, Map<T, String> options, void Function(T) set) => Builder(
      builder: (context) {
        // In a narrow window long choices are cut short, not the title.
        final narrow = MediaQuery.sizeOf(context).width < 1000;
        final menu = dropdown<T>(m, value, options, set, expand: narrow);
        return ListTile(title: Text(title), trailing: narrow ? SizedBox(width: 250, child: menu) : menu);
      },
    );

/// A dropdown on its own fill, like the other fields.
Widget dropdown<T>(SettingsModel m, T value, Map<T, String> options, void Function(T) set, {bool expand = false}) => Container(
      height: 40,
      padding: const EdgeInsets.only(left: 14, right: 8),
      decoration: BoxDecoration(color: m.palette.card, borderRadius: BorderRadius.circular(12)),
      child: DropdownButton<T>(
        isExpanded: expand, // in a box of a set width, give way inside it
        value: options.containsKey(value) ? value : options.keys.first,
        underline: const SizedBox(),
        borderRadius: BorderRadius.circular(14),
        dropdownColor: m.palette.surface,
        focusColor: Colors.transparent,
        style: weighted(500, size: 13.5, color: m.palette.text),
        iconEnabledColor: m.palette.dimText,
        items: [for (final e in options.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
        onChanged: (v) {
          if (v == null) return;
          set(v);
          m.changed();
        },
      ),
    );

String _minutes(int secs) => secs == 0 ? 'Never' : secs < 60 ? '${secs}s' : '${secs ~/ 60} min';

/// Whether [name] is a program on PATH: rows for what the computer's tier
/// left out stay away until it is installed. A variable so tests can say.
bool Function(String name) hasProgram = (name) =>
    (Platform.environment['PATH'] ?? '').split(':').any((dir) => dir.isNotEmpty && File('$dir/$name').existsSync());

// ---- Search & Ask ------------------------------------------------------------------------

class SearchPage extends StatelessWidget {
  const SearchPage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final s = m.config.search;
    final dim = TextStyle(color: m.palette.dimText, fontSize: 12);
    return Column(children: [
      Section(m: m, title: 'Search inside files', children: [
        toggle(m, 'Search inside files', 'Plain text only (notes, Markdown, code, CSV), not PDF or Office files', s.files, (v) => s.files = v),
        TextSetting(
          m: m,
          title: 'Folders to leave out',
          value: s.skip.join(', '),
          hint: 'Work/private, Documents/taxes',
          set: (v) => s.skip = [for (final f in v.split(',')) if (f.trim().isNotEmpty) f.trim()],
        ),
        ListTile(subtitle: Text('Hidden files, keys, password stores, .env files and browser profiles are never searched or read.', style: dim)),
      ]),
      if (hasProgram('ollama')) Section(m: m, title: 'Ask', children: [
        toggle(m, 'Ask the local model', 'In the launcher: the "Ask" row, or Ctrl+Enter. Nothing leaves this computer.', s.ask, (v) => s.ask = v),
        TextSetting(m: m, title: 'Model', value: s.model, hint: 'empty: Forge Mind\'s (qwen3:4b)', set: (v) => s.model = v.trim()),
        ListTile(subtitle: Text('A small model is good at finding and summing up, weak at facts and arithmetic.', style: dim)),
      ]),
    ]);
  }
}

// ---- Displays ---------------------------------------------------------------------------

class DisplaysPage extends StatelessWidget {
  const DisplaysPage({super.key, required this.m});
  final SettingsModel m;

  OutputConfig _cfg(String name) {
    for (final o in m.config.outputs) {
      if (o.name == name) return o;
    }
    final o = OutputConfig(name: name);
    m.config.outputs = [...m.config.outputs, o];
    return o;
  }

  @override
  Widget build(BuildContext context) {
    final outs = m.compState?.outputs ?? const <OutputInfo>[];
    if (outs.isEmpty) {
      return Text('No screens reported (is hearth-comp running?).', style: TextStyle(color: m.palette.dimText));
    }
    return Column(children: [
      for (final o in outs)
        Section(
          m: m,
          title: '${o.name} · ${o.make} ${o.model}'.trim(),
          trailing: o.primary ? const Chip(label: Text('Primary')) : null,
          children: [
            ListTile(
              title: const Text('Resolution'),
              trailing: Text('${o.width} × ${o.height} @ ${(o.refreshMhz / 1000).toStringAsFixed(0)} Hz'),
            ),
            choice<double>(m, 'Scale', _cfg(o.name).scale ?? o.scale, {
              for (final s in [1.0, 1.25, 1.5, 1.75, 2.0]) s: '${(s * 100).round()}%',
            }, (v) => _cfg(o.name).scale = v),
            TextSetting(
              m: m,
              title: 'Mode',
              value: _cfg(o.name).mode ?? '',
              hint: 'preferred, or e.g. 1920x1080@144',
              set: (v) => _cfg(o.name).mode = v.trim().isEmpty ? null : v.trim(),
            ),
            toggle(m, 'Variable refresh rate', 'For games; may flicker on some screens', _cfg(o.name).vrr ?? false, (v) => _cfg(o.name).vrr = v),
            toggle(m, 'Primary screen', 'Where new windows and the panel go', _cfg(o.name).primary ?? o.primary, (v) => _cfg(o.name).primary = v),
            toggle(m, 'Enabled', null, _cfg(o.name).enabled ?? true, (v) => _cfg(o.name).enabled = v),
          ],
        ),
    ]);
  }
}

// ---- Appearance --------------------------------------------------------------------------

/// The glass hearth-comp draws: forge.toml's choice; else plain where blur
/// was switched off; else what setup chose for this computer (its tier.json),
/// and liquid glass after an update or with none.
String glassLook(String setting, bool blur, {String? tierFile}) {
  if (const ['liquid', 'frosted', 'plain'].contains(setting)) return setting;
  if (!blur) return 'plain';
  try {
    final file = tierFile ?? Platform.environment['FORGE_TIER_FILE'] ?? '/etc/forge/tier.json';
    final tier = jsonDecode(File(file).readAsStringSync()) as Map<String, dynamic>;
    final look = tier['look'];
    if (tier['chosen_by'] != 'update' && const ['liquid', 'frosted', 'plain'].contains(look)) return look as String;
  } catch (_) {
    // No file, or not one of ours.
  }
  return 'liquid';
}

class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final a = m.config.appearance;
    final fx = m.config.effects;
    final p = m.palette;
    return Column(children: [
      Section(m: m, title: 'Theme', children: [
        toggle(m, 'Follow the Forge theme', 'Colours, dark mode and corners from the Theming Kit, so apps and desktop match', a.followForgeTheme, (v) => a.followForgeTheme = v),
        if (!a.followForgeTheme) ...[
          toggle(m, 'Dark', null, a.dark, (v) => a.dark = v),
          TextSetting(m: m, title: 'Accent colour', value: a.accent, hint: '#7F8EF5', set: (v) => a.accent = v),
        ],
        choice<String>(m, 'App icons', a.appIcons, const {'accent': 'Follow the accent colour', 'original': 'Original colours'}, (v) => a.appIcons = v),
        toggle(m, 'One icon style for all apps', "Every app's glyph on Forge's tile, in the colours above; off: each app's own icon", a.uniformIcons, (v) => a.uniformIcons = v),
        ListTile(
          title: const Text('Theming Kit'),
          subtitle: Text('Presets, accent, glass and fonts for every Forge app', style: TextStyle(color: p.dimText, fontSize: 12)),
          trailing: FilledButton.tonal(onPressed: () => m.comp(Request.launch(command: 'theming')), child: const Text('Open')),
        ),
      ]),
      Section(m: m, title: 'Wallpaper', children: [
        TextSetting(m: m, title: 'Picture', value: a.wallpaper, hint: 'empty: the one Forge Wallpapers set', set: (v) => a.wallpaper = v),
        ListTile(
          title: const Text('Forge Wallpapers'),
          subtitle: Text('Live and online wallpapers', style: TextStyle(color: p.dimText, fontSize: 12)),
          trailing: FilledButton.tonal(onPressed: () => m.comp(Request.launch(command: 'wallpapers')), child: const Text('Open')),
        ),
      ]),
      Section(m: m, title: 'Windows', children: [
        slider(m, 'Corner radius', a.cornerRadius.toDouble(), 0, 24, (v) => a.cornerRadius = v.round(), divisions: 24),
        slider(m, 'Gaps (maximising, snapping and tiling)', a.gaps.toDouble(), 0, 32, (v) => a.gaps = v.round(), divisions: 32),
        toggle(m, 'Title bars drawn by Hearth', 'For apps that let the desktop draw them', m.config.general.serverSideDecorations, (v) => m.config.general.serverSideDecorations = v),
      ]),
      Section(m: m, title: 'Effects', children: [
        toggle(m, 'Animations', 'Open, close, minimise, snap', fx.animations, (v) => fx.animations = v),
        if (fx.animations)
          slider(m, 'Animation length', fx.animationSpeed, 0.25, 2.0, (v) => fx.animationSpeed = v, divisions: 7, label: (v) => '${v.toStringAsFixed(2)}×'),
        toggle(m, 'Rounded corners', null, fx.roundedCorners, (v) => fx.roundedCorners = v),
        choice<String>(m, 'Glass', glassLook(fx.look, fx.blur), const {'liquid': 'Liquid glass', 'frosted': 'Frosted', 'plain': 'Plain'}, (v) {
          fx.look = v;
          fx.blur = true;
        }),
        ListTile(dense: true, visualDensity: const VisualDensity(vertical: -4), subtitle: Text('Frosted and Plain are easier on older computers', style: TextStyle(color: p.dimText, fontSize: 12))),
        toggle(m, 'Shadows', null, fx.shadows, (v) => fx.shadows = v),
        if (glassLook(fx.look, fx.blur) != 'plain')
          slider(m, 'Blur strength', fx.blurRadius.toDouble(), 2, 32, (v) => fx.blurRadius = v.round(), divisions: 15),
        slider(m, 'Dim inactive windows', fx.dimInactive * 100, 0, 40, (v) => fx.dimInactive = v / 100, divisions: 8, label: (v) => '${v.round()}%'),
      ]),
      Section(m: m, title: 'Cursor & icons', children: [
        TextSetting(m: m, title: 'Cursor theme', value: a.cursorTheme, set: (v) => a.cursorTheme = v),
        slider(m, 'Cursor size', a.cursorSize.toDouble(), 16, 64, (v) => a.cursorSize = v.round(), divisions: 6),
        TextSetting(m: m, title: 'Icon theme', value: a.iconTheme, set: (v) => a.iconTheme = v),
      ]),
    ]);
  }
}

// ---- Windows & workspaces -----------------------------------------------------------------

class WindowsPage extends StatelessWidget {
  const WindowsPage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final g = m.config.general;
    final w = m.config.workspaces;
    final tiled = w.tiled.toSet();
    return Column(children: [
      Section(m: m, title: 'Behaviour', children: [
        toggle(m, 'Snap windows to screen edges', 'Drag a title bar to an edge, top or corner', g.snapToEdges, (v) => g.snapToEdges = v),
        toggle(m, 'Focus follows the mouse', null, g.focusFollowsMouse, (v) => g.focusFollowsMouse = v),
        toggle(m, 'Hot corner opens the shortcut panel', 'Push the pointer into the top-left corner', g.hotCorner, (v) => g.hotCorner = v),
        toggle(m, 'Tap Super to open the app launcher', null, g.superOpensLauncher, (v) => g.superOpensLauncher = v),
      ]),
      Section(m: m, title: 'Workspaces', children: [
        slider(m, 'How many', w.count.toDouble(), 1, 9, (v) => w.count = v.round(), divisions: 8),
        ListTile(
          title: const Text('Tiled workspaces'),
          subtitle: Wrap(spacing: 6, children: [
            for (var i = 1; i <= w.count; i++)
              FilterChip(
                label: Text('$i'),
                selected: tiled.contains(i),
                onSelected: (on) {
                  final next = {...tiled};
                  on ? next.add(i) : next.remove(i);
                  w.tiled = Uint32List.fromList(next.toList()..sort());
                  m.changed();
                },
              ),
          ]),
        ),
        slider(m, 'Main window share (tiling)', w.masterRatio * 100, 20, 80, (v) => w.masterRatio = v / 100, divisions: 12, label: (v) => '${v.round()}%'),
      ]),
      Section(m: m, title: 'Screen lock', children: [
        ListTile(title: const Text('Lock now'), trailing: FilledButton.tonal(onPressed: () => m.comp(const Request.lock()), child: const Text('Lock'))),
        ListTile(title: const Text('Lock, screen-off and sleep timers'), subtitle: Text('In Power & battery', style: TextStyle(color: m.palette.dimText, fontSize: 12))),
      ]),
    ]);
  }
}

// ---- Shortcuts ---------------------------------------------------------------------------

/// A command on the PATH.
bool installed(String name) => (Platform.environment['PATH'] ?? '').split(':').any((d) => File('$d/$name').existsSync());

const _actions = <String, String>{
  'launcher': 'Open search',
  'shortcut-panel': 'Open the shortcut panel',
  'quick-settings': 'Open quick settings',
  'notifications': 'Open notifications',
  'power-menu': 'Power menu',
  'widgets': 'Open the widget board',
  'close': 'Close window',
  'maximize': 'Maximise window',
  'minimize': 'Minimise window',
  'fullscreen': 'Fullscreen',
  'snap left': 'Snap left',
  'snap right': 'Snap right',
  'snap center': 'Centre window',
  'toggle-tiling': 'Tiling on/off',
  'next-workspace': 'Next workspace',
  'prev-workspace': 'Previous workspace',
  'screenshot': 'Screenshot',
  'screenshot-region': 'Screenshot an area',
  'lock': 'Lock',
  'quit': 'Log out',
  'reload-config': 'Reload settings',
  'spawn tongs': 'Clipboard history',
  'spawn tongs emoji': 'Emoji and symbols',
  'spawn bellows toggle': 'Voice typing',
  'spawn striker': 'Ask Striker to change a setting',
};

String describe(String action) {
  if (_actions.containsKey(action)) return _actions[action]!;
  final parts = action.split(' ');
  return switch (parts.first) {
    'spawn' || 'exec' => 'Open ${parts.skip(1).join(' ')}',
    'workspace' => 'Go to workspace ${parts.skip(1).join()}',
    'move-to-workspace' => 'Move window to workspace ${parts.skip(1).join()}',
    _ => action,
  };
}

class ShortcutsPage extends StatelessWidget {
  const ShortcutsPage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final binds = m.config.keybinds;
    // A key for a program that isn't installed stays in the file, unlisted.
    final shown = binds.indexed.where((b) => b.$2.action != 'spawn striker' || hasProgram('striker')).toList();
    return Column(children: [
      Text('Every one of these is also a button on the shortcut panel (Super+K or the grid icon), so none has to be remembered.',
          style: TextStyle(color: m.palette.dimText)),
      const SizedBox(height: 14),
      Section(
        m: m,
        title: '${shown.length} shortcuts',
        trailing: Wrap(spacing: 8, children: [
          TextButton.icon(
            onPressed: () async {
              final d = await defaultConfig();
              m.config.keybinds = d.keybinds;
              m.changed();
            },
            icon: const Icon(Icons.restore_rounded),
            label: const Text('Defaults'),
          ),
          FilledButton.tonalIcon(
            onPressed: () async {
              final kb = await editKeybind(context, m, Keybind(combo: '', action: 'spawn terminal'));
              if (kb != null) {
                m.config.keybinds = [...binds, kb];
                m.changed();
              }
            },
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add'),
          ),
        ]),
        children: [
          for (final (i, kb) in shown)
            ListTile(
              title: Text(describe(kb.action)),
              subtitle: Text(kb.action, style: TextStyle(color: m.palette.dimText, fontSize: 11)),
              leading: Chip(label: Text(kb.combo, style: const TextStyle(fontWeight: FontWeight.w600))),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  icon: const Icon(Icons.edit_rounded),
                  onPressed: () async {
                    final edited = await editKeybind(context, m, Keybind(combo: kb.combo, action: kb.action));
                    if (edited != null) {
                      kb.combo = edited.combo;
                      kb.action = edited.action;
                      m.changed();
                    }
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: () {
                    m.config.keybinds = [...binds]..removeAt(i);
                    m.changed();
                  },
                ),
              ]),
            ),
        ],
      ),
    ]);
  }
}

/// A dialog that records a key combination by pressing it.
Future<Keybind?> editKeybind(BuildContext context, SettingsModel m, Keybind start) {
  var combo = start.combo;
  final action = TextEditingController(text: start.action);
  return showDialog<Keybind>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Shortcut'),
        content: SizedBox(
          width: 440,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Press the keys:'),
            const SizedBox(height: 8),
            Focus(
              autofocus: true,
              onKeyEvent: (node, e) {
                if (e is! KeyDownEvent) return KeyEventResult.handled;
                final k = e.logicalKey;
                final mods = {
                  LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight, LogicalKeyboardKey.superKey,
                  LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlRight,
                  LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight,
                  LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.shiftRight,
                };
                if (mods.contains(k)) return KeyEventResult.handled;
                final hw = HardwareKeyboard.instance;
                final parts = [
                  if (hw.isMetaPressed) 'Super',
                  if (hw.isControlPressed) 'Ctrl',
                  if (hw.isAltPressed) 'Alt',
                  if (hw.isShiftPressed) 'Shift',
                  _keyName(k),
                ];
                setState(() => combo = parts.join('+'));
                return KeyEventResult.handled;
              },
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: m.palette.card, borderRadius: BorderRadius.circular(12)),
                child: Text(combo.isEmpty ? '…' : combo, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              ),
            ),
            const SizedBox(height: 16),
            DropdownMenu<String>(
              width: 440,
              label: const Text('Action'),
              controller: action,
              enableFilter: false,
              dropdownMenuEntries: [
                for (final e in _actions.entries)
                  if (e.key != 'spawn striker' || hasProgram('striker')) DropdownMenuEntry(value: e.key, label: e.value),
                for (final role in ['terminal', 'files', 'browser', 'editor', 'settings', 'monitor', 'thermal', 'theming', 'wallpapers', 'games', 'arcade'])
                  DropdownMenuEntry(value: 'spawn $role', label: 'Open $role'),
              ],
            ),
            const SizedBox(height: 6),
            Text('Or type one: "spawn <command>", "workspace 3", "snap top-left"…', style: TextStyle(color: m.palette.dimText, fontSize: 12)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: combo.isEmpty || action.text.trim().isEmpty ? null : () => Navigator.pop(context, Keybind(combo: combo, action: action.text.trim())),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}

String _keyName(LogicalKeyboardKey k) {
  const named = {
    'Enter': 'Return', 'Arrow Left': 'Left', 'Arrow Right': 'Right', 'Arrow Up': 'Up', 'Arrow Down': 'Down',
    ' ': 'Space', 'Space': 'Space', 'Escape': 'Escape', 'Tab': 'Tab', 'Backspace': 'BackSpace', 'Delete': 'Delete',
    'Print Screen': 'Print', 'Page Up': 'Prior', 'Page Down': 'Next', 'Home': 'Home', 'End': 'End',
  };
  final label = k.keyLabel;
  return named[label] ?? (label.length == 1 ? label.toUpperCase() : label.replaceAll(' ', ''));
}

// ---- Input -----------------------------------------------------------------------------

class InputPage extends StatelessWidget {
  const InputPage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final i = m.config.input;
    return Column(children: [
      Section(m: m, title: 'Keyboard', children: [
        TextSetting(m: m, title: 'Layout', value: i.keyboardLayout, hint: 'us, gb, in, de…  (several: us,in)', set: (v) => i.keyboardLayout = v),
        TextSetting(m: m, title: 'Variant', value: i.keyboardVariant, hint: 'e.g. dvorak', set: (v) => i.keyboardVariant = v),
        TextSetting(m: m, title: 'Options', value: i.keyboardOptions, hint: 'e.g. grp:alt_shift_toggle,caps:escape', set: (v) => i.keyboardOptions = v),
        slider(m, 'Repeat delay', i.repeatDelay.toDouble(), 150, 800, (v) => i.repeatDelay = v.round(), divisions: 13, label: (v) => '${v.round()} ms'),
        slider(m, 'Repeat rate', i.repeatRate.toDouble(), 10, 60, (v) => i.repeatRate = v.round(), divisions: 10, label: (v) => '${v.round()}/s'),
        toggle(m, 'Num Lock on at start', null, i.numlock, (v) => i.numlock = v),
      ]),
      Section(m: m, title: 'Mouse & touchpad', children: [
        slider(m, 'Pointer speed', i.pointerAccel, -1, 1, (v) => i.pointerAccel = v, divisions: 20, label: (v) => v.toStringAsFixed(1)),
        toggle(m, 'Natural scrolling', 'Content follows your fingers', i.naturalScroll, (v) => i.naturalScroll = v),
        toggle(m, 'Tap to click', null, i.tapToClick, (v) => i.tapToClick = v),
        toggle(m, 'Touchpad off while typing', null, i.disableWhileTyping, (v) => i.disableWhileTyping = v),
      ]),
    ]);
  }
}

// ---- Panel ------------------------------------------------------------------------------

class PanelPage extends StatelessWidget {
  const PanelPage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final p = m.config.panel;
    final d = m.config.dock;
    // The three pills are the design's own size and show no system stats.
    final still = p.style == 'still-water';
    return Column(children: [
      Section(m: m, title: 'Panel', children: [
        choice(m, 'Style', p.style, const {
          'still-water': 'Still Water: workspaces, clock, status',
          'classic': 'Classic: full width',
          'floating': 'Floating: one capsule',
          'islands': 'Islands: left, clock, right',
          'pills': 'Pills: a capsule per module',
          'minimal': 'Minimal: slim centred strip',
        }, (v) => p.style = v),
        if (!still) ...[
          slider(m, 'Height', p.height.toDouble(), 28, 56, (v) => p.height = v.round(), divisions: 14, label: (v) => '${v.round()} px'),
          toggle(m, 'CPU and memory', 'Live, from hearth-daemon; click opens Quench', p.showSystemStats, (v) => p.showSystemStats = v),
          toggle(m, 'CPU temperature', null, p.showTemperature, (v) => p.showTemperature = v),
        ],
        toggle(m, '24-hour clock', null, p.clock24H, (v) => p.clock24H = v),
        toggle(m, 'Seconds', 'Wakes the shell every second', p.clockSeconds, (v) => p.clockSeconds = v),
      ]),
      Section(m: m, title: 'Dock', children: [
        toggle(m, 'Dock', 'Pinned and running apps along the bottom', d.enabled, (v) => d.enabled = v),
        if (d.enabled) ...[
          toggle(m, 'Autohide', 'Slides away until the pointer reaches the bottom edge', d.autohide, (v) => d.autohide = v),
          slider(m, 'Icon size', d.iconSize.toDouble(), 32, 72, (v) => d.iconSize = v.round(), divisions: 20, label: (v) => '${v.round()} px'),
        ],
      ]),
    ]);
  }
}

// ---- Default apps ---------------------------------------------------------------------------

class AppsPage extends StatelessWidget {
  const AppsPage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final d = m.config.defaultApps;
    Widget row(String title, String v, void Function(String) set) => TextSetting(m: m, title: title, value: v, set: set);
    return Column(children: [
      Section(m: m, title: 'The Forge apps', children: [
        row('Terminal', d.terminal, (v) => d.terminal = v),
        row('Files', d.files, (v) => d.files = v),
        row('Browser', d.browser, (v) => d.browser = v),
        row('Code editor', d.editor, (v) => d.editor = v),
        row('System monitor', d.monitor, (v) => d.monitor = v),
        row('Thermals', d.thermal, (v) => d.thermal = v),
        row('Theming', d.theming, (v) => d.theming = v),
        row('Wallpapers', d.wallpapers, (v) => d.wallpapers = v),
        row('Games library', d.games, (v) => d.games = v),
        row('Mini games', d.arcade, (v) => d.arcade = v),
        row('Settings', d.settings, (v) => d.settings = v),
      ]),
      Section(m: m, title: 'Start with the desktop', children: [
        TextSetting(
          m: m,
          title: 'Autostart commands',
          value: m.config.autostart.join('; '),
          hint: 'separated by ;',
          set: (v) => m.config.autostart = [for (final s in v.split(';')) if (s.trim().isNotEmpty) s.trim()],
        ),
      ]),
    ]);
  }
}

// ---- Network ------------------------------------------------------------------------------

class NetworkPage extends StatelessWidget {
  const NetworkPage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final sys = m.system;
    if (sys == null) return Text('hearth-daemon isn\'t running.', style: TextStyle(color: m.palette.dimText));
    final n = sys.network;
    return Column(children: [
      Section(
        m: m,
        title: 'Wi-Fi',
        trailing: IconButton(tooltip: 'Scan', onPressed: () => m.daemon(const Request.wifiScan()), icon: const Icon(Icons.refresh_rounded)),
        children: [
          SwitchListTile(title: const Text('Wi-Fi'), value: n.wifiEnabled, onChanged: (v) => m.daemon(Request.setWifi(enabled: v))),
          if (n.wired) const ListTile(leading: Icon(Icons.lan_rounded), title: Text('Wired connection')),
          for (final w in n.networks)
            ListTile(
              leading: Icon(w.signal > 66 ? Icons.wifi_rounded : w.signal > 33 ? Icons.wifi_2_bar_rounded : Icons.wifi_1_bar_rounded),
              title: Text(w.ssid),
              subtitle: Text([if (w.active) 'Connected', if (w.known && !w.active) 'Saved', if (w.secure) 'Secured'].join(' · ')),
              trailing: w.active ? const Icon(Icons.check_rounded) : null,
              onTap: w.active
                  ? null
                  : () async {
                      String? pass;
                      if (w.secure && !w.known) {
                        final c = TextEditingController();
                        pass = await showDialog<String>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: Text(w.ssid),
                            content: TextField(controller: c, obscureText: true, autofocus: true, decoration: const InputDecoration(labelText: 'Password')),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                              FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Connect')),
                            ],
                          ),
                        );
                        if (pass == null) return;
                      }
                      await m.daemon(Request.wifiConnect(ssid: w.ssid, password: pass));
                    },
            ),
        ],
      ),
      if (installed('weld'))
        Section(m: m, title: 'Phone', children: [
          ListTile(
            title: const Text('Link your phone'),
            subtitle: const Text('Weld: files, clipboard and notifications over your own network (KDE Connect).'),
            trailing: FilledButton.tonal(onPressed: () => m.comp(Request.launch(command: 'weld')), child: const Text('Open')),
          ),
        ]),
    ]);
  }
}

// ---- Bluetooth ---------------------------------------------------------------------------

class BluetoothPage extends StatefulWidget {
  const BluetoothPage({super.key, required this.m});
  final SettingsModel m;

  @override
  State<BluetoothPage> createState() => _BluetoothPageState();
}

class _BluetoothPageState extends State<BluetoothPage> {
  final _busy = <String>{};
  late final SettingsModel _m = widget.m;

  @override
  void initState() {
    super.initState();
    // Look for devices as soon as the page opens, if Bluetooth is on.
    final b = _m.system?.bluetooth;
    if (b != null && b.available && b.enabled && !b.scanning) _m.daemon(const Request.bluetoothScan(enabled: true));
  }

  @override
  void dispose() {
    _m.daemon(const Request.bluetoothScan(enabled: false));
    super.dispose();
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(String address, Request r, {String? failed}) async {
    setState(() => _busy.add(address));
    final err = await _m.daemonResult(r);
    if (!mounted) return;
    setState(() => _busy.remove(address));
    if (err != null) _say('${failed ?? 'Bluetooth'}: $err');
  }

  Future<void> _rename(String current) async {
    final c = TextEditingController(text: current);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('This computer\'s Bluetooth name'),
        content: TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Rename')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return;
    final err = await _m.daemonResult(Request.bluetoothRename(alias: name.trim()));
    if (err != null) _say('Couldn\'t rename: $err');
  }

  IconData _icon(String icon) => switch (icon) {
        'audio-headset' || 'audio-headphones' => Icons.headphones_rounded,
        'audio-card' || 'audio-speakers' => Icons.speaker_rounded,
        'input-keyboard' => Icons.keyboard_rounded,
        'input-mouse' || 'input-tablet' => Icons.mouse_rounded,
        'input-gaming' => Icons.sports_esports_rounded,
        'phone' => Icons.smartphone_rounded,
        'computer' => Icons.computer_rounded,
        _ => Icons.bluetooth_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final m = _m;
    final dim = TextStyle(color: m.palette.dimText);
    final sys = m.system;
    if (sys == null) return Text('hearth-daemon isn\'t running.', style: dim);
    final b = sys.bluetooth;
    if (!b.available) return Text('No Bluetooth adapter found (or BlueZ isn\'t running).', style: dim);
    final mine = [for (final d in b.devices) if (d.paired || d.connected) d];
    final found = [for (final d in b.devices) if (!d.paired && !d.connected) d];
    return Column(children: [
      Section(m: m, title: 'Bluetooth', children: [
        SwitchListTile(
          title: const Text('Bluetooth'),
          value: b.enabled,
          onChanged: (v) async {
            await m.daemon(Request.setBluetooth(enabled: v));
            if (v) await m.daemon(const Request.bluetoothScan(enabled: true));
          },
        ),
        ListTile(
          title: const Text('Name'),
          subtitle: Text(b.name.isEmpty ? 'This computer' : b.name),
          trailing: const Icon(Icons.edit_rounded, size: 18),
          enabled: b.enabled,
          onTap: () => _rename(b.name),
        ),
        SwitchListTile(
          title: const Text('Visible to other devices'),
          subtitle: const Text('Lets phones and other computers find this one while you pair from them'),
          value: b.discoverable,
          onChanged: b.enabled ? (v) => m.daemonResult(Request.bluetoothDiscoverable(enabled: v)).then((e) => e == null ? null : _say(e)) : null,
        ),
      ]),
      if (b.enabled) ...[
        Section(
          m: m,
          title: 'Pair a new device',
          trailing: b.scanning
              ? Row(mainAxisSize: MainAxisSize.min, children: [
                  const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  TextButton(onPressed: () => m.daemon(const Request.bluetoothScan(enabled: false)), child: const Text('Stop')),
                ])
              : TextButton.icon(
                  onPressed: () => m.daemon(const Request.bluetoothScan(enabled: true)),
                  icon: const Icon(Icons.search_rounded, size: 18),
                  label: const Text('Scan'),
                ),
          children: [
            if (found.isEmpty)
              ListTile(
                leading: Icon(Icons.bluetooth_searching_rounded, color: m.palette.dimText),
                title: Text(b.scanning ? 'Looking for devices…' : 'No new devices found'),
                subtitle: const Text('Put the device in pairing mode, then scan.'),
              ),
            for (final d in found)
              ListTile(
                leading: Icon(_icon(d.icon)),
                title: Text(d.name),
                subtitle: d.name == d.address ? null : Text(d.address),
                trailing: _busy.contains(d.address)
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : FilledButton.tonal(
                        onPressed: () => _run(d.address, Request.bluetoothPair(address: d.address), failed: 'Couldn\'t pair ${d.name}'),
                        child: const Text('Pair'),
                      ),
              ),
          ],
        ),
        Section(m: m, title: 'My devices', children: [
          if (mine.isEmpty) const ListTile(title: Text('No paired devices')),
          for (final d in mine)
            ListTile(
              leading: Icon(_icon(d.icon), color: d.connected ? m.palette.accent : null),
              title: Text(d.name),
              subtitle: Text([if (d.connected) 'Connected' else 'Not connected', if (d.trusted) 'Trusted', if (d.battery != null) '${d.battery}%'].join(' · ')),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (_busy.contains(d.address))
                  const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                else
                  TextButton(
                    onPressed: () => _run(d.address, Request.bluetoothConnect(address: d.address, connect: !d.connected),
                        failed: 'Couldn\'t ${d.connected ? 'disconnect' : 'connect'} ${d.name}'),
                    child: Text(d.connected ? 'Disconnect' : 'Connect'),
                  ),
                PopupMenuButton<String>(
                  tooltip: 'More',
                  onSelected: (v) {
                    if (v == 'trust') _run(d.address, Request.bluetoothTrust(address: d.address, trusted: !d.trusted));
                    if (v == 'forget') _run(d.address, Request.bluetoothForget(address: d.address), failed: 'Couldn\'t forget ${d.name}');
                  },
                  itemBuilder: (_) => [
                    CheckedPopupMenuItem(value: 'trust', checked: d.trusted, child: const Text('Trusted (connects on its own)')),
                    const PopupMenuItem(value: 'forget', child: Text('Forget this device')),
                  ],
                ),
              ]),
            ),
        ]),
      ],
    ]);
  }
}

// ---- Sound -------------------------------------------------------------------------------

/// The system sounds (hearth-daemon), by forge.toml's ids, in the order
/// they are listed.
const systemSounds = <String, (String, String)>{
  'start': ('Sign in', 'Session'),
  'shut-down': ('Shut down, restart and log out', 'Session'),
  'lock': ('Lock', 'Session'),
  'unlock': ('Unlock', 'Session'),
  'notification': ('Notification', 'Messages'),
  'urgent': ('Important notification', 'Messages'),
  'alarm': ('Alarm and timer', 'Messages'),
  'finished': ('Update finished', 'Messages'),
  'device-in': ('Device connected', 'Devices'),
  'device-out': ('Device removed', 'Devices'),
  'charger': ('Charger plugged in', 'Devices'),
  'battery-low': ('Battery almost empty', 'Devices'),
  'screenshot': ('Screenshot', 'Small ones'),
  'volume': ('Volume keys', 'Small ones'),
  'refused': ('Not possible', 'Small ones'),
  'empty-bin': ('Trash emptied', 'Small ones'),
};

class SystemSounds extends StatelessWidget {
  const SystemSounds({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final s = m.config.sounds;
    final dim = TextStyle(color: m.palette.dimText, fontSize: 12);
    return Column(children: [
      Section(m: m, title: 'System sounds', children: [
        toggle(m, 'System sounds', 'Quiet in Do Not Disturb and Focus, except alarms and a nearly empty battery', s.enabled, (v) => s.enabled = v),
        if (s.enabled) slider(m, 'Loudness', s.volume.toDouble(), 0, 100, (v) => s.volume = v.round(), label: (v) => '${v.round()}%'),
      ]),
      if (s.enabled)
        for (final group in {for (final e in systemSounds.values) e.$2})
          Section(m: m, title: group, children: [
            for (final e in systemSounds.entries)
              if (e.value.$2 == group)
                ListTile(
                  key: ValueKey('sound-${e.key}'),
                  dense: true,
                  leading: IconButton(
                    tooltip: 'Play ${e.value.$1}',
                    icon: const Icon(Icons.play_arrow_rounded),
                    onPressed: () => m.daemon(Request.playSound(id: e.key, preview: true)),
                  ),
                  title: Text(e.value.$1),
                  subtitle: e.key == 'alarm' || e.key == 'battery-low' ? Text('Heard in Do Not Disturb too', style: dim) : null,
                  trailing: Switch(
                    value: !s.off.contains(e.key),
                    onChanged: (on) {
                      // Names this page doesn't know stay as they are.
                      s.off = [for (final id in s.off) if (id != e.key) id, if (!on) e.key];
                      m.changed();
                    },
                  ),
                ),
          ]),
    ]);
  }
}

class SoundPage extends StatelessWidget {
  const SoundPage({super.key, required this.m});
  final SettingsModel m;

  @override
  Widget build(BuildContext context) {
    final sys = m.system;
    if (sys == null) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(bottom: 22), child: Text('hearth-daemon isn\'t running.', style: TextStyle(color: m.palette.dimText))),
        SystemSounds(m: m),
      ]);
    }
    final a = sys.audio;
    return Column(children: [
      Section(m: m, title: 'Output', children: [
        ListTile(
          leading: IconButton(icon: Icon(a.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded), onPressed: () => m.daemon(const Request.toggleMute())),
          title: Slider(value: a.volume.toDouble().clamp(0, 150), max: 150, onChanged: (v) => m.daemon(Request.setVolume(percent: v.round()))),
          trailing: Text('${a.volume}%'),
        ),
        for (final d in a.sinks)
          RadioListTile<String>(
            value: d.name,
            groupValue: a.sinks.where((s) => s.default_).map((s) => s.name).firstOrNull,
            title: Text(d.label),
            subtitle: Text(d.kind),
            onChanged: (v) => m.daemon(Request.setDefaultSink(name: d.name)),
          ),
      ]),
      Section(m: m, title: 'Microphone', children: [
        SwitchListTile(title: const Text('Muted'), value: a.micMuted, onChanged: (v) => m.daemon(Request.setMicMuted(muted: v))),
        for (final d in a.sources) ListTile(leading: const Icon(Icons.mic_rounded), title: Text(d.label), trailing: d.default_ ? const Icon(Icons.check_rounded) : null),
        if (installed('bellows'))
          ListTile(
            title: const Text('Voice typing'),
            subtitle: const Text('Bellows (Super+H). Speech is recognised on this computer.'),
            trailing: FilledButton.tonal(onPressed: () => m.comp(Request.launch(command: 'bellows')), child: const Text('Open')),
          ),
      ]),
      SystemSounds(m: m),
    ]);
  }
}

// ---- Power & thermals -----------------------------------------------------------------------

class PowerPage extends StatelessWidget {
  const PowerPage({super.key, required this.m});
  final SettingsModel m;

  static const _lidChoices = {
    PowerChoice.suspend: 'Sleep',
    PowerChoice.lock: 'Lock and turn the screen off',
    PowerChoice.nothing: 'Keep running (screen off)',
    PowerChoice.shutdown: 'Shut down',
  };

  /// One idle timer with a dropdown for plugged in and one for battery.
  Widget _timer(String title, List<int> steps, int plugged, int battery, void Function(int) setPlugged, void Function(int) setBattery) {
    Widget drop(int value, void Function(int) set) =>
        dropdown<int>(m, steps.contains(value) ? value : steps.first, {for (final s in steps) s: _minutes(s)}, set, expand: true);
    return ListTile(
      title: Text(title),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(width: 110, child: drop(plugged, setPlugged)),
        const SizedBox(width: 16),
        SizedBox(width: 110, child: drop(battery, setBattery)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sys = m.system;
    final idle = m.config.idle;
    final pw = m.config.power;
    final bi = pw.batteryIdle;
    final hasBattery = sys?.battery.available ?? true;
    final dim = TextStyle(color: m.palette.dimText, fontSize: 12);
    final config = [
      Section(m: m, title: 'When idle', children: [
        ListTile(
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(width: 110, child: Text('Plugged in', style: dim)),
            const SizedBox(width: 16),
            SizedBox(width: 110, child: Text('On battery', style: dim)),
          ]),
        ),
        _timer('Lock after', const [0, 60, 120, 300, 600, 900, 1800, 3600], idle.lockAfterSecs, bi.lockAfterSecs,
            (v) => idle.lockAfterSecs = v, (v) => bi.lockAfterSecs = v),
        _timer('Screen off after', const [0, 60, 120, 300, 600, 900, 1800, 3600], idle.screenOffAfterSecs, bi.screenOffAfterSecs,
            (v) => idle.screenOffAfterSecs = v, (v) => bi.screenOffAfterSecs = v),
        _timer('Sleep after', const [0, 300, 600, 900, 1800, 3600, 7200], idle.suspendAfterSecs, bi.suspendAfterSecs,
            (v) => idle.suspendAfterSecs = v, (v) => bi.suspendAfterSecs = v),
        toggle(m, 'Lock when going to sleep', null, idle.lockOnSuspend, (v) => idle.lockOnSuspend = v),
        ListTile(
          title: const Text('Keep awake'),
          subtitle: Text('Quick settings has a Keep awake switch that holds all of this off for a while. Videos and full-screen games do it on their own.', style: dim),
        ),
      ]),
      Section(m: m, title: 'Lid and power button', children: [
        if (hasBattery) ...[
          choice<PowerChoice>(m, 'Closing the lid, plugged in', pw.lidPlugged, _lidChoices, (v) => pw.lidPlugged = v),
          choice<PowerChoice>(m, 'Closing the lid, on battery', pw.lidBattery, _lidChoices, (v) => pw.lidBattery = v),
          choice<PowerChoice>(m, 'Closing the lid, with a monitor connected', pw.lidExternalScreen, _lidChoices, (v) => pw.lidExternalScreen = v),
        ],
        choice<PowerChoice>(m, 'Pressing the power button', pw.powerButton, const {
          PowerChoice.menu: 'Show the power menu',
          PowerChoice.suspend: 'Sleep',
          PowerChoice.lock: 'Lock',
          PowerChoice.screenOff: 'Turn the screen off',
          PowerChoice.shutdown: 'Shut down',
          PowerChoice.nothing: 'Nothing',
        }, (v) => pw.powerButton = v),
      ]),
      if (hasBattery)
        Section(m: m, title: 'On battery', children: [
          toggle(m, 'Save power when unplugged', 'Switch the power profile, and switch back when plugged in', pw.autoProfile, (v) => pw.autoProfile = v),
          if (pw.autoProfile && (sys?.power.profiles.isNotEmpty ?? false))
            choice<String>(m, 'Profile on battery', pw.batteryProfile, {for (final p in sys!.power.profiles) p: p}, (v) => pw.batteryProfile = v),
          toggle(m, 'Dim the screen when unplugged', 'Never brightens it; plugging in puts it back', pw.dimOnBattery, (v) => pw.dimOnBattery = v),
          if (pw.dimOnBattery)
            slider(m, 'Brightness on battery', pw.batteryBrightness.toDouble(), 10, 100, (v) => pw.batteryBrightness = v.round(),
                divisions: 18, label: (v) => '${v.round()}%'),
          choice<int>(m, 'Warn at', pw.lowBatteryPercent, {for (final s in [0, 10, 15, 20, 25, 30]) s: s == 0 ? 'Never' : '$s%'},
              (v) => pw.lowBatteryPercent = v),
          choice<int>(m, 'Battery critical at', pw.criticalBatteryPercent, {for (final s in [0, 3, 5, 8, 10]) s: s == 0 ? 'Never' : '$s%'},
              (v) => pw.criticalBatteryPercent = v),
          choice<PowerChoice>(m, 'When critical (after a 1 minute warning)', pw.criticalAction, const {
            PowerChoice.suspend: 'Sleep',
            PowerChoice.shutdown: 'Shut down',
            PowerChoice.nothing: 'Just warn',
          }, (v) => pw.criticalAction = v),
          toggle(m, 'Battery care', 'Stop charging at about 80% so the battery lasts more years. Good when the laptop is mostly plugged in.',
              pw.batteryCare, (v) => pw.batteryCare = v),
        ]),
    ];
    if (sys == null) return Column(children: [...config, Text('hearth-daemon isn\'t running.', style: TextStyle(color: m.palette.dimText))]);
    final b = sys.battery;
    final th = sys.thermal;
    final st = sys.system;
    return Column(children: [
      if (b.available)
        Section(m: m, title: 'Battery', children: [
          ListTile(
            leading: Icon(b.charging ? Icons.battery_charging_full_rounded : Icons.battery_std_rounded),
            title: Text('${b.percent}%${b.charging ? ' · charging' : b.plugged ? ' · plugged in' : ''}'),
            subtitle: b.minutesLeft == null ? null : Text('${b.minutesLeft! ~/ 60} h ${b.minutesLeft! % 60} min left'),
          ),
        ]),
      ...config,
      if (sys.power.available)
        Section(m: m, title: 'Power profile', children: [
          for (final p in sys.power.profiles)
            RadioListTile<String>(value: p, groupValue: sys.power.active, title: Text(p), onChanged: (v) => m.daemon(Request.setPowerProfile(profile: p))),
        ]),
      if (th.available)
        Section(
          m: m,
          title: 'Quench',
          trailing: TextButton(onPressed: () => m.comp(Request.launch(command: m.config.defaultApps.thermal)), child: const Text('Open Quench')),
          children: [
            ListTile(
              title: Text('CPU ${th.cpuTemp?.round() ?? '–'}°C · GPU ${th.gpuTemp?.round() ?? '–'}°C'),
              subtitle: Text([
                if (th.fansRpm.isNotEmpty) 'fans ${th.fansRpm.join(' / ')} rpm',
                'CPU ${st.cpuPercent.round()}% at ${st.cpuMhz} MHz',
                if (st.gpuPowerW != null) 'GPU ${st.gpuPowerW!.toStringAsFixed(0)} W',
                if (th.heldByGame) 'a game holds the profile',
              ].join(' · ')),
            ),
            for (final p in th.profiles)
              RadioListTile<String>(value: p, groupValue: th.profile, title: Text(p), onChanged: (v) => m.daemon(Request.setThermalProfile(profile: p))),
          ],
        ),
    ]);
  }
}

// ---- About ---------------------------------------------------------------------------------

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, required this.m});
  final SettingsModel m;

  // A long value wraps rather than squeezing its title out.
  static Widget _fact(String title, String value) => ListTile(
        title: Text(title),
        trailing: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 320), child: Text(value, textAlign: TextAlign.end)),
      );

  // The names before 2.0 are read too: an older desktop may be what's running.
  static String _pss(List<String> procs) {
    try {
      for (final d in Directory('/proc').listSync()) {
        final name = d.path.split('/').last;
        if (int.tryParse(name) == null) continue;
        final comm = File('${d.path}/comm');
        if (!comm.existsSync() || !procs.contains(comm.readAsStringSync().trim())) continue;
        final roll = File('${d.path}/smaps_rollup').readAsStringSync();
        final pss = RegExp(r'^Pss:\s+(\d+)', multiLine: true).firstMatch(roll)?.group(1);
        if (pss != null) return '${(int.parse(pss) / 1024).round()} MB';
      }
    } catch (_) {}
    return '–';
  }

  @override
  Widget build(BuildContext context) {
    final sys = m.system;
    final st = sys?.system;
    String release = 'Forge OS';
    try {
      final os = File('/etc/os-release').readAsStringSync();
      release = RegExp(r'^PRETTY_NAME="?([^"\n]*)', multiLine: true).firstMatch(os)?.group(1) ?? release;
    } catch (_) {}
    return Column(children: [
      Section(m: m, title: 'This computer', children: [
        _fact('System', release),
        _fact('Desktop', 'Hearth 0.1 (Rust compositor + Flutter shell)'),
        if (st != null) ...[
          _fact('Memory', '${(st.memUsedMb / 1024).toStringAsFixed(1)} of ${(st.memTotalMb / 1024).toStringAsFixed(1)} GB in use'),
          _fact('Processor', '${st.perCore.length} threads · ${st.cpuMhz} MHz'),
          _fact('Up', '${st.uptimeSecs ~/ 3600} h ${(st.uptimeSecs % 3600) ~/ 60} min'),
        ],
      ]),
      Section(m: m, title: 'Hearth memory (PSS)', children: [
        for (final p in ['comp', 'daemon', 'shell'])
          ListTile(title: Text('hearth-$p'), trailing: Text(_pss(['hearth-$p', 'forge-$p']))),
      ]),
      Section(m: m, title: 'Settings file', children: [
        ListTile(title: Text(configPath()), subtitle: const Text('Plain TOML; edits by hand apply at once too')),
        ListTile(
          title: const Text('Reset everything to defaults'),
          trailing: OutlinedButton(onPressed: m.resetAll, child: const Text('Reset')),
        ),
      ]),
    ]);
  }
}
