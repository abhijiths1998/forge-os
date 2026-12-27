// The apps' new names are found by the plain word and by the old name, from
// their real menu entries, and the dock pins them.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_bridge/forge_bridge.dart';
import 'package:hearth_shell/services/dock_model.dart';
import 'package:hearth_shell/surfaces/launcher.dart';


DesktopApp entry(String app, String id) {
  final values = <String, String>{};
  for (final line in File('../../apps/$app/data/$id.desktop').readAsLinesSync()) {
    if (line.startsWith('[Desktop Action')) break;
    final at = line.indexOf('=');
    if (at > 0) values[line.substring(0, at)] = line.substring(at + 1);
  }
  return DesktopApp(
    id: id,
    name: values['Name'] ?? '',
    genericName: values['GenericName'] ?? '',
    comment: '',
    exec: values['Exec'] ?? '',
    iconPath: '',
    keywords: (values['Keywords'] ?? '').split(';').where((k) => k.isNotEmpty).toList(),
    categories: const [],
    terminal: false,
    wmClass: id,
  );
}

void main() {
  final apps = [
    for (final name in ['ingot', 'prospector', 'etch', 'daymark', 'bloomery', 'firebrand', 'patina', 'quench', 'hallmark', 'cinder', 'firstheat'])
      entry(name, 'org.forgeos.$name'),
  ];
  String first(String query) =>
      (apps.where((a) => scoreApp(query, a) != null).toList()..sort((a, b) => scoreApp(query, b)!.compareTo(scoreApp(query, a)!))).first.name;

  test('the plain word finds the app', () {
    expect(first('files'), 'Ingot');
    expect(first('browser'), 'Prospector');
    expect(first('notes'), 'Etch');
    expect(first('calendar'), 'Daymark');
    expect(first('screenshot'), 'Hallmark');
    expect(first('themes'), 'Patina');
  });
  test('so does the old name', () {
    for (final (old, now) in [
      ('forge files', 'Ingot'),
      ('forge browser', 'Prospector'),
      ('forge notes', 'Etch'),
      ('forge gaming', 'Firebrand'),
      ('forge thermal', 'Quench'),
      ('forge store', 'Bloomery'),
    ]) {
      expect(first(old), now, reason: old);
    }
  });
  test('a fresh dock pins the new ids', () {
    expect(defaultPinned(apps.map((a) => a.id)), ['org.forgeos.ingot', 'org.forgeos.prospector', 'org.forgeos.etch', 'org.forgeos.firebrand', 'org.forgeos.bloomery']);
  });
}
