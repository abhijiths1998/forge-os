// Quick settings: Wi-Fi, Bluetooth, sound, brightness, power profile, Forge
// Thermal profile, dark mode, do-not-disturb, tiling, media, and the live
// CPU/GPU/RAM readout. Everything comes from forge-daemon's state.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_ui/forge_ui.dart';

import '../services/shell_state.dart';
import '../widgets/common.dart';
import 'overlay.dart' show MediaCard;

class QuickSettings extends StatefulWidget {
  const QuickSettings({super.key});

  @override
  State<QuickSettings> createState() => _QuickSettingsState();
}

class _QuickSettingsState extends State<QuickSettings> {
  double? _volume;
  double? _brightness;
  bool _wifiList = false;

  @override
  Widget build(BuildContext context) {
    final s = ShellState.instance;
    final p = s.palette;
    final sys = s.system;
    if (sys == null) {
      return GlassPanel(palette: p, width: 380, child: Text('forge-daemon isn\'t running', style: TextStyle(color: p.dimText)));
    }
    final tiled = s.workspaces.where((w) => w.active).firstOrNull?.tiling ?? false;
    return GlassPanel(
      palette: p,
      width: 392,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              childAspectRatio: 3.0,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _Tile(
                  p: p,
                  icon: sys.network.wifiEnabled ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                  label: 'Wi-Fi',
                  detail: sys.network.wired ? 'Wired' : (sys.network.ssid ?? (sys.network.wifiEnabled ? 'Not connected' : 'Off')),
                  on: sys.network.wifiEnabled,
                  onTap: () => s.daemon(Request.setWifi(enabled: !sys.network.wifiEnabled)),
                  onMore: () => setState(() {
                    _wifiList = !_wifiList;
                    if (_wifiList) s.daemon(const Request.wifiScan());
                  }),
                ),
                _Tile(
                  p: p,
                  icon: Icons.bluetooth_rounded,
                  label: 'Bluetooth',
                  detail: !sys.bluetooth.enabled
                      ? 'Off'
                      : sys.bluetooth.devices.where((d) => d.connected).map((d) => d.name).firstOrNull ?? 'On',
                  on: sys.bluetooth.enabled,
                  onTap: sys.bluetooth.available ? () => s.daemon(Request.setBluetooth(enabled: !sys.bluetooth.enabled)) : null,
                ),
                _Tile(
                  p: p,
                  icon: Icons.dark_mode_rounded,
                  label: 'Dark mode',
                  detail: sys.dark ? 'On' : 'Off',
                  on: sys.dark,
                  onTap: () => s.daemon(Request.setDark(enabled: !sys.dark)),
                ),
                _Tile(
                  p: p,
                  icon: Icons.coffee_rounded,
                  label: 'Keep awake',
                  detail: s.keepAwake ? 'No lock or sleep' : 'Off',
                  on: s.keepAwake,
                  onTap: () => s.comp(Request.setKeepAwake(enabled: !s.keepAwake)),
                ),
                _Tile(
                  p: p,
                  icon: Icons.do_not_disturb_on_rounded,
                  label: 'Do not disturb',
                  detail: sys.dnd ? 'On' : 'Off',
                  on: sys.dnd,
                  onTap: () => s.daemon(Request.setDnd(enabled: !sys.dnd)),
                ),
                _Tile(
                  p: p,
                  icon: Icons.grid_view_rounded,
                  label: 'Tiling',
                  detail: tiled ? 'This workspace' : 'Floating',
                  on: tiled,
                  onTap: () => s.comp(const Request.toggleTiling()),
                ),
                _Tile(
                  p: p,
                  icon: Icons.wallpaper_rounded,
                  label: 'Wallpaper',
                  detail: _wallpaperName() ?? 'Next picture',
                  on: false,
                  onTap: () => s.daemon(const Request.wallpaperNext()),
                  onMore: () => s.run('forge-themes --page wallpapers'),
                ),
                _Tile(
                  p: p,
                  icon: Icons.palette_rounded,
                  label: 'Colour from wallpaper',
                  detail: p.theme.accentFromWallpaper ? 'On' : 'Off',
                  on: p.theme.accentFromWallpaper,
                  onTap: () {
                    final t = ForgeTheme.current() ?? p.theme;
                    t.copyWith(accentFromWallpaper: !t.accentFromWallpaper).writeTo(ForgeTheme.currentFile);
                  },
                ),
                _Tile(
                  p: p,
                  icon: Icons.screenshot_monitor_rounded,
                  label: 'Screenshot',
                  detail: 'Whole screen',
                  on: false,
                  onTap: () {
                    s.closePopup();
                    Future.delayed(const Duration(milliseconds: 250), () => s.comp(const Request.screenshot()));
                  },
                ),
              ],
            ),
            if (_wifiList) ...[const SizedBox(height: 8), _WifiList(sys: sys, p: p)],
            const SizedBox(height: 12),
            _Slider(
              p: p,
              icon: sys.audio.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              value: _volume ?? sys.audio.volume.toDouble().clamp(0, 100),
              onIcon: () => s.daemon(const Request.toggleMute()),
              onChanged: (v) => setState(() => _volume = v),
              onEnd: (v) {
                s.daemon(Request.setVolume(percent: v.round()));
                _volume = null;
              },
            ),
            if (sys.brightness.available)
              _Slider(
                p: p,
                icon: Icons.brightness_6_rounded,
                value: _brightness ?? sys.brightness.percent.toDouble().clamp(0, 100),
                onChanged: (v) => setState(() => _brightness = v),
                onEnd: (v) {
                  s.daemon(Request.setBrightness(percent: v.round().clamp(1, 100)));
                  _brightness = null;
                },
              ),
            if (sys.audio.sinks.length > 1)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(spacing: 6, children: [
                  for (final d in sys.audio.sinks)
                    ChoiceChip(
                      label: Text(d.label, style: const TextStyle(fontSize: 12)),
                      selected: d.default_,
                      onSelected: (_) => s.daemon(Request.setDefaultSink(name: d.name)),
                    ),
                ]),
              ),
            if (sys.power.available) ...[
              const SizedBox(height: 10),
              SectionLabel('Power profile', palette: p),
              const SizedBox(height: 6),
              Segmented<String>(
                palette: p,
                value: sys.power.active,
                options: {for (final x in sys.power.profiles) x: _nice(x)},
                onChanged: (v) => s.daemon(Request.setPowerProfile(profile: v)),
              ),
            ],
            if (sys.thermal.available) ...[
              const SizedBox(height: 10),
              Row(children: [
                SectionLabel('Forge Thermal', palette: p),
                const Spacer(),
                if (sys.thermal.heldByGame) Text('held by a game', style: TextStyle(color: p.dimText, fontSize: 12)),
              ]),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final x in sys.thermal.profiles)
                  ChoiceChip(
                    label: Text(_nice(x), style: const TextStyle(fontSize: 12)),
                    selected: x == sys.thermal.profile,
                    onSelected: (_) => s.daemon(Request.setThermalProfile(profile: x)),
                  ),
              ]),
            ],
            const SizedBox(height: 10),
            _SystemReadout(sys: sys, p: p),
            if (sys.media != null) ...[const SizedBox(height: 10), MediaCard(m: sys.media!, p: p)],
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: !sys.battery.available
                    ? const SizedBox()
                    : Text('Battery ${sys.battery.percent}%${sys.battery.charging ? ' · charging' : sys.battery.minutesLeft != null ? ' · ${sys.battery.minutesLeft! ~/ 60}h ${sys.battery.minutesLeft! % 60}m left' : ''}',
                    maxLines: 2, style: TextStyle(color: p.dimText, fontSize: 12)),
              ),
              IconButton(tooltip: 'Shortcut panel (Super+K)', onPressed: () => s.toggle(Popup.shortcuts), icon: const Icon(Icons.apps_rounded)),
              IconButton(tooltip: 'Forge Thermal', onPressed: () => s.runRole('thermal'), icon: const Icon(Icons.thermostat_rounded)),
              IconButton(tooltip: 'Settings', onPressed: () => s.runRole('settings'), icon: const Icon(Icons.settings_rounded)),
              IconButton(tooltip: 'Lock', onPressed: () => s.comp(const Request.lock()), icon: const Icon(Icons.lock_rounded)),
              IconButton(tooltip: 'Power', onPressed: () => s.toggle(Popup.power), icon: const Icon(Icons.power_settings_new_rounded)),
            ]),
          ],
        ),
      ),
    );
  }

  static String _nice(String x) => x.isEmpty ? x : x.replaceAll('-', ' ').replaceFirst(x[0], x[0].toUpperCase());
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

