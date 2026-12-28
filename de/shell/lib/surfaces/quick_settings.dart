// Quick settings (s.css .cc): four tiles, brightness and sound, what's
// playing and the power profile. The Wi-Fi, Bluetooth and output lists and
// everything else (keep awake, tiling, wallpaper, thermal, stats, lock,
// power) open in the same panel. Everything comes from hearth-daemon's state.

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/focus.dart';
import '../services/panes.dart';
import '../services/shell_state.dart';
import '../widgets/common.dart';
import 'focus.dart';
import 'playing.dart';

const quickWidth = 384.0, quickRadius = 26.0;
const _pad = 18.0, _gap = 13.0;

/// What the panel shows.
enum QuickView { main, wifi, bluetooth, outputs, more, focus }

class QuickSettings extends StatefulWidget {
  const QuickSettings({super.key});

  @override
  State<QuickSettings> createState() => _QuickSettingsState();
}

class _QuickSettingsState extends State<QuickSettings> {
  QuickView _view = QuickView.main;
  double? _volume, _brightness;

  @override
  void initState() {
    super.initState();
    // Opened from the panel's Focus chip.
    final s = ShellState.instance;
    if (s.quickFocus) _view = QuickView.focus;
    s.quickFocus = false;
  }

  void _show(QuickView view) {
    final s = ShellState.instance;
    if (view == QuickView.wifi) s.daemon(const Request.wifiScan());
    setState(() => _view = view);
  }

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final style = StillWater.of(p);
    final sys = s.system;
    final screen = MediaQuery.sizeOf(context);
    return GlassPanel(
      id: PaneId.quickSettings,
      palette: p,
      width: quickWidth,
      padding: EdgeInsets.zero,
      radius: quickRadius,
      origin: const Alignment(0.7, -1),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: (screen.height - 74).clamp(200, double.infinity)),
        child: sys == null
            ? Padding(padding: const EdgeInsets.all(_pad), child: Text('hearth-daemon isn\'t running', style: style.small))
            : Stack(children: [
                SingleChildScrollView(
                  padding: const EdgeInsets.all(_pad),
                  child: switch (_view) {
                    QuickView.main => _main(context, sys, style),
                    QuickView.wifi => _sub('Wi-Fi', style, _WifiList(sys: sys, style: style), _toggle(style, sys.network.wifiEnabled, () => s.daemon(Request.setWifi(enabled: !sys.network.wifiEnabled)))),
                    QuickView.bluetooth => _sub('Bluetooth', style, _BluetoothList(sys: sys, style: style), _toggle(style, sys.bluetooth.enabled, () => s.daemon(Request.setBluetooth(enabled: !sys.bluetooth.enabled)))),
                    QuickView.outputs => _sub('Sound output', style, _Outputs(sys: sys, style: style), null),
                    QuickView.more => _sub('More', style, _More(sys: sys, style: style), null),
                    QuickView.focus => _sub('Focus', style, FocusView(style: style), null),
                  },
                ),
                // In the bottom margin: everything else.
                if (_view == QuickView.main)
                  Positioned(
                    bottom: 1,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Press(
                        key: const ValueKey('more'),
                        onTap: () => _show(QuickView.more),
                        radius: 8,
                        width: 48,
                        height: 16,
                        child: Center(child: LineIcon('chevron-down', size: 14, color: style.dim)),
                      ),
                    ),
                  ),
              ]),
      ),
    );
  }

  Widget _main(BuildContext context, DaemonState sys, StillWater style) {
    final s = ShellState.instance;
    final n = sys.network, b = sys.bluetooth;
    final tiles = <Widget>[
      if (n.available)
        _Tile(
          key: const ValueKey('tile-wifi'),
          style: style,
          icon: n.wifiEnabled ? 'wifi' : 'wifi-off',
          label: 'Wi-Fi',
          detail: n.wired ? 'Wired' : (n.ssid ?? (n.wifiEnabled ? 'Not connected' : 'Off')),
          on: n.wifiEnabled,
          onIcon: () => s.daemon(Request.setWifi(enabled: !n.wifiEnabled)),
          onTap: () => _show(QuickView.wifi),
        ),
      if (b.available)
        _Tile(
          key: const ValueKey('tile-bluetooth'),
          style: style,
          icon: b.enabled ? 'bluetooth' : 'bluetooth-off',
          label: 'Bluetooth',
          detail: !b.enabled ? 'Off' : b.devices.where((d) => d.connected).map((d) => d.name).firstOrNull ?? 'On',
          on: b.enabled,
          onIcon: () => s.daemon(Request.setBluetooth(enabled: !b.enabled)),
          onTap: () => _show(QuickView.bluetooth),
        ),
      _Tile(
        key: const ValueKey('tile-dark'),
        style: style,
        icon: 'moon',
        label: 'Dark mode',
        detail: sys.dark ? 'On' : 'Off',
        on: sys.dark,
        onTap: () => s.daemon(Request.setDark(enabled: !sys.dark)),
      ),
      _Tile(
        key: const ValueKey('tile-quiet'),
        style: style,
        icon: 'bell-off',
        label: 'Quiet',
        detail: sys.dnd ? 'On' : 'Off',
        on: sys.dnd,
        onTap: () => s.daemon(Request.setDnd(enabled: !sys.dnd)),
      ),
    ];
    final f = sys.focus;
    void focus() => _show(QuickView.focus);
    final sections = <Widget>[
      Wrap(spacing: 10, runSpacing: 10, children: tiles),
      Reachable(
        style: style,
        onTap: focus,
        radius: 18,
        child: _Tile(
          key: const ValueKey('tile-focus'),
          style: style,
          icon: f?.onBreak ?? false ? 'coffee' : 'focus',
          label: 'Focus',
          detail: f == null ? 'Off' : focusLine(f),
          on: f != null,
          onIcon: () => s.daemon(Request.setFocus(enabled: f == null, profile: '')),
          onTap: focus,
          wide: true,
        ),
      ),
      if (sys.brightness.available)
        QuickSlider(
          key: const ValueKey('brightness'),
          icon: 'sun',
          value: _brightness ?? sys.brightness.percent.toDouble(),
          style: style,
          onChanged: (v) => setState(() => _brightness = v),
          onEnd: (v) {
            s.daemon(Request.setBrightness(percent: v.round().clamp(1, 100)));
            _brightness = null;
          },
        ),
      if (sys.audio.available)
        QuickSlider(
          key: const ValueKey('volume'),
          icon: sys.audio.muted || sys.audio.volume == 0 ? 'volume-x' : (sys.audio.volume < 34 ? 'volume' : (sys.audio.volume < 67 ? 'volume-1' : 'volume-2')),
          value: _volume ?? sys.audio.volume.toDouble(),
          style: style,
          onIcon: () => s.daemon(const Request.toggleMute()),
          onMore: sys.audio.sinks.length > 1 ? () => _show(QuickView.outputs) : null,
          onChanged: (v) => setState(() => _volume = v),
          onEnd: (v) {
            s.daemon(Request.setVolume(percent: v.round()));
            _volume = null;
          },
        ),
      if (sys.media != null)
        Container(
          height: 82,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(20)),
          child: PlayingRow(m: sys.media!, style: style),
        ),
      if (sys.power.available && sys.power.profiles.length > 1)
        Segments(
          style: style,
          value: sys.power.active,
          options: {for (final x in sys.power.profiles) x: powerName(x)},
          onChanged: (v) => s.daemon(Request.setPowerProfile(profile: v)),
        ),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      for (final (i, w) in sections.indexed) Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : _gap), child: w),
    ]);
  }

  Widget _sub(String title, StillWater style, Widget child, Widget? trailing) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Press(
            key: const ValueKey('back'),
            onTap: () => _show(QuickView.main),
            radius: 16,
            width: 32,
            height: 32,
            child: Center(child: LineIcon('chevron-left', size: 18, color: style.ink)),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: style.strong.copyWith(fontSize: 15.5))),
          ?trailing,
        ]),
        const SizedBox(height: 10),
        child,
      ]);

  Widget _toggle(StillWater style, bool on, VoidCallback tap) => Press(
        onTap: tap,
        fill: on ? style.accent : style.selected,
        hover: on ? style.accent.withValues(alpha: 0.9) : style.selected,
        radius: 14,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        child: Text(on ? 'On' : 'Off', style: style.small.copyWith(color: on ? style.onAccent : style.ink)),
      );
}

