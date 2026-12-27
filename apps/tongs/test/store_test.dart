import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tongs/history.dart';
import 'package:tongs/store.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('tongs-store'));
  tearDown(() => dir.deleteSync(recursive: true));

  String mode(String path) => (FileStat.statSync(path).mode & 0x1FF).toRadixString(8);

  test('pins keep their contents, readable only by you', () async {
    final data = '${dir.path}/tongs';
    final store = Store(data)..load();
    final bytes = Uint8List.fromList([0, 1, 2, 255]);
    await store.pin(bytes, ClipKind.binary, 'thing', 'application/octet-stream');
    await store.pin(bytes, ClipKind.binary, 'thing', 'application/octet-stream');
    await store.pin(utf8.encode('hello'), ClipKind.text, 'hello', 'text/plain');
    final again = Store(data)..load();
    expect([for (final p in again.pins) p.preview], ['hello', 'thing']);
    expect(again.content(again.pins[1]), bytes);
    expect(mode(data), '700');
    expect(mode('$data/pins'), '700');
    expect(mode('$data/pins.json'), '600');
    expect(mode('$data/pins/${again.pins[1].key}'), '600');
    final gone = again.contentFile(again.pins[0].key);
    await again.unpin(again.pins[0]);
    expect(gone.existsSync(), isFalse);
    expect((Store(data)..load()).pins, hasLength(1));
  });

  test('recent ones and the skin tone', () async {
    final store = Store('${dir.path}/t')..load();
    for (var i = 0; i < maxRecent + 5; i++) {
      await store.used(store.recentEmoji, '$i');
    }
    await store.used(store.recentEmoji, '10');
    store.tone = 3;
    await store.saveState();
    final again = Store('${dir.path}/t')..load();
    expect(again.recentEmoji, hasLength(maxRecent));
    expect(again.recentEmoji.first, '10');
    expect(again.tone, 3);
    expect(mode('${dir.path}/t/state.json'), '600');
  });

  test('a damaged or hostile file is ignored', () {
    final data = Directory('${dir.path}/bad')..createSync();
    File('${data.path}/state.json').writeAsStringSync('{');
    File('${data.path}/pins.json').writeAsStringSync('[{"key":"../../x","kind":"text","preview":"p","mime":"m"}, 3]');
    expect((Store(data.path)..load()).pins, isEmpty);
  });
}
