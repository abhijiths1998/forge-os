// An open document: its engine, and what the engine has said about it (size,
// cursor, selection, cell, states, comments, dialog windows). The views
// listen; nothing here draws.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';

import '../engine/engine.dart';
import 'deck.dart';
import 'deck_session.dart';
import 'fidelity.dart';
import 'chart_data.dart';
import 'fields.dart';
import 'csv.dart';
import 'sheet_ops.dart';
import 'sheet_uno.dart';
import 'files.dart';
import 'author.dart';
import 'fonts.dart';
import 'tiles.dart';

/// A LibreOffice window we have no dialog of our own for.
class LoWindow {
  LoWindow(this.id, this.title);
  final int id;
  String title;
  int width = 0, height = 0;
  String type = 'dialog';
}

/// Rectangles are in twips of the current part.
List<Rect> parseRects(String s) {
  final out = <Rect>[];
  for (final part in s.split(';')) {
    final n = [for (final m in RegExp(r'-?\d+').allMatches(part)) int.parse(m[0]!)];
    if (n.length >= 4) out.add(Rect.fromLTWH(n[0] * 1.0, n[1] * 1.0, n[2] * 1.0, n[3] * 1.0));
  }
  return out;
}

const csvOriginal = 'csv/original', csvBase = 'csv/base';

class DocSession extends ChangeNotifier {
  DocSession._(this.engine, this.recovery, this.kind, this.path);

  Engine engine;
  final Recovery recovery;
  DocKind kind;

  /// Where it is saved; null for one never saved.
  String? path;

  /// The document's fonts that are not installed, and what draws them.
  FontUse fontUse = const FontUse();

  /// Shown once, until put away.
  String? fontNote;

  void dismissFontNote() {
    fontNote = null;
    _changed();
  }

  /// The columns of a .csv kept as words because a number would lose
  /// something of them, and what to say of it. Shown until put away.
  ({List<int> columns, String text})? csvNote;

  void dismissCsvNote() {
    csvNote = null;
    _changed();
  }

  Future<void> useAsNumbers(List<int> columns) async {
    csvNote = null;
    try {
      await wordsToNumbers(engine, columns, csv!.asNumber);
      touched();
    } on StepError catch (e) {
      tell(e.message);
    }
    _changed();
  }

  /// The format it came in, for warnings.
  String format = '';

  /// What opened it; every copy written of it is locked with the same.
  String password = '';

  String get title => path == null ? untitled : path!.split('/').last;
  String untitled = 'Untitled';

  /// The title as shown, saying when the file is not to be written over.
  String get label => readOnly == null ? title : '$title (Read only)';

  /// Why [path] is not written over, as of opening or the last look.
  String? readOnly;

  FileStamp? _stamp;
  FileLock? _lock;
  bool _toldOfChange = false;

  double width = 0, height = 0; // twips
  List<String> parts = [];

  /// Each slide's own id, which stays with it through renaming and moving.
  List<String> partIds = [];
  int part = 0;
  bool notesMode = false;

  Rect? cursor;
  bool cursorVisible = false;
  List<Rect> selection = [];
  Rect? graphic;
  Rect? cell;
  int cellColumn = 0, cellRow = 0;
  String cellAddress = '', cellFormula = '';

  /// The words of the cells LibreOffice's own clipboard holds, so that pasting
  /// their values takes them from there, whole.
  String? held;

  /// A short word from the app in the status bar, gone after a few seconds.
  String note = '';
  Timer? _noted;
  void tell(String text) {
    note = text;
    _noted?.cancel();
    _noted = Timer(const Duration(seconds: 6), () {
      note = '';
      if (!closed) notifyListeners();
    });
    notifyListeners();
  }

  /// Which sheets are protected, as far as it has been asked; and whether the
  /// person has been told that typing into one does nothing.
  final protectedSheets = <int, bool>{};
  bool toldProtected = false;

  /// Counted up when entry rules are changed, so that a list is asked anew.
  int ruleStamp = 0;

  /// Opens the selected cell's list (false if it has none), and where its
  /// arrow stands in the view (see ui/sheet_list.dart).
  bool Function()? openList;
  Rect? listArrow;

  /// `.uno:Command` to its latest state.
  final states = <String, String>{};
  List<Map<String, Object?>> comments = [];
  List<Map<String, Object?>> changes = [];
  final windows = <int, LoWindow>{};

  /// Pictures of LibreOffice's dialogs, and of slides (the slide list and the
  /// presentation).
  final windowPictures = <int, ui.Image>{};
  final thumbnails = <int, ui.Image>{};
  void Function(List<Object?> menu)? onContextMenu;
  bool searchFailed = false;
  bool needsPassword = false;

  /// Set when the engine has died.
  bool crashed = false;
  bool closed = false;

  /// LibreOffice has said this document was unchanged.
  bool _wasClean = false;

  /// Edits since the last save, and since the last recovery copy.
  bool modified = false;
  bool _unsavedCopy = false;
  bool _saving = false;
  Timer? _autosave, _soon;

  /// The file this document was opened from, and what of it a save would not
  /// keep (null if it could not be looked into). Settled soon after opening.
  String? original;
  Future<List<String>?> losses = Future.value(const []);

