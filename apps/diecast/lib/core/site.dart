// What a page says about itself: its name and its pictures. Everything here
// comes from strangers and is treated that way.
import 'dart:convert';

import 'package:image/image.dart' as img;

import 'fetch.dart';
import 'icons.dart';
import 'urls.dart';

const maxPage = 2 << 20, maxManifest = 512 << 10, maxIcon = 5 << 20;

/// How many candidate pictures are fetched.
const maxCandidates = 8;

const maxNameLength = 60;

/// A name fit for a menu entry and a window: one line, no control or
/// direction-changing characters, no backslashes, at most [maxNameLength].
String cleanName(String raw) {
  final kept = raw.runes.map((r) {
    if (r == 0x09 || r == 0x0a || r == 0x0d) return 0x20;
    if (r < 0x20 || (r >= 0x7f && r < 0xa0) || r == 0x5c) return null;
    // Zero width, bidi marks, embeddings and isolates, byte order mark.
    if ((r >= 0x200b && r <= 0x200f) || (r >= 0x202a && r <= 0x202e) || (r >= 0x2060 && r <= 0x206f) || r == 0xfeff) {
      return null;
    }
    if (r >= 0xd800 && r <= 0xdfff) return null;
    if (r == 0x2028 || r == 0x2029) return 0x20;
    return r;
  }).whereType<int>();
  var out = String.fromCharCodes(kept).replaceAll(RegExp(r'\s+'), ' ').trim();
  if (out.runes.length > maxNameLength) out = String.fromCharCodes(out.runes.take(maxNameLength)).trim();
  return out;
}

/// "mail.example.com" -> "Example".
String nameFromHost(String host) {
  if (host == 'localhost' || RegExp(r'^[\d.]+$|:').hasMatch(host)) return host;
  final parts = host.split('.').where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return host;
  var i = parts.length - 2;
  if (i > 0 && parts[i].length <= 3 && parts.last.length == 2) i--; // co.uk
  final word = parts[i < 0 ? 0 : i];
  return word[0].toUpperCase() + word.substring(1);
}

enum IconSource { manifest, appleTouch, favicon }

class Candidate {
  Candidate(this.url, this.source, this.declared, {this.maskable = false});
  final Uri url;
  final IconSource source;

  /// The side the page claims, or a guess.
  final int declared;
  final bool maskable;
}

/// Largest first; at one size a plain icon before a maskable one, then the
/// manifest's, apple-touch and favicon in that order. SVGs are left out.
List<Candidate> rankCandidates(List<Candidate> all) {
  final seen = <String>{};
  final sorted = [...all]..sort((a, b) {
      if (a.declared != b.declared) return b.declared - a.declared;
      if (a.maskable != b.maskable) return a.maskable ? 1 : -1;
      return a.source.index - b.source.index;
    });
  return [
    for (final c in sorted)
      if (!c.url.path.toLowerCase().endsWith('.svg') && seen.add('${c.url}')) c
  ];
}

/// The largest side in a `sizes` attribute ("48x48 192x192"), else null.
int? largestSize(Object? sizes) {
  if (sizes is! String) return null;
  int? best;
  for (final m in RegExp(r'(\d{1,5})[xX](\d{1,5})').allMatches(sizes)) {
    final a = int.parse(m[1]!), b = int.parse(m[2]!);
    final side = a < b ? a : b;
    if (best == null || side > best) best = side;
  }
  return best;
}

String decodeEntities(String text) => text.replaceAllMapped(RegExp(r'&(#x?[0-9a-fA-F]{1,7}|[a-zA-Z]{2,8});'), (m) {
      final e = m[1]!;
      if (e.startsWith('#')) {
        final code = e.startsWith('#x') || e.startsWith('#X')
            ? int.tryParse(e.substring(2), radix: 16)
            : int.tryParse(e.substring(1));
        return code != null && code <= 0x10ffff ? String.fromCharCode(code) : m[0]!;
      }
      const named = {
        'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' ', //
        'ndash': '–', 'mdash': '—', 'middot': '·', 'bull': '•', 'reg': '®', 'trade': '™',
      };
      return named[e] ?? m[0]!;
    });

