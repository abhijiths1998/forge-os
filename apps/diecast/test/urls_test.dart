import 'dart:io';

import 'package:diecast/core/urls.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher refused([bool? insecure]) => throwsA(isA<Refused>().having((r) => r.insecure, 'insecure', insecure ?? anything));

void main() {
  test('https only, http for this computer or after a warning', () {
    expect('${normaliseUrl('example.com')}', 'https://example.com/');
    expect('${normaliseUrl('  HTTPS://Mail.Example.com/a/../b  ')}', 'https://mail.example.com/b');
    expect('${normaliseUrl('localhost:8080/x')}', 'http://localhost:8080/x');
    expect('${normaliseUrl('http://127.0.0.1/')}', 'http://127.0.0.1/');
    expect('${normaliseUrl('http://[::1]:3000')}', 'http://[::1]:3000/');
    expect('${normaliseUrl('example.com:8443')}', 'https://example.com:8443/');
    expect(() => normaliseUrl('http://example.com'), refused(true));
    expect('${normaliseUrl('http://example.com', allowHttp: true)}', 'http://example.com/');
  });

  test('other schemes and tricks are refused', () {
    for (final bad in [
      '',
      'javascript:alert(1)',
      'file:///etc/passwd',
      'data:text/html,x',
      'ftp://example.com',
      'chrome://settings',
      'mailto:a@b.c',
      'https://user:pw@example.com',
      'https://user@example.com',
      'https://exa mple.com',
      'https://example.com/\nExec=rm',
      'https://',
      'https://exa"mple.com',
      'https://${'a' * 3000}.com',
    ]) {
      expect(() => normaliseUrl(bad, allowHttp: true), refused(), reason: bad);
    }
  });

  test('international hosts become punycode', () {
    expect(normaliseUrl('https://bücher.example/ü').host, 'xn--bcher-kva.example');
    expect(normaliseUrl('münchen.de').host, 'xn--mnchen-3ya.de');
    expect(normaliseUrl('https://аpple.com').host, 'xn--pple-43d.com'); // Cyrillic а
  });

  test('local addresses', () {
    for (final a in [
      '127.0.0.1', '10.1.2.3', '172.16.0.1', '172.31.255.255', '192.168.0.1', '169.254.169.254', '100.64.0.1', //
      '0.0.0.0', '224.0.0.1', '255.255.255.255', '::1', '::', 'fe80::1', 'fd00::1', 'ff02::1', //
      '::ffff:192.168.1.1', '64:ff9b::a00:1', '2002:c0a8:101::1',
    ]) {
      expect(isLocalAddress(InternetAddress(a)), isTrue, reason: a);
    }
    for (final a in ['1.1.1.1', '93.184.216.34', '172.32.0.1', '2606:4700::1111', '::ffff:8.8.8.8']) {
      expect(isLocalAddress(InternetAddress(a)), isFalse, reason: a);
    }
  });
}