/// A power profile in the design's words.
String powerName(String x) => switch (x) {
      'power-saver' => 'Quiet',
      'balanced' => 'Balanced',
      'performance' => 'Fast',
      _ => niceName(x),
    };

String niceName(String x) => x.isEmpty ? x : x.replaceAll('-', ' ').replaceFirst(x[0], x[0].toUpperCase());

/// A tile (.tile): a round button that switches, and what it is. With
/// `onIcon` the button switches and the rest opens the list.
class _Tile extends StatelessWidget {
  const _Tile({super.key, required this.style, required this.icon, required this.label, required this.detail, required this.on, required this.onTap, this.onIcon, this.wide = false});

  /// The whole width.
  final bool wide;
  final StillWater style;
  final String icon, label, detail;
  final bool on;
  final VoidCallback onTap;
  final VoidCallback? onIcon;

  @override
  Widget build(BuildContext context) {
    final circle = Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: on ? style.accent : style.selected, shape: BoxShape.circle),
      child: LineIcon(icon, size: 17, color: on ? style.onAccent : style.ink),
    );
    return Press(
      onTap: onTap,
      fill: style.fill,
      radius: 18,
      width: wide ? double.infinity : (quickWidth - 2 * _pad - 10) / 2,
      height: 60,
      padding: const EdgeInsets.all(12),
      child: Row(children: [
        if (onIcon == null)
          circle
        else
          GestureDetector(key: ValueKey('switch-$label'), onTap: onIcon, child: MouseRegion(cursor: SystemMouseCursors.click, child: circle)),
        const SizedBox(width: 11),
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.strong.copyWith(height: 1.3)),
            Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.small.copyWith(height: 1.3)),
          ]),
        ),
      ]),
    );
  }
}

