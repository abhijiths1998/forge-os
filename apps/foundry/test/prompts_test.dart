// An empty box on a slide only prompts ("Click to add Title"). No step may
// write the prompt into it as words, which would be saved, shown and printed.
// Each step is taken on a deck read from its file again: there some of the
// empty boxes are no longer marked as prompting.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/themes.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/ui/transition_panel.dart';

import '../tool/corpus.dart';
import 'apart.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';

Future<void> pause([int ms = 800]) => Future<void>.delayed(Duration(milliseconds: ms));

/// The parts of the saved file that hold a prompt as words.
List<String> prompted(String path) {
  final zip = Zip.read(File(path).readAsBytesSync())!;
  return [
    for (final part in zip.names)
      if ((part.startsWith('ppt/slides/slide') || part.startsWith('ppt/notesSlides/notes')) && zip.text(part)!.contains('Click to ')) part,
  ];
}

Future<void> run(DocSession s, String command, [Map<String, (String, Object)>? args]) async {
  s.run(command, args);
  await s.settled();
}

Future<void> pick(DocSession s, int shape) => s.api([
      {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
      {'call': ['page', 'getByIndex', shape], 'let': 'shape'},
      {'call': ['controller', 'select', {r'$ref': 'shape'}]},
    ]);

void main() {
  apart();
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Directory.systemTemp.createTempSync('foundry-prompts');
  tearDownAll(() => dir.deleteSync(recursive: true));
  final spec = EngineSpec(binary: binary.absolute.path);
  final picture = File('${dir.path}/p.png')..writeAsBytesSync(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP8z8DAwMDAxMDAwMDAAAAOGwEDjzs7ZwAAAABJRU5ErkJggg=='));

  Future<DocSession> open(String? source) async {
    final s = await DocSession.open(spec, kind: DocKind.slides, source: source);
    await pause(2000);
    return s;
  }

  /// A new deck, or [source], with slides of several layouts added and only
  /// some of their boxes written in.
  Future<String> made(String name, [String? source]) async {
    final s = await open(source);
    for (final layout in [1, 1, 3, 19, 0]) {
      await run(s, '.uno:InsertPage');
      await run(s, '.uno:AssignLayout', {'WhatLayout': ('long', layout)});
    }
    await s.api([
      {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
      {'call': ['page', 'getByIndex', 0], 'let': 'shape'},
      {'set': ['shape', 'IsEmptyPresentationObject', false]},
      {'call': ['shape', 'setString', 'Plan']},
    ]);
    final to = '${dir.path}/$name.pptx';
    expect(await s.save(to), isNull);
    expect(prompted(to), isEmpty, reason: 'as made');
    await s.close();
    return to;
  }

  final steps = <String, Future<void> Function(DocSession)>{
    'nothing': (s) async {},
    for (final theme in slideThemes.keys) 'the theme $theme': (s) => s.applyTheme(theme),
    'a theme undone and redone': (s) async {
      await s.applyTheme('Midnight');
      await s.stepBack();
      await s.stepBack(redo: true);
    },
    'a theme after a save': (s) async {
      await s.save('${dir.path}/between.pptx');
      await s.applyTheme('Midnight');
      await s.save('${dir.path}/between.pptx');
      await s.stepBack();
    },
    'the slide master': (s) => s.changeMaster(MasterLook.of(slideThemes['Midnight']!)),
    'a picture on the master': (s) => s.addLogo(picture.path, const [.02, .02, .1]),
    'another layout': (s) async {
      s.setPart(1);
      await run(s, '.uno:AssignLayout', {'WhatLayout': ('long', 3)});
      await run(s, '.uno:AssignLayout', {'WhatLayout': ('long', 1)});
    },
    'a transition on all': (s) => applyTransition(s, const Transition('fade'), all: true),
    'animations': (s) async {
      s.setPart(1);
      await s.settled();
      await pick(s, 1);
      await s.step('anim.add', ['fade'], true);
      await s.step('anim.list', const [], false);
      await s.step('anim.clear', const [], true);
      await s.step('anim.add', ['appear'], true);
    },
    'notes': (s) => s.step('notes.set', [2, 'Say this'], true),
    'moving a slide': (s) => s.moveSlide(1, 4),
    'duplicating a slide': (s) async {
      s.setPart(2);
      await s.duplicateSlide();
    },
    'find and replace': (s) => run(s, '.uno:ExecuteSearch', {
          'SearchItem.SearchString': ('string', 'Plan'),
          'SearchItem.ReplaceString': ('string', 'Scheme'),
          'SearchItem.Command': ('long', 3),
        }),
    'spelling marks': (s) => run(s, '.uno:SpellOnline'),
    'a new chart': (s) async {
      s.setPart(1);
      await run(s, '.uno:InsertObjectChart');
      s.engine.key(0, 0, 1281);
      s.engine.key(1, 0, 1281);
      await pause(2000);
      await s.themeNewChart();
    },
    'the show and an export': (s) async {
      await s.show();
      expect(await s.exportPdf('${dir.path}/a.pdf'), isNull);
    },
    'undo of a deletion': (s) async {
      s.setPart(2);
      await run(s, '.uno:DeletePage');
      await s.stepBack();
    },
  };

  Future<void> every(String base) async {
    for (final entry in steps.entries) {
      final s = await open(base);
      try {
        await entry.value(s);
        await s.settled();
        await pause();
        final to = '${dir.path}/after.pptx';
        expect(await s.save(to), isNull, reason: entry.key);
        expect(prompted(to), isEmpty, reason: entry.key);
      } finally {
        await s.close();
      }
    }
  }

  const slow = Timeout(Duration(minutes: 8));

  test('a slide duplicated has its transition too', () async {
    final s = await open(await made('twice'));
    try {
      s.setPart(1);
      await s.settled();
      await applyTransition(s, const Transition('wipe'));
      final slides = s.parts.length;
      await s.duplicateSlide();
      expect(s.parts.length, slides + 1);
      final to = '${dir.path}/twice-after.pptx';
      expect(await s.save(to), isNull);
      final zip = Zip.read(File(to).readAsBytesSync())!;
      for (final n in [2, 3]) {
        expect(zip.text('ppt/slides/slide$n.xml'), contains('<p:wipe'), reason: 'slide $n');
      }
      // One change to take back.
      await s.stepBack();
      await s.settled();
      expect(s.parts.length, slides);
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: slow);

  test('after Undo, Duplicate and Delete take the one slide in view', () async {
    final s = await open(await made('after-undo'));
    try {
      final slides = s.parts.length;
      s.setPart(1);
      await run(s, '.uno:DeletePage');
      await s.save('${dir.path}/between.pptx');
      await s.stepBack();
      await s.settled();
      expect(s.parts.length, slides);
      await s.duplicateSlide();
      expect(s.parts.length, slides + 1);
      await run(s, '.uno:DeletePage');
      expect(s.parts.length, slides);
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: slow);

  test('no step writes a prompt into an empty box, in a deck made here', () async {
    await every(await made('ours'));
  }, skip: noEngine, timeout: slow);

  test('nor in one that came from PowerPoint', () async {
    pptx('${dir.path}/from.pptx');
    await every(await made('theirs', '${dir.path}/from.pptx'));
  }, skip: noEngine, timeout: slow);
}
