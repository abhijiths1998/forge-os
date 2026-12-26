// The focus timer: work, then a break, with a notification at each end.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import '../focus.dart';
import '../kit.dart';
import '../parts.dart';

final focusKind = WidgetKind(
  id: 'focus',
  name: 'Focus timer',
  description: 'Work and break, with a note when each ends',
  icon: Icons.timer_outlined,
  group: 'Productivity',
  small: const Size(200, 200),
  size: const Size(340, 180),
  large: const Size(340, 340),
  min: const Size(180, 160),
  options: const [
    WidgetOption.number('work', 'Work, minutes', 25, min: 5, max: 90, help: 'Used from the next start'),
    WidgetOption.number('break', 'Break, minutes', 5, min: 1, max: 30),
  ],
  build: (context, spec, place) => _Focus(timer: FocusTimer.instance, work: spec.opt('work', 25), rest: spec.opt('break', 5), place: place),
);

/// "25:00"; an hour and more: "1:05:00".
String clockText(Duration d) {
  // Up to the next whole second, so it reads 25:00 at the start.
  final s = (d.inMilliseconds + 999) ~/ 1000;
  String two(int n) => '$n'.padLeft(2, '0');
  return s >= 3600 ? '${s ~/ 3600}:${two(s ~/ 60 % 60)}:${two(s % 60)}' : '${two(s ~/ 60)}:${two(s % 60)}';
}

class _Focus extends StatefulWidget {
  const _Focus({required this.timer, required this.work, required this.rest, required this.place});
  final FocusTimer timer;
  final int work, rest;
  final WidgetPlace place;

  @override
  State<_Focus> createState() => _FocusState();
}

class _FocusState extends State<_Focus> {
  Timer? _second;

  @override
  void initState() {
    super.initState();
    widget.timer.addListener(_changed);
    _tick();
  }

  @override
  void didUpdateWidget(_Focus old) {
    super.didUpdateWidget(old);
    // Also how a desktop that was covered catches up.
    _tick();
  }

  @override
  void dispose() {
    widget.timer.removeListener(_changed);
    _second?.cancel();
    super.dispose();
  }

  void _changed() {
    _tick();
    // Out of sight it waits for the rebuild that comes on uncovering.
    if (!WidgetData.instance.covered(widget.place)) setState(() {});
  }

  /// One repaint a second, while running and in sight.
  void _tick() {
    _second?.cancel();
    _second = null;
    final s = widget.timer.state;
    if (!s.running) return;
    final left = s.remaining(widget.timer.clock()).inMilliseconds;
    if (left <= 0) return;
    _second = Timer(Duration(milliseconds: (left - 1) % 1000 + 5), () {
      if (!mounted) return;
      if (!WidgetData.instance.covered(widget.place)) setState(() {});
      _tick();
    });
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: LayoutBuilder(builder: (context, c) {
          final wide = c.maxWidth >= 250 && c.maxHeight < 220;
          return wide ? _wide(c) : _tall(c);
        }),
      );

  FocusState get _state => widget.timer.state;

  String get _phase => _state.phase == FocusPhase.work ? 'Focus' : 'Break';

  String get _status => _state.running
      ? _phase
      : _state.started
          ? '$_phase paused'
          : _state.phase == FocusPhase.work
              ? 'Ready to focus'
              : 'Time for a break';

  Widget _ring(double size) {
    final s = still;
    final left = _state.remaining(widget.timer.clock());
    // The length of what would start: this widget's own until something has.
    final length = _state.started ? _state.length : Duration(minutes: _state.phase == FocusPhase.work ? widget.work : widget.rest);
    final shown = _state.started ? left : length;
    return Ring(
      value: _state.started ? 1 - left.inMilliseconds / length.inMilliseconds : 0,
      color: s.accent,
      size: size,
      stroke: (size / 18).clamp(5, 10),
      child: Padding(
        padding: EdgeInsets.all(size * 0.14),
        child: FittedBox(
          child: Text(clockText(shown), style: weighted(300, size: 34, color: s.ink).copyWith(fontFeatures: tabularFigures)),
        ),
      ),
    );
  }

  List<Widget> _buttons({required bool labelled}) {
    final run = _state.running;
    void play() => run ? widget.timer.pause() : widget.timer.start(widget.work, widget.rest);
    final icon = run ? Icons.pause_rounded : Icons.play_arrow_rounded;
    final word = run ? 'Pause' : (_state.started ? 'Resume' : 'Start');
    return [
      labelled ? WidgetPill(label: word, icon: icon, primary: true, onTap: play) : RoundButton(icon: icon, label: word, primary: true, onTap: play),
      const SizedBox(width: 8),
      RoundButton(icon: Icons.skip_next_rounded, label: _state.phase == FocusPhase.work ? 'Skip to the break' : 'Skip the break', onTap: widget.timer.skip),
      if (_state.started) ...[
        const SizedBox(width: 8),
        RoundButton(icon: Icons.restart_alt_rounded, label: 'Start over', onTap: widget.timer.reset),
      ],
    ];
  }

  String get _rounds {
    final n = widget.timer.roundsToday;
    return n == 0 ? 'No rounds yet today' : '$n ${n == 1 ? 'round' : 'rounds'} today';
  }

  Widget _wide(BoxConstraints c) {
    final s = still;
    final ring = c.maxHeight.clamp(80.0, 140.0);
    return Row(children: [
      _ring(ring),
      const SizedBox(width: 18),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(_status, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: 15.5, color: s.ink)),
          Text(_rounds, maxLines: 1, overflow: TextOverflow.ellipsis, style: s.quiet),
          const SizedBox(height: 12),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Row(mainAxisSize: MainAxisSize.min, children: _buttons(labelled: false))),
        ]),
      ),
    ]);
  }

  Widget _tall(BoxConstraints c) {
    final s = still;
    final big = c.maxHeight >= 250;
    final ring = (c.maxHeight - (big ? 108 : 66)).clamp(64.0, c.maxWidth.clamp(64.0, 220.0));
    return Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Text(_status, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(650, size: big ? 15.5 : 12.5, color: s.ink)),
      _ring(ring),
      if (big) Text(_rounds, style: s.quiet),
      FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: _buttons(labelled: big))),
    ]);
  }
}