/// A 44 px slider (.sl): a white bar as long as the value, the icon on it.
class QuickSlider extends StatelessWidget {
  const QuickSlider({super.key, required this.icon, required this.value, required this.style, required this.onChanged, required this.onEnd, this.onIcon, this.onMore});
  final String icon;
  final double value;
  final StillWater style;
  final ValueChanged<double> onChanged, onEnd;

  /// The icon is a button (mute).
  final VoidCallback? onIcon;

  /// A list to open from the far end (outputs).
  final VoidCallback? onMore;

  static const _ink = Color(0xFF232A42);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth;
      final v = value.clamp(0.0, 100.0);
      // Never shorter than the round end the icon sits on.
      final filled = (width * v / 100).clamp(44.0, width);
      double at(double x) => (x / width * 100).clamp(0.0, 100.0);
      return Listener(
        onPointerSignal: (e) {
          if (e is PointerScrollEvent) onEnd((v - e.scrollDelta.dy.sign * 5).clamp(0.0, 100.0));
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => onEnd(at(d.localPosition.dx)),
          onHorizontalDragStart: (d) => onChanged(at(d.localPosition.dx)),
          onHorizontalDragUpdate: (d) => onChanged(at(d.localPosition.dx)),
          onHorizontalDragEnd: (_) => onEnd(value),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: SizedBox(
                height: 44,
                child: Stack(children: [
                  Positioned.fill(child: ColoredBox(color: style.fill)),
                  Positioned(
                    key: const ValueKey('filled'),
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: filled,
                    child: DecoratedBox(decoration: BoxDecoration(color: const Color(0xF0FFFFFF), borderRadius: BorderRadius.circular(22))),
                  ),
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 46,
                    child: onIcon == null
                        ? Center(child: LineIcon(icon, size: 17, color: _ink))
                        : GestureDetector(
                            key: const ValueKey('slider-icon'),
                            behavior: HitTestBehavior.opaque,
                            onTap: onIcon,
                            child: Center(child: LineIcon(icon, size: 17, color: _ink)),
                          ),
                  ),
                  if (onMore != null)
                    Positioned(
                      right: 4,
                      top: 6,
                      width: 32,
                      height: 32,
                      child: GestureDetector(
                        key: const ValueKey('slider-more'),
                        behavior: HitTestBehavior.opaque,
                        onTap: onMore,
                        child: Center(child: LineIcon('chevron-right', size: 16, color: filled > width - 30 ? _ink : style.ink)),
                      ),
                    ),
                ]),
              ),
            ),
          ),
        ),
      );
    });
  }
}

