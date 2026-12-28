// The workspace minimap in the left pill: every workspace with something on
// it (and the current one) shows its windows as app icons, then a plus opens
// a new one. Click to go; drag an icon onto another workspace, or the plus,
// to move that window there. Letting go anywhere else leaves it where it was.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../services/minimap_layout.dart';
import '../widgets/common.dart';

/// One workspace as the map draws it.
class MapWorkspace {
  const MapWorkspace({required this.id, required this.active, required this.windows});
  final int id;
  final bool active;
  final List<MapWindow> windows;
}

class MapWindow {
  const MapWindow({required this.id, required this.icon, required this.name, this.waiting = false});
  final int id;
  final String icon, name;
  final bool waiting;
}

/// The workspaces worth showing: those with windows, and the current one.
List<MapWorkspace> mapWorkspaces(List<Toplevel> windows, int active, ({String icon, String name}) Function(Toplevel) look) {
  final by = <int, List<MapWindow>>{active: []};
  for (final t in [...windows]..sort((a, b) => a.id.compareTo(b.id))) {
    final l = look(t);
    (by[t.workspace] ??= []).add(MapWindow(id: t.id, icon: l.icon, name: l.name, waiting: t.attention));
  }
  return [for (final id in by.keys.toList()..sort()) MapWorkspace(id: id, active: id == active, windows: by[id]!)];
}

class Minimap extends StatelessWidget {
  const Minimap({
    super.key,
    required this.workspaces,
    required this.style,
    required this.room,
    required this.onSwitch,
    required this.onFocus,
    required this.onMove,
    required this.onClose,
  });

  final List<MapWorkspace> workspaces;
  final StillWater style;

  /// The widest the map may be.
  final double room;
  final void Function(int workspace) onSwitch;
  final void Function(int window) onFocus, onClose;
  final void Function(int window, int workspace) onMove;

  @override
  Widget build(BuildContext context) {
    final counts = [for (final w in workspaces) w.windows.length];
    final cap = minimapCap(counts, room);
    final next = nextWorkspace({for (final w in workspaces) if (w.windows.isNotEmpty) w.id}, workspaces.where((w) => w.active).map((w) => w.id).firstOrNull ?? 1);
    final row = Row(mainAxisSize: MainAxisSize.min, children: [
      for (final w in workspaces) ...[
        _target(
          key: ValueKey('ws-${w.id}'),
          accepts: (window) => !w.windows.any((x) => x.id == window),
          drop: (window) => onMove(window, w.id),
          tap: () => onSwitch(w.id),
          builder: (over) => _box(over, w.active, _icons(w, cap)),
        ),
        const SizedBox(width: minimapGap),
      ],
      _target(
        key: const ValueKey('ws-plus'),
        accepts: (_) => next != null,
        drop: (window) => onMove(window, next!),
        tap: () {
          if (next != null) onSwitch(next);
        },
        builder: (over) => _box(over, false, Opacity(opacity: over ? 1 : 0.65, child: LineIcon('plus', size: 14, color: style.ink)), width: minimapPlus),
      ),
    ]);
    return Listener(
      onPointerSignal: (e) {
        if (e is! PointerScrollEvent || workspaces.isEmpty) return;
        final at = workspaces.indexWhere((w) => w.active);
        final to = at + (e.scrollDelta.dy > 0 ? 1 : -1);
        if (to >= 0 && to < workspaces.length) onSwitch(workspaces[to].id);
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: room),
        // Only a screen too small for even the counted form scrolls.
        child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: row),
      ),
    );
  }

  Widget _icons(MapWorkspace w, int cap) {
    if (w.windows.isEmpty) return const SizedBox(width: minimapEmpty - minimapPad * 2);
    final number = weighted(650, size: 11, color: style.dim).copyWith(fontFeatures: tabularFigures);
    // Windows that are only counted still say that one of them is waiting.
    Widget count(String text, Iterable<MapWindow> hidden) {
      final waiting = hidden.where((x) => x.waiting).firstOrNull;
      return Waiting(
        waiting: waiting != null,
        name: waiting?.name ?? '',
        dot: 7,
        child: SizedBox(width: minimapMore, child: Text(text, textAlign: TextAlign.center, style: number)),
      );
    }

    if (cap == 0) return count('${w.windows.length}', w.windows);
    final shown = w.windows.take(cap).toList();
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (final (i, x) in shown.indexed) ...[
        if (i > 0) const SizedBox(width: minimapIconGap),
        _icon(x),
      ],
      if (w.windows.length > shown.length)
        Padding(
          padding: const EdgeInsets.only(left: minimapIconGap),
          child: count('+${w.windows.length - shown.length}', w.windows.skip(shown.length)),
        ),
    ]);
  }

  Widget _icon(MapWindow x) {
    // .app: box-shadow 0 2px 6px #0b102433.
    final tile = DecoratedBox(
      decoration: const BoxDecoration(
        borderRadius: BorderRadius.all(Radius.circular(minimapIcon * 0.29)),
        boxShadow: [BoxShadow(color: Color(0x330B1024), offset: Offset(0, 2), blurRadius: 5)],
      ),
      child: AppTile(path: x.icon, name: x.name, size: minimapIcon),
    );
    return Draggable<int>(
      key: ValueKey('win-${x.id}'),
      data: x.id,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Transform.translate(offset: const Offset(-12, -12), child: AppTile(path: x.icon, name: x.name, size: 24)),
      childWhenDragging: Opacity(opacity: 0.3, child: tile),
      child: GestureDetector(
        onTap: () => onFocus(x.id),
        onTertiaryTapUp: (_) => onClose(x.id),
        child: MouseRegion(cursor: SystemMouseCursors.click, child: Waiting(waiting: x.waiting, name: x.name, dot: 8, child: tile)),
      ),
    );
  }

  Widget _box(bool over, bool active, Widget child, {double? width}) => Container(
        height: 26,
        width: width,
        alignment: width == null ? null : Alignment.center,
        padding: width == null ? const EdgeInsets.symmetric(horizontal: minimapPad) : null,
        decoration: BoxDecoration(
          color: over ? style.accent.withValues(alpha: 0.35) : (active ? style.selected : Colors.transparent),
          borderRadius: BorderRadius.circular(10),
        ),
        foregroundDecoration: over ? BoxDecoration(border: Border.all(color: style.accent, width: 1.5), borderRadius: BorderRadius.circular(10)) : null,
        child: width == null ? Center(widthFactor: 1, child: child) : child,
      );

  Widget _target({
    required Key key,
    required bool Function(int) accepts,
    required void Function(int) drop,
    required VoidCallback tap,
    required Widget Function(bool over) builder,
  }) =>
      DragTarget<int>(
        key: key,
        onWillAcceptWithDetails: (d) => accepts(d.data),
        onAcceptWithDetails: (d) => drop(d.data),
        builder: (context, candidates, _) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: tap,
          child: MouseRegion(cursor: SystemMouseCursors.click, child: builder(candidates.isNotEmpty)),
        ),
      );
}
