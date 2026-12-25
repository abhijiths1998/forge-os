// Forge widgets: what's placed where, and the edit mode.
//
// Kept in ~/.config/forge/widgets.json (the shell's own file: dragging
// writes it often, and forge.toml would reload the compositor each time).
// Colours never live here; they come from theme.json like everywhere else.
//
//   {"version": 1,
//    "desktop": [{"id": "w1", "kind": "clock", "x": 40, "y": 24, "w": 320, "h": 170, "options": {...}}],
//    "board":   [{"id": "b1", "kind": "weather", "h": 200, "options": {...}}]}
//
// Desktop positions are logical px from the top-left of the area the panel
// leaves free; board widgets only keep a height (the board is one column).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

class WidgetSpec {
  WidgetSpec({required this.id, required this.kind, this.x = 0, this.y = 0, this.w = 300, this.h = 160, Map<String, dynamic>? options})
      : options = options ?? {};

  final String id;
  final String kind;
  double x, y, w, h;
  final Map<String, dynamic> options;

  Rect get rect => Rect.fromLTWH(x, y, w, h);

  T opt<T>(String key, T fallback) {
    final v = options[key];
    if (v is T) return v;
    // JSON numbers come back as int or double.
    if (fallback is double && v is num) return v.toDouble() as T;
    if (fallback is int && v is num) return v.round() as T;
    return fallback;
  }

  factory WidgetSpec.fromJson(Map<String, dynamic> j) => WidgetSpec(
        id: j['id'] as String? ?? WidgetsStore.newId(),
        kind: j['kind'] as String? ?? 'clock',
        x: (j['x'] as num?)?.toDouble() ?? 0,
        y: (j['y'] as num?)?.toDouble() ?? 0,
        w: (j['w'] as num?)?.toDouble() ?? 300,
        h: (j['h'] as num?)?.toDouble() ?? 160,
        options: (j['options'] as Map?)?.cast<String, dynamic>() ?? {},
      );

  Map<String, dynamic> toJson() => {'id': id, 'kind': kind, 'x': x.round(), 'y': y.round(), 'w': w.round(), 'h': h.round(), if (options.isNotEmpty) 'options': options};
}

class WidgetsStore extends ChangeNotifier {
  WidgetsStore._();
  static final WidgetsStore instance = WidgetsStore._();

  static File get file {
    final config = Platform.environment['XDG_CONFIG_HOME'] ?? '${Platform.environment['HOME']}/.config';
    return File('$config/forge/widgets.json');
  }

  static int _n = 0;
  static String newId() => '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(_n++).toRadixString(36)}';

  List<WidgetSpec> desktop = [];
  List<WidgetSpec> board = [];

  /// No file yet: the desktop gets a starter set once its size is known.
  bool needsSeed = false;

  /// Desktop edit mode: the widget layer comes over the windows, cards move
  /// and resize, the gallery adds more.
  bool editing = false;

  String _written = '';
  Timer? _save;

  Future<void> load() async {
    try {
      final text = await file.readAsString();
      _apply(text);
    } on FileSystemException {
      needsSeed = true;
      board = _defaultBoard();
    } catch (e) {
      stderr.writeln('widgets.json: $e (keeping the defaults)');
      board = _defaultBoard();
    }
    _watch();
  }

  void _apply(String text) {
    final j = jsonDecode(text) as Map<String, dynamic>;
    List<WidgetSpec> list(String k) => [for (final e in (j[k] as List? ?? const [])) if (e is Map) WidgetSpec.fromJson(e.cast<String, dynamic>())];
    desktop = list('desktop');
    board = list('board');
    _written = text;
  }

  /// Edits from elsewhere (Forge Settings, a text editor) show up live.
  void _watch() {
    final dir = file.parent;
    if (!dir.existsSync()) dir.createSync(recursive: true);
    dir.watch().listen((e) async {
      if (!e.path.endsWith('/widgets.json') && !(e is FileSystemMoveEvent && (e.destination ?? '').endsWith('/widgets.json'))) return;
      try {
        final text = await file.readAsString();
        if (text == _written) return;
        _apply(text);
        notifyListeners();
      } catch (_) {}
    });
  }

  /// Saves a moment after the last change (drags change it every frame).
  void changed() {
    notifyListeners();
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 400), _write);
  }

  Future<void> _write() async {
    final text = const JsonEncoder.withIndent('  ').convert({
      'version': 1,
      'desktop': [for (final w in desktop) w.toJson()],
      'board': [for (final w in board) w.toJson()],
    });
    _written = text;
    try {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(text);
      await tmp.rename(file.path);
    } catch (e) {
      stderr.writeln('widgets.json: $e');
    }
  }

  void setEditing(bool on) {
    if (editing == on) return;
    editing = on;
    notifyListeners();
  }

  void remove(WidgetSpec w) {
    desktop.remove(w);
    board.remove(w);
    changed();
  }

  /// The starter desktop for a free area of `size`: the big clock, centred,
  /// its top 150 from the screen's (below a 50 px panel). Everything else is
  /// off until added.
  void seed(Size size) {
    if (!needsSeed) return;
    needsSeed = false;
    final w = size.width < 792 ? size.width - 32 : 760.0;
    desktop = [WidgetSpec(id: newId(), kind: 'bigclock', x: (size.width - w) / 2, y: 100, w: w, h: 200, options: {'center': true})];
    changed();
  }

  /// Counts changes, for the desktop's rebuild check.
  int revision = 0;

  @override
  void notifyListeners() {
    revision++;
    super.notifyListeners();
  }

  static List<WidgetSpec> _defaultBoard() => [
        WidgetSpec(id: newId(), kind: 'clock', h: 150),
        WidgetSpec(id: newId(), kind: 'system', h: 220),
        WidgetSpec(id: newId(), kind: 'thermal', h: 170),
        WidgetSpec(id: newId(), kind: 'storage', h: 150),
      ];
}
