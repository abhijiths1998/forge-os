// Typing in the speaker notes changes what was typed and nothing else: bold,
// colour, paragraphs and fields around it stay, and Undo gives back what was
// taken out as it was.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:foundry/doc/deck_session.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/doc/zip.dart';
import 'package:foundry/engine/engine.dart';

import '../tool/corpus.dart';
import 'apart.dart';

final binary = File('build/linux/x64/release/bundle/foundry-engine');
final noEngine = binary.existsSync() ? false : 'no engine built';

const _notes = '<a:p>'
    '<a:r><a:rPr lang="en-US"/><a:t>Say </a:t></a:r>'
    '<a:r><a:rPr lang="en-US" b="1"/><a:t>bold</a:t></a:r>'
    '<a:r><a:rPr lang="en-US"/><a:t> and </a:t></a:r>'
    '<a:r><a:rPr lang="en-US"><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></a:rPr><a:t>scarlet</a:t></a:r>'
    '<a:r><a:rPr lang="en-US"/><a:t> words 😀 on slide </a:t></a:r>'
    '<a:fld id="{B6F15528-21DE-4FAA-801E-634DDDAF4B2B}" type="slidenum"><a:rPr lang="en-US"/><a:t>1</a:t></a:fld>'
    '</a:p><a:p>'
    '<a:r><a:rPr lang="en-US" i="1" sz="2400"/><a:t>Second paragraph</a:t></a:r>'
    '<a:r><a:rPr lang="en-US"/><a:t> ends here</a:t></a:r>'
    '</a:p>';

/// The notes of the first slide as saved, one entry for each character: what
/// it is and how it looks.
List<String> looks(String path) {
  final xml = Zip.read(File(path).readAsBytesSync())!.text('ppt/notesSlides/notesSlide1.xml')!;
  final out = <String>[];
  var first = true;
  for (final p in RegExp(r'<a:p>(.*?)</a:p>', dotAll: true).allMatches(xml)) {
    if (!first) out.add('¶');
    first = false;
    for (final m in RegExp(r'<a:(r|fld)\b([^>]*)>(.*?)</a:\1>', dotAll: true).allMatches(p[1]!)) {
      final run = m[3]!;
      final properties = RegExp(r'<a:rPr\b[^>]*>').firstMatch(run)?[0] ?? '';
      String has(String name) => RegExp('\\s$name="([^"]*)"').firstMatch(properties)?[1] ?? '-';
      final colour = RegExp(r'<a:srgbClr val="(\w+)"').firstMatch(run)?[1] ?? '-';
      final how = 'b=${has('b')} i=${has('i')} sz=${has('sz')} $colour';
      final words = RegExp(r'<a:t>([^<]*)</a:t>').firstMatch(run)?[1] ?? '';
      if (m[1] == 'fld') {
        out.add('field ${RegExp(r'type="(\w+)"').firstMatch(m[2]!)?[1]} $how');
      } else {
        out.addAll([for (final c in words.runes) '${String.fromCharCode(c)} $how']);
      }
    }
  }
  return out;
}

void main() {
  apart();
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Directory.systemTemp.createTempSync('foundry-notes-edit');
  tearDownAll(() => dir.deleteSync(recursive: true));

  test('an edit in the notes keeps the looks around it, and Undo gives back what went', () async {
    final from = '${dir.path}/from.pptx';
    pptx(from);
    final zip = Zip.read(File(from).readAsBytesSync())!;
    zip.write('ppt/notesSlides/notesSlide1.xml', zip.text('ppt/notesSlides/notesSlide1.xml')!.replaceFirst('<a:p><a:r><a:t>Say this aloud</a:t></a:r></a:p>', _notes));
    File(from).writeAsBytesSync(zip.bytes());
    final s = await DocSession.open(EngineSpec(binary: binary.absolute.path), kind: DocKind.slides, source: from);
    try {
      await Future<void>.delayed(const Duration(seconds: 3));
      var count = 0;
      Future<List<String>> saved() async {
        final to = '${dir.path}/${count++}.pptx';
        expect(await s.save(to), isNull);
        return looks(to);
      }

      Future<String> words() async => (await s.step('notes.get', ['0'], false)).single;

      /// Changes the notes by [edit] and checks: only the changed place is
      /// other than before, then Undo and Redo.
      Future<void> change(String name, String Function(String) edit) async {
        final was = await saved();
        final text = await words(), now = edit(text);
        expect(now, isNot(text), reason: name);
        await s.step('notes.set', ['0', now], true);
        // No save between: a save empties LibreOffice's Redo.
        await s.stepBack();
        expect(await words(), text, reason: '$name, undone');
        await s.stepBack(redo: true);
        expect(await words(), now, reason: '$name, redone');
        final is_ = await saved();
        var head = 0, tail = 0;
        while (head < was.length && head < is_.length && was[head] == is_[head]) {
          head++;
        }
        while (tail < was.length - head && tail < is_.length - head && was[was.length - 1 - tail] == is_[is_.length - 1 - tail]) {
          tail++;
        }
        // No more differs than the words themselves do.
        var same = 0, after = 0;
        final a = text.runes.toList(), b = now.runes.toList();
        while (same < a.length && same < b.length && a[same] == b[same]) {
          same++;
        }
        while (after < a.length - same && after < b.length - same && a[a.length - 1 - after] == b[b.length - 1 - after]) {
          after++;
        }
        expect(was.length - head - tail, lessThanOrEqualTo(a.length - same - after), reason: '$name\n$was\n$is_');
        expect(is_.length - head - tail, lessThanOrEqualTo(b.length - same - after), reason: '$name\n$was\n$is_');
        await s.stepBack();
        expect(await saved(), was, reason: '$name, undone');
        await s.step('notes.set', ['0', now], true);
        expect(await saved(), is_, reason: '$name, again');
      }

      final start = await saved();
      expect(start.join(), allOf(contains('b=1'), contains('FF0000'), contains('field slidenum'), contains('¶'), contains('i=1')), reason: '$start');

      await change('at the start', (t) => 'First, $t');
      await change('at the end', (t) => '$t, today');
      await change('in the middle', (t) => t.replaceFirst(' and ', ' and also '));
      await change('inside the red word', (t) => t.replaceFirst('scarlet', 'scarXXlet'));
      expect((await saved()).where((c) => c.startsWith('X ')), everyElement(endsWith('FF0000')));
      await change('a bold word deleted', (t) => t.replaceFirst('bold ', ''));
      await change('the red word replaced', (t) => t.replaceFirst('scarXXlet', 'blue'));
      await change('two paragraphs pasted', (t) => t.replaceFirst('words', 'one\nanother words'));
      await change('a paragraph break taken out', (t) => t.replaceFirst('\nSecond', ' Second'));
      await change('a character beside another of two units', (t) => t.replaceFirst('😀', '😁'));
      await change('the field deleted', (t) => t.replaceFirst('<number>', ''));
      await change('everything but the end', (t) => 'x${t.substring(t.length - 5)}');
    } finally {
      await s.close();
    }
  }, skip: noEngine, timeout: const Timeout(Duration(minutes: 8)));
}
