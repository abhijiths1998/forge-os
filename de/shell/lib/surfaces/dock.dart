// The dock: pinned apps, then the other running ones, centred 16 from the
// bottom on its own "forge-dock" surface (thin glass, radius 26). Click
// launches, focuses, cycles or minimises (services/dock_model.dart); middle
// click opens a new window; right click a small menu; drag to reorder.
// Windows minimise into their app's icon: the compositor is told where each
// one is.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_bridge/forge_bridge.dart' as ipc show Rect;
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';

import '../services/dock_model.dart';
import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';

/// .dock: padding 11 14 15, gap 12; 16 from the bottom edge.
const dockPadTop = 11.0, dockPadBottom = 15.0, dockPadSide = 14.0, dockGap = 12.0, dockBottom = 16.0;

/// The surface is the pill and its margin, plus room above for the lift and
/// the name label.
const dockHeadroom = 44.0;

double dockPillHeight(double icon) => icon + dockPadTop + dockPadBottom;

/// Where the pill and its icons go on a surface `size` big with `count` apps
/// and icons at most `want`: smaller ones when they wouldn't fit.
({Rect pill, double icon, List<Rect> icons}) dockGeometry(Size size, int count, double want) {
  var gap = dockGap;
  double fit(double gap) => (size.width - 32 - dockPadSide * 2 - (count - 1) * gap) / count;
  var icon = math.min(want, fit(gap));
  if (icon < 28) {
    gap = 6;
    icon = math.min(want, math.max(16.0, fit(gap)));
  }
  icon = icon.floorToDouble();
  final width = dockPadSide * 2 + count * icon + (count - 1) * gap;
  final pill = Rect.fromLTWH(((size.width - width) / 2).floorToDouble(), size.height - dockBottom - dockPillHeight(icon), width, dockPillHeight(icon));
  return (
    pill: pill,
    icon: icon,
    icons: [for (var i = 0; i < count; i++) Rect.fromLTWH(pill.left + dockPadSide + i * (icon + gap), pill.top + dockPadTop, icon, icon)],
  );
}

/// An icon `t` of the way through its give: wide and low, then up and tall,
/// then itself (the motion page's keyframes, eased out as a whole).
Matrix4 dockBump(double t) {
  if (t <= 0 || t >= 1) return Matrix4.identity();
  final p = Curves.easeOut.transform(t);
  // (at, lift, width, height)
  const keys = [(0.0, 0.0, 1.0, 1.0), (0.25, 0.0, 1.16, 0.88), (0.55, -7.0, 0.96, 1.05), (1.0, 0.0, 1.0, 1.0)];
  final i = keys.indexWhere((k) => k.$1 >= p).clamp(1, keys.length - 1);
  final a = keys[i - 1], b = keys[i];
  final f = (p - a.$1) / (b.$1 - a.$1);
  double mix(double from, double to) => from + (to - from) * f;
  return Matrix4.identity()
    ..translateByDouble(0, mix(a.$2, b.$2), 0, 1)
    ..scaleByDouble(mix(a.$3, b.$3), mix(a.$4, b.$4), 1, 1);
}

class DockSurface extends StatefulWidget {
  const DockSurface({super.key});

  @override
  State<DockSurface> createState() => _DockSurfaceState();
}

class _DockSurfaceState extends State<DockSurface> {
  static const _surfaces = MethodChannel('forge/surfaces');

  String? _hover;

  /// Autohide: shown while the pointer is on it (or on the edge).
  bool _revealed = false;
  Timer? _hide;
  String _sent = '', _targets = '';

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  void _enter() {
    _hide?.cancel();
    if (!_revealed) setState(() => _revealed = true);
  }

  void _leave() {
    _hide?.cancel();
    _hide = Timer(const Duration(milliseconds: 500), () {
      if (mounted) {
        setState(() {
          _revealed = false;
          _hover = null;
        });
      }
    });
  }

  void _surface(bool visible, double height, double exclusive, List<Rect> regions) {
    final list = [
      for (final r in regions) [r.left.round(), r.top.round(), r.width.round(), r.height.round()],
    ];
    final key = '$visible $height $exclusive $list';
    if (key == _sent) return;
    _sent = key;
    _surfaces.invokeMethod('dock', {'visible': visible, 'height': height.round(), 'exclusive': exclusive.round(), 'regions': list}).catchError((_) {});
  }