class _Tile extends StatelessWidget {
  const _Tile({required this.p, required this.icon, required this.label, required this.detail, required this.on, this.onTap, this.onMore});
  final ForgePalette p;
  final IconData icon;
  final String label;
  final String detail;
  final bool on;
  final VoidCallback? onTap;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: on ? p.accent.withValues(alpha: 0.85) : p.card,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(children: [
            Icon(icon, color: on ? p.onAccent : p.text),
            const SizedBox(width: 8),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: on ? p.onAccent : p.text)),
                Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: on ? p.onAccent.withValues(alpha: 0.8) : p.dimText)),
              ]),
            ),
            if (onMore != null)
              GestureDetector(onTap: onMore, child: Icon(Icons.chevron_right_rounded, color: on ? p.onAccent : p.text)),
          ]),
        ),
      ),
    );
  }
}

class _Slider extends StatelessWidget {
  const _Slider({required this.p, required this.icon, required this.value, required this.onChanged, required this.onEnd, this.onIcon});
  final ForgePalette p;
  final IconData icon;
  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onEnd;
  final VoidCallback? onIcon;

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      IconButton(onPressed: onIcon, icon: Icon(icon)),
      Expanded(child: Slider(value: value, min: 0, max: 100, onChanged: onChanged, onChangeEnd: onEnd)),
      SizedBox(width: 36, child: Text('${value.round()}%', style: TextStyle(color: p.dimText, fontSize: 12))),
    ]);
  }
}

