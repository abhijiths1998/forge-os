// "Send to …": the phones Weld (apps/weld) has linked and can reach now.
import 'dart:convert';
import 'dart:io';

typedef Phone = ({String id, String name});

/// From `weld status --json`. Nothing when it says something else.
List<Phone> phonesFrom(String status) {
  try {
    return [
      for (final d in (jsonDecode(status) as Map)['devices'] as List)
        if (d['paired'] == true && d['reachable'] == true && (d['type'] == 'phone' || d['type'] == 'tablet'))
          (id: d['id'] as String, name: d['name'] as String),
    ];
  } catch (_) {
    return const [];
  }
}

/// Asked as the menu opens: without Weld, or if it is slow, there are none.
/// `weld status` never starts KDE Connect.
Future<List<Phone>> phonesInReach() async {
  Process? weld;
  try {
    weld = await Process.start('weld', ['status', '--json']);
    weld.stderr.drain<void>();
    return phonesFrom(await weld.stdout.transform(utf8.decoder).join().timeout(const Duration(milliseconds: 700)));
  } catch (_) {
    weld?.kill();
    return const [];
  }
}

/// What to tell the user, and whether it went wrong.
Future<(String, bool)> sendToPhone(Phone phone, List<String> paths) async {
  try {
    final r = await Process.run('weld', ['send', '--device', phone.id, '--', ...paths]);
    final said = (r.stderr as String).trim().split('\n').last;
    return (said.isEmpty ? 'Sent to ${phone.name}.' : said, r.exitCode != 0);
  } catch (_) {
    return ("Couldn't run Weld.", true);
  }
}
