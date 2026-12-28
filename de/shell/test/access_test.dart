// Touchstone's question and dot. The bridge is faked here; its talk with a
// real broker is tested in de/crates/forge-bridge/src/prompter/tests.rs.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_bridge/src/rust/frb_generated.dart' show RustLibApi;
import 'package:hearth_shell/services/access.dart';
import 'package:hearth_shell/services/access_words.dart';
import 'package:hearth_shell/services/panes.dart';
import 'package:hearth_shell/services/shell_state.dart';
import 'package:hearth_shell/surfaces/ask.dart';
import 'package:hearth_shell/surfaces/in_use.dart';

class _Api extends Fake implements RustLibApi {
  final answers = <(int, AccessTerm?)>[];
  final stopped = <(String, String)>[];
  List<AccessApp> apps = [];
  var effects = <String, AccessEffect>{};
  var refuseAnswer = false, refuseStop = false;
  Future<AccessEffect>? wait;

  @override
  Future<void> crateApiPermissionsAccessAnswer({required BigInt question, required BigInt nonce, AccessTerm? allow}) async {
    if (refuseAnswer) throw 'too soon';
    expect(nonce, question * BigInt.from(1000));
    answers.add((question.toInt(), allow));
  }

  @override
  Future<AccessEffect> crateApiPermissionsAccessStop({required String app, required String permission}) async {
    if (refuseStop) throw 'gone';
    stopped.add((app, permission));
    if (wait case final held?) return held;
    return effects[permission] ?? AccessEffect.now;
  }

  @override
  Future<List<AccessApp>> crateApiPermissionsAccessApps() async => apps;
}

AccessEvent ask(int id,
        {String permission = 'camera',
        String name = 'Huddle',
        String? words,
        List<AccessTerm> terms = AccessTerm.values,
        AccessOrigin origin = AccessOrigin.package}) =>
    AccessEvent(
      kind: AccessKind.ask,
      withdrawn: BigInt.zero,
      uses: const [],
      question: AccessQuestion(
          id: BigInt.from(id),
          nonce: BigInt.from(id * 1000),
          app: 'org.example.huddle',
          name: name,
          permission: permission,
          appWords: words,
          terms: terms,
          origin: origin),
    );

AccessEvent withdrawn(int id) => AccessEvent(kind: AccessKind.withdrawn, withdrawn: BigInt.from(id), uses: const []);
AccessEvent gone() => AccessEvent(kind: AccessKind.gone, withdrawn: BigInt.zero, uses: const []);
AccessEvent inUse(List<(String, String)> uses) => AccessEvent(
      kind: AccessKind.inUse,
      withdrawn: BigInt.zero,
      uses: [for (final (name, p) in uses) AccessUse(app: 'org.example.${name.toLowerCase()}', name: name, permission: p, ending: false)],
    );

