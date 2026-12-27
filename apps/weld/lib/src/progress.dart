// How far a send has got. kdeconnectd has no D-Bus progress for its uploads,
// and on this desktop it reported none through org.kde.JobViewServer either
// (test/rig), but it runs as the user: the files it has open, and how far it
// has read each, are in /proc. It sends them one after the other.
import 'dart:io';

class UploadProgress {
  UploadProgress(this.pid, List<(String, int)> files, {this.proc = '/proc'})
      : paths = [for (final f in files) f.$1],
        sizes = [for (final f in files) f.$2],
        _read = List.filled(files.length, 0);

  final int pid;
  final String proc;

  /// Resolved paths, in the order given to the daemon.
  final List<String> paths;
  final List<int> sizes;
  final List<int> _read;

  /// Whether the daemon was ever seen with one of the files open.
  bool seen = false;

  /// Whether it has one open now.
  bool open = false;

  int get sent => _read.fold(0, (a, b) => a + b);

  /// How far the last look that saw movement had moved.
  int step = 0;

  /// Whether what was left when the files closed could have gone between two
  /// looks: then it was all read, not broken off.
  bool get nearlyAll {
    final left = total - sent;
    final slack = total ~/ 20 > 1 << 20 ? total ~/ 20 : 1 << 20;
    return seen && left <= step * 2 && left <= slack;
  }

  /// Whether the file last seen was finished, with the next still to begin.
  bool get fileDone {
    final i = _read.lastIndexWhere((r) => r > 0);
    return i >= 0 && i + 1 < sizes.length && sizes[i] - _read[i] <= step * 2;
  }

  int get total => sizes.fold(0, (a, b) => a + b);

  void poll() {
    open = false;
    final before = sent;
    _look();
    // The first sight of it is no measure of how fast it goes.
    if (before > 0 && sent > before) step = sent - before;
  }

  void _look() {
    final List<FileSystemEntity> fds;
    try {
      fds = Directory('$proc/$pid/fd').listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final fd in fds) {
      try {
        final i = paths.indexOf(Link(fd.path).targetSync());
        if (i < 0) continue;
        final info = File('$proc/$pid/fdinfo/${fd.path.split('/').last}').readAsStringSync();
        final pos = int.parse(RegExp(r'^pos:\s*(\d+)', multiLine: true).firstMatch(info)![1]!);
        open = true;
        // Opened but unread files wait their turn: they say nothing yet.
        if (pos == 0) continue;
        seen = true;
        if (pos > _read[i]) _read[i] = pos.clamp(0, sizes[i]);
        for (var j = 0; j < i; j++) {
          _read[j] = sizes[j];
        }
      } on Exception {
        // Closed between the two looks.
      }
    }
  }
}
