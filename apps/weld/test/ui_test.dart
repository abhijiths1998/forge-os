// The window: every state, and that nothing happens without the click.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weld/src/client.dart';
import 'package:weld/src/health.dart';
import 'package:weld/src/model.dart';

import 'support/fake.dart';

void main() {
  Future<void> show(WidgetTester tester, FakeClient c,
      {bool dark = true, Health? health, FakeDesktop? desktop, Size size = const Size(1180, 1600)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(weld(c, dark: dark, health: health, desktop: desktop));
    await tester.pumpAndSettle();
  }

  testWidgets('not installed says what to install', (tester) async {
    final c = FakeClient()..state = DaemonState.notInstalled;
    await show(tester, c);
    expect(find.textContaining('pacman -S kdeconnect'), findsOneWidget);
  });

  testWidgets('not running offers to start it', (tester) async {
    final c = FakeClient()..state = DaemonState.stopped;
    await show(tester, c);
    await tester.tap(find.text('Start KDE Connect'));
    expect(c.did, ['startDaemon']);
  });

  testWidgets('no devices: the firewall is explained, not touched', (tester) async {
    final c = FakeClient();
    await show(tester, c, health: const Health(addresses: ['10.0.0.2'], firewall: 'ufw'));
    expect(find.textContaining('1714–1764'), findsOneWidget);
    expect(find.textContaining('10.0.0.2'), findsOneWidget);
    await tester.tap(find.text('Add by address'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '10.0.0.9');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(c.did, ['addresses 10.0.0.9']);
  });

  testWidgets('Forge’s firewall: one press lets phones in', (tester) async {
    final desktop = FakeDesktop();
    await show(tester, FakeClient(),
        health: const Health(addresses: ['10.0.0.2'], firewall: 'Forge’s', ours: true), desktop: desktop);
    await tester.tap(find.text('Allow phones'));
    await tester.pumpAndSettle();
    expect(desktop.allowed, 1);
  });

  test('the firewall’s settings say whether phones are kept out', () {
    expect(Health.oursBlocks('enabled=yes\nphones=no\n'), isTrue);
    expect(Health.oursBlocks('enabled=yes\nphones=yes\n'), isFalse);
    expect(Health.oursBlocks('enabled=no\nphones=no\n'), isFalse);
    expect(Health.oursBlocks(''), isFalse);
  });

  testWidgets('off any network', (tester) async {
    await show(tester, FakeClient(), health: const Health());
    expect(find.text('This computer isn’t on a network'), findsOneWidget);
  });

  testWidgets('a request shows the key and waits for a click', (tester) async {
    final c = FakeClient()..add(device('p', 'Pixel', pairing: Pairing.requestedByPeer));
    await show(tester, c);
    expect(find.text('7F3A9C2E'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(c.did, isEmpty);
    await tester.tap(find.text('The keys match: pair'));
    await tester.tap(find.text('Decline'));
    expect(c.did, ['accept p', 'cancel p']);
  });

  testWidgets('pairing from here', (tester) async {
    final c = FakeClient()..add(device('p', 'Pixel', pairing: Pairing.none)..pairingError = 'Timed out');
    await show(tester, c);
    expect(find.textContaining('Timed out'), findsOneWidget);
    await tester.tap(find.text('Pair'));
    expect(c.did, ['pair p']);
  });

  testWidgets('a paired phone: ring, clipboard, share, notifications, media, files', (tester) async {
    final c = FakeClient()..add(busyPhone());
    final desktop = FakeDesktop();
    await show(tester, c, desktop: desktop);
    await tester.tap(find.byTooltip('Ring it'));
    await tester.tap(find.byTooltip('Send clipboard'));
    await tester.enterText(find.byKey(const ValueKey('share-text')), 'https://example.org');
    await tester.tap(find.byTooltip('Share'));
    await tester.tap(find.byTooltip('Dismiss on the device').first);
    await tester.tap(find.byTooltip('Reply'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('reply-text')), 'yes');
    await tester.tap(find.byTooltip('Send reply'));
    await tester.tap(find.byTooltip('Pause'));
    await tester.tap(find.textContaining('Choose files'));
    await tester.pumpAndSettle();
    expect(c.did, [
      'ring pixel',
      'clipboard pixel',
      'share pixel https://example.org',
      'dismiss 2',
      'reply 2 yes',
      'media PlayPause',
      'send pixel /home/me/holiday.jpg',
    ]);
  });

  testWidgets('switches start safe and say what they allow', (tester) async {
    final c = FakeClient()..add(device('p', 'Pixel'));
    await show(tester, c);
    Switch of(String id) =>
        tester.widget(find.descendant(of: find.byKey(ValueKey('cap-$id')), matching: find.byType(Switch)));
    for (final id in ['input', 'commands', 'autoclipboard', 'lock', 'monitor']) {
      expect(of(id).value, isFalse, reason: id);
    }
    expect(of('share').value, isTrue);
    expect(find.textContaining('move the pointer and type'), findsOneWidget);
    expect(find.text('Commands the device may run here'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('cap-commands')));
    expect(c.did, ['cap commands true']);
  });

  testWidgets('commands to run here are added one by one', (tester) async {
    final c = FakeClient()..add(device('p', 'Pixel', off: {}));
    await show(tester, c);
    await tester.tap(find.text('Lock the screen'));
    await tester.tap(find.text('Your own…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Hello');
    await tester.enterText(find.widgetWithText(TextField, 'Command line'), 'echo hi');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(c.did, ['commands loginctl lock-session', 'commands echo hi']);
  });

  testWidgets('offline, and unpairing asks first', (tester) async {
    final c = FakeClient()..add(device('p', 'Pixel', reachable: false));
    await show(tester, c, health: const Health(addresses: ['10.0.0.2'], firewall: 'firewalld'));
    expect(find.textContaining('isn’t reachable'), findsOneWidget);
    await tester.tap(find.text('Unpair'));
    await tester.pumpAndSettle();
    expect(c.did, isEmpty);
    await tester.tap(find.text('Unpair').last);
    await tester.pumpAndSettle();
    expect(c.did, ['unpair p']);
  });

  testWidgets('what a device sends is only ever text', (tester) async {
    final c = FakeClient()
      ..add(device('p', '<b>Pixel</b>')
        ..notifications = const [
          PhoneNotification(
              id: '1',
              app: '<img src=x>',
              title: '[link](http://x)',
              text: '<script>alert(1)</script>',
              dismissable: false,
              replyable: false)
        ]);
    c.received.add(const Received('p', 'file:///home/me/Downloads/evil.desktop', 'evil.desktop'));
    final desktop = FakeDesktop();
    await show(tester, c, desktop: desktop);
    expect(find.text('<script>alert(1)</script>'), findsOneWidget);
    await tester.tap(find.byTooltip('Show folder'));
    await tester.pumpAndSettle();
    expect(desktop.opened, ['/home/me/Downloads']);
  });

  testWidgets('a refusal is said', (tester) async {
    final c = FakeClient()
      ..add(device('p', 'Pixel'))
      ..refuse = 'Pixel isn’t reachable right now.';
    await show(tester, c);
    await tester.tap(find.byTooltip('Ring it'));
    await tester.pump();
    expect(find.text('Pixel isn’t reachable right now.'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });

  testWidgets('keyboard: switch device, send, look again', (tester) async {
    final c = FakeClient()
      ..add(device('a', 'Alpha'))
      ..add(device('b', 'Beta'));
    await show(tester, c);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(c.did, ['send b /home/me/holiday.jpg', 'search']);
  });

  testWidgets('narrow windows and light theme lay out', (tester) async {
    final c = FakeClient()..add(busyPhone()..name = 'A very long phone name ' * 3);
    await show(tester, c, dark: false, size: const Size(480, 800));
    expect(tester.takeException(), isNull);
  });
}
