import 'package:foundry/doc/themes.dart';
import 'package:foundry/doc/smartart.dart';
import 'package:foundry/doc/media.dart';
import 'dart:async';
// Showpiece's own work, through real engines: transitions kept and chosen,
// followed through moving, undo and saving. Needs FOUNDRY_ENGINE.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Offset;

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';

import '../tool/corpus.dart';
import 'apart.dart';

const fromFile = [
  '<p:transition spd="med"><p:fade/></p:transition>',
  '<p:transition spd="fast" advClick="0" advTm="4000"><p:cut/></p:transition>',
  '<mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"><mc:Choice xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main" Requires="p14"><p:transition spd="slow" p14:dur="1250"><p14:flip dir="l"/></p:transition></mc:Choice><mc:Fallback><p:transition spd="slow"><p:fade/></p:transition></mc:Fallback></mc:AlternateContent>',
  '<p:transition><p:cover dir="rd"/></p:transition>',
];

/// The corpus presentation with those four transitions, and words that tell
/// its slides apart.
void deckFile_(String path) {
  pptx(path);
  final zip = Zip.read(File(path).readAsBytesSync())!;
  for (final (i, name) in zip.slides().indexed) {
    final xml = zip.text(name)!.replaceAll(RegExp(r'<p:transition.*?</p:transition>|<p:timing>.*?</p:timing>', dotAll: true), '');
    zip.write(name, xml.replaceFirst('</p:cSld>', '</p:cSld>${fromFile[i]}'));
  }
  File(path).writeAsBytesSync(zip.bytes());
}

/// The effects in a saved file, in order.
List<String?> effects(String path) {
  final zip = Zip.read(File(path).readAsBytesSync())!;
  return [for (final s in zip.slides()) transitionOf(zip.text(s)!)?.effect];
}

