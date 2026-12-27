import 'dart:async';
import 'dart:typed_data';

import 'package:bellows/config.dart';
import 'package:bellows/controller.dart';
import 'package:bellows/forge.dart';
import 'package:bellows/output.dart';
import 'package:bellows/recorder.dart';
import 'package:bellows/whisper.dart';
import 'package:flutter_test/flutter_test.dart';

import 'audio_test.dart' show sound;

class Mic implements Recorder {
  final out = StreamController<Uint8List>.broadcast(sync: true);
  bool open = false;
  int opened = 0;
  bool broken = false;

  @override
  Future<Stream<Uint8List>> start() async {
    if (broken) throw StateError('no microphone');
    open = true;
    opened++;
    return out.stream;
  }

  @override
  Future<void> stop() async => open = false;

  void speak() => out.add(sound(600, 0.3));
}

class Ears implements Transcriber {
  String? lack;
  String words = ' Hello comma world.';
  int calls = 0;
  bool cancelled = false;
  Completer<void>? hold;
  Mic? mic;

  @override
  String? missing() => lack;

  @override
  Future<String> transcribe(Uint8List pcm, Settings s) async {
    calls++;
    expect(mic!.open, isFalse, reason: 'the microphone closes before the work');
    await hold?.future;
    return words;
  }

  @override
  void cancel() => cancelled = true;
}

class Screen implements Desktop {
  bool locked = false;
  Window? focused = const Window(1, 'editor');
  bool silent = false;

  @override
  Future<DesktopState?> state() async => silent ? null : DesktopState(locked: locked, focused: focused);
}

class Hands implements Output {
  String typed = '', clipboard = '';
  Typed can = Typed.done;

  @override
  Future<Typed> type(String text, Future<bool> Function() stillThere) async {
    if (can != Typed.done) return can;
    if (!await stillThere()) return Typed.interrupted;
    typed = text;
    return Typed.done;
  }

  @override
  Future<bool> copy(String text) async {
    clipboard = text;
    return true;
  }
}

void main() {
  late Mic mic;
  late Ears ears;
  late Screen screen;
  late Hands hands;
  late Controller c;

  setUp(() {
    mic = Mic();
    ears = Ears()..mic = mic;
    screen = Screen();
    hands = Hands();
    c = Controller(
        recorder: mic,
        transcriber: ears,
        desktop: screen,
        output: hands,
        settings: () => const Settings(),
        watch: const Duration(milliseconds: 10));
  });
  tearDown(() => c.dispose());

  Future<void> say() async {
    await c.start();
    mic.speak();
    await c.stop();
  }

  test('speak, stop, typed', () async {
    expect(await c.command('toggle'), 'listening');
    await c.start();
    expect(mic.open, isTrue);
    mic.speak();
    await c.stop();
    expect(c.phase, Phase.typed);
    expect(hands.typed, 'Hello, world.');
    expect(hands.clipboard, isEmpty);
    expect(mic.open, isFalse);
  });

  test('a stop right behind its start waits for the microphone', () async {
    final started = c.start();
    mic.out.add(Uint8List(0));
    final stopped = c.stop();
    await Future.wait([started, stopped]);
    expect(mic.open, isFalse);
    expect(c.phase, Phase.error);
    expect(c.message, "Didn't hear anything");
  });

  test('silence is never sent to whisper', () async {
    await c.start();
    mic.out.add(sound(1000, 0));
    await c.stop();
    expect(ears.calls, 0);
    expect(hands.typed + hands.clipboard, isEmpty);
  });

  test('no words, no text', () async {
    ears.words = ' [BLANK_AUDIO]';
    await say();
    expect(c.phase, Phase.error);
    expect(hands.typed + hands.clipboard, isEmpty);
  });

  test('the window changed: clipboard, not typed', () async {
    await c.start();
    mic.speak();
    screen.focused = const Window(2, 'chat');
    await c.stop();
    expect(c.phase, Phase.copied);
    expect(c.message, startsWith('The window changed'));
    expect(hands.typed, isEmpty);
    expect(hands.clipboard, 'Hello, world.');
  });

  test('locking while listening closes the microphone and types nothing', () async {
    await c.start();
    mic.speak();
    screen.locked = true;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(mic.open, isFalse);
    expect(c.phase, Phase.copied);
    expect(c.message, startsWith('The screen locked'));
    expect(hands.typed, isEmpty);
  });

  test('never listens at a lock screen', () async {
    screen.locked = true;
    await c.start();
    expect(mic.opened, 0);
    expect(c.phase, Phase.idle);
  });

  test('no virtual keyboard: clipboard, and it says so', () async {
    hands.can = Typed.unavailable;
    await say();
    expect(c.phase, Phase.copied);
    expect(c.message, "Can't type here · Ctrl+V pastes it");
  });

  test('not knowing the window means not typing', () async {
    screen.silent = true;
    await say();
    expect(hands.typed, isEmpty);
    expect(hands.clipboard, isNotEmpty);
  });

  test('cancel while listening, and while thinking', () async {
    await c.start();
    mic.speak();
    await c.command('cancel');
    expect(c.phase, Phase.idle);
    expect(mic.open, isFalse);
    expect(ears.calls, 0);

    ears.hold = Completer();
    await c.start();
    mic.speak();
    final stopping = c.stop();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(c.phase, Phase.thinking);
    await c.cancel();
    ears.hold!.complete();
    await stopping;
    expect(c.phase, Phase.idle);
    expect(ears.cancelled, isTrue);
    expect(hands.typed + hands.clipboard, isEmpty);
  });

  test('no model, no microphone', () async {
    ears.lack = 'No speech model yet';
    await c.start();
    expect(c.phase, Phase.error);
    expect(c.needsSetup, isTrue);
    expect(mic.opened, 0);
    mic.broken = true;
    ears.lack = null;
    await c.start();
    expect(c.message, "Can't open the microphone");
  });

  test('silence after the voice ends it by itself', () async {
    await c.start();
    mic.speak();
    mic.out.add(sound(2100, 0));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(c.phase, Phase.typed);
  });
}
