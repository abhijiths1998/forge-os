// The microphone, open only between start() and stop(): parec (PipeWire or
// PulseAudio) writing raw samples down a pipe.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

abstract class Recorder {
  Future<Stream<Uint8List>> start();
  Future<void> stop();

  /// BELLOWS_TEST_AUDIO (a 16 kHz mono WAV) stands in for the microphone.
  static Recorder forSystem() {
    final file = Platform.environment['BELLOWS_TEST_AUDIO'];
    return file == null || file.isEmpty ? MicRecorder() : FileRecorder(File(file));
  }
}

class MicRecorder implements Recorder {
  Process? _process;

  @override
  Future<Stream<Uint8List>> start() async {
    const format = ['--raw', '--rate=16000', '--channels=1', '--format=s16le'];
    Process p;
    try {
      p = await Process.start('parec', [...format, '--latency-msec=30', '--client-name=Bellows']);
    } on ProcessException {
      p = await Process.start('pw-record', ['--rate=16000', '--channels=1', '--format=s16', '--raw', '-']);
    }
    _process = p;
    p.stderr.drain<void>();
    return p.stdout.map((b) => b is Uint8List ? b : Uint8List.fromList(b));
  }

  @override
  Future<void> stop() async {
    final p = _process;
    _process = null;
    if (p == null) return;
    p.kill();
    await p.exitCode.timeout(const Duration(seconds: 2), onTimeout: () {
      p.kill(ProcessSignal.sigkill);
      return -1;
    });
  }
}

/// A recording played back at the speed it was made, then silence.
class FileRecorder implements Recorder {
  FileRecorder(this.file);

  final File file;
  Timer? _timer;
  StreamController<Uint8List>? _out;

  @override
  Future<Stream<Uint8List>> start() async {
    final all = await file.readAsBytes();
    final pcm = Uint8List.sublistView(all, 44);
    const step = 960; // 30 ms
    var at = 0;
    final out = _out = StreamController<Uint8List>();
    _timer = Timer.periodic(const Duration(milliseconds: 30), (_) {
      if (at + step <= pcm.length) {
        out.add(Uint8List.sublistView(pcm, at, at + step));
        at += step;
      } else {
        out.add(Uint8List(step));
      }
    });
    return out.stream;
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    await _out?.close();
    _out = null;
  }
}
