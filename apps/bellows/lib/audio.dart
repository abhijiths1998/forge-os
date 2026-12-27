// 16 kHz mono signed 16-bit sound: its loudness, when the voice started and
// stopped, and a WAV of it for whisper. All of it in memory.
import 'dart:math';
import 'dart:typed_data';

const sampleRate = 16000;
const _frameSamples = 480; // 30 ms
const _frame = Duration(milliseconds: 30);

/// Root mean square of little-endian samples, 0 to 1.
double rms(Uint8List bytes, [int from = 0, int? to]) {
  final data = ByteData.sublistView(bytes);
  final end = to ?? bytes.length;
  var sum = 0.0;
  var n = 0;
  for (var i = from; i + 1 < end; i += 2, n++) {
    final s = data.getInt16(i, Endian.little) / 32768;
    sum += s * s;
  }
  return n == 0 ? 0 : sqrt(sum / n);
}

/// The meter's 0..1 for a loudness: -55 dB to -12 dB.
double meterLevel(double rms) => rms <= 0 ? 0 : ((20 * log(rms) / ln10 + 55) / 43).clamp(0, 1);

/// Follows a recording and says when to end it.
class SpeechGate {
  SpeechGate({required this.silence, required this.maximum, this.patience = const Duration(seconds: 8)});

  /// Quiet for this long after the voice: done.
  final Duration silence;
  final Duration maximum;

  /// Nothing said at all for this long: done.
  final Duration patience;

  final _audio = BytesBuilder(copy: true);
  final _rest = BytesBuilder(copy: true);
  double _floor = 0.004;
  int _speechFrames = 0, _quietFrames = 0, _frames = 0;

  /// The latest loudness, for the meter.
  double level = 0;

  Duration get length => _frame * _frames;
  Duration get speech => _frame * _speechFrames;

  /// Enough of a voice to be worth recognising.
  bool get heard => _speechFrames >= 6;

  bool get done =>
      length >= maximum || (heard ? _frame * _quietFrames >= silence : length >= patience);

  Uint8List get pcm => _audio.toBytes();

  void add(Uint8List chunk) {
    _rest.add(chunk);
    final bytes = _rest.takeBytes();
    var at = 0;
    for (; at + _frameSamples * 2 <= bytes.length; at += _frameSamples * 2) {
      final loud = rms(bytes, at, at + _frameSamples * 2);
      level = meterLevel(loud);
      _frames++;
      if (loud > max(_floor * 3, 0.008)) {
        _speechFrames++;
        _quietFrames = 0;
      } else {
        _quietFrames++;
        // The room's noise: down at once, up slowly.
        _floor = min(loud < _floor ? loud : _floor + (loud - _floor) * 0.02, 0.05);
      }
    }
    _audio.add(Uint8List.sublistView(bytes, 0, at));
    _rest.add(Uint8List.sublistView(bytes, at));
  }

  void clear() {
    _audio.clear();
    _rest.clear();
  }
}

/// [pcm] as a WAV file.
Uint8List wav(Uint8List pcm) {
  final h = ByteData(44);
  void tag(int at, String t) {
    for (var i = 0; i < 4; i++) {
      h.setUint8(at + i, t.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  h.setUint32(4, 36 + pcm.length, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 1, Endian.little);
  h.setUint32(24, sampleRate, Endian.little);
  h.setUint32(28, sampleRate * 2, Endian.little);
  h.setUint16(32, 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  h.setUint32(40, pcm.length, Endian.little);
  return (BytesBuilder()
        ..add(h.buffer.asUint8List())
        ..add(pcm))
      .takeBytes();
}
