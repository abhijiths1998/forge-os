// The slide templates (tool/templates.dart): what each file holds, that it is
// what the tool writes, and that a new presentation from one is a copy with no
// name, which saving and opening again keeps.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/doc/files.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/main.dart';
import 'package:foundry/ui/templates.dart';

import '../tool/templates/all.dart';

final binary = File(EngineSpec.find().binary);
final noEngine = binary.existsSync() ? false : 'no engine built';

Zip open(String id) => Zip.read(File('templates/$id.pptx').readAsBytesSync())!;

void main() {
  final offered = templates.where((t) => t.file != null).toList();

  test('the start screen offers every design, each with its file and picture', () {
    expect([for (final t in offered) t.file], designs.keys.toList());
    for (final t in offered) {
      expect(t.kind, DocKind.slides);
      expect(File('assets/templates/${t.file}.png').lengthSync(), inInclusiveRange(1000, 100 << 10));
    }
  });

  for (final id in designs.keys) {
    test('$id: layouts, placeholders, theme, alt text, and nothing from outside', () {
      final zip = open(id);
      final design = designs[id]!();
      expect(File('templates/$id.pptx').lengthSync(), lessThan(300 << 10));
      final names = zip.names.toList();
      expect(names.where((n) => n.contains('vbaProject') || n.contains('activeX') || n.contains('oleObject')), isEmpty);
      for (final n in names.where((n) => n.endsWith('.rels'))) {
        expect(zip.text(n), isNot(contains('TargetMode="External"')), reason: n);
      }

      final layouts = [for (var i = 1; i <= 8; i++) zip.text('ppt/slideLayouts/slideLayout$i.xml')!];
      expect([for (final l in layouts) RegExp('<p:cSld name="([^"]*)"').firstMatch(l)![1]], layoutNames);
      expect(names.where((n) => n.startsWith('ppt/slideMasters/slideMaster')), hasLength(1));
      List<String> places(String xml) => [for (final m in RegExp(r'<p:ph\b([^>]*)/>').allMatches(xml)) RegExp('type="([^"]*)"').firstMatch(m[1]!)?[1] ?? 'obj'];
      expect(places(layouts[cover]), ['ctrTitle', 'subTitle']);
      expect(places(layouts[pointsLayout]).length, greaterThanOrEqualTo(3));
      expect(places(layouts[chartLayout]), containsAll(['title', 'chart']));
      expect(places(layouts[twoColumns]), ['title', 'body', 'body']);
      expect(places(layouts[statement]), ['title', 'body']);
      expect(places(layouts[titleOnly]), ['title']);
      expect(places(layouts[blank]), isEmpty);
      expect(places(layouts[pictureLayout]), containsAll(['title', 'pic', 'body']));

      final xml = zip.text('ppt/theme/theme1.xml')!;
      final colours = [for (final m in RegExp('<a:clrScheme.*?</a:clrScheme>').firstMatch(xml)![0]!.split('srgbClr val="').skip(1)) m.substring(0, 6)];
      expect(colours, [for (final c in design.theme.scheme) c.substring(1).toUpperCase()]);
      expect(xml, contains('<a:majorFont><a:latin typeface="${design.theme.major}"/>'));
      expect(xml, contains('<a:minorFont><a:latin typeface="${design.theme.minor}"/>'));

      final slides = zip.slides();
      expect(slides, hasLength(6));
      for (final slide in slides) {
        final s = zip.text(slide)!;
        expect(places(s), contains(anyOf('title', 'ctrTitle')), reason: '$slide has a title');
        // A chart is described, a shape that only decorates says so.
        for (final m in RegExp(r'<p:graphicFrame>.*?</p:cNvPr>|<p:graphicFrame>.*?<p:cNvPr [^>]*/>').allMatches(s)) {
          expect(m[0], contains('descr="Chart:'), reason: slide);
        }
      }
      for (final l in layouts) {
        for (final m in RegExp(r'<p:sp>.*?</p:sp>').allMatches(l)) {
          if (!m[0]!.contains('<p:ph')) expect(m[0], contains('adec:decorative'));
        }
      }
      // A chart with its sheet, for "Edit data".
      final charts = names.where((n) => RegExp(r'^ppt/charts/chart\d+\.xml$').hasMatch(n)).toList();
      expect(charts, hasLength(1));
      expect(zip.text(charts.single), contains('<c:externalData '));
      expect(names, contains('ppt/embeddings/chart1.xlsx'));
    });

    test('$id is what tool/templates.dart writes', () {
      final made = Zip.read(write(designs[id]!()))!, kept = open(id);
      expect(kept.names.toList(), made.names.toList());
      for (final n in made.names) {
        expect(kept.data(n), made.data(n), reason: '$n: run dart run tool/templates.dart');
      }
    });
  }

  group('with the engine', () {
    final dir = Directory.systemTemp.createTempSync('foundry-templates');
    tearDownAll(() => dir.deleteSync(recursive: true));

    for (final id in designs.keys) {
      test('$id: new has no name and leaves the file; saved and opened again it is whole', () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final spec = EngineSpec(binary: binary.absolute.path);
        final file = File('templates/$id.pptx');
        final before = file.readAsBytesSync(), changed = file.lastModifiedSync();
        var s = await DocSession.open(spec, kind: DocKind.slides, template: file.path);
        final saved = '${dir.path}/$id.pptx';
        try {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          expect(s.path, isNull);
          expect(s.original, isNull);
          expect(s.title, 'Untitled presentation');
          expect(s.modified, isFalse);
          expect(s.parts, hasLength(6));
          expect(await s.save(saved), isNull);
        } finally {
          await s.close();
        }
        expect(file.readAsBytesSync(), before);
        expect(file.lastModifiedSync(), changed);
        // LibreOffice writes charts without their sheets, here as anywhere.
        final lost = losses(inventory(before)!, inventory(File(saved).readAsBytesSync())!);
        expect(lost.where((l) => l != 'the data sheets inside charts'), isEmpty);
        final zip = Zip.read(File(saved).readAsBytesSync())!;
        expect(zip.names.where((n) => RegExp(r'slideLayouts/slideLayout\d+\.xml$').hasMatch(n)), hasLength(8));
        s = await DocSession.open(spec, source: saved);
        try {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          expect(s.parts, hasLength(6));
        } finally {
          await s.close();
        }
      }, skip: noEngine, timeout: const Timeout(Duration(minutes: 3)));
    }
  });

  testWidgets('a template\'s card is reached by keyboard, is named, and opens untitled', (tester) async {
    tester.view.physicalSize = const Size(1400, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    Future<void> wait(int ms) async {
      await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump(const Duration(milliseconds: 200));
    }

    final recent = Recent.list();
    await tester.pumpWidget(FoundryApp(args: const ['--slides'], engine: EngineSpec.find()));
    for (var i = 0; i < 50 && find.bySemanticsLabel('Aurora').evaluate().isEmpty; i++) {
      await wait(100);
    }
    for (final name in ['Aurora', 'Ledger']) {
      expect(find.bySemanticsLabel(name), findsOneWidget);
    }
    // Tab goes along to the card, Enter opens it.
    bool onAurora() {
      // The card itself: not something that holds every card.
      final at = FocusManager.instance.primaryFocus?.context;
      if (at == null) return false;
      bool holds(String name) => find.descendant(of: find.byElementPredicate((e) => e == at), matching: find.text(name)).evaluate().isNotEmpty;
      return holds('Aurora') && !holds('Swiss');
    }

    for (var i = 0; i < 40 && !onAurora(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(onAurora(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    for (var i = 0; i < 300 && find.text('Untitled presentation').evaluate().isEmpty; i++) {
      await wait(100);
    }
    expect(find.text('Untitled presentation'), findsWidgets);
    expect(Recent.list(), recent);
    await wait(1500);
    await tester.pumpWidget(const SizedBox());
    await wait(1500);
    semantics.dispose();
  }, skip: noEngine != false);
}
