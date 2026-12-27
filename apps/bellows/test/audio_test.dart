import 'dart:math';
import 'dart:typed_data';

import 'package:bellows/audio.dart';
import 'package:bellows/models.dart';
import 'package:bellows/whisper.dart';
import 'package:flutter_test/flutter_test.dart';

/// [ms] of a 200 Hz tone at [amplitude] (0..1), or of faint noise.
Uint8List sound(int ms, double amplitude) {
  final n = sampleRate * ms ~/ 1000;
  final r = Random(1);
  final d = ByteData(n * 2);
  for (var i = 0; i < n; i++) {
    final v = amplitude * sin(i * 2 * pi * 200 / sampleRate) + (r.nextDouble() - 0.5) * 0.002;
    d.setInt16(i * 2, (v * 32767).round(), Endian.little);
  }
  return d.buffer.asUint8List();
}

SpeechGate gate() => SpeechGate(silence: const Duration(seconds: 2), maximum: const Duration(seconds: 20));

void main() {
  test('silence and noise are not speech, and end after a while', () {
    final g = gate()..add(sound(4000, 0));
    expect(g.heard, isFalse);
    expect(g.done, isFalse);
    g.add(sound(4100, 0));
    expect(g.done, isTrue);
    expect(g.heard, isFalse);
  });

  test('the voice then quiet ends it', () {
    final g = gate()..add(sound(500, 0))..add(sound(1000, 0.3));
    expect(g.heard, isTrue);
    g.add(sound(1800, 0));
    expect(g.done, isFalse);
    g.add(sound(300, 0));
    expect(g.done, isTrue);
  });

  test('speaking at once is still heard', () {
    final g = gate()..add(sound(400, 0.2));
    expect(g.heard, isTrue);
  });

  test('a click is not a voice', () {
    expect((gate()..add(sound(90, 0.5))..add(sound(1000, 0))).heard, isFalse);
  });

  test('never longer than the maximum', () {
    final g = gate()..add(sound(20100, 0.3));
    expect(g.done, isTrue);
  });

  test('odd-sized pieces lose nothing', () {
    final all = sound(900, 0.3);
    final g = gate();
    for (var i = 0; i < all.length; i += 777) {
      g.add(Uint8List.sublistView(all, i, min(i + 777, all.length)));
    }
    expect(g.pcm, all.sublist(0, g.pcm.length));
    expect(all.length - g.pcm.length, lessThan(960));
  });

  test('the WAV header says what follows', () {
    final w = wav(sound(100, 0.1));
    expect(String.fromCharCodes(w, 0, 4), 'RIFF');
    expect(ByteData.sublistView(w).getUint32(40, Endian.little), w.length - 44);
  });

  test('whisper looks only at what there is', () {
    expect(audioContext(sampleRate * 2 * 3), 512);
    expect(audioContext(sampleRate * 2 * 10), 650);
    expect(audioContext(sampleRate * 2 * 40), isNull);
    final args = whisperArgs(model: 'm', vad: 'v', language: 'auto', pcmBytes: 64000, gpu: false, threads: 4);
    expect(args, containsAllInOrder(['-f', '-', '-l', 'auto']));
    expect(args, contains('-otxt'));
    expect(args, containsAll(['--vad', '--no-gpu']));
  });

  test('the model fits the machine', () {
    bool all(Model m) => true;
    expect(pickModel('auto', gpu: true, have: all), turbo);
    expect(pickModel('auto', gpu: false, have: all), small);
    expect(pickModel('base', gpu: true, have: all), base);
    expect(pickModel('small', gpu: false, have: (m) => m == turbo), turbo);
    expect(pickModel('auto', gpu: true, have: (m) => false), isNull);
  });
}
