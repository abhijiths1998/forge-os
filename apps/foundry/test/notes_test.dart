// The notes field belongs to the slide it was read from: nothing that walks
// over the slides or changes them puts one slide's notes on another.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/ui/notes_pane.dart';
import 'package:foundry/ui/transition_panel.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = !binary.existsSync();

void main() {
  test('keys and clicks that come while a step runs wait for it, in order', () async {
    final s = await DocSession.open(EngineSpec(binary: binary.absolute.path), kind: DocKind.slides);
    final done = <String>[];
    final step = s.hold(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      done.add('step');
    });
    s.input(() => done.add('click'));
    // One that starts a step of its own: the rest wait for that too.
    s.input(() {
      done.add('second click');
      s.hold(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        done.add('second step');
      });
      s.first(() => done.add('its press'));
    });
    s.input(() => done.add('key'));
    await step;
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(done, ['step', 'click', 'second click', 'second step', 'its press', 'key']);
    await s.close();
  }, skip: noEngine);

  testWidgets('every slide keeps its own notes and words through every step', (tester) async {
    final dir = Directory.systemTemp.createTempSync('foundry-notes');
    addTearDown(() => dir.deleteSync(recursive: true));
    final spec = EngineSpec(binary: binary.absolute.path);
    Future<T> real<T>(Future<T> Function() f) async => (await tester.runAsync(f)) as T;
    Future<void> rest([int ms = 1200]) async {
      await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
    }

    /// Each slide's words and notes.
    Future<List<String>> slides(DocSession s) async {
      final out = <String>[];
      for (var i = 0; i < s.parts.length; i++) {
        final page = [
          {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
          {'call': ['pages', 'getByIndex', i], 'let': 'page'},
        ];
        final words = <String>[];
        for (var n = 0; n < 2; n++) {
          words.add('${(await s.api([...page, {'call': ['page', 'getByIndex', n], 'let': 'shape'}, {'call': ['shape', 'getString'], 'let': 't'}, {'out': {r'$ref': 't'}}])).single}');
        }
        out.add('${words.join(' / ')} / ${(await s.step('notes.get', [i], false)).single}');
      }
      return out;
    }

    final first = '${dir.path}/first.pptx';
    var want = [for (var i = 1; i <= 6; i++) 'Title $i / Body $i / Notes $i'];
    await real(() async {
      final s = await DocSession.open(spec, kind: DocKind.slides);
      await Future<void>.delayed(const Duration(seconds: 2));
      for (var i = 0; i < want.length; i++) {
        if (i > 0) {
          s.run('.uno:InsertPage');
          await s.settled();
        }
        for (final (n, word) in ['Title', 'Body'].indexed) {
          await s.api([
            {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
            {'call': ['pages', 'getByIndex', i], 'let': 'page'},
            {'call': ['page', 'getByIndex', n], 'let': 'shape'},
            {'call': ['shape', 'setString', '$word ${i + 1}']},
          ]);
        }
        await s.step('notes.set', [i, 'Notes ${i + 1}']);
      }
      expect(await s.save(first), isNull);
      await s.close();
    });

    final s = await real(() => DocSession.open(spec, source: first));
    final focus = FocusNode(), page = FocusNode();
    final palette = ForgePalette.current();
    await tester.pumpWidget(MaterialApp(
      theme: palette.materialTheme(),
      home: Scaffold(body: Column(children: [const Spacer(), NotesPane(palette: palette, session: s, focus: focus, page: page)])),
    ));
    await rest(3000);
    String field() => tester.widget<TextField>(find.byType(TextField)).controller!.text;
    String notesOf(String slide) => slide.split(' / ')[2];
    Future<void> shows(int slide) async {
      await real(() async => s.setPart(slide));
      await rest();
      expect(field(), notesOf(want[slide]), reason: 'the field on slide ${slide + 1}');
    }

    /// Types in the field on [slide], then saves and reads the file anew.
    Future<void> check(String after, {int slide = 1}) async {
      await shows(slide);
      final words = '${field()}+';
      await tester.enterText(find.byType(TextField), words);
      // Not waited for: saving takes it along.
      final parts = want[slide].split(' / ');
      want[slide] = '${parts[0]} / ${parts[1]} / $words';
      final to = '${dir.path}/now.pptx';
      final got = await real(() async {
        expect(await s.save(to), isNull, reason: after);
        final again = await DocSession.open(spec, source: to);
        await Future<void>.delayed(const Duration(seconds: 2));
        final got = await slides(again);
        await again.close();
        return got;
      });
      expect(got, want, reason: after);
      await rest();
    }

    Future<void> step(String name, Future<void> Function() f, [List<String>? then]) async {
      await real(() async {
        await f();
        await s.settled();
      });
      await rest(2500);
      if (then != null) want = then;
      await check(name);
    }

    Future<void> undo({bool redo = false}) async {
      await s.stepBack(redo: redo);
    }

    await check('opened');
    await step('a transition on all', () => applyTransition(s, const Transition('fade'), all: true));
    await step('a theme', () => s.applyTheme('Midnight'));
    // Typed and undone: the words go, the slides stay.
    await step('a transition on one', () => applyTransition(s, const Transition('wipe')));
    var before = [...want];
    await step('moving a slide', () => s.moveSlide(1, 4), [want[0], want[2], want[3], want[4], want[1], want[5]]);
    await step('duplicating a slide', () async {
      s.setPart(2);
      s.run('.uno:DuplicatePage');
    }, [...want.sublist(0, 3), want[2], ...want.sublist(3)]);
    await step('deleting a slide', () async {
      s.setPart(3);
      s.run('.uno:DeletePage');
    }, [...want.sublist(0, 3), ...want.sublist(4)]);
    await step('a new slide', () async {
      s.setPart(5);
      s.run('.uno:InsertPage');
    }, [...want, ' /  / ']);
    await step('its deletion', () async {
      s.setPart(6);
      s.run('.uno:DeletePage');
    }, want.sublist(0, 6));
    // The show and an export walk over the slides and change none.
    await step('the show', () async {
      final shown = await s.show();
      expect(shown.map((i) => i.notes), want.map(notesOf));
    });
    await step('an export', () async => expect(await s.exportPdf('${dir.path}/a.pdf'), isNull));
    await step('a search', () async {
      s.run('.uno:ExecuteSearch', {
        'SearchItem.SearchString': ('string', 'Body 5'),
        'SearchItem.Command': ('long', 0),
      });
      await Future<void>.delayed(const Duration(seconds: 1));
    });
    before = [...want];
    await step('duplicating, to undo it', () async {
      s.setPart(0);
      s.run('.uno:DuplicatePage');
    }, [want[0], ...want]);
    // What check() typed is undone first, then the duplicate.
    await real(() async {
      for (var i = 0; i < 10 && s.parts.length > before.length; i++) {
        await undo();
        await s.settled();
      }
    });
    await rest(2500);
    await real(() async => want = await slides(s));
    expect(want.length, before.length);
    for (var i = 0; i < want.length; i++) {
      expect(want[i].split(' / ').sublist(0, 2), before[i].split(' / ').sublist(0, 2), reason: 'slide ${i + 1} after undo');
      expect(notesOf(want[i]).replaceAll('+', ''), notesOf(before[i]).replaceAll('+', ''), reason: 'slide ${i + 1} after undo');
    }
    await check('undo');
    await step('redo', () => undo(redo: true));

    await tester.pumpWidget(const SizedBox());
    await real(s.close);
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 6)));
}
