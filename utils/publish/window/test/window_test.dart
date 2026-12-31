import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_publish/main.dart';
import 'package:forge_publish/publisher.dart';

/// A publish.sh that says [status] and, for anything else, [prints] and [code].
class Fake {
  Fake(this.status, {this.prints = const [], this.code = 0});
  Map<String, Object> status;
  final List<String> prints;
  final int code;
  final calls = <String>[];

  /// Set: the command is still running until this completes.
  Completer<void>? running;

  Future<int> run(List<String> args, void Function(String) line) async {
    calls.add(args.join(' '));
    if (args.first == 'status') {
      const JsonEncoder.withIndent('  ').convert(status).split('\n').forEach(line);
      return 0;
    }
    prints.forEach(line);
    await running?.future;
    return code;
  }
}

Map<String, Object> state({String build = 'ready', bool setup = true, bool pushed = true, bool published = false}) => {
  'version': '2.0.2',
  'versions': ['2.0.2', '2.0.1'],
  'commit': '0123456789abcdef0123456789abcdef01234567',
  'branch': 'main',
  'pushed': pushed,
  'dirty': false,
  'notes': 'Better: One click.',
  'build': build,
  'message': 'Built and tested on GitHub.',
  'published': published,
  'setup': setup,
  'since': 'since Forge 2.0.1, last signed here',
  'changes': 'abc1234 someone: something',
};

Future<void> show(WidgetTester tester, Fake fake) async {
  tester.view.physicalSize = const Size(900, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(PublishApp(publisher: Publisher(fake.run)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a finished build is published with one click', (tester) async {
    final fake = Fake(state());
    await show(tester, fake);
    expect(find.text('Better: One click.'), findsOneWidget);
    expect(find.text('Commits since Forge 2.0.1, last signed here'), findsOneWidget);
    expect(find.textContaining('0123456789ab'), findsOneWidget);
    await tester.tap(find.text('Publish'));
    await tester.pumpAndSettle();
    expect(fake.calls, ['status --json', '2.0.2 --yes', 'status --json 2.0.2']);
  });

  testWidgets('what stopped it is said plainly', (tester) async {
    final fake = Fake(
      state(),
      prints: ['==> checking it', 'release: the password was not given: nothing was signed'],
      code: 1,
    );
    await show(tester, fake);
    await tester.tap(find.text('Publish'));
    await tester.pumpAndSettle();
    expect(tester.widget<SelectableText>(find.byKey(const ValueKey('error'))).data, 'the password was not given: nothing was signed');
  });

  testWidgets('the file being uploaded and how much is done are shown', (tester) async {
    const said = 'uploading at 4.2 MB/s: 3 of 66 files, 75 of 300 MB done';
    final fake = Fake(state(), prints: ['==> $said'])..running = Completer();
    await show(tester, fake);
    await tester.tap(find.text('Publish'));
    await tester.pump(const Duration(seconds: 2));
    expect(tester.widget<Text>(find.byKey(const ValueKey('progress'))).data, said);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.25);
    expect(find.textContaining('This step: 0:0'), findsOneWidget);
    fake.running!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('one click builds, waits and publishes', (tester) async {
    for (final (build, label) in [
      ('none', 'Build and publish'),
      ('failed', 'Build again and publish'),
      ('running', 'Publish when it is built'),
    ]) {
      final fake = Fake(state(build: build));
      await tester.pumpWidget(const SizedBox.shrink());
      await show(tester, fake);
      await tester.tap(find.text(label));
      await tester.pump();
      expect(fake.calls[1], 'auto 2.0.2');
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('nothing can be pressed when it cannot work', (tester) async {
    for (final s in [state(setup: false), state(pushed: false), state(published: true)]) {
      final fake = Fake(s);
      await tester.pumpWidget(const SizedBox.shrink());
      await show(tester, fake);
      await tester.tap(find.textContaining('Publish').last, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(fake.calls, ['status --json']);
    }
  });
}