/// A row of choices (.pw).
class Segments extends StatelessWidget {
  const Segments({super.key, required this.style, required this.value, required this.options, required this.onChanged});
  final StillWater style;
  final String value;
  final Map<String, String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(16)),
      child: Row(children: [
        for (final e in options.entries)
          Expanded(
            child: Press(
              onTap: () => onChanged(e.key),
              fill: e.key == value ? style.selected : Colors.transparent,
              radius: 12,
              height: 35,
              child: Center(
                child: Text(e.value, maxLines: 1, style: e.key == value ? style.strong : style.body.copyWith(color: style.dim)),
              ),
            ),
          ),
      ]),
    );
  }
}

/// A line of a list: an icon, a name, something on the right.
class _Line extends StatelessWidget {
  const _Line({required this.style, required this.icon, required this.title, this.detail, this.on = false, this.onTap, this.trailing});
  final StillWater style;
  final String icon, title;
  final String? detail;
  final bool on;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Press(
      onTap: onTap,
      fill: on ? style.selected : Colors.transparent,
      radius: 16,
      // One height, with or without a second line, so lists stay even.
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        // The tiles' round button: lit for what is on.
        Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: on ? style.accent : style.fill, shape: BoxShape.circle),
          child: LineIcon(icon, size: 17, color: on ? style.onAccent : style.ink),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.body.copyWith(height: 1.3)),
            if (detail != null) Text(detail!, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.small.copyWith(height: 1.3)),
          ]),
        ),
        ?trailing,
        const SizedBox(width: 6),
      ]),
    );
  }
}

class _WifiList extends StatefulWidget {
  const _WifiList({required this.sys, required this.style});
  final DaemonState sys;
  final StillWater style;

  @override
  State<_WifiList> createState() => _WifiListState();
}

class _WifiListState extends State<_WifiList> {
  /// The network whose password is being typed, under its row.
  String? _asking;
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _connect(String ssid, String? password) {
    ShellState.instance.daemon(Request.wifiConnect(ssid: ssid, password: password));
    setState(() => _asking = null);
    _password.clear();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    final net = widget.sys.network;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (net.busy != null) Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 8), child: Text('${niceName(net.busy!)}…', style: style.small)),
      if (net.networks.isEmpty && net.busy == null)
        Padding(padding: const EdgeInsets.all(12), child: Text(net.wifiEnabled ? 'No networks found' : 'Wi-Fi is off', style: style.small)),
      for (final n in net.networks.take(12)) ...[
        _Line(
          style: style,
          icon: n.signal > 66 ? 'wifi' : (n.signal > 33 ? 'wifi-high' : 'wifi-low'),
          title: n.ssid,
          detail: n.active ? 'Connected' : (n.known ? 'Saved' : null),
          on: n.active,
          onTap: n.active
              ? null
              : () {
                  if (n.secure && !n.known) {
                    _password.clear();
                    setState(() => _asking = _asking == n.ssid ? null : n.ssid);
                  } else {
                    _connect(n.ssid, null);
                  }
                },
          trailing: n.secure ? LineIcon('lock', size: 13, color: style.dim) : null,
        ),
        if (_asking == n.ssid)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 0, 8),
            child: Row(children: [
              Expanded(
                child: Container(
                  height: 40,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(color: style.fill, borderRadius: BorderRadius.circular(14)),
                  child: TextField(
                    controller: _password,
                    obscureText: true,
                    autofocus: true,
                    style: style.body,
                    cursorColor: style.accent,
                    decoration: bareField.copyWith(hintText: 'Password', hintStyle: style.body.copyWith(color: style.dim)),
                    onSubmitted: (v) => _connect(n.ssid, v),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Press(
                onTap: () => _connect(n.ssid, _password.text),
                fill: style.accent,
                hover: style.accent.withValues(alpha: 0.9),
                radius: 14,
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Center(widthFactor: 1, child: Text('Connect', style: style.strong.copyWith(color: style.onAccent))),
              ),
            ]),
          ),
      ],
    ]);
  }
}