class Page {
  String title = '';
  final meta = <String, String>{};
  Uri? manifest;
  final icons = <Candidate>[];
}

final _tag = RegExp(r'''<(link|meta|base)\b((?:"[^"]*"|'[^']*'|[^'">])*)>''', caseSensitive: false);
final _attr = RegExp(r'''([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?''');

Page parsePage(String html, Uri url) {
  final page = Page();
  // Comments and scripts may hold text that looks like tags.
  final text = html.replaceAll(RegExp(r'<!--.*?-->|<script\b.*?</script>|<style\b.*?</style>', dotAll: true, caseSensitive: false), ' ');
  final title = RegExp(r'<title\b[^>]*>([^<]{0,500})', caseSensitive: false).firstMatch(text);
  if (title != null) page.title = decodeEntities(title[1]!);
  var base = url;
  var seenBase = false;
  Uri? link(String? href) {
    if (href == null || href.isEmpty || href.length > maxUrlLength) return null;
    try {
      final u = base.resolve(decodeEntities(href).trim());
      return u.scheme == 'https' || u.scheme == 'http' ? u : null;
    } on FormatException {
      return null;
    }
  }

  for (final m in _tag.allMatches(text).take(2000)) {
    final attrs = <String, String>{};
    for (final a in _attr.allMatches(m[2]!)) {
      attrs.putIfAbsent(a[1]!.toLowerCase(), () => a[2] ?? a[3] ?? a[4] ?? '');
    }
    switch (m[1]!.toLowerCase()) {
      case 'base':
        final b = link(attrs['href']);
        if (b != null && !seenBase) {
          base = b;
          seenBase = true;
        }
      case 'meta':
        final key = (attrs['property'] ?? attrs['name'])?.toLowerCase();
        final value = attrs['content'];
        if (key != null && value != null) page.meta.putIfAbsent(key, () => decodeEntities(value));
      case 'link':
        final rel = (attrs['rel'] ?? '').toLowerCase().split(RegExp(r'\s+'));
        final href = link(attrs['href']);
        if (href == null) continue;
        if (rel.contains('manifest')) {
          page.manifest ??= href;
        } else if (rel.contains('apple-touch-icon') || rel.contains('apple-touch-icon-precomposed')) {
          page.icons.add(Candidate(href, IconSource.appleTouch, largestSize(attrs['sizes']) ?? 180));
        } else if (rel.contains('icon')) {
          final ico = href.path.toLowerCase().endsWith('.ico');
          page.icons.add(Candidate(href, IconSource.favicon, largestSize(attrs['sizes']) ?? (ico ? 48 : 32)));
        }
    }
  }
  return page;
}

class Manifest {
  String? name, shortName;
  final icons = <Candidate>[];
}

Manifest parseManifest(String json, Uri url) {
  final out = Manifest();
  final Object? data;
  try {
    data = jsonDecode(json.startsWith('\uFEFF') ? json.substring(1) : json);
  } on FormatException {
    return out;
  }
  if (data is! Map) return out;
  if (data['name'] case final String n) out.name = n;
  if (data['short_name'] case final String n) out.shortName = n;
  if (data['icons'] case final List list) {
    for (final i in list.take(64)) {
      if (i is! Map || i['src'] is! String || (i['src'] as String).length > maxUrlLength) continue;
      final purpose = i['purpose'] is String ? (i['purpose'] as String).split(' ') : const ['any'];
      if (!purpose.contains('any') && !purpose.contains('maskable')) continue;
      final Uri src;
      try {
        src = url.resolve(i['src'] as String);
      } on FormatException {
        continue;
      }
      out.icons.add(Candidate(src, IconSource.manifest, largestSize(i['sizes']) ?? 96, maskable: !purpose.contains('any')));
    }
  }
  return out;
}

