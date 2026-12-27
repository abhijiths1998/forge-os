// The list of apps and everything Diecast writes or deletes.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'browser.dart';
import 'desktop.dart';
import 'icons.dart';
import 'site.dart';
import 'urls.dart';

class WebApp {
  WebApp({required this.id, required this.name, required this.url, required this.shared});
  final String id;
  String name;
  Uri url;

  /// Uses the browser's normal profile rather than one of its own.
  final bool shared;

  Map<String, Object> toJson() => {'id': id, 'name': name, 'url': '$url', 'shared': shared};

  /// Null for an entry that has been meddled with.
  static WebApp? fromJson(Object? j) {
    if (j case {'id': final String id, 'name': final String name, 'url': final String url, 'shared': final bool shared}) {
      if (!validId(id)) return null;
      try {
        return WebApp(id: id, name: cleanName(name), url: normaliseUrl(url, allowHttp: true), shared: shared);
      } on Refused {
        return null;
      }
    }
    return null;
  }
}

/// What removing an app deletes.
class Removal {
  Removal(this.app, this.files, this.data);
  final WebApp app;

  /// The launcher entry and icons.
  final List<String> files;

  /// The app's own sign-in data folder; null when there is none to delete.
  final String? data;
}

/// A file name from an app's name: a-z, 0-9 and dashes.
String slug(String name) {
  var s = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  if (s.length > 32) s = s.substring(0, 32).replaceAll(RegExp(r'-+$'), '');
  return s;
}

class Store {
  Store(this.env);

  /// The environment: HOME, XDG_DATA_HOME, PATH.
  final Map<String, String> env;

  String get dataHome {
    final x = env['XDG_DATA_HOME'];
    if (x != null && x.startsWith('/')) return x;
    final home = env['HOME'];
    if (home == null || !home.startsWith('/')) throw Refused('There is no home folder.');
    return '$home/.local/share';
  }

  String get root => '$dataHome/diecast';
  String get profiles => '$root/profiles';
  String profile(String id) => '$profiles/$id';
  String desktopFile(String id) => '$dataHome/applications/$desktopPrefix$id.desktop';
  String iconFile(String id, int size) => '$dataHome/icons/hicolor/${size}x$size/apps/$desktopPrefix$id.png';

  File get _list => File('$root/apps.json');

  List<WebApp> apps() {
    try {
      final j = jsonDecode(_list.readAsStringSync());
      final seen = <String>{};
      return [
        if (j is List)
          for (final e in j)
            if (WebApp.fromJson(e) case final a? when seen.add(a.id)) a
      ];
    } on FileSystemException {
      return [];
    } on FormatException {
      return [];
    }
  }

  WebApp? find(String id) => apps().where((a) => a.id == id).firstOrNull;

  void _write(String path, List<int> bytes) {
    final file = File(path)..parent.createSync(recursive: true);
    final temp = File('${file.parent.path}/.diecast-$pid.tmp');
    temp.writeAsBytesSync(bytes, flush: true);
    temp.renameSync(path);
  }

  void _save(List<WebApp> apps) =>
      _write(_list.path, utf8.encode(const JsonEncoder.withIndent('  ').convert([for (final a in apps) a.toJson()])));

  /// One writer at a time, window or command.
  T _locked<T>(T Function() f) {
    Directory(root).createSync(recursive: true);
    final lock = File('$root/lock').openSync(mode: FileMode.append);
    try {
      lock.lockSync(FileLock.blockingExclusive);
      return f();
    } finally {
      lock.closeSync();
    }
  }

  bool _taken(String id, List<WebApp> list) =>
      list.any((a) => a.id == id) ||
      FileSystemEntity.typeSync(profile(id), followLinks: false) != FileSystemEntityType.notFound ||
      FileSystemEntity.typeSync(desktopFile(id), followLinks: false) != FileSystemEntityType.notFound;

  /// A new id: taken neither by an app nor by data left behind.
  String freeId(String name, Uri url, List<WebApp> list) {
    var base = slug(name);
    if (base.isEmpty) base = slug(nameFromHost(url.host));
    if (base.isEmpty) base = 'app';
    var id = base;
    for (var n = 2; _taken(id, list); n++) {
      id = '$base-$n';
    }
    return id;
  }

  /// The window app id an app will have.
  String wmClass(WebApp app, Browser? browser) => appId(
      browser ?? const Browser('Brave', 'brave', 'brave'), app.url, profileDirectory(app.id, shared: app.shared));

  void _checkShared(WebApp app, List<WebApp> list) {
    if (!app.shared) return;
    final mine = wmClass(app, null).toLowerCase();
    for (final other in list) {
      if (other.id != app.id && other.shared && wmClass(other, null).toLowerCase() == mine) {
        throw Refused('"${other.name}" already opens this page with the browser\'s sign-in, and their windows '
            'could not be told apart. Keep this one\'s sign-in separate instead.');
      }
    }
  }

  void _writeEntry(WebApp app) => _write(
      desktopFile(app.id),
      utf8.encode(desktopEntry(id: app.id, name: app.name, host: app.url.host, wmClass: wmClass(app, findBrowser(env)))));

  void _writeIcons(String id, Map<int, Uint8List> icons) {
    for (final MapEntry(:key, :value) in icons.entries) {
      _write(iconFile(id, key), value);
    }
  }

