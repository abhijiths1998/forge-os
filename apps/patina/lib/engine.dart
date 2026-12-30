// The wallpaper engine, through `hearthctl wallpaper` (hearth-daemon's service
// in Hearth; hearthctl runs the same engine itself in the other session),
// and forge-fetch for the Terminal & Fetch page. One way in, both sessions.
import 'dart:convert';
import 'dart:io';

/// FORGECTL / FORGE_FETCH / FORGE_LIVEWALL point a development build at its own binaries.
String get _hearthctl => Platform.environment['FORGECTL'] ?? 'hearthctl';
String get _fetch => Platform.environment['FORGE_FETCH'] ?? 'forge-fetch';
String get _livewall => Platform.environment['FORGE_LIVEWALL'] ?? 'forge-livewall';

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

/// A picture from an online source, with its credit.
class OnlineItem {
  OnlineItem(this.json);

  final Map<String, dynamic> json;
  String get source => json['source'] as String;
  String get id => json['id'] as String;
  String get title => json['title'] as String;
  String get author => json['author'] as String;
  String get pageUrl => json['page_url'] as String;
  String get licence => (json['licence'] as String).split('|').first;
  String? get thumbnail => json['thumbnail'] as String?;
  int get width => (json['width'] as num).toInt();
  int get height => (json['height'] as num).toInt();

  /// The credit line under it.
  String get credit {
    final by = author.isEmpty ? '' : '$author · ';
    return '$by${const {'wallhaven': 'Wallhaven', 'nasa': 'NASA APOD', 'unsplash': 'Unsplash', 'pexels': 'Pexels'}[source] ?? source}';
  }
}

/// `hearthctl wallpaper live list`.
class LiveState {
  const LiveState({this.now = 'off', this.settings = const {}, this.shaders = const [], this.status});

  factory LiveState.parse(String out) {
    final lines = out.split('\n');
    final now = RegExp(r'^now: (.+?)\s+\((\d+) fps, scale ([\d.]+)\)').firstMatch(lines.first);
    final settings = <String, String>{if (now != null) 'fps': now.group(2)!};
    final shaders = <String>[];
    String? status;
    for (final l in lines.skip(1)) {
      if (l.startsWith('pause:')) {
        for (final m in RegExp(r'(\w+)=(\S+)').allMatches(l)) {
          settings[m.group(1)!] = m.group(2)!;
        }
      } else if (l.startsWith('status: ')) {
        status = l.substring(8).trim();
      } else if (l.startsWith('  ') && l.trim().isNotEmpty) {
        shaders.add(l.trim().split(RegExp(r'\s+')).first);
      }
    }
    return LiveState(now: now?.group(1) ?? 'off', settings: settings, shaders: shaders, status: status);
  }

  /// "off", a shader's name or a video's path.
  final String now;
  final Map<String, String> settings;
  final List<String> shaders;

  /// Why it is on but not drawing.
  final String? status;
}

/// The `place` line of `forge-livewall --sky`.
class LivePlace {
  const LivePlace(this.lat, this.lon, this.from);

  static LivePlace? parse(String out) {
    final m = RegExp(r'^place\s+(-?[\d.]+), (-?[\d.]+) \((.*)\)$', multiLine: true).firstMatch(out);
    return m == null ? null : LivePlace(m.group(1)!, m.group(2)!, m.group(3)!);
  }

  final String lat, lon, from;

