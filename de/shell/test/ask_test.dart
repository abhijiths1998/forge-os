// The launcher's text search and Ask, with a stand-in for the bridge.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:forge_bridge/src/rust/frb_generated.dart' show RustLibApi;
import 'package:hearth_shell/services/ask.dart';
import 'package:hearth_shell/services/panes.dart';
import 'package:hearth_shell/services/programs.dart';
import 'package:hearth_shell/services/shell_state.dart';
import 'package:hearth_shell/surfaces/launcher.dart';

class _Api extends Fake implements RustLibApi {
  final searches = <String>[];
  final asked = <String>[];
  final processor = <bool>[];
  final histories = <List<AskTurn>>[];
  var pulls = 0;
  var cancels = 0;
  List<TextHit> hits = const [];
  StreamController<AskEvent>? answer;

  @override
  String? crateApiCalcCalculate({required String expr}) => null;
  @override
  Future<List<FileHit>> crateApiAppsSearchFiles({required BigInt seq, required String query, required int limit}) async => const [];
  @override
  void crateApiAskCancelTextSearch({required BigInt seq}) {}
  @override
  Future<List<TextHit>> crateApiAskSearchText({required BigInt seq, required String query, required List<String> skip, required int limit}) async {
    searches.add(query);
    return hits;
  }

  @override
  void crateApiAskCancelAsk({required BigInt seq}) => cancels++;
  @override
  Stream<AskEvent> crateApiAskAskLocal({
    required BigInt seq,
    required String question,
    required List<AskTurn> history,
    required List<String> previous,
    required String model,
    required List<String> skip,
    required bool processor,
  }) {
    asked.add(question);
    histories.add(history);
    this.processor.add(processor);
    return (answer = StreamController<AskEvent>()).stream;
  }

  @override
  Stream<AskEvent> crateApiAskPullModel({required BigInt seq, required String model}) {
    pulls++;
    return (answer = StreamController<AskEvent>()).stream;
  }
}

AskEvent event(AskKind kind, {String text = '', String size = '', List<TextHit> sources = const [], bool fromFiles = false}) =>
    AskEvent(kind: kind, text: text, size: size, sources: sources, fromFiles: fromFiles, done: BigInt.zero, total: BigInt.zero);

const hit = TextHit(path: '/h/Documents/lease.md', name: 'lease.md', folder: 'Documents', line: 3, before: 'The ', matched: 'deposit', after: ' is 1200');

