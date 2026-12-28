// Saving, cropping, marking up and picking a region. Screenshots go to a
// temp folder; the screen, the clipboard and the runner are never touched.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:hallmark/editor.dart';
import 'package:hallmark/main.dart';
import 'package:hallmark/marks.dart';
import 'package:hallmark/overlay.dart';
import 'package:hallmark/store.dart';
import 'package:hallmark/thumbnail.dart';

/// A w x h white picture.
Future<ui.Image> picture(int w, int h) {
  final r = ui.PictureRecorder();
  Canvas(r).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = Colors.white);
  return r.endRecording().toImage(w, h);
}

void sizeOf(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

ForgePalette palette(bool dark) => ForgePalette.of(forgeGlass.copyWith(dark: dark));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('hallmark_test_');
    Store.pictures = dir.path;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('forge/shot'), (call) async => true);
  });
  tearDown(() {
    Store.pictures = null;
    dir.deleteSync(recursive: true);
  });

  test('screenshots never overwrite one another', () async {
    final files = [for (var i = 0; i < 3; i++) await Store.save(Uint8List.fromList([i]))];
    expect({for (final f in files) f.path}.length, 3);
    expect([for (final f in files) f.readAsBytesSync().single], [0, 1, 2]);
    expect(files.first.parent.path, '${dir.path}/Screenshots');
    expect(Store.fileName(DateTime(2026, 1, 2, 3, 4, 5)), 'Screenshot_2026-01-02_03-04-05.png');
  });

  test('cropping keeps to the image and never comes out empty', () async {
    final image = await picture(100, 50);
    Future<(int, int)> size(Rect r) async {
      final c = await Store.crop(image, r);
      return (c.width, c.height);
    }

    expect(await size(const Rect.fromLTWH(10, 10, 20, 30)), (20, 30));
    expect(await size(const Rect.fromLTWH(90, 40, 50, 50)), (10, 10));
    expect(await size(const Rect.fromLTWH(10, 10, 0, 20)), (1, 20));
    expect(await size(const Rect.fromLTWH(100, 50, 0, 0)), (1, 1));
  });

  test('marks are part of what is exported, at the crop\'s size', () async {
    final image = await picture(100, 100);
    final mark = Mark(tool: Tool.line, color: const Color(0xFFFF0000), width: 8, points: [const Offset(0, 50), const Offset(100, 50)]);
    final out = await flatten(image, null, [mark], const Rect.fromLTWH(20, 40, 40, 20));
    expect((out.width, out.height), (40, 20));
    final px = (await out.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    int green(int x, int y) => px.getUint8((y * 40 + x) * 4 + 1);
    expect((green(20, 10), green(20, 1)), (0, 255));
  });

  testWidgets('a picked region is in the picture\'s own pixels', (tester) async {
    sizeOf(tester, const Size(800, 600));
    final image = (await tester.runAsync(() => picture(1600, 1200)))!;
    (Rect, ShotAction)? got;
    var cancelled = false;
    await tester.pumpWidget(MaterialApp(
      home: RegionOverlay(image: image, palette: palette(true), onDone: (r, a) => got = (r, a), onCancel: () => cancelled = true),
    ));
    final drag = await tester.startGesture(const Offset(300, 200));
    await drag.moveTo(const Offset(100, 100)); // up and to the left
    await drag.up();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(got, (const Rect.fromLTRB(200, 200, 600, 400), ShotAction.saveAndCopy));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(cancelled, isTrue);
  });

  for (final size in const [Size(800, 560), Size(1270, 780)]) {
    for (final dark in [false, true]) {
      final label = '${size.width.toInt()}x${size.height.toInt()} ${dark ? 'dark' : 'light'}';
      testWidgets('editor and picker fit at $label', (tester) async {
        sizeOf(tester, size);
        final image = (await tester.runAsync(() => picture(1920, 1080)))!;
        await tester.pumpWidget(MaterialApp(
          theme: palette(dark).materialTheme(),
          home: Scaffold(body: Editor(image: image, path: '${dir.path}/x.png', palette: palette(dark))),
        ));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(MaterialApp(home: RegionOverlay(image: image, palette: palette(dark), onDone: (_, _) {}, onCancel: () {})));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final dark in [false, true]) {
    testWidgets('thumbnail fits ${dark ? 'dark' : 'light'}', (tester) async {
      sizeOf(tester, const Size(360, 240));
      final image = (await tester.runAsync(() => picture(1920, 1080)))!;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Thumbnail(image: image, status: 'Saved and copied', palette: palette(dark), onEdit: () {}, onCopy: () {}, onFolder: () {}, onDelete: () {}, onClose: () {}),
        ),
      ));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a screenshot that cannot be saved says so', (tester) async {
    sizeOf(tester, const Size(360, 240));
    final shot = '${dir.path}/capture.png';
    await tester.runAsync(() async => File(shot).writeAsBytes(await Store.png(await picture(64, 64))));
    Store.pictures = '$shot/not-a-folder';
    await tester.pumpWidget(ShotApp(mode: 'thumbnail', path: shot));
    for (var i = 0; i < 40 && find.byType(Thumbnail).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.textContaining('Couldn\'t save'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
