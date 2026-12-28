// What Touchstone's permissions are called, in the words of the design
// (docs/design/setup-permissions/Prompts.dc.html). Only what the desktop can
// actually promise is said.

import 'package:forge_bridge/forge_bridge.dart';

/// "files:pictures" -> "Pictures".
String? _folder(String permission) {
  if (!permission.startsWith('files:')) return null;
  final f = permission.substring(6);
  return f.isEmpty ? null : '${f[0].toUpperCase()}${f.substring(1)}';
}

/// The question, in full.
String questionFor(String permission, String app) => switch (permission) {
      'camera' => 'Let $app use your camera?',
      'microphone' => 'Let $app use your microphone?',
      'screen' => 'Let $app see your screen?',
      'clipboard' => 'Let $app read everything you copy?',
      'input' => 'Let $app watch and control your keyboard and mouse?',
      'network' => 'Let $app use the internet?',
      'location' => 'Share where you are with $app?',
      'notifications' => 'Let $app send you notifications?',
      'files:home' => 'Let $app open your home folder?',
      _ => _folder(permission) != null ? 'Let $app open your ${_folder(permission)} folder?' : 'Let $app use "$permission"?',
    };

/// What it means; for the risky ones, what could happen.
String whyFor(String permission) => switch (permission) {
      'camera' => 'It can see through the camera while it is on. A dot stays in the top bar meanwhile.',
      'microphone' => 'It can hear you while it is on. A dot stays in the top bar meanwhile.',
      'screen' => 'It can see what is on your screen, including messages and anything private you have open.',
      'clipboard' => 'This includes passwords you copy.',
      'input' => 'It could read everything you type, passwords included, and click and type as if it were you.',
      'network' => 'It can send and receive data, also to other computers on your network.',
      'location' => 'It can learn where this computer is.',
      'notifications' => 'They show on your screen and in the notification list.',
      'files:home' => 'It can read and change every file in your home folder, except hidden ones.',
      _ => _folder(permission) != null
          ? "It can read and change files in ${_folder(permission)}. It can't see your other folders."
          : '',
    };

/// Risky ones say what could happen, and are never offered for good.
bool neverAlways(String permission) => permission == 'screen' || permission == 'clipboard' || permission == 'input';
bool risky(String permission) => permission == 'clipboard' || permission == 'input';

(String, String) termWords(AccessTerm term, String permission) => switch (term) {
      AccessTerm.once => ('Only this once', risky(permission) && permission == 'clipboard' ? 'One paste' : 'Asks next time'),
      AccessTerm.whileOpen => risky(permission) ? ('Until it closes', 'Then it asks again') : ('While it is open', 'Stops when it closes'),
      AccessTerm.always => ('Always', 'Change it in Temper'),
    };

/// In the list of what is in use: "Camera", "Pictures folder".
String useWords(String permission) => switch (permission) {
      'camera' => 'Camera',
      'microphone' => 'Microphone',
      'screen' => 'Your screen',
      'clipboard' => 'Clipboard',
      'input' => 'Keyboard and mouse',
      'network' => 'Internet',
      'location' => 'Your location',
      'notifications' => 'Notifications',
      'files:home' => 'Home folder',
      _ => _folder(permission) != null ? '${_folder(permission)} folder' : permission,
    };

/// "Camera and microphone".
String joinWords(List<String> words) {
  if (words.length < 2) return words.join();
  final rest = [for (final w in words.skip(1)) w.startsWith('Your ') ? 'your ${w.substring(5)}' : w.toLowerCase()];
  final all = [words.first, ...rest];
  return '${all.sublist(0, all.length - 1).join(', ')} and ${all.last}';
}

/// The dot's short words when one app has one thing.
String pillWords(String permission) => switch (permission) {
      'camera' => 'Camera on',
      'microphone' => 'Mic on',
      'screen' => 'Screen shared',
      'location' => 'Location used',
      _ => useWords(permission),
    };
