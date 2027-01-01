import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mettle/main.dart';
import 'package:mettle/mettle.dart';

import 'theme.dart';

const internal = '/home/x/.local/share/forge-assistant/models';

Map<String, dynamic> _place(String dir, String label, num free, bool external, String? why) => {
  'dir': dir,
  'label': label,
  'free': free,
  'external': external,
  'warning': external ? 'This drive can be unplugged.' : null,
  'fits': {for (final id in ids) id: why == null},
  'why': {for (final id in ids) id: why},
};

const ids = ['minicpm', 'ajax', 'spark', 'medium', 'large'];

Map<String, dynamic> _row(String name, String does, int download, {bool installed = false, String? note, bool untested = false}) => {
  'refusals_removed': note != null,
  'name': name,
  'does': does,
  'license': 'Apache-2.0',
  'credit': 'By $name people',
  'note': note,
  'untested': untested,
  'offered': true,
  'download': download,
  'space': download,
  'installed': installed,
};

Map<String, dynamic> checkJson({Set<String> here = const {}}) => {
  'ram': 16e9,
  'default': 'minicpm',
  'list': ['minicpm', 'ajax', 'spark'],
  'choices': {
    'none': {'offered': true, 'download': 0, 'does': 'Basic commands only.'},
    'minicpm': _row('MiniCPM5 15B', 'Harder questions, coding and tools.', 9115883936, installed: here.contains('minicpm')),
    'ajax': _row('Ajax 9B', 'Searches the web.', 6126359616, installed: here.contains('ajax'), note: 'Its refusals were removed.'),
    'spark': _row('Spark X2.6 4B', 'A small model.', 3543441312, untested: true),
    'medium': {'name': 'Ternary-Bonsai-2-9B', 'offered': false, 'download': 2685782852, 'installed': here.contains('medium')},
    'large': {'name': 'Qwen4-35B-A3B', 'offered': false, 'download': 33844100000, 'installed': here.contains('large')},
  },
  'places': [
    _place(internal, 'This computer', 200e9, false, null),
    _place('/run/media/x/SSD', 'Drive SSD', 1e9, true, 'Not enough room.'),
  ],
};

/// What `forge-models fit --json` says: fit word and how, by id.
Map<String, dynamic> fitJson(Map<String, String> words, {Set<String> noRoomNow = const {}}) => {
  'models': [
    for (final MapEntry(key: id, value: word) in words.entries)
      {
        'id': id,
        'at_best': {'fit': word, if (word != 'too-big') 'run': 'shared', 'tokens_per_second': 23.4},
        'now': {'fit': noRoomNow.contains(id) ? 'too-big' : word},
      },
  ],
};

const allWell = {'minicpm': 'runs-well', 'ajax': 'runs-slowly', 'spark': 'runs-fast'};

class Fake extends Programs {
  Fake({
    this.status = const {'phase': 'none', 'installed': {}},
    this.engine,
    Set<String> here = const {},
    this.fit = allWell,
    this.noRoomNow = const {},
    this.library = const [],
  }) : check = checkJson(here: here);
  Map<String, dynamic> status;
  Map<String, dynamic> check;
  Map<String, dynamic>? engine;

  /// Null: forge-models isn't there.
  Map<String, String>? fit;
  Set<String> noRoomNow;

  /// The database, as forge-models reports it.
  List<Map<String, dynamic>> library;
  int asked = 0;
  final calls = <String>[];
  final speed = StreamController<String>();
  String? refuse;

