// The shortcut panel (Super+K, the panel's grid button, the top-left hot
// corner, or right-click on a title bar): big buttons for everything a key
// chord would do, so nothing has to be memorised. Each button shows its
// key binding as a hint, so the keys are learnt along the way.

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart';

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

    final windowItems = <(IconData, String, String?, VoidCallback)>[
      (Icons.vertical_split_rounded, 'Left half', 'snap left', () => comp(Request.snap(window: w, edge: SnapEdge.left))),
      (Icons.vertical_split_outlined, 'Right half', 'snap right', () => comp(Request.snap(window: w, edge: SnapEdge.right))),
      (Icons.crop_square_rounded, 'Maximise', 'maximize', () => comp(Request.toggleMaximize(window: w))),
      (Icons.filter_center_focus_rounded, 'Centre', null, () => comp(Request.snap(window: w, edge: SnapEdge.center))),
      (Icons.north_west_rounded, 'Top left', null, () => comp(Request.snap(window: w, edge: SnapEdge.topLeft))),
      (Icons.north_east_rounded, 'Top right', null, () => comp(Request.snap(window: w, edge: SnapEdge.topRight))),
      (Icons.south_west_rounded, 'Bottom left', null, () => comp(Request.snap(window: w, edge: SnapEdge.bottomLeft))),
      (Icons.south_east_rounded, 'Bottom right', null, () => comp(Request.snap(window: w, edge: SnapEdge.bottomRight))),
      (Icons.fullscreen_rounded, 'Fullscreen', 'fullscreen', () => comp(Request.toggleFullscreen(window: w))),
      (Icons.minimize_rounded, 'Minimise', 'minimize', () => comp(Request.minimizeWindow(window: w))),
      (Icons.close_rounded, 'Close', 'close', () => comp(Request.closeWindow(window: w))),
      (Icons.drive_file_move_rounded, 'To next workspace', null,
          () => comp(Request.moveToWorkspace(window: w, workspace: s.activeWorkspace % (s.workspaces.isEmpty ? 4 : s.workspaces.length) + 1))),
    ];
    final deskItems = <(IconData, String, String?, VoidCallback)>[
      (Icons.arrow_forward_rounded, 'Next workspace', 'next-workspace', () => comp(const Request.cycleWorkspace(delta: 1))),
      (Icons.arrow_back_rounded, 'Previous workspace', 'prev-workspace', () => comp(const Request.cycleWorkspace(delta: -1))),
      (Icons.grid_view_rounded, 'Tiling on/off', 'toggle-tiling', () => comp(const Request.toggleTiling())),
      (Icons.screenshot_monitor_rounded, 'Screenshot', 'screenshot', () => comp(const Request.screenshot())),
      (Icons.crop_rounded, 'Screenshot area', 'screenshot-region', () => s.run('forge-shot region || grim -g "\$(slurp)" - | wl-copy')),
      (Icons.terminal_rounded, 'Terminal', 'spawn terminal', () => s.runRole('terminal')),
      (Icons.vertical_align_bottom_rounded, 'Drop-down terminal', 'spawn forge-terminal --dropdown', () => s.run('forge-terminal --dropdown')),
      (Icons.folder_rounded, 'Files', 'spawn files', () => s.runRole('files')),
      (Icons.monitor_heart_rounded, 'System monitor', 'spawn monitor', () => s.runRole('monitor')),
      (Icons.lock_rounded, 'Lock', 'lock', () => comp(const Request.lock())),
      (Icons.wallpaper_rounded, 'Next wallpaper', null, () {
        s.closePopup();
        s.daemon(const Request.wallpaperNext());
      }),
      (Icons.star_rounded, 'Favourite wallpaper', null, () async {
        s.closePopup();
        final r = await daemonRequest(req: const Request.wallpaperCurrent());
        if (r is Reply_Wallpaper && r.field0.path != null) {
          s.daemon(Request.wallpaperFavourite(path: r.field0.path!, favourite: true));
        }
      }),
      (Icons.settings_rounded, 'Settings', 'spawn settings', () => s.runRole('settings')),
    ];

    Widget grid(List<(IconData, String, String?, VoidCallback)> items, {bool enabled = true}) => Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (icon, label, action, onTap) in items)
              Opacity(
                opacity: enabled ? 1 : 0.4,
                child: HoverButton(
                  onTap: enabled ? onTap : null,
                  padding: const EdgeInsets.all(10),
                  radius: 14,
                  child: SizedBox(
                    width: 96,
                    height: 76,
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(icon, size: 28, color: p.accent),
                      const SizedBox(height: 6),
                      Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: p.text), maxLines: 1, overflow: TextOverflow.ellipsis),
                      if (action != null && _keyFor(action) != null)
                        Text(_keyFor(action)!, style: TextStyle(fontSize: 10, color: p.dimText)),
                    ]),
                  ),
                ),
              ),
          ],
        );

    return GlassPanel(
      palette: p,
      width: 660,
      padding: const EdgeInsets.all(18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(target == null ? 'Window — none focused' : 'Window — ${target.title.isEmpty ? target.appId : target.title}',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, color: p.text)),
          const SizedBox(height: 10),
          grid(windowItems, enabled: target != null),
          const SizedBox(height: 16),
          Text('Desktop', style: TextStyle(fontWeight: FontWeight.w600, color: p.text)),
          const SizedBox(height: 10),
          grid(deskItems),
        ],
      ),
    );
  }
}
