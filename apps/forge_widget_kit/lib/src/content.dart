// What you type into widgets: to-do lists and notes, each in a file of its
// own under ~/.local/share/forge/widgets, readable only by you. Widgets showing
// the same list show the same file, and removing a widget leaves it there.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'files.dart';
import 'store.dart' show WidgetsStore;

/// "Work things" → "todo-work-things.json"; no name → "todo.json".
String contentName(String kind, String name, String ext) {
  var slug = name.trim().toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.length > 48) slug = slug.substring(0, 48);
  return slug.isEmpty ? '$kind.$ext' : '$kind-$slug.$ext';
}

class TodoItem {
  const TodoItem(this.id, this.text, this.done);
  final String id, text;
  final bool done;
}

/// One list. Every change re-reads the file and applies itself to it.
class TodoList extends ChangeNotifier {
  TodoList(this.file) {
    _watcher = watchFile(file, reload) as StreamSubscription<FileSystemEvent>?;
    reload();
  }

  static final _open = <String, TodoList>{};
  static TodoList of(String name) {
    final path = '${WidgetPaths.content}/${contentName('todo', name, 'json')}';
    return _open[path] ??= TodoList(File(path));
  }

  final File file;
  StreamSubscription<FileSystemEvent>? _watcher;
  List<TodoItem> items = const [];

  int get left => items.where((i) => !i.done).length;
  int get done => items.length - left;

  /// The whole document, unknown fields and all; null if it can't be read.
  Map<String, dynamic>? _read() {
    try {
      final j = jsonDecode(file.readAsStringSync());
      if (j is Map<String, dynamic> && (j['items'] == null || j['items'] is List)) return j;
    } on PathNotFoundException {
      return {'version': 1, 'items': <dynamic>[]};
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
    return null;
  }

  void reload() {
    final doc = _read();
    if (doc != null) _show(doc);
  }

  void _show(Map<String, dynamic> doc) {
    final next = [
      for (final e in (doc['items'] as List?) ?? const [])
        if (e is Map && e['id'] is String) TodoItem(e['id'] as String, '${e['text'] ?? ''}', e['done'] == true),
    ];
    final same = next.length == items.length && [for (var i = 0; i < next.length; i++) i].every((i) => next[i].id == items[i].id && next[i].text == items[i].text && next[i].done == items[i].done);
    if (same) return;
    items = next;
    notifyListeners();
  }

  void _change(void Function(List<dynamic> items) apply) {
    try {
      locked(file, () {
        var doc = _read();
        if (doc == null) {
          if (!setAside(file)) return;
          doc = {'version': 1, 'items': <dynamic>[]};
        }
        final list = List<dynamic>.of((doc['items'] as List?) ?? const []);
        apply(list);
        doc['items'] = list;
        writeByRename(file, const JsonEncoder.withIndent('  ').convert(doc), private: true);
        _show(doc);
      }, private: true);
    } catch (e) {
      stderr.writeln('${file.path}: $e');
    }
  }

  static int _at(List<dynamic> l, String id) => l.indexWhere((e) => e is Map && e['id'] == id);

  void add(String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    _change((l) => l.add({'id': WidgetsStore.newId(), 'text': t, 'done': false}));
  }

  void setDone(String id, bool done) => _change((l) {
        final i = _at(l, id);
        if (i >= 0) l[i] = {...(l[i] as Map), 'done': done};
      });

  /// Empty text removes the item.
  void rename(String id, String text) => _change((l) {
        final i = _at(l, id);
        if (i < 0) return;
        text.trim().isEmpty ? l.removeAt(i) : l[i] = {...(l[i] as Map), 'text': text.trim()};
      });

  void remove(String id) => _change((l) => l.removeWhere((e) => e is Map && e['id'] == id));

  /// Puts [id] where [before] is now; at the end if [before] is null.
  void move(String id, String? before) => _change((l) {
        final i = _at(l, id);
        if (i < 0 || id == before) return;
        final e = l.removeAt(i);
        final j = before == null ? -1 : _at(l, before);
        j < 0 ? l.add(e) : l.insert(j, e);
      });

  void clearDone() => _change((l) => l.removeWhere((e) => e is Map && e['done'] == true));

  @override
  void dispose() {
    _watcher?.cancel();
    super.dispose();
  }
}

/// One note, saved a moment after the last key.
class Note extends ChangeNotifier {
  Note(this.file) {
    _watcher = watchFile(file, reload) as StreamSubscription<FileSystemEvent>?;
    reload();
  }

  static final _open = <String, Note>{};
  static Note of(String name) {
    final path = '${WidgetPaths.content}/${contentName('note', name, 'txt')}';
    return _open[path] ??= Note(File(path));
  }

  final File file;
  StreamSubscription<FileSystemEvent>? _watcher;
  Timer? _save;
  String text = '';

  /// What the file held when this program last read or wrote it.
  String _disk = '';

  /// Null: there, but not readable as text.
  String? _read() {
    try {
      return file.readAsStringSync();
    } on PathNotFoundException {
      return '';
    } on FileSystemException {
      return null;
    }
  }

  void reload() {
    // What is being typed isn't replaced under the fingers.
    if (_save != null) return;
    final t = _read();
    if (t == null) return;
    _disk = t;
    if (t == text) return;
    text = t;
    notifyListeners();
  }

  void edit(String value) {
    if (value == text) return;
    text = value;
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 600), flush);
    notifyListeners();
  }

  void flush() {
    if (_save == null) return;
    _save!.cancel();
    _save = null;
    try {
      locked(file, () {
        final now = _read();
        if (now == null) {
          if (!setAside(file)) return;
        } else if (now != _disk && now != text && now.isNotEmpty) {
          // Changed by the other writer while being typed here: both are kept.
          writeByRename(File('${file.path}.other'), now, private: true);
        }
        writeByRename(file, text, private: true);
        _disk = text;
      }, private: true);
    } catch (e) {
      stderr.writeln('${file.path}: $e');
    }
  }

  @override
  void dispose() {
    flush();
    _watcher?.cancel();
    super.dispose();
  }
}
