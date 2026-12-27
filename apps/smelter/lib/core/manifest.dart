// The record of what one install added.
import 'dart:convert';
import 'dart:io';

import 'base.dart';

/// Removing undoes exactly this.
class Manifest {
  Manifest({
    required this.id,
    required this.format,
    required this.name,
    this.version = '',
    this.icon,
    this.launch = const [],
    this.env = const {},
    this.files = const [],
    this.system,
    this.target,
    this.keep = '',
    this.sha256 = '',
    this.origin = '',
    this.installedAt = '',
  });

  final String id, format, name, version;
  final String? icon;
  final List<String> launch;
  final Map<String, String> env;

  /// Files outside the app's own folder.
  final List<String> files;

  /// pacman, flatpak or waydroid, and the package there, when the system
  /// installed it.
  final String? system, target;

  /// Why Remove is not offered (it would take away more than was added).
  final String keep;

  /// Which file it came from, and when, so another with the same name is told
  /// apart.
  final String sha256, origin, installedAt;

  bool get removable => keep.isEmpty;

  Map<String, Object?> toJson() => {
        'id': id,
        'format': format,
        'name': name,
        'version': version,
        'icon': icon,
        'launch': launch,
        'env': env,
        'files': files,
        'system': system,
        'target': target,
        'keep': keep,
        'sha256': sha256,
        'origin': origin,
        'installedAt': installedAt,
      };

  factory Manifest.fromJson(Map<String, dynamic> j) => Manifest(
        id: j['id'] as String,
        format: j['format'] as String,
        name: j['name'] as String,
        version: j['version'] as String? ?? '',
        icon: j['icon'] as String?,
        launch: [...?(j['launch'] as List?)?.cast<String>()],
        env: {...?(j['env'] as Map?)?.cast<String, String>()},
        files: [...?(j['files'] as List?)?.cast<String>()],
        system: j['system'] as String?,
        target: j['target'] as String?,
        keep: j['keep'] as String? ?? '',
        sha256: j['sha256'] as String? ?? '',
        origin: j['origin'] as String? ?? '',
        installedAt: j['installedAt'] as String? ?? '',
      );
}

List<Manifest> installed(Env env) {
  final dir = Directory('${env.root}/manifests');
  if (!dir.existsSync()) return [];
  final out = <Manifest>[];
  for (final f in dir.listSync().whereType<File>()) {
    if (!f.path.endsWith('.json')) continue;
    try {
      final m = Manifest.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
      if (validId(m.id) && f.path.endsWith('/${m.id}.json')) out.add(m);
    } catch (_) {
      // Not ours, or damaged: leave it.
    }
  }
  out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return out;
}