void main() {
  apart();
  final engine = Platform.environment['FOUNDRY_ENGINE'];

  test('a transition is read, written and put at its place', () {
    const slide = '<p:sld xmlns:p="x"><p:cSld><p:spTree/></p:cSld><p:clrMapOvr/><p:timing/></p:sld>';
    for (final xml in fromFile) {
      final t = transitionOf(slide.replaceFirst('<p:timing/>', '$xml<p:timing/>'))!;
      final again = withTransition(slide, t);
      expect(again.indexOf('<p:clrMapOvr/>'), lessThan(again.indexOf('p:transition')));
      expect(again.lastIndexOf('p:transition'), lessThan(again.indexOf('<p:timing/>')));
      expect(transitionOf(again)!.effect, t.effect);
      expect(withTransition(again, null), slide);
    }
    expect(transitionOf(slide), isNull);
    expect(transitionOf(slide.replaceFirst('<p:timing/>', '<p:transition spd="slow"></p:transition><p:timing/>')), isNull);
    const made = Transition('push', options: {'dir': 'r'}, milliseconds: 900);
    final back = transitionOf(withTransition(slide, made))!;
    expect((back.effect, back.options['dir'], back.time.inMilliseconds, back.speed), ('push', 'r', 900, 'slow'));
  });

  group('through the engine', skip: engine == null ? 'FOUNDRY_ENGINE is not set' : null, () {
    late Directory dir;
    late DocSession s;
    setUp(() async {
      dir = Directory.systemTemp.createTempSync('foundry-show-');
      deckFile_('${dir.path}/in.pptx');
      s = await DocSession.open(EngineSpec.find(), source: '${dir.path}/in.pptx');
      while (s.parts.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await s.settled();
    });
    tearDown(() async {
      await s.close();
      dir.deleteSync(recursive: true);
    });

    Future<List<String?>> saved([String name = 'out.pptx']) async {
      expect(await s.save('${dir.path}/$name'), isNull);
      return effects('${dir.path}/$name');
    }

    test('every kind in the file is saved as it was, and no loss is told', () async {
      expect((await s.losses)!.where((l) => l.contains('transition')), isEmpty);
      expect(await saved(), ['fade', 'cut', 'flip', 'cover']);
      final zip = Zip.read(File('${dir.path}/out.pptx').readAsBytesSync())!;
      expect(zip.text(zip.slides()[1]), contains('advClick="0" advTm="4000"'));
    });

    test('a chosen one is undone and redone, and undone after saving', () async {
      await s.setTransition([1], const Transition('wipe', options: {'dir': 'd'}, milliseconds: 800));
      await s.stepBack();
      await s.stepBack(redo: true);
      await s.settled();
      expect(await saved(), ['fade', 'wipe', 'flip', 'cover']);
      // Past what saving left in LibreOffice's list: no slide appears.
      await s.stepBack();
      await s.settled();
      expect(s.parts.length, 4);
      expect(await saved(), ['fade', 'cut', 'flip', 'cover']);
      await s.setTransition([1], null);
      expect(await saved(), ['fade', null, 'flip', 'cover']);
      await s.stepBack();
      await s.settled();
      expect(await saved(), ['fade', 'cut', 'flip', 'cover']);
    });

    test('for all slides at once, undone at once', () async {
      await s.setTransition([0, 1, 2, 3], const Transition('dissolve'));
      expect(await saved(), List.filled(4, 'dissolve'));
      await s.stepBack();
      await s.settled();
      expect(await saved(), ['fade', 'cut', 'flip', 'cover']);
    });

    test('it moves, goes and comes back with its slide', () async {
      s.setPart(0);
      s.run('.uno:MovePageDown');
      await s.settled();
      expect(await saved(), ['cut', 'fade', 'flip', 'cover']);
      s.setPart(2);
      s.run('.uno:DeletePage');
      await s.settled();
      expect(await saved(), ['cut', 'fade', 'cover']);
      await s.stepBack();
      await s.settled();
      expect(await saved(), ['cut', 'fade', 'flip', 'cover']);
    });

    test('a dragged slide takes its transition with it, and one undo puts it back', () async {
      await s.moveSlide(0, 2);
      expect(s.part, 2);
      expect(await saved(), ['cut', 'flip', 'fade', 'cover']);
      await s.stepBack();
      await s.settled();
      expect(await saved(), ['fade', 'cut', 'flip', 'cover']);
    });

    test('SmartArt goes into the file, comes back, and takes changed words', () async {
      await s.close();
      s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
      await s.settled();
      for (final kind in smartKinds.keys) {
        s.run('.uno:InsertPage');
        await s.settled();
        final items = smartItems(kind == 'Hierarchy' ? 'Boss\n  Ann\n    Cy\n  Ben' : 'Plan\nBuild\nShip');
        s.engine.paste({'application/x-openoffice-drawing;windows_formatname="Drawing Format"': smartPaste(kind, items, 20, 11, '$smartName${smartKinds[kind]}-t')});
        await s.settled();
      }
      final dir = Directory.systemTemp.createTempSync('smart');
      expect(await s.save('${dir.path}/a.pptx'), isNull);
      Map<String, String> read(String path) {
        final zip = Zip.read(File(path).readAsBytesSync())!;
        return {for (final n in zip.names.where((n) => n.startsWith('ppt/diagrams/') || n.startsWith('ppt/slides/s'))) n: zip.text(n)!};
      }

      final first = read('${dir.path}/a.pptx');
      expect(first.keys.where((n) => n.contains('diagrams/data')), hasLength(4));
      expect(first.values.where((x) => x.contains('<dgm:relIds')), hasLength(4));
      // Hierarchy: Boss over Ann and Ben, Cy under Ann; lines are not items.
      final tree = first.values.firstWhere((x) => x.contains('layout/hierarchy1') && x.contains('<dgm:cxnLst>'));
      expect([for (final m in RegExp(r'srcId="(\d+)" destId="(\d+)"').allMatches(tree)) '${m[1]}>${m[2]}'], ['0>1', '1>2', '2>3', '1>4']);
      await s.close();
      s = await DocSession.open(EngineSpec.find(), source: '${dir.path}/a.pptx');
      await s.settled();
      expect(await s.save('${dir.path}/b.pptx'), isNull);
      final second = read('${dir.path}/b.pptx');
      expect(second.values.where((x) => x.contains('<dgm:relIds')), hasLength(4));
      // A new presentation's footer text is told as lost with or without SmartArt.
      expect((await s.losses)!.where((l) => l != 'some text (Footer)'), isEmpty);
      dir.deleteSync(recursive: true);
    });

    test('changed words reach the diagram, more shapes make it a new one', () {
      const node = '<p:sp><p:nvSpPr><p:cNvPr id="9" name=""/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="10" y="20"/><a:ext cx="5" cy="5"/></a:xfrm>'
          '<a:prstGeom prst="rect"/></p:spPr><p:txBody><a:p><a:r><a:t>New</a:t></a:r></a:p></p:txBody></p:sp>';
      const slide = '<p:sld><p:cSld><p:spTree><p:grpSp><p:nvGrpSpPr><p:cNvPr id="4" name="fndKeep-0-slide1"/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="10" y="20"/><a:ext cx="5" cy="5"/></a:xfrm></p:grpSpPr>$node</p:grpSp></p:spTree></p:cSld></p:sld>';
      final dir = Directory.systemTemp.createTempSync('words');
      writeZip('${dir.path}/a.pptx', {'[Content_Types].xml': '<Types></Types>', 'ppt/slides/slide1.xml': slide});
      final zip = Zip.read(File('${dir.path}/a.pptx').readAsBytesSync())!;
      final kept = KeptDiagram(
          '<p:graphicFrame><p:cNvPr id="4" name="d"/><p:xfrm></p:xfrm><dgm:relIds r:dm="a"/></p:graphicFrame>',
          {'data': '<a:t>Old</a:t><dsp:dataModelExt relId="x"/>', 'layout': 'L', 'quickStyle': 'Q', 'colors': 'C', 'drawing': '<a:t>Old</a:t>'},
          ['Old']);
      wrapDiagrams(zip, 'ppt/slides/slide1.xml', {'fndKeep-0-slide1': kept});
      expect(zip.text('ppt/diagrams/data1.xml'), contains('<a:t>New</a:t>'));
      expect(zip.text('ppt/diagrams/layout1.xml'), 'L');
      expect(zip.text('ppt/slides/slide1.xml'), contains('<p:xfrm><a:off x="10" y="20"/><a:ext cx="5" cy="5"/></p:xfrm>'));
      dir.deleteSync(recursive: true);
    });

    test('a theme colours the masters and the file, and is undone in its turn', () async {
      await s.close();
      s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
      await s.settled();
      final dir = Directory.systemTemp.createTempSync('theme');
      Future<(bool, String)> saved() async {
        expect(await s.save('${dir.path}/a.pptx'), isNull);
        final zip = Zip.read(File('${dir.path}/a.pptx').readAsBytesSync())!;
        return (zip.text('ppt/slideMasters/slideMaster1.xml')!.contains('<a:srgbClr val="14213D"/>'), RegExp('clrScheme name="([^"]*)"').firstMatch(zip.text('ppt/theme/theme1.xml')!)![1]!);
      }

      await s.applyTheme('Midnight');
      await s.applyTheme('Paper');
      expect((await saved()).$2, 'Paper');
      await s.stepBack();
      expect(await saved(), (true, 'Midnight'));
      await s.stepBack();
      expect((await saved()).$1, isFalse);
      await s.stepBack(redo: true);
      expect(await saved(), (true, 'Midnight'));
      await s.close();
      s = await DocSession.open(EngineSpec.find(), source: '${dir.path}/a.pptx');
      await s.settled();
      expect(await saved(), (true, 'Midnight'));
      dir.deleteSync(recursive: true);
    });

    test('undo takes back a transition, a shape, its words and its entrance', () async {
      await s.close();
      s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
      await s.settled();
      Future<void> rest() async {
        await Future<void>.delayed(const Duration(milliseconds: 800));
        await s.settled();
      }

      Future<(String?, int, int)> now() async {
        final left = (await s.api([
          {'call': ['doc', 'getUndoManager'], 'let': 'u'},
          {'call': ['u', 'getAllUndoActionTitles'], 'let': 't'},
          {'out': {r'$ref': 't'}},
        ])).single as List;
        return (s.transitionAt(0)?.effect, left.length, (await s.step('anim.list', const [], false)).length);
      }

      await s.setTransition([0], const Transition('wipe'));
      await rest();
      s.run('.uno:BasicShapes.rectangle');
      await rest();
      for (final c in 'hi'.codeUnits) {
        s.engine.key(0, c, 0);
        s.engine.key(1, c, 0);
      }
      await rest();
      s.engine.key(0, 0, 1281);
      s.engine.key(1, 0, 1281);
      await rest();
      await s.step('anim.add', ['appear']);
      await rest();
      expect(await now(), ('wipe', 4, 1));
      for (final want in [('wipe', 3, 0), ('wipe', 2, 0), ('wipe', 1, 0), (null, 0, 0)]) {
        await s.stepBack();
        await rest();
        expect(await now(), want);
      }
      for (final want in [('wipe', 1, 0), ('wipe', 2, 0), ('wipe', 3, 0), ('wipe', 4, 1)]) {
        await s.stepBack(redo: true);
        await rest();
        expect(await now(), want);
      }
    });

    test('the slide master reaches the file and the slides, logo and all, and is undone', () async {
      await s.close();
      s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
      await s.settled();
      final dir = Directory.systemTemp.createTempSync('master');
      File('${dir.path}/logo.png').writeAsBytesSync(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGP4z8DwHwqYGBgYAAAj/wL+hkpAsQAAAABJRU5ErkJggg=='));
      Future<(String, String, List<String>)> saved() async {
        expect(await s.save('${dir.path}/a.pptx'), isNull);
        final zip = Zip.read(File('${dir.path}/a.pptx').readAsBytesSync())!;
        final slide = zip.text('ppt/slides/slide1.xml')!;
        return (zip.text('ppt/slideMasters/slideMaster1.xml')!, zip.text('ppt/slideLayouts/slideLayout1.xml')!, [for (final m in RegExp(r'<a:off x="\d+" y="\d+"/>').allMatches(slide)) m[0]!]);
      }

      final plain = await saved();
      await s.addLogo('${dir.path}/logo.png', const [-0.03, 0.03, 0.12]);
      final was = (await s.masterLooks()).first;
      await s.changeMaster(MasterLook(1, 0x102030, 0xffcc00, 0xeeeeee, 'Caladea', 'Carlito',
          titleBox: [was.titleBox![0], 14000, was.titleBox![2], was.titleBox![3]], bodyBox: was.bodyBox));
      final made = await saved();
      // The logo: a ninth of the width or so, at the top right.
      final logo = RegExp('<p:pic>.*?<a:off x="(\\d+)" y="(\\d+)"/><a:ext cx="(\\d+)"', dotAll: true).firstMatch(made.$1)!;
      expect(int.parse(logo[1]!), greaterThan(8000000));
      expect(int.parse(logo[2]!), lessThan(600000));
      expect(int.parse(logo[3]!), lessThan(1500000));
      expect(made.$1, allOf(contains('<p:pic>'), contains('val="102030"'), contains('val="FFCC00"'), contains('typeface="Cambria"')));
      // The title's place: in the master, its layout, and the slide.
      final y = RegExp('y="5040000"');
      expect(y.hasMatch(made.$1), isTrue);
      expect(y.hasMatch(made.$2), isTrue);
      expect(y.hasMatch(made.$3.join()), isTrue);
      await s.stepBack();
      expect((await saved()).$3, plain.$3);
      await s.stepBack(redo: true);
      expect((await saved()).$1, contains('val="102030"'));
      await s.close();
      s = await DocSession.open(EngineSpec.find(), source: '${dir.path}/a.pptx');
      await s.settled();
      final again = await saved();
      expect(again.$1, allOf(contains('<p:pic>'), contains('val="102030"')));
      expect(y.hasMatch(again.$3.join()), isTrue);
      dir.deleteSync(recursive: true);
    });

    test('what is inserted lands in the middle, inside the slide, on 16:9 and 4:3', () async {
      final dir = Directory.systemTemp.createTempSync('place');
      File('${dir.path}/p.png').writeAsBytesSync(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGP4z8DwHwqYGBgYAAAj/wL+hkpAsQAAAABJRU5ErkJggg=='));
      final made = await Process.run('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc=size=320x240:rate=10:duration=1', '-pix_fmt', 'yuv420p', '${dir.path}/v.mp4']);
      expect(made.exitCode, 0);
      for (final (wide, high) in [(28000, 15750), (25400, 19050)]) {
        await s.close();
        s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
        await s.settled();
        s.run('.uno:AttributePageSize', {'AttributePageSize.Width': ('long', wide), 'AttributePageSize.Height': ('long', high)});
        await s.settled();
        final inserts = <String, Future<int?> Function()>{
          'chart': () => s.insertPlaced(() async {
                s.run('.uno:InsertObjectChart');
                await Future<void>.delayed(const Duration(milliseconds: 1500));
                s.engine.key(0, 0, 1281);
                s.engine.key(1, 0, 1281);
              }, 'box'),
          'table': () => s.insertPlaced(() => s.run('.uno:InsertTable', {'Columns': ('long', 3), 'Rows': ('long', 3)}), 'wide'),
          'picture': () async {
            final url = await s.bring('${dir.path}/p.png');
            return s.insertPlaced(() => s.run('.uno:InsertGraphic', {'FileName': ('string', url)}));
          },
          'video': () async {
            final url = await s.bring('${dir.path}/v.mp4');
            return s.insertPlaced(() => s.run('.uno:InsertAVMedia', {'URL': ('string', url), 'IsLink': ('boolean', false)}));
          },
          'smartart': () => s.insertPlaced(() => s.engine.paste({'application/x-openoffice-drawing;windows_formatname="Drawing Format"': smartPaste('Basic process', smartItems('A\nB\nC'), wide * 0.0006, high * 0.0006, '${smartName}process1-p')}), 'box'),
        };
        for (final entry in inserts.entries) {
          s.run('.uno:InsertPage');
          await s.settled();
          final n = await entry.value();
          await s.settled();
          expect(n, isNotNull, reason: entry.key);
          final got = await s.api([
            {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
            {'call': ['page', 'getByIndex', n!], 'let': 'shape'},
            {'call': ['shape', 'getPosition'], 'let': 'p'},
            {'call': ['shape', 'getSize'], 'let': 's'},
            {'out': {r'$ref': 'p'}},
            {'out': {r'$ref': 's'}},
          ]);
          final at = got[0] as Map, size = got[1] as Map;
          final x = at['X'] as int, y = at['Y'] as int, w = size['Width'] as int, h = size['Height'] as int;
          final why = '${entry.key} on ${wide}x$high: $x,$y ${w}x$h';
          expect(x >= 0 && y >= 0 && x + w <= wide && y + h <= high, isTrue, reason: why);
          expect((x + w / 2 - wide / 2).abs(), lessThan(wide * 0.03), reason: why);
          expect((y + h / 2 - high / 2).abs(), lessThan(high * 0.05), reason: why);
          // A picture or a video keeps its shape, so may be less wide.
          final least = entry.key == 'picture' || entry.key == 'video' ? 0.35 : 0.55;
          expect(w / wide, inInclusiveRange(least, 0.65), reason: why);
        }
      }
      dir.deleteSync(recursive: true);
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('a picked shape stays picked while another slide is drawn small', () async {
      s.run('.uno:InsertPage');
      await s.settled();
      s.run('.uno:BasicShapes.rectangle');
      await s.settled();
      await s.drawSlide(0, 280, 158);
      expect(await s.step('anim.add', ['appear'], false), isNotNull);
      expect(await s.step('anim.list', const [], false), hasLength(1));
    });

    test('an empty box and its "Click to add" are not drawn for people', () async {
      await s.close();
      s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
      await s.settled();
      await s.drawSlide(0, 320, 180);
      final pixels = (await s.thumbnails[0]!.toByteData())!.buffer.asUint8List();
      expect(s.thumbnails[0]!.width, 320);
      expect(pixels.indexed.where((p) => p.$1 % 4 != 3 && p.$2 != 255), isEmpty, reason: 'a new slide is blank');
      expect(s.modified, isFalse);
      // Nor on paper: print gets the same PDF.
      expect(await s.engine.save('print.pdf', 'pdf'), isNull);
      final text = await Process.run('pdftotext', ['${s.recovery.directory.path}/print.pdf', '-']);
      expect(text.exitCode, 0);
      expect(text.stdout, isNot(contains('Click to add')));
    });

    test('speaker notes go with their slide, into the file, and can be undone', () async {
      await s.close();
      s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
      await s.settled();
      Future<String> notes(int i) async => (await s.step('notes.get', [i], false)).single;
      expect(await notes(0), '', reason: 'the prompt is not notes');
      await s.step('notes.set', [0, 'Say hello\nThen wave']);
      s.run('.uno:InsertPage');
      await s.settled();
      await s.step('notes.set', [1, 'The second']);
      // Duplicated and moved, they go along.
      s.setPart(0);
      s.run('.uno:DuplicatePage');
      await s.settled();
      expect(await notes(1), 'Say hello\nThen wave');
      await s.moveSlide(2, 0);
      await s.settled();
      expect([await notes(0), await notes(1)], ['The second', 'Say hello\nThen wave']);
      await s.step('notes.set', [0, 'Changed']);
      await s.stepBack();
      expect(await notes(0), 'The second');
      await s.stepBack(redo: true);
      expect(await notes(0), 'Changed');
      final out = '${s.recovery.directory.path}/kept.pptx';
      expect(await s.save(out), isNull);
      final zip = Zip.read(File(out).readAsBytesSync())!;
      final kept = [for (final n in zip.names) if (n.startsWith('ppt/notesSlides/') && n.endsWith('.xml')) zip.text(n)!].join();
      expect(kept, allOf(contains('Changed'), contains('Say hello'), contains('Then wave'), isNot(contains('Click to add'))));
      expect((await s.show()).map((i) => i.notes), ['Changed', 'Say hello\nThen wave', 'Say hello\nThen wave']);
    });

    test('from typing in the title, a click on an empty part of the text box moves the typing there', () async {
      await s.close();
      s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
      await s.settled();
      Future<void> wait([int ms = 700]) => Future<void>.delayed(Duration(milliseconds: ms));
      Future<List<Object?>> box(int n, String get) => s.api([
            {'call': ['controller', 'getCurrentPage'], 'let': 'page'},
            {'call': ['page', 'getByIndex', n], 'let': 'shape'},
            {'call': ['shape', get], 'let': 'v'},
            {'out': {r'$ref': 'v'}},
          ]);
      // As the view does a click: LibreOffice's, then ours.
      Future<void> click(double x, double y) async {
        final at = Offset(x * 1440 / 2540, y * 1440 / 2540);
        for (final type in [0, 1]) {
          s.engine.mouse(type, at.dx.round(), at.dy.round(), 1, 1, 0);
        }
        await s.clickedSlide(at);
      }

      for (final (fx, fy) in [(0.5, 0.5), (0.95, 0.05), (0.05, 0.95)]) {
        s.run('.uno:InsertPage');
        await s.settled();
        final spots = <(double, double)>[];
        for (var n = 0; n < 2; n++) {
          final at = (await box(n, 'getPosition')).single as Map, size = (await box(n, 'getSize')).single as Map;
          final (px, py) = n == 0 ? (0.5, 0.5) : (fx, fy);
          spots.add(((at['X'] as int) + (size['Width'] as int) * px, (at['Y'] as int) + (size['Height'] as int) * py));
        }
        await click(spots[0].$1, spots[0].$2);
        await wait();
        s.engine.key(0, 'a'.codeUnitAt(0), 512);
        s.engine.key(1, 'a'.codeUnitAt(0), 512);
        await wait();
        await click(spots[1].$1, spots[1].$2);
        await wait();
        s.engine.key(0, 'b'.codeUnitAt(0), 513);
        s.engine.key(1, 'b'.codeUnitAt(0), 513);
        await wait();
        s.endTyping();
        await wait();
        expect([(await box(0, 'getString')).single, (await box(1, 'getString')).single], ['a', 'b'], reason: 'click at $fx, $fy');
      }
    });

    test('a new presentation keeps them too, and opened again', () async {
      await s.close();
      s = await DocSession.open(EngineSpec.find(), kind: DocKind.slides);
      while (s.parts.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      s.run('.uno:InsertPage');
      await s.settled();
      await s.setTransition([1], const Transition('split', options: {'orient': 'vert'}, milliseconds: 1200));
      expect(await saved(), [null, 'split']);
      await s.close();
      s = await DocSession.open(EngineSpec.find(), source: '${dir.path}/out.pptx');
      while (s.parts.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await s.settled();
      expect(s.transitionAt(1)?.options['orient'], 'vert');
      expect(await saved('again.pptx'), [null, 'split']);
    });
  });

  test('a video in a saved file is found, placed, and plays', () async {
    final dir = Directory.systemTemp.createTempSync('media');
    final clip = '${dir.path}/clip.mp4';
    final made = Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'testsrc=size=160x90:rate=10', '-t', '1', '-pix_fmt', 'yuv420p', clip]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final xml = '<p:sld><p:cSld><p:spTree><p:pic><p:nvPicPr><p:nvPr><a:videoFile r:link="rId7"/></p:nvPr></p:nvPicPr>'
        '<p:spPr><a:xfrm><a:off x="1000" y="2000"/><a:ext cx="5000" cy="3000"/></a:xfrm></p:spPr></p:pic></p:spTree></p:cSld></p:sld>';
    writeZip('${dir.path}/a.pptx', {
      'ppt/presentation.xml': '<p:presentation><p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst><p:sldSz cx="10000" cy="10000"/></p:presentation>',
      'ppt/_rels/presentation.xml.rels': '<Relationships><Relationship Id="rId1" Target="slides/slide1.xml"/></Relationships>',
      'ppt/slides/slide1.xml': xml,
      'ppt/slides/_rels/slide1.xml.rels': '<Relationships><Relationship Id="rId7" Type="x/video" Target="../media/media1.mp4"/></Relationships>',
    });
    // The media itself, which is not text.
    final zip = Zip.read(File('${dir.path}/a.pptx').readAsBytesSync())!..write('ppt/media/media1.mp4', '');
    var bytes = zip.bytes();
    var media = slideShow(bytes).single.media.single;
    expect([media.left, media.top, media.width, media.height, media.video], [0.1, 0.2, 0.5, 0.3, true]);
    media = SlideMedia(0, 0, 1, 1, true, File(clip).readAsBytesSync());
    var frames = 0;
    final done = Completer<void>();
    final player = MediaPlayer(media, dir, width: 160, height: 90, onFrame: (f) {
      expect(f.length, 160 * 90 * 4);
      frames++;
    }, onEnd: done.complete);
    unawaited(player.start());
    await done.future.timeout(const Duration(seconds: 30));
    player.stop();
    expect(frames, inInclusiveRange(9, 11));
    dir.deleteSync(recursive: true);
  });

  test('a zip written again holds what it held', () {
    final dir = Directory.systemTemp.createTempSync('foundry-zip-');
    pptx('${dir.path}/a.pptx');
    final bytes = File('${dir.path}/a.pptx').readAsBytesSync();
    final zip = Zip.read(bytes)!..write('ppt/new.xml', '<a>é</a>');
    final again = unzip(zip.bytes())!;
    for (final e in unzip(bytes)!.entries) {
      expect(again[e.key], e.value, reason: e.key);
    }
    expect(utf8.decode(again['ppt/new.xml']!), '<a>é</a>');
    final list = File('${dir.path}/b.zip')..writeAsBytesSync(zip.bytes());
    expect(Process.runSync('unzip', ['-t', list.path]).exitCode, 0);
    dir.deleteSync(recursive: true);
  });
}
