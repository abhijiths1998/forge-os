import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weld/src/kconfig.dart';
import 'package:weld/src/progress.dart';
import 'package:weld/src/sanitize.dart';

void main() {
  test('clean', () {
    expect(clean('  a\u0000b\u202Ec\r\nd  '), 'abc d');
    expect(clean(null), '');
    expect(clean('abcdef', max: 4), 'abc…');
    expect(clean('😀😀😀', max: 2), '😀…');
    expect(validId('a_B-1'), isTrue);
    expect(validId('../x'), isFalse);
    expect(validId(''), isFalse);
  });

  test('QSettings values', () {
    expect(decodeIniValue(r'"@ByteArray({\"a\":1})"'), '{"a":1}');
    expect(decodeIniValue(r'caf\xe9'), 'café');
    expect(decodeIniValue(encodeIniValue('a"b\\c;d,e\nf')), 'a"b\\c;d,e\nf');
  });

  test('config writes keep other lines and read back', () {
    final dir = Directory.systemTemp.createTempSync('weld-ini');
    addTearDown(() => dir.deleteSync(recursive: true));
    final c = KdcConfig(dir.path);
    expect(c.autoClipboard('d'), isTrue, reason: 'KDE Connect’s own default');
    c.file('d', 'kdeconnect_clipboard')
      ..createSync(recursive: true)
      ..writeAsStringSync('[General]\nmaxClipboardFileSizeMB=5\nautoShare=true\n[Other]\nx=1\n');
    c.setAutoClipboard('d', false);
    final text = c.file('d', 'kdeconnect_clipboard').readAsStringSync();
    expect(text, contains('maxClipboardFileSizeMB=5'));
    expect(text, contains('autoShare=false'));
    expect(text, contains('sendPassword=false'));
    expect(text, contains('[Other]\nx=1'));
    expect(c.autoClipboard('d'), isFalse);

    c.setCommands('d', [const Command('k', 'Café "x"', 'echo "a\\b"; true')]);
    final back = c.commands('d').single;
    expect(back.name, 'Café "x"');
    expect(back.command, 'echo "a\\b"; true');
    expect(c.file('d', 'kdeconnect_runcommand').readAsStringSync().codeUnits.every((u) => u < 127), isTrue);
  });

  test('a command list that isn’t one', () {
    expect(parseCommands('not json', (s) => s), isEmpty);
    expect(parseCommands('[1]', (s) => s), isEmpty);
    expect(parseCommands('{"a":1}', (s) => s), isEmpty);
  });

  test('progress from /proc', () {
    final dir = Directory.systemTemp.createTempSync('weld-proc');
    addTearDown(() => dir.deleteSync(recursive: true));
    final fd = Directory('${dir.path}/7/fd')..createSync(recursive: true);
    Directory('${dir.path}/7/fdinfo').createSync();
    void open(int n, String path, int pos) {
      Link('${fd.path}/$n').createSync(path);
      File('${dir.path}/7/fdinfo/$n').writeAsStringSync('pos:\t$pos\nflags:\t0\n');
    }

    void open2(int n, String path, int pos) =>
        File('${dir.path}/7/fdinfo/$n').writeAsStringSync('pos:\t$pos\nflags:\t0\n');
    void close(int n) => Link('${fd.path}/$n').deleteSync();
    const mb = 1 << 20;
    final p = UploadProgress(7, [('/a', 10 * mb), ('/b', 40 * mb)], proc: dir.path);
    open(3, '/a', 0);
    p.poll();
    expect((p.seen, p.open, p.sent), (false, true, 0));
    close(3);
    open(4, '/b', 8 * mb);
    p.poll();
    // The second file is under way, so the first is over.
    expect(p.sent, 18 * mb);
    open2(4, '/b', 12 * mb);
    p.poll();
    close(4);
    p.poll();
    expect(p.open, isFalse);
    expect(p.nearlyAll, isFalse);
    expect(p.fileDone, isFalse);
    open(4, '/b', 39 * mb + mb ~/ 2);
    p.poll();
    close(4);
    p.poll();
    expect(p.nearlyAll, isTrue);
  });
}
