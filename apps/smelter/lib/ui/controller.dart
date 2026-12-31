// What the window is showing, and the work behind its buttons. The slow parts
// run in another isolate or process, so the window keeps drawing.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart' show windowChrome;

import '../core/base.dart';
import '../core/desktop.dart';
import '../core/inspect.dart';
import '../core/install.dart';

enum Stage { home, reading, package, working, done, failed, sheet }

const _native = MethodChannel('smelter/native');

class Controller extends ChangeNotifier {
  Controller(this.env, {this.fetch = httpGet, this.inspector = inspect, Connect? connect})
      : engine = connect == null ? Engine(env) : Engine(env, connect: connect) {
    _native.setMethodCallHandler((call) async {
      if (call.method == 'drop' && stage != Stage.working) {
        final files = (call.arguments as List).cast<String>();
        if (files.isNotEmpty) await openFile(files.first);
      }
    });
    refresh();
  }

  final Env env;
  final Engine engine;

  /// Ends a window that a menu entry opened only to ask or to start.
  Future<void> Function() quit = () => windowChrome('close');
  final Future<String> Function(Uri) fetch;
  final Future<Info> Function(String, Env) inspector;

  Stage stage = Stage.home;
  Info? info;
  Manifest? result;
  String error = '';

  /// What is being done, its output, and notes under a finished page.
  String doing = '';
  final List<String> log = [];
  String note = '';

  /// Box folders of the app just removed, until the user says what to do.
  final leftovers = <Leftover>[];
  List<Manifest> installed = [];

  /// The app the first-open sheet is about, what is in the way of acting on
  /// it, and how often it was tried (each try gets a fresh password field).
  Manifest? asking;
  String sheetProblem = '';
  bool blocked = false, deciding = false, started = false;
  int attempt = 0;

  /// The sheet was opened from the app's own menu entry: leave once it starts.
  bool _fromMenu = false;

  /// null: not asked; empty: nothing there.
  List<Alternative>? aur;
  bool askingAur = false;

  void refresh() {
    installed = engine.list();
    notifyListeners();
  }

  void home() {
    if (stage == Stage.working) return;
    stage = Stage.home;
    info = null;
    result = null;
    asking = null;
    started = false;
    note = '';
    refresh();
  }

  /// Back from an error to the package's page, or home.
  void back() {
    if (stage == Stage.failed && info != null) {
      stage = Stage.package;
      notifyListeners();
    } else {
      home();
    }
  }

  Future<void> chooseFile() async {
    try {
      final path = await _native.invokeMethod<String>('chooseFile');
      if (path != null) await openFile(path);
    } on MissingPluginException {
      // Tests.
    }
  }

  Future<void> openFile(String path) async {
    if (stage == Stage.working || stage == Stage.reading) return;
    stage = Stage.reading;
    doing = path.split('/').last;
    info = null;
    result = null;
    asking = null;
    started = false;
    _fromMenu = false;
    aur = null;
    note = '';
    leftovers.clear();
    notifyListeners();
    try {
      info = await inspector(path, env);
      result = engine.find(info!.id);
      stage = Stage.package;
    } on Refused catch (e) {
      _fail(e.reason);
    } on FileSystemException catch (e) {
      _fail('${e.message}: ${clean(e.path, 200)}');
    } catch (e) {
      _fail('Smelter could not read this file. ${clean('$e', 200)}');
    }
    notifyListeners();
  }

  void _fail(String reason) {
    error = reason;
    stage = Stage.failed;
  }

  Future<void> _work(String what, Future<void> Function(void Function(String)) job) async {
    stage = Stage.working;
    doing = what;
    log.clear();
    note = '';
    leftovers.clear();
    notifyListeners();
    try {
      await job((line) {
        log.add(line);
        if (log.length > 200) log.removeAt(0);
        notifyListeners();
      });
    } on Refused catch (e) {
      _fail(e.reason);
    } catch (e) {
      _fail('It did not work. ${clean('$e', 300)}');
    }
    installed = engine.list();
    notifyListeners();
  }

  Future<void> install(String choice) async {
    await _work('Installing ${info!.name}', (say) async {
      result = await engine.install(info!, say, choice: choice);
      note = log.where((l) => l.startsWith('Note:')).join(' ');
      stage = Stage.done;
    });
    if (stage == Stage.done && result?.access == '') await ask(result!);
  }