  void _sendTargets(List<DockEntry> entries, List<Rect> icons) {
    final targets = [
      for (final (i, e) in entries.indexed)
        for (final t in e.windows)
          DockTarget(window: t.id, rect: ipc.Rect(x: icons[i].left.round(), y: icons[i].top.round(), w: icons[i].width.round(), h: icons[i].height.round())),
    ];
    final key = '${[for (final t in targets) '${t.window}:${t.rect.x},${t.rect.y},${t.rect.w}']}';
    if (key == _targets) return;
    _targets = key;
    ShellState.instance.comp(Request.dockTargets(targets: targets));
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final cfg = s.config?.dock;
    final want = (cfg?.iconSize ?? 50).clamp(32, 72).toDouble();
    final autohide = cfg?.autohide ?? false;
    final entries = s.dockEntriesNow();
    final enabled = (cfg?.enabled ?? true) && !s.locked && entries.isNotEmpty;
    final height = want + dockPadTop + dockPadBottom + dockBottom + dockHeadroom;
    final size = MediaQuery.sizeOf(context);
    if (!enabled || size.width < 200) {
      // Asked for first; the icons follow once the surface has its size.
      WidgetsBinding.instance.addPostFrameCallback((_) => _surface(enabled, height, 0, const []));
      return const SizedBox.expand();
    }
    final g = dockGeometry(size, entries.length, want);
    final shown = !autohide || _revealed || s.popup == Popup.dockMenu;
    final style = StillWater.of(s.palette);

    final hovered = shown ? entries.indexWhere((e) => e.id == _hover) : -1;
    Rect? label;
    if (hovered >= 0 && s.popup != Popup.dockMenu) {
      final text = TextPainter(
        text: TextSpan(text: entries[hovered].name, style: _labelStyle(style)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: 260);
      final w = text.width.ceilToDouble() + 24;
      final x = (g.icons[hovered].center.dx - w / 2).clamp(4.0, size.width - w - 4);
      label = Rect.fromLTWH(x.floorToDouble(), g.pill.top - 8 - 28, w, 28);
      text.dispose();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _surface(
        true,
        height,
        autohide ? 0 : dockBottom + dockPillHeight(want),
        [
          if (shown) g.pill,
          ?label,
          // Autohidden: the screen's edge under the dock brings it up.
          if (autohide) Rect.fromLTWH(g.pill.left, size.height - 2, g.pill.width, 2),
        ],
      );
      _sendTargets(entries, g.icons);
    });

    return MouseRegion(
      onEnter: (_) => _enter(),
      onExit: (_) {
        if (autohide) _leave();
        if (_hover != null) setState(() => _hover = null);
      },
      child: Stack(children: [
        if (!shown) const SizedBox.expand(),
        if (shown)
          for (final (i, e) in entries.indexed)
            Positioned(
              key: ValueKey(e.id),
              left: g.icons[i].left,
              top: g.icons[i].top - 4,
              width: g.icon,
              // The icon, its lift above and the running dot below.
              height: g.icon + 4 + 10,
              child: _DockIcon(
                entry: e,
                size: g.icon,
                dot: style.ink,
                onHover: (on) {
                  if (on && _hover != e.id) setState(() => _hover = e.id);
                  if (!on && _hover == e.id) setState(() => _hover = null);
                },
                onTap: () => s.dockClicked(e),
                onNew: () => s.dockNewWindow(e),
                onMenu: () => s.openDockMenu(e, g.icons[i].center.dx, size.height - g.pill.top),
                onDropped: (moved) => s.dockReorder(moved, e.id),
              ),
            ),
        if (label != null)
          Positioned.fromRect(
            rect: label,
            child: IgnorePointer(
              child: Material(
                type: MaterialType.transparency,
                child: Center(child: Text(entries[hovered].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: _labelStyle(style))),
              ),
            ),
          ),
      ]),
    );
  }

  static TextStyle _labelStyle(StillWater style) => weighted(650, size: 12.5, color: style.ink);
}

class _DockIcon extends StatefulWidget {
  const _DockIcon({
    required this.entry,
    required this.size,
    required this.dot,
    required this.onHover,
    required this.onTap,
    required this.onNew,
    required this.onMenu,
    required this.onDropped,
  });
  final DockEntry entry;
  final double size;
  final Color dot;
  final void Function(bool) onHover;
  final VoidCallback onTap, onNew, onMenu;
  final void Function(String moved) onDropped;

  @override
  State<_DockIcon> createState() => _DockIconState();
}

