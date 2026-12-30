// Undo after saving: LibreOffice leaves pages of its own on its Undo list when
// it writes a .pptx. However much is undone, however fast, no slide appears or
// goes that nobody touched, and it stops at the file as it was opened.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/engine/engine.dart';

import '../tool/corpus.dart';
import 'apart.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';

Future<void> wait([int ms = 2000]) => Future<void>.delayed(Duration(milliseconds: ms));

/// How many slides there are, and each one's words and notes.
Future<List<String>> read(DocSession s) async {
  final out = <String>[];
  for (var i = 0; i < s.parts.length; i++) {
    final page = <Map<String, Object?>>[
      {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
      {'call': ['pages', 'getByIndex', i], 'let': 'page'},
    ];
    final count = (await s.api([...page, {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
    final words = <String>[];
    for (var n = 0; n < count; n++) {
      try {
        words.add('${(await s.api([...page, {'call': ['page', 'getByIndex', n], 'let': 'shape'}, {'call': ['shape', 'getString'], 'let': 'w'}, {'out': {r'$ref': 'w'}}])).single}');
      } on StepError {
        words.add('-'); // no text in it
      }
    }
    out.add('${words.join(' / ')} // ${(await s.step('notes.get', ['$i'], false)).first}');
  }
  return out;
}

void main() {
  apart();
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Directory.systemTemp.createTempSync('foundry-undo');
  tearDownAll(() => dir.deleteSync(recursive: true));
  final spec = EngineSpec(binary: binary.absolute.path);

  // The corpus deck has layouts no slide uses, as PowerPoint's own files do:
  // the case where a save adds and removes pages.
  Future<DocSession> open(String name) async {
    pptx('${dir.path}/$name.pptx');
    final s = await DocSession.open(spec, source: '${dir.path}/$name.pptx');
    await wait();
    return s;
  }

  for (final quick in [true, false]) {
    test('notes and saves, then twenty undos ${quick ? 'at once' : 'one by one'}', () async {
      final s = await open('o$quick');
      final opened = await read(s);
      final states = [opened];
      for (var i = 0; i < 3; i++) {
        await s.step('notes.set', ['$i', 'note $i'], true);
        states.add(await read(s));
        expect(await s.save('${dir.path}/w$quick.pptx'), null);
        if (i == 1) expect(await s.save('${dir.path}/w$quick.pptx'), null);
        expect(await read(s), states.last, reason: 'after save $i');
      }
      for (var i = 0; i < 20; i++) {
        if (quick) {
          s.run('.uno:Undo');
          continue;
        }
        await s.stepBack();
        final left = states.length - 2 - i;
        expect(await read(s), states[left < 0 ? 0 : left], reason: 'after undo $i');
      }
      await s.undoing;
      await wait();
      expect(await read(s), opened);
      expect(await s.save('${dir.path}/w$quick.pptx'), null);
      expect(await read(s), opened);
      await s.close();
    }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));
  }

  test('undos pressed while a save runs', () async {
    final s = await open('during');
    final opened = await read(s);
    for (var round = 0; round < 3; round++) {
      await s.step('notes.set', ['0', 'round $round'], true);
      final saving = s.save('${dir.path}/during-out.pptx');
      for (var i = 0; i < 4; i++) {
        await wait(40);
        s.run('.uno:Undo');
      }
      expect(await saving, null);
      await s.undoing;
    }
    await wait();
    expect(await read(s), opened);
    expect(await s.save('${dir.path}/during-out.pptx'), null);
    await s.close();
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));

  test('a theme taken back after a save', () async {
    final s = await open('theme');
    final opened = await read(s);
    await s.applyTheme('Midnight');
    expect(await s.save('${dir.path}/theme-out.pptx'), null);
    await s.stepBack();
    expect(s.deck!.theme, isNot('Midnight'));
    expect(s.deck!.themeUndo, isEmpty);
    expect(await read(s), opened);
    expect(await s.save('${dir.path}/theme-out.pptx'), null);
    await s.close();
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));

  test('a save does not empty Redo where it adds no pages', () async {
    var s = await DocSession.open(spec, kind: DocKind.slides);
    await wait();
    await s.step('notes.set', ['0', 'first'], true);
    await s.step('notes.set', ['0', 'second'], true);
    await s.stepBack();
    expect(await s.save('${dir.path}/redo.pptx'), null);
    await s.stepBack(redo: true);
    expect((await s.step('notes.get', ['0'], false)).first, 'second');
    await s.close();
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));
}