  @override
  Future<Answer> run(String program, List<String> args) async {
    final line = '$program ${args.join(' ')}';
    if (program == 'forge-models') {
      asked++;
      return fit == null
          ? const Answer(127, '', 'forge-models: not found')
          : Answer(0, jsonEncode({
              ...fitJson(fit!, noRoomNow: noRoomNow),
              'library': library,
              'computer': {
                'cpu': 'Made Up 8',
                'ram_gb': 16,
                'ram_free_gb': 9,
                'cards': [
                  {'name': 'RTX 4060', 'total_gb': 8},
                ],
              },
            }));
    }
    if (args.first == 'status') return Answer(0, jsonEncode(status));
    if (program == 'forge-assistant' && args.first == 'check') {
      final model = args.contains('--model') ? args[args.indexOf('--model') + 1] : null;
      if (model == null) return Answer(0, jsonEncode(check));
      calls.add(line);
      return Answer(0, jsonEncode({
        ...check,
        'places': [
          {..._place(internal, 'This computer', 200e9, false, null), 'fits': {model: true}},
        ],
      }));
    }
    if (line == 'striker engine status') {
      return engine == null ? const Answer(127, '', 'striker: not found') : Answer(0, jsonEncode(engine));
    }
    calls.add(line);
    if (args.contains('--list')) {
      return Answer(
        0,
        jsonEncode({
          'total': 2556640128,
          'items': [
            {'bytes': 2556640128, 'path': '$internal/b.gguf'},
          ],
        }),
      );
    }
    return refuse == null ? const Answer(0, 'ok') : Answer(1, '', refuse!);
  }

  @override
  Stream<String> lines(String program, List<String> args) {
    calls.add('$program ${args.join(' ')}');
    return speed.stream;
  }

  @override
  Future<bool> open(String program, [List<String> args = const []]) async {
    calls.add(['open', program, ...args].join(' '));
    return true;
  }
}

Map<String, dynamic> installedStatus(String id, String name, {String? active, int bytes = 2556640128}) => {
  'phase': 'done',
  'kind': 'install',
  'choice': id,
  'assistant': active ?? id,
  'installed': {
    id: {'name': name, 'root': '$internal/$id', 'own': false, 'bytes': bytes, 'external': false, 'connected': true},
  },
  'idle_minutes': {'medium': 10, 'large': 10, 'model': 10},
};

final installedMedium = installedStatus('medium', 'Ternary-Bonsai-2-9B');

Future<Fake> open(WidgetTester tester, Fake fake, {bool dark = true, Size size = const Size(1000, 1400)}) async {
  useTheme(dark: dark);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MettleApp(programs: fake));
  await tester.pump();
  await tester.pump();
  return fake;
}

/// The poll timer has to end with the test.
Future<void> close(WidgetTester tester) => tester.pumpWidget(const SizedBox());

