// "Saved" and "Not saved" say what is so, in all three apps: after a save
// LibreOffice tells again of what it already has, which is not a change, and
// every change after it is one, also in the first moment.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/ui/transition_panel.dart';

import 'apart.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';

Future<void> pause([int ms = 800]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  apart();
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Directory.systemTemp.createTempSync('foundry-saved');
  tearDownAll(() => dir.deleteSync(recursive: true));

  Future<void> chart(DocSession s) async {
    s.run('.uno:InsertObjectChart');
    await pause(2000);
    s.engine.key(0, 0, 1281);
    s.engine.key(1, 0, 1281);
    await pause(2000);
  }

  /// Each change made straight after a save, as Foundry's buttons make it.
  Future<void> each(DocKind kind, String ext, Map<String, Future<void> Function(DocSession)> changes) async {
    final s = await DocSession.open(EngineSpec(binary: binary.absolute.path), kind: kind);
    try {
      await pause(2000);
      await chart(s);
      final to = '${dir.path}/saved.$ext';
      for (final change in changes.entries) {
        expect(await s.save(to), isNull);
        expect(s.modified, isFalse, reason: 'just saved, before ${change.key}');
        await change.value(s);
        expect(s.modified, isTrue, reason: '${change.key} straight after a save');
        await pause(3000);
        expect(s.modified, isTrue, reason: '${change.key}, a moment later');
        expect(await s.save(to), isNull);
        await pause(4000);
        expect(s.modified, isFalse, reason: 'saved after ${change.key}, and nothing done since');
      }
      // Not through any of Foundry's ways, as a fill dragged or LibreOffice's
      // own shortcut would be, then what the view does after input.
      if (kind == DocKind.text) {
        await s.api([
          {'call': ['doc', 'getText'], 'let': 'text'},
          {'call': ['text', 'getEnd'], 'let': 'end'},
          {'call': ['end', 'setString', 'words']},
        ]);
      } else {
        s.engine.key(0, 0, 1281);
        s.engine.key(1, 0, 1281);
        s.engine.uno(kind == DocKind.sheet ? '.uno:InsertRowsBefore' : '.uno:InsertPage');
      }
      await pause(1000);
      s.askIfChanged();
      await pause(3000);
      expect(s.modified, isTrue, reason: 'changed since the save');
    } finally {
      await s.close();
    }
  }

  const slow = Timeout(Duration(minutes: 4));

  test('a text document', () => each(DocKind.text, 'docx', {
        'a chart changed': (s) => s.step('chart.set', ['Pie', '', '']),
        'bold': (s) async => s.run('.uno:Bold'),
      }), skip: noEngine, timeout: slow);

  test('a spreadsheet', () => each(DocKind.sheet, 'xlsx', {
        'a chart changed': (s) => s.step('chart.set', ['Pie', '', '']),
        'bold': (s) async => s.run('.uno:Bold'),
      }), skip: noEngine, timeout: slow);

  test('a presentation', () => each(DocKind.slides, 'pptx', {
        'a chart changed': (s) => s.step('chart.set', ['Pie', '', '']),
        'an animation': (s) async {
          await s.api([
            {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
            {'call': ['page', 'getByIndex', 0], 'let': 'shape'},
            {'call': ['controller', 'select', {r'$ref': 'shape'}]},
          ]);
          await s.step('anim.add', ['appear']);
        },
        'a theme': (s) => s.applyTheme('Midnight'),
        'notes': (s) => s.step('notes.set', [0, 'say this']),
        'a transition': (s) => applyTransition(s, const Transition('fade'), all: true),
      }), skip: noEngine, timeout: slow);

  test('a presentation of our own is saved again without anything missed', () async {
    final spec = EngineSpec(binary: binary.absolute.path);
    var s = await DocSession.open(spec, kind: DocKind.slides);
    try {
      await pause(2000);
      s.run('.uno:InsertPage');
      await s.settled();
      await s.step('notes.set', [0, 'Notes one']);
      await applyTransition(s, const Transition('fade'), all: true);
      var from = '${dir.path}/own.pptx';
      expect(await s.save(from), isNull);
      for (var round = 1; round <= 3; round++) {
        await s.close();
        s = await DocSession.open(spec, source: from);
        await pause(2000);
        if (round == 2) await s.applyTheme('Midnight');
        final to = '${dir.path}/own$round.pptx';
        expect(await s.save(to), isNull);
        expect(compareFiles(from, to), isEmpty, reason: 'saved for the ${round + 1}. time');
        from = to;
      }
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: slow);

  test('a themed presentation with empty boxes is not said to lose a font', () async {
    final spec = EngineSpec(binary: binary.absolute.path);
    var s = await DocSession.open(spec, kind: DocKind.slides);
    try {
      await pause(2000);
      s.run('.uno:InsertPage');
      await s.settled();
      await s.applyTheme('Midnight');
      final first = '${dir.path}/themed.pptx', again = '${dir.path}/themed2.pptx';
      expect(await s.save(first), isNull);
      await s.close();
      s = await DocSession.open(spec, source: first);
      await pause(2000);
      expect(await s.save(again), isNull);
      expect(compareFiles(first, again), isEmpty);
      // Read again, themed, taken back and saved.
      await s.close();
      s = await DocSession.open(spec, source: again);
      await pause(2000);
      await s.applyTheme('Forest');
      await s.stepBack();
      final last = '${dir.path}/themed3.pptx';
      expect(await s.save(last), isNull);
      expect(compareFiles(again, last), isEmpty);
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: slow);

  test('a new slide\'s title is still centred after saving and opening again', () async {
    Future<int> align(DocSession s) async {
      final got = await s.api([
        {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
        {'call': ['page', 'getByIndex', 0], 'let': 'shape'},
        {'call': ['shape', 'createTextCursor'], 'let': 'c'},
        {'get': ['c', 'ParaAdjust'], 'let': 'a'},
        {'out': {r'$ref': 'a'}},
      ]);
      return got.single as int;
    }

    final spec = EngineSpec(binary: binary.absolute.path);
    var s = await DocSession.open(spec, kind: DocKind.slides);
    final to = '${dir.path}/centred.pptx';
    await s.settled();
    expect(await s.save(to), isNull);
    await s.close();
    for (var i = 0; i < 2; i++) {
      s = await DocSession.open(spec, source: to);
      await s.settled();
      s.run('.uno:InsertPage');
      await s.settled();
      expect(await align(s), 3, reason: 'centred, opening number ${i + 1}');
      expect(await s.save(), isNull);
      await s.close();
    }
  }, skip: noEngine, timeout: slow);
}