class _DockIconState extends State<_DockIcon> with SingleTickerProviderStateMixin {
  bool _hover = false, _down = false;

  /// The give as a window lands (the motion page's bump).
  late final _bump = AnimationController(vsync: this);

  @override
  void initState() {
    super.initState();
    ShellState.instance.landed.addListener(_landed);
  }

  @override
  void dispose() {
    ShellState.instance.landed.removeListener(_landed);
    _bump.dispose();
    super.dispose();
  }

  void _landed() {
    final at = ShellState.instance.landed.value;
    if (at == null || !widget.entry.windows.any((w) => w.id == at.window)) return;
    _bump.duration = Duration(milliseconds: at.ms);
    _bump.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final size = widget.size;
    final tile = DecoratedBox(
      // .app: 0 2px 6px #0b102433.
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * AppTile.radius),
        boxShadow: const [BoxShadow(color: Color(0x330B1024), blurRadius: 6, offset: Offset(0, 2))],
      ),
      child: AppTile(path: e.icon, name: e.name, size: size),
    );
    final marked = Waiting(waiting: e.waiting, name: e.name, dot: 12, child: tile);
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => d.data != e.id,
      onAcceptWithDetails: (d) => widget.onDropped(d.data),
      builder: (context, over, _) => MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          setState(() => _hover = true);
          widget.onHover(true);
        },
        onExit: (_) {
          setState(() {
            _hover = false;
            _down = false;
          });
          widget.onHover(false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _down = true),
          onTapUp: (_) => setState(() => _down = false),
          onTapCancel: () => setState(() => _down = false),
          onTap: widget.onTap,
          onSecondaryTap: widget.onMenu,
          onTertiaryTapUp: (_) => widget.onNew(),
          child: Stack(clipBehavior: Clip.none, children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              left: 0,
              top: _hover || over.isNotEmpty ? 0 : 4,
              width: size,
              height: size,
              child: AnimatedScale(
                duration: const Duration(milliseconds: 90),
                scale: _down ? 0.97 : 1,
                child: AnimatedBuilder(
                  animation: _bump,
                  builder: (context, child) => Transform(
                    alignment: Alignment.center,
                    transform: dockBump(_bump.value),
                    child: child,
                  ),
                  child: Draggable<String>(
                    data: e.id,
                    axis: Axis.horizontal,
                    feedback: AppTile(path: e.icon, name: e.name, size: size),
                    childWhenDragging: Opacity(opacity: 0.3, child: tile),
                    child: marked,
                  ),
                ),
              ),
            ),
            if (e.windows.isNotEmpty)
              Positioned(
                left: size / 2 - 2.5,
                top: size + 8,
                width: 5,
                height: 5,
                child: DecoratedBox(decoration: BoxDecoration(color: widget.dot, shape: BoxShape.circle)),
              ),
          ]),
        ),
      ),
    );
  }
}

/// The dock's right-click menu, on the overlay above its icon.
class DockMenu extends StatelessWidget {
  const DockMenu({super.key, required this.menu});
  final DockMenuState menu;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final entry = s.dockEntriesNow().where((e) => e.id == menu.id).firstOrNull;
    if (entry == null) return const SizedBox();
    final width = MediaQuery.sizeOf(context).width;
    final style = StillWater.of(p);
    Widget item(String icon, String label, VoidCallback onTap) => Press(
          radius: 12,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          onTap: () {
            s.closePopup();
            onTap();
          },
          child: Row(children: [
            LineIcon(icon, size: 16, color: style.ink),
            const SizedBox(width: 10),
            Expanded(child: Text(label, style: style.body, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ]),
        );
    return Positioned(
      left: (menu.x - 100).clamp(8.0, math.max(8.0, width - 208)),
      bottom: menu.above + 10,
      child: GlassPanel(
        id: PaneId.dockMenu,
        palette: p,
        width: 200,
        radius: 18,
        origin: Alignment.bottomCenter,
        padding: const EdgeInsets.all(6),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            child: Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.small),
          ),
          if (entry.app != null) item('square-plus', 'New window', () => s.dockNewWindow(entry)),
          if (entry.app != null) item(entry.pinned ? 'pin-off' : 'pin', entry.pinned ? 'Unpin' : 'Pin to the dock', () => s.dockPin(entry.id, !entry.pinned)),
          if (entry.windows.isNotEmpty) item('x', entry.windows.length > 1 ? 'Close all ${entry.windows.length}' : 'Close', () => s.dockClose(entry)),
        ]),
      ),
    );
  }
}
