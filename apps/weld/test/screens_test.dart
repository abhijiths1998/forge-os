// Pictures of every state, light and dark, when WELD_SHOTS names a folder:
//   WELD_SHOTS=…/de/target/weld flutter test test/screens_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weld/src/client.dart';
import 'package:weld/src/health.dart';
import 'package:weld/src/model.dart';

import 'support/fake.dart';

final out = Platform.environment['WELD_SHOTS'];

Future<void> _font(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files.where((f) => File(f).existsSync())) {
    loader.addFont(Future.value(ByteData.view(File(f).readAsBytesSync().buffer)));
  }
  await loader.load();
}

void main() {
  if (out == null) {
    test('screenshots (set WELD_SHOTS to make them)', () {}, skip: true);
    return;
  }
  setUpAll(() async {
    final flutter = Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter';
    await _font('Plus Jakarta Sans', ['/usr/share/fonts/plus-jakarta-sans/PlusJakartaSans-Variable.ttf']);
    await _font('MaterialIcons', ['$flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
    await _font('monospace', ['/usr/share/fonts/TTF/JetBrainsMonoNerdFontMono-Regular.ttf']);
    Directory(out!).createSync(recursive: true);
  });

  final states = <String, (FakeClient Function(), Health, Size)>{};
  const normal = Size(1180, 760), tall = Size(1180, 1240);
  const net = Health(addresses: ['192.168.1.14']);
  void add(String name, FakeClient Function() make, {Health health = net, Size size = normal}) =>
      states[name] = (make, health, size);

  add('not-installed', () => FakeClient()..state = DaemonState.notInstalled);
  add('not-running', () => FakeClient()..state = DaemonState.stopped);
  add('no-devices', () => FakeClient());
  add('no-devices-firewall', () => FakeClient(),
      health: const Health(addresses: ['192.168.1.14'], firewall: 'ufw'));
  add('no-network', () => FakeClient(), health: const Health());
  add('available', () => FakeClient()..add(device('p', 'Pixel 9', pairing: Pairing.none)));
  add('pairing-requested', () => FakeClient()..add(device('p', 'Pixel 9', pairing: Pairing.requested)));
  add('pairing-incoming', () => FakeClient()..add(device('p', 'Pixel 9', pairing: Pairing.requestedByPeer)));
  add('pairing-failed',
      () => FakeClient()..add(device('p', 'Pixel 9', pairing: Pairing.none)..pairingError = 'Timed out'));
  add('offline', () => FakeClient()..add(device('p', 'Pixel 9', reachable: false)),
      health: const Health(addresses: ['192.168.1.14'], firewall: 'ufw'));
  add('paired', () {
    final c = FakeClient()
      ..add(busyPhone())
      ..add(device('tab', 'Galaxy Tab', type: 'tablet', reachable: false))
      ..add(device('lap', 'Sam’s laptop', type: 'laptop', pairing: Pairing.none));
    return c;
  }, size: tall);
  add('transfers', () {
    final c = FakeClient()..add(busyPhone());
    c.transfers.addAll([
      Transfer('pixel', ['holiday-video.mp4'], 734003200)..sent = 301989888,
      Transfer('pixel', ['a.jpg', 'b.jpg', 'c.jpg'], 6291456)
        ..sent = 6291456
        ..state = TransferState.done,
      Transfer('pixel', ['backup.zip'], 52428800)
        ..state = TransferState.failed
        ..error = 'The device disconnected during the transfer',
    ]);
    c.received.add(const Received('pixel', 'file:///home/me/Downloads/IMG_2041.jpg', 'IMG_2041.jpg'));
    return c;
  });
  add('everything-on', () {
    final d = busyPhone()
      ..enabled = busyPhone().supported
      ..loaded = busyPhone().supported
      ..autoClipboard = true
      ..ourCommands = const []
      ..mounted = true;
    return FakeClient()..add(d);
  }, size: const Size(1180, 1500));
  add('narrow', () => FakeClient()..add(busyPhone()), size: const Size(520, 900));

  for (final dark in [true, false]) {
    final mode = dark ? 'dark' : 'light';
    for (final e in states.entries) {
      testWidgets('${e.key} $mode', (tester) async {
        final (make, health, size) = e.value;
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        debugDisableShadows = false;
        final key = GlobalKey();
        await tester.pumpWidget(RepaintBoundary(
          key: key,
          // Stands in for the wallpaper behind hearth-comp's glass.
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: dark
                      ? const [Color(0xFF2A2F55), Color(0xFF15172B)]
                      : const [Color(0xFFDCE8E4), Color(0xFFC9CCE8)]),
            ),
            child: Directionality(
                textDirection: TextDirection.ltr, child: weld(make(), dark: dark, health: health)),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$out/${e.key}-$mode.png').writeAsBytesSync(png!.buffer.asUint8List());
        });
        debugDisableShadows = true;
      });
    }
  }
}