  /// The folder the sheet offers, by what the app says it is for.
  String get folder {
    var cats = const <String>{};
    try {
      cats = (parseDesktop(File(engine.desktopFile(asking!.id)).readAsStringSync())['Categories'] ?? '').split(';').toSet();
    } on FileSystemException {
      // Documents, then.
    }
    if (cats.contains('Video')) return 'videos';
    if (cats.contains('Audio')) return 'music';
    if (cats.contains('AudioVideo')) return 'videos';
    if (cats.contains('Graphics')) return 'pictures';
    if (cats.contains('Network')) return 'downloads';
    return 'documents';
  }

  /// Shows the sheet for [m].
  Future<void> ask(Manifest m) async {
    asking = m;
    result = m;
    sheetProblem = '';
    blocked = false;
    deciding = false;
    attempt++;
    stage = Stage.sheet;
    notifyListeners();
    try {
      await engine.ready(m);
    } on Refused catch (e) {
      sheetProblem = e.reason;
      blocked = true;
    } catch (e) {
      sheetProblem = clean('$e', 300);
      blocked = true;
    }
    notifyListeners();
  }

  Future<void> decide({required bool full, Set<String> give = const {}, Uint8List? password}) async {
    final m = asking;
    if (m == null || deciding || blocked) {
      password?.fillRange(0, password.length, 0);
      return;
    }
    deciding = true;
    sheetProblem = full ? 'Checking your password' : '';
    final chosen = folder;
    notifyListeners();
    try {
      final decided = await engine.decide(m, full: full, give: give, folder: chosen, password: password);
      installed = engine.list();
      await engine.open(decided);
      if (_fromMenu) {
        await quit();
      }
      result = decided;
      started = true;
      note = full ? 'Starting it with full access.' : 'Starting it in its box.';
      stage = Stage.done;
    } on Refused catch (e) {
      sheetProblem = e.reason;
      attempt++;
    } catch (e) {
      sheetProblem = 'It did not work. ${clean('$e', 200)}';
      attempt++;
    }
    deciding = false;
    notifyListeners();
  }

  Future<void> trash() async {
    final m = asking!;
    await _work('Removing ${m.name}', (say) async {
      final said = await engine.trash(m, say, left: leftovers.add);
      stage = Stage.home;
      info = null;
      result = null;
      asking = null;
      note = [said, ..._toTell()].join(' ');
    });
  }

  /// From the app's menu entry, before it was decided.
  Future<void> openInstalled(String id) async {
    final m = validId(id) ? engine.find(id) : null;
    if (m == null) {
      _fail('Smelter has not installed this.');
      notifyListeners();
      return;
    }
    _fromMenu = true;
    await open(m);
  }

  /// Installs what the file needs, then reads it again.
  Future<void> installNeeded() async {
    final wanted = info!.needs, path = info!.path;
    var done = false;
    await _work('Installing Wine', (say) async {
      await engine.installTool(wanted, say);
      done = true;
    });
    if (!done) return;
    stage = Stage.home;
    await openFile(path);
  }

  Future<void> installAlternative(Alternative a) => _work('Installing ${a.name} from ${a.source}', (say) async {
        result = await engine.installAlternative(info!, a, say);
        stage = Stage.done;
      });

  Future<void> remove(Manifest m, {bool deleteData = false}) => _work('Removing ${m.name}', (say) async {
        await engine.remove(m.id, say, deleteData: deleteData, left: leftovers.add);
        stage = Stage.home;
        info = null;
        result = null;
        note = ['${m.name} was removed.', ..._toTell()].join(' ');
      });

  /// What a removal said that should outlast it. Box folders have their own offer.
  Iterable<String> _toTell() =>
      log.where((l) => l.startsWith('Note:') || (l.startsWith('Your files') && !l.startsWith('Your files from its box')));

  void keepLeftover(Leftover l) {
    leftovers.remove(l);
    notifyListeners();
  }

  void deleteLeftover(Leftover l) {
    leftovers.remove(l);
    try {
      engine.deleteLeftover(l);
      note = 'The files ${l.name} saved in its box were deleted.';
    } on Refused catch (e) {
      note = e.reason;
    } on FileSystemException {
      note = 'Not everything could be deleted. What is left is in ${l.path}.';
    }
    notifyListeners();
  }

  Future<void> open(Manifest m) async {
    try {
      await engine.open(m);
      note = 'Starting ${m.name}.';
      if (_fromMenu) await quit();
    } on Undecided {
      return ask(m);
    } catch (e) {
      note = '$e';
    }
    notifyListeners();
  }

  Future<void> askTheAur() async {
    askingAur = true;
    notifyListeners();
    try {
      aur = await askAur(info!.package, fetch);
    } catch (_) {
      note = 'The AUR could not be reached.';
    }
    askingAur = false;
    notifyListeners();
  }
}
