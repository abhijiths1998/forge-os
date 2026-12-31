// A theme, the slide master and "Apply to all" for transitions, over every
// slide: what the engine is asked does not grow with the number of slides.
// Each answer waits for LibreOffice to fall quiet (40 ms and more), and asked
// shape by shape a theme took a minute for sixty slides.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/themes.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/engine/engine.dart';

import 'apart.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';

Future<void> wait([int ms = 1500]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  apart();
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Directory.systemTemp.createTempSync('foundry-all');
  tearDownAll(() => dir.deleteSync(recursive: true));
  final spec = EngineSpec(binary: binary.absolute.path);

  /// A presentation of [slides] slides with a title and text each.
  Future<DocSession> deck(int slides) async {
    var s = await DocSession.open(spec, kind: DocKind.slides);
    await wait(2500);
    for (var i = 0; i < slides; i++) {
      await s.api([
        {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
        if (i > 0) {'call': ['pages', 'insertNewByIndex', i - 1]},
        {'call': ['pages', 'getByIndex', i], 'let': 'page'},
        {'set': ['page', 'Layout', 1]},
        {'call': ['page', 'getByIndex', 0], 'let': 'title'},
        {'call': ['title', 'setString', 'Asha ${i + 1}']},
        {'call': ['page', 'getByIndex', 1], 'let': 'body'},
        {'call': ['body', 'setString', 'Ben one\nBen two']},
      ]);
    }
    await wait();
    final file = '${dir.path}/$slides.pptx';
    expect(await s.save(file), isNull);
    await s.close();
    s = await DocSession.open(spec, source: file);
    await wait(3000);
    expect(s.parts, hasLength(slides));
    return s;
  }

  /// The colour of every slide's title.
  Future<List<int>> titles(DocSession s) async => (await s.api([
        {'call': ['doc', 'getDrawPages'], 'let': 'pages'},
        for (var i = 0; i < s.parts.length; i++) ...[
          {'call': ['pages', 'getByIndex', i], 'let': 'page'},
          {'call': ['page', 'getByIndex', 0], 'let': 'title'},
          {'call': ['title', 'createTextCursor'], 'let': 'words'},
          {'call': ['words', 'gotoEnd', true]},
          {'get': ['words', 'CharColor'], 'let': 'c'},
          {'out': {r'$ref': 'c'}},
        ],
      ])).cast<int>();

  test('a theme, the master and a transition for all cost the same asking for 4 slides as for 12', () async {
    final asked = <List<int>>[];
    for (final slides in [4, 12]) {
      final s = await deck(slides);
      try {
        final counts = <int>[];
        Future<void> count(Future<void> Function() change) async {
          final before = s.engine.asked;
          await change();
          counts.add(s.engine.asked - before);
        }

        await count(() => s.applyTheme('Midnight'));
        expect(await titles(s), List.filled(slides, slideThemes['Midnight']!.title));
        await count(() => s.stepBack());
        await count(() => s.stepBack(redo: true));
        expect(await titles(s), List.filled(slides, slideThemes['Midnight']!.title));
        final look = (await s.masterLooks()).first;
        await count(() => s.changeMaster(MasterLook(1, 0x203040, 0xff8800, look.body, look.headingFont, look.bodyFont)));
        expect(await titles(s), List.filled(slides, 0xff8800));
        s.setPart(2);
        await s.settled();
        await count(() => s.setTransition([for (var i = 0; i < slides; i++) i], const Transition('fade')));
        // The slide looked at stays the one in view.
        expect(s.part, 2);
        expect([for (var i = 0; i < slides; i++) s.transitionAt(i)?.effect], List.filled(slides, 'fade'));
        // One Undo takes it off them all, one Redo puts it back.
        await count(() => s.stepBack());
        await s.settled();
        expect([for (var i = 0; i < slides; i++) s.transitionAt(i)], List.filled(slides, null));
        await count(() => s.stepBack(redo: true));
        await s.settled();
        expect(s.part, 2);
        expect([for (var i = 0; i < slides; i++) s.transitionAt(i)?.effect], List.filled(slides, 'fade'));
        asked.add(counts);
      } finally {
        await s.close();
      }
    }
    // A few to spare: a copy kept against a crash may fall among them.
    for (var i = 0; i < asked[0].length; i++) {
      expect(asked[1][i], lessThan(asked[0][i] + 4), reason: 'change $i: $asked');
    }
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 4)));
}
