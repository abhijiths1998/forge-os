// whisper.cpp, run once for each utterance: it holds no memory in between
// (about 1 GB of graphics memory with the large model, which games want), and
// loading takes about a second. The sound goes in on stdin, the words come
// back on stdout: nothing is written to disk and nothing is logged.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'audio.dart';
import 'config.dart';
import 'models.dart';

abstract class Transcriber {
  /// Null if it can work, else what is missing, to tell the user.
  String? missing();
  Future<String> transcribe(Uint8List pcm, Settings s);
  void cancel();
}

String? findWhisper() {
  final chosen = Platform.environment['BELLOWS_WHISPER'];
  final path = (Platform.environment['PATH'] ?? '/usr/bin').split(':');
  for (final c in [
    if (chosen != null && chosen.isNotEmpty) chosen,
    '$dataHome/bellows/whisper-cli',
    '$dataHome/classnotes/whisper.cpp/build/bin/whisper-cli',
    for (final d in path) '$d/whisper-cli',
  ]) {
    final stat = File(c).statSync();
    if (stat.type == FileSystemEntityType.file && stat.mode & 73 != 0) return c;
  }
  return null;
}

/// Free graphics memory in MB; null if it can't be told.
Future<int?> freeVram() async {
  try {
    final r = await Process.run('nvidia-smi', ['--query-gpu=memory.free', '--format=csv,noheader,nounits'])
        .timeout(const Duration(seconds: 2));
    return r.exitCode == 0 ? int.tryParse((r.stdout as String).trim().split('\n').first) : null;
  } catch (_) {
    return null;
  }
}

/// Whisper always looks at 30 s of sound; told to look only at what there is,
/// it is many times faster (50 frames a second, with room to spare).
int? audioContext(int pcmBytes) {
  final frames = max(512, (pcmBytes / (sampleRate * 2) * 50).ceil() + 150);
  return frames >= 1500 ? null : frames;
}

List<String> whisperArgs({
  required String model,
  required String? vad,
  required String language,
  required int pcmBytes,
  required bool gpu,
  required int threads,
}) {
  final ac = audioContext(pcmBytes);
  return [
    '-m', model, '-f', '-', '-l', language, '-t', '$threads', '-nt', '-np', '-sns',
    // With sound on stdin the words are only printed if asked for as text.
    '-otxt',
    if (vad != null) ...['--vad', '-vm', vad],
    if (ac != null) ...['-ac', '$ac'],
    if (!gpu) '--no-gpu',
  ];
}

class Whisper implements Transcriber {
  Process? _running;
  bool _cancelled = false;

  @override
  String? missing() {
    if (findWhisper() == null) return 'whisper.cpp is not installed';
    if (!models.any((m) => findModel(m) != null)) return 'No speech model yet';
    return null;
  }

  @override
  void cancel() {
    _cancelled = true;
    _running?.kill(ProcessSignal.sigkill);
  }

  @override
  Future<String> transcribe(Uint8List pcm, Settings s) async {
    _cancelled = false;
    final binary = findWhisper();
    bool have(Model m) => findModel(m) != null;
    var gpu = s.useGpu;
    var model = pickModel(s.model, gpu: gpu, have: have);
    if (binary == null || model == null) throw StateError('no speech model');
    if (gpu) {
      // A full card (a game): don't even try.
      final free = await freeVram();
      if (free != null && free < model.vramMb + 300) gpu = false;
    }
    if (!gpu) model = pickModel(s.model, gpu: false, have: have)!;
    var text = await _run(binary, model, s, pcm, gpu);
    if (text == null && gpu && !_cancelled) {
      text = await _run(binary, pickModel(s.model, gpu: false, have: have)!, s, pcm, false);
    }
    if (_cancelled) return '';
    if (text == null) throw StateError('whisper failed');
    return text;
  }

  /// Null if it failed.
  Future<String?> _run(String binary, Model model, Settings s, Uint8List pcm, bool gpu) async {
    final p = await Process.start(
      binary,
      whisperArgs(
        model: findModel(model)!,
        vad: findModel(vadModel),
        language: s.language,
        pcmBytes: pcm.length,
        gpu: gpu,
        // Leave half of the computer alone.
        threads: (Platform.numberOfProcessors ~/ 2).clamp(1, 4),
      ),
      // Waiting threads sleep instead of spinning: far faster on a busy machine.
      environment: {'OMP_WAIT_POLICY': 'PASSIVE'},
    );
    _running = p;
    if (_cancelled) p.kill(ProcessSignal.sigkill);
    final out = utf8.decoder.bind(p.stdout).join();
    p.stderr.drain<void>();
    try {
      p.stdin.add(wav(pcm));
      await p.stdin.close();
    } catch (_) {
      // It went away early; its exit code says so.
    }
    final code = await p.exitCode.timeout(const Duration(seconds: 90), onTimeout: () {
      p.kill(ProcessSignal.sigkill);
      return -1;
    });
    _running = null;
    final text = await out;
    return code == 0 ? text : null;
  }
}
