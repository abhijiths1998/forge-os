import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:striker/answer.dart';
import 'package:striker/assistant.dart';
import 'package:striker/core.dart';

class FakeCore implements Core {
  final controller = StreamController<Map<String, dynamic>>(sync: true);
  final sent = <Map<String, Object?>>[];

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;

  @override
  void send(Map<String, Object?> message) => sent.add(message);

  @override
  void close() {}
}

void main() {
  late FakeCore core;
  String? copied;
  List<String> chosen = [];

  Future<void> show(WidgetTester tester, {List<String> installed = const ['medium', 'large'], Size size = const Size(1100, 760)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('forge/assistant'), (call) async => chosen);
    core = FakeCore();
    copied = null;
    final p = ForgePalette.of(forgeGlass);
    await tester.pumpWidget(MaterialApp(theme: p.materialTheme(), home: Scaffold(body: Assistant(core: core, palette: p))));
    core.controller.add({'type': 'settings', 'model': installed.isEmpty ? 'none' : installed.first, 'installed': installed, 'folders': ['~/Documents'], 'calendar': true, 'notes': false});
    await tester.pump();
  }

  Future<void> emit(WidgetTester tester, List<Map<String, dynamic>> events) async {
    events.forEach(core.controller.add);
    await tester.pump();
  }

  Map<String, dynamic> entry(Map<String, dynamic> e) => {'type': 'entry', 'entry': e};

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k, {bool control = false, bool shift = false}) async {
    if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(k);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  test('code blocks and tables are found, also half written', () {
    final b = blocks('# Title\ntext **bold**\n\n```sh\nls | wc\n```\n| a | b |\n|---|:-:|\n| 1 | x\\|y |\n- one\n```\nopen');
    expect(b.map((x) => x.runtimeType.toString()), ['Words', 'Words', 'Code', 'Grid', 'Words', 'Code']);
    expect((b[2] as Code).text, 'ls | wc');
    expect((b[3] as Grid).rows, [
      ['a', 'b'],
      ['1', 'x|y']
    ]);
    expect((b[4] as Words).text, '•  one');
    expect((b[5] as Code).text, 'open');
  });

  testWidgets('Enter sends, the answer streams, Escape stops, and it can be copied and asked again', (tester) async {
    await show(tester);
    await tester.enterText(find.byKey(const ValueKey('composer')), 'why is the sky blue');
    await key(tester, LogicalKeyboardKey.enter);
    expect(core.sent.last, {'type': 'send', 'text': 'why is the sky blue', 'files': <String>[], 'think': false});
    await emit(tester, [entry({'kind': 'user', 'text': 'why is the sky blue', 'files': <String>[]}), {'type': 'loading', 'seconds': 12, 'said': 'reading the weights'}]);
    expect(find.textContaining('Loading the model… 12 s'), findsOneWidget);
    await emit(tester, [{'type': 'thinking'}, {'type': 'chunk', 'text': 'Light '}, {'type': 'chunk', 'text': 'scatters.'}]);
    expect(find.text('Light scatters.'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(core.sent.last, {'type': 'stop'});
    await emit(tester, [{'type': 'said'}, {'type': 'done'}]);
    await key(tester, LogicalKeyboardKey.keyC, control: true, shift: true);
    expect(copied, 'Light scatters.');
    await key(tester, LogicalKeyboardKey.keyR, control: true);
    expect(core.sent.last, {'type': 'regenerate', 'think': false});
  });

  testWidgets('questions and cards are answered, and reads are shown', (tester) async {
    await show(tester);
    await emit(tester, [
      entry({'kind': 'user', 'text': 'read it', 'files': <String>[]}),
      {'type': 'ask', 'id': '~/Documents', 'text': 'Let the assistant read files in ~/Documents?'},
    ]);
    await tester.tap(find.text('Allow'));
    expect(core.sent.last, {'type': 'allow', 'id': '~/Documents', 'yes': true});
    await emit(tester, [
      {'type': 'asked', 'id': '~/Documents', 'yes': true},
      entry({'kind': 'read', 'text': 'Read ~/Documents/list.txt, 0.2 KB'}),
      {'type': 'card', 'card': {'id': 1, 'group': 1, 'title': 'Turn Wi-Fi off?', 'state': 'pending'}},
    ]);
    expect(find.text('Read ~/Documents/list.txt, 0.2 KB'), findsOneWidget);
    expect(find.textContaining('every change asks'), findsOneWidget);
    await tester.tap(find.text('No'));
    expect(core.sent.last, {'type': 'confirm', 'card': 1, 'yes': false});
    await emit(tester, [{'type': 'card', 'card': {'id': 1, 'group': 1, 'title': 'Wi-Fi', 'state': 'cancelled'}}]);
    expect(find.text('Turn Wi-Fi off?'), findsNothing);
    expect(find.text('Wi-Fi'), findsOneWidget);
  });

  testWidgets('files are attached with Ctrl+O or a drop, and go with the message', (tester) async {
    await show(tester);
    chosen = ['/home/x/a.txt'];
    await key(tester, LogicalKeyboardKey.keyO, control: true);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'forge/assistant', const StandardMethodCodec().encodeMethodCall(const MethodCall('drop', ['/media/usb/b.md'])), (_) {});
    await tester.pump();
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('b.md'), findsOneWidget);
    await tester.tap(find.text('Send'));
    expect(core.sent.last['files'], ['/home/x/a.txt', '/media/usb/b.md']);
  });

  testWidgets('conversations are listed, searched, opened and deleted from the keyboard', (tester) async {
    await show(tester);
    await emit(tester, [{'type': 'chats', 'chats': [{'id': '1-2', 'title': 'About the sky', 'updated': 1}], 'query': ''}]);
    await key(tester, LogicalKeyboardKey.keyF, control: true);
    await tester.enterText(find.byKey(const ValueKey('search')), 'sky');
    expect(core.sent.last, {'type': 'list', 'query': 'sky'});
    await tester.tap(find.text('About the sky'));
    expect(core.sent.last, {'type': 'open', 'id': '1-2'});
    await emit(tester, [{'type': 'chat', 'id': '1-2', 'title': 'About the sky', 'keep': true, 'tainted': false, 'items': []}]);
    await tester.tap(find.byTooltip('Delete (Del)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(core.sent.last, {'type': 'delete', 'id': '1-2'});
    await key(tester, LogicalKeyboardKey.keyN, control: true);
    expect(core.sent.last, {'type': 'new'});
  });

  testWidgets('the model switch, the engine, not keeping, and the settings', (tester) async {
    await show(tester);
    await tester.tap(find.byKey(const ValueKey('model-large')));
    expect(core.sent.last, {'type': 'model', 'model': 'large'});
    await emit(tester, [{'type': 'engine', 'state': 'ready', 'model': 'medium', 'why': ''}]);
    await tester.tap(find.text('Stop'));
    expect(core.sent.last, {'type': 'engine_stop'});
    await emit(tester, [{'type': 'engine', 'state': 'off', 'model': null, 'why': 'Stopped because a game started.'}]);
    expect(find.text('Stopped because a game started.'), findsOneWidget);
    await tester.tap(find.byTooltip("Don't keep this one"));
    expect(core.sent.last, {'type': 'keep', 'on': false});
    await key(tester, LogicalKeyboardKey.comma, control: true);
    await tester.tap(find.text('Remove'));
    expect(core.sent.last, {'type': 'revoke', 'what': '~/Documents'});
    await tester.tap(find.text('Take back'));
    expect(core.sent.last, {'type': 'revoke', 'what': 'calendar'});
    await tester.tap(find.text('Set up models in Mettle'));
    expect(core.sent.last, {'type': 'mettle'});
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('How can I help?'), findsOneWidget);
  });

  testWidgets('with no model one friendly line offers Mettle, and a narrow window fits', (tester) async {
    await show(tester, installed: [], size: const Size(640, 480));
    await emit(tester, [entry({'kind': 'note', 'note': 'setup', 'text': 'A model for questions can be set up in Mettle.'})]);
    await tester.tap(find.text('Open Mettle'));
    expect(core.sent.last, {'type': 'mettle'});
    expect(tester.takeException(), isNull);
    // Once the button has sprung back, nothing keeps drawing.
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