class _WifiList extends StatelessWidget {
  const _WifiList({required this.sys, required this.p});
  final DaemonState sys;
  final ForgePalette p;

  Future<void> _connect(BuildContext context, WifiNetwork n) async {
    final s = ShellState.instance;
    String? password;
    if (n.secure && !n.known) {
      final ctl = TextEditingController();
      password = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(n.ssid),
          content: TextField(controller: ctl, obscureText: true, autofocus: true, decoration: const InputDecoration(labelText: 'Password'), onSubmitted: (v) => Navigator.pop(c, v)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('Connect')),
          ],
        ),
      );
      if (password == null) return;
    }
    await s.daemon(Request.wifiConnect(ssid: n.ssid, password: password));
  }

  @override
  Widget build(BuildContext context) {
    final nets = sys.network.networks;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 220),
      child: ListView(shrinkWrap: true, children: [
        if (sys.network.busy != null) LinearProgressIndicator(color: p.accent),
        for (final n in nets)
          HoverButton(
            selected: n.active,
            onTap: n.active ? null : () => _connect(context, n),
            child: Row(children: [
              Icon(n.signal > 66 ? Icons.wifi_rounded : n.signal > 33 ? Icons.wifi_2_bar_rounded : Icons.wifi_1_bar_rounded, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text(n.ssid, overflow: TextOverflow.ellipsis)),
              if (n.secure) Icon(Icons.lock_rounded, size: 14, color: p.dimText),
            ]),
          ),
      ]),
    );
  }
}

/// CPU, per-core, RAM, GPU and temperatures, at a glance.
class _SystemReadout extends StatelessWidget {
  const _SystemReadout({required this.sys, required this.p});
  final DaemonState sys;
  final ForgePalette p;

  @override
  Widget build(BuildContext context) {
    final st = sys.system;
    final th = sys.thermal;
    Widget bar(String label, double frac, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            SizedBox(width: 46, child: Text(label, style: TextStyle(fontSize: 12, color: p.dimText))),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(value: frac.clamp(0, 1), minHeight: 6, color: frac > 0.85 ? p.negative : p.accent, backgroundColor: p.text.withValues(alpha: 0.12)),
              ),
            ),
            SizedBox(width: 84, child: Text(value, textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: p.text))),
          ]),
        );
    return GestureDetector(
      onTap: () => ShellState.instance.runRole('monitor'),
      child: GlassCard(
        palette: p,
        padding: const EdgeInsets.all(10),
        child: Column(children: [
          bar('CPU', st.cpuPercent / 100, '${st.cpuPercent.round()}%${th.cpuTemp != null ? ' · ${th.cpuTemp!.round()}°' : ''}'),
          if (st.perCore.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 46, bottom: 2),
              child: Row(children: [
                for (final c in st.perCore)
                  Expanded(
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      height: 14,
                      alignment: Alignment.bottomCenter,
                      child: FractionallySizedBox(
                        heightFactor: (c / 100).clamp(0.05, 1.0),
                        child: Container(color: p.accent.withValues(alpha: 0.7)),
                      ),
                    ),
                  ),
              ]),
            ),
          bar('RAM', st.memTotalMb == 0 ? 0 : st.memUsedMb / st.memTotalMb, '${(st.memUsedMb / 1024).toStringAsFixed(1)} / ${(st.memTotalMb / 1024).toStringAsFixed(0)} G'),
          if (st.gpuPercent != null)
            bar('GPU', st.gpuPercent! / 100, '${st.gpuPercent}%${th.gpuTemp != null ? ' · ${th.gpuTemp!.round()}°' : ''}${st.gpuPowerW != null ? ' · ${st.gpuPowerW!.toStringAsFixed(0)}W' : ''}'),
          if (th.fansRpm.isNotEmpty)
            Align(alignment: Alignment.centerRight, child: Text('Fans ${th.fansRpm.join(' / ')} rpm', style: TextStyle(fontSize: 11, color: p.dimText))),
        ]),
      ),
    );
  }
}
