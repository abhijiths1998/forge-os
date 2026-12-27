// The "still-water" panel (the default): three pills, 38 high, 12 from the
// top and 14 from the sides. Left the Forge mark and the workspace minimap,
// the date and time in the middle, the system's state on the right. The
// glass under each is forge-comp's.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart' show Ticking;

import '../services/shell_state.dart';
import '../widgets/common.dart';
import 'minimap.dart';

/// Pill height, distance from the top and sides, and the strip the bar
/// reserves (s.css .b1 .b2 .b3).
const pillHeight = 38.0, pillTop = 12.0, pillSide = 14.0, stillWaterBarHeight = 50.0;

class StillWaterBar extends StatelessWidget {
  const StillWaterBar({super.key, required this.leftKey, required this.centreKey, required this.rightKey});

  /// Where the three pills are, for the glass and the input region.
  final GlobalKey leftKey, centreKey, rightKey;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final style = StillWater.of(s.palette);
    final width = MediaQuery.sizeOf(context).width;
    // Half the screen, less half the clock's pill (at its widest) and the
    // gaps: what the left pill may take.
    final leftRoom = width / 2 - 120 - pillSide - 12;
    return DefaultTextStyle(
      style: style.body,
      child: Stack(children: [
        Positioned(left: pillSide, top: pillTop, height: pillHeight, child: _left(s, style, leftRoom)),
        Positioned(left: 0, right: 0, top: pillTop, height: pillHeight, child: Center(child: _Centre(key: centreKey, style: style))),
        Positioned(right: pillSide, top: pillTop, height: pillHeight, child: _Right(key: rightKey, style: style)),
      ]),
    );
  }

  Widget _left(ShellState s, StillWater style, double room) {
    // 13 + the mark + its margin + the gap + 9.
    const around = 13 + 17 + 4 + 7 + 9;
    return Padding(
      key: leftKey,
      padding: const EdgeInsets.only(left: 13, right: 9),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        GestureDetector(
          key: const ValueKey('forge-mark'),
          behavior: HitTestBehavior.opaque,
          onTap: () => s.toggle(Popup.launcher),
          onSecondaryTap: () => s.toggle(Popup.shortcuts),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: SizedBox(height: pillHeight, child: Center(widthFactor: 1, child: LineIcon('flame', color: style.accent, stroke: 2))),
          ),
        ),
        const SizedBox(width: 11),
        Minimap(
          style: style,
          room: room - around,
          workspaces: mapWorkspaces(s.toplevels, s.activeWorkspace, (t) {
            final app = s.appFor(t);
            return (icon: app?.iconPath ?? '', name: app?.name ?? (t.title.isEmpty ? t.appId : t.title));
          }),
          onSwitch: (w) => s.comp(Request.switchWorkspace(workspace: w)),
          onFocus: (id) => s.comp(Request.focusWindow(window: id)),
          onClose: (id) => s.comp(Request.closeWindow(window: id)),
          onMove: (id, w) => s.comp(Request.moveToWorkspace(window: id, workspace: w)),
        ),
      ]),
    );
  }
}

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Fri 25 Dec" and the time; a click opens the calendar in the middle.
class _Centre extends StatefulWidget {
  const _Centre({super.key, required this.style});
  final StillWater style;

  @override
  State<_Centre> createState() => _CentreState();
}

class _CentreState extends State<_Centre> with Ticking {
  @override
  bool get everySecond => ShellState.instance.config?.panel.clockSeconds ?? false;

  @override
  bool get paused => false;

  @override
  void initState() {
    super.initState();
    startTicking();
  }

