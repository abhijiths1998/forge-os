// What an open presentation does with its deck: saving it in, giving slides a
// transition, and undo for changes made of several of LibreOffice's.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../engine/engine.dart';
import 'deck.dart';
import 'session.dart';
import 'themes.dart';
import 'transitions.dart';

/// Where the deck is kept beside a recovery copy.
const deckFile = 'showpiece.json';

extension DeckSession on DocSession {
  /// Puts into [saved] what LibreOffice left out, and opens it once to see
  /// that it is whole. Null, or what went wrong.
  Future<String?> finishDeck(File saved, String ext) async {
    final d = deck;
    if (d == null || !deckFormats.contains(ext) || password.isNotEmpty) return null;
    final whole = d.patch(await saved.readAsBytes(), parts);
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

  /// Gives the slides at [which] the transition [t] (none if null).
  Future<void> setTransition(List<int> which, Transition? t) async {
    final d = deck;
    if (d == null || closed) return;
    final back = part;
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
    if (part != back) setPart(back);
  }

  /// One entry back, or again, by the document's own undo manager: .uno:Undo
  /// passes over what Foundry's steps (api) made, as another view's doing.
  Future<void> _one(bool redo) async {
    try {
      await api([
        {'call': ['doc', 'getUndoManager'], 'let': 'u'},
        {'call': ['u', redo ? 'redo' : 'undo']},
      ]);
      touched();
    } on StepError {
      // Nothing left.
    }
  }

  Future<List<MasterLook>> _looks() async {
    final count = (await api([
      {'call': ['doc', 'getMasterPages'], 'let': 'm'},
      {'call': ['m', 'getCount'], 'let': 'n'},
      {'out': {r'$ref': 'n'}},
    ])).single as int;
    return [
      for (var i = 0; i < count; i++)
        await api([
          ..._master(i),
          {'get': ['title', 'CharColor'], 'let': 'tc'},
          {'get': ['title', 'CharFontName'], 'let': 'tf'},
          {'get': ['body', 'CharColor'], 'let': 'bc'},
          {'get': ['body', 'CharFontName'], 'let': 'bf'},
          {'out': {r'$ref': 'tc'}},
          {'out': {r'$ref': 'bc'}},
          {'out': {r'$ref': 'tf'}},
          {'out': {r'$ref': 'bf'}},
        ]).then((v) async {
          var fill = 0, colour = 0xffffff;
          try {
            final b = await api([
              ..._master(i),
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
          return MasterLook(fill, colour, v[0] as int, v[1] as int, v[2] as String, v[3] as String);
        }),
    ];
  }

  List<Map<String, Object?>> _master(int i) => [
        {'call': ['doc', 'getMasterPages'], 'let': 'pages'},
        {'call': ['pages', 'getByIndex', i], 'let': 'page'},
        {'call': ['page', 'getName'], 'let': 'name'},
        {'call': ['doc', 'getStyleFamilies'], 'let': 'families'},
        {'call': ['families', 'getByName', {r'$ref': 'name'}], 'let': 'family'},
        {'call': ['family', 'getByName', 'title'], 'let': 'title'},
        {'call': ['family', 'getByName', 'outline1'], 'let': 'body'},
      ];

  Future<void> _paint(List<MasterLook> looks) async {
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
    }
    touched();
    thumbnail();
  }

  /// Gives the whole presentation the theme [name].
  Future<void> applyTheme(String name) async {
    final d = deck, theme = slideThemes[name];
    if (d == null || theme == null || closed) return;
    endTyping();
    final before = await _looks();
    final after = [for (final _ in before) MasterLook.of(theme)];
    await _paint(after);
    d.themeUndo.add(ThemeStep((await history()).firstOrNull, before, after, d.theme, name));
    d.themeRedo.clear();
    d.theme = name;
  }

  /// Undoes (or redoes) a theme, if that was the last thing done.
  Future<bool> _themeBack(bool redo) async {
    final d = deck!;
    final from = redo ? d.themeRedo : d.themeUndo;
    if (from.isEmpty || from.last.at != (await history()).firstOrNull) return false;
    final step = from.removeLast();
    await _paint(redo ? step.after : step.before);
    d.theme = redo ? step.nameAfter : step.nameBefore;
    (redo ? d.themeUndo : d.themeRedo).add(step);
    return true;
  }

  /// Undo or redo: a change of several all at once, and past what saving left.
  Future<void> stepBack({bool redo = false}) async {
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