class _BluetoothList extends StatelessWidget {
  const _BluetoothList({required this.sys, required this.style});
  final DaemonState sys;
  final StillWater style;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final b = sys.bluetooth;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (b.devices.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(b.enabled ? 'No devices yet' : 'Bluetooth is off', style: style.small)),
      for (final d in b.devices.take(12))
        _Line(
          style: style,
          icon: d.icon.startsWith('audio') ? 'headphones' : 'bluetooth',
          title: d.name,
          detail: d.connected ? (d.battery != null ? 'Connected, ${d.battery}%' : 'Connected') : (d.paired ? 'Paired' : 'Pair'),
          on: d.connected,
          onTap: () => s.daemon(d.paired ? Request.bluetoothConnect(address: d.address, connect: !d.connected) : Request.bluetoothPair(address: d.address)),
        ),
      if (b.enabled)
        _Line(
          style: style,
          icon: 'search',
          title: b.scanning ? 'Looking for devices…' : 'Look for new devices',
          onTap: () => s.daemon(Request.bluetoothScan(enabled: !b.scanning)),
        ),
    ]);
  }
}

class _Outputs extends StatelessWidget {
  const _Outputs({required this.sys, required this.style});
  final DaemonState sys;
  final StillWater style;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final d in sys.audio.sinks)
        _Line(
          style: style,
          icon: d.kind == 'headphones' || d.kind == 'bluetooth' ? 'headphones' : (d.kind == 'hdmi' ? 'monitor' : 'volume-2'),
          title: d.label,
          on: d.default_,
          onTap: () => s.daemon(Request.setDefaultSink(name: d.name)),
          trailing: d.default_ ? LineIcon('check', size: 15, color: style.ink) : null,
        ),
    ]);
  }
}

/// What the design keeps out of the first view.
class _More extends StatelessWidget {
  const _More({required this.sys, required this.style});
  final DaemonState sys;
  final StillWater style;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final tiled = s.workspaces.where((w) => w.active).firstOrNull?.tiling ?? false;
    final bat = sys.battery;
    final wallpaper = _wallpaperName();
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Line(style: style, icon: 'coffee', title: 'Keep awake', detail: s.keepAwake ? 'No lock or sleep' : null, on: s.keepAwake, onTap: () => s.comp(Request.setKeepAwake(enabled: !s.keepAwake))),
      _Line(style: style, icon: 'layout-grid', title: 'Tiling on this workspace', on: tiled, onTap: () => s.comp(const Request.toggleTiling())),
      _Line(
        style: style,
        icon: 'image',
        title: 'Next wallpaper',
        detail: wallpaper,
        onTap: () => s.daemon(const Request.wallpaperNext()),
        trailing: GestureDetector(
          key: const ValueKey('wallpapers'),
          onTap: () => s.run('patina --page wallpapers'),
          child: Padding(padding: const EdgeInsets.all(4), child: LineIcon('chevron-right', size: 16, color: style.ink)),
        ),
      ),
      _Line(
        style: style,
        icon: 'palette',
        title: 'Colour from wallpaper',
        on: p.theme.accentFromWallpaper,
        onTap: () {
          final t = ForgeTheme.current() ?? p.theme;
          t.copyWith(accentFromWallpaper: !t.accentFromWallpaper).writeTo(ForgeTheme.currentFile);
        },
      ),
      _Line(
        style: style,
        icon: 'camera',
        title: 'Screenshot',
        onTap: () {
          s.closePopup();
          Future.delayed(const Duration(milliseconds: 300), () => s.comp(const Request.screenshot()));
        },
      ),
      _Line(style: style, icon: 'bell', title: 'Notifications', detail: 'Super+N', onTap: () => s.toggle(Popup.notifications)),
      _Line(style: style, icon: 'keyboard', title: 'Shortcut panel', detail: 'Super+K', onTap: () => s.toggle(Popup.shortcuts)),
      _Line(style: style, icon: 'settings', title: 'Settings', onTap: () => s.runRole('settings')),
      _Line(style: style, icon: 'lock', title: 'Lock', onTap: () => s.comp(const Request.lock())),
      _Line(style: style, icon: 'power', title: 'Power', onTap: () => s.toggle(Popup.power)),
      if (sys.thermal.available) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
          child: Row(children: [
            Expanded(
              child: GestureDetector(onTap: () => s.runRole('thermal'), child: Text('Quench', style: style.strong)),
            ),
            if (sys.thermal.heldByGame) Text('held by a game', style: style.small),
          ]),
        ),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final x in sys.thermal.profiles)
            Press(
              onTap: () => s.daemon(Request.setThermalProfile(profile: x)),
              fill: x == sys.thermal.profile ? style.selected : style.fill,
              radius: 12,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text(niceName(x), style: x == sys.thermal.profile ? style.strong : style.body),
            ),
        ]),
      ],
      const SizedBox(height: 12),
      _Readout(sys: sys, style: style),
      if (bat.available)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: Text(
            'Battery ${bat.percent}%${bat.charging ? ', charging' : bat.minutesLeft != null ? ', ${bat.minutesLeft! ~/ 60}h ${bat.minutesLeft! % 60}m left' : ''}',
            style: style.small,
          ),
        ),
    ]);
  }
}

