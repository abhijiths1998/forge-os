import 'dart:typed_data';

import 'package:diecast/core/icons.dart';
import 'package:diecast/core/site.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

final base = Uri.parse('https://app.example.com/inbox/');

void main() {
  test('page: links, meta, title, base', () {
    final page = parsePage('''
<html><head><base href="/static/">
<!-- <link rel="icon" href="commented.png"> -->
<script>var x = '<link rel="icon" href="scripted.png">';</script>
<title>Mail &amp; more — Example</title>
<meta property="og:site_name" content="Example &#38; Co">
<link rel="manifest" href="site.webmanifest">
<link rel="apple-touch-icon" href="touch.png">
<link rel="shortcut icon" href='/favicon.ico'>
<link rel=icon sizes="16x16 96x96" href=small.png>
<link rel="icon" href="javascript:alert(1)">
<link rel="mask-icon" href="mask.svg">
</head></html>''', base);
    expect(page.title, 'Mail & more — Example');
    expect(page.meta['og:site_name'], 'Example & Co');
    expect('${page.manifest}', 'https://app.example.com/static/site.webmanifest');
    expect([for (final c in page.icons) '${c.url.path} ${c.declared}'],
        ['/static/touch.png 180', '/favicon.ico 48', '/static/small.png 96']);
  });

  test('manifest icons and names; the largest wins, svg is left out', () {
    final m = parseManifest('''
{"name":"Example Mail","short_name":"ExMail","icons":[
 {"src":"a-192.png","sizes":"192x192"},
 {"src":"m-512.png","sizes":"512x512","purpose":"maskable"},
 {"src":"b-512.png","sizes":"512x512"},
 {"src":"v.svg","sizes":"any"},
 {"src":"mono.png","sizes":"1024x1024","purpose":"monochrome"},
 {"src":5}, "x"]}''', base.resolve('/m/site.webmanifest'));
    final ranked = rankCandidates([
      ...m.icons,
      Candidate(base.resolve('/touch.png'), IconSource.appleTouch, 180),
      Candidate(base.resolve('/favicon.ico'), IconSource.favicon, 48),
    ]);
    expect([for (final c in ranked) c.url.path],
        ['/m/b-512.png', '/m/m-512.png', '/m/a-192.png', '/touch.png', '/favicon.ico']);
    expect(chooseName(m, Page(), base), 'ExMail');
  });

  test('broken manifest and names without one', () {
    expect(parseManifest('[1,2', base).icons, isEmpty);
    expect(parseManifest('[1]', base).name, isNull);
    final page = Page()..title = 'Inbox - Example Mail';
    expect(chooseName(null, page, base), 'Inbox');
    expect(chooseName(null, Page(), base), 'Example');
    expect(chooseName(null, Page()..title = 'Sign in to Google', base, movedHost: true), 'Example');
    expect(nameFromHost('www.bbc.co.uk'), 'Bbc');
    expect(nameFromHost('192.168.1.2'), '192.168.1.2');
  });

  test('hostile names are tamed', () {
    expect(cleanName('a\nExec=rm -rf ~\r\t b'), 'a Exec=rm -rf ~ b');
    expect(cleanName('gnp.\u202Eexe\u200B\x00\x1b'), 'gnp.exe');
    expect(cleanName(r'back\slash'), 'backslash');
    expect(cleanName('x' * 500).length, maxNameLength);
    expect(cleanName('  \u2028 '), '');
  });

  test('pictures: formats, limits, junk', () {
    final png = img.encodePng(img.Image(width: 64, height: 64, numChannels: 4));
    expect(decodePicture(png)!.width, 64);
    final big = img.Image(width: 300, height: 300);
    for (final bytes in [img.encodeJpg(big), img.encodeGif(big), img.encodeBmp(big)]) {
      expect(decodePicture(bytes)?.width, 300);
    }
    expect(decodePicture(img.encodeIco(img.Image(width: 32, height: 32, numChannels: 4)))?.width, 32);
    expect(decodePicture(Uint8List.fromList('<svg xmlns="x"></svg>'.codeUnits)), isNull);
    expect(decodePicture(Uint8List.sublistView(png, 0, 30)), isNull);
    // A header that claims 60000 x 60000 is not decoded.
    final bomb = Uint8List.fromList(png);
    ByteData.sublistView(bomb)
      ..setUint32(16, 60000)
      ..setUint32(20, 60000);
    expect(decodePicture(bomb), isNull);
    final wide = img.encodePng(img.Image(width: maxSide + 1, height: 1));
    expect(decodePicture(wide), isNull);
    // An icon file whose directory says 16 px but holds a huge PNG.
    final ico = BytesBuilder()
      ..add([0, 0, 1, 0, 1, 0, 16, 16, 0, 0, 1, 0, 32, 0])
      ..add((ByteData(8)
            ..setUint32(0, bomb.length, Endian.little)
            ..setUint32(4, 22, Endian.little))
          .buffer
          .asUint8List())
      ..add(bomb);
    expect(decodePicture(ico.toBytes()), isNull);
  });

  test('one artwork at two sizes is one choice', () {
    img.Image mark(int side, img.Color colour) {
      final i = img.Image(width: side, height: side, numChannels: 4);
      img.fill(i, color: colour);
      img.fillRect(i, x1: side ~/ 4, y1: side ~/ 4, x2: side * 3 ~/ 4, y2: side * 3 ~/ 4, color: img.ColorRgba8(255, 255, 255, 255));
      return i;
    }

    final teal = img.ColorRgba8(15, 118, 110, 255);
    expect(sameArt(mark(512, teal), mark(32, teal)), isTrue);
    expect(sameArt(mark(512, teal), mark(512, img.ColorRgba8(200, 40, 40, 255))), isFalse);
  });

  test('composed icons are square tiles of every size', () {
    final flat = img.Image(width: 200, height: 100, numChannels: 4);
    img.fill(flat, color: img.ColorRgba8(255, 255, 255, 255));
    final out = composeIcon(flat);
    expect([out.width, out.height], [256, 256]);
    expect(out.getPixel(0, 0).a, 0);
    // A pale mark gets a dark tile.
    expect(out.getPixel(128, 20).r, lessThan(60));
    final files = iconFiles(defaultIcon());
    expect(files.keys, iconSizes);
    expect(decodePicture(files[48]!)!.width, 48);
  });
}