void main() {
  final api = _Api();
  RustLib.initMock(api: api);
  final s = ShellState.instance;

  setUp(() {
    hasProgram = (_) => true;
    Panes.reset();
    Panes.sender = (seq, p) async {};
    s.apps = [
      const DesktopApp(id: 'music', name: 'Music', genericName: '', comment: '', exec: 'true', iconPath: '', keywords: [], categories: [], terminal: false, wmClass: ''),
    ];
    api
      ..searches.clear()
      ..asked.clear()
      ..processor.clear()
      ..histories.clear()
      ..hits = const []
      ..pulls = 0;
  });

  Future<void> open(WidgetTester t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: Launcher()))));
    await t.pump();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  }

  Future<void> type(WidgetTester t, String text) async {
    await t.enterText(find.byType(EditableText), text);
    await t.pump();
  }

  Future<void> send(WidgetTester t, AskEvent e) async {
    api.answer!.add(e);
    await t.pump();
    await t.pump();
  }

  Future<void> ctrlEnter(WidgetTester t) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
  }

  String status(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('ask-status'))).data!;

  double top(WidgetTester t, String text) => t.getTopLeft(find.textContaining(text, findRichText: true).last).dy;

  test('what reads like a question', () {
    for (final q in ['why is the sky blue', 'What is my deposit', 'deposit?', 'summarise my notes']) {
      expect(readsLikeQuestion(q), isTrue, reason: q);
    }
    for (final q in ['music', 'what', 'how to', 'lease agreement 2026', 'visual studio code', '?']) {
      expect(readsLikeQuestion(q), isFalse, reason: q);
    }
  });

  testWidgets('text inside files is searched after a pause, from three letters', (t) async {
    api.hits = [hit];
    await open(t);
    await type(t, 'de');
    await t.pump(const Duration(milliseconds: 400));
    expect(api.searches, isEmpty);
    await type(t, 'dep');
    await t.pump(const Duration(milliseconds: 200));
    await type(t, 'depo');
    await t.pump(const Duration(milliseconds: 299));
    expect(api.searches, isEmpty);
    await t.pump(const Duration(milliseconds: 2));
    expect(api.searches, ['depo']);
    await t.pump();
    expect(find.textContaining('lease.md', findRichText: true), findsOneWidget);
    expect(find.textContaining('The deposit is 1200', findRichText: true), findsOneWidget);
    await close(t);
  });

  testWidgets('results that still match stay while the next search runs', (t) async {
    api.hits = [hit];
    await open(t);
    await type(t, 'depo');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    await type(t, 'depos');
    expect(find.textContaining('lease.md', findRichText: true), findsOneWidget);
    await type(t, 'deposx');
    expect(find.textContaining('lease.md', findRichText: true), findsNothing);
    await close(t);
  });

  testWidgets('the arrows scroll to rows that were not built yet, and back', (t) async {
    api.hits = [for (var i = 0; i < 12; i++) TextHit(name: 'note$i.md', folder: '~', path: '/note$i.md', line: 1, before: 'a ', matched: 'depo', after: '')];
    await open(t);
    await type(t, 'depo');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    Finder row(String s) => find.textContaining(s, findRichText: true);
    expect(row('Ask: depo'), findsNothing, reason: 'below the fold, so not built');
    for (var i = 0; i < 15; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      await t.pump();
    }
    expect(row('Ask: depo'), findsOneWidget);
    expect(row('note0.md'), findsNothing);
    for (var i = 0; i < 15; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      await t.pump();
    }
    expect(row('note0.md'), findsOneWidget);
    await close(t);
  });

  testWidgets('without Ollama there is no Ask row, and Ctrl+Enter asks nothing', (t) async {
    hasProgram = (name) => name != 'ollama';
    await open(t);
    await type(t, 'what is my deposit?');
    await t.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Ask:', findRichText: true), findsNothing);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    expect(api.asked, isEmpty);
    await close(t);
  });

  testWidgets('Ask comes first for a question and last otherwise', (t) async {
    api.hits = [hit];
    await open(t);
    await type(t, 'deposit');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    expect(top(t, 'Ask: deposit'), greaterThan(top(t, 'lease.md')));
    await type(t, 'what is my deposit');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    expect(top(t, 'Ask: what'), lessThan(top(t, 'lease.md')));
    expect(api.asked, isEmpty, reason: 'only when picked');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(api.asked, ['what is my deposit']);
    await close(t);
  });

  testWidgets('the answer streams, Esc stops it, a follow-up takes it along', (t) async {
    await open(t);
    s.popup = Popup.launcher;
    await type(t, 'deposit');
    await ctrlEnter(t);
    expect(api.asked, ['deposit']);
    await send(t, event(AskKind.loading));
    expect(status(t), startsWith('Loading the model'));
    await send(t, event(AskKind.sources, sources: [hit]));
    await send(t, event(AskKind.chunk, text: 'It is '));
    await send(t, event(AskKind.chunk, text: '[1200](http://x) **euros**.'));
    // Plain text: nothing in it is markup.
    expect(find.text('It is [1200](http://x) **euros**.'), findsOneWidget);
    expect(find.textContaining('lease.md', findRichText: true), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(status(t), startsWith('Stopped'));
    expect(s.popup, Popup.launcher, reason: 'Esc stopped the answer, not the launcher');
    await type(t, 'and the notice?');
    await ctrlEnter(t);
    expect(api.histories.last.single.answer, 'It is [1200](http://x) **euros**.');
    expect(api.histories.last.single.fromFiles, isTrue);
    await send(t, event(AskKind.chunk, text: 'Two months.'));
    await send(t, event(AskKind.done, fromFiles: true));
    expect(status(t), 'From your files · may be wrong');
    // The arrows work under an answer, and searching still does.
    api.hits = [hit];
    await type(t, 'lease');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
    expect(find.byKey(const ValueKey('ask-status')), findsNothing);
    expect(find.textContaining('lease.md', findRichText: true), findsOneWidget);
    await type(t, '');
    expect(status(t), 'From your files · may be wrong');
    await close(t);
    s.popup = Popup.none;
  });

  testWidgets('every state says what happened and offers one step', (t) async {
    await open(t);
    await type(t, 'why is water wet');
    await ctrlEnter(t);
    await send(t, event(AskKind.noModel, text: 'qwen3:4b', size: 'about 2.5 GB'));
    expect(status(t), contains('qwen3:4b'));
    expect(find.textContaining('about 2.5 GB', findRichText: true), findsOneWidget);
    expect(api.pulls, 0, reason: 'not without a yes');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(api.pulls, 1);
    await send(t, event(AskKind.pulled));
    expect(api.asked.length, 2, reason: 'asked again once it is there');

    await send(t, event(AskKind.busy, text: 'game'));
    expect(status(t), contains('game'));
    expect(find.textContaining('Answer on the processor (slower)', findRichText: true), findsOneWidget);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(api.processor.last, isTrue);

    for (final (e, says) in [
      (event(AskKind.nothingFound), 'Nothing about this'),
      (event(AskKind.noOllama, text: 'sudo systemctl enable --now ollama', fromFiles: true), 'not running'),
      (event(AskKind.noOllama, text: 'sudo pacman -S ollama'), 'not installed'),
      (event(AskKind.notLocal, text: '10.0.0.2'), '10.0.0.2'),
      (event(AskKind.busy, text: 'memory'), 'memory'),
      (event(AskKind.failed, text: 'out of memory'), 'out of memory'),
    ]) {
      await send(t, e);
      expect(status(t), contains(says));
    }
    expect(find.textContaining('Try again', findRichText: true), findsOneWidget);
    await send(t, event(AskKind.done));
    expect(status(t), 'Local model, may be wrong');
    await close(t);
  });
}
