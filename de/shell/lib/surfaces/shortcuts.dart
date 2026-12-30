// The shortcut panel (Super+K, the panel's grid button, the top-left hot
// corner, or right-click on a title bar): big buttons for everything a key
// chord would do, so nothing has to be memorised. Each button shows its
// key binding as a hint, so the keys are learnt along the way.

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/dock_model.dart';
import '../services/panes.dart';
import '../services/programs.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';

class ShortcutPanel extends StatelessWidget {
  const ShortcutPanel({super.key});

  String? _keyFor(String action) {
    final binds = ShellState.instance.config?.keybinds ?? const <Keybind>[];
    for (final b in binds) {
      if (b.action == action) return b.combo;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final w = s.shortcutTarget;
    final target = s.toplevels.where((t) => t.id == w).firstOrNull;
    void comp(Request r) {
      s.closePopup();
      s.comp(r);
    }

    final windowItems = <(String, String, String?, VoidCallback)>[
      ('panel-left', 'Left half', 'snap left', () => comp(Request.snap(window: w, edge: SnapEdge.left))),
      ('panel-right', 'Right half', 'snap right', () => comp(Request.snap(window: w, edge: SnapEdge.right))),
      ('maximize', 'Maximise', 'maximize', () => comp(Request.toggleMaximize(window: w))),
      ('focus', 'Centre', null, () => comp(Request.snap(window: w, edge: SnapEdge.center))),
      ('arrow-up-left', 'Top left', null, () => comp(Request.snap(window: w, edge: SnapEdge.topLeft))),
      ('arrow-up-right', 'Top right', null, () => comp(Request.snap(window: w, edge: SnapEdge.topRight))),
      ('arrow-down-left', 'Bottom left', null, () => comp(Request.snap(window: w, edge: SnapEdge.bottomLeft))),
      ('arrow-down-right', 'Bottom right', null, () => comp(Request.snap(window: w, edge: SnapEdge.bottomRight))),
      ('expand', 'Fullscreen', 'fullscreen', () => comp(Request.toggleFullscreen(window: w))),
      ('minus', 'Minimise', 'minimize', () => comp(Request.minimizeWindow(window: w))),
      ('x', 'Close', 'close', () => comp(Request.closeWindow(window: w))),
      ('arrow-right-to-line', 'To next workspace', null,
          () => comp(Request.moveToWorkspace(window: w, workspace: s.activeWorkspace % (s.workspaces.isEmpty ? 4 : s.workspaces.length) + 1))),
    ];
    final deskItems = <(String, String, String?, VoidCallback)>[
      ('arrow-right', 'Next workspace', 'next-workspace', () => comp(const Request.cycleWorkspace(delta: 1))),
      ('arrow-left', 'Previous workspace', 'prev-workspace', () => comp(const Request.cycleWorkspace(delta: -1))),
      ('layout-grid', 'Tiling on/off', 'toggle-tiling', () => comp(const Request.toggleTiling())),
      ('camera', 'Screenshot', 'screenshot', () => comp(const Request.screenshot())),
      ('crop', 'Screenshot area', 'screenshot-region', () => s.run('hallmark region || grim -g "\$(slurp)" - | wl-copy')),
      ('terminal', 'Terminal', 'spawn terminal', () => s.runRole('terminal')),
      ('arrow-down', 'Drop-down terminal', 'spawn meniscus --dropdown', () => s.run('meniscus --dropdown')),
      ('folder', 'Files', 'spawn files', () => s.runRole('files')),
      ('file-text', 'Clipboard', 'spawn tongs', () => s.run('tongs')),
      ('square-plus', 'Emoji', 'spawn tongs emoji', () => s.run('tongs emoji')),
      if (hasProgram('bellows'))
      ('mic', 'Voice typing', 'spawn bellows toggle', () => s.run('bellows toggle')),
      if (hasProgram('striker'))
      ('zap', 'Striker', 'spawn striker', () => s.run('striker')),
      ('activity', 'System monitor', 'spawn monitor', () => s.runRole('monitor')),
      ('lock', 'Lock', 'lock', () => comp(const Request.lock())),
      ('image', 'Next wallpaper', null, () {
        s.closePopup();
        s.daemon(const Request.wallpaperNext());
      }),
      ('star', 'Favourite wallpaper', null, () async {
        s.closePopup();
        final r = await daemonRequest(req: const Request.wallpaperCurrent());
        if (r is Reply_Wallpaper && r.field0.path != null) {
          s.daemon(Request.wallpaperFavourite(path: r.field0.path!, favourite: true));
        }
      }),
      ('settings', 'Settings', 'spawn settings', () => s.runRole('settings')),
    ];

    final style = StillWater.of(p);
    Widget grid(List<(String, String, String?, VoidCallback)> items, {bool enabled = true}) => Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (icon, label, action, onTap) in items)
              Opacity(
                opacity: enabled ? 1 : 0.4,
                child: Press(
                  onTap: enabled ? onTap : null,
                  radius: 16,
                  width: 141,
                  height: 92,
                  padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    LineIcon(icon, size: 24, color: style.ink),
                    const SizedBox(height: 8),
                    Text(label, textAlign: TextAlign.center, style: style.small.copyWith(color: style.ink), maxLines: 1, overflow: TextOverflow.ellipsis),
                    // A line even without a binding, so the icons line up.
                    Text((action == null ? null : _keyFor(action)) ?? '', style: style.small.copyWith(fontSize: 10.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ]),
                ),
              ),
          ],
        );

    return GlassPanel(
      id: PaneId.shortcuts,
      palette: p,
      width: 780,
      radius: 28,
      padding: const EdgeInsets.all(18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(target == null ? 'Window: none focused' : 'Window: ${target.title.isEmpty ? windowName(target, s.appFor(target)) : target.title}',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: style.strong),
          const SizedBox(height: 10),
          grid(windowItems, enabled: target != null),
          const SizedBox(height: 16),
          Text('Desktop', style: style.strong),
          const SizedBox(height: 10),
          grid(deskItems),
        ],
      ),
    );
  }
}
