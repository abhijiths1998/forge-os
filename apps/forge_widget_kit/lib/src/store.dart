// Forge widgets: what's placed where, and the edit mode.
//
// Kept in ~/.config/forge/widgets.json (its own file: dragging writes it
// often, and forge.toml would reload the compositor each time). Colours never
// live here; they come from theme.json like everywhere else.
//
//   {"version": 1,
//    "desktop": [{"id": "w1", "kind": "clock", "x": 40, "y": 24, "w": 320, "h": 170, "options": {...}}],
//    "board":   [{"id": "b1", "kind": "weather", "h": 200, "options": {...}}]}
//
// Desktop positions are logical px from the top-left of the area the panel
// leaves free; board widgets only keep a height (the board is one column).
//
// Two programs write it (the shell and the Widgets app). Each change is
// merged into what is on disk at that moment: only what this program changed
// since it last read the file goes in, so the other's changes, and fields and
// kinds this version doesn't know, stay as they are.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'files.dart';

const _lists = ['desktop', 'board'];

class WidgetSpec {
  WidgetSpec({required this.id, required this.kind, this.x = 0, this.y = 0, this.w = 300, this.h = 160, Map<String, dynamic>? options, Map<String, dynamic>? extra})
      : options = options ?? {},
        extra = extra ?? {};

  final String id;
  String kind;
  double x, y, w, h;
  final Map<String, dynamic> options;

  /// Fields this version doesn't know, written back as read.
  Map<String, dynamic> extra;

  Rect get rect => Rect.fromLTWH(x, y, w, h);

  T opt<T>(String key, T fallback) {
    final v = options[key];
    if (v is T) return v;
    // JSON numbers come back as int or double.
    if (fallback is double && v is num) return v.toDouble() as T;
    if (fallback is int && v is num) return v.round() as T;
    return fallback;
  }

  static const _known = {'id', 'kind', 'x', 'y', 'w', 'h', 'options'};

  factory WidgetSpec.fromJson(Map<String, dynamic> j) {
    double n(String k, double d) => j[k] is num ? (j[k] as num).toDouble() : d;
    return WidgetSpec(
      id: j['id'] is String ? j['id'] as String : WidgetsStore.newId(),
      kind: j['kind'] is String ? j['kind'] as String : 'clock',
      x: n('x', 0),
      y: n('y', 0),
      w: n('w', 300),
      h: n('h', 160),
      options: j['options'] is Map ? Map<String, dynamic>.from(j['options'] as Map) : {},
      extra: {for (final e in j.entries) if (!_known.contains(e.key)) e.key: e.value},
    );
  }

  Map<String, dynamic> toJson() => {
        ...extra,
        'id': id,
        'kind': kind,
        'x': x.round(),
        'y': y.round(),
        'w': w.round(),
        'h': h.round(),
        if (options.isNotEmpty) 'options': Map<String, dynamic>.of(options),
      };

  void _take(WidgetSpec o) {
    kind = o.kind;
    x = o.x;
    y = o.y;
    w = o.w;
    h = o.h;
    options
      ..clear()
      ..addAll(o.options);
    extra = o.extra;
  }
}

class WidgetsStore extends ChangeNotifier {
  WidgetsStore();
  static final WidgetsStore instance = WidgetsStore();

  File get file => File('${WidgetPaths.config}/forge/widgets.json');

  static int _n = 0;
  static String newId() => '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(_n++).toRadixString(36)}';

  List<WidgetSpec> desktop = [];
  List<WidgetSpec> board = [];

  /// No file yet: the desktop gets a starter set once its size is known.
  bool needsSeed = false;

  /// Desktop edit mode: the widget layer comes over the windows, cards move
  /// and resize, the gallery adds more.
  bool editing = false;

  /// A widget asked for its options (its "Choose a city" button): the desktop
  /// or the board shows the sheet and clears this.
  final optionsRequest = ValueNotifier<WidgetSpec?>(null);

  /// What the file held when last read or written, as this program writes it:
  /// the difference from it is what this program changed.
  Map<String, Map<String, Map<String, dynamic>>> _base = {};
  String _written = '';
  Timer? _save;
  StreamSubscription<FileSystemEvent>? _watcher;

  Future<void> load() async {
    final disk = _read(asideIfBad: true);
    if (disk == null) {
      needsSeed = !file.existsSync();
      desktop = [];
      board = _defaultBoard();
      _base = _snapshot();
    } else {
      _merge(disk);
      _base = _snapshot();
    }
    _watcher ??= watchFile(file, reload) as StreamSubscription<FileSystemEvent>?;
  }

  /// The file's contents; null if there is none or it can't be understood.
  Map<String, dynamic>? _read({bool asideIfBad = false}) {
    String text;
    try {
      text = file.readAsStringSync();
    } on PathNotFoundException {
      return null;
    } on FileSystemException {
      if (asideIfBad) setAside(file);
      return null;
    }
    try {
      final j = jsonDecode(text);
      if (j is Map<String, dynamic> && _lists.every((k) => j[k] == null || j[k] is List)) {
        _written = text;
        return j;
      }
    } on FormatException {
      // Below.
    }
    if (asideIfBad) setAside(file);
    return null;
  }

  /// Edits from elsewhere (the Widgets app, a text editor) show up live. A
  /// file caught half written is left for the next event.
  @visibleForTesting
  void reload() {
    String text;
    try {
      text = file.readAsStringSync();
    } on FileSystemException {
      return;
    }
    if (text == _written) return;
    final disk = _read();
    if (disk == null) return;
    final theirs = _parsed(disk);
    _merge(disk);
    _base = theirs;
    notifyListeners();
  }

