// What an open presentation does with its deck: saving it in, giving slides a
// transition, and undo for changes made of several of LibreOffice's.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import '../engine/engine.dart';
import 'deck.dart';
import 'notes_colours.dart';
import 'session.dart';
import 'table_theme.dart';
import '../ui/borders.dart';
import 'themes.dart';
import 'transitions.dart';
import 'zip.dart';

/// What LibreOffice gives a new chart's series.
const _chartColours = [0x004586, 0xff420e, 0xffd320, 0x579d1c, 0x7e0021, 0x83caff, 0x314004, 0xaecf00, 0x4b1f6f, 0xff950e, 0xc5000b, 0x0084d1];

/// Where the deck is kept beside a recovery copy.
const deckFile = 'showpiece.json';

extension DeckSession on DocSession {
  /// Puts into [saved] what LibreOffice left out, and opens it once to see
  /// that it is whole. Null, or what went wrong.
  Future<String?> finishDeck(File saved, String ext) async {
    final d = deck;
    if (d == null || !deckFormats.contains(ext) || password.isNotEmpty) return null;
    final made = await saved.readAsBytes();
    final patched = d.patch(made, parts);
    final whole = await plainedNotes(patched ?? made, ext) ?? patched;
    if (whole == null) return null;
    final work = Directory('${recovery.directory.path}/verify');
    Engine? other;
    try {
      work.createSync();
      await File('${work.path}/in.$ext').writeAsBytes(whole, flush: true);
      other = await Engine.start(spec, work, 'in.$ext');
      var count = -1;
      final sized = Completer<void>();
      other.events.listen((e) {
        if (e['ev'] == 'size') count = (e['names'] as List).length;
        if ((e['ev'] == 'size' || e['ev'] == 'failed' || e['ev'] == 'exit') && !sized.isCompleted) sized.complete();
      });
      await sized.future.timeout(const Duration(minutes: 2));
      if (count != parts.length) return 'The file Foundry made did not open again with every slide, so it was not kept';
      await saved.writeAsBytes(whole, flush: true);
      return null;
    } on TimeoutException {
      return 'The file Foundry made could not be checked, so it was not kept';
    } finally {
      other?.kill();
      try {
        work.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// [saved] with the notes' colours as they are in the document; null if
  /// there is nothing to put right.
  Future<Uint8List?> plainedNotes(Uint8List saved, String ext) async {
    if (deck == null || !const ['pptx', 'ppsx', 'potx'].contains(ext)) return null;
    final zip = Zip.read(saved);
    if (zip == null) return null;
    try {
      plainNotes(zip, notesParagraphs(await step('notes.auto', const [], false)));
    } on StepError {
      return null;
    }
    return zip.changed ? zip.bytes() : null;
  }

  /// When LibreOffice has done what it was told and told of its slides.
  Future<void> settled() async {
    try {
      await engine.values('.uno:ViewAnnotations');
      final told = engine.events.firstWhere((e) => e['ev'] == 'size').timeout(const Duration(seconds: 5));
      engine.send(['state']);
      await told;
      // The session's own listener has had it too.
      await Future<void>.delayed(Duration.zero);
    } catch (_) {}
  }

  Transition? transitionAt(int i) => deck?.of(parts, i);

  /// What LibreOffice could undo (or redo), the next first: each entry's
  /// time, which tells it apart.
  Future<List<String>> history({bool redo = false}) async {
    try {
      final j = jsonDecode(await engine.values(redo ? '.uno:Redo' : '.uno:Undo'));
      return [for (final a in (j as Map)['actions'] as List) '${(a as Map)['dateTime']}'];
    } catch (_) {
      return const [];
    }
  }

  /// Runs [change], several of LibreOffice's own, as one for undo.
  Future<void> compound(Future<void> Function() change) async {
    final before = (await history()).toSet();
    await change();
    final made = (await history()).where((t) => !before.contains(t)).toSet();
    if (made.length > 1) deck?.compounds.add(made);
  }

  /// Moves a slide from [from] to [to], as one change.
  Future<void> moveSlide(int from, int to) async {
    if (closed || from == to || from < 0 || to < 0 || from >= parts.length || to >= parts.length) return;
    await compound(() async {
      setPart(from);
      for (var i = from; i != to; i += to > from ? 1 : -1) {
        run(to > from ? '.uno:MovePageDown' : '.uno:MovePageUp');
        await settled();
      }
    });
    setPart(to);
    thumbnail();
  }

  /// The slide in view once more, after itself, with its transition too, as
  /// one change.
  Future<void> duplicateSlide() => hold(() async {
        if (closed) return;
        final from = part, t = transitionAt(from);
        await compound(() async {
          run('.uno:DuplicatePage');
          await settled();
          if (t != null && part != from) await _transition([part], t);
        });
      });

  /// Gives the slides at [which] the transition [t] (none if null).
  Future<void> setTransition(List<int> which, Transition? t) => hold(() => _transition(which, t));

  Future<void> _transition(List<int> which, Transition? t) async {
    final d = deck;
    if (d == null || closed) return;
    final named = {
      for (final i in which)
        if (i < parts.length) i: d.newName(),
    };
    if (named.isEmpty) return;
    for (final name in named.values) {
      d.byName[name] = t;
    }
    await step('slide.names', [for (final e in named.entries) ...[e.key, e.value]]);
    await settled();
    for (final e in named.entries) {
      if (e.key >= parts.length || parts[e.key] != e.value) d.byName.remove(e.value);
    }
  }

  /// One entry back, or again, by the document's own undo manager: .uno:Undo
  /// passes over what Foundry's steps (api) made, as another view's doing.
  Future<void> _one(bool redo) async {
    try {
      await api([
        {'call': ['doc', 'getUndoManager'], 'let': 'u'},
        {'call': ['u', redo ? 'redo' : 'undo']},
      ]);
      engine.send(['repaint']);
      notesEpoch++;
      touched();
    } on StepError {
      // Nothing left.
    }
  }

  /// A plain click at [at] (twips) on a slide. LibreOffice takes one on the
  /// empty part of a box for a click on nothing, and what is typed next goes
  /// back into the box typed in before; PowerPoint puts the caret where it was
  /// clicked, so that is done here: the box is picked and opened (F2). Its
  /// edge still only picks it, as before.
  Future<void> clickedSlide(Offset at) async {
    if (kind == DocKind.slides) await hold(() => _clicked(at));
  }

  /// Whether what is picked on the slide is a picture, a video, a chart or
  /// the like: nothing to type into.
  Future<bool> pictureSelected() async {
    try {
      final type = (await api([
        {'call': ['controller', 'getSelection'], 'let': 'picked'},
        {'call': ['picked', 'getByIndex', 0], 'let': 'shape'},
        {'call': ['shape', 'getShapeType'], 'let': 't'},
        {'out': {r'$ref': 't'}},
      ])).single;
      return const ['GraphicObjectShape', 'OLE2Shape', 'MediaShape'].any('$type'.endsWith);
    } on StepError {
      return false;
    }
  }

  /// Before a click at [at] (twips) reaches LibreOffice, while words are being
  /// typed: a click anywhere but in the box typed in ends that first. Or
  /// LibreOffice, in its text tool, makes a little new box where the click was
  /// and what is typed next goes there.
  Future<void> leaveFor(Offset at) => hold(() async {
        final c = cursor;
        if (kind != DocKind.slides || closed || !typing || c == null) return;
        final point = at * (2540 / 1440), caret = c.center * (2540 / 1440);
        const page = {'call': ['controller', 'getCurrentPage'], 'let': 'page'};
        try {
          final count = (await api([page, {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
          for (var n = count - 1; n >= 0; n--) {
            final got = await api([
              page,
              {'call': ['page', 'getByIndex', n], 'let': 'shape'},
              {'call': ['shape', 'getPosition'], 'let': 'p'},
              {'call': ['shape', 'getSize'], 'let': 's'},
              {'out': {r'$ref': 'p'}},
              {'out': {r'$ref': 's'}},
            ]);
            final from = got[0] as Map, size = got[1] as Map;
            final box = Rect.fromLTWH((from['X'] as int).toDouble(), (from['Y'] as int).toDouble(), (size['Width'] as int).toDouble(), (size['Height'] as int).toDouble()).inflate(200);
            if (box.contains(point) && box.contains(caret)) return;
          }
        } on StepError {
          return;
        }
        endTyping();
        look('.uno:SelectObject');
        await settled();
      });

  Future<void> _clicked(Offset at) async {
    if (closed) return;
    await engine.values('.uno:ViewAnnotations');
    // LibreOffice tells of what the click did a moment after doing it.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    const page = {'call': ['controller', 'getCurrentPage'], 'let': 'page'};
    final x = at.dx * 2540 / 1440, y = at.dy * 2540 / 1440;
    try {
      final count = (await api([page, {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
      // The top one first.
      for (var n = count - 1; n >= 0; n--) {
        final shape = [page, {'call': ['page', 'getByIndex', n], 'let': 'shape'}];
        final got = await api([
          ...shape,
          {'call': ['shape', 'getShapeType'], 'let': 't'},
          {'call': ['shape', 'getPosition'], 'let': 'p'},
          {'call': ['shape', 'getSize'], 'let': 's'},
          {'out': {r'$ref': 't'}},
          {'out': {r'$ref': 'p'}},
          {'out': {r'$ref': 's'}},
        ]);
        final from = got[1] as Map, size = got[2] as Map;
        final box = Rect.fromLTWH((from['X'] as int).toDouble(), (from['Y'] as int).toDouble(), (size['Width'] as int).toDouble(), (size['Height'] as int).toDouble());
        if (!box.contains(Offset(x, y))) continue;
        final type = '${got[0]}';
        if (!['TitleTextShape', 'OutlinerShape', 'SubtitleShape', 'TextShape'].any(type.endsWith)) return;
        if (box.deflate(width * 2540 / 1440 * 0.012).contains(Offset(x, y)) && !_typingIn(box)) {
          await api([...shape, {'call': ['controller', 'select', {r'$ref': 'shape'}]}]);
          engine.key(0, 0, 769);
          engine.key(1, 0, 769);
        }
        return;
      }
    } on StepError {
      // Then the click was only LibreOffice's.
    }
  }

  /// Whether the caret is in [box], in hundredths of a millimetre.
  bool _typingIn(Rect box) {
    final c = cursor;
    return typing && c != null && box.inflate(200).contains(c.center * (2540 / 1440));
  }

  static const _currentPage = {'call': ['controller', 'getCurrentPage'], 'let': 'page'};

  List<Map<String, Object?>> _shape(int n) => [
        _currentPage,
        {'call': ['page', 'getByIndex', n], 'let': 'shape'},
      ];

  /// The theme's colours on the slide in view.
  Future<List<int>?> _slideScheme() => _scheme([
        {'call': ['controller', 'getCurrentPage'], 'let': 'slide'},
        {'call': ['slide', 'getMasterPage'], 'let': 'page'},
      ]);

  /// Draws a shape with [command], in the theme's colours: the first accent
  /// filled and outlined, its words in the light colour.
  Future<void> insertShape(String command) => hold(() async {
        if (kind != DocKind.slides) {
          run(command);
          look('.uno:SelectObject');
          return;
        }
        await compound(() async {
          final before = (await slideShapes()).length;
          run(command);
          // Or the next click on the slide would draw another one.
          look('.uno:SelectObject');
          var count = before;
          for (var i = 0; i < 30 && count == before && !closed; i++) {
            await settled();
            count = (await slideShapes()).length;
          }
          if (count > before && !closed) await _themeShape(count - 1);
        });
      });

  /// A new shape may already name theme colours (LibreOffice's own style
  /// does) while showing that style's green, whatever the presentation's
  /// theme: it is left only where it shows the colour it names.
  Future<void> _themeShape(int n) async {
    final scheme = await _slideScheme();
    if (scheme == null) return;
    Future<bool> shows(String property) async {
      try {
        final has = await api([
          ..._shape(n),
          {'get': ['shape', '${property}Color'], 'let': 'rgb'},
          {'get': ['shape', '${property}ComplexColor'], 'let': 'colour'},
          {'call': ['colour', 'getThemeColorType'], 'let': 'type'},
          {'out': {r'$ref': 'rgb'}},
          {'out': {r'$ref': 'type'}},
        ]);
        final type = has[1] as int;
        return type >= 0 && type < scheme.length && has[0] == scheme[type];
      } on StepError {
        return false; // It names none.
      }
    }

    // The outline goes with the filling: a themed style's is a darker shade.
    final filled = await shows('Fill');
    for (final (property, slot, keep) in [('Fill', 4, filled), ('Line', 4, filled), ('Char', 1, await shows('Char'))]) {
      if (keep) continue;
      await api([
        ..._shape(n),
        {'set': ['shape', '${property}Color', scheme[slot]]},
        {'set': ['shape', '${property}ComplexColor', {r'$theme': slot}]},
      ], undo: 'Theme colours');
    }
    engine.send(['repaint']);
    thumbnail([part]);
  }

  /// A table in the middle of the slide, its lines in the theme's text colour.
  Future<void> insertTable(int columns, int rows) => hold(() => compound(() async {
        final at = await insertPlaced(() => run('.uno:InsertTable', {'Columns': ('long', columns), 'Rows': ('long', rows)}), 'wide');
        if (at == null || kind != DocKind.slides) return;
        final scheme = await _slideScheme();
        if (scheme != null) await _themeTable(at, (_) => scheme[0]);
      }));

  /// The Table borders choice [how]; on a slide in the theme's text colour.
  Future<void> tableBorders(String how) => hold(() async {
        if (kind != DocKind.slides) return run('.uno:SetBorderStyle', null, borderArguments(how));
        await compound(() async {
          run('.uno:SetBorderStyle', null, borderArguments(how));
          await settled();
          // Out of the cell typed in, the table itself stays picked.
          endTyping();
          final scheme = await _slideScheme();
          if (scheme == null) return;
          try {
            final got = await api([
              {'call': ['controller', 'getSelection'], 'let': 'picked'},
              {'call': ['picked', 'getByIndex', 0], 'let': 'shape'},
              {'get': ['shape', 'ZOrder'], 'let': 'z'},
              {'get': ['shape', 'ShapeType'], 'let': 't'},
              {'out': {r'$ref': 'z'}},
              {'out': {r'$ref': 't'}},
            ]);
            if (!'${got[1]}'.endsWith('TableShape')) return;
            // LibreOffice draws the lines it is told to in black.
            await _themeTable(got[0] as int, (colour) => colour == 0 ? scheme[0] : null);
          } on StepError {
            // Not a table that is picked.
          }
        });
      });

  /// Marks the table that is shape [n] of the slide in view as themed, and
  /// gives its lines the colours [to] says.
  Future<void> _themeTable(int n, int? Function(int) to) async {
    final shape = _shape(n);
    final name = (await api([...shape, {'get': ['shape', 'Name'], 'let': 'name'}, {'out': {r'$ref': 'name'}}])).single as String;
    if (!name.startsWith(themedTable)) await api([...shape, {'set': ['shape', 'Name', '$themedTable $name'.trim()]}]);
    await _lines(shape, to, 'Theme colours');
    engine.send(['repaint']);
    touched();
    thumbnail([part]);
  }

  /// Gives every line the table at [shape] shows the colour [to] says for the
  /// one it has; null leaves it.
  Future<void> _lines(List<Map<String, Object?>> shape, int? Function(int) to, [String? undo]) async {
    final table = [
      ...shape,
      {'get': ['shape', 'Model'], 'let': 'table'},
    ];
    final size = await api([
      ...table,
      {'call': ['table', 'getRows'], 'let': 'rows'},
      {'call': ['table', 'getColumns'], 'let': 'columns'},
      {'call': ['rows', 'getCount'], 'let': 'r'},
      {'call': ['columns', 'getCount'], 'let': 'c'},
      {'out': {r'$ref': 'r'}},
      {'out': {r'$ref': 'c'}},
    ]);
    const sides = ['TopBorder', 'LeftBorder', 'BottomBorder', 'RightBorder'];
    for (var row = 0; row < (size[0] as int); row++) {
      final cells = [
        ...table,
        for (var c = 0; c < (size[1] as int); c++) {'call': ['table', 'getCellByPosition', c, row], 'let': 'cell$c'},
      ];
      final lines = await api([
        ...cells,
        for (var c = 0; c < (size[1] as int); c++)
          for (final side in sides) ...[
            {'get': ['cell$c', side], 'let': 'line'},
            {'out': {r'$ref': 'line'}},
          ],
      ]);
      final changes = <Map<String, Object?>>[];
      for (final (i, line as Map) in lines.indexed) {
        final colour = line['OuterLineWidth'] == 0 ? null : to(line['Color'] as int);
        if (colour == null || colour == line['Color']) continue;
        changes.add({'set': ['cell${i ~/ 4}', sides[i % 4], {r'$struct': 'com.sun.star.table.BorderLine2', ...line.cast<String, Object?>(), 'Color': colour}]});
      }
      if (changes.isNotEmpty) await api([...cells, ...changes], undo: undo);
    }
  }

  /// What follows is not the person's doing and stays out of Undo's list, or
  /// (true) is theirs again. Where LibreOffice can't be told so (a presentation
  /// without a single shape), the work goes on: a save must never fail for it.
  Future<void> _recording(bool on) async {
    try {
      await step(on ? 'save.end' : 'save.begin', const [], false);
    } on StepError {
      // Then the change is in the list.
    }
  }

  /// LibreOffice's change of theme passes tables' lines over: those of the
  /// themed tables go from the colours [was] to the colours [now] here. Not
  /// recorded for Undo, which comes by here too.
  Future<void> _themeTables(List<int> was, List<int> now) async {
    await _recording(false);
    try {
      final pages = await _count('getDrawPages');
      if (pages == 0) return;
      final counts = (await api([
        for (var p = 0; p < pages; p++) ...[..._page('getDrawPages', p), {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}],
      ])).cast<int>();
      final shapes = [
        for (var p = 0; p < pages; p++)
          for (var n = 0; n < counts[p]; n++) [..._page('getDrawPages', p), {'call': ['page', 'getByIndex', n], 'let': 'shape'}],
      ];
      if (shapes.isEmpty) return;
      final names = await api([
        for (final shape in shapes) ...[...shape, {'get': ['shape', 'Name'], 'let': 'name'}, {'out': {r'$ref': 'name'}}],
      ]);
      for (final (i, shape) in shapes.indexed) {
        if (!'${names[i]}'.startsWith(themedTable)) continue;
        await _lines(shape, (colour) {
          final slot = was.indexOf(colour);
          return slot < 0 || slot >= themeSlots.length ? null : now[slot];
        });
      }
    } finally {
      await _recording(true);
    }
  }

  /// So are the shapes drawn on the master slides passed over. Not recorded
  /// for Undo either.
  Future<void> _themeMasters(List<int> was, List<int> now) async {
    if (was.length != 12 || now.length != 12) return;
    await _recording(false);
    try {
      await step('theme.masters', [for (final c in [...was, ...now]) c.toRadixString(16)], false);
    } finally {
      await _recording(true);
    }
  }

  /// What is on the slide: each shape's type.
  Future<List<String>> slideShapes() async {
    const page = {'call': ['controller', 'getCurrentPage'], 'let': 'page'};
    final count = (await api([page, {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
    return [
      for (var i = 0; i < count; i++)
        '${(await api([page, {'call': ['page', 'getByIndex', i], 'let': 's'}, {'call': ['s', 'getShapeType'], 'let': 't'}, {'out': {r'$ref': 't'}}])).single}',
    ];
  }

  /// Inserts something on a slide with [insert] and puts it in the middle,
  /// inside the slide. By [fit] it is made 60 % of the slide's width and
  /// height ('box'), 60 % of its width ('wide'), or as large as fits in 60 %
  /// by 70 % with its shape kept ('keep'). Gives the shape's number on the
  /// slide. Elsewhere it is only inserted.
  Future<int?> insertPlaced(FutureOr<void> Function() insert, [String fit = 'keep']) => hold(() => _insertPlaced(insert, fit));

  Future<int?> _insertPlaced(FutureOr<void> Function() insert, String fit) async {
    if (kind != DocKind.slides) {
      await insert();
      return null;
    }
    // Nothing picked, or it may be put into what is.
    endTyping();
    for (var i = 0; i < 2; i++) {
      engine.key(0, 0, 1281);
      engine.key(1, 0, 1281);
    }
    final before = await slideShapes();
    await insert();
    // What came is a shape more, or what an empty place has become.
    int? at;
    for (var i = 0; i < 100 && at == null && !closed; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final now = await slideShapes();
      for (var n = now.length - 1; n >= 0 && at == null; n--) {
        if (n >= before.length || now[n] != before[n]) at = n;
      }
    }
    if (at == null || closed) return null;
    final picked = [
      {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
      {'call': ['page', 'getByIndex', at], 'let': 'shape'},
    ];
    final size = (await api([...picked, {'call': ['shape', 'getSize'], 'let': 's'}, {'out': {r'$ref': 's'}}])).single as Map;
    // Twips to hundredths of a millimetre.
    final wide = width * 2540 / 1440, high = height * 2540 / 1440;
    var w = (size['Width'] as int).toDouble(), h = (size['Height'] as int).toDouble();
    if (fit == 'keep' && w > 0 && h > 0) {
      final by = min(wide * 0.6 / w, high * 0.7 / h);
      (w, h) = (w * by, h * by);
    } else {
      w = wide * 0.6;
      h = fit == 'box' ? high * 0.6 : min(h, high * 0.8);
    }
    Future<void> put(double w, double h) => api([
          ...picked,
          {'call': ['shape', 'setSize', {r'$struct': 'com.sun.star.awt.Size', 'Width': w.round(), 'Height': h.round()}]},
          {'call': ['shape', 'setPosition', {r'$struct': 'com.sun.star.awt.Point', 'X': ((wide - w) / 2).round(), 'Y': ((high - h) / 2).round()}]},
        ]);
    await put(w, h);
    engine.send(['repaint']);
    touched();
    thumbnail([part]);
    return at;
  }

  Future<int> _count(String pages) async => (await api([
        {'call': ['doc', pages], 'let': 'm'},
        {'call': ['m', 'getCount'], 'let': 'n'},
        {'out': {r'$ref': 'n'}},
      ])).single as int;

  List<Map<String, Object?>> _page(String pages, int i) => [
        {'call': ['doc', pages], 'let': 'pages'},
        {'call': ['pages', 'getByIndex', i], 'let': 'page'},
      ];

  List<Map<String, Object?>> _master(int i) => [
        ..._page('getMasterPages', i),
        {'call': ['page', 'getName'], 'let': 'name'},
        {'call': ['doc', 'getStyleFamilies'], 'let': 'families'},
        {'call': ['families', 'getByName', {r'$ref': 'name'}], 'let': 'family'},
        {'call': ['family', 'getByName', 'title'], 'let': 'title'},
        {'call': ['family', 'getByName', 'outline1'], 'let': 'body'},
      ];

  /// LibreOffice reads a master's centred title into the title's style and
  /// leaves the master's own words at the left, which is what it then writes:
  /// on opening again, new slides have their titles at the left. So the
  /// master's words are given their style's alignment before a save.
  Future<void> alignMasters() async {
    // The save's own change, not the person's: not recorded either.
    await _recording(false);
    try {
      for (var i = 0, masters = await _count('getMasterPages'); i < masters; i++) {
        final page = _page('getMasterPages', i);
        final shapes = (await api([...page, {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
        for (var n = 0; n < shapes; n++) {
          final shape = [..._master(i), {'call': ['page', 'getByIndex', n], 'let': 'shape'}];
          final type = (await api([...shape, {'call': ['shape', 'getShapeType'], 'let': 't'}, {'out': {r'$ref': 't'}}])).single;
          if (!'$type'.endsWith('TitleTextShape')) continue;
          await api([
            ...shape,
            {'get': ['title', 'ParaAdjust'], 'let': 'as'},
            {'call': ['shape', 'createTextCursor'], 'let': 'words'},
            {'call': ['words', 'gotoStart', false]},
            {'call': ['words', 'gotoEnd', true]},
            {'set': ['words', 'ParaAdjust', {r'$ref': 'as'}]},
          ]);
        }
      }
    } on StepError {
      // Then the file is as LibreOffice writes it.
    } finally {
      await _recording(true);
    }
  }

  /// The title's and the text's places on each of the pages [of], with where
  /// they are. All asked in three requests: each one waits for LibreOffice to
  /// fall quiet, and shape by shape that was a minute for sixty slides.
  Future<List<({PlaceMoved? title, PlaceMoved? body})>> _places(String pages, List<int> of) async {
    if (of.isEmpty) return [];
    final counts = (await api([
      for (final i in of) ...[..._page(pages, i), {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}],
    ])).cast<int>();
    final shapes = [
      for (final (k, i) in of.indexed)
        for (var n = 0; n < counts[k]; n++) (page: k, slide: i, shape: n),
    ];
    List<Map<String, Object?>> shape(({int page, int slide, int shape}) s) => [
          ..._page(pages, s.slide),
          {'call': ['page', 'getByIndex', s.shape], 'let': 'shape'},
        ];
    final seen = shapes.isEmpty
        ? const <Object?>[]
        : await api([
            for (final s in shapes) ...[
              ...shape(s),
              {'call': ['shape', 'getShapeType'], 'let': 't'},
              {'call': ['shape', 'getPosition'], 'let': 'p'},
              {'call': ['shape', 'getSize'], 'let': 's'},
              {'out': {r'$ref': 't'}},
              {'out': {r'$ref': 'p'}},
              {'out': {r'$ref': 's'}},
            ],
          ]);
    // The first title and the first text of each page.
    final wanted = <({int page, int slide, int shape, bool title, List<int> box})>[];
    final had = <(int, bool)>{};
    for (final (i, s) in shapes.indexed) {
      final kind = '${seen[i * 3]}';
      final title = kind.endsWith('TitleTextShape');
      if (!title && !kind.endsWith('OutlinerShape') || !had.add((s.page, title))) continue;
      final at = seen[i * 3 + 1] as Map, size = seen[i * 3 + 2] as Map;
      wanted.add((page: s.page, slide: s.slide, shape: s.shape, title: title, box: [at['X'] as int, at['Y'] as int, size['Width'] as int, size['Height'] as int]));
    }
    final words = wanted.isEmpty
        ? const <Object?>[]
        : await api([
            for (final w in wanted) ...[
              ...shape((page: w.page, slide: w.slide, shape: w.shape)),
              {'call': ['shape', 'createTextCursor'], 'let': 'words'},
              {'call': ['words', 'gotoStart', false]},
              {'call': ['words', 'gotoEnd', true]},
              {'get': ['words', 'CharColor'], 'let': 'c'},
              {'get': ['words', 'CharFontName'], 'let': 'f'},
              {'out': {r'$ref': 'c'}},
              {'out': {r'$ref': 'f'}},
            ],
          ]);
    final titles = <int, PlaceMoved>{}, bodies = <int, PlaceMoved>{};
    for (final (i, w) in wanted.indexed) {
      (w.title ? titles : bodies)[w.page] = (slide: w.slide, shape: w.shape, box: w.box, colour: words[i * 2] as int, font: words[i * 2 + 1] as String);
    }
    return [for (var k = 0; k < of.length; k++) (title: titles[k], body: bodies[k])];
  }

  List<Map<String, Object?>> _put(String pages, int page, int shape, List<int> box) => [
        ..._page(pages, page),
        {'call': ['page', 'getByIndex', shape], 'let': 'shape'},
        // Or it grows to its words and will not be the height asked for.
        {'set': ['shape', 'TextAutoGrowHeight', false]},
        {'call': ['shape', 'setPosition', {r'$struct': 'com.sun.star.awt.Point', 'X': box[0], 'Y': box[1]}]},
        {'call': ['shape', 'setSize', {r'$struct': 'com.sun.star.awt.Size', 'Width': box[2], 'Height': box[3]}]},
      ];

  /// Each master slide as it looks.
  Future<List<MasterLook>> masterLooks() async {
    final out = <MasterLook>[];
    for (var i = 0, count = await _count('getMasterPages'); i < count; i++) {
      final v = await api([
        ..._master(i),
        {'get': ['title', 'CharColor'], 'let': 'tc'},
        {'get': ['title', 'CharFontName'], 'let': 'tf'},
        {'get': ['body', 'CharColor'], 'let': 'bc'},
        {'get': ['body', 'CharFontName'], 'let': 'bf'},
        {'out': {r'$ref': 'tc'}},
        {'out': {r'$ref': 'bc'}},
        {'out': {r'$ref': 'tf'}},
        {'out': {r'$ref': 'bf'}},
      ]);
      var fill = 0, colour = 0xffffff;
      try {
        final b = await api([
          ..._page('getMasterPages', i),
          {'get': ['page', 'Background'], 'let': 'bg'},
          {'get': ['bg', 'FillStyle'], 'let': 's'},
          {'get': ['bg', 'FillColor'], 'let': 'c'},
          {'out': {r'$ref': 's'}},
          {'out': {r'$ref': 'c'}},
        ]);
        fill = b[0] == 0 || '${b[0]}' == 'NONE' ? 0 : 1;
        colour = b[1] as int;
      } on StepError {
        // A master with no background of its own.
      }
      final places = (await _places('getMasterPages', [i])).single;
      out.add(MasterLook(fill, colour, v[0] as int, v[1] as int, v[2] as String, v[3] as String, titleBox: places.title?.box, bodyBox: places.body?.box));
    }
    return out;
  }

  /// The twelve theme colours of the master that [page] leads to (a master
  /// itself, or a slide), or null where there are none.
  Future<List<int>?> _scheme(List<Map<String, Object?>> master) async {
    try {
      final v = await api([
        ...master,
        {'get': ['page', 'Theme'], 'let': 'theme'},
        {'call': ['theme', 'getColorSet'], 'let': 'c'},
        {'out': {r'$ref': 'c'}},
      ]);
      return (v.single as List).cast<int>();
    } on StepError {
      return null;
    }
  }

  /// Charts in [from]'s colours, or LibreOffice's own for a new chart, take
  /// the accents of [to].
  Future<List<String>> _themeCharts(List<int> to, [List<int>? from]) => step(
      'chart.theme',
      [for (final c in [...to.sublist(4, 10), ...?from?.sublist(4, 10), ..._chartColours]) c.toRadixString(16)],
      false);

  /// Gives a chart just put on a slide the theme's colours.
  Future<void> themeNewChart() async {
    if (kind != DocKind.slides || closed) return;
    final colours = await _scheme([
      {'call': ['controller', 'getCurrentPage'], 'let': 'slide'},
      {'call': ['slide', 'getMasterPage'], 'let': 'page'},
    ]);
    // LibreOffice's own theme: a chart keeps the colours it came with.
    if (colours == null || colours[4] == 0x18a303) return;
    if ((await _themeCharts(colours)).isNotEmpty) thumbnail();
  }

  Future<void> _paint(List<MasterLook> looks, [List<PlaceMoved> slides = const []]) async {
    for (final (i, look) in looks.indexed) {
      await api([
        ..._master(i),
        {'set': ['title', 'CharColor', look.title]},
        {'set': ['title', 'CharFontName', look.headingFont]},
        {'set': ['body', 'CharColor', look.body]},
        {'set': ['body', 'CharFontName', look.bodyFont]},
        {'new': 'com.sun.star.drawing.Background', 'let': 'bg'},
        {'set': ['bg', 'FillStyle', look.fill]},
        {'set': ['bg', 'FillColor', look.background]},
        {'set': ['page', 'Background', {r'$ref': 'bg'}]},
      ]);
      if (look.titleBox != null || look.bodyBox != null) {
        final places = (await _places('getMasterPages', [i])).single;
        if (look.titleBox != null && places.title != null) await api(_put('getMasterPages', i, places.title!.shape, look.titleBox!));
        if (look.bodyBox != null && places.body != null) await api(_put('getMasterPages', i, places.body!.shape, look.bodyBox!));
      }
    }
    // Every slide's in one request (see _places).
    if (slides.isNotEmpty) {
      await api([
        for (final s in slides) ...[
          ..._put('getDrawPages', s.slide, s.shape, s.box),
          // Over the words themselves: what a file wrote on each run of them
          // wins over the shape's own.
          {'call': ['shape', 'createTextCursor'], 'let': 'words'},
          {'call': ['words', 'gotoStart', false]},
          {'call': ['words', 'gotoEnd', true]},
          {'set': ['words', 'CharColor', s.colour]},
          {'set': ['words', 'CharFontName', s.font]},
        ],
      ]);
    }
    touched();
    thumbnail();
  }

  /// The theme's colours to every master, as one entry in LibreOffice's undo
  /// list; false if there was nothing to change.
  Future<bool> _colour(SlideTheme theme) async {
    final entry = 'Theme ${DateTime.now().microsecondsSinceEpoch}';
    return (await step('theme.colours', [entry, for (final c in theme.scheme) c.toRadixString(16)], false)).firstOrNull == '1';
  }

  Future<void> _again(List<String> prompts) async {
    // None given asks for them instead.
    if (prompts.isNotEmpty) await step('theme.prompts', prompts, false);
    thumbnail();
  }

  Future<void> _change(List<MasterLook> before, List<MasterLook> after, String? name, [SlideTheme? theme]) async {
    final d = deck!;
    final slidesBefore = <PlaceMoved>[], slidesAfter = <PlaceMoved>[];
    // PowerPoint's slides follow their master; LibreOffice's, read from a
    // file, have everything written on them. So what a slide's title and text
    // still share with the old master is changed to the new on each of them,
    // and what was given something of its own keeps it.
    final was = before.first, to = after.first;
    for (final now in await _places('getDrawPages', [for (var i = 0, count = await _count('getDrawPages'); i < count; i++) i])) {
      for (final (place, box, newBox, colour, newColour, font, newFont) in [
        (now.title, was.titleBox, to.titleBox, was.title, to.title, was.headingFont, to.headingFont),
        (now.body, was.bodyBox, to.bodyBox, was.body, to.body, was.bodyFont, to.bodyFont),
      ]) {
        if (place == null) continue;
        // "Automatic" is black on a light page.
        final followed = place.colour == colour || place.colour == -1 || colour == -1 && place.colour == 0;
        final next = (
          slide: place.slide,
          shape: place.shape,
          box: newBox != null && '$box' != '$newBox' ? newBox : place.box,
          colour: followed ? newColour : place.colour,
          font: place.font == font ? newFont : place.font,
        );
        if ('${next.box}' == '${place.box}' && next.colour == place.colour && next.font == place.font) continue;
        slidesBefore.add(place);
        slidesAfter.add(next);
      }
    }
    final prompts = await step('theme.prompts', const [], false);
    final atBefore = await _top();
    var entry = false;
    List<int>? scheme;
    if (theme != null) {
      scheme = await _scheme(_page('getMasterPages', 0));
      // First, as it repaints all that follows a theme colour, and what is set
      // after is more exact.
      entry = await _colour(theme);
    }
    if (scheme != null) {
      await _themeTables(scheme, theme!.scheme);
      await _themeMasters(scheme, theme.scheme);
    }
    await _paint(after, slidesAfter);
    await _again(prompts);
    final charts = theme == null ? <String>[] : await _themeCharts(theme.scheme, scheme);
    if (charts.isNotEmpty) thumbnail();
    d.themeUndo.add(ThemeStep(await _top(), before, after, d.theme, name, slidesBefore, slidesAfter)
      ..atBefore = atBefore
      ..colours = entry
      ..charts = charts);
    d.themeRedo.clear();
    d.theme = name;
  }

  /// Gives the whole presentation the theme [name].
  Future<void> applyTheme(String name) async {
    final theme = slideThemes[name];
    if (deck == null || theme == null || closed) return;
    endTyping();
    final before = await masterLooks();
    await hold(() => _change(before, [for (final _ in before) MasterLook.of(theme)], name, theme));
  }

  /// The slide master edited: [look] for every master slide. A place left
  /// where it was is not moved on any slide.
  Future<void> changeMaster(MasterLook look) async {
    if (deck == null || closed) return;
    endTyping();
    final before = await masterLooks();
    await hold(() => _change(before, [for (final _ in before) look], deck!.theme));
  }

  /// Puts the picture at [path] on the master slide, [at] giving its left,
  /// top and width as parts of the page.
  Future<void> addLogo(String path, List<double> at) async {
    if (deck == null || closed) return;
    endTyping();
    final back = part, url = await bring(path);
    // Twips to hundredths of a millimetre.
    final wide = width * 2540 / 1440, high = height * 2540 / 1440;
    look('.uno:SlideMasterPage');
    await settled();
    try {
      // The master now shown is the one of the slide that was.
      Future<int> shapes() async => (await api([
            {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
            {'call': ['page', 'getCount'], 'let': 'n'},
            {'out': {r'$ref': 'n'}},
          ])).single as int;
      final before = await shapes();
      run('.uno:InsertGraphic', {'FileName': ('string', url)});
      var count = before;
      for (var i = 0; i < 100 && count == before && !closed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        count = await shapes();
      }
      if (count == before) return;
      final picture = [
        {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
        {'call': ['page', 'getByIndex', count - 1], 'let': 'shape'},
      ];
      final size = (await api([...picture, {'call': ['shape', 'getSize'], 'let': 's'}, {'out': {r'$ref': 's'}}])).single as Map;
      final w = wide * at[2], h = w * (size['Height'] as int) / (size['Width'] as int);
      // A place from the right or the bottom is given as below 0.
      final x = at[0] < 0 ? wide * (1 + at[0]) - w : wide * at[0];
      final y = at[1] < 0 ? high * (1 + at[1]) - h : high * at[1];
      await api([
        ...picture,
        {'call': ['shape', 'setSize', {r'$struct': 'com.sun.star.awt.Size', 'Width': w.round(), 'Height': h.round()}]},
        {'call': ['shape', 'setPosition', {r'$struct': 'com.sun.star.awt.Point', 'X': x.round(), 'Y': y.round()}]},
      ]);
      engine.key(0, 0, 1281);
      engine.key(1, 0, 1281);
    } finally {
      look('.uno:CloseMasterView');
      await settled();
      setPart(back.clamp(0, parts.length - 1));
      thumbnail();
    }
  }

  /// The person's last change in Undo's list.
  Future<String?> _top() async => (await history()).firstOrNull;

  /// Undoes (or redoes) a change of the masters, if that was the last thing
  /// done.
  Future<bool> _themeBack(bool redo) async {
    final d = deck!;
    final from = redo ? d.themeRedo : d.themeUndo;
    if (from.isEmpty || (redo ? from.last.atBefore : from.last.at) != await _top()) return false;
    final step = from.removeLast();
    final prompts = await this.step('theme.prompts', const [], false);
    // LibreOffice's own list takes the colours back, or puts them on again.
    if (step.colours) {
      final master = _page('getMasterPages', 0);
      final was = await _scheme(master);
      await _one(redo);
      await settled();
      final now = await _scheme(master);
      if (was != null && now != null) {
        await _themeTables(was, now);
        await _themeMasters(was, now);
      }
    }
    await _paint(redo ? step.after : step.before, redo ? step.slidesAfter : step.slidesBefore);
    await _again(prompts);
    if (step.charts.isNotEmpty) {
      await this.step('chart.paint', [
        for (final [slide, shape, series, point, was, now] in step.charts.map((l) => l.split(' '))) '$slide $shape $series $point ${redo ? now : was}',
      ], false);
      thumbnail();
    }
    d.theme = redo ? step.nameAfter : step.nameBefore;
    (redo ? d.themeUndo : d.themeRedo).add(step);
    return true;
  }

  /// Undo or redo: a change of several all at once.
  Future<void> stepBack({bool redo = false}) => hold(() async {
        final words = typing;
        await _stepBack(redo);
        if (kind != DocKind.slides || words || closed) return;
        // One slide picked again, the one in view.
        await settled();
        setPart(part.clamp(0, parts.length - 1));
      });

  Future<void> _stepBack(bool redo) async {
    final d = deck;
    final command = redo ? '.uno:Redo' : '.uno:Undo';
    // Text being typed has its own undo.
    if (typing) return run(command);
    // Only what [run] does not come back here for.
    if (kind != DocKind.slides) return run(command);
    if (d == null) return _one(redo);
    if (await _themeBack(redo)) return;
    final list = await history(redo: redo);
    if (list.isEmpty) return;
    var times = 1;
    for (final c in d.compounds.reversed) {
      if (c.contains(list.first)) {
        times = c.length;
        break;
      }
    }
    for (var i = 0; i < times; i++) {
      await _one(redo);
    }
    await settled();
  }
}
