// The names Forge's apps had before 2.0 (docs/RENAME-MAP.md): where their
// data still is, and what their app ids are now. Pure dart:io (no Flutter),
// so the Windows recording engine can use it too.

import 'dart:io';

/// Old app id to new: the copy of de/crates/forge-ipc/src/legacy.rs.
const legacyAppIds = {
  'org.forgeos.browser': 'org.forgeos.prospector',
  'org.forgeos.files': 'org.forgeos.ingot',
  'org.forgeos.notes': 'org.forgeos.etch',
  'org.forgeos.calendar': 'org.forgeos.daymark',
  'org.forgeos.store': 'org.forgeos.bloomery',
  'org.forgeos.gaming': 'org.forgeos.firebrand',
  'org.forgeos.arcade': 'org.forgeos.cinder',
  'org.forgeos.shot': 'org.forgeos.hallmark',
  'org.forgeos.themes': 'org.forgeos.patina',
  'org.forgeos.thermal': 'org.forgeos.quench',
  'org.forgeos.launcher': 'org.forgeos.firesteel',
  'org.forgeos.desktopsettings': 'org.forgeos.temper',
  'org.forgeos.welcome': 'org.forgeos.firstheat',
  'org.forgeos.code': 'org.forgeos.smithy',
  'org.forgeos.emacs': 'org.forgeos.drophammer',
};

/// The id an app goes by now; other ids are returned as they are. A
/// `.desktop` suffix is kept.
String currentAppId(String id) {
  const suffix = '.desktop';
  final stem = id.endsWith(suffix) ? id.substring(0, id.length - suffix.length) : id;
  final now = legacyAppIds[stem];
  return now == null ? id : '$now${id.substring(stem.length)}';
}

/// The folder (or file) an app keeps something in, under [base]: the new name
/// if it is there, else the old one in place, else the new one (not created
/// here). Nothing is moved. A link counts as there even when its target is
/// away (an unplugged drive), so it is never hidden by a new empty folder.
String appPath(String base, String name, String oldName) {
  bool there(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound;
  final now = '$base${Platform.pathSeparator}$name';
  final old = '$base${Platform.pathSeparator}$oldName';
  return !there(now) && there(old) ? old : now;
}
