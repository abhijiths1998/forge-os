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

  Future<void> show(WidgetTester tester, {List<String> installed = const ['medium', 'large'], Size size = const Size(1100, 760), List<String>? opened}) async {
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
    await tester.pumpWidget(MaterialApp(theme: p.materialTheme(), home: Scaffold(body: Assistant(core: core, palette: p, open: (url) async => opened?.add(url)))));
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

  testWidgets('an answer that is asked for again leaves the screen', (tester) async {
    await show(tester);
    await emit(tester, [entry({'kind': 'user', 'text': 'look', 'files': <String>[]}), {'type': 'thinking'}, {'type': 'chunk', 'text': 'Let me look.'}]);
    expect(find.text('Let me look.'), findsOneWidget);
    await emit(tester, [{'type': 'retract'}, {'type': 'harness', 'part': 'promise'}, {'type': 'thinking'}]);
    expect(find.text('Let me look.'), findsNothing);
    expect(find.text('look'), findsOneWidget);
    await emit(tester, [{'type': 'chunk', 'text': 'Two files.'}, {'type': 'said'}, {'type': 'retract'}, {'type': 'done'}]);
    expect(find.text('Two files.'), findsOneWidget);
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

  Map<String, dynamic> settings({bool on = true, bool chat = false, String source = 'server', bool key = false, String server = 'http://127.0.0.1:8080'}) => {
        'type': 'settings',
        'model': 'medium',
        'installed': ['medium'],
        'folders': <String>[],
        'calendar': false,
        'notes': false,
        'web': {'on': on, 'source': source, 'server': server, 'fallback': false, 'key': key, 'chat': chat},
      };

  testWidgets('a model llama.cpp runs has its own name, in the menu, the settings and while in memory', (tester) async {
    await show(tester);
    await emit(tester, [
      {'type': 'settings', 'model': 'model', 'installed': ['model', 'large'], 'model_name': 'MiniCPM5 15B', 'folders': <String>[], 'calendar': false, 'notes': false},
    ]);
    expect(find.text('MiniCPM5 15B'), findsOneWidget);
    expect(find.text('Large'), findsOneWidget);
    await emit(tester, [{'type': 'engine', 'state': 'loading', 'model': 'model', 'model_name': 'MiniCPM5 15B', 'place': null, 'why': ''}]);
    expect(find.text('MiniCPM5 15B is loading'), findsOneWidget);
    await emit(tester, [{'type': 'engine', 'state': 'ready', 'model': 'model', 'model_name': 'MiniCPM5 15B', 'place': 'shared', 'why': ''}]);
    expect(find.text('MiniCPM5 15B is in memory, on the graphics card and in memory'), findsOneWidget);
    const slow = 'Little memory is free: close some programs or answers will be slow';
    expect(find.text(slow), findsNothing);
    await emit(tester, [{'type': 'engine', 'state': 'ready', 'model': 'model', 'model_name': 'MiniCPM5 15B', 'place': 'shared', 'little_memory': true, 'why': ''}]);
    expect(find.text(slow), findsOneWidget);
    await key(tester, LogicalKeyboardKey.comma, control: true);
    // The header and the row.
    expect(find.text('MiniCPM5 15B'), findsNWidgets(2));
    expect(find.textContaining('No model'), findsNothing);
  });

  testWidgets('web search: off shows no switch, and the settings turn it on, choose, look and try', (tester) async {
    await show(tester, size: const Size(1100, 1200));
    await emit(tester, [settings(on: false)]);
    expect(find.byKey(const ValueKey('web-switch')), findsNothing);
    await key(tester, LogicalKeyboardKey.comma, control: true);
    expect(find.byKey(const ValueKey('web-server')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('web-on')));
    expect(core.sent.last, {'type': 'web', 'on': true});
    await emit(tester, [settings()]);
    expect(find.text('http://127.0.0.1:8080'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('web-server')), ' search.example.org ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(core.sent.last, {'type': 'web', 'server': 'search.example.org'});
    await tester.tap(find.text('Look for one on this computer'));
    expect(core.sent.last, {'type': 'web_look'});
    await tester.tap(find.byKey(const ValueKey('web-fallback')));
    expect(core.sent.last, {'type': 'web', 'fallback': true});
    // The address as the core kept it: nothing left to save.
    await emit(tester, [settings(server: 'https://search.example.org')]);
    await tester.tap(find.text('Try it'));
    expect(core.sent.last, {'type': 'web_try'});
    await emit(tester, [{'type': 'web_said', 'ok': false, 'text': 'Your search server answers 403.'}]);
    expect(find.text('Your search server answers 403.'), findsOneWidget);
    // An address not saved yet is saved first; refused, the old one is not tried.
    await tester.enterText(find.byKey(const ValueKey('web-server')), 'http://10.0.0.2');
    await tester.tap(find.text('Try it'));
    expect(core.sent.last, {'type': 'web', 'server': 'http://10.0.0.2'});
    await emit(tester, [{'type': 'web_said', 'ok': false, 'text': 'Without https.'}, settings(server: 'https://search.example.org')]);
    expect(core.sent.last, {'type': 'web', 'server': 'http://10.0.0.2'});
    expect(find.text('Without https.'), findsOneWidget);
    await tester.tap(find.text('Try it'));
    await emit(tester, [settings(server: 'http://10.0.0.2')]);
    expect(core.sent.last, {'type': 'web_try'});
    await tester.tap(find.byKey(const ValueKey('source-brave')));
    expect(core.sent.last, {'type': 'web', 'source': 'brave'});
    await emit(tester, [settings(source: 'brave', key: true)]);
    final field = find.byKey(const ValueKey('brave-key'));
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(field, 'made-up-key');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(core.sent.last, {'type': 'web_key', 'key': 'made-up-key'});
    // Sent and gone from the window.
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await tester.tap(find.byKey(const ValueKey('remove-key')));
    expect(core.sent.last, {'type': 'web_key', 'key': ''});
  });

  testWidgets('web search: built in comes first, and says where the words go', (tester) async {
    await show(tester, size: const Size(1100, 1200));
    await emit(tester, [settings(source: 'builtin')]);
    await key(tester, LogicalKeyboardKey.comma, control: true);
    expect(find.text('SearXNG on this computer. Asks several search engines for you.'), findsOneWidget);
    expect(find.text('Searches through SearXNG on this computer, which asks Google, Wikipedia and others.'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Built in')).dy, lessThan(tester.getTopLeft(find.text('Your own search server')).dy));
    // Nothing to type: no address, no key.
    expect(find.byKey(const ValueKey('web-server')), findsNothing);
    expect(find.byKey(const ValueKey('brave-key')), findsNothing);
    await tester.tap(find.text('Try it'));
    expect(core.sent.last, {'type': 'web_try'});
    await tester.tap(find.byKey(const ValueKey('source-server')));
    expect(core.sent.last, {'type': 'web', 'source': 'server'});
    await emit(tester, [settings()]);
    await tester.tap(find.byKey(const ValueKey('source-builtin')));
    expect(core.sent.last, {'type': 'web', 'source': 'builtin'});
  });

  testWidgets('the offer to turn web search on says where searches go, and the three answers', (tester) async {
    await show(tester);
    await emit(tester, [settings(on: false), entry({'kind': 'user', 'text': 'rain tomorrow?', 'files': <String>[]})]);
    Map<String, dynamic> offer(String id) => {'type': 'ask', 'id': id, 'text': 'This needs the web. Turn on web search?', 'offer': true, 'to': 'Searches through SearXNG on this computer, which asks Google, Wikipedia and others'};
    await emit(tester, [offer('web-1')]);
    expect(find.text('This needs the web. Turn on web search?'), findsOneWidget);
    expect(find.text('Searches through SearXNG on this computer, which asks Google, Wikipedia and others'), findsOneWidget);
    await tester.tap(find.text('Turn on and search'));
    expect(core.sent.last, {'type': 'allow', 'id': 'web-1', 'yes': true});
    await emit(tester, [offer('web-2')]);
    await tester.tap(find.text('Answer without it'));
    expect(core.sent.last, {'type': 'allow', 'id': 'web-2', 'yes': false});
    await emit(tester, [offer('web-3')]);
    await tester.tap(find.text("Don't offer again"));
    expect(core.sent.last, {'type': 'allow', 'id': 'web-3', 'yes': false, 'never': true});
  });

  testWidgets('while web search is off, the settings say whether it is offered', (tester) async {
    await show(tester, size: const Size(1100, 1200));
    await emit(tester, [settings(on: false)]);
    await key(tester, LogicalKeyboardKey.comma, control: true);
    await tester.tap(find.byKey(const ValueKey('web-offer')));
    expect(core.sent.last, {'type': 'web_offer', 'on': false});
    final off = settings(on: false);
    (off['web'] as Map)['offer'] = false;
    await emit(tester, [off]);
    await tester.tap(find.byKey(const ValueKey('web-offer')));
    expect(core.sent.last, {'type': 'web_offer', 'on': true});
  });

  testWidgets('the switch is for the conversation, and waits while an answer is written', (tester) async {
    await show(tester);
    await emit(tester, [settings()]);
    await tester.tap(find.text('Web off'));
    await tester.pump();
    expect(core.sent.last, {'type': 'chat_web', 'on': true});
    expect(find.text('Web on'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('composer')), 'news');
    await key(tester, LogicalKeyboardKey.enter);
    final sent = core.sent.length;
    await tester.tap(find.text('Web on'));
    await tester.pump(const Duration(seconds: 1));
    expect(core.sent.length, sent);
  });

  testWidgets('a search that waits shows its words and where they go, and they can be changed', (tester) async {
    await show(tester);
    await emit(tester, [settings(chat: true), entry({'kind': 'user', 'text': 'look', 'files': <String>[]})]);
    Map<String, dynamic> ask(String id) => {'type': 'ask', 'id': id, 'text': 'Search the web?', 'search': 'salary 5150', 'to': 'your search server (http://127.0.0.1:8080)'};
    await emit(tester, [ask('web-1')]);
    expect(find.text('Goes to your search server (http://127.0.0.1:8080)'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'salary 5150'), findsOneWidget);
    // It never takes the keyboard by itself.
    expect(tester.testTextInput.isVisible && tester.widget<TextField>(find.byKey(const ValueKey('web-words'))).autofocus, isFalse);
    await tester.tap(find.text('Answer without it'));
    expect(core.sent.last, {'type': 'allow', 'id': 'web-1', 'yes': false});
    await emit(tester, [{'type': 'asked', 'id': 'web-1', 'yes': false}, ask('web-2')]);
    await tester.tap(find.text('Search'));
    expect(core.sent.last, {'type': 'allow', 'id': 'web-2', 'yes': true});
    await emit(tester, [ask('web-3')]);
    await tester.enterText(find.byKey(const ValueKey('web-words')), 'average salary');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(core.sent.last, {'type': 'allow', 'id': 'web-3', 'yes': true, 'words': 'average salary'});
    // Nothing left to send: the button does nothing.
    await emit(tester, [ask('web-4')]);
    await tester.enterText(find.byKey(const ValueKey('web-words')), '  ');
    final sent = core.sent.length;
    await tester.tap(find.text('Search'));
    expect(core.sent.length, sent);
    await emit(tester, [{'type': 'ask', 'id': 'web-5', 'text': 'Open this page?', 'page': 'https://example.org/p?t=1', 'to': 'example.org'}]);
    expect(find.text('https://example.org/p?t=1'), findsOneWidget);
    await tester.tap(find.text('Open'));
    expect(core.sent.last, {'type': 'allow', 'id': 'web-5', 'yes': true});
  });

  testWidgets('what is sent is shown, and only https pages that were read open as links', (tester) async {
    final opened = <String>[];
    await show(tester, opened: opened);
    await tester.enterText(find.byKey(const ValueKey('composer')), 'news');
    await key(tester, LogicalKeyboardKey.enter);
    await emit(tester, [
      entry({'kind': 'user', 'text': 'news', 'files': <String>[]}),
      {'type': 'searching', 'text': 'Searching Wikipedia for "news"'},
    ]);
    expect(find.text('Searching Wikipedia for "news"… (Esc stops)'), findsOneWidget);
    await emit(tester, [
      entry({'kind': 'web', 'text': 'Searched Wikipedia for "news": 1 result'}),
      {'type': 'outside'},
      entry({
        'kind': 'sources',
        'pages': [
          {'url': 'https://example.org/a', 'title': 'A page'},
          {'url': 'file:///etc/passwd', 'title': 'Not this'},
        ]
      }),
    ]);
    expect(find.textContaining('has read from the web'), findsOneWidget);
    expect(find.textContaining('holds text from files'), findsNothing);
    await tester.tap(find.text('Not this'));
    expect(opened, isEmpty);
    await tester.tap(find.text('A page'));
    expect(opened, ['https://example.org/a']);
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
