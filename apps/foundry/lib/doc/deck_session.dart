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

  /// Saving a .pptx, LibreOffice adds a slide for a moment and leaves taking
  /// it away again in the undo list: [save] is run and such entries are noted,
  /// for [stepBack] to get past.
  Future<T> outsideUndo<T>(Future<T> Function() save) async {
    final d = deck;
    if (d == null) return save();
    final before = (await history()).toSet();
    final result = await save();
    d.artefacts.addAll((await history()).where((t) => !before.contains(t)));
    return result;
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
    final back = part;
    walking = true;
    try {
      await compound(() async {
        for (final i in which) {
          if (i >= parts.length) continue;
          if (part != i) setPart(i);
          final name = d.newName();
          d.byName[name] = t;
          run('.uno:RenamePage', {'Name': ('string', name)});
          await settled();
          if (i >= parts.length || parts[i] != name) d.byName.remove(name);
        }
      });
    } finally {
      walking = false;
      if (part != back) {
        setPart(back);
      } else {
        touched();
      }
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
    }
  }

  /// The title's and the text's places on a page, with where they are.
  Future<({PlaceMoved? title, PlaceMoved? body})> _places(String pages, int i) async {
    PlaceMoved? title, body;
    final count = (await api([..._page(pages, i), {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
    for (var n = 0; n < count && (title == null || body == null); n++) {
      final v = await api([
        ..._page(pages, i),
        {'call': ['page', 'getByIndex', n], 'let': 'shape'},
        {'call': ['shape', 'getShapeType'], 'let': 't'},
        {'call': ['shape', 'getPosition'], 'let': 'p'},
        {'call': ['shape', 'getSize'], 'let': 's'},
        {'out': {r'$ref': 't'}},
        {'out': {r'$ref': 'p'}},
        {'out': {r'$ref': 's'}},
      ]);
      final kind = '${v[0]}';
      if (!kind.endsWith('TitleTextShape') && !kind.endsWith('OutlinerShape')) continue;
      final words = await api([
        ..._page(pages, i),
        {'call': ['page', 'getByIndex', n], 'let': 'shape'},
        {'call': ['shape', 'createTextCursor'], 'let': 'words'},
        {'call': ['words', 'gotoStart', false]},
        {'call': ['words', 'gotoEnd', true]},
        {'get': ['words', 'CharColor'], 'let': 'c'},
        {'get': ['words', 'CharFontName'], 'let': 'f'},
        {'out': {r'$ref': 'c'}},
        {'out': {r'$ref': 'f'}},
      ]);
      final at = v[1] as Map, size = v[2] as Map;
      final place = (slide: i, shape: n, box: [at['X'] as int, at['Y'] as int, size['Width'] as int, size['Height'] as int], colour: words[0] as int, font: words[1] as String);
      if (kind.endsWith('TitleTextShape')) title ??= place;
      if (kind.endsWith('OutlinerShape')) body ??= place;
    }
    return (title: title, body: body);
  }

  Future<void> _put(String pages, int page, int shape, List<int> box) => api([
        ..._page(pages, page),
        {'call': ['page', 'getByIndex', shape], 'let': 'shape'},
        // Or it grows to its words and will not be the height asked for.
        {'set': ['shape', 'TextAutoGrowHeight', false]},
        {'call': ['shape', 'setPosition', {r'$struct': 'com.sun.star.awt.Point', 'X': box[0], 'Y': box[1]}]},
        {'call': ['shape', 'setSize', {r'$struct': 'com.sun.star.awt.Size', 'Width': box[2], 'Height': box[3]}]},
      ]);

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
      final places = await _places('getMasterPages', i);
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
        final places = await _places('getMasterPages', i);
        if (look.titleBox != null && places.title != null) await _put('getMasterPages', i, places.title!.shape, look.titleBox!);
        if (look.bodyBox != null && places.body != null) await _put('getMasterPages', i, places.body!.shape, look.bodyBox!);
      }
    }
    for (final s in slides) {
      await _put('getDrawPages', s.slide, s.shape, s.box);
      await api([
        ..._page('getDrawPages', s.slide),
        {'call': ['page', 'getByIndex', s.shape], 'let': 'shape'},
        // Over the words themselves: what a file wrote on each run of them
        // wins over the shape's own.
        {'call': ['shape', 'createTextCursor'], 'let': 'words'},
        {'call': ['words', 'gotoStart', false]},
        {'call': ['words', 'gotoEnd', true]},
        {'set': ['words', 'CharColor', s.colour]},
        {'set': ['words', 'CharFontName', s.font]},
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
    for (var i = 0, count = await _count('getDrawPages'); i < count; i++) {
      final now = await _places('getDrawPages', i);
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
    final atBefore = (await history()).firstOrNull;
    var entry = false;
    List<int>? scheme;
    if (theme != null) {
      scheme = await _scheme(_page('getMasterPages', 0));
      // First, as it repaints all that follows a theme colour, and what is set
      // after is more exact.
      entry = await _colour(theme);
    }
    await _paint(after, slidesAfter);
    await _again(prompts);
    final charts = theme == null ? <String>[] : await _themeCharts(theme.scheme, scheme);
    if (charts.isNotEmpty) thumbnail();
    d.themeUndo.add(ThemeStep((await history()).firstOrNull, before, after, d.theme, name, slidesBefore, slidesAfter)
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

  /// Undoes (or redoes) a change of the masters, if that was the last thing
  /// done.
  Future<bool> _themeBack(bool redo) async {
    final d = deck!;
    final from = redo ? d.themeRedo : d.themeUndo;
    if (from.isEmpty || (redo ? from.last.atBefore : from.last.at) != (await history()).firstOrNull) return false;
    final step = from.removeLast();
    final prompts = await this.step('theme.prompts', const [], false);
    // LibreOffice's own list takes the colours back. A save has emptied what it
    // had to redo, and then the theme is chosen again.
    var again = false;
    if (step.colours) {
      if (!redo || (await history(redo: true)).firstOrNull == step.at) {
        await _one(redo);
        await settled();
      } else {
        again = await _colour(slideThemes[step.nameAfter]!);
      }
    }
    await _paint(redo ? step.after : step.before, redo ? step.slidesAfter : step.slidesBefore);
    await _again(prompts);
    if (again) step.at = (await history()).firstOrNull;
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

  /// Undo or redo: a change of several all at once, and past what saving left.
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
    var list = await history(redo: redo);
    final artefacts = redo ? 0 : list.takeWhile(d.artefacts.contains).length;
    // Nothing but what saving left: nothing of the user's to take back.
    if (list.length <= artefacts) return;
    final before = [...parts], back = part;
    for (var i = 0; i < artefacts; i++) {
      await _one(redo);
    }
    var times = 1;
    for (final c in d.compounds.reversed) {
      if (c.contains(list[artefacts])) {
        times = c.length;
        break;
      }
    }
    for (var i = 0; i < times; i++) {
      await _one(redo);
    }
    await settled();
    if (artefacts == 0) return;
    // The slides LibreOffice had added for saving have come back: away again.
    final seen = (await history()).toSet();
    var left = artefacts;
    for (var i = parts.length - 1; i >= 0 && left > 0; i--) {
      if (before.contains(parts[i]) || d.byName.containsKey(parts[i])) continue;
      setPart(i);
      run('.uno:DeletePage');
      await settled();
      left--;
    }
    d.artefacts.addAll((await history()).where((t) => !seen.contains(t)));
    setPart(back.clamp(0, parts.length - 1));
  }
}
