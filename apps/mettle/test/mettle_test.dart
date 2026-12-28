import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mettle/main.dart';
import 'package:mettle/mettle.dart';

import 'theme.dart';

const internal = '/home/x/.local/share/forge-assistant/models';

Map<String, dynamic> checkJson({bool mediumHere = false}) => {
  'ram': 16e9,
  'suited': 'medium',
  'choices': {
    'none': {'offered': true, 'download': 0, 'does': 'Basic commands only.'},
    'medium': {
      'name': 'Ternary-Bonsai-2-9B',
      'does': 'Simple questions and answers.',
      'credit': 'Created using Bonsai by Prism ML',
      'offered': true,
      'slow': false,
      'reason': null,
      'download': 2685782852,
      'space': 2946640128,
      'installed': mediumHere,
    },
    'large': {
      'name': 'Qwen4-35B-A3B',
      'does': 'Complicated tasks.',
      'offered': true,
      'slow': true,
      'reason': 'Slow on this computer: it has less than 28 GB of memory.',
      'download': 33844100000,
      'space': 34000000000,
      'installed': false,
    },
  },
  'places': [
    {
      'dir': internal,
      'label': 'This computer',
      'free': 200e9,
      'external': false,
      'warning': null,
      'fits': {'medium': true, 'large': true},
      'why': {'medium': null, 'large': null},
    },
    {
      'dir': '/run/media/x/SSD',
      'label': 'Drive SSD',
      'free': 1e9,
      'external': true,
      'warning': 'This drive can be unplugged.',
      'fits': {'medium': false, 'large': false},
      'why': {'medium': 'Not enough room.', 'large': 'Not enough room.'},
    },
  ],
};

class Fake extends Programs {
  Fake({this.status = const {'phase': 'none', 'installed': {}}, this.engine, bool mediumHere = false})
    : check = checkJson(mediumHere: mediumHere);
  Map<String, dynamic> status;
  Map<String, dynamic> check;
  Map<String, dynamic>? engine;
  final calls = <String>[];
  final speed = StreamController<String>();
  String? refuse;

  @override
  Future<Answer> run(String program, List<String> args) async {
    final line = '$program ${args.join(' ')}';
    if (args.first == 'status') return Answer(0, jsonEncode(status));
    if (program == 'forge-assistant' && args.first == 'check') return Answer(0, jsonEncode(check));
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
  Future<bool> open(String program) async {
    calls.add('open $program');
    return true;
  }
}

const installedMedium = {
  'phase': 'done',
  'kind': 'install',
  'choice': 'medium',
  'assistant': 'medium',
  'installed': {
    'medium': {
      'name': 'Ternary-Bonsai-2-9B',
      'root': '$internal/ternary',
      'own': false,
      'bytes': 2556640128,
      'external': false,
      'connected': true,
    },
  },
  'idle_minutes': {'medium': 10, 'large': 10},
};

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
    testWidgets('three choices, nothing picked (${dark ? 'dark' : 'light'})', (tester) async {
      final fake = await open(tester, Fake(), dark: dark);
      expect(find.text('No model'), findsOneWidget);
      expect(find.text('Medium'), findsOneWidget);
      expect(find.text('Large'), findsOneWidget);
      expect(find.text('Suited to this computer'), findsOneWidget);
      expect(find.text('In use'), findsNothing);
      expect(find.textContaining('it has less than 28 GB'), findsOneWidget);
      expect(find.text('Created using Bonsai by Prism ML'), findsOneWidget);
      expect(find.textContaining('2.5 GB to download'), findsOneWidget);
      expect(find.textContaining('no account'), findsOneWidget);
      expect(fake.calls, isEmpty);
      await close(tester);
    });
  }

  testWidgets('narrow window stacks the cards', (tester) async {
    await open(tester, Fake(), size: const Size(520, 1600));
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a download asks where, then starts it', (tester) async {
    final fake = await open(tester, Fake());
    await tester.tap(find.text('Get').first);
    await tester.pumpAndSettle();
    expect(find.text('Not enough room.'), findsOneWidget);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(fake.calls, ['forge-assistant install medium']);
    await close(tester);
  });

  testWidgets('a refusal stays in the dialog, in the helper\'s words', (tester) async {
    final fake = await open(tester, Fake()..refuse = "That folder isn't there.");
    await tester.tap(find.text('Get').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '/nowhere');
    await tester.tap(find.text('Use these files'));
    await tester.pumpAndSettle();
    expect(fake.calls, ['forge-assistant use medium /nowhere']);
    expect(find.text("That folder isn't there."), findsWidgets);
    expect(find.text('Use these files'), findsOneWidget);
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
      Fake(status: {'phase': 'failed', 'choice': 'medium', 'error': 'The connection was lost.', 'installed': {}}),
    );
    expect(find.text('The connection was lost.'), findsOneWidget);
    await tester.tap(find.text('Resume'));
    await tester.pump();
    expect(fake.calls, ['forge-assistant resume']);
    await close(tester);
  });

  testWidgets('an installed model: idle time, check, remove with a list first', (tester) async {
    final fake = await open(tester, Fake(status: installedMedium, mediumHere: true));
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

  testWidgets('without Striker the state is said to be unknown, not guessed', (tester) async {
    await open(tester, Fake(status: installedMedium, mediumHere: true));
    expect(find.textContaining('Striker can\'t say'), findsOneWidget);
    await close(tester);
  });

  testWidgets('loaded model: memory, stop, and a measured speed', (tester) async {
    final fake = await open(
      tester,
      Fake(
        status: installedMedium,
        mediumHere: true,
        engine: {'state': 'ready', 'model': 'medium', 'engine_memory_bytes': 3 * (1 << 30), 'idle_left_seconds': 540},
      ),
    );
    expect(find.text('Ternary-Bonsai-2-9B is loaded'), findsOneWidget);
    expect(find.text('Using 3.0 GB of memory, stops in 9 min if unused'), findsOneWidget);
    expect(find.textContaining('tokens a second'), findsNothing);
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
}