  bool get byHand => from == 'set';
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
    final r = await _run(_hearthctl, ['wallpaper', ...args, '--json']);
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
    final r = await _run(_hearthctl, ['wallpaper', 'set', target]);
    if (r == null) return 'hearthctl is not installed';
    return r.exitCode == 0 ? null : (r.stderr as String).trim();
  }

  static Future<void> favourite(String path, bool on) =>
      _run(_hearthctl, ['wallpaper', 'fav', path, if (!on) '--off']);

  static Future<List<String>> folders([String? op, String? dir]) async {
    final r = await _run(_hearthctl, ['wallpaper', 'folders', if (op != null) ...[op, dir!]]);
    if (r == null || r.exitCode != 0) return [];
    return (r.stdout as String).split('\n').where((l) => l.trim().isNotEmpty).toList();
  }

  // --- Rotation (wallpapers.toml [rotation]) ---

  /// source, order, interval, login as key → value.
  static Future<Map<String, String>> rotation() async {
    final r = await _run(_hearthctl, ['wallpaper', 'rotation']);
    if (r == null || r.exitCode != 0) return {};
    return {
      for (final m in RegExp(r'(\w+)=(\S+)').allMatches((r.stdout as String).split('\n').first)) m.group(1)!: m.group(2)!,
    };
  }

  static Future<void> setRotation(Map<String, String> kv) =>
      _run(_hearthctl, ['wallpaper', 'rotation', for (final e in kv.entries) '${e.key}=${e.value}']);

  // --- Live wallpapers (forge-livewall) ---

  static Future<LiveState> live() async {
    final r = await _run(_hearthctl, ['wallpaper', 'live', 'list']);
    if (r == null || r.exitCode != 0) return const LiveState();
    return LiveState.parse(r.stdout as String);
  }

  /// Turns it on with a shader or video (or "off"); the error, if any.
  static Future<String?> setLive(String source) async {
    final r = await _run(_hearthctl, ['wallpaper', 'live', source]);
    if (r == null) return 'hearthctl is not installed';
    return r.exitCode == 0 ? null : (r.stderr as String).trim().replaceFirst('hearthctl: ', '');
  }

  /// The error, if any.
  static Future<String?> liveSettings(Map<String, String> kv) async {
    final r = await _run(_hearthctl, ['wallpaper', 'live', 'set', for (final e in kv.entries) '${e.key}=${e.value}']);
    if (r == null) return 'hearthctl is not installed';
    return r.exitCode == 0 ? null : (r.stderr as String).trim().replaceFirst('hearthctl: ', '');
  }

  /// Where forge-livewall puts the sun: "lat, lon" and how it knows.
  static Future<LivePlace?> livePlace() async {
    final r = await _run(_livewall, ['--sky']);
    if (r == null || r.exitCode != 0) return null;
    return LivePlace.parse(r.stdout as String);
  }

  /// A still picture of a shader as it would look now, drawn once without a
  /// screen and kept for ten minutes. Null if it could not be drawn.
  static Future<File?> livePreview(String shader) async {
    final env = Platform.environment;
    final cache = env['XDG_CACHE_HOME'] ?? '${env['HOME']}/.cache';
    final file = File('$cache/forge/live-previews/$shader.png');
    try {
      if (file.existsSync() && DateTime.now().difference(file.lastModifiedSync()).inMinutes < 10) return file;
      file.parent.createSync(recursive: true);
    } on FileSystemException {
      return null;
    }
    final r = await _run(_livewall, ['--shot', file.path, shader, '--size', '480x270', '--raw']);
    return r != null && r.exitCode == 0 && file.existsSync() ? file : null;
  }

  // --- Online sources (fetched by the engine, not by this app) ---

  /// A page of results; the error text if the source said no.
  static Future<(List<OnlineItem>, String?)> search(String source, String query, {bool anime = false, int page = 1}) async {
    final r = await _run(_hearthctl, [
      'wallpaper', 'search', source, ...query.split(' ').where((w) => w.isNotEmpty),
      if (anime) '--anime', '--page', '$page', '--json',
    ]);
    if (r == null) return (<OnlineItem>[], 'hearthctl is not installed');
    if (r.exitCode != 0) return (<OnlineItem>[], (r.stderr as String).trim().replaceFirst('hearthctl: ', ''));
    try {
      final j = jsonDecode((r.stdout as String).trim()) as List;
      return ([for (final i in j) OnlineItem(i as Map<String, dynamic>)], null);
    } catch (_) {
      return (<OnlineItem>[], 'unexpected answer from hearthctl');
    }
  }

  /// Downloads a result (with its credit); the file, or null and the error.
  static Future<(String?, String?)> download(OnlineItem item) async {
    final r = await _run(_hearthctl, ['wallpaper', 'download', item.source, item.id, '--json']);
    if (r == null) return (null, 'hearthctl is not installed');
    if (r.exitCode != 0) return (null, (r.stderr as String).trim().replaceFirst('hearthctl: ', ''));
    return (jsonDecode((r.stdout as String).trim()) as String, null);
  }

  /// Which sources have keys ("key set"/"no key"), and the Wallhaven opt-in.
  static Future<Map<String, bool>> keys() async {
    final r = await _run(_hearthctl, ['wallpaper', 'key']);
    final out = <String, bool>{};
    if (r == null || r.exitCode != 0) return out;
    for (final l in (r.stdout as String).split('\n')) {
      final m = RegExp(r'^(\w+)\s+(key set|no key)').firstMatch(l);
      if (m != null) out[m.group(1)!] = m.group(2) == 'key set';
      if (l.startsWith('wallhaven beyond SFW:')) out['wallhaven-nsfw'] = l.endsWith('on');
    }
    return out;
  }

  static Future<void> setKey(String source, String value) =>
      _run(_hearthctl, ['wallpaper', 'key', source, value.isEmpty ? '--clear' : value]);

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