  @override
  void didUpdateWidget(_Centre old) {
    super.didUpdateWidget(old);
    startTicking();
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final style = widget.style;
    final h24 = s.config?.panel.clock24H ?? false;
    final hour = h24 ? now.hour.toString().padLeft(2, '0') : '${now.hour % 12 == 0 ? 12 : now.hour % 12}';
    final ss = everySecond ? ':${now.second.toString().padLeft(2, '0')}' : '';
    final half = h24 ? '' : (now.hour < 12 ? ' AM' : ' PM');
    final unread = s.system?.notifications.length ?? 0;
    final text = style.body.copyWith(fontSize: 14.5);
    return _Pressable(
      onTap: () => s.toggle(Popup.calendar),
      // A pixel more below: the mockup sits the text that much higher.
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 2),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text('${_days[now.weekday - 1]} ${now.day} ${_months[now.month - 1]}', style: text),
        const SizedBox(width: 10),
        Text('$hour:${now.minute.toString().padLeft(2, '0')}$ss$half',
            style: weighted(650, size: 14.5, color: style.ink, height: 1.35)),
        if (unread > 0) ...[
          const SizedBox(width: 8),
          Container(width: 6, height: 6, decoration: BoxDecoration(color: style.accent, shape: BoxShape.circle)),
        ],
      ]),
    );
  }
}

/// Wi-Fi, Bluetooth, sound and battery, each only if the machine has it. A
/// click opens quick settings; scrolling on the speaker changes the volume.
class _Right extends StatelessWidget {
  const _Right({super.key, required this.style});
  final StillWater style;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final sys = s.system;
    Widget icon(String name, [double size = 17]) => LineIcon(name, size: size, color: style.ink);
    final items = <Widget>[];
    if (sys != null) {
      final n = sys.network;
      if (n.available || n.wired) {
        items.add(icon(n.wired
            ? 'cable'
            : !n.wifiEnabled
                ? 'wifi-off'
                : n.ssid == null
                    ? 'wifi-zero'
                    : n.signal > 66
                        ? 'wifi'
                        : n.signal > 33
                            ? 'wifi-high'
                            : 'wifi-low'));
      }
      if (sys.bluetooth.available) items.add(icon(sys.bluetooth.enabled ? 'bluetooth' : 'bluetooth-off', 16));
      final a = sys.audio;
      if (a.available) {
        items.add(Listener(
          key: const ValueKey('sound'),
          behavior: HitTestBehavior.opaque,
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) s.daemon(Request.changeVolume(delta: e.scrollDelta.dy > 0 ? -5 : 5));
          },
          child: icon(a.muted || a.volume == 0
              ? 'volume-x'
              : a.volume < 34
                  ? 'volume'
                  : a.volume < 67
                      ? 'volume-1'
                      : 'volume-2'),
        ));
      }
      if (sys.dnd) items.add(icon('bell-off', 16));
      if (s.keepAwake) items.add(icon('coffee', 16));
      final b = sys.battery;
      if (b.available) {
        items.add(Row(mainAxisSize: MainAxisSize.min, children: [
          CustomPaint(size: const Size(25, 12), painter: _Battery(b.percent, b.charging ? style.accent : style.ink, style.ink)),
          const SizedBox(width: 7),
          Text('${b.percent}%', style: style.body),
        ]));
      }
    }
    if (items.isEmpty) items.add(icon('layout-grid', 16));
    return _Pressable(
      onTap: () => s.toggle(Popup.quickSettings),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (i, w) in items.indexed) ...[if (i > 0) const SizedBox(width: 13), w],
      ]),
    );
  }
}

/// A whole pill as a button.
class _Pressable extends StatelessWidget {
  const _Pressable({required this.onTap, required this.padding, required this.child});
  final VoidCallback onTap;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Padding(padding: padding, child: Center(widthFactor: 1, child: child)),
        ),
      );
}

/// .bat: a 25x12 outline, radius 4.5, filled to the charge inside 1.5 of air.
class _Battery extends CustomPainter {
  _Battery(this.percent, this.fill, this.line);
  final int percent;
  final Color fill, line;

  @override
  void paint(Canvas canvas, Size size) {
    final outline = RRect.fromRectAndRadius((Offset.zero & size).deflate(0.75), const Radius.circular(3.75));
    canvas.drawRRect(
        outline,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = line);
    final inner = Rect.fromLTWH(3, 3, (size.width - 6) * (percent.clamp(0, 100) / 100), size.height - 6);
    canvas.drawRRect(RRect.fromRectAndRadius(inner, const Radius.circular(1.5)), Paint()..color = fill);
  }

  @override
  bool shouldRepaint(_Battery old) => old.percent != percent || old.fill != fill || old.line != line;
}
