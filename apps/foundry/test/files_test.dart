// What keeps a person's file safe: read-only and foreign files, a file written
// by someone else meanwhile, locks, and what Save says and offers.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:foundry/doc/fidelity.dart';
import 'package:foundry/doc/files.dart';
import 'package:foundry/doc/session.dart';
import 'package:foundry/engine/engine.dart';
import 'package:foundry/ui/actions.dart';
import 'package:foundry/ui/file_picker.dart';

import '../tool/corpus.dart';
import 'apart.dart';

const _w = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"';

void docx(String path, String words) => writeZip(path, {
      '[Content_Types].xml': '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
          '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>'
          '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
      '_rels/.rels': '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
      'word/document.xml': '<?xml version="1.0"?><w:document $_w><w:body><w:p><w:r><w:t xml:space="preserve">$words</w:t></w:r></w:p></w:body></w:document>',
    });

String body(String path, [String part = 'word/document.xml']) => utf8.decode(unzip(File(path).readAsBytesSync())![part] ?? []);

void main() {
  apart();
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('foundry-files-'));
  tearDown(() {
    Process.runSync('chmod', ['-R', 'u+w', dir.path]);
    dir.deleteSync(recursive: true);
  });
  File file(String name, String text) => File('${dir.path}/$name')..writeAsStringSync(text);

  group('writing', () {
    test('a read-only file is not replaced', () async {
      final old = file('a.docx', 'old');
      Process.runSync('chmod', ['444', old.path]);
      await expectLater(replaceFile(file('made', 'new'), old.path), throwsA(isA<FileSystemException>()));
      expect(old.readAsStringSync(), 'old');
    });

    test('nor one in a read-only folder', () async {
      Directory('${dir.path}/shut').createSync();
      final old = file('shut/a.docx', 'old');
      final made = file('made', 'new');
      Process.runSync('chmod', ['555', '${dir.path}/shut']);
      expect(whyReadOnly(old.path), contains('folder'));
      await expectLater(replaceFile(made, old.path), throwsA(isA<FileSystemException>()));
      expect(old.readAsStringSync(), 'old');
    });

    test('nor another user\'s', () => expect(whyReadOnly('/etc/hostname'), contains('another user')));

    test('permissions and extended attributes come over, a link stays one', () async {
      final old = file('real.docx', 'old');
      Process.runSync('chmod', ['664', old.path]);
      expect(Process.runSync('setfattr', ['-n', 'user.note', '-v', 'kept', old.path]).exitCode, 0);
      Link('${dir.path}/link.docx').createSync(old.path);
      final before = DateTime.now().subtract(const Duration(days: 3));
      old.setLastModifiedSync(before);
      await replaceFile(file('made', 'new'), '${dir.path}/link.docx');
      expect(old.readAsStringSync(), 'new');
      expect(old.statSync().mode & 0x1ff, 0x1b4);
      expect((Process.runSync('getfattr', ['--only-values', '-n', 'user.note', old.path]).stdout as String), 'kept');
      expect(FileSystemEntity.typeSync('${dir.path}/link.docx', followLinks: false), FileSystemEntityType.link);
      expect(old.lastModifiedSync().isAfter(before.add(const Duration(days: 2))), isTrue, reason: 'it is a new writing');
    });

    test('a full disk is said in plain words', () {
      expect(plainError(const FileSystemException('writeFrom failed', 'x', OSError('No space left on device', 28))), noRoom);
      expect(plainError(StateError('No space left on device')), noRoom);
    });
  });

  group('locks', () {
    tearDown(() {
      FileLock.officeRunning = () => true;
    });
    File lock(String name) => File('${dir.path}/.~lock.$name#');

    test('held while open, gone when let go', () {
      final a = file('a.docx', 'x');
      final l = FileLock.take(a.path)!;
      expect(lock('a.docx').readAsStringSync(), contains('foundry:$pid;'));
      expect(FileLock.holder(a.path), isNull, reason: 'our own');
      l.release();
      expect(lock('a.docx').existsSync(), isFalse);
    });

    test('one from another computer is respected', () {
      final a = file('a.docx', 'x');
      lock('a.docx').writeAsStringSync(',sam,elsewhere,30.12.2026 10:00,file:///home/sam/.config/libreoffice;');
      expect(FileLock.holder(a.path)!.words, contains('sam on elsewhere'));
      expect(FileLock.take(a.path), isNull);
    });

    test('one left by a Foundry that is gone is cleared', () {
      final a = file('a.docx', 'x');
      lock('a.docx').writeAsStringSync('Foundry,sam,${Platform.localHostname},30.12.2026 10:00,foundry:999999999;');
      expect(FileLock.take(a.path), isNotNull);
    });

    test('LibreOffice\'s is respected while it runs', () {
      final a = file('a.docx', 'x');
      final user = Platform.environment['USER'] ?? Platform.environment['LOGNAME'] ?? '';
      lock('a.docx').writeAsStringSync(',$user,${Platform.localHostname},30.12.2026 10:00,file:///x;');
      FileLock.officeRunning = () => true;
      expect(FileLock.holder(a.path), isNotNull);
      FileLock.officeRunning = () => false;
      expect(FileLock.holder(a.path), isNull);
      expect(lock('a.docx').existsSync(), isFalse);
    });

    test('a full disk leaves no empty lock to shut everyone out', () {
      final a = file('a.docx', 'x');
      final write = FileLock.writeLock;
      addTearDown(() => FileLock.writeLock = write);
      FileLock.writeLock = (f, _) => throw const FileSystemException('writeFrom failed', '', OSError('No space left on device', 28));
      expect(FileLock.take(a.path), isNull);
      expect(lock('a.docx').existsSync(), isFalse);
      expect(FileLock.holder(a.path), isNull);
    });

    test('a window is asked to show what it holds', () async {
      final asked = <String>[];
      final server = await Windows.listen((p) {
        asked.add(p);
        return p.endsWith('a.docx');
      }, as: 4000001);
      expect(server, isNotNull);
      expect(await Windows.show(4000001, '/tmp/é a.docx'), isTrue);
      expect(await Windows.show(4000001, '/tmp/b.docx'), isFalse);
      expect(await Windows.show(4000002, '/tmp/a.docx'), isFalse);
      expect(asked, ['/tmp/é a.docx', '/tmp/b.docx']);
      await server!.close();
      Windows.gone(as: 4000001);
    });
  });

  test('pieces of one tracked change are one; a lost one is still told', () {
    String ins(String who, String t) => '<w:ins w:id="1" w:author="$who"><w:r><w:t>$t</w:t></w:r></w:ins>';
    const plain = '<w:r><w:t>and</w:t></w:r>';
    expect(trackedChanges('${ins('A', 'we ')}${ins('A', 'will')}'), trackedChanges(ins('A', 'we will')));
    expect(trackedChanges('${ins('A', 'we')}$plain${ins('A', 'will')}'), 2);
    expect(trackedChanges('${ins('A', 'we')}${ins('B', 'will')}'), 2);
    expect(trackedChanges('<w:pPr><w:rPr><w:ins w:id="0" w:author="A"/></w:rPr></w:pPr>${ins('A', 'x')}<w:del w:id="2" w:author="A"><w:r><w:delText>y</w:delText></w:r></w:del>'), 2);
    expect(trackedChanges('<w:rPr><w:rPrChange w:id="3" w:author="A"><w:rPr/></w:rPrChange></w:rPr>'), 1);
  });

  testWidgets('Save as picks the name without its ending', (tester) async {
    final palette = ForgePalette.current();
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(theme: palette.materialTheme(), home: Builder(builder: (c) {
      context = c;
      return const SizedBox();
    })));
    pickFile(context, palette, title: 'Save as', formats: const {'docx': 'Word'}, name: 'Fence letter.docx', folder: dir.path);
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.selection, const TextSelection(baseOffset: 0, extentOffset: 'Fence letter'.length));
  });

  group('through the engine', () {
    final binary = File('build/linux/x64/release/bundle/foundry-engine');
    final skip = binary.existsSync() ? false : 'no engine built';
    Future<DocSession> open(String path) => DocSession.open(EngineSpec(binary: binary.absolute.path), source: path);
    Future<void> wait([int ms = 800]) => Future<void>.delayed(Duration(milliseconds: ms));
    setUp(TestWidgetsFlutterBinding.ensureInitialized);

    test('a read-only file says so and is left alone', () async {
      final a = '${dir.path}/a.docx';
      docx(a, 'Dear Sir');
      Process.runSync('chmod', ['444', a]);
      final s = await open(a);
      final before = File(a).readAsBytesSync();
      expect(s.label, contains('Read only'));
      expect(await s.save(), contains('read-only'));
      expect(File(a).readAsBytesSync(), before);
      await s.close();
    }, skip: skip);

    test('a file written by someone else is not replaced unasked', () async {
      final a = '${dir.path}/a.docx';
      docx(a, 'Dear Sir');
      final s = await open(a);
      File(a).setLastModifiedSync(DateTime.now().add(const Duration(seconds: 5)));
      expect(await s.save(), isNull, reason: 'only touched');
      docx(a, 'Theirs');
      expect(await s.changedOutside(a), isTrue);
      expect(await s.save(), contains('changed'));
      expect(body(a), contains('Theirs'));
      await s.lookAgain();
      expect(s.note, contains('changed'));
      expect(await s.save(null, true), isNull);
      expect(body(a), contains('Dear Sir'));
      expect(await s.save(), isNull, reason: 'what we wrote is not someone else\'s');
      await s.close();
    }, skip: skip);

    test('a presentation saved, opened again and saved is not called changed', () async {
      final a = '${dir.path}/a.pptx';
      var s = await DocSession.open(EngineSpec(binary: binary.absolute.path), kind: DocKind.slides);
      await wait();
      expect(await s.save(a), isNull);
      await s.close();
      s = await open(a);
      await wait();
      expect(await s.changedOutside(a), isFalse);
      expect(await s.save(), isNull);
      await s.close();
    }, skip: skip);

    // Windows-1252, semicolons, decimal commas, CRLF: what Lattice keeps.
    List<int> table(String last) => [...'name;price\r\ncaf'.codeUnits, 0xE9, ...';1,5\r\n$last;2,25\r\n'.codeUnits];
    Future<void> put(DocSession s, String cell, String words) async {
      await s.engine.api([
        {'call': ['controller', 'getActiveSheet'], 'let': 'sheet'},
        {'call': ['sheet', 'getCellRangeByName', cell], 'let': 'c'},
        {'call': ['c', 'setString', words]},
      ], undo: 'cell');
      s.touched();
      await wait();
    }

    test('a .csv: read-only is left alone', () async {
      final a = File('${dir.path}/a.csv')..writeAsBytesSync(table('x'));
      Process.runSync('chmod', ['444', a.path]);
      final s = await open(a.path);
      await wait();
      expect(s.label, contains('Read only'));
      await put(s, 'A3', 'mine');
      expect(await s.save(), contains('read-only'));
      expect(a.readAsBytesSync(), table('x'));
      await s.close();
    }, skip: skip);

    test('a .csv: changed outside is not replaced unasked, and saves stay in its form', () async {
      final a = File('${dir.path}/a.csv')..writeAsBytesSync(table('x'));
      final s = await open(a.path);
      await wait();
      await put(s, 'A3', 'mine');
      a.writeAsBytesSync(table('theirs'));
      expect(await s.save(), contains('changed'));
      expect(a.readAsBytesSync(), table('theirs'));
      expect(await s.save(null, true), isNull);
      expect(a.readAsBytesSync(), table('mine'));
      expect(await s.save(), isNull, reason: 'what we wrote is not someone else\'s');
      await s.close();
    }, skip: skip);

    test('a .csv held by another window opens read-only', () async {
      final a = File('${dir.path}/a.csv')..writeAsBytesSync(table('x'));
      final running = FileLock.foundryRunning;
      addTearDown(() => FileLock.foundryRunning = running);
      FileLock.foundryRunning = (p) => p == 999999998;
      File('${dir.path}/.~lock.a.csv#').writeAsStringSync('Foundry,sam,${Platform.localHostname},30.12.2026 10:00,foundry:999999998;');
      expect(FileLock.holder(a.path)!.foundry, 999999998, reason: 'the window a second launch is handed to');
      final s = await open(a.path);
      await wait();
      expect(s.readOnly, isNotNull);
      await put(s, 'A3', 'mine');
      expect(await s.save(), isNotNull);
      expect(a.readAsBytesSync(), table('x'));
      await s.close();
    }, skip: skip);

    for (final outside in [false, true]) {
      test('a .csv comes back after a kill${outside ? ', and a change made meanwhile is seen' : ' and saves in its form'}', () async {
        final a = File('${dir.path}/a.csv')..writeAsBytesSync(table('x'));
        final first = await open(a.path);
        await wait();
        await put(first, 'A3', 'mine');
        await first.autosave();
        // As after a kill: the engine gone, nothing tidied, the run no more.
        first.engine.kill();
        final work = first.recovery.directory.path;
        File('$work/owner').writeAsStringSync('999999999');
        File('${dir.path}/.~lock.a.csv#').writeAsStringSync('Foundry,sam,${Platform.localHostname},30.12.2026 10:00,foundry:999999999;');
        if (outside) a.writeAsBytesSync(table('theirs'));
        final left = Recovery.left().singleWhere((r) => r.directory.path == work);
        final s = await DocSession.open(EngineSpec(binary: binary.absolute.path), recover: left);
        await wait();
        expect(s.readOnly, isNull, reason: 'the dead run\'s lock is stale');
        if (outside) {
          expect(await s.save(), contains('changed'));
          expect(a.readAsBytesSync(), table('theirs'));
        } else {
          expect(await s.save(), isNull);
          expect(a.readAsBytesSync(), table('mine'));
        }
        await s.close();
      }, skip: skip);
    }

    test('the lock is there while it is open', () async {
      final a = '${dir.path}/a.docx';
      docx(a, 'Dear Sir');
      final s = await open(a);
      expect(File('${dir.path}/.~lock.a.docx#').existsSync(), isTrue);
      final other = '${dir.path}/b.docx';
      expect(await s.save(other), isNull);
      expect(File('${dir.path}/.~lock.a.docx#').existsSync(), isFalse);
      expect(File('${dir.path}/.~lock.b.docx#').existsSync(), isTrue);
      await s.close();
      expect(File('${dir.path}/.~lock.b.docx#').existsSync(), isFalse);
    }, skip: skip);

    test('a locked file opens read-only', () async {
      final a = '${dir.path}/a.docx';
      docx(a, 'Dear Sir');
      File('${dir.path}/.~lock.a.docx#').writeAsStringSync(',sam,elsewhere,30.12.2026 10:00,file:///x;');
      final s = await open(a);
      expect(s.readOnly, contains('another program'));
      expect(await s.save(), contains('another program'));
      await s.close();
      expect(File('${dir.path}/.~lock.a.docx#').existsSync(), isTrue, reason: 'not ours to remove');
    }, skip: skip);

    test('the engine\'s late word does not undo "Saved"', () async {
      final a = '${dir.path}/a.docx';
      docx(a, 'Dear Sir');
      final s = await open(a);
      s.engine.key(0, 'x'.codeUnitAt(0), 535);
      s.engine.key(1, 'x'.codeUnitAt(0), 535);
      s.touched();
      expect(await s.save(), isNull);
      s.reported({'ev': 'cb', 'type': 8, 'data': '.uno:Undo=enabled'});
      expect(s.modified, isFalse);
      s.touched();
      expect(s.modified, isTrue);
      await s.close();
    }, skip: skip);

    test('a page number goes to the foot of the page, not over the words', () async {
      final a = '${dir.path}/a.docx';
      docx(a, 'Dear Sir');
      final s = await open(a);
      await wait();
      s.look('.uno:SelectWord');
      await wait();
      await insertPageNumber(s);
      await wait();
      expect(await s.save(), isNull);
      expect(body(a), contains('Dear'));
      expect(body(a), isNot(contains('PAGE')));
      final footers = unzip(File(a).readAsBytesSync())!.entries.where((e) => e.key.contains('footer')).map((e) => utf8.decode(e.value)).join();
      expect(footers, contains('PAGE'));
      await s.close();
    }, skip: skip);
  });
}