bool _signIn(String title) => RegExp(r'\b(sign[ -]?in|log[ -]?in)\b', caseSensitive: false).hasMatch(title);

/// Manifest first, then what the page says about itself, then the host.
String chooseName(Manifest? manifest, Page page, Uri typed, {bool movedHost = false}) {
  // A sign-in page somewhere else names itself, not the app.
  if (movedHost && _signIn(page.title)) return nameFromHost(typed.host);
  final title = page.title.split(RegExp(r'\s+[-–—|·:]\s+')).first;
  for (final n in [
    manifest?.shortName,
    manifest?.name,
    page.meta['application-name'],
    page.meta['apple-mobile-web-app-title'],
    page.meta['og:site_name'],
    title,
  ]) {
    final clean = cleanName(n ?? '');
    if (clean.isNotEmpty) return clean;
  }
  return nameFromHost(typed.host);
}

class SiteIcon {
  SiteIcon(this.png, this.side, this.source);

  /// The picture as a PNG, as large as it came.
  final List<int> png;
  final int side;
  final IconSource source;
}

class SiteInfo {
  SiteInfo(this.url, this.name, this.icons, {this.note});

  /// The address as typed (the app opens this one).
  final Uri url;
  final String name;

  /// Best first.
  final List<SiteIcon> icons;

  /// Why something is missing.
  final String? note;
}

/// Looks a site up. Throws [Refused] when the address may not be used; a
/// site that merely can't be read gives a name from its host and a note.
Future<SiteInfo> lookUp(Uri url, Fetcher fetcher) async {
  await fetcher.start(url);
  var page = Page();
  var from = url;
  String? note;
  try {
    final got = await fetcher.get(url, maxBytes: maxPage, cut: true);
    from = got.url;
    page = parsePage(utf8.decode(got.bytes, allowMalformed: true), from);
  } on Refused catch (e) {
    if (e.insecure) rethrow;
    note = e.message;
  }
  Manifest? manifest;
  if (page.manifest != null) {
    try {
      final got = await fetcher.get(page.manifest!, maxBytes: maxManifest);
      manifest = parseManifest(utf8.decode(got.bytes, allowMalformed: true), got.url);
    } on Refused catch (_) {}
  }
  final candidates = rankCandidates([
    ...?manifest?.icons,
    ...page.icons,
    Candidate(from.resolve('/apple-touch-icon.png'), IconSource.appleTouch, 2),
    Candidate(from.resolve('/favicon.ico'), IconSource.favicon, 1),
  ]);
  final icons = <(SiteIcon, img.Image)>[];
  // The two guesses at the end are always tried: pages lie about sizes.
  final tried = candidates.length <= maxCandidates
      ? candidates
      : [...candidates.take(maxCandidates - 2), ...candidates.skip(candidates.length - 2)];
  for (final c in tried) {
    try {
      final got = await fetcher.get(c.url, maxBytes: maxIcon);
      final picture = decodePicture(got.bytes);
      if (picture == null) continue;
      final side = picture.width < picture.height ? picture.width : picture.height;
      icons.add((SiteIcon(encodePng(picture), side, c.source), picture));
    } on Refused catch (_) {}
  }
  // Largest first; at one size the ranking above stands. Of one artwork only
  // the largest is kept.
  final order = List.generate(icons.length, (i) => i)
    ..sort((a, b) => icons[a].$1.side != icons[b].$1.side ? icons[b].$1.side - icons[a].$1.side : a - b);
  final kept = <(SiteIcon, img.Image)>[];
  for (final i in order) {
    if (!kept.any((k) => sameArt(k.$2, icons[i].$2))) kept.add(icons[i]);
  }
  return SiteInfo(url, chooseName(manifest, page, url, movedHost: from.host != url.host), [for (final k in kept) k.$1],
      note: note);
}
