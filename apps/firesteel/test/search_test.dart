// The new names are still found by the plain word and by the old name, from
// the apps' real menu entries; and counts kept before 2.0 still count.
import 'dart:io';

import 'package:firesteel/native.dart';
import 'package:firesteel/sources.dart';
import 'package:flutter_test/flutter_test.dart';

App entry(String app, String id) {
  final values = <String, String>{};
  for (final line in File('../$app/data/$id.desktop').readAsLinesSync()) {
    if (line.startsWith('[Desktop Action')) break;
    final at = line.indexOf('=');
    if (at > 0) values[line.substring(0, at)] = line.substring(at + 1);
  }
  return App({
    'id': '$id.desktop',
    'name': values['Name'] ?? '',
    'comment': values['Comment'] ?? '',
    'generic': values['GenericName'] ?? '',
    'exec': values['Exec'] ?? '',
    'keywords': values['Keywords'] ?? '',
    'icon': '',
  });
}

void main() {
  final apps = [
    entry('ingot', 'org.forgeos.ingot'),
    entry('prospector', 'org.forgeos.prospector'),
    entry('etch', 'org.forgeos.etch'),
    entry('bloomery', 'org.forgeos.bloomery'),
  ];
  String? first(String query) => (Sources(Usage())..apps = apps)
      .search(query)
      .where((r) => r.kind == Kind.app)
      .firstOrNull
      ?.title;

  test('the plain word finds the app', () {
    expect(first('files'), 'Ingot');
    expect(first('file manager'), 'Ingot');
    expect(first('browser'), 'Prospector');
    expect(first('notes'), 'Etch');
    expect(first('store'), 'Bloomery');
  });
  test('so does the old name', () {
    expect(first('forge files'), 'Ingot');
    expect(first('forge browser'), 'Prospector');
    expect(first('forge notes'), 'Etch');
    expect(first('forge store'), 'Bloomery');
  });
  test('counts from before 2.0 are read as the new apps', () {
    expect(Usage.currentKey('app:org.forgeos.files.desktop'),
        'app:org.forgeos.ingot.desktop');
    expect(Usage.currentKey('action:forge-shot region'), 'action:hallmark region');
    expect(Usage.currentKey('action:forge-record toggle'),
        'action:forge-record toggle');
  });
}
