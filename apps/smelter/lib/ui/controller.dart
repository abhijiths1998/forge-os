// What the window is showing, and the work behind its buttons. The slow parts
// run in another isolate or process, so the window keeps drawing.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/base.dart';
import '../core/inspect.dart';
import '../core/install.dart';

enum Stage { home, reading, package, working, done, failed }

const _native = MethodChannel('smelter/native');

class Controller extends ChangeNotifier {
  Controller(this.env, {this.fetch = httpGet, this.inspector = inspect}) : engine = Engine(env) {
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
  List<Manifest> installed = [];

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
    aur = null;
    note = '';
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

  Future<void> install(String choice) => _work('Installing ${info!.name}', (say) async {
        result = await engine.install(info!, say, choice: choice);
        note = log.where((l) => l.startsWith('Note:')).join(' ');
        stage = Stage.done;
      });

  Future<void> installAlternative(Alternative a) => _work('Installing ${a.name} from ${a.source}', (say) async {
        result = await engine.installAlternative(info!, a, say);
        stage = Stage.done;
      });

  Future<void> remove(Manifest m, {bool deleteData = false}) => _work('Removing ${m.name}', (say) async {
        await engine.remove(m.id, say, deleteData: deleteData);
        final kept = log.where((l) => l.startsWith('Your files')).firstOrNull;
        stage = Stage.home;
        info = null;
        result = null;
        note = '${m.name} was removed.${kept == null ? '' : ' $kept'}';
      });

  Future<void> open(Manifest m) async {
    try {
      await engine.open(m);
      note = 'Starting ${m.name}.';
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
