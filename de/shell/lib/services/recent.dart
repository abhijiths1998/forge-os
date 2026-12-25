// What was opened lately (~/.local/share/recently-used.xbel, which GTK, Qt
// and KDE apps keep): the launcher's cheap, honest list of files.

import 'dart:io';

class RecentFile {
  const RecentFile(this.path, this.modified);
  final String path;
  final DateTime modified;

  String get name => path.substring(path.lastIndexOf('/') + 1);

  /// The folder it's in, by name.
  String get folder {
    final parts = path.split('/');
    return parts.length < 3 ? '/' : parts[parts.length - 2];
  }

  /// "Documents, edited yesterday".
  String describe(DateTime now) {
    final days = DateTime(now.year, now.month, now.day).difference(DateTime(modified.year, modified.month, modified.day)).inHours ~/ 24;
    final when = days <= 0
        ? 'today'
        : days == 1
            ? 'yesterday'
            : days < 30
                ? '$days days ago'
                : days < 365
                    ? '${days ~/ 30} months ago'
                    : 'long ago';
    return '$folder, edited $when';
  }
}

/// The local files of an xbel document, newest first.
List<RecentFile> parseRecent(String xbel, {int limit = 200}) {
  final out = <RecentFile>[];
  for (final m in RegExp(r'<bookmark\b([^>]*)>').allMatches(xbel)) {
    final attributes = {for (final a in RegExp(r'(\w+)="([^"]*)"').allMatches(m[1]!)) a[1]!: a[2]!};
    final href = (attributes['href'] ?? '').replaceAll('&amp;', '&').replaceAll('&apos;', "'");
    final modified = DateTime.tryParse(attributes['modified'] ?? '');
    if (!href.startsWith('file://') || modified == null) continue;
    try {
      out.add(RecentFile(Uri.parse(href).toFilePath(), modified.toLocal()));
    } catch (_) {
      // A broken entry is not a file.
    }
  }
  out.sort((a, b) => b.modified.compareTo(a.modified));
  return out.length > limit ? out.sublist(0, limit) : out;
}

/// The ones still there.
Future<List<RecentFile>> loadRecent() async {
  final env = Platform.environment;
  final data = env['XDG_DATA_HOME'] ?? '${env['HOME'] ?? ''}/.local/share';
  try {
    final file = File('$data/recently-used.xbel');
    // Nothing sane is bigger; a huge one isn't worth stalling for.
    if (await file.length() > 4 << 20) return const [];
    return [for (final r in parseRecent(await file.readAsString())) if (File(r.path).existsSync()) r];
  } catch (_) {
    return const [];
  }
}
