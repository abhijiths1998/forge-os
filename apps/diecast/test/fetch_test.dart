// Against a local web server.
import 'dart:io';

import 'package:diecast/core/fetch.dart';
import 'package:diecast/core/site.dart';
import 'package:diecast/core/urls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

final public = InternetAddress('93.184.216.34');

Matcher refusedWith(String part) => throwsA(isA<Refused>().having((r) => r.message, 'message', contains(part)));

void main() {
  late HttpServer server;
  late String here;
  final asked = <String>[];

  setUp(() async {
    asked.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    here = 'http://127.0.0.1:${server.port}';
    server.listen((r) async {
      asked.add(r.uri.path);
      final out = r.response;
      void text(String type, String body) => out
        ..headers.contentType = ContentType.parse(type)
        ..write(body);
      void redirect(String to) => out
        ..statusCode = 302
        ..headers.set('location', to);
      switch (r.uri.path) {
        case '/':
          text('text/html', '<title>Local - page</title><link rel="manifest" href="/m.json"><link rel="icon" sizes="32x32" href="/32.png">');
        case '/m.json':
          text('application/json', '{"name":"Local App","icons":[{"src":"/200.png","sizes":"512x512"},{"src":"/gone.png","sizes":"600x600"}]}');
        case '/32.png' || '/200.png':
          final side = r.uri.path == '/32.png' ? 32 : 200;
          final picture = img.Image(width: side, height: side);
          img.fill(picture, color: side == 32 ? img.ColorRgb8(200, 0, 0) : img.ColorRgb8(0, 0, 200));
          out.add(img.encodePng(picture));
        case '/loop':
          redirect('/loop');
        case '/once':
          redirect('/');
        case '/big':
          out.add(List.filled(300000, 65));
        case '/slow':
          await Future<void>.delayed(const Duration(seconds: 3));
        case '/to-internal':
          redirect('https://internal.test/secret');
        case '/to-loopback':
          redirect('http://127.0.0.1:${server.port}/32.png');
        case '/to-lan':
          redirect('https://10.0.0.1/');
        case '/points-inside':
          text('text/html', '<title>Public</title><link rel="icon" href="https://internal.test/i.png">'
              '<link rel="manifest" href="http://127.0.0.1:${server.port}/m.json">');
        default:
          out.statusCode = 404;
      }
      await out.close();
    });
  });
  tearDown(() => server.close(force: true));

  /// "public.test" looks like a site out in the world; it is this server.
  Fetcher publicSite() => Fetcher(
        allowHttp: true,
        resolver: (h) async => [h == 'internal.test' ? InternetAddress('192.168.1.10') : public],
        dial: (a) => a == public ? InternetAddress.loopbackIPv4 : a,
      );

  test('a site is looked up: manifest name, largest picture first', () async {
    final site = await lookUp(normaliseUrl('$here/'), Fetcher());
    expect(site.name, 'Local App');
    expect([for (final i in site.icons) i.side], [200, 32]);
    expect(asked, containsAll(['/', '/m.json', '/favicon.ico', '/apple-touch-icon.png']));
  });

  test('caps: redirects, size, time', () async {
    final f = Fetcher(requestTimeout: const Duration(seconds: 1));
    await f.start(Uri.parse('$here/'));
    expect((await f.get(Uri.parse('$here/once'), maxBytes: 10000)).url.path, '/');
    await expectLater(f.get(Uri.parse('$here/loop'), maxBytes: 100), refusedWith('too many'));
    expect(asked.where((p) => p == '/loop'), hasLength(maxRedirects + 1));
    await expectLater(f.get(Uri.parse('$here/big'), maxBytes: 1000), refusedWith('too large'));
    expect((await f.get(Uri.parse('$here/big'), maxBytes: 1000, cut: true)).bytes, hasLength(1000));
    await expectLater(f.get(Uri.parse('$here/slow'), maxBytes: 100), refusedWith('too long'));
    await expectLater(f.get(Uri.parse('file:///etc/passwd'), maxBytes: 100), refusedWith('web addresses'));
    await expectLater(f.get(Uri.parse('http://example.com/'), maxBytes: 100), refusedWith('plain http'));
  });

  test('a public page cannot send Diecast to this computer or the network', () async {
    final site = Uri.parse('http://public.test:${server.port}/');
    for (final path in ['/to-internal', '/to-lan']) {
      final f = publicSite();
      await f.start(site);
      await expectLater(f.get(site.resolve(path), maxBytes: 100), refusedWith('local network'), reason: path);
    }
    final f = publicSite();
    await f.start(site);
    await expectLater(f.get(site.resolve('/to-loopback'), maxBytes: 100), refusedWith('plain http'));
    expect(asked, isNot(contains('/32.png')));

    // Nor by naming inside addresses in the page.
    asked.clear();
    final info = await lookUp(site.replace(path: '/points-inside'), publicSite());
    expect(info.name, 'Public');
    expect(info.icons, isEmpty);
    expect(asked, isNot(contains('/m.json')));
  });

  test('a name that resolves to a local address counts as local', () async {
    final f = Fetcher(resolver: (h) async => h == 'typed.test' ? [public] : [public, InternetAddress('127.0.0.1')]);
    await f.start(Uri.parse('https://typed.test/'));
    await expectLater(f.check(Uri.parse('https://rebind.test/')), refusedWith('local network'));
    expect(await f.check(Uri.parse('https://typed.test/x')), [public]);
  });

  test('an address the person typed may be local', () async {
    final f = Fetcher(resolver: (h) async => [InternetAddress('192.168.1.10')]);
    await f.start(Uri.parse('https://nas.test/'));
    await f.check(Uri.parse('https://other.test/'));
  });

  test('an address that does not answer is passed over', () async {
    // The server listens on 127.0.0.1 only, and ::1 comes first.
    final f = Fetcher(resolver: (h) async => [InternetAddress.loopbackIPv6, InternetAddress.loopbackIPv4]);
    final url = Uri.parse('http://localhost:${server.port}/');
    await f.start(url);
    expect((await f.get(url, maxBytes: 10000)).url, url);
  });

  test('an unreachable site gives a name and a note, not a failure', () async {
    final site = await lookUp(normaliseUrl('$here/nothing'), Fetcher());
    expect(site.name, '127.0.0.1');
    expect(site.note, contains('404'));
  });
}
