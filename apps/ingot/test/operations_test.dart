// Copy, move, rename, delete and the trash, on real files in a temp folder.
// What matters: nothing is overwritten, and nothing is lost when it fails.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ingot/fs.dart';

import 'helpers.dart';

/// Names a shell, a flag parser or a URI would trip over.
const odd = ['-rf', '--help', 'a b', "it's", r'$(touch pwned)', '"q"', 'a;b', '*', 'héllo ☃', 'two\nlines', '#1 100%', ' lead', '.hidden'];

void main() {
  final root = useSandbox();

  group('transfer', () {
    test('never overwrites: the copy gets a new name, both contents survive', () async {
      final a = file('${root()}/a/n.txt', 'new');
      file('${root()}/b/n.txt', 'old');
      expect(await transfer([a.path], '${root()}/b', move: false), isNull);
      expect(await transfer([a.path], '${root()}/b', move: true), isNull);
      expect(File('${root()}/b/n.txt').readAsStringSync(), 'old');
      expect(File('${root()}/b/n (2).txt').readAsStringSync(), 'new');
      expect(File('${root()}/b/n (3).txt').readAsStringSync(), 'new');
      expect(a.existsSync(), isFalse);
    });

    test('a folder, a dot file and a dangling link all count as taken', () async {
      folder('${root()}/b/v1.2');
      file('${root()}/b/.rc');
      Link('${root()}/b/l.txt').createSync('/nowhere');
      expect(freeName('${root()}/b', 'v1.2'), '${root()}/b/v1.2 (2)');
      expect(freeName('${root()}/b', '.rc'), '${root()}/b/.rc (2)');
      expect(freeName('${root()}/b', 'l.txt'), '${root()}/b/l (2).txt');
    });

    test('odd names are copied and moved as they are', () async {
      final from = folder('${root()}/from').path, to = folder('${root()}/to').path, on = folder('${root()}/on').path;
      for (final n in odd) {
        file('$from/$n', n);
      }
      expect(await transfer([for (final n in odd) '$from/$n'], to, move: false), isNull);
      expect(await transfer([for (final n in odd) '$to/$n'], on, move: true), isNull);
      for (final n in odd) {
        expect(File('$on/$n').readAsStringSync(), n, reason: n);
      }
      expect(Directory(on).listSync().length, odd.length);
    });

    test('links stay links, and what they point at is left alone', () async {
      final target = file('${root()}/keep/real.txt', 'real');
      final from = folder('${root()}/from').path, to = folder('${root()}/to').path, on = folder('${root()}/on').path;
      Link('$from/l').createSync(target.path);
      Link('$from/d').createSync('${root()}/keep');
      expect(await transfer(['$from/l', '$from/d'], to, move: false), isNull);
      expect(await transfer(['$to/l', '$to/d'], on, move: true), isNull);
      expect(Link('$on/l').targetSync(), target.path);
      expect(Link('$on/d').targetSync(), '${root()}/keep');
      expect(target.readAsStringSync(), 'real');
    });

    test('a folder can\'t go inside itself', () async {
      file('${root()}/d/sub/f');
      expect(await transfer(['${root()}/d'], '${root()}/d/sub', move: true), isNotNull);
      expect(await transfer(['${root()}/d'], '${root()}/d', move: false), isNotNull);
      expect(File('${root()}/d/sub/f').existsSync(), isTrue);
    });

    test('a move into the folder it is already in does nothing', () async {
      final f = file('${root()}/d/f');
      expect(await transfer([f.path], '${root()}/d', move: true), isNull);
      expect(Directory('${root()}/d').listSync().length, 1);
    });

    test('failing halfway keeps every source that did not arrive', () async {
      final from = folder('${root()}/from').path, to = folder('${root()}/to').path;
      final one = file('$from/1', 'one'), three = file('$from/3', 'three');
      expect(await transfer([one.path, '$from/missing', three.path], to, move: true), isNotNull);
      expect(File('$to/1').readAsStringSync(), 'one');
      expect(three.readAsStringSync(), 'three');
    });

    test('an unreadable file in a folder is reported and the source stays', () async {
      final from = folder('${root()}/from').path;
      file('$from/d/ok', 'ok');
      final bad = file('$from/d/bad', 'secret');
      Process.runSync('chmod', ['000', bad.path]);
      expect(await transfer(['$from/d'], folder('${root()}/to').path, move: false), isNotNull);
      expect(File('$from/d/ok').existsSync(), isTrue);
      expect(exists(bad.path), isTrue);
    });
  });

  group('delete for good', () {
    test('files and folders, odd names too', () async {
      final paths = [for (final n in odd) file('${root()}/d/$n').path];
      file('${root()}/d/folder/in');
      expect(await deleteForever([...paths, '${root()}/d/folder']), isNull);
      expect(Directory('${root()}/d').listSync(), isEmpty);
    });

    test('a link is removed, never what it points at', () async {
      final kept = file('${root()}/keep/f', 'kept');
      final d = folder('${root()}/d').path;
      Link('$d/file').createSync(kept.path);
      Link('$d/dir').createSync('${root()}/keep');
      Link('$d/dangling').createSync('${root()}/nowhere');
      folder('$d/sub');
      Link('$d/sub/inner').createSync('${root()}/keep');
      expect(await deleteForever(['$d/file', '$d/dir', '$d/dangling', '$d/sub']), isNull);
      expect(Directory(d).listSync(followLinks: false), isEmpty);
      expect(kept.readAsStringSync(), 'kept');
    });
  });

  group('rename and create', () {
    test('never replaces an existing name, and refuses paths', () async {
      final a = file('${root()}/a', 'a');
      file('${root()}/b', 'b');
      expect(await rename(a.path, 'b'), isNotNull);
      for (final n in ['', 'x/y', '../up', '.', '..']) {
        expect(await rename(a.path, n), isNotNull, reason: n);
      }
      expect(File('${root()}/b').readAsStringSync(), 'b');
      expect(a.readAsStringSync(), 'a');
    });

    test('files, folders and links keep being what they are', () async {
      file('${root()}/d/real/f', 'r');
      final d = '${root()}/d';
      file('$d/file', 'f');
      Link('$d/lf').createSync('$d/file');
      Link('$d/ld').createSync('$d/real');
      Link('$d/broken').createSync('/nowhere');
      for (final n in ['file', 'real', 'lf', 'ld', 'broken']) {
        expect(await rename('$d/$n', '-$n x'), isNull, reason: n);
      }
      expect(Link('$d/-lf x').targetSync(), '$d/file');
      expect(Link('$d/-ld x').targetSync(), '$d/real');
      expect(Link('$d/-broken x').targetSync(), '/nowhere');
      expect(File('$d/-real x/f').readAsStringSync(), 'r');
    });

    test('create refuses a taken name', () async {
      file('${root()}/a', 'a');
      expect((await create(root(), 'a', folder: false)).$2, isNotNull);
      expect((await create(root(), 'x/y', folder: true)).$2, isNotNull);
      expect((await create(root(), 'new', folder: true)).$1, '${root()}/new');
      expect(File('${root()}/a').readAsStringSync(), 'a');
    });
  });

  group('trash', () {
    String trashed(String name, String origin) {
      file('${root()}/data/Trash/info/$name.trashinfo', '[Trash Info]\nPath=$origin\nDeletionDate=2026-01-01T00:00:00\n');
      return '${root()}/data/Trash/files/$name';
    }

    test('lists where things came from, as gio writes it', () async {
      file(trashed('f', '/home/u/C%23%20notes/f%3F'));
      expect((await listTrash()).single.trashOrigin, '/home/u/C# notes/f?');
    });

    test('deleting from the trash removes its record with it', () async {
      final p = trashed('f', '/x/f');
      file(p);
      expect(await deleteForever([p]), isNull);
      expect(File('${root()}/data/Trash/info/f.trashinfo').existsSync(), isFalse);
    });

    test('deleting inside a trashed folder leaves other items\' records', () async {
      folder(trashed('box', '/x/box'));
      final inner = file('${root()}/data/Trash/files/box/f');
      file(trashed('f', '/x/f'));
      expect(await deleteForever([inner.path]), isNull);
      expect(File('${root()}/data/Trash/info/f.trashinfo').existsSync(), isTrue);
    });

    test('emptying deletes what is shown, read-only folders too', () async {
      file(trashed('f', '/x/f'));
      final box = trashed('box', '/x/box');
      file('$box/sub/deeper/f');
      Process.runSync('chmod', ['-R', 'a-w', box]);
      file(trashed('.hidden', '/x/.hidden'));
      final orphan = file('${root()}/data/Trash/info/gone.trashinfo');
      expect(await emptyTrash(), isEmpty);
      expect(await listTrash(), isEmpty);
      expect(Directory('${root()}/data/Trash/info').listSync(), isEmpty);
      expect(orphan.existsSync(), isFalse);
      expect(trashEmpty, isTrue);
    });

    test('emptying never follows a link out of the trash', () async {
      final kept = file('${root()}/outside/kept');
      Process.runSync('chmod', ['a-w', '${root()}/outside']);
      final box = trashed('box', '/x/box');
      folder(box);
      Link('$box/to-folder').createSync('${root()}/outside');
      Link(trashed('link', '/x/link')).createSync('${root()}/outside');
      Link('$box/to-file').createSync(kept.path);
      expect(await emptyTrash(), isEmpty);
      expect(kept.readAsStringSync(), 'x');
      expect(FileStat.statSync('${root()}/outside').modeString(), startsWith('r-x'));
      expect(await listTrash(), isEmpty);
    });

    test('what cannot be deleted is named and keeps its record', () async {
      file(trashed('ok', '/x/ok'));
      final box = trashed('stuck', '/x/stuck');
      file('$box/f');
      // As with a folder of another user's: not to be changed.
      run = (c, a) async {
        if (c == 'find') {
          Process.runSync('chmod', ['a-w', box]);
          return ProcessResult(0, 1, '', 'not permitted');
        }
        return Process.run(c, a);
      };
      expect(await emptyTrash(), ['stuck']);
      expect((await listTrash()).map((e) => e.name), ['stuck']);
      expect(File('${root()}/data/Trash/info/stuck.trashinfo').existsSync(), isTrue);
      expect(exists('${root()}/data/Trash/files/ok'), isFalse);
    });

    test('a trash folder that is a link is not emptied', () async {
      final kept = file('${root()}/outside/kept');
      folder('${root()}/data/Trash');
      Link('${root()}/data/Trash/files').createSync('${root()}/outside');
      expect(await emptyTrash(), ['files']);
      expect(kept.existsSync(), isTrue);
    });

    test('paths reach gio after "--", one argument each', () async {
      final calls = <List<String>>[];
      run = (c, a) async {
        calls.add([c, ...a]);
        return ProcessResult(0, 0, '', '');
      };
      await trash(['/x/-f', '/x/a b;c']);
      expect(calls.single, ['gio', 'trash', '--', '/x/-f', '/x/a b;c']);
    });
  });

  test('a bookmark of a folder with #, ? or % in its name reads back the same', () {
    // Bookmarks live under the real HOME, which tests must not write to.
    for (final p in ['/x/C# code', '/x/why?', '/x/100%', '/x/a b']) {
      expect(bookmarkPath(Uri.file(p).toString()), p);
    }
  });
}
