// forge.toml keys in words, for the list of what will change.

const _names = {
  'appearance.dark': 'Dark mode',
  'appearance.accent': 'Accent colour',
  'appearance.gaps': 'Gaps between windows',
  'appearance.corner_radius': 'Corner radius',
  'appearance.border_width': 'Window border',
  'appearance.cursor_size': 'Pointer size',
  'effects.animations': 'Animations',
  'effects.animation_speed': 'Animation speed',
  'effects.blur': 'Blur',
  'effects.shadows': 'Shadows',
  'effects.rounded_corners': 'Rounded corners',
  'effects.dim_inactive': 'Dim other windows',
  'panel.style': 'Panel style',
  'panel.position': 'Panel position',
  'panel.height': 'Panel height',
  'panel.show_system_stats': 'Processor and memory in the panel',
  'panel.show_temperature': 'Temperature in the panel',
  'panel.clock_24h': '24-hour clock',
  'panel.clock_seconds': 'Seconds on the clock',
  'panel.pinned': 'Panel pins',
  'panel.shortcut_dock': 'Shortcut panel',
  'dock.enabled': 'Dock',
  'dock.autohide': 'Hide the dock',
  'dock.icon_size': 'Dock icon size',
  'dock.pinned': 'Dock pins',
  'workspaces.count': 'Number of workspaces',
  'workspaces.names': 'Workspace names',
  'workspaces.tiled': 'Tiled workspaces',
  'general.focus_follows_mouse': 'Focus follows the pointer',
  'general.hot_corner': 'Hot corner',
  'general.snap_to_edges': 'Snap to edges',
};

String keyName(String key) => key.startsWith('keybinds.') ? 'Key ${key.substring(9)}' : _names[key] ?? key;

String shortApp(String id) {
  final name = id.replaceFirst('org.forgeos.', '');
  return name.isEmpty ? name : '${name[0].toUpperCase()}${name.substring(1)}';
}

String value(dynamic v) => switch (v) {
      null => 'not set',
      true => 'on',
      false => 'off',
      final List l => l.isEmpty ? 'none' : l.map((x) => x is String ? shortApp(x) : '$x').join(', '),
      _ => '$v',
    };
