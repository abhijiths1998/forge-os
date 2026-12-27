// Addresses: what may be turned into an app, and which hosts are on this
// computer or the local network.
import 'dart:io';

/// A message for the person; thrown for anything Diecast refuses.
class Refused implements Exception {
  Refused(this.message, {this.insecure = false});
  final String message;

  /// Plain http: allowed if the person says so after the warning.
  final bool insecure;
  @override
  String toString() => message;
}

const maxUrlLength = 2000;

/// Turns what was typed into an address an app may open. Only https, and http
/// for this computer; [allowHttp] is the person's "yes" to the warning.
Uri normaliseUrl(String input, {bool allowHttp = false}) {
  var text = input.trim();
  if (text.isEmpty) throw Refused('Type or paste an address.');
  if (text.length > maxUrlLength) throw Refused('That address is too long.');
  if (text.codeUnits.any((c) => c <= 0x20 || c == 0x7f)) throw Refused('An address has no spaces in it.');
  if (!text.contains('://')) {
    // "javascript:…", "file:…" and the like; "host:8080" is an address.
    final scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:(?![0-9]+(/|$))').firstMatch(text);
    if (scheme != null && !text.startsWith('[')) throw Refused('Only web addresses (https) can become apps.');
    final host = text.split(RegExp(r'[/?#]')).first;
    final bare = host.startsWith('[') ? host.substring(1).split(']').first : host.split(':').first;
    text = '${isLoopbackHost(bare) ? 'http' : 'https'}://$text';
  }
  text = _asciiHost(text);
  final Uri uri;
  try {
    uri = Uri.parse(text).normalizePath();
  } on FormatException {
    throw Refused('That is not a web address.');
  }
  if (uri.scheme != 'https' && uri.scheme != 'http') throw Refused('Only web addresses (https) can become apps.');
  if (uri.host.isEmpty || !RegExp(r'^[a-z0-9._:-]+$').hasMatch(uri.host)) throw Refused('That is not a web address.');
  if (uri.userInfo.isNotEmpty) throw Refused('Leave the user name and password out of the address.');
  if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) throw Refused('That is not a port number.');
  if (uri.scheme == 'http' && !isLoopbackHost(uri.host) && !allowHttp) {
    throw Refused('${uri.host} uses plain http: others on the network can read and change what you send and see.',
        insecure: true);
  }
  return uri.path.isEmpty ? uri.replace(path: '/') : uri;
}

/// The host in its ASCII (punycode) form, which is what browsers use and what
/// shows a look-alike name for what it is.
String _asciiHost(String url) {
  final m = RegExp(r'^([^:/?#]+://)([^/?#\\]*)(.*)$', dotAll: true).firstMatch(url);
  if (m == null) return url;
  final authority = m[2]!;
  if (authority.codeUnits.every((c) => c < 0x80)) return url;
  final at = authority.lastIndexOf('@');
  var host = authority.substring(at + 1);
  var port = '';
  final colon = host.lastIndexOf(':');
  if (colon >= 0) {
    port = host.substring(colon);
    host = host.substring(0, colon);
  }
  final ascii = host
      .toLowerCase()
      .split(RegExp('[.。．｡]'))
      .map((l) => l.codeUnits.every((c) => c < 0x80) ? l : 'xn--${punycode(l)}')
      .join('.');
  return '${m[1]}${authority.substring(0, at + 1)}$ascii$port${m[3]}';
}

/// RFC 3492, for one label.
String punycode(String label) {
  const base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700;
  final input = label.runes.toList();
  final out = StringBuffer();
  for (final c in input) {
    if (c < 0x80) out.writeCharCode(c);
  }
  final basic = out.length;
  var handled = basic;
  if (basic > 0) out.write('-');
  String digit(int d) => String.fromCharCode(d < 26 ? 97 + d : 22 + d);
  var n = 128, delta = 0, bias = 72;
  while (handled < input.length) {
    final m = input.where((c) => c >= n).reduce((a, b) => a < b ? a : b);
    delta += (m - n) * (handled + 1);
    n = m;
    for (final c in input) {
      if (c < n) delta++;
      if (c != n) continue;
      var q = delta;
      for (var k = base;; k += base) {
        final t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias);
        if (q < t) break;
        out.write(digit(t + (q - t) % (base - t)));
        q = (q - t) ~/ (base - t);
      }
      out.write(digit(q));
      var d = handled == basic ? delta ~/ damp : delta ~/ 2;
      d += d ~/ (handled + 1);
      var k = 0;
      while (d > ((base - tMin) * tMax) ~/ 2) {
        d ~/= base - tMin;
        k += base;
      }
      bias = k + (base - tMin + 1) * d ~/ (d + skew);
      delta = 0;
      handled++;
    }
    delta++;
    n++;
  }
  return out.toString();
}

/// Names that mean this computer.
bool isLoopbackHost(String host) {
  var h = host.toLowerCase();
  if (h.endsWith('.')) h = h.substring(0, h.length - 1);
  if (h == 'localhost' || h.endsWith('.localhost')) return true;
  return InternetAddress.tryParse(h)?.isLoopback ?? false;
}

/// An address on this computer or a network around it: anything a public page
/// has no business sending us to.
bool isLocalAddress(InternetAddress a) {
  final b = a.rawAddress;
  if (b.length == 4) return _localV4(b);
  // v4 inside v6: mapped, NAT64 and 6to4.
  final zeroTo10 = b.sublist(0, 10).every((x) => x == 0);
  if (zeroTo10 && b[10] == 0xff && b[11] == 0xff) return _localV4(b.sublist(12));
  if (b[0] == 0 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b) return _localV4(b.sublist(12));
  if (b[0] == 0x20 && b[1] == 0x02) return _localV4(b.sublist(2, 6));
  // Only global unicast (2000::/3) is out in the world: this leaves out ::,
  // ::1, fc00::/7, fe80::/10 and multicast.
  return b[0] & 0xe0 != 0x20;
}

bool _localV4(List<int> b) =>
    b[0] == 0 ||
    b[0] == 10 ||
    b[0] == 127 ||
    b[0] >= 224 ||
    (b[0] == 100 && b[1] >= 64 && b[1] <= 127) ||
    (b[0] == 169 && b[1] == 254) ||
    (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
    (b[0] == 192 && b[1] == 168) ||
    (b[0] == 192 && b[1] == 0 && b[2] == 0) ||
    (b[0] == 198 && (b[1] == 18 || b[1] == 19));
