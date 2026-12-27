// The launcher entry. Its Exec holds only the app's id, so nothing from a web
// page is ever on a command line written to disk.
const desktopPrefix = 'org.forgeos.diecast.';

final _id = RegExp(r'^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$');

bool validId(String id) => _id.hasMatch(id);

/// A string value of a desktop file: one line, with its escapes.
String escapeValue(String value) {
  var v = value
      .replaceAll('\\', r'\\')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r')
      .replaceAll('\t', r'\t')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
  if (v.startsWith(' ')) v = '\\s${v.substring(1)}';
  return v;
}

String desktopEntry({required String id, required String name, required String host, required String wmClass}) {
  if (!validId(id)) throw ArgumentError.value(id, 'id');
  return '''
[Desktop Entry]
Type=Application
Name=${escapeValue(name)}
Comment=${escapeValue('$host as an app (Diecast)')}
Exec=diecast open $id
Icon=$desktopPrefix$id
Terminal=false
Categories=Network;
StartupNotify=true
StartupWMClass=${escapeValue(wmClass)}
X-Diecast-Id=$id
''';
}