void main() {
  for (final dark in [true, false]) {
    testWidgets('the list: the suggested one first, nothing picked (${dark ? 'dark' : 'light'})', (tester) async {
      final fake = await open(tester, Fake(), dark: dark);
      expect(find.text('Suggested for this computer'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('MiniCPM5 15B')).dy,
        lessThan(tester.getTopLeft(find.text('Ajax 9B')).dy),
      );
      expect(find.text('Runs well on this computer: on the graphics card and in memory, about 23 tokens a second (an estimate)'), findsOneWidget);
      expect(find.textContaining('Runs slowly on this computer'), findsOneWidget);
      expect(find.textContaining('8.5 GB download · Apache-2.0 licence · By MiniCPM5 15B people'), findsOneWidget);
      expect(find.text('Its refusals were removed.'), findsOneWidget);
      expect(find.text('Not tested by Forge'), findsOneWidget);
      // Medium and Large are offered to nobody.
      expect(find.textContaining('Bonsai'), findsNothing);
      expect(find.textContaining('Qwen4'), findsNothing);
      expect(find.text('No model'), findsOneWidget);
      expect(find.text('In use'), findsNothing);
      expect(find.textContaining('no account'), findsOneWidget);
      expect(fake.calls, isEmpty);
      await close(tester);
    });
  }

  testWidgets('a computer too small for the default: the best one that runs well is suggested', (tester) async {
    await open(tester, Fake(fit: const {'minicpm': 'too-big', 'ajax': 'runs-slowly', 'spark': 'runs-well'}));
    expect(find.text('Suggested for this computer'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Spark X2.6 4B')).dy, lessThan(tester.getTopLeft(find.text('MiniCPM5 15B')).dy));
    expect(find.text('Too big for this computer'), findsOneWidget);
    expect(find.text('Too big'), findsOneWidget);
    expect(find.text('Download'), findsNWidgets(2));
    await close(tester);
  });

  testWidgets('one whose refusals were removed is never suggested, and can still be downloaded', (tester) async {
    final fake = await open(tester, Fake(fit: const {'minicpm': 'too-big', 'ajax': 'runs-fast', 'spark': 'runs-slowly'}));
    expect(find.text('Suggested for this computer'), findsNothing);
    expect(find.text('Download'), findsNWidgets(2));
    expect(fake.calls, isEmpty);
    await close(tester);
  });

  testWidgets('a computer too small for all of them: no model is suggested', (tester) async {
    await open(tester, Fake(fit: const {'minicpm': 'too-big', 'ajax': 'too-big', 'spark': 'runs-slowly'}));
    expect(find.text('Suggested for this computer'), findsNothing);
    expect(find.text('No model in this list runs well on this computer. You can still download one that runs slowly.'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    await close(tester);
  });

  testWidgets('without forge-models the list still shows, without fit words', (tester) async {
    await open(tester, Fake()..fit = null);
    expect(find.text('MiniCPM5 15B'), findsOneWidget);
    expect(find.textContaining('on this computer:'), findsNothing);
    expect(find.text('Suggested for this computer'), findsNothing);
    expect(find.text('Download'), findsNWidgets(3));
    await close(tester);
  });

  testWidgets('a model that fits but not right now says so', (tester) async {
    await open(tester, Fake(noRoomNow: const {'minicpm'}));
    expect(find.textContaining('Not enough memory is free right now'), findsOneWidget);
    await close(tester);
  });

  testWidgets('narrow window stacks the cards', (tester) async {
    await open(tester, Fake(), size: const Size(520, 1600));
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a download asks where, then starts it', (tester) async {
    final fake = await open(tester, Fake());
    await tester.tap(find.text('Download').first);
    await tester.pumpAndSettle();
    expect(find.text('Where should MiniCPM5 15B go?'), findsOneWidget);
    expect(find.text('Not enough room.'), findsOneWidget);
    await tester.tap(find.text('Download').last);
    await tester.pumpAndSettle();
    expect(fake.calls, ['forge-assistant install minicpm']);
    await close(tester);
  });

  testWidgets('a refusal stays in the dialog, in the helper\'s words', (tester) async {
    final fake = await open(tester, Fake()..refuse = "That folder isn't there.");
    await tester.tap(find.text('Download').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '/nowhere');
    await tester.tap(find.text('Use these files'));
    await tester.pumpAndSettle();
    expect(fake.calls, ['forge-assistant use minicpm /nowhere']);
    expect(find.text("That folder isn't there."), findsWidgets);
    expect(find.text('Use these files'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a downloaded model can be used, and one in use is said to be', (tester) async {
    final fake = await open(
      tester,
      Fake(status: installedStatus('ajax', 'Ajax 9B', active: 'none'), here: const {'ajax'}),
    );
    expect(find.text('Downloaded'), findsOneWidget);
    await tester.tap(find.text('Use Ajax 9B'));
    await tester.pump();
    expect(fake.calls, ['forge-assistant switch ajax']);
    await close(tester);
  });

  testWidgets('an old Medium install stays usable beside the new list', (tester) async {
    final fake = await open(tester, Fake(status: installedStatus('medium', 'Ternary-Bonsai-2-9B', active: 'none'), here: const {'medium'}));
    expect(find.text('On this computer'), findsOneWidget);
    await tester.tap(find.text('Use Ternary-Bonsai-2-9B'));
    await tester.pump();
    await tester.tap(find.text('Check files'));
    await tester.pump();
    expect(fake.calls, ['forge-assistant switch medium', 'forge-assistant verify medium']);
    await close(tester);
  });

  testWidgets('an installed model\'s folder is written with ~ for home', (tester) async {
    final status = installedStatus('ajax', 'Ajax 9B');
    (status['installed'] as Map)['ajax']['root'] = '${Platform.environment['HOME']}/models/ajax';
    await open(tester, Fake(status: status, here: const {'ajax'}));
    expect(find.text('~/models/ajax'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a llama.cpp model: where it runs, its idle time, and its speed', (tester) async {
    final fake = await open(
      tester,
      Fake(
        status: installedStatus('minicpm', 'MiniCPM5 15B'),
        here: const {'minicpm'},
        engine: {'state': 'ready', 'model': 'model', 'model_name': 'MiniCPM5 15B', 'place': 'shared', 'engine_memory_bytes': 3 * (1 << 30)},
      ),
    );
    expect(find.text('MiniCPM5 15B is loaded'), findsOneWidget);
    expect(find.text('Runs on the graphics card and in memory, using 3.0 GB of memory'), findsOneWidget);
    await tester.tap(find.text('30 min'));
    await tester.pump();
    await tester.tap(find.text('Test speed'));
    await tester.pump();
    expect(fake.calls, ['forge-assistant idle minicpm 30', 'striker engine speed model']);
    fake.speed.add('{"state":"loading","model":"model","loading_seconds":3}');
    await tester.pump();
    expect(find.text('Loading MiniCPM5 15B, 3 s...'), findsOneWidget);
    await close(tester);
  });

  testWidgets('progress, pause and cancel', (tester) async {
    final fake = await open(
      tester,
      Fake(
        status: {
          'phase': 'downloading',
          'kind': 'install',
          'choice': 'large',
          'done': 3 * (1 << 30),
          'total': 30 * (1 << 30),
          'rate': 12 * (1 << 20),
          'file': 'part1.gguf',
          'installed': {},
        },
      ),
    );
    expect(find.text('Downloading Qwen4-35B-A3B'), findsOneWidget);
    expect(find.textContaining('3.0 GB of 30.0 GB, 12 MB a second'), findsOneWidget);
    await tester.tap(find.text('Pause'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(fake.calls, ['forge-assistant pause', 'forge-assistant cancel']);
    await close(tester);
  });

  testWidgets('a stopped download says why and can go on', (tester) async {
    final fake = await open(
      tester,
      Fake(status: {'phase': 'failed', 'choice': 'minicpm', 'error': 'The connection was lost.', 'installed': {}}),
    );
    expect(find.text('The connection was lost.'), findsOneWidget);
    expect(find.text('MiniCPM5 15B: stopped'), findsOneWidget);
    expect(find.text('On its way'), findsOneWidget);
    await tester.tap(find.text('Resume'));
    await tester.pump();
    expect(fake.calls, ['forge-assistant resume']);
    await close(tester);
  });

  testWidgets('an installed model: idle time, check, remove with a list first', (tester) async {
    final fake = await open(tester, Fake(status: installedMedium, here: const {'medium'}));
    expect(find.text('In use'), findsOneWidget);
    await tester.tap(find.text('30 min'));
    await tester.pump();
    await tester.tap(find.text('Check files'));
    await tester.pump();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2.4 GB will be freed'), findsOneWidget);
    await tester.tap(find.text('Keep it'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove').last);
    await tester.pumpAndSettle();
    expect(fake.calls, [
      'forge-assistant idle medium 30',
      'forge-assistant verify medium',
      'forge-assistant remove medium --list --json',
      'forge-assistant remove medium --list --json',
      'forge-assistant remove medium --yes',
    ]);
    await close(tester);
  });

  testWidgets('files that are gone are said to be gone, and can be removed', (tester) async {
    final gone = jsonDecode(jsonEncode(installedMedium)) as Map<String, dynamic>;
    ((gone['installed'] as Map)['medium'] as Map)['missing'] = true;
    final fake = await open(tester, Fake(status: gone, here: const {'medium'}));
    expect(find.text('Its files are gone. Remove it, then get it again.'), findsOneWidget);
    await tester.tap(find.text('Check files'));
    await tester.tap(find.text('Move to another drive'));
    await tester.pumpAndSettle();
    expect(fake.calls, isEmpty);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.textContaining('will be freed'), findsOneWidget);
    await close(tester);
  });

  testWidgets('without Striker the state is said to be unknown, not guessed', (tester) async {
    await open(tester, Fake(status: installedMedium, here: const {'medium'}));
    expect(find.textContaining('Striker can\'t say'), findsOneWidget);
    await close(tester);
  });

  testWidgets('loaded model: memory, stop, and a measured speed', (tester) async {
    final fake = await open(
      tester,
      Fake(
        status: installedMedium,
        here: const {'medium'},
        engine: {'state': 'ready', 'model': 'medium', 'engine_memory_bytes': 3 * (1 << 30), 'idle_left_seconds': 540},
      ),
    );
    expect(find.text('Ternary-Bonsai-2-9B is loaded'), findsOneWidget);
    expect(find.text('Using 3.0 GB of memory, stops in 9 min if unused'), findsOneWidget);
    expect(find.textContaining('measured just now'), findsNothing);
    await tester.tap(find.text('Test speed'));
    await tester.pump();
    fake.speed.add('{"state":"loading","model":"medium","loading_seconds":3}');
    await tester.pump();
    expect(find.text('Loading Ternary-Bonsai-2-9B, 3 s...'), findsOneWidget);
    fake.speed.add(
      '{"state":"done","model":"medium","load_seconds":14.2,'
      '"first_token_seconds":1.3,"tokens":128,"tokens_per_second":9.8}',
    );
    await tester.pump();
    expect(find.textContaining('9.8 tokens a second, first word after 1.3 s, loaded in 14.2 s'), findsOneWidget);
    await tester.tap(find.text('Stop'));
    await tester.pump();
    expect(fake.calls, ['striker engine speed medium', 'striker engine stop']);
    await close(tester);
  });

  testWidgets('talk to it opens Striker', (tester) async {
    final fake = await open(tester, Fake());
    await tester.tap(find.text('Talk to it'));
    await tester.pump();
    expect(fake.calls, ['open striker']);
    await close(tester);
  });

  testWidgets('all models: sorted by score, by a heading, searched and filtered', (tester) async {
    wide(tester);
    final fake = await open(tester, Fake(library: someModels));
    await toTable(tester);
    expect(find.textContaining('RTX 4060, 8 GB · 16 GB memory (9 GB free now) · Made Up 8'), findsOneWidget);
    expect(find.textContaining('not tested by Forge'), findsOneWidget);
    expect(names(tester), ['Coder-8B', 'Small-1B', 'Big-70B']);
    expect(find.text('Runs well'), findsWidgets);
    expect(find.text('Too big'), findsOneWidget);

    await tester.tap(find.text('Name'));
    await tester.pump();
    expect(names(tester), ['Big-70B', 'Coder-8B', 'Small-1B']);
    await tester.tap(find.text('Name'));
    await tester.pump();
    expect(names(tester), ['Small-1B', 'Coder-8B', 'Big-70B']);

    await tester.tap(find.text('Code'));
    await tester.pump();
    expect(names(tester), ['Coder-8B']);
    await tester.tap(find.text('All'));
    await tester.tap(find.text('Only what runs here'));
    await tester.pump();
    expect(names(tester), ['Small-1B', 'Coder-8B']);

    await tester.enterText(find.byType(TextField), 'coder acme');
    await tester.pump();
    expect(names(tester), ['Coder-8B']);
    await tester.enterText(find.byType(TextField), 'nothing like it');
    await tester.pump();
    expect(find.text('No model matches. Try fewer words or another filter.'), findsOneWidget);

    final before = fake.asked;
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(fake.asked, before + 1);
    await close(tester);
  });

  testWidgets('all models: a row opens its details, with its page and Download', (tester) async {
    wide(tester);
    final fake = await open(tester, Fake(library: someModels));
    await toTable(tester);
    await tester.tap(find.text('Coder-8B'));
    await tester.pumpAndSettle();
    expect(find.text('Not tested by Forge.'), findsOneWidget);
    expect(find.text('huggingface.co/acme/Coder-8B-GGUF'), findsOneWidget);
    expect(find.text('apache-2.0'), findsOneWidget);
    await tester.tap(find.text('Open its page'));
    await tester.pump();
    expect(fake.calls, ['open xdg-open https://huggingface.co/acme/Coder-8B-GGUF']);
    await tester.tap(find.widgetWithText(PillButton, 'Download').last);
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'forge-assistant check --json --model lib-coder-8b');
    await tester.tap(find.widgetWithText(PillButton, 'Download').last);
    await tester.pumpAndSettle();
    expect(fake.calls.last, startsWith('forge-assistant install lib-coder-8b'));
    // Back at the top, where the progress is.
    expect(find.text('Mettle').hitTestable(), findsOneWidget);
    await close(tester);
  });

  testWidgets('all models: after a search too, a download goes back to the top', (tester) async {
    wide(tester);
    final fake = await open(tester, Fake(library: someModels), size: const Size(1000, 560));
    await toTable(tester);
    await tester.enterText(find.byType(TextField), 'coder');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Coder-8B'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Coder-8B'));
    await tester.pumpAndSettle();
    expect(find.text('Not tested by Forge.'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.widgetWithText(PillButton, 'Download').last);
      await tester.pumpAndSettle();
    }
    expect(fake.calls.last, startsWith('forge-assistant install lib-coder-8b'));
    expect(find.textContaining('Where should'), findsNothing);
    expect(find.text('Mettle').hitTestable(), findsOneWidget);
    await close(tester);
  });

  testWidgets('all models: only the rows in view are built, and the keyboard opens one', (tester) async {
    wide(tester);
    await open(tester, Fake(library: [for (var i = 0; i < 300; i++) model('Model-$i', score: 300 - i)]));
    await toTable(tester);
    expect(find.byWidgetPredicate((w) => w.key is ValueKey && '${(w.key! as ValueKey).value}'.startsWith('lib-')).evaluate().length, lessThan(40));
    // From the search field, Tab goes through the filters and headings to the rows.
    await tester.tap(find.byType(TextField));
    for (var i = 0; i < 13; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Not tested by Forge.'), findsOneWidget);
    await close(tester);
  });
}

Map<String, dynamic> model(String name, {num score = 50, String fit = 'runs-well', double params = 8e9, List<String> uses = const ['chat']}) => {
  'id': 'lib-${name.toLowerCase()}',
  'name': name,
  'maker': 'acme',
  'repo': 'acme/$name-GGUF',
  'quant': 'Q4_K_M',
  'license': 'apache-2.0',
  'params': params,
  'context': 131072,
  'date': '2026-05-01',
  'uses': uses,
  'download_bytes': 5000000000,
  'at_best': {'fit': fit, if (fit != 'too-big') 'run': 'card', 'needed_gb': 6.5, 'tokens_per_second': 30},
  'now': {'fit': fit},
  'score': fit == 'too-big' ? 0 : score,
};

final someModels = [
  model('Big-70B', fit: 'too-big', params: 70e9),
  model('Coder-8B', score: 80, uses: ['chat', 'code']),
  model('Small-1B', score: 60, params: 1e9),
];

void wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> toTable(WidgetTester tester) async {
  await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
  await tester.pumpAndSettle();
}

/// The rows' names, from the top.
List<String> names(WidgetTester tester) {
  final all = ['Big-70B', 'Coder-8B', 'Small-1B'].where((n) => find.text(n).evaluate().isNotEmpty).toList();
  all.sort((a, b) => tester.getTopLeft(find.text(a)).dy.compareTo(tester.getTopLeft(find.text(b)).dy));
  return all;
}
