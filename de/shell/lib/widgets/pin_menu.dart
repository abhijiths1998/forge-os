// What a right click on an app offers: pin it to the start menu or the dock,
// or take it off. The keyboard's Menu key (or Shift+F10) opens it too.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/shell_state.dart';
import 'common.dart';

/// Whether this key asks for an app's menu.
bool asksForMenu(KeyEvent e) =>
    e.logicalKey == LogicalKeyboardKey.contextMenu || e.logicalKey == LogicalKeyboardKey.f10 && HardwareKeyboard.instance.isShiftPressed;

/// One open menu: whose, where (in the surface that shows it), which line.
class PinMenu {
  PinMenu(this.app, this.at);
  final DesktopApp app;
  final Offset at;
  int selected = 0;

  static const width = 236.0, height = 2 * 44.0 + 16;

  List<(String, String, VoidCallback)> get actions {
    final s = ShellState.instance;
    final start = s.startPinned(app.id), dock = s.dockPinned.contains(app.id);
    return [
      (start ? 'pin-off' : 'pin', start ? 'Unpin from start menu' : 'Pin to start menu', () => s.startPin(app.id, !start)),
      (dock ? 'pin-off' : 'pin', dock ? 'Unpin from dock' : 'Pin to dock', () => s.dockPin(app.id, !dock)),
    ];
  }

  /// The keys while it is open; true when it should close.
  bool key(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.tab) selected = (selected + 1) % 2;
    if (key == LogicalKeyboardKey.arrowUp) selected = (selected + 1) % 2;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.space) {
      actions[selected].$3();
      return true;
    }
    return false;
  }
}

/// The menu itself, over what opened it; a click beside it closes it.
class PinMenuView extends StatelessWidget {
  const PinMenuView({super.key, required this.menu, required this.bounds, required this.onSelect, required this.onClose});
  final PinMenu menu;

  /// The room it has to stay inside.
  final Size bounds;
  final ValueChanged<int> onSelect;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = ShellState.instance.palette;
    final style = StillWater.of(p);
    final actions = menu.actions;
    double within(double v, double size, double room) => v.clamp(8.0, (room - size - 8).clamp(8.0, double.infinity));
    return Stack(children: [
      Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onClose, onSecondaryTap: onClose)),
      Positioned(
        left: within(menu.at.dx, PinMenu.width, bounds.width),
        top: within(menu.at.dy, PinMenu.height, bounds.height),
        width: PinMenu.width,
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: p.surface.withValues(alpha: 1), borderRadius: BorderRadius.circular(18), border: Border.all(color: style.fill)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final (i, a) in actions.indexed)
              Semantics(
                button: true,
                selected: i == menu.selected,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  onEnter: (_) => onSelect(i),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      a.$3();
                      onClose();
                    },
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(color: i == menu.selected ? style.selected : null, borderRadius: BorderRadius.circular(12)),
                      child: Row(children: [
                        LineIcon(a.$1, size: 16, color: style.ink),
                        const SizedBox(width: 11),
                        Expanded(child: Text(a.$2, style: style.body, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      ]),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
    ]);
  }
}