  /// How the .csv this came from is written (csv.dart).
  Csv? csv;

  /// The user has been told of [losses] for a copy, and for [original] itself.
  bool toldOfLosses = false, gaveUpOriginal = false;

  /// The copy of the file as it was opened, if there was one.
  String? _openedCopy;

  /// A presentation's transitions (deck.dart); null for other kinds.
  Deck? deck;
  late final EngineSpec spec;
  void _setSpec(EngineSpec value) => spec = value;

  late final TileStore tiles = TileStore(engine.pid);
  final _subscriptions = <StreamSubscription<Object?>>[];

  /// Opens [source] (a file of the user's), a new document of [kind], or the
  /// copy a [recover] left behind. Throws with a sentence for the user.
  /// [template] is a file a new document begins as: only a copy of it is
  /// touched, and the document has no path of its own.
  static Future<DocSession> open(EngineSpec spec,
      {String? source, DocKind? kind, String? template, Recovery? recover, String password = ''}) async {
    final recovery = recover ?? await Recovery.create();
    final String load;
    var path = source;
    FileStamp? stamp;
    if (recover != null) {
      load = recover.copyName!;
      path = recover.original;
    } else if (source != null) {
      load = await recovery.bringIn(source);
      // Of the bytes as they came: a presentation's copy is written into next.
      stamp = await FileStamp.of(source, contents: '${recovery.directory.path}/$load');
    } else if (template != null) {
      if (!File(template).existsSync()) {
        await recovery.remove();
        throw StateError('The template is not installed.');
      }
      load = await recovery.bringIn(template);
    } else {
      load = 'private:factory/${switch (kind!) {
        DocKind.text => 'swriter',
        DocKind.sheet => 'scalc',
        DocKind.slides => 'simpress',
        DocKind.drawing => 'sdraw',
      }}';
    }
    // A .csv is read as it is written, from a copy named as the file is: the
    // sheet's tab takes that name.
    Csv? csv;
    var engineFile = load;
    var filter = '';
    var decimals = const <(int, int, int, int)>[];
    var kept = const <int, String>{};
    final table = path != null && path.toLowerCase().endsWith('.csv') && File(path).existsSync();
    if (table) csv = Csv.read(File(path).readAsBytesSync());
    if (table && recover == null) {
      var name = path.split('/').last;
      name = name.substring(0, name.length - 4).replaceAll(RegExp(r"[\[\]*?:/\\']"), ' ').trim();
      if (name.length > 31) name = name.substring(0, 31);
      if (name.isEmpty) name = 'Sheet1';
      Directory('${recovery.directory.path}/csv').createSync();
      final bytes = File('${recovery.directory.path}/$load').readAsBytesSync();
      // Kept as it was: what nobody changes is saved from it.
      File('${recovery.directory.path}/$csvOriginal').writeAsBytesSync(bytes);
      File('${recovery.directory.path}/csv/$name.csv').writeAsBytesSync(csv!.forEngine(bytes));
      engineFile = 'csv/${Uri.encodeComponent(name)}.csv';
      final look = csv.look(bytes);
      filter = csv.importOptions(look.text);
      decimals = look.decimals;
      kept = look.kept;
    }
    // Before the engine has the file: the slides are named in its copy.
    Deck? deck;
    final from = source ?? template;
    if (from != null && recover == null && deckFormats.contains(from.split('.').last.toLowerCase())) {
      deck = Deck.prepare(File('${recovery.directory.path}/$load'));
    }
    final engine = await Engine.start(spec, recovery.directory, engineFile, password: password, filter: filter);
    final loaded = Completer<int>();
    var askedPassword = false;
    final session = DocSession._(engine, recovery, kind ?? DocKind.text, path).._setSpec(spec);
    session._subscriptions.add(engine.events.listen((e) {
      if (e['ev'] == 'loaded' && !loaded.isCompleted) {
        // Before the next event, which already depends on it.
        session.kind = DocKind.values[(e['type'] as int).clamp(0, 3)];
        if (session.kind == DocKind.slides) {
          final kept = File('${recovery.directory.path}/$deckFile');
          session.deck = deck ?? (recover != null && kept.existsSync() ? Deck.fromJson(kept.readAsStringSync()) : Deck(owns: from == null && recover == null));
        }
        loaded.complete(e['type'] as int);
      }
      if (e['ev'] == 'password') askedPassword = true;
      if ((e['ev'] == 'failed' || e['ev'] == 'exit') && !loaded.isCompleted) {
        loaded.completeError(askedPassword ? const PasswordNeeded() : StateError('${e['error'] ?? 'the engine stopped'}'));
      }
      session._event(e);
    }));
    session._subscriptions.add(engine.tiles.listen(session._tile));
    try {
      await loaded.future.timeout(const Duration(minutes: 2));
    } catch (e) {
      engine.kill();
      if (recover == null) await recovery.remove();
      rethrow;
    }
    session.password = password;
    session.csv = csv;
    if (table && recover == null) {
      if (decimals.isNotEmpty) await keepDecimals(engine, decimals, comma: csv!.decimalComma);
      // What LibreOffice writes of it untouched, to tell later what changed.
      if (await engine.save('base.csv', 'csv', csv!.exportOptions) == null) {
        File('${recovery.directory.path}/base.csv').renameSync('${recovery.directory.path}/$csvBase');
      }
    }
    if (kept.isNotEmpty) {
      final note = keptNote(kept);
      if (firstTelling('$path#csv', note)) session.csvNote = (columns: kept.keys.toList()..sort(), text: note);
    }
    session.format = (source ?? recover?.original ?? '').split('.').last.toLowerCase();
    if (recover != null) {
      session.untitled = recover.title;
      session.modified = true;
    } else if (source == null) {
      session.untitled = switch (session.kind) {
        DocKind.text => 'Untitled document',
        DocKind.sheet => 'Untitled sheet',
        DocKind.slides => 'Untitled presentation',
        DocKind.drawing => 'Untitled drawing',
      };
    }
    if (path != null) {
      // A recovered document was read from the file when it was first opened.
      session._stamp = recover != null ? recover.stamp : stamp;
      recovery.stamp = session._stamp;
      session._hold(path);
    }
    await recovery.describe(original: path, title: session.title);
    live.add(session);
    session.sign();
    await session.refreshLanguage();
    // From the file as it came, before anything writes it again.
    if (from != null || recover != null) {
      if (session.format == 'docx' || session.format == 'docm') {
        session._dateCodes = dateCodes(File('${recovery.directory.path}/$load'));
      }
      session.fontUse = await FontUse.read(File('${recovery.directory.path}/$load'));
      final note = session.fontUse.note;
      if (note != null && firstTelling(path, note)) session.fontNote = note;
    }
    // Before anything is changed, so that only what opening and saving loses
    // by itself is found.
    session.original = path;
    final opened = recover == null ? source == null ? null : '${recovery.directory.path}/$load' : path;
    session._openedCopy = opened;
    if (opened != null && ooxml.contains(session.format) && File(opened).existsSync()) {
      session.losses = session._findLosses(spec, opened, password);
    }
    session._autosave = Timer.periodic(const Duration(seconds: 30), (_) => session.autosave());
    return session;
  }

  String get nativeExtension => switch (kind) {
        DocKind.text => 'odt',
        DocKind.sheet => 'ods',
        DocKind.slides => 'odp',
        DocKind.drawing => 'odg',
      };

  String get officeExtension => switch (kind) {
        DocKind.text => 'docx',
        DocKind.sheet => 'xlsx',
        DocKind.slides => 'pptx',
        DocKind.drawing => 'odg',
      };

  void _changed() {
    if (!closed) notifyListeners();
  }

  /// The person's edits, counted.
  int _edits = 0, _savedEdits = -1;
  DateTime _savedAt = DateTime(0);
  bool _writing = false;

  /// LibreOffice saying that something changed. Its word comes after the fact,
  /// so that about what has just been saved must not mark it unsaved again.
  void _engineSays() {
    if (_writing) return;
    if (_edits == _savedEdits && DateTime.now().difference(_savedAt) < const Duration(seconds: 2)) return;
    final edits = _edits;
    touched();
    _edits = edits;
  }

  /// Whether a save has told LibreOffice its document is unmodified, after
  /// which its flag is the truth about changes since.
  bool _cleared = false;
  Timer? _asking;

  /// After input that may have changed something by a way LibreOffice does
  /// not report (a fill dragged, its own shortcut or dialog): a sheet and a
  /// presentation say "modified" once and not again after a save, so ask.
  void askIfChanged() {
    if (!_cleared || modified) return;
    _asking?.cancel();
    _asking = Timer(const Duration(milliseconds: 700), () async {
      if (closed || modified) return;
      try {
        final got = await engine.api([
          {'call': ['doc', 'isModified'], 'let': 'm'},
          {'out': {r'$ref': 'm'}},
        ]);
        if (!closed && !_saving && got.single == true) touched();
      } on StepError {
        // Then the reports are all there is.
      }
    });
  }

  /// What the engine reports, given to the session by a test.
  @visibleForTesting
  void reported(Map<String, Object?> event) => _event(event);

  void touched() {
    _edits++;
    _unsavedCopy = true;
    // A copy shortly after the typing stops, so that an engine that dies takes
    // seconds of work with it; the timer above covers typing that never stops.
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 4), autosave);
    thumbnail([part]);
    if (!modified) {
      modified = true;
      _changed();
    }
  }

  Future<void> _tile(Tile t) async {
    if (closed) return;
    if (t.slot <= 0) {
      final image = await _image(t);
      if (closed) return;
      final (map, key) = t.slot == 0 ? (thumbnails, t.part) : (windowPictures, -t.slot);
      map[key]?.dispose();
      map[key] = image;
      _changed();
      return;
    }
    await tiles.put(t);
    _changed();
  }

  static Future<ui.Image> _image(Tile t) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(t.pixels, t.width, t.height, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }

  Timer? _thumbs;
  final _stale = <int>{};

  /// Fresh pictures of the slides, a moment after they stop changing.
  void thumbnail([List<int>? only]) {
    if (kind != DocKind.slides) return;
    _stale.addAll(only ?? [for (var i = 0; i < parts.length; i++) i]);
    _thumbs?.cancel();
    _thumbs = Timer(const Duration(milliseconds: 600), () {
      if (width <= 0) return;
      for (final i in _stale) {
        drawSlide(i, 280, (280 * height / width).round());
      }
      _stale.clear();
    });
  }

  Future<void> _drawing = Future.value();
  int _drawn = 0;

  /// Slide [i] as people see it, into [thumbnails]: by the office's export,
  /// which leaves out what only an editor shows (an empty box and its "Click
  /// to add"), where LibreOfficeKit's own painting does not. One at a time.
  Future<void> drawSlide(int i, int w, int h) => _drawing = _drawing.then((_) async {
        if (closed || i < 0 || i >= parts.length || w <= 0 || h <= 0) return;
        final file = File('${recovery.directory.path}/slide-${_drawn++}.png');
        try {
          await engine.api([
            {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
            {'call': ['pages', 'getByIndex', i], 'let': 'page'},
            {'new': 'com.sun.star.drawing.GraphicExportFilter', 'let': 'filter'},
            {'call': ['filter', 'setSourceDocument', {r'$ref': 'page'}]},
            {
              'call': [
                'filter',
                'filter',
                {
                  r'$props': {
                    'URL': 'file:///work/${file.uri.pathSegments.last}',
                    'MediaType': 'image/png',
                    'FilterData': {r'$props': {'PixelWidth': w, 'PixelHeight': h}},
                  },
                },
              ],
            },
          ]);
          final codec = await ui.instantiateImageCodec(await file.readAsBytes());
          final image = (await codec.getNextFrame()).image;
          codec.dispose();
          if (closed) return image.dispose();
          thumbnails[i]?.dispose();
          thumbnails[i] = image;
          _changed();
        } catch (_) {
          // The old picture stands.
        } finally {
          try {
            file.deleteSync();
          } catch (_) {}
        }
      });

  /// Told of a cell's entry rule turning a value down (see ui/entry_box.dart).
  void Function(Map<String, Object?> box)? onBox;

  final _asked = <int, bool>{};

  /// The person's answer to a warning's box. If LibreOffice then does
  /// otherwise, [onBox] is told with style "lost".
  void answerBox(int window, bool keep) {
    _asked[window] = keep;
    engine.send(['box', window, keep ? 1 : 0]);
  }

  void _event(Map<String, Object?> e) {
    switch (e['ev']) {
      case 'answered':
        final asked = _asked.remove(e['window']);
        if (asked != null && asked != e['kept']) onBox?.call({'style': 'lost'});
      case 'box':
        if (onBox != null) {
          onBox!(e);
        } else if (e['style'] == 'warning') {
          answerBox(e['window']! as int, false);
        }
      case 'size':
        width = (e['w'] as num).toDouble();
        height = (e['h'] as num).toDouble();
        part = kind == DocKind.text ? 0 : e['part'] as int;
        parts = (e['names'] as List).cast<String>();
        partIds = (e['ids'] as List? ?? const []).cast<String>();
        deck?.bind(parts);
        thumbnail();
      case 'drop':
        tiles.drop(e['slot'] as int);
      case 'exit':
        if (!closed) crashed = true;
      case 'cb':
        _callback(e['type'] as int, e['data'] as String? ?? '');
      default:
        return;
    }
    _changed();
  }

  void _callback(int type, String data) {
    switch (type) {
      case 1: // cursor
        var s = data;
        if (s.startsWith('{')) s = (jsonDecode(s) as Map)['rectangle'] as String? ?? '';
        final r = parseRects(s);
        if (r.isNotEmpty) cursor = r.first;
      case 2:
        selection = parseRects(data);
      case 5:
        cursorVisible = data == 'true';
      case 6:
        graphic = data == 'EMPTY' || data.isEmpty ? null : parseRects(data.split('{').first).firstOrNull;
      case 8:
        final i = data.indexOf('=');
        if (i > 0) {
          final name = data.substring(0, i), value = data.substring(i + 1);
          states[name] = value;
          _frozen(name, value);
          // Some files come in already "modified" by LibreOffice's own doing:
          // only a change from clean counts, or something there to undo.
          if (name == '.uno:ModifiedStatus') {
            if (value == 'false') {
              _wasClean = true;
            } else if (_wasClean) {
              _engineSays();
            }
          }
          if (name == '.uno:Undo' && value == 'enabled') _engineSays();
        }
      case 12:
        searchFailed = true;
      case 14:
        // In a text document the "part" is the page the cursor is on. It is
        // one flowing picture to us: painting by that part draws nothing.
        if (kind == DocKind.text) return;
        final p = int.tryParse(data);
        if (p != null && p != part && p >= 0 && p < parts.length) setPart(p);
      case 15:
        searchFailed = false;
      case 17:
        if (data == 'EMPTY' || data.isEmpty) {
          cell = null;
        } else {
          editPart = null;
          final n = [for (final m in RegExp(r'-?\d+').allMatches(data)) int.parse(m[0]!)];
          if (n.length >= 4) cell = Rect.fromLTWH(n[0] * 1.0, n[1] * 1.0, n[2] * 1.0, n[3] * 1.0);
          if (n.length >= 6) {
            cellColumn = n[4];
            cellRow = n[5];
          }
        }
      case 19:
        cellFormula = data;
      case 34:
        cellAddress = data;
      case 23: // context menu
        try {
          final menu = (jsonDecode(data) as Map)['menu'];
          if (menu is List) onContextMenu?.call(menu);
        } catch (_) {}
      case 30 || 31:
        refreshChanges();
      case 32:
        refreshComments();
      case 36:
        _window(data);
    }
  }

  /// Frozen rows and columns, per sheet: LibreOffice says "rows / sheet".
  final _frozenRows = <int, int>{}, _frozenColumns = <int, int>{};

  int get frozenRows => _frozenRows[part] ?? 0;
  int get frozenColumns => _frozenColumns[part] ?? 0;

  void _frozen(String name, String value) {
    if (name == '.uno:FreezePanes' && value == 'false') {
      _frozenRows.remove(part);
      _frozenColumns.remove(part);
      return;
    }
    final map = name == '.uno:FreezePanesRow' ? _frozenRows : name == '.uno:FreezePanesColumn' ? _frozenColumns : null;
    if (map == null) return;
    final n = value.split('/').map((v) => int.tryParse(v.trim())).toList();
    if (n.length == 2 && n[0] != null && n[1] != null) map[n[1]!] = n[0]!;
  }

  void _window(String data) {
    final Map<String, dynamic> w;
    try {
      w = jsonDecode(data) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final id = int.tryParse('${w['id']}') ?? 0;
    final size = [for (final m in RegExp(r'\d+').allMatches('${w['size'] ?? ''}')) int.parse(m[0]!)];
    switch (w['action']) {
      case 'created':
        // A function's help as it is typed: LibreOffice types on under it, so
        // a window of ours would only take the keys.
        if (w['type'] == 'tooltip') return;
        final window = LoWindow(id, '${w['title'] ?? ''}')..type = '${w['type'] ?? 'dialog'}';
        if (size.length >= 2) {
          window.width = size[0];
          window.height = size[1];
        }
        windows[id] = window;
        _paintWindow(window);
      case 'title_changed':
        windows[id]?.title = '${w['title'] ?? ''}';
      case 'size_changed' || 'invalidate':
        final window = windows[id];
        if (window == null) return;
        if (size.length >= 2) {
          window.width = size[0];
          window.height = size[1];
        }
        _paintWindow(window);
      case 'close':
        windows.remove(id);
        windowPictures.remove(id)?.dispose();
    }
  }

  final _painting = <int>{};

  void _paintWindow(LoWindow w) {
    // One picture per turn, however many parts were invalidated.
    if (w.width == 0 || !_painting.add(w.id)) return;
    Timer(const Duration(milliseconds: 30), () {
      _painting.remove(w.id);
      if (windows.containsKey(w.id)) engine.send(['wpaint', w.id, w.width, w.height, 1.0]);
    });
  }

  // ------------------------------------------------------------ commands

  bool isOn(String command) => states[command] == 'true';
  String state(String command) => states[command] ?? '';

  /// Whether words are being typed into something.
  bool get typing => cursorVisible && cursor != null;

  /// On a slide, words still being typed are not yet in Undo's list and not
  /// safe under a step: the box is left first, as clicking away leaves it.
  void endTyping({bool always = false}) {
    if (kind != DocKind.slides || !typing && !always) return;
    engine.key(0, 0, 1281);
    engine.key(1, 0, 1281);
    cursorVisible = false;
  }

  /// The undos asked of a presentation, one after another.
  Future<void> undoing = Future.value();

  /// The notes field: puts in what is still only there, before a save.
  Future<void> Function()? flushNotes;

  /// Counts undos and redos, after which the notes are read again.
  int notesEpoch = 0;

  /// [Engine.step], and the document marked changed unless it only looks.
  Future<List<String>> step(String name, [List<Object> args = const [], bool changes = true]) async {
    if (changes) endTyping();
    final out = await engine.step(name, args);
    if (changes) touched();
    return out;
  }

  /// [Engine.api]: with [undo], a change.
  Future<List<Object?>> api(List<Map<String, Object?>> ops, {String? undo}) async {
    if (undo != null) endTyping();
    final out = await engine.api(ops, undo: undo);
    if (undo != null) touched();
    return out;
  }

  /// How many steps of several parts are running, and the person's keys and
  /// clicks that came meanwhile: they wait for their turn, or they would act
  /// on what is half done.
  int _held = 0;
  final _waiting = <void Function()>[];
  bool get holding => _held > 0 || _waiting.isNotEmpty;

  /// The person's [send] (a key, a click), now or after what is running.
  void input(void Function() send) => holding ? _waiting.add(send) : send();

  /// Before all that waits, once what is running is done.
  void first(void Function() send) => _waiting.insert(0, send);

  Future<T> hold<T>(Future<T> Function() work) async {
    _held++;
    try {
      return await work();
    } finally {
      _held--;
      // One of them may hold again, and the rest then go on waiting.
      while (_held == 0 && _waiting.isNotEmpty && !closed) {
        _waiting.removeAt(0)();
      }
    }
  }

  /// A command that changes the document.
  /// [json] instead of [args] for the few commands that take structures.
  void run(String command, [Map<String, (String, Object)>? args, String? json]) {
    // What [api] changes belongs to no view, and a plain undo passes over it.
    // There is only ever the one view, so "repair" (any view's) is safe. Not in
    // a presentation: there it takes the engine down.
    if ((command == '.uno:Undo' || command == '.uno:Redo') && (kind == DocKind.text || kind == DocKind.sheet)) args = {'Repair': ('boolean', true)};
    // A presentation's undo goes its own way (deck_session.dart), unless it is
    // of words being typed.
    if ((command == '.uno:Undo' || command == '.uno:Redo') && kind == DocKind.slides && !typing) {
      undoing = undoing.then((_) => stepBack(redo: command == '.uno:Redo')).catchError((Object _) {});
      return;
    }
    if (json != null) {
      engine.send(['uno', command, json, 1]);
    } else {
      engine.uno(command, args);
    }
    touched();
    // It reaches LibreOffice by another queue than keys and clicks, which
    // would overtake it.
    if (kind == DocKind.slides) unawaited(hold(settled));
  }

  /// One that only looks: moving, selecting, zooming.
  void look(String command, [Map<String, (String, Object)>? args]) => engine.uno(command, args);

  /// The sheet a formula is being written on, while another is looked at to
  /// pick its cells: LibreOffice's text cursor is then nowhere to follow.
  int? editPart;

  /// Gives up the whole of what is being typed into a cell, at one go: after
  /// a click that picked a reference, LibreOffice's own Escape only ends the
  /// picking.
  void cancelEntry() {
    engine.key(0, 0, 1281);
    engine.key(1, 0, 1281);
    if (kind == DocKind.sheet && graphic == null) engine.uno('.uno:Cancel');
  }

  void setPart(int p, {bool notes = false}) {
    if (kind == DocKind.sheet && cursorVisible) editPart ??= part;
    part = p;
    notesMode = notes;
    cursor = null;
    selection = [];
    graphic = null;
    engine.send(['part', p, notes ? 1 : 0]);
    _changed();
  }

  Future<Object?> _json(String command) async {
    try {
      final s = await engine.values(command);
      return s.isEmpty ? null : jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  Future<List<String>> styles(String family) async {
    final j = await _json('.uno:StyleApply');
    final values = j is Map ? j['commandValues'] : null;
    final list = values is Map ? values[family] : null;
    return list is List ? list.cast<String>() : [];
  }

  Future<List<String>> fonts() async {
    final j = await _json('.uno:CharFontName');
    final list = j is Map ? j['commandValues'] : null;
    return list is Map ? (list.keys.cast<String>().toList()..sort()) : [];
  }

  /// After a comment or a reply was made in a text: the keyboard goes back to
  /// the page, and the comments LibreOffice has started drawing beside it
  /// again are put away (its command only toggles).
  void leaveComment() {
    engine.key(0, 0, 1281);
    engine.key(1, 0, 1281);
    look('.uno:ShowAnnotations');
  }

  Future<void> refreshComments() async {
    final j = await _json('.uno:ViewAnnotations');
    var list = j is Map ? j['comments'] : null;
    // A presentation's come named one by one, not in a list.
    if (list is Map) list = list.values.toList();
    comments = list is List ? [for (final c in list) (c as Map).cast<String, Object?>()] : [];
    _changed();
  }

  Future<void> refreshChanges() async {
    final j = await _json('.uno:AcceptTrackedChanges');
    final list = j is Map ? j['redlines'] : null;
    changes = list is List ? [for (final c in list) (c as Map).cast<String, Object?>()] : [];
    _changed();
  }

  // ------------------------------------------------------------ saving

  /// Takes the lock of [file], or says why it is not to be written over.
  void _hold(String file) {
    readOnly = whyReadOnly(file) ?? FileLock.holder(file)?.words;
    if (_lock != null && _lock!.path != realPath(file)) {
      _lock!.release();
      _lock = null;
    }
    if (readOnly == null) _lock ??= FileLock.take(file);
  }

  /// Why [target] may not be written now, or null.
  String? blocked(String target) => whyReadOnly(target) ?? FileLock.holder(target)?.words;

  /// Whether another program has written [target], the file being worked on,
  /// since it was read here.
  Future<bool> changedOutside(String target, {bool look = true}) async {
    if (path == null || realPath(target) != realPath(path!)) return false;
    // Nothing to compare with: taken as changed, so that it is asked about.
    if (_stamp == null) return File(target).existsSync();
    return _stamp!.differs(target, look: look);
  }

  /// A look when the window is come back to: said quietly, and once.
  Future<void> lookAgain() async {
    final file = path;
    if (file == null || closed || _writing) return;
    final was = readOnly;
    if (was != null) _hold(file);
    if (!_toldOfChange && await changedOutside(file, look: false)) {
      _toldOfChange = true;
      tell('Another program has changed this file since you opened it');
    } else if (was != readOnly) {
      _changed();
    }
  }

  /// A recovery copy, if there is anything new; cheap to call often.
  Future<void> autosave() async {
    if (!_unsavedCopy || _saving || crashed || closed) return;
    _saving = true;
    _unsavedCopy = false;
    final name = 'autosave.$nativeExtension';
    try {
      final error = await engine.save('new-$name', nativeExtension, lockOptions(nativeExtension, password));
      if (error == null) {
        if (deck != null) {
          File('${recovery.directory.path}/$deckFile').writeAsStringSync(deck!.toJson());
          final copy = File('${recovery.directory.path}/new-$name');
          final plain = await plainedNotes(copy.readAsBytesSync(), nativeExtension);
          if (plain != null) copy.writeAsBytesSync(plain);
        }
        File('${recovery.directory.path}/new-$name').renameSync('${recovery.directory.path}/$name');
        recovery.copyName = name;
        await recovery.describe(original: path, title: title);
      } else {
        _unsavedCopy = true;
      }
    } catch (_) {
      _unsavedCopy = true;
    } finally {
      _saving = false;
    }
  }

  Engine? _checker;

  /// What opening and saving [opened] loses by itself. Another engine does the
  /// saving, so that the one being worked in never waits for it, and nothing
  /// done meanwhile gets into the comparison. Null if it could not be told.
  /// Gives the charts of [made] their workbooks (chart_data.dart); a file it
  /// cannot do that to is kept as LibreOffice wrote it.
  static void _keepChartData(File made, File original) {
    try {
      final whole = keepChartData(made.readAsBytesSync(), original.existsSync() ? original.readAsBytesSync() : null);
      if (whole != null) made.writeAsBytesSync(whole);
    } catch (_) {}
  }

  Future<List<String>?> _findLosses(EngineSpec spec, String opened, String password) async {
    final work = Directory('${recovery.directory.path}/check');
    try {
      work.createSync();
      final ext = saveFormats(kind).containsKey(format) ? format : officeExtension;
      File(opened).copySync('${work.path}/in.$format');
      final other = _checker = await Engine.start(spec, work, 'in.$format', password: password);
      final loaded = other.events.firstWhere((e) => e['ev'] == 'loaded' || e['ev'] == 'failed' || e['ev'] == 'exit');
      if ((await loaded.timeout(const Duration(minutes: 5)))['ev'] != 'loaded' || closed) return null;
      if (await other.save('check.$ext', ext) != null) return null;
      // What Foundry itself puts back when it saves is not lost.
      final patched = File('${work.path}/check.$ext');
      final whole = deck?.patchByPosition(patched.readAsBytesSync());
      if (whole != null) patched.writeAsBytesSync(whole);
      if (ext == 'pptx' || ext == 'docx') _keepChartData(patched, File('${work.path}/in.$format'));
      final made = '${work.path}/check.$ext', original = '${work.path}/in.$format';
      return await Isolate.run(() => compareFiles(original, made));
    } catch (_) {
      return null;
    } finally {
      _checker?.kill();
      _checker = null;
      try {
        work.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// Hidden slides and notes as they stand now, read from a .pptx of the
  /// presentation; LibreOfficeKit has no way to ask for them.
  Future<List<SlideInfo>> show() async {
    await flushNotes?.call();
    while (_saving) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    _saving = true;
    try {
      if (await engine.save('show.pptx', 'pptx') != null) return const [];
      final made = File('${recovery.directory.path}/show.pptx');
      final slides = slideShow(await made.readAsBytes());
      made.deleteSync();
      return slides.length == parts.length ? slides : const [];
    } catch (_) {
      return const [];
    } finally {
      _saving = false;
    }
  }

  /// The formula bar's words while they are not yet in the sheet.
  String? Function()? barEntry;
  String? _draft;

  /// Keeps further typing back until the save being made ready is on its way,
  /// and notes what the formula bar holds, which a dialog may take from it.
  void holdInput() {
    _draft ??= barEntry?.call();
    engine.hold();
  }

  void releaseInput() {
    _draft = null;
    engine.release();
  }

  /// Writes to [target] (or where it came from). The old file stays as it
  /// was unless the new one is complete. Null, or what went wrong. A file
  /// changed by another program is only written over with [replace].
  Future<String?> save([String? target, bool replace = false]) async {
    final to = target ?? path!;
    final ext = to.contains('.') ? to.split('.').last.toLowerCase() : '';
    if (!saveFormats(kind).containsKey(ext)) return 'Foundry cannot save this as ".$ext"';
    holdInput();
    var resumed = false;
    await flushNotes?.call();
    while (_saving) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    _saving = true;
    final wasModified = modified;
    final edits = _edits;
    modified = false;
    _writing = true;
    try {
      final why = blocked(to) ??
          (!replace && await changedOutside(to) ? 'Another program has changed this file since you opened it.' : null);
      if (why != null) {
        modified = wasModified;
        return why;
      }
      if (kind == DocKind.slides && ext != 'odp') await alignMasters();
      final name = 'saved.$ext';
      final as = csv ?? const Csv();
      final saving = engine.save(name, ext, ext == 'csv' ? as.exportOptions : lockOptions(ext, password), _draft, () => resumed = true);
      engine.release(); // what was typed meanwhile now follows it
      final error = await saving;
      if (error != null) {
        modified = wasModified;
        return error;
      }
      final put = await finishDeck(File('${recovery.directory.path}/$name'), ext);
      if (put != null) {
        modified = wasModified;
        return put;
      }
      final written = '${recovery.directory.path}/$name';
      if (ext == 'pptx' || ext == 'docx') _keepChartData(File(written), File(_openedCopy ?? to));
      if (ext == 'docx') keepDateCodes(File(written), _dateCodes);
      if (ext == 'csv') {
        final made = File(written);
        final original = File('${recovery.directory.path}/$csvOriginal'), base = File('${recovery.directory.path}/$csvBase');
        final keep = original.existsSync() && base.existsSync();
        final merged = as.write(made.readAsBytesSync(), original: keep ? original.readAsBytesSync() : null, base: keep ? base.readAsBytesSync() : null);
        made.writeAsBytesSync(merged.$1);
        if (merged.changed) tell('Saved as UTF-8: the old encoding cannot hold every character here.');
      }
      await replaceFile(File(written), to);
      path = to;
      format = ext;
      // A save is to a copy, so LibreOffice still calls the document modified
      // and would not say when it next is: told here that it is not.
      try {
        await engine.api([
          {'call': ['doc', 'setModified', false]},
        ]);
        _cleared = true;
      } on StepError {
        // Then only our own record of changes is left, which is as it was.
      }
      _stamp = await FileStamp.of(to, contents: written);
      recovery.stamp = _stamp;
      _toldOfChange = false;
      _hold(to);
      modified = _edits != edits;
      _savedEdits = modified ? -1 : _edits;
      _savedAt = DateTime.now();
      _unsavedCopy = modified;
      recovery.discardCopy();
      // An entry still open is not in the file as a finished thing.
      if (resumed) touched();
      await recovery.describe(original: path, title: title);
      return null;
    } catch (e) {
      modified = wasModified;
      return plainError(e);
    } finally {
      releaseInput();
      _writing = false;
      _saving = false;
      _changed();
    }
  }

  /// [fitWide] puts each sheet on one page across. A sheet's charts are not
  /// cut in two where a new page before them will do.
  Future<String?> exportPdf(String target, {bool fitWide = false, bool comments = false}) async {
    Future<void> Function()? restore;
    try {
      if (kind == DocKind.sheet) {
        _writing = true; // laid out for paper, not changed
        restore = await layoutForPrint(engine, fit: fitWide);
      }
      // Comments stay out of the PDF unless asked for.
      final error = await engine.save('export.pdf', 'pdf', pdfOptions(comments: comments), barEntry?.call());
      if (error != null) return error;
      await replaceFile(File('${recovery.directory.path}/export.pdf'), target);
      File('${recovery.directory.path}/export.pdf').deleteSync();
      return null;
    } catch (e) {
      return plainError(e);
    } finally {
      if (restore != null) {
        try {
          await restore();
        } catch (_) {}
      }
      _writing = false;
    }
  }

  /// A file of the user's, copied where the engine can see it, as its URL.
  Future<String> bring(String source) async => 'file:///work/${await recovery.bringIn(source)}';

  /// Ends it; [keep] leaves the recovery copy for next time.
  /// The documents now open.
  static final live = <DocSession>{};

  /// Signs what is written from now on with the person's name.
  void sign() {
    if (!closed) engine.send(['author', authorName]);
  }

  /// The date fields' codes as the file came.
  List<String> _dateCodes = const [];

  /// The language the document's words are checked in, "en-GB".
  String language = '';

  Future<void> refreshLanguage() async {
    try {
      final out = await engine.step('language', const []);
      final [code, ...rest] = out.first.split('\t');
      language = rest.isEmpty || rest.first.isEmpty ? code : '$code-${rest.first}';
      notifyListeners();
    } on Object {
      // A drawing without words has none to speak of.
    }
  }

  Future<void> setLanguage(String tag) async {
    final [code, ...rest] = tag.split('-');
    await step('language', [code, rest.firstOrNull ?? '']);
    await refreshLanguage();
  }

  Future<void> close({bool keep = false}) async {
    _asking?.cancel();
    live.remove(this);
    _noted?.cancel();
    if (closed) return;
    closed = true;
    // First, and at once: a window being shut does not wait for the rest.
    _lock?.release();
    _checker?.kill();
    _autosave?.cancel();
    _soon?.cancel();
    _thumbs?.cancel();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    tiles.dispose();
    for (final i in [...thumbnails.values, ...windowPictures.values]) {
      i.dispose();
    }
    await engine.close();
    if (!keep) await recovery.remove();
  }
}

class PasswordNeeded implements Exception {
  const PasswordNeeded();
}

/// "Column B is kept as text so that 007 stays as it is. Sums skip it."
String keptNote(Map<int, String> kept) {
  String all(List<String> of) => of.length < 2 ? of.join() : '${of.sublist(0, of.length - 1).join(', ')} and ${of.last}';
  final columns = kept.keys.toList()..sort();
  final values = {for (final c in columns) kept[c]!}.take(3).toList();
  return columns.length == 1
      ? 'Column ${columnName(columns.first)} is kept as text so that ${values.first} stays as it is. Sums skip it.'
      : 'Columns ${all([for (final c in columns) columnName(c)])} are kept as text so that ${all(values)} ${values.length == 1 ? 'stays as it is' : 'stay as they are'}. Sums skip them.';
}