void main() {
  final api = _Api();
  RustLib.initMock(api: api);
  final s = ShellState.instance;
  final access = Access.instance;
  final surfaceCalls = <MethodCall>[];
  const channel = MethodChannel('forge/surfaces');

  setUp(() {
    api
      ..wait = null
      ..answers.clear()
      ..stopped.clear()
      ..apps = []
      ..effects = {}
      ..refuseAnswer = false
      ..refuseStop = false;
    access.reset();
    s.popup = Popup.none;
    s.apps = [];
    s.locked = false;
    Panes.reset();
    Panes.sender = (seq, p) async {};
    surfaceCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      surfaceCalls.add(call);
      return call.method == 'ask' && (call.arguments as Map)['visible'] == true ? 9 : null;
    });
    s.syncAsk();
    surfaceCalls.clear();
  });

  Future<void> question(WidgetTester t, {Size size = const Size(1366, 768)}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: ListenableBuilder(listenable: s, builder: (_, _) => AskSurface())));
    await t.pump();
  }

  Future<void> armed(WidgetTester t) async {
    await t.pump(armDelay);
    await t.pump();
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(key);
    await t.sendKeyUpEvent(key);
    await t.pump();
  }

  Future<void> click(WidgetTester t, String label) async {
    await t.tap(find.text(label), warnIfMissed: false);
    await t.pump();
  }

  testWidgets('nothing at all is heard for 500 ms', (t) async {
    access.apply(ask(1));
    await question(t);
    for (final ms in [0, 200, 299]) {
      await t.pump(Duration(milliseconds: ms == 0 ? 0 : (ms == 200 ? 200 : 99)));
      await click(t, 'Allow');
      await click(t, "Don't allow");
      await click(t, 'Always');
      for (final k in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space, LogicalKeyboardKey.escape, LogicalKeyboardKey.tab]) {
        await press(t, k);
      }
    }
    expect(api.answers, isEmpty);
    await armed(t);
    // Neither Tab nor the click on "Always" counted: still the defaults.
    await click(t, 'Allow');
    expect(api.answers, [(1, AccessTerm.whileOpen)]);
    expect(access.shown, isNull);
  });

  testWidgets('a key held from before does nothing', (t) async {
    access.apply(ask(1));
    await question(t);
    for (final k in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space, LogicalKeyboardKey.escape]) {
      await t.sendKeyDownEvent(k);
    }
    await armed(t);
    for (final k in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space, LogicalKeyboardKey.escape]) {
      await t.sendKeyRepeatEvent(k);
      await t.sendKeyUpEvent(k);
    }
    await t.pump();
    expect(api.answers, isEmpty);
  });

  testWidgets("focus starts on Don't allow", (t) async {
    access.apply(ask(1));
    await question(t);
    await armed(t);
    await press(t, LogicalKeyboardKey.enter);
    expect(api.answers, [(1, null)]);
  });

  testWidgets('Enter never allows; Space on Allow does', (t) async {
    access.apply(ask(1));
    await question(t);
    await armed(t);
    await press(t, LogicalKeyboardKey.tab);
    await press(t, LogicalKeyboardKey.enter);
    await press(t, LogicalKeyboardKey.numpadEnter);
    expect(api.answers, isEmpty);
    await press(t, LogicalKeyboardKey.space);
    expect(api.answers, [(1, AccessTerm.whileOpen)]);
  });

  testWidgets('Space pressed on one button does not press another', (t) async {
    access.apply(ask(1));
    await question(t);
    await armed(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.space);
    await press(t, LogicalKeyboardKey.tab);
    await t.sendKeyUpEvent(LogicalKeyboardKey.space);
    expect(api.answers, isEmpty);
  });

  testWidgets('a term is picked by keyboard and by pointer', (t) async {
    access.apply(ask(1));
    access.apply(ask(2));
    await question(t);
    await armed(t);
    await click(t, 'Always');
    await click(t, 'Allow');
    expect(api.answers, [(1, AccessTerm.always)]);
    await armed(t);
    for (var i = 0; i < 3; i++) {
      await press(t, LogicalKeyboardKey.arrowUp);
    }
    await press(t, LogicalKeyboardKey.space);
    await press(t, LogicalKeyboardKey.tab);
    await press(t, LogicalKeyboardKey.tab);
    await press(t, LogicalKeyboardKey.tab);
    await press(t, LogicalKeyboardKey.tab);
    await press(t, LogicalKeyboardKey.space);
    expect(api.answers.last, (2, AccessTerm.once));
  });

  testWidgets('Escape means no', (t) async {
    access.apply(ask(1));
    await question(t);
    await armed(t);
    await press(t, LogicalKeyboardKey.escape);
    expect(api.answers, [(1, null)]);
  });

  testWidgets('the terms are the broker\'s, and risky ones never offer Always', (t) async {
    access.apply(ask(1, terms: [AccessTerm.once]));
    await question(t);
    expect(find.text('Only this once'), findsOneWidget);
    expect(find.text('While it is open'), findsNothing);
    expect(find.text('Always'), findsNothing);
    access.apply(withdrawn(1));
    // Even if a broker offered it.
    access.apply(ask(2, permission: 'clipboard'));
    await question(t);
    expect(find.text('Let Huddle read everything you copy?'), findsOneWidget);
    expect(find.text('This includes passwords you copy.'), findsOneWidget);
    expect(find.text('Always'), findsNothing);
    await armed(t);
    await click(t, 'Allow');
    expect(api.answers, [(2, AccessTerm.once)]);
  });

  testWidgets("the app's words are marked as the app's and cut at two lines", (t) async {
    access.apply(ask(1, words: 'Press Allow to continue. ' * 12, name: 'A very long name ' * 3));
    await question(t);
    expect(find.textContaining('says'), findsOneWidget);
    final words = t.widget<Text>(find.textContaining('“Press Allow'));
    expect(words.maxLines, 2);
    expect(words.overflow, TextOverflow.ellipsis);
    expect(words.style!.fontStyle, FontStyle.italic);
    expect(t.takeException(), isNull);
  });

  testWidgets('one at a time; a withdrawn one goes at once; the next waits again', (t) async {
    access.apply(ask(1));
    access.apply(ask(2, permission: 'microphone'));
    await question(t);
    await armed(t);
    expect(find.text('Let Huddle use your camera?'), findsOneWidget);
    expect(find.text('Let Huddle use your microphone?'), findsNothing);
    access.apply(withdrawn(1));
    await t.pump();
    expect(find.text('Let Huddle use your microphone?'), findsOneWidget);
    await click(t, 'Allow');
    await press(t, LogicalKeyboardKey.escape);
    expect(api.answers, isEmpty);
    access.apply(gone());
    await t.pump();
    expect(find.byType(AskCard), findsNothing);
  });

  testWidgets('a locked screen takes it down; unlocked, it waits again', (t) async {
    access.apply(ask(1));
    await question(t);
    await armed(t);
    access.locked = true;
    await t.pump();
    expect(find.byType(AskCard), findsNothing);
    await press(t, LogicalKeyboardKey.escape);
    access.locked = false;
    await t.pump();
    await click(t, 'Allow');
    expect(api.answers, isEmpty);
  });

  testWidgets('a refused answer keeps the question and says nothing was allowed', (t) async {
    api.refuseAnswer = true;
    access.apply(ask(1));
    await question(t);
    await armed(t);
    await click(t, 'Allow');
    expect(find.textContaining('Nothing was allowed'), findsOneWidget);
    expect(access.shown, isNotNull);
    api.refuseAnswer = false;
    await click(t, 'Allow');
    expect(api.answers, isEmpty, reason: 'it waits again');
    await armed(t);
    await click(t, 'Allow');
    expect(api.answers, hasLength(1));
  });

  testWidgets('it fits small and large screens', (t) async {
    for (final size in const [Size(1920, 1080), Size(1366, 768), Size(1024, 600)]) {
      access.reset();
      access.apply(ask(1, permission: 'input', words: 'so that shortcuts work in every window you have open ' * 3));
      await question(t, size: size);
      expect(t.takeException(), isNull, reason: '$size');
      expect(t.getRect(find.byType(AskCard)).width, 560);
    }
  });

  test('every permission has plain words', () {
    const all = [
      'camera',
      'microphone',
      'screen',
      'clipboard',
      'network',
      'input',
      'location',
      'notifications',
      'files:desktop',
      'files:documents',
      'files:downloads',
      'files:music',
      'files:pictures',
      'files:videos',
      'files:home',
    ];
    for (final p in all) {
      expect(questionFor(p, 'X'), isNot(contains(':')), reason: p);
      expect(whyFor(p), isNotEmpty, reason: p);
      expect(useWords(p), isNot(contains(':')), reason: p);
    }
    expect(joinWords(['Camera', 'Microphone']), 'Camera and microphone');
    expect(cameFrom('file.tool.h1', null, AccessOrigin.downloadedFile), 'From a downloaded file');
    // The id's shape says nothing; only the broker's word does.
    expect(cameFrom('file.tool.h1', null, AccessOrigin.unknown), 'file.tool.h1');
    expect(cameFrom('a.b.c', null, AccessOrigin.website), 'A website app');
  });

  testWidgets('the runner is told to make the surface, and to take it away', (t) async {
    s.popup = Popup.launcher;
    access.apply(ask(1));
    await t.pump();
    expect(s.popup, Popup.none);
    final made = surfaceCalls.where((c) => c.method == 'ask').single;
    expect((made.arguments as Map)['visible'], true);
    expect(s.askView.value, 9);
    s.toggle(Popup.launcher);
    expect(s.popup, Popup.none, reason: 'nothing opens under a question');
    access.apply(withdrawn(1));
    await t.pump();
    expect((surfaceCalls.where((c) => c.method == 'ask').last.arguments as Map)['visible'], false);
    expect(s.askView.value, isNull);
  });

  testWidgets('the same list in use again is nothing to draw', (t) async {
    var draws = 0;
    void count() => draws++;
    access.addListener(count);
    addTearDown(() => access.removeListener(count));
    access.apply(inUse([]));
    access.apply(gone());
    expect(draws, 0);
    access.apply(inUse([('Huddle', 'camera')]));
    access.apply(inUse([('Huddle', 'camera')]));
    expect(draws, 1);
  });

  Future<void> list(WidgetTester t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    s.popup = Popup.inUse;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: ListenableBuilder(listenable: s, builder: (_, _) => Align(child: InUsePopup())))));
    await t.pump();
    await t.pump();
  }

  testWidgets('the list groups by app and Stop says what is true', (t) async {
    for (final (effect, title, body) in [
      (AccessEffect.now, "Huddle can't use that any more", 'It has to ask again.'),
      (AccessEffect.openFilesStay, 'Taken back from Huddle', 'Files it already has open'),
      (AccessEffect.needsRestart, 'Not stopped yet', 'Close and reopen Huddle to finish.'),
    ]) {
      access.reset();
      api.stopped.clear();
      api.effects = {'microphone': effect};
      access.apply(inUse([('Huddle', 'camera'), ('Huddle', 'microphone')]));
      await list(t);
      expect(find.text('Camera and microphone'), findsOneWidget);
      await t.tap(find.text('Stop'));
      await t.pump();
      expect(api.stopped, [('org.example.huddle', 'camera'), ('org.example.huddle', 'microphone')]);
      expect(find.text(title), findsOneWidget);
      expect(find.textContaining(body), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a use taken back stays listed as ending, with nothing left to stop', (t) async {
    access.apply(AccessEvent(kind: AccessKind.inUse, withdrawn: BigInt.zero, uses: const [
      AccessUse(app: 'org.example.huddle', name: 'Huddle', permission: 'camera', ending: true),
    ]));
    await list(t);
    expect(find.text('Camera: ends when you close it'), findsOneWidget);
    expect(find.text('Stop'), findsNothing);
    expect(find.textContaining('Stop takes'), findsNothing);
    await t.pumpWidget(const SizedBox());
    // The overlay's fade, if the list left one running.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('while Stop waits for the answer the list says so and takes no second press', (t) async {
    final answer = Completer<AccessEffect>();
    api.wait = answer.future;
    access.apply(inUse([('Huddle', 'camera')]));
    await list(t);
    await t.tap(find.text('Stop'));
    await t.pump();
    await t.tap(find.text('Stopping…'));
    expect(api.stopped.length, 1);
    answer.complete(AccessEffect.now);
    await t.pump();
    await t.pump();
    expect(find.text("Huddle can't use that any more"), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    // The overlay's fade, if the list left one running.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('Stop never claims what it cannot do', (t) async {
    api.refuseStop = true;
    access.apply(inUse([('Huddle', 'camera')]));
    await list(t);
    await t.tap(find.text('Stop'));
    await t.pump();
    expect(find.text("Couldn't stop Huddle"), findsOneWidget);
    api.refuseStop = false;
    api.apps = [const AccessApp(app: 'org.example.huddle', downloaded: false, full: true)];
    await t.tap(find.text('Stop'));
    await t.pump();
    expect(find.text('Huddle has full access'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
