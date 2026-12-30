// A slide's video or sound, and playing it in the show. The file inside a
// presentation is somebody else's: ffmpeg reads it in a box of its own, with
// no network and nothing of the user's, and hands back plain pictures and
// samples.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

class SlideMedia {
  const SlideMedia(this.left, this.top, this.width, this.height, this.video, this.bytes);

  /// Where on the slide, as parts of its width and height.
  final double left, top, width, height;
  final bool video;
  final Uint8List bytes;

  bool holds(double x, double y) => x >= left && x <= left + width && y >= top && y <= top + height;
}

/// ffmpeg, seeing only the system and [file] as /media.
List<String> _boxed(String file, List<String> args) => [
      '--unshare-all', '--new-session', '--clearenv',
      '--ro-bind', '/usr', '/usr',
      '--symlink', 'usr/lib', '/lib',
      '--symlink', 'usr/lib', '/lib64',
      '--symlink', 'usr/bin', '/bin',
      '--proc', '/proc', '--dev', '/dev',
      '--ro-bind', file, '/media',
      '/usr/bin/ffmpeg', '-v', 'error', '-nostdin',
      // Never a playlist that fetches something else.
      '-protocol_whitelist', 'file,pipe',
      ...args,
    ];

class MediaPlayer {
  MediaPlayer(this.media, this.folder, {required this.onFrame, required this.onEnd, this.width = 960, this.height = 540});

  final SlideMedia media;

  /// Where the media is written while it plays.
  final Directory folder;

  /// A picture of the video, [width] by [height] RGBA.
  final void Function(Uint8List) onFrame;
  final void Function() onEnd;
  final int width, height;

  Process? _pictures, _samples, _speaker;
  File? _file;
  bool _stopped = false;

  Future<void> start() async {
    try {
      final file = _file = File('${folder.path}/playing-${identityHashCode(this)}');
      await file.writeAsBytes(media.bytes);
      if (_stopped) return _clean();
      // Sound: of a video too, if it has any.
      _samples = await Process.start('/usr/bin/bwrap', _boxed(file.path, ['-i', '/media', '-vn', '-f', 's16le', '-ar', '48000', '-ac', '2', '-']));
      unawaited(_samples!.stderr.drain<void>());
      try {
        _speaker = await Process.start('pacat', ['--raw', '--format=s16le', '--rate=48000', '--channels=2', '--latency-msec=200']);
        unawaited(_speaker!.stdout.drain<void>());
        unawaited(_speaker!.stderr.drain<void>());
        unawaited(_samples!.stdout.pipe(_speaker!.stdin).catchError((Object _) {}));
      } on ProcessException {
        // No sound server: the pictures still play.
        unawaited(_samples!.stdout.drain<void>());
      }
      if (_stopped) return _clean();
      if (!media.video) {
        await (_speaker ?? _samples)!.exitCode;
      } else {
        _pictures = await Process.start(
            '/usr/bin/bwrap', _boxed(file.path, ['-re', '-i', '/media', '-an', '-vf', 'scale=$width:$height', '-f', 'rawvideo', '-pix_fmt', 'rgba', '-']));
        unawaited(_pictures!.stderr.drain<void>());
        if (_stopped) return _clean();
        final frame = Uint8List(width * height * 4);
        var at = 0;
        await for (final chunk in _pictures!.stdout) {
          if (_stopped) break;
          var from = 0;
          while (from < chunk.length) {
            final n = (chunk.length - from).clamp(0, frame.length - at);
            frame.setRange(at, at + n, chunk, from);
            at += n;
            from += n;
            if (at == frame.length) {
              onFrame(Uint8List.fromList(frame));
              at = 0;
            }
          }
        }
      }
    } on IOException {
      // No ffmpeg: nothing plays.
    }
    if (!_stopped) onEnd();
  }

  void stop() {
    _stopped = true;
    _clean();
  }

  void _clean() {
    _speaker?.kill();
    _pictures?.kill();
    _samples?.kill();
    try {
      _file?.deleteSync();
    } catch (_) {}
  }
}
