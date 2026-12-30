// The "still-water" panel (the default): three pills, 38 high, 12 from the
// top and 14 from the sides. Left the Forge mark and the workspace minimap,
// the date and time in the middle, the system's state on the right. The
// glass under each is hearth-comp's.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';
import 'package:forge_widget_kit/forge_widget_kit.dart' show Ticking;

import '../services/dock_model.dart';
import '../services/access.dart';
import '../services/focus.dart';
import '../services/net_speed.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import '../widgets/spark.dart';
import 'focus.dart';
import 'in_use.dart';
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
    final rightRoom = leftRoom;
    return DefaultTextStyle(
      style: style.body,
      child: Stack(children: [
        Positioned(left: pillSide, top: pillTop, height: pillHeight, child: _left(s, style, leftRoom)),
        Positioned(left: 0, right: 0, top: pillTop, height: pillHeight, child: Center(child: _Centre(key: centreKey, style: style))),
        Positioned(right: pillSide, top: pillTop, height: pillHeight, child: _Right(key: rightKey, style: style, room: rightRoom)),
      ]),
    );
  }

  Widget _left(ShellState s, StillWater style, double room) {
    // 6 + the mark + the gap + 9.
    const around = 6 + 32 + 8 + 9;
    return Padding(
      key: leftKey,
      padding: const EdgeInsets.only(left: 6, right: 9),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        GestureDetector(
          key: const ValueKey('forge-mark'),
          behavior: HitTestBehavior.opaque,
          onTap: () => s.toggle(Popup.start),
          onSecondaryTap: () => s.toggle(Popup.shortcuts),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Semantics(
              button: true,
              label: 'Start menu',
              child: SizedBox(height: pillHeight, child: Center(widthFactor: 1, child: SparkMark(open: s.popup == Popup.start))),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Minimap(
          style: style,
          room: room - around,
          workspaces: mapWorkspaces(s.toplevels, s.activeWorkspace, (t) {
            final app = s.appFor(t);
            return (icon: windowIcon(t, app), name: windowName(t, app));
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

/// Live hardware stats (network speed, CPU, GPU, RAM), Wi-Fi, Bluetooth,
/// sound and battery, each only if the machine has it. Clicking stats opens
/// Quench; clicking the status icons opens quick settings; scrolling on
/// the speaker changes the volume.
class _Right extends StatelessWidget {
  const _Right({super.key, required this.style, required this.room});
  final StillWater style;
  final double room;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final sys = s.system;
    final showStats = sys != null && (s.config?.panel.showSystemStats ?? true) && room >= 380;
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
    // Something is using the camera, the screen…: the dot, and its words
    // where the bar has room to spare.
    final access = Access.instance;
    final label = access.inUse && room >= 700 ? access.pillText : null;
    final dot = !access.inUse
        ? null
        : Tooltip(
            message: inUseTip(),
            waitDuration: const Duration(milliseconds: 500),
            child: _Pressable(
              key: const ValueKey('in-use'),
              onTap: () => s.toggle(Popup.inUse),
              padding: const EdgeInsets.only(left: 14, right: 2),
              child: InUseDot(color: style.accent, label: label, labelStyle: style.strong),
            ),
          );
    // Focus: what is on and the time left, calmly; a click opens its page.
    final focus = sys?.focus;
    final compact = room < 520;
    final chip = focus == null
        ? null
        : Tooltip(
            message: [focusLine(focus), if (focus.untilMs != null) 'until ${clockWords(focus.untilMs!.toInt(), h24: s.config?.panel.clock24H ?? false)}'].join(', '),
            waitDuration: const Duration(milliseconds: 500),
            child: _Pressable(
              key: const ValueKey('focus-chip'),
              onTap: () {
                s.quickFocus = true;
                s.toggle(Popup.quickSettings);
              },
              padding: const EdgeInsets.only(left: 7, right: 2),
              child: FocusChip(f: focus, style: style, compact: compact),
            ),
          );
    // What the dot and the chip take is taken from the figures.
    final forStats = room - (dot == null ? 0 : (label == null ? 26 : 200)) - (chip == null ? 0 : (compact ? 90 : 190));
    final status = _Pressable(
      onTap: () => s.toggle(Popup.quickSettings),
      padding: EdgeInsets.only(left: showStats || access.inUse ? 12 : 16, right: 16),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (i, w) in items.indexed) ...[if (i > 0) const SizedBox(width: 13), w],
      ]),
    );
    // Too little room for the dot and the figures: the dot stays.
    if (!showStats || ((dot != null || chip != null) && forStats < 440)) {
      return dot == null && chip == null ? status : Row(mainAxisSize: MainAxisSize.min, children: [?chip, ?dot, status]);
    }
    return Row(mainAxisSize: MainAxisSize.min, children: [
      ?chip,
      ?dot,
      _HardwareStats(style: style, sys: sys, room: forStats, temps: s.config?.panel.showTemperature ?? true),
      Container(width: 1, height: 14, color: style.ink.withValues(alpha: 0.16)),
      status,
    ]);
  }
}

/// Compact network speed, CPU, optional GPU, and RAM readout inside the right
/// pill, each load with its temperature where [temps] and the sensor allow.
/// Clicking opens Quench.
class _HardwareStats extends StatelessWidget {
  const _HardwareStats({required this.style, required this.sys, required this.room, required this.temps});
  final StillWater style;
  final DaemonState sys;
  final double room;
  final bool temps;

  @override
  Widget build(BuildContext context) {
    final st = sys.system;
    final net = NetSpeed.instance.rate;
    final numStyle = style.body.copyWith(fontSize: 12.5, fontFeatures: tabularFigures);
    final dimColor = style.ink.withValues(alpha: 0.65);
    final cpu = st.cpuPercent.round();
    final ram = (st.memUsedMb / 1024).toStringAsFixed(1);
    final ramTotal = (st.memTotalMb / 1024).toStringAsFixed(1);
    final gpu = st.gpuPercent;
    // What gives way as the room shrinks, so the pill never reaches the
    // clock's: the upload figure, the GPU (load and temperature), then the
    // CPU temperature. The tooltip keeps all of them.
    final compact = room < (temps ? 555 : 520);
    final showUp = room >= (temps ? 650 : 590);
    String? degrees(double? t) => temps && t != null ? '${t.round()}°' : null;
    final cpuTemp = degrees(sys.thermal.cpuTemp);
    final gpuTemp = degrees(sys.thermal.gpuTemp);
    final showCpuTemp = cpuTemp != null && room >= 480;
    final showGpuTemp = gpuTemp != null && room >= 575;
    final parts = <Widget>[];
    if (net != null) {
      parts.add(Row(mainAxisSize: MainAxisSize.min, children: [
        LineIcon('arrow-down', size: 12, color: dimColor, stroke: 2),
        const SizedBox(width: 2),
        Text(panelRate(net.down), style: numStyle),
        if (showUp) ...[
          const SizedBox(width: 6),
          LineIcon('arrow-up', size: 12, color: dimColor, stroke: 2),
          const SizedBox(width: 2),
          Text(panelRate(net.up), style: numStyle),
        ],
      ]));
    }
    parts.add(Row(mainAxisSize: MainAxisSize.min, children: [
      LineIcon('cpu', size: 14, color: dimColor),
      const SizedBox(width: 4),
      Text('$cpu%', style: numStyle),
      if (showCpuTemp) ...[
        const SizedBox(width: 5),
        Text(cpuTemp, style: numStyle.copyWith(color: dimColor)),
      ],
    ]));
    if (gpu != null && !compact) {
      parts.add(Row(mainAxisSize: MainAxisSize.min, children: [
        LineIcon('gauge', size: 14, color: dimColor),
        const SizedBox(width: 4),
        Text('$gpu%', style: numStyle),
        if (showGpuTemp) ...[
          const SizedBox(width: 5),
          Text(gpuTemp, style: numStyle.copyWith(color: dimColor)),
        ],
      ]));
    }
    parts.add(Row(mainAxisSize: MainAxisSize.min, children: [
      CustomPaint(size: const Size(15, 11), painter: _RamIcon(dimColor)),
      const SizedBox(width: 4),
      Text('${ram}G', style: numStyle),
    ]));
    final tip = [
      ['CPU $cpu%', ?cpuTemp].join(' '),
      if (gpu != null) ['GPU $gpu%', ?gpuTemp].join(' '),
      'RAM $ram / $ramTotal GB',
      if (net != null) 'Net ↓ ${formatRate(net.down)} ↑ ${formatRate(net.up)}',
    ].join(' · ');
    return Tooltip(
      message: '$tip\nOpen Quench',
      waitDuration: const Duration(milliseconds: 500),
      child: _Pressable(
        onTap: () => ShellState.instance.runRole('thermal'),
        padding: const EdgeInsets.only(left: 14, right: 12),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (final (i, w) in parts.indexed) ...[if (i > 0) const SizedBox(width: 11), w],
        ]),
      ),
    );
  }
}

/// A minimal 15x11 RAM stick outline matching [_Battery]'s stroke weight.
class _RamIcon extends CustomPainter {
  _RamIcon(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..color = color;
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(0.75, 1.25, 13.5, 7), const Radius.circular(1.5)), p);
    final fill = Paint()..color = color;
    for (final x in const [3.5, 6.75, 10.0]) {
      canvas.drawRect(Rect.fromLTWH(x, 3.25, 1.6, 3), fill);
      canvas.drawRect(Rect.fromLTWH(x + 0.2, 8.6, 1.2, 1.6), fill);
    }
  }

  @override
  bool shouldRepaint(_RamIcon old) => old.color != color;
}

/// A whole pill as a button.
class _Pressable extends StatelessWidget {
  const _Pressable({super.key, required this.onTap, required this.padding, required this.child});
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