/// The current wallpaper's file name (the engine's state file).
String? _wallpaperName() {
  final home = Platform.environment['HOME'] ?? '';
  final state = Platform.environment['XDG_STATE_HOME'] ?? '$home/.local/state';
  try {
    final path = File('$state/forge/wallpaper').readAsStringSync().trim();
    final name = path.split('/').last;
    return name.isEmpty ? null : name.replaceFirst(RegExp(r'\.[^.]+$'), '');
  } catch (_) {
    return null;
  }
}

/// CPU, per-core, RAM, GPU and temperatures, at a glance.
class _Readout extends StatelessWidget {
  const _Readout({required this.sys, required this.style});
  final DaemonState sys;
  final StillWater style;

  @override
  Widget build(BuildContext context) {
    final st = sys.system;
    final th = sys.thermal;
    final negative = ShellState.instance.palette.negative;
    final number = style.small.copyWith(color: style.ink, fontFeatures: tabularFigures);
    Widget bar(String label, double frac, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            SizedBox(width: 38, child: Text(label, style: style.small)),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(value: frac.clamp(0, 1), minHeight: 5, color: frac > 0.85 ? negative : style.accent, backgroundColor: style.selected),
              ),
            ),
            SizedBox(width: 112, child: Text(value, textAlign: TextAlign.right, style: number)),
          ]),
        );
    return Press(
      onTap: () => ShellState.instance.runRole('monitor'),
      fill: style.fill,
      radius: 16,
      padding: const EdgeInsets.all(12),
      child: Column(children: [
        bar('CPU', st.cpuPercent / 100, '${st.cpuPercent.round()}%${th.cpuTemp != null ? ' · ${th.cpuTemp!.round()}°' : ''}'),
        if (st.perCore.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 38, right: 112, bottom: 2),
            child: Row(children: [
              for (final c in st.perCore)
                Expanded(
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 1),
                    height: 14,
                    alignment: Alignment.bottomCenter,
                    child: FractionallySizedBox(widthFactor: 1, heightFactor: (c / 100).clamp(0.08, 1.0), child: DecoratedBox(decoration: BoxDecoration(color: style.accent, borderRadius: BorderRadius.circular(2)))),
                  ),
                ),
            ]),
          ),
        bar('RAM', st.memTotalMb == 0 ? 0 : st.memUsedMb / st.memTotalMb, '${(st.memUsedMb / 1024).toStringAsFixed(1)} / ${(st.memTotalMb / 1024).toStringAsFixed(0)} G'),
        if (st.gpuPercent != null)
          bar('GPU', st.gpuPercent! / 100, '${st.gpuPercent}%${th.gpuTemp != null ? ' · ${th.gpuTemp!.round()}°' : ''}${st.gpuPowerW != null ? ' · ${st.gpuPowerW!.toStringAsFixed(0)}W' : ''}'),
        if (th.fansRpm.isNotEmpty) Align(alignment: Alignment.centerRight, child: Text('Fans ${th.fansRpm.join(' / ')} rpm', style: style.small)),
      ]),
    );
  }
}
