// The wallpaper engine, through `forgectl wallpaper` (forge-daemon's service
// in ForgeDE; forgectl runs the same engine itself in the other session),
// and forge-fetch for the Terminal & Fetch page. One way in, both sessions.
import 'dart:convert';
import 'dart:io';

/// FORGECTL / FORGE_FETCH point a development build at its own binaries.
String get _forgectl => Platform.environment['FORGECTL'] ?? 'forgectl';
String get _fetch => Platform.environment['FORGE_FETCH'] ?? 'forge-fetch';

class Wallpaper {
  Wallpaper(this.path, this.name, this.folder, this.cast, this.favourite, this.thumbnail);

  factory Wallpaper.fromJson(Map<String, dynamic> j) => Wallpaper(
        j['path'] as String,
        j['name'] as String,
        j['folder'] as String,
        j['cast'] == true,
        j['favourite'] == true,
        j['thumbnail'] as String?,
      );

  final String path, name, folder;
  final bool cast;
  bool favourite;
  final String? thumbnail;

  /// Downloads can be deleted from the app; other pictures are the user's.
  bool get downloaded => folder == Engine.downloadsDir;
}

/// What a picture would do to the colours (forge-palette).
class WallPalette {
  WallPalette(this.source, this.hue, this.mostlyDark, this.lightPrimary, this.darkPrimary);

  factory WallPalette.fromJson(Map<String, dynamic> j) => WallPalette(
        j['source'] as String,
        (j['hue'] as num).toDouble(),
        j['mostly_dark'] == true,
        (j['light'] as Map)['primary'] as String,
        (j['dark'] as Map)['primary'] as String,
      );

  final String source;
  final double hue;
  final bool mostlyDark;
  final String lightPrimary, darkPrimary;
}

class Engine {
  static String get downloadsDir {
    final home = Platform.environment['HOME'] ?? '';
    final data = Platform.environment['XDG_DATA_HOME'] ?? '$home/.local/share';
    return '$data/forge/wallpapers';
  }

  static Future<ProcessResult?> _run(String cmd, List<String> args) async {
    try {
      return await Process.run(cmd, args);
    } catch (_) {
      return null; // not installed
    }
  }

  static Future<dynamic> _json(List<String> args) async {
    final r = await _run(_forgectl, ['wallpaper', ...args, '--json']);
    if (r == null || r.exitCode != 0) return null;
    try {
      return jsonDecode((r.stdout as String).trim());
    } catch (_) {
      return null;
    }
  }

  static Future<List<Wallpaper>> list() async {
    final j = await _json(['list']);
    return j is List ? [for (final w in j) Wallpaper.fromJson(w as Map<String, dynamic>)] : [];
  }

  static Future<String?> current() async {
    final j = await _json(['current']);
    return j is Map ? j['path'] as String? : null;
  }

  static Future<WallPalette?> palette(String path) async {
    final j = await _json(['palette', path]);
    return j is Map<String, dynamic> ? WallPalette.fromJson(j) : null;
  }

  /// Shows a picture (a file or a Forge wallpaper's id); null, or the error.
  static Future<String?> set(String target) async {
    final r = await _run(_forgectl, ['wallpaper', 'set', target]);
    if (r == null) return 'forgectl is not installed';
    return r.exitCode == 0 ? null : (r.stderr as String).trim();
  }

  static Future<void> favourite(String path, bool on) =>
      _run(_forgectl, ['wallpaper', 'fav', path, if (!on) '--off']);

  static Future<List<String>> folders([String? op, String? dir]) async {
    final r = await _run(_forgectl, ['wallpaper', 'folders', if (op != null) ...[op, dir!]]);
    if (r == null || r.exitCode != 0) return [];
    return (r.stdout as String).split('\n').where((l) => l.trim().isNotEmpty).toList();
  }

  // --- forge-fetch ---

  /// The presets, and which is the default.
  static Future<(List<String>, String?)> fetchPresets() async {
    final r = await _run(_fetch, ['--list']);
    if (r == null || r.exitCode != 0) return (<String>[], null);
    final names = <String>[];
    String? current;
    for (final line in (r.stdout as String).split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final starred = parts.first == '*';
      final name = starred ? parts[1] : parts[0];
      names.add(name);
      if (starred) current = name;
    }
    return (names, current);
  }

  /// The logo rotation mode and the logos' names.
  static Future<(String?, List<String>)> fetchLogos() async {
    final r = await _run(_fetch, ['--logos']);
    if (r == null || r.exitCode != 0) return (null, <String>[]);
    final lines = (r.stdout as String).split('\n');
    final mode = RegExp(r'rotation: (\S+)').firstMatch(lines.first)?.group(1);
    final names = [
      for (final l in lines.skip(1))
        if (l.trim().isNotEmpty) l.substring(2).trim().split(RegExp(r'\s+')).first,
    ];
    return (mode, names);
  }

  static Future<void> setFetchPreset(String name) => _run(_fetch, ['--default', name]);
  static Future<void> setLogoMode(String mode) => _run(_fetch, ['--logo-mode', mode]);
}
