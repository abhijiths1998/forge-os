// What is known about a file. The box fills it in; the window only takes it
// back through [Info.fromBox], which trusts none of it.
import 'dart:convert';
import 'dart:typed_data';

import 'base.dart';

enum Format {
  appimage('AppImage'),
  flatpakref('Flatpak reference'),
  flatpak('Flatpak bundle'),
  arch('Arch package'),
  deb('Debian package'),
  rpm('RPM package'),
  exe('Windows program'),
  msi('Windows installer'),
  apk('Android app'),
  dmg('macOS disk image'),
  macpkg('macOS installer'),
  unknown('Unknown file');

  const Format(this.label);
  final String label;
}

/// Somewhere the same app can be had that suits this system better.
class Alternative {
  Alternative(this.kind, this.name, {this.version = '', this.installed = false});

  /// repo, flatpak or aur.
  final String kind;
  final String name;
  final String version;
  final bool installed;

  String get source => switch (kind) { 'repo' => 'Arch repositories', 'flatpak' => 'Flathub', _ => 'AUR' };
  Map<String, Object?> toJson() => {'kind': kind, 'name': name, 'version': version, 'installed': installed};
}

class Choice {
  Choice(this.id, this.label);
  final String id, label;
}

final appIdPattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_-]*(\.[A-Za-z0-9_-]+)+$');
final pacmanName = RegExp(r'^[a-z0-9@_+][a-z0-9@._+-]{0,127}$');

/// What the system may be asked about, by format.
final _packagePattern = {
  Format.flatpak: appIdPattern,
  Format.flatpakref: appIdPattern,
  Format.arch: pacmanName,
  Format.deb: RegExp(r'^[a-z0-9][a-z0-9+.-]{1,127}$'),
  Format.rpm: RegExp(r'^[A-Za-z0-9][A-Za-z0-9+._-]{0,127}$'),
  Format.apk: RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$'),
};

bool validPackage(Format f, String s) => s.length <= 200 && (_packagePattern[f]?.hasMatch(s) ?? true);

/// A PNG small enough to decode: its own header says how big the picture is.
bool smallPng(List<int> b, [int max = 1024]) {
  if (b.length < 24 || b.length > 2 << 20) return false;
  const head = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52];
  for (var i = 0; i < head.length; i++) {
    if (b[i] != head[i]) return false;
  }
  int be(int o) => b[o] << 24 | b[o + 1] << 16 | b[o + 2] << 8 | b[o + 3];
  final w = be(16), h = be(20);
  return w > 0 && h > 0 && w <= max && h <= max;
}

/// An SVG icon that is small and draws only what is inside it: no document
/// type or entities, scripts, style imports or references to anywhere else.
bool safeSvg(List<int> bytes) {
  if (bytes.length > 512 << 10 || bytes.contains(0)) return false;
  final String raw;
  try {
    raw = utf8.decode(bytes);
  } on FormatException {
    return false;
  }
  // Character references are read before anything is looked for.
  final text = raw.replaceAllMapped(RegExp(r'&#(x[0-9a-fA-F]{1,6}|[0-9]{1,7});'), (m) {
    final v = m[1]!;
    final code = v.startsWith('x') ? int.parse(v.substring(1), radix: 16) : int.parse(v);
    return code <= 0x10ffff ? String.fromCharCode(code) : '';
  });
  if (!text.contains('<svg') ||
      RegExp(r'<!DOCTYPE|<!ENTITY|<\?xml-stylesheet|<script|<foreignObject|@import|\\|\bsrc\s*=', caseSensitive: false)
          .hasMatch(text)) {
    return false;
  }
  final references = [
    for (final m in RegExp(r"""href\s*=\s*["']?\s*([^"'\s>]*)""", caseSensitive: false).allMatches(text)) m[1]!,
    for (final m in RegExp(r"""url\s*\(\s*["']?\s*([^"')\s]*)""", caseSensitive: false).allMatches(text)) m[1]!,
  ];
  if (references.any((r) => !r.startsWith('#') && !r.startsWith('data:image/png;base64,'))) return false;
  final head = RegExp(r'<svg\b[^>]*>').firstMatch(text)?[0] ?? '';
  return !RegExp(r"""\b(?:width|height)\s*=\s*["']\s*([0-9.]+)""")
      .allMatches(head)
      .any((m) => (double.tryParse(m[1]!) ?? double.infinity) > 4096);
}

class Info {
  Info(this.path, this.format, this.fileSize);

  final String path;
  final Format format;
  final int fileSize;
  String name = '';
  String version = '';
  String description = '';

