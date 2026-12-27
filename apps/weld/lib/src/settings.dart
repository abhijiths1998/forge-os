// Weld's own memory, in ~/.config/weld/settings.json: which devices have had
// the safe defaults applied.
import 'dart:convert';
import 'dart:io';

class WeldSettings {
  WeldSettings(this.file, [Set<String>? prepared]) : prepared = prepared ?? {};

  factory WeldSettings.load([File? file]) {
    final f = file ??
        File('${Platform.environment['XDG_CONFIG_HOME'] ?? '${Platform.environment['HOME']}/.config'}/weld/settings.json');
    try {
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      return WeldSettings(f, {...(j['prepared'] as List).whereType<String>()});
    } catch (_) {
      return WeldSettings(f);
    }
  }

  final File file;
  final Set<String> prepared;

  void setPrepared(String id, bool on) {
    if (!(on ? prepared.add(id) : prepared.remove(id))) return;
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode({'prepared': prepared.toList()}));
    } on FileSystemException {
      // Then they are applied again next time.
    }
  }
}
