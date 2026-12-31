// Undo and Redo after saving: writing a .pptx, LibreOffice adds and takes away
// pages of its own, which must not reach either list. However much is undone, however fast, no slide appears or
// goes that nobody touched, and it stops at the file as it was opened.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/zip.dart';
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

  test('a presentation without a single shape is saved', () async {
    final s = await open('bare');
    for (final pages in ['getDrawPages', 'getMasterPages']) {
      final all = [{'call': ['doc', pages], 'let': 'pages'}];
      final count = (await s.api([...all, {'call': ['pages', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int;
      for (var i = 0; i < count; i++) {
        final page = [...all, {'call': ['pages', 'getByIndex', i], 'let': 'page'}];
        for (var left = (await s.api([...page, {'call': ['page', 'getCount'], 'let': 'n'}, {'out': {r'$ref': 'n'}}])).single as int; left > 0; left--) {
          await s.api([...page, {'call': ['page', 'getByIndex', 0], 'let': 'shape'}, {'call': ['page', 'remove', {r'$ref': 'shape'}]}]);
        }
      }
    }
    await expectLater(s.step('save.begin', const [], false), throwsA(isA<StepError>()), reason: 'the case this is about');
    expect(await s.save('${dir.path}/bare-saved.pptx'), null);
    expect(File('${dir.path}/bare-saved.pptx').lengthSync(), greaterThan(1000));
    await s.close();
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 2)));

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

  /// The notes of each slide of the file at [path], in order.
  List<String> notesIn(String path) {
    final zip = Zip.read(File(path).readAsBytesSync())!;
    return [
      for (final slide in zip.slides())
        () {
          final rels = zip.text(slide.replaceFirst('slides/', 'slides/_rels/') + '.rels')!;
          final notes = RegExp(r'notesSlides/(notesSlide\d+\.xml)').firstMatch(rels)?[1];
          if (notes == null) return '';
          // The box of the notes, not the slide's number beside it.
          final body = zip.text('ppt/notesSlides/$notes')!.split('<p:sp>').firstWhere((p) => p.contains('type="body"'), orElse: () => '');
          return [for (final m in RegExp(r'<a:t>([^<]*)</a:t>').allMatches(body)) m[1]].join();
        }(),
    ];
  }

  /// The same of the copy kept against a crash, which is an .odp.
  List<String> keptNotes(String path) {
    final zip = Zip.read(File(path).readAsBytesSync())!;
    return [
      for (final page in zip.text('content.xml')!.split('<draw:page ').skip(1))
        RegExp(r'<text:(?:p|span)[^>]*>([^<]+)<')
            .allMatches(RegExp(r'<presentation:notes[ >].*?</presentation:notes>', dotAll: true).firstMatch(page)?[0] ?? '')
            .map((m) => m[1])
            .join(),
    ];
  }

  // Saving a .pptx with layouts no slide uses adds pages and takes them away,
  // which emptied Redo.
  test('Undo and Redo both work across saves, by hand and on their own, and each file is right', () async {
    final s = await open('redo');
    final opened = await read(s);
    final states = [opened];
    for (final note in ['Asha one', 'Ben two', 'Asha three']) {
      await s.step('notes.set', ['0', note], true);
      states.add(await read(s));
    }
    var at = states.length - 1;
    String noteAt() => states[at].first.split(' // ').last;
    final to = '${dir.path}/redo-out.pptx';
    final kept = File('${s.recovery.directory.path}/autosave.odp');
    Future<void> saves(String when) async {
      final count = s.parts.length;
      expect(await s.save(to), null);
      expect(notesIn(to), hasLength(count), reason: when);
      expect(notesIn(to).first, noteAt(), reason: when);
      expect(await read(s), states[at], reason: when);
    }

    Future<void> go(bool redo) async {
      await s.stepBack(redo: redo);
      at += redo ? 1 : -1;
      expect(await read(s), states[at], reason: '${redo ? 'redo' : 'undo'} to $at');
      // The copy kept against a crash is a save too.
      // One already on its way may have to end first.
      for (var i = 0; i < 100 && (!kept.existsSync() || keptNotes(kept.path).first != noteAt()); i++) {
        await s.autosave();
        await wait(100);
      }
      expect(keptNotes(kept.path), hasLength(opened.length), reason: 'the kept copy at $at');
      expect(keptNotes(kept.path).first, noteAt(), reason: 'the kept copy at $at');
      expect(await read(s), states[at], reason: 'after the kept copy at $at');
    }

    await saves('first');
    await go(false);
    await go(false);
    await saves('two undone');
    await go(true);
    await saves('one redone');
    await go(true);
    await go(false);
    await go(false);
    await go(false);
    await saves('all undone');
    for (var i = 0; i < 3; i++) {
      await go(true);
    }
    await saves('all redone');
    await s.close();
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));

  test('a theme taken back, saved, and put on again', () async {
    final s = await open('themed');
    final opened = await read(s);
    await s.applyTheme('Midnight');
    await s.stepBack();
    final to = '${dir.path}/themed-out.pptx';
    expect(await s.save(to), null);
    expect(await s.history(redo: true), isNotEmpty);
    await s.stepBack(redo: true);
    expect(s.deck!.theme, 'Midnight');
    expect(await read(s), opened);
    expect(await s.save(to), null);
    expect(Zip.read(File(to).readAsBytesSync())!.text('ppt/theme/theme1.xml'), contains('name="Midnight"'));
    await s.stepBack();
    expect(s.deck!.theme, isNot('Midnight'));
    expect(await read(s), opened);
    await s.close();
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));

  test('a save does not empty Redo of a new presentation', () async {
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
