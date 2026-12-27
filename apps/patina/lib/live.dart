// The Live page: a moving wallpaper (forge-livewall): one of Forge's shaders
// or a looping video, how many frames a second, when it pauses, and what it
// costs right now (its CPU, and its GPU share when nvidia-smi can say).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'engine.dart';

class LivePage extends StatefulWidget {
  const LivePage({super.key, required this.palette});

  final ForgePalette palette;

  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  String _now = 'off';
  Map<String, String> _settings = {};
  List<String> _shaders = [];
  String _status = '';
  String _cost = '';
  Timer? _costTimer;
  (int, int)? _lastTicks; // pid, cpu ticks
  final _video = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
    _costTimer = Timer.periodic(const Duration(seconds: 2), (_) => _measure());
  }

  @override
  void dispose() {
    _costTimer?.cancel();
    _video.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final (now, settings, shaders) = await Engine.live();
    if (mounted) setState(() => (_now = now, _settings = settings, _shaders = shaders));
  }

  /// forge-livewall's CPU (from /proc) and GPU (nvidia-smi pmon) use.
  Future<void> _measure() async {
    int? pid;
    for (final d in Directory('/proc').listSync().whereType<Directory>()) {
      final n = int.tryParse(d.path.split('/').last);
      if (n == null) continue;
      try {
        if (File('${d.path}/comm').readAsStringSync().trim() == 'forge-livewall') {
          pid = n;
          break;
        }
      } catch (_) {}
    }
    if (pid == null) {
      if (mounted) setState(() => _cost = _now == 'off' ? '' : 'Not running');
      return;
    }
    final stat = File('/proc/$pid/stat').readAsStringSync().split(') ').last.split(' ');
    final ticks = int.parse(stat[11]) + int.parse(stat[12]);
    var cpu = '';
    if (_lastTicks != null && _lastTicks!.$1 == pid) {
      cpu = 'CPU ${((ticks - _lastTicks!.$2) / 2).toStringAsFixed(1)}%'; // 100 ticks/s over 2 s
    }
    _lastTicks = (pid, ticks);
    var gpu = '';
    try {
      final r = await Process.run('nvidia-smi', ['pmon', '-c', '1', '-s', 'u']);
      final line = (r.stdout as String).split('\n').where((l) => l.trim().split(RegExp(r'\s+')).elementAtOrNull(1) == '$pid').firstOrNull;
      final sm = line?.trim().split(RegExp(r'\s+')).elementAtOrNull(3);
      if (sm != null) gpu = ' · GPU ${sm == '-' ? '0' : sm}%';
    } catch (_) {}
    if (mounted) setState(() => _cost = '$cpu$gpu');
  }

  Future<void> _set(String source) async {
    setState(() => _status = source == 'off' ? 'Turning it off…' : 'Starting $source…');
    final err = await Engine.setLive(source);
    if (!mounted) return;
    setState(() => _status = err ?? (source == 'off' ? 'Off: your still wallpaper is back' : 'On'));
    _load();
  }

  Future<void> _setting(String k, String v) async {
    setState(() => _settings = {..._settings, k: v});
    await Engine.liveSettings({k: v});
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    Widget row(String label, Widget control, {String? hint}) => Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label, style: TextStyle(color: p.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                if (hint != null) Text(hint, style: TextStyle(color: p.dimText, fontSize: 12)),
              ]),
            ),
            control,
          ]),
        );
    Switch toggle(String k) => Switch(value: _settings[k] == 'on', onChanged: (v) => _setting(k, v ? 'on' : 'off'));
    return ListView(padding: const EdgeInsets.fromLTRB(4, 22, 4, 28), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
        child: Text('Live wallpaper', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: p.text)),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
        child: Text(
            _now == 'off'
                ? 'Off. A moving picture behind your windows; its colours come from a still frame of it.'
                : 'Now: $_now${_cost.isEmpty ? '' : ' · $_cost'}',
            style: TextStyle(fontSize: 13, color: p.dimText)),
      ),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: SectionLabel('Shaders', palette: p)),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in _shaders) ChoiceChip(label: Text(s), selected: s == _now, onSelected: (_) => _set(s)),
          if (_now != 'off') ActionChip(label: const Text('Off'), avatar: const Icon(Icons.stop_rounded, size: 16), onPressed: () => _set('off')),
        ]),
      ),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: SectionLabel('A video', palette: p)),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: _video,
              style: TextStyle(color: p.text),
              decoration: const InputDecoration(isDense: true, hintText: '/path/to/video.mp4 (needs mpv)'),
              onSubmitted: (v) => _set(v.trim()),
            ),
          ),
          const SizedBox(width: 8),
          PillButton(palette: p, label: 'Play', icon: Icons.play_arrow_rounded, onTap: () => _set(_video.text.trim())),
        ]),
      ),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: SectionLabel('Cost', palette: p)),
      row(
        'Frames a second',
        Segmented<String>(
          palette: p,
          options: const {'15': '15', '30': '30', '60': '60'},
          value: const {'15', '30', '60'}.contains(_settings['fps']) ? _settings['fps']! : '30',
          onChanged: (v) => _setting('fps', v),
        ),
        hint: '30 looks smooth for slow pictures; 60 costs twice as much',
      ),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 24), child: SectionLabel('Pause it when', palette: p)),
      row('A window is full screen', toggle('fullscreen')),
      row('A game is running', toggle('games')),
      row('On battery or below ${_settings['battery_below'] ?? '20'}%', toggle('battery')),
      row('The power profile is power saver', toggle('low_power')),
      if (_status.isNotEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(_status, style: TextStyle(color: p.dimText))),
    ]);
  }
}
