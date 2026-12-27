// The pill at the bottom of the screen, and the process behind it: it serves
// `bellows` commands, shows itself while there is something to say and goes
// away a minute after the last of it.
import 'dart:async';
import 'dart:io';

// As every Forge app: material_ui isn't used here yet.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'controller.dart';
import 'forge.dart';
import 'output.dart';
import 'recorder.dart';
import 'server.dart';
import 'whisper.dart';

const _channel = MethodChannel('bellows');
const _idleExit = Duration(minutes: 1);

class PillApp extends StatefulWidget {
  const PillApp({super.key, required this.command});

  final String command;

  @override
  State<PillApp> createState() => _PillAppState();
}

class _PillAppState extends State<PillApp> {
  final controller = Controller(
      recorder: Recorder.forSystem(), transcriber: Whisper(), desktop: ForgeDesktop(), output: SystemOutput());
  ForgePalette palette = ForgePalette.current();
  Timer? _exit;
  bool _shown = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    controller.addListener(_changed);
    _begin();
  }

  Future<void> _begin() async {
    final runtime = Platform.environment['XDG_RUNTIME_DIR']!;
    try {
      // The runner holds the lock and has removed any stale socket.
      await serve('$runtime/bellows/sock', controller.command);
    } catch (e) {
      stderr.writeln('bellows: $e');
      return _quit();
    }
    await controller.command(widget.command);
    _changed();
  }

  void _changed() {
    if (!mounted) return;
    if (controller.busy != _busy) {
      _busy = controller.busy;
      _channel.invokeMethod<void>('busy', _busy);
    }
    final show = controller.phase != Phase.idle;
    if (show != _shown) {
      _shown = show;
      _exit?.cancel();
      if (show) {
        palette = ForgePalette.current();
      } else {
        _exit = Timer(_idleExit, _quit);
      }
      _channel.invokeMethod<void>(show ? 'show' : 'hide');
    } else if (!show && _exit == null) {
      _exit = Timer(_idleExit, _quit);
    }
    setState(() {});
  }

  void _quit() {
    final runtime = Platform.environment['XDG_RUNTIME_DIR'];
    try {
      File('$runtime/bellows/sock').deleteSync();
    } catch (_) {}
    _channel.invokeMethod<void>('quit');
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: palette.materialTheme(),
        color: Colors.transparent,
        home: Material(
          type: MaterialType.transparency,
          child: Center(
            child: Pill(
              palette: palette,
              controller: controller,
              onStop: () => controller.command('stop'),
              onCancel: () => controller.command('cancel'),
              onSettings: () {
                _channel.invokeMethod<void>('settings');
                controller.command('cancel');
              },
            ),
          ),
        ),
      );
}

class Pill extends StatelessWidget {
  const Pill({
    super.key,
    required this.palette,
    required this.controller,
    required this.onStop,
    required this.onCancel,
    required this.onSettings,
  });

  final ForgePalette palette;
  final Controller controller;
  final VoidCallback onStop, onCancel, onSettings;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final water = StillWater.of(p);
    final phase = controller.phase;
    final moving = p.motion && !MediaQuery.of(context).disableAnimations;
    final (icon, title) = switch (phase) {
      Phase.listening || Phase.idle => (Icons.mic_rounded, 'Listening'),
      Phase.thinking => (Icons.graphic_eq_rounded, 'Thinking'),
      Phase.typed => (Icons.check_rounded, 'Typed'),
      Phase.copied => (Icons.content_paste_rounded, 'Copied'),
      Phase.error => (Icons.error_outline_rounded, controller.message),
    };

    Widget badge = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: phase == Phase.error ? water.selected : p.accent, shape: BoxShape.circle),
      child: Icon(icon, size: 22, color: phase == Phase.error ? water.ink : water.onAccent),
    );
    if (phase == Phase.thinking && moving) {
      badge = Stack(alignment: Alignment.center, children: [
        badge,
        SizedBox(width: 46, height: 46, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent)),
      ]);
    }

    return Semantics(
      liveRegion: true,
      label: '$title ${phase == Phase.copied ? controller.message : ''}',
      child: Container(
        width: 364,
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          // On Forge the glass, its tint and rim are hearth-comp's.
          color: p.window,
          borderRadius: BorderRadius.circular(28),
        ),
        child: Row(children: [
          SizedBox(width: 46, child: Center(child: badge)),
          const SizedBox(width: 10),
          Expanded(
            child: phase == Phase.copied
                ? Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: water.strong),
                    Text(controller.message, style: water.small, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ])
                : Row(children: [
                    Flexible(child: Text(title, style: water.strong, maxLines: 2, overflow: TextOverflow.ellipsis)),
                    if (phase == Phase.listening) ...[
                      const SizedBox(width: 14),
                      Expanded(child: Meter(levels: controller.levels, color: p.accent, quiet: water.ink)),
                    ],
                  ]),
          ),
          const SizedBox(width: 6),
          if (phase == Phase.listening) _button(water, Icons.check_rounded, 'Done', onStop),
          if (phase == Phase.error && controller.needsSetup) _button(water, Icons.settings_rounded, 'Settings', onSettings),
          if (phase != Phase.typed) _button(water, Icons.close_rounded, 'Cancel', onCancel),
        ]),
      ),
    );
  }

  Widget _button(StillWater water, IconData icon, String label, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(left: 4),
        child: IconButton(
          tooltip: null,
          onPressed: onTap,
          icon: Icon(icon, size: 20, color: water.ink, semanticLabel: label),
          style: IconButton.styleFrom(
              backgroundColor: water.fill, fixedSize: const Size(36, 36), minimumSize: const Size(36, 36), padding: EdgeInsets.zero),
        ),
      );
}

/// The level meter: the last few moments, newest on the right.
class Meter extends StatelessWidget {
  const Meter({super.key, required this.levels, required this.color, required this.quiet});

  final List<double> levels;
  final Color color, quiet;

  @override
  Widget build(BuildContext context) =>
      SizedBox(height: 28, child: CustomPaint(painter: _Bars(List.of(levels), color, quiet), size: Size.infinite));
}

class _Bars extends CustomPainter {
  _Bars(this.levels, this.color, this.quiet);

  final List<double> levels;
  final Color color, quiet;

  @override
  void paint(Canvas canvas, Size size) {
    const bar = 3.0, gap = 3.0;
    final count = (size.width + gap) ~/ (bar + gap);
    for (var i = 0; i < count; i++) {
      final at = levels.length - count + i;
      final v = at < 0 ? 0.0 : levels[at];
      final h = 3 + v * (size.height - 3);
      final paint = Paint()..color = v > 0.05 ? color : quiet.withValues(alpha: 0.25);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(i * (bar + gap), (size.height - h) / 2, bar, h), const Radius.circular(1.5)),
          paint);
    }
  }

  @override
  bool shouldRepaint(_Bars old) => true;
}
