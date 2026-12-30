// What the first tester found: the signature on comments and changes, the
// tools for a picture, solid dialogs and the spelling language. The engine
// part needs FOUNDRY_ENGINE.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:foundry/doc/author.dart';
import 'package:foundry/doc/language.dart';
import 'package:foundry/doc/objects.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/ui/dialogs.dart';
import 'package:foundry/ui/file_picker.dart';
import 'package:foundry/ui/object_tools.dart';

import 'apart.dart';

const _pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKCAIAAAACUFjqAAAAFElEQVR4nGP8z4APMOGVHbHSAEEsAAGfAR2lQ2Q4AAAAAElFTkSuQmCC';

Future<void> pause([int ms = 500]) => Future<void>.delayed(Duration(milliseconds: ms));

void type(DocSession s, String words) {
  for (final ch in words.codeUnits) {
    s.engine.key(0, ch, 0);
    s.engine.key(1, ch, 0);
  }
  s.touched();
}

/// Every part of a saved file whose name matches, as one string.
String parts(String path, String pattern) {
  final zip = Zip.read(File(path).readAsBytesSync())!;
  return [for (final n in zip.names) if (RegExp(pattern).hasMatch(n)) zip.text(n)!].join('\n');
}

void main() {
  apart();
  test('the menu for a picture keeps only what works', () {
    final menu = <Object?>[
      {'type': 'command', 'command': '.uno:Cut', 'text': 'Cut'},
      {'type': 'command', 'command': '.uno:ExternalEdit', 'text': 'Edit with External Tool'},
      {'type': 'separator'},
      {'type': 'menu', 'text': 'Arrange', 'menu': [{'type': 'command', 'command': '.uno:BringToFront'}]},
      {'type': 'menu', 'text': 'Anchor', 'menu': [{'type': 'command', 'command': '.uno:SetAnchorToPage'}]},
    ];
    final kept = objectMenu(menu).cast<Map>();
    expect([for (final m in kept) m['command'] ?? m['text'] ?? m['type']], ['.uno:Cut', 'separator', 'Arrange']);
  });

  test('a name typed with its ending gets no second one', () {
    expect(oneExtension('/a/x.pdf.pdf', ['pdf']), '/a/x.pdf');
    expect(oneExtension('/a/x.odt.docx', ['docx', 'odt']), '/a/x.odt');
    expect(oneExtension('/a/v1.2.pdf', ['pdf']), '/a/v1.2.pdf');
    expect(oneExtension('/a.pdf/x.pdf', ['pdf']), '/a.pdf/x.pdf');
  });

  test('new documents get a language that can be checked', () {
    expect(preferredLanguage(system: 'en-IN', installed: ['en-GB', 'en-US']), 'en-GB');
    expect(preferredLanguage(system: 'en-IN', installed: ['en-US']), 'en-US');
    expect(preferredLanguage(system: 'de-AT', installed: ['de-DE', 'en-US']), 'de-DE');
    expect(preferredLanguage(system: 'fr-FR', installed: ['en-US']), 'fr-FR');
    expect(systemLanguage({'LANG': 'en_IN.UTF-8'}), 'en-IN');
    expect(systemLanguage({'LANG': 'C'}), 'en-US');
  });

  testWidgets('a dialog lets nothing show through', (tester) async {
    final p = ForgePalette.current();
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return TextButton(onPressed: () => showForge<void>(context, p, title: 'T', body: const Text('b')), child: const Text('go'));
    })));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(tester.widget<Dialog>(find.byType(Dialog)).backgroundColor!.a, 1.0);
  });

  final engine = Platform.environment['FOUNDRY_ENGINE'];
  group('through the engine', skip: engine == null ? 'FOUNDRY_ENGINE is not set' : null, () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('foundry-try-'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<DocSession> blank(DocKind kind) async {
      final s = await DocSession.open(EngineSpec.find(), kind: kind);
      await pause();
      return s;
    }

    Future<String> saved(DocSession s, String name) async {
      expect(await s.save('${dir.path}/$name'), isNull);
      return '${dir.path}/$name';
    }

    test('comments and changes carry the chosen name, in all three apps', () async {
      saveAuthor('Ada Lovelace');
      for (final (kind, ext) in const [(DocKind.text, 'docx'), (DocKind.sheet, 'xlsx'), (DocKind.slides, 'pptx')]) {
        final s = await blank(kind);
        s.run('.uno:InsertAnnotation', {'Text': ('string', 'a note')});
        await pause(900);
        if (kind == DocKind.text) {
          s.leaveComment();
          s.run('.uno:TrackChanges');
          type(s, 'tracked words');
          await pause(900);
        }
        final xml = parts(await saved(s, 'a.$ext'), r'(comments|document|comment\d|commentAuthors|core)[^/]*\.xml$');
        expect(xml, contains('Ada Lovelace'), reason: ext);
        expect(xml, isNot(anyOf(contains('"You"'), contains('>You<'), contains('Unknown Author'))), reason: ext);
        await s.close();
      }
    });

    test('a changed name signs what is written after it, and none says Author', () async {
      saveAuthor('');
      final s = await blank(DocKind.text);
      s.run('.uno:TrackChanges');
      type(s, 'first ');
      await pause(700);
      saveAuthor('Grace Hopper');
      s.sign();
      type(s, 'second');
      await pause(900);
      final xml = parts(await saved(s, 'b.docx'), r'word/document\.xml');
      expect(xml, contains('w:author="Author"'));
      expect(xml, contains('w:author="Grace Hopper"'));
      await s.close();
    });

    test('the spelling language is the document\'s, can be changed, and a missing dictionary is said', () async {
      final s = await blank(DocKind.text);
      expect(s.language, preferredLanguage());
      type(s, 'colour learnt wrold ');
      await pause(700);
      await s.setLanguage('en-US');
      final us = [for (final l in await s.step('spelling', const [], false)) l.split('\t').first];
      expect([for (final w in us) w.toLowerCase()], containsAll(['colour', 'wrold']));
      await s.setLanguage('fr-FR');
      expect(s.language, 'fr-FR');
      await expectLater(s.step('spelling', const [], false), throwsA(isA<StepError>().having((e) => e.message, 'message', contains('no dictionary is installed'))));
      expect(parts(await saved(s, 'c.docx'), r'word/(document|styles)\.xml'), contains('w:val="fr-FR"'));
      await s.close();
    });

    test('a picture is wrapped, aligned, sized and described', () async {
      final s = await blank(DocKind.text);
      type(s, 'words ');
      File('${s.recovery.directory.path}/p.png').writeAsBytesSync(base64Decode(_pixel));
      s.run('.uno:InsertGraphic', {'FileName': ('string', 'file:///work/p.png')});
      await pause(1200);
      expect(s.graphic, isNotNull);
      Future<String> xml() async => parts(await saved(s, 'd.docx'), r'word/document\.xml');
      for (final (wrap, mark) in const [
        (Wrapping.square, '<wp:wrapSquare'),
        (Wrapping.behind, 'behindDoc="1"'),
        (Wrapping.front, 'behindDoc="0"'),
        (Wrapping.inline, '<wp:inline'),
        (Wrapping.square, '<wp:wrapSquare'),
      ]) {
        await wrapObject(s, wrap);
        await pause();
        expect(await xml(), contains(mark), reason: wrap.label);
      }
      await alignObject(s, Side.right);
      await resizeObject(s, 40000 ~/ 10, 30000 ~/ 10);
      await describeObject(s, 'A green square');
      await pause();
      // Writer keeps twips: a hundredth of a millimetre either way.
      final size = (await objectSize(s))!;
      expect(size.$1, closeTo(4000, 2));
      expect(size.$2, closeTo(3000, 2));
      final done = await xml();
      expect(done, contains('<wp:align>right</wp:align>'));
      final extent = RegExp(r'<wp:extent cx="(\d+)" cy="(\d+)"').firstMatch(done)!;
      expect(int.parse(extent[1]!), closeTo(1440000, 800));
      expect(int.parse(extent[2]!), closeTo(1080000, 800));
      expect(done, contains('descr="A green square"'));
      // Undo takes the description back.
      s.run('.uno:Undo');
      await pause(900);
      expect(await xml(), isNot(contains('A green square')));
      await s.close();
    });

    test('a slide\'s picture is aligned, sized and described', () async {
      final s = await blank(DocKind.slides);
      File('${s.recovery.directory.path}/p.png').writeAsBytesSync(base64Decode(_pixel));
      s.run('.uno:InsertGraphic', {'FileName': ('string', 'file:///work/p.png')});
      await pause(1500);
      expect(s.graphic, isNotNull);
      await resizeObject(s, 5000, 2500);
      await alignObject(s, Side.left);
      await describeObject(s, 'A square on a slide');
      await pause(700);
      final xml = parts(await saved(s, 'e.pptx'), r'ppt/slides/slide1\.xml');
      expect(xml, contains('descr="A square on a slide"'));
      expect(xml, contains('cx="1800000" cy="900000"'));
      expect(xml, contains('<a:off x="0"'));
      await s.close();
    });

    test('comment boxes stay off the page, times are local, and the PDF has no notes', () async {
      saveAuthor('Ada Lovelace');
      var s = await blank(DocKind.text);
      final alone = s.width;
      type(s, 'words ');
      s.run('.uno:InsertAnnotation', {'Text': ('string', 'a note')});
      await pause(900);
      s.leaveComment();
      await pause(700);
      await s.refreshComments();
      final written = DateTime.parse('${s.comments.single['dateTime']}'.split(RegExp(r'[,.]')).first);
      expect(written.difference(DateTime.now()).inMinutes.abs(), lessThan(3), reason: 'local time');
      final file = await saved(s, 'n.docx');
      await s.close();
      // Opened again, and signed again as on every open.
      s = await DocSession.open(EngineSpec.find(), source: file);
      await pause(1500);
      expect(s.width, alone, reason: 'no margin of comment boxes beside the page');
      saveAuthor('Grace Hopper');
      s.sign();
      await pause(900);
      expect(s.width, alone);
      for (final (asked, name) in const [(false, 'without.pdf'), (true, 'with.pdf')]) {
        expect(await s.exportPdf('${dir.path}/$name', comments: asked), isNull);
        final pdf = latin1.decode(File('${dir.path}/$name').readAsBytesSync());
        expect(RegExp(r'/Subtype\s*/Text\b').hasMatch(pdf), asked, reason: name);
      }
      await s.close();
    });
  });
}
