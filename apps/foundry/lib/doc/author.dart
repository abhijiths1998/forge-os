// The name comments and tracked changes are signed with: asked once, kept in
// Foundry's own state, never taken from a document.
import 'dart:convert';
import 'dart:io';

import 'files.dart';

File get _file => File('$stateDir/author.json');

/// Null until the person has been asked.
String? savedAuthor() {
  try {
    final name = jsonDecode(_file.readAsStringSync())['name'];
    return name is String ? name : null;
  } on Exception {
    return null;
  }
}

/// The name that goes into documents.
String get authorName {
  final name = savedAuthor()?.trim() ?? '';
  return name.isEmpty ? 'Author' : name;
}

void saveAuthor(String name) {
  Directory(stateDir).createSync(recursive: true);
  final next = File('${_file.path}.new')..writeAsStringSync(jsonEncode({'name': name.trim()}));
  next.renameSync(_file.path);
}

/// The account's full name, offered when the name is first asked for.
Future<String> accountName() async {
  final user = Platform.environment['USER'] ?? '';
  if (user.isEmpty) return '';
  try {
    final r = await Process.run('getent', ['passwd', user]);
    final fields = '${r.stdout}'.trim().split(':');
    return fields.length > 4 ? fields[4].split(',').first.trim() : '';
  } on ProcessException {
    return '';
  }
}
