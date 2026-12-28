// What the window does with the files: the clipboard, search, selection and
// moving between folders.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ingot/controller.dart';
import 'package:ingot/fs.dart';

import 'helpers.dart';

/// Lets file system work and its callbacks finish.
Future<void> settle(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue, reason: 'timed out');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  String clipboard = '';
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String;
    if (call.method == 'Clipboard.getData') return {'text': clipboard};
    return null;
  });
  final root = useSandbox();

  Future<FilesController> open(String at) async {
    final c = FilesController(at);
    addTearDown(c.dispose);
    await settle(() => !c.loading && c.path == at);
    return c;
  }

  void pick(FilesController c, String name, {bool ctrl = false, bool shift = false}) =>
      c.click(c.entries.indexWhere((e) => e.name == name), ctrl: ctrl, shift: shift);

  test('emptying the trash says so when something stays', () async {
    final kept = file('${root()}/outside/kept');
    folder('${root()}/data/Trash');
    Link('${root()}/data/Trash/files').createSync(kept.parent.path);
    final c = await open(trashFolder);
    await c.empty();
    expect(c.toast, contains("Couldn't delete"));
    expect(c.toastIsError, isTrue);
  });

  test('a cut that fails halfway can be pasted again for what is left', () async {
    final from = folder('${root()}/from').path, to = folder('${root()}/to').path;
    file('$from/a', 'a');
    file('$from/b', 'b');
    final c = await open(from);
    c.selectAll();
    c.copy(cut: true);
    var moves = 0;
    final real = run;
    run = (cmd, args) async =>
        cmd == 'mv' && ++moves == 2 ? ProcessResult(0, 1, '', 'mv: No space left on device') : await real(cmd, args);
    c.go(to);
    await settle(() => c.path == to && !c.loading);
    await c.paste();
    expect(c.toastIsError, isTrue);
    expect(c.canPaste, isTrue, reason: 'the clipboard was dropped');
    await c.paste();
    expect(Directory(to).listSync().length, 2);
    expect(Directory(from).listSync(), isEmpty);
  });

  test('paste into a folder stays where you are', () async {
    final here = folder('${root()}/here').path, sub = folder('${root()}/here/sub').path;
    file('$here/a');
    final c = await open(here);
    pick(c, 'a');
    c.copy();
    final paths = <String>[];
    c.addListener(() => paths.add(c.path));
    await c.paste(sub);
    expect(File('$sub/a').existsSync(), isTrue);
    expect(paths.toSet(), {here});
  });

  test('paths copied elsewhere are copied, never moved', () async {
    final a = file('${root()}/from/a b#1');
    final c = await open(folder('${root()}/to').path);
    clipboard = '${Uri.file(a.path)}\n';
    await c.paste();
    expect(a.existsSync(), isTrue);
    expect(File('${root()}/to/a b#1').existsSync(), isTrue);
  });

  test('going on to another folder wins over a slow one still loading', () async {
    final big = folder('${root()}/big').path, small = folder('${root()}/small').path;
    for (var i = 0; i < 3000; i++) {
      File('$big/$i').createSync();
    }
    File('$small/only').createSync();
    final c = await open(root());
    c.go(big);
    c.go(small);
    await Future.delayed(const Duration(seconds: 2));
    expect(c.path, small);
    expect([for (final e in c.entries) e.name], ['only']);
  });

  test('after deleting search results they are gone from the list', () async {
    final d = folder('${root()}/d').path;
    file('$d/sub/hit1');
    file('$d/hit2');
    final c = await open(d);
    var done = false;
    c.setQuery('hit');
    c.addListener(() => done = true);
    await settle(() => done && c.entries.length == 2);
    pick(c, 'hit1');
    await c.deleteSelected();
    expect([for (final e in c.entries) e.name], ['hit2']);
    expect(c.loading, isFalse);
  });

  test('Shift-click after items vanished does not fall off the list', () async {
    final d = folder('${root()}/d').path;
    for (final n in ['a', 'b', 'c', 'd']) {
      file('$d/$n');
    }
    final c = await open(d);
    pick(c, 'd');
    File('$d/d').deleteSync();
    File('$d/c').deleteSync();
    await c.reload();
    pick(c, 'a', shift: true);
    expect(c.selected, contains('$d/a'));
  });

  test('hidden files are not selected by Select all until shown', () async {
    final d = folder('${root()}/d').path;
    file('$d/seen');
    file('$d/.unseen');
    final c = await open(d);
    c.selectAll();
    expect(c.selected, {'$d/seen'});
  });

  test('a damaged settings file cannot set an unusable zoom', () async {
    file('${root()}/config/forge/files.json', '{"zoom": 0}');
    final c = await open(root());
    expect(c.zoom, inInclusiveRange(0.6, 2.0));
  });
}