  /// Saves a moment after the last change (drags change it every frame).
  void changed() {
    notifyListeners();
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 400), flush);
  }

  /// Writes now.
  void flush() {
    _save?.cancel();
    _save = null;
    final before = jsonEncode(_snapshot());
    try {
      locked(file, () {
        var disk = _read();
        if (disk == null && file.existsSync() && !setAside(file)) return;
        final Map<String, dynamic> out;
        if (disk == null) {
          out = {'version': 1, for (final k in _lists) k: [for (final w in _list(k)) w.toJson()]};
        } else {
          out = _merge(disk);
        }
        final text = const JsonEncoder.withIndent('  ').convert(out);
        writeByRename(file, text);
        _written = text;
        _base = _snapshot();
      });
    } catch (e) {
      stderr.writeln('widgets.json: $e');
    }
    // The other writer's changes came in with the merge.
    if (jsonEncode(_snapshot()) != before) notifyListeners();
  }

  List<WidgetSpec> _list(String k) => k == 'desktop' ? desktop : board;

  Map<String, Map<String, Map<String, dynamic>>> _snapshot() => {
        for (final k in _lists) k: {for (final w in _list(k)) w.id: w.toJson()},
      };

  /// An entry's id; one without is told apart by where it stands.
  static String _id(Map e, String list, int i) => e['id'] is String ? e['id'] as String : 'at-$list-$i';

  static Map<String, Map<String, Map<String, dynamic>>> _parsed(Map<String, dynamic> disk) => {
        for (final k in _lists)
          k: {
            for (final (i, e) in ((disk[k] as List?) ?? const []).indexed)
              if (e is Map) _id(e, k, i): WidgetSpec.fromJson({...e.cast<String, dynamic>(), 'id': _id(e, k, i)}).toJson(),
          },
      };

  /// Puts this program's changes into [disk], takes the result as what is
  /// placed (the same objects stay: the editor holds them), and returns it.
  Map<String, dynamic> _merge(Map<String, dynamic> disk) {
    final out = Map<String, dynamic>.of(disk);
    out['version'] ??= 1;
    for (final k in _lists) {
      final base = _base[k] ?? const {};
      final mine = {for (final w in _list(k)) w.id: w};
      final merged = <Object?>[];
      final seen = <String>{};
      for (final (i, e) in ((disk[k] as List?) ?? const []).indexed) {
        if (e is! Map) {
          merged.add(e);
          continue;
        }
        final id = _id(e, k, i);
        seen.add(id);
        final entry = {...e.cast<String, dynamic>(), 'id': id};
        final m = mine[id];
        if (m == null) {
          // Gone here: removed by this program, or new in the file.
          if (!base.containsKey(id)) merged.add(entry);
          continue;
        }
        _apply(entry, base[id] ?? const {}, m.toJson());
        merged.add(entry);
      }
      // What only this program has is new, unless the file dropped it.
      for (final w in _list(k)) {
        if (!seen.contains(w.id) && !base.containsKey(w.id)) merged.add(w.toJson());
      }
      _reorder(merged, base.keys.toList(), [for (final w in _list(k)) w.id]);
      out[k] = merged;
      final next = <WidgetSpec>[];
      for (final e in merged) {
        if (e is! Map) continue;
        final read = WidgetSpec.fromJson(e.cast<String, dynamic>());
        final old = mine[read.id];
        next.add(old == null ? read : (old.._take(read)));
      }
      k == 'desktop' ? desktop = next : board = next;
    }
    return out;
  }

  /// Copies into [entry] the fields that differ between [was] and [now].
  static void _apply(Map<String, dynamic> entry, Map<String, dynamic> was, Map<String, dynamic> now) {
    bool same(Map a, Map b, String k) => a.containsKey(k) == b.containsKey(k) && jsonEncode(a[k]) == jsonEncode(b[k]);
    for (final k in {...was.keys, ...now.keys}) {
      if (k == 'options' || same(was, now, k)) continue;
      now.containsKey(k) ? entry[k] = now[k] : entry.remove(k);
    }
    final a = (was['options'] as Map?) ?? const {}, b = (now['options'] as Map?) ?? const {};
    final changed = {...a.keys, ...b.keys}.where((k) => !same(a, b, k as String)).toList();
    if (changed.isEmpty) return;
    final options = entry['options'] is Map ? Map<String, dynamic>.from(entry['options'] as Map) : <String, dynamic>{};
    for (final k in changed) {
      b.containsKey(k) ? options[k as String] = b[k] : options.remove(k);
    }
    options.isEmpty ? entry.remove('options') : entry['options'] = options;
  }

  /// If this program moved widgets around (the board's arrows), its order
  /// wins for those; everything else keeps its place.
  static void _reorder(List<Object?> merged, List<String> was, List<String> now) {
    final common = now.where(was.contains).toList();
    final before = was.where(common.contains).toList();
    if (common.join('\n') == before.join('\n')) return;
    final slots = [
      for (final (i, e) in merged.indexed)
        if (e is Map && now.contains(e['id'])) i,
    ];
    final byId = {for (final i in slots) (merged[i] as Map)['id']: merged[i]};
    final ordered = now.where(byId.containsKey).toList();
    for (final (n, i) in slots.indexed) {
      merged[i] = byId[ordered[n]];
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
    // The other writer got there first.
    if (file.existsSync()) {
      reload();
      return;
    }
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

  @override
  void dispose() {
    if (_save != null) flush();
    _watcher?.cancel();
    super.dispose();
  }

  static List<WidgetSpec> _defaultBoard() => [
        WidgetSpec(id: newId(), kind: 'clock', h: 150),
        WidgetSpec(id: newId(), kind: 'system', h: 220),
        WidgetSpec(id: newId(), kind: 'thermal', h: 170),
        WidgetSpec(id: newId(), kind: 'storage', h: 150),
      ];
}