  /// [icon] is a picture as fetched; none gives the default icon.
  WebApp add({required String name, required Uri url, required bool shared, List<int>? icon}) {
    final clean = cleanName(name);
    if (clean.isEmpty) throw Refused('Give the app a name.');
    final files = iconFiles(_composed(icon));
    return _locked(() {
      final list = apps();
      final app = WebApp(id: freeId(clean, url, list), name: clean, url: url, shared: shared);
      _checkShared(app, list);
      // Icons first: the desktop reads them when the entry appears.
      _writeIcons(app.id, files);
      _writeEntry(app);
      _save([...list, app]);
      return app;
    });
  }

  WebApp update(String id, {required String name, required Uri url, List<int>? icon}) {
    final clean = cleanName(name);
    if (clean.isEmpty) throw Refused('Give the app a name.');
    final files = icon == null ? null : iconFiles(_composed(icon));
    return _locked(() {
      final list = apps();
      final app = list.where((a) => a.id == id).firstOrNull;
      if (app == null) throw Refused('There is no app "$id".');
      app
        ..name = clean
        ..url = url;
      _checkShared(app, list);
      if (files != null) _writeIcons(id, files);
      _writeEntry(app);
      _save(list);
      return app;
    });
  }

  static img.Image _composed(List<int>? icon) {
    final picture = icon == null ? null : decodePicture(Uint8List.fromList(icon));
    return picture == null ? defaultIcon() : composeIcon(picture);
  }

  /// Refuses unless [path] is a plain folder directly inside Diecast's own
  /// profiles folder, reached through no link below the data folder.
  void guardData(String path) {
    Never no() => throw Refused('Not deleting $path: it is not Diecast\'s own data folder.');
    final id = path.substring(path.lastIndexOf('/') + 1);
    if (!validId(id) || path != profile(id)) no();
    for (final p in [root, profiles, path]) {
      if (FileSystemEntity.typeSync(p, followLinks: false) != FileSystemEntityType.directory) no();
    }
    final real = Directory(path).resolveSymbolicLinksSync();
    if (real != '${Directory(dataHome).resolveSymbolicLinksSync()}/diecast/profiles/$id') no();
  }

  /// A browser holds its data folder by a link "host-pid".
  bool isRunning(String id) {
    try {
      final target = Link('${profile(id)}/SingletonLock').targetSync();
      final pid = int.tryParse(target.substring(target.lastIndexOf('-') + 1));
      return pid != null && Directory('/proc/$pid').existsSync();
    } on FileSystemException {
      return false;
    }
  }

  Removal planRemoval(String id, {bool keepData = false}) {
    final app = find(id);
    if (app == null) throw Refused('There is no app "$id".');
    final files = [desktopFile(id), for (final s in iconSizes) iconFile(id, s)]
        .where((f) => FileSystemEntity.typeSync(f, followLinks: false) != FileSystemEntityType.notFound)
        .toList();
    final dir = profile(id);
    final has = !app.shared && FileSystemEntity.typeSync(dir, followLinks: false) != FileSystemEntityType.notFound;
    return Removal(app, files, has && !keepData ? dir : null);
  }

  void remove(Removal plan) => _locked(() {
        final id = plan.app.id;
        if (plan.data != null) {
          if (plan.data != profile(id)) throw Refused('Not deleting ${plan.data}.');
          guardData(plan.data!);
          if (isRunning(id)) throw Refused('Close ${plan.app.name} first: it is still running.');
          // Links inside are removed, never followed.
          Directory(plan.data!).deleteSync(recursive: true);
        }
        for (final f in [desktopFile(id), for (final s in iconSizes) iconFile(id, s)]) {
          if (FileSystemEntity.typeSync(f, followLinks: false) != FileSystemEntityType.notFound) File(f).deleteSync();
        }
        _save(apps().where((a) => a.id != id).toList());
      });

  /// Brave shows its analytics notice over a new profile's first window;
  /// an app's own profile starts with analytics off and nothing to announce.
  void _quietFirstRun(Browser browser, String dir) {
    final state = File('$dir/Local State');
    if (browser.appIdPrefix != 'brave' || state.existsSync()) return;
    state.writeAsStringSync(jsonEncode({
      'brave': {
        'p3a': {'enabled': false, 'notice_acknowledged': true}
      }
    }));
  }

  /// Starts the app in the browser and returns at once.
  Future<void> open(String id) async {
    final app = find(id);
    if (app == null) throw Refused('There is no app "$id".');
    final browser = findBrowser(env);
    if (browser == null) throw Refused(noBrowser);
    String? dir;
    if (!app.shared) {
      dir = profile(id);
      if (FileSystemEntity.typeSync(dir, followLinks: false) != FileSystemEntityType.directory) {
        Directory(dir).createSync(recursive: true);
      }
      // Sign-in data is for this user alone.
      await Process.run('chmod', ['700', profiles, dir]);
      _quietFirstRun(browser, dir);
    }
    // Another browser than last time names its windows differently.
    final entry = File(desktopFile(id));
    if (!entry.existsSync() || !entry.readAsStringSync().contains('\nStartupWMClass=${escapeValue(wmClass(app, browser))}\n')) {
      _writeEntry(app);
    }
    await Process.start(browser.path, browserArguments(app.url, id: id, dataDir: dir, env: env),
        mode: ProcessStartMode.detached);
  }
}
