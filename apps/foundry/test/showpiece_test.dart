// Showpiece's own work, through real engines: transitions kept and chosen,
// followed through moving, undo and saving. Needs FOUNDRY_ENGINE.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/transitions.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';

import '../tool/corpus.dart';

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
