// Parsing `cliphist list`, and the real cliphist on a database of the test's
// own (never yours).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongs/actions.dart';
import 'package:tongs/history.dart';

void main() {
  test('parses text, images and other data', () {
    final e = parseList(utf8.encode('7\tone\ttwo\n'
        '6\t[[ binary data 12 KiB png 640x480 ]]\n'
        '5\t[[ binary data 3 B jpeg 1x1 ]]\n'
        '4\t[[ binary data 2 KiB ]]\n'
        'not an entry\n\n'));
    expect([for (final x in e) x.id], [7, 6, 5, 4]);
    expect(e[0].kind, ClipKind.text);
    expect(e[0].preview, 'one\ttwo');
    expect(e[1].kind, ClipKind.image);
    expect(e[1].dimensions, '640×480');
    expect(e[1].size, '12 KiB');
    expect(e[1].mime, 'image/png');
    expect(e[2].mime, 'image/jpeg');
    expect(e[3].kind, ClipKind.binary);
  });

  test('bytes that are not UTF-8 do not break the list', () {
    final e = parseList([...utf8.encode('3\tcaf'), 0xE9, 0xFF, 10, ...utf8.encode('2\tfine\n')]);
    expect(e, hasLength(2));
    expect(e[0].preview, 'caf\uFFFD\uFFFD');
    expect(e[1].preview, 'fine');
  });

  test('very long previews', () {
    final e = parseList(utf8.encode('1\t${'x' * 200000}\n'));
    expect(e.single.preview.length, 200000);
  });

  test('looks: links, colours, code', () {
    expect(lookOf('https://example.org/a?b=1'), TextLook.link);
    expect(lookOf('see https://example.org'), TextLook.plain);
    expect(lookOf('#7F8EF5'), TextLook.colour);
    expect(colourOf('#fff'), 0xFFFFFFFF);
    expect(colourOf('#11223344'), 0x44112233);
    expect(colourOf('rgb(1, 2, 3)'), 0xFF010203);
    expect(colourOf('rgb(999, 2, 3)'), null);
    expect(colourOf('#12'), null);
    expect(lookOf('const x = () => 1;'), TextLook.code);
    expect(lookOf('Dinner at eight'), TextLook.plain);
  });

  test('terminals and the focused window', () {
    const state = 'workspaces: *1(2)\n'
        'output A: 1920x1080@60Hz at 0,0 scale 1 (primary)\n'
        '  [1] ws1 firefox — a focused, talk \n'
        '  [2] ws1 kitty — ~ — zsh focused,maximized\n';
    expect(focusedApp(state), 'kitty');
    expect(focusedApp('  [1] ws1 foot — x \n'), '');
    expect(isTerminal('Alacritty'), isTrue);
    expect(isTerminal('firefox'), isFalse);
  });

  group('with cliphist', () {
    late Directory dir;
    late Cliphist history;
    final installed = File('/usr/bin/cliphist').existsSync();

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('tongs-test');
      final wrapper = File('${dir.path}/cliphist')
        ..writeAsStringSync('#!/bin/sh\nHOME=${dir.path} XDG_CACHE_HOME=${dir.path}/cache exec /usr/bin/cliphist "\$@"\n');
      await Process.run('chmod', ['700', wrapper.path]);
      history = Cliphist(wrapper.path);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> store(List<int> bytes, {Map<String, String>? env}) async {
      final p = await Process.start(history.exe, ['store'], environment: env);
      p.stdin.add(bytes);
      await p.stdin.close();
      expect(await p.exitCode, 0);
    }

    test('lists, decodes byte for byte, deletes and wipes', () async {
      expect((await history.list()).$2, isEmpty);
      final latin1 = Uint8List.fromList([99, 97, 102, 0xE9, 0, 1]);
      final long = utf8.encode('word ' * 5000);
      final png = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhWpTIwAAAABJRU5ErkJggg==');
      await store(utf8.encode('first\n  second\nthird'));
      await store(long);
      await store(png);
      await store(latin1);
      final (state, e) = await history.list();
      expect(state, HistoryState.ok);
      expect(e, hasLength(4));
      expect(e[1].kind, ClipKind.image);
      expect(e[2].preview.length, greaterThan(900));
      expect(e[2].preview.length, lessThan(long.length));
      expect(e[3].preview, 'first second third');
      expect(await history.decode(e[0].id), latin1);
      expect(await history.decode(e[1].id), png);
      expect(await history.decode(e[2].id), long);
      expect(utf8.decode((await history.decode(e[3].id))!), 'first\n  second\nthird');
      expect(await history.delete(e[1].id), isTrue);
      expect((await history.list()).$2, hasLength(3));
      expect(await history.wipe(), isTrue);
      expect((await history.list()).$2, isEmpty);
    }, skip: !installed);

    test('cliphist leaves out what wl-paste marks as a secret', () async {
      await store(utf8.encode('hunter2'), env: {'CLIPBOARD_STATE': 'sensitive'});
      expect((await history.list()).$2, isEmpty);
    }, skip: !installed);
  });

  test('cliphist not installed', () async {
    expect((await Cliphist('/nonexistent/cliphist').list()).$1, HistoryState.missing);
  });
}
