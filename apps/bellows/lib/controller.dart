// What Bellows is doing: idle → listening → thinking → typed (or copied, or
// error) → idle. The microphone is open in `listening` only.
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'audio.dart';
import 'config.dart';
import 'forge.dart';
import 'output.dart';
import 'recorder.dart';
import 'text.dart';
import 'whisper.dart';

enum Phase { idle, listening, thinking, typed, copied, error }

class Controller extends ChangeNotifier {
  Controller({
    required this.recorder,
    required this.transcriber,
    required this.desktop,
    required this.output,
    this.settings = Settings.load,
    this.typedFor = const Duration(milliseconds: 1400),
    this.noticeFor = const Duration(seconds: 5),
    this.watch = const Duration(milliseconds: 500),
  });

  final Recorder recorder;
  final Transcriber transcriber;
  final Desktop desktop;
  final Output output;
  final Settings Function() settings;
  final Duration typedFor, noticeFor, watch;

  Phase phase = Phase.idle;

  /// The line under the pill's state (never the words themselves).
  String message = '';

  /// Recent loudness, newest last, for the meter.
  final levels = <double>[];

  /// The error is a missing model: the pill offers Settings.
  bool needsSetup = false;

  SpeechGate? _gate;
  Window? _target;
  StreamSubscription<Uint8List>? _sound;
  Timer? _watch, _dismiss;
  Future<void> _starting = Future.value();

  /// Goes up with every new or cancelled utterance; late results are dropped.
  int _run = 0;

  bool get busy => phase == Phase.listening || phase == Phase.thinking;

  void _set(Phase p, [String text = '']) {
    phase = p;
    message = text;
    _dismiss?.cancel();
    final linger = switch (p) {
      Phase.typed => typedFor,
      Phase.copied || Phase.error => noticeFor,
      _ => null,
    };
    if (linger != null) _dismiss = Timer(linger, () => _set(Phase.idle));
    notifyListeners();
  }

  /// A command from the shortcut or the pill. Answers with the state.
  Future<String> command(String name) async {
    switch (name) {
      case 'toggle' when phase == Phase.listening:
        unawaited(stop());
      case 'toggle' || 'start':
        await start();
      case 'stop':
        unawaited(stop());
      case 'cancel':
        await cancel();
    }
    return phase.name;
  }

  Future<void> start() {
    if (busy) return _starting;
    final run = ++_run;
    needsSetup = false;
    levels.clear();
    _set(Phase.listening);
    return _starting = _open(run);
  }

  Future<void> _open(int run) async {
    final s = settings();
    final state = await desktop.state();
    if (run != _run) return;
    // Nothing listens at a lock screen.
    if (state?.locked ?? false) return _set(Phase.idle);
    final missing = transcriber.missing();
    if (missing != null) {
      needsSetup = true;
      return _set(Phase.error, missing);
    }
    _target = state?.focused;
    final gate = _gate = SpeechGate(
      silence: Duration(milliseconds: (s.silenceSeconds * 1000).round()),
      maximum: Duration(seconds: s.maxSeconds),
    );
    try {
      final sound = await recorder.start();
      if (run != _run) return await recorder.stop();
      _sound = sound.listen((chunk) {
        if (run != _run || phase != Phase.listening) return;
        gate.add(chunk);
        levels.add(gate.level);
        if (levels.length > 40) levels.removeAt(0);
        notifyListeners();
        if (gate.done) unawaited(stop());
      }, onDone: () {
        // The recorder ended by itself: no microphone, or it went away.
        if (run == _run && phase == Phase.listening) unawaited(stop());
      });
    } catch (_) {
      return _set(Phase.error, "Can't open the microphone");
    }
    _watch = Timer.periodic(watch, (_) async {
      if ((await desktop.state())?.locked ?? false) {
        if (run == _run) unawaited(stop());
      }
    });
  }

  Future<void> _close() async {
    _watch?.cancel();
    _watch = null;
    // Not awaited: a subscription's cancel can wait on the stream's end.
    unawaited(_sound?.cancel());
    _sound = null;
    await recorder.stop();
  }

  Future<void> cancel() async {
    _run++;
    transcriber.cancel();
    await _close();
    _gate?.clear();
    _gate = null;
    _set(Phase.idle);
  }

  Future<void> stop() async {
    await _starting;
    final run = _run;
    final gate = _gate;
    if (phase != Phase.listening || gate == null) return;
    _gate = null;
    _set(Phase.thinking);
    await _close();
    if (run != _run) return;
    if (!gate.heard) {
      gate.clear();
      return _set(Phase.error, "Didn't hear anything");
    }
    final s = settings();
    final pcm = gate.pcm;
    final speech = gate.speech;
    gate.clear();
    String text;
    try {
      text = tidy(cleanTranscript(await transcriber.transcribe(pcm, s), speech: speech), s);
    } catch (_) {
      if (run == _run) _set(Phase.error, "Couldn't recognise the speech");
      return;
    } finally {
      pcm.fillRange(0, pcm.length, 0);
    }
    if (run != _run) return;
    if (text.isEmpty) return _set(Phase.error, "Didn't catch any words");
    await _deliver(text, run);
  }

  Future<void> _deliver(String text, int run) async {
    final target = _target;
    String? why;
    Future<bool> stillThere() async {
      final now = await desktop.state();
      why = now == null
          ? "Can't tell which window is focused"
          : now.locked
              ? 'The screen locked'
              : target == null
                  ? 'No window was focused'
                  : now.focused?.id != target.id
                      ? 'The window changed'
                      : null;
      return why == null && run == _run;
    }

    if (await stillThere()) {
      switch (await output.type(forApp(text, target!.appId), stillThere)) {
        case Typed.done:
          return _set(Phase.typed);
        case Typed.unavailable:
          why = "Can't type here";
        case Typed.interrupted:
          why ??= 'Typing stopped';
      }
    }
    if (run != _run) return;
    if (await output.copy(text)) {
      _set(Phase.copied, '$why · Ctrl+V pastes it');
    } else {
      _set(Phase.error, "$why, and couldn't copy either");
    }
  }

  @override
  void dispose() {
    _dismiss?.cancel();
    _watch?.cancel();
    super.dispose();
  }
}
