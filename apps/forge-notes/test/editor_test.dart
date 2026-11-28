import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_notes/editor.dart';
import 'package:forge_notes/store.dart';
import 'package:forge_ui/forge_ui.dart';

Note _note(Directory root, String name, String text) {
  final d = Directory('${root.path}/$name')..createSync();
  final f = File('${d.path}/note.md')..writeAsStringSync(text);
  return Note(d.path, name, '', f.lastModifiedSync(), 0);
}

TextEditingValue _enter(String before, int cursor) {
  final f = ListContinuation();
  final old = TextEditingValue(text: before, selection: TextSelection.collapsed(offset: cursor));
  final now = TextEditingValue(
    text: before.replaceRange(cursor, cursor, '\n'),
    selection: TextSelection.collapsed(offset: cursor + 1),
  );
  return f.formatEditUpdate(old, now);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('forge-notes-test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  testWidgets('switching notes shows and saves the right note', (tester) async {
    final a = _note(tmp, 'a', '# Note A\n');
    final b = _note(tmp, 'b', '# Note B\n');
    final key = GlobalKey<NoteEditorState>();
    final p = ForgePalette.current();
    Widget app(Note n) => MaterialApp(
          home: Scaffold(body: NoteEditor(key: key, note: n, palette: p, onSaved: () {})),
        );

    await tester.pumpWidget(app(a));
    await tester.pumpWidget(app(b)); // same GlobalKey, another note
    expect(find.textContaining('# Note B'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '# Note B\nedited');
    key.currentState!.flush();
    expect(a.file.readAsStringSync(), '# Note A\n');
    expect(b.file.readAsStringSync(), '# Note B\nedited');

    // Unsaved edits are saved to the note they belong to when switching.
    await tester.enterText(find.byType(TextField), '# Note B\nedited again');
    await tester.pumpWidget(app(a));
    expect(b.file.readAsStringSync(), '# Note B\nedited again');
    expect(a.file.readAsStringSync(), '# Note A\n');
    expect(find.textContaining('# Note A'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  group('merging AI notes', () {
    const h = '## From the recording · 1 Dec 2026, 9:00 AM';
    test('appends a new section', () {
      expect(Unmerged([], [(h, 'new')]).applyTo('# T\n\nmine\n'), '# T\n\nmine\n\n$h\n\nnew\n');
    });
    test('a rewrite replaces only its own section', () {
      const before = '# T\n\n$h\n\nold\n### Sub\nold detail\n\n## My own heading\nkeep\n';
      expect(Unmerged([], [(h, 'new')]).applyTo(before), '# T\n\n$h\n\nnew\n\n## My own heading\nkeep\n');
    });
    test('a rewrite of the last section', () {
      expect(Unmerged([], [(h, 'new')]).applyTo('# T\n\n$h\n\nold\n'), '# T\n\n$h\n\nnew\n');
    });
  });

  group('list continuation', () {
    test('continues bullets, numbers and checklists', () {
      expect(_enter('- one', 5).text, '- one\n- ');
      expect(_enter('3. three', 8).text, '3. three\n4. ');
      expect(_enter('- [x] done', 10).text, '- [x] done\n- [ ] ');
    });
    test('Enter on an empty item ends the list', () {
      expect(_enter('- one\n- ', 8).text, '- one\n');
    });
    test('Enter at the very start does not throw', () {
      expect(_enter('', 0).text, '\n');
      expect(_enter('x', 1).text, 'x\n');
    });
    test('huge list numbers do not throw', () {
      expect(() => _enter('99999999999999999999. a', 23), returnsNormally);
    });
    test('Enter between the marker and text keeps the text', () {
      expect(_enter('- foo', 2).text, '- \nfoo');
    });
  });
}