  /// The name the system knows it by (package, app id).
  String package = '';
  String id = '';
  String? origin;
  String signature = 'This format has no signature.';
  int installedSize = 0;
  Uint8List? icon;
  String sha256 = '';

  /// What installing will do, one plain sentence each.
  List<String> steps = [];
  List<String> warnings = [];

  /// What it can do to this computer beyond being a program, shown first.
  List<String> powers = [];
  List<String> files = [];
  int fileCount = 0;
  String script = '';
  List<Alternative> alternatives = [];

  /// Why it can't be installed, or empty.
  String refusal = '';

  /// A package that would take the refusal away, offered as a button.
  String needs = '';
  List<Choice> choices = [];

  /// Set when something else of the same name is installed already.
  String replaces = '';

  /// Format-specific facts (see [extraKeys]).
  Map<String, String> extra = {};

  bool get installable => refusal.isEmpty && choices.isNotEmpty;

  static const extraKeys = {
    'scripts', 'url', 'branch', 'title', 'gpgKey', 'runtimeRepo', 'categories', 'fieldCode', 'svg', 'signatureFile',
    'replaces', 'conflicts', 'provides',
  };

  /// The part the box answers with.
  Map<String, Object?> boxJson() => {
        'format': format.name,
        'name': name,
        'version': version,
        'package': package,
        'description': description,
        'signature': signature,
        'installedSize': installedSize,
        'sha256': sha256,
        'icon': icon == null ? null : base64Encode(icon!),
        'warnings': warnings,
        'powers': powers,
        'files': files,
        'fileCount': fileCount,
        'script': script,
        'refusal': refusal,
        'extra': extra,
      };

  /// Every field checked for type, length and shape.
  factory Info.fromBox(String path, int fileSize, Object? json) {
    Never bad() => throw Refused('The file could not be read safely.');
    if (json is! Map) bad();
    final format = Format.values.where((f) => f.name == json['format']).firstOrNull ?? bad();
    final info = Info(path, format, fileSize);
    String text(String key, int max) => switch (json[key]) { final String s => clean(s, max), _ => bad() };
    List<String> list(String key, int count, int max) {
      final v = json[key];
      if (v is! List || v.length > count) bad();
      return [for (final s in v) s is String ? clean(s, max) : bad()];
    }

    int number(String key) => switch (json[key]) { final int n when n >= 0 && n < 1 << 50 => n, _ => bad() };

    info.name = text('name', 80);
    info.version = text('version', 60);
    info.package = text('package', 200);
    info.description = text('description', 300);
    info.signature = text('signature', 300);
    info.refusal = text('refusal', 500);
    info.installedSize = number('installedSize');
    info.fileCount = number('fileCount');
    info.warnings = list('warnings', 20, 500);
    info.powers = list('powers', 60, 500);
    info.files = list('files', 5000, 300);
    final script = json['script'], sha = json['sha256'], icon = json['icon'], extra = json['extra'];
    if (script is! String || script.length > 128 << 10) bad();
    info.script = visible(script);
    if (sha is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) bad();
    info.sha256 = sha;
    if (icon != null) {
      if (icon is! String || icon.length > 3 << 20) bad();
      final Uint8List bytes;
      try {
        bytes = base64Decode(icon);
      } on FormatException {
        bad();
      }
      if (smallPng(bytes)) info.icon = bytes;
    }
    if (extra is! Map) bad();
    for (final e in extra.entries) {
      final key = e.key, value = e.value;
      if (!extraKeys.contains(key) || value is! String || value.length > 1 << 20) bad();
      // The svg is a file's contents; everything else is one line.
      if (key == 'svg') {
        if (safeSvg(utf8.encode(value))) info.extra['svg'] = value;
      } else {
        info.extra[key as String] = clean(value, 8000);
      }
    }
    if (info.refusal.isEmpty && !validPackage(format, info.package)) {
      info.refusal = 'The package name is not a valid one.';
    }
    if (!validPackage(format, info.package)) info.package = '';
    return info;
  }

  Map<String, Object?> toJson() => {
        'file': path,
        'format': format.name,
        'formatName': format.label,
        'name': name,
        'version': version,
        'package': package,
        'id': id,
        'description': description,
        'fileSize': fileSize,
        'installedSize': installedSize,
        'origin': origin,
        'signature': signature,
        'sha256': sha256,
        'steps': steps,
        'warnings': warnings,
        'powers': powers,
        'files': files,
        'script': script,
        'alternatives': [for (final a in alternatives) a.toJson()],
        'installable': installable,
        'refusal': refusal,
        'replaces': replaces,
        'choices': [for (final c in choices) c.id],
      };
}
