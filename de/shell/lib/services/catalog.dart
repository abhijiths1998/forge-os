// What every app is, in a word, and which kind it belongs to: the name under
// its icon in the start menu and the app launcher, and the launcher's row of
// kinds. Forge's apps in the design's own words; any other from its desktop
// entry's categories.

import 'package:forge_bridge/forge_bridge.dart';

/// The launcher's row, as it is shown.
const appGroups = ['All', 'Work', 'Internet', 'Make', 'Games', 'System'];

/// Forge's apps: (what it is, its kind), in the order the launcher shows them.
const forgeApps = <String, (String, String)>{
  'org.forgeos.ingot': ('Files', 'System'),
  'org.forgeos.prospector': ('Web', 'Internet'),
  'org.forgeos.meniscus': ('Terminal', 'Make'),
  'org.forgeos.smithy': ('Code', 'Make'),
  'org.forgeos.foundry': ('Office', 'Work'),
  'org.forgeos.typecast': ('Documents', 'Work'),
  'org.forgeos.lattice': ('Sheets', 'Work'),
  'org.forgeos.showpiece': ('Slides', 'Work'),
  'org.forgeos.etch': ('Notes', 'Work'),
  'org.forgeos.daymark': ('Calendar', 'Work'),
  'org.forgeos.firebrand': ('Game library', 'Games'),
  'org.forgeos.cinder': ('Small games', 'Games'),
  'org.forgeos.bloomery': ('Software', 'System'),
  'org.forgeos.hallmark': ('Screenshots', 'Make'),
  'org.forgeos.patina': ('Themes', 'System'),
  'org.forgeos.striker': ('Assistant', 'Work'),
  'org.forgeos.tongs': ('Clipboard', 'System'),
  'org.forgeos.bellows': ('Voice typing', 'Work'),
  'org.forgeos.weld': ('Phone', 'Internet'),
  'org.forgeos.diecast': ('Web apps', 'Internet'),
  'org.forgeos.stockpile': ('Backup', 'System'),
  'org.forgeos.quench': ('Cooling', 'System'),
  'org.forgeos.anvil': ('Developer tools', 'Make'),
  'org.forgeos.mould': ('Setups', 'System'),
  'org.forgeos.smelter': ('Package installer', 'System'),
  'org.forgeos.mettle': ('AI models', 'System'),
  'org.forgeos.temper': ('Settings', 'System'),
  'org.forgeos.drophammer': ('Text editor', 'Make'),
  'org.forgeos.firesteel': ('Command bar', 'System'),
  'org.forgeos.firstheat': ('Welcome tour', 'System'),
  'org.forgeos.updates': ('Updates', 'System'),
};

/// What the start menu holds until something is pinned or unpinned.
const defaultStartPins = [
  'org.forgeos.ingot',
  'org.forgeos.prospector',
  'org.forgeos.meniscus',
  'org.forgeos.smithy',
  'org.forgeos.foundry',
  'org.forgeos.etch',
  'org.forgeos.daymark',
  'org.forgeos.firebrand',
  'org.forgeos.bloomery',
  'org.forgeos.patina',
];

/// Category -> the word for it, the most telling first.
const _words = {
  'WebBrowser': 'Web',
  'Email': 'Mail',
  'InstantMessaging': 'Chat',
  'Chat': 'Chat',
  'TerminalEmulator': 'Terminal',
  'FileManager': 'Files',
  'TextEditor': 'Text editor',
  'IDE': 'Code',
  'WordProcessor': 'Documents',
  'Spreadsheet': 'Sheets',
  'Presentation': 'Slides',
  'Calendar': 'Calendar',
  'Photography': 'Photos',
  'Player': 'Player',
  'Viewer': 'Viewer',
  'PackageManager': 'Software',
  'Settings': 'Settings',
  'Game': 'Game',
  'Network': 'Internet',
  'Development': 'Developer tools',
  'Graphics': 'Pictures',
  'AudioVideo': 'Media',
  'Office': 'Office',
  'Education': 'Learning',
  'System': 'System',
  'Utility': 'Utility',
};

(String kind, String group) kindOf(DesktopApp a) {
  final forge = forgeApps[a.id];
  if (forge != null) return forge;
  final c = a.categories.toSet();
  bool any(List<String> of) => of.any(c.contains);
  final group = any(['Game'])
      ? 'Games'
      : any(['Office', 'Education'])
          ? 'Work'
          : any(['Network'])
              ? 'Internet'
              : any(['Development', 'Graphics', 'AudioVideo', 'Audio', 'Video', 'TerminalEmulator', 'TextEditor'])
                  ? 'Make'
                  : 'System';
  final word = a.genericName.isNotEmpty ? a.genericName : _words.entries.where((e) => c.contains(e.key)).firstOrNull?.value;
  return (word ?? 'App', group);
}

/// Forge's apps in their order, then the rest by name.
List<DesktopApp> catalogue(List<DesktopApp> apps) {
  final order = [...forgeApps.keys];
  int at(DesktopApp a) {
    final i = order.indexOf(a.id);
    return i < 0 ? order.length : i;
  }

  return [...apps]..sort((a, b) {
      final d = at(a) - at(b);
      return d != 0 ? d : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
}

/// What the launcher shows: of one kind (or all), holding what is typed.
/// Those whose name or kind starts with it come first, then those with it
/// further in, then those found only by a keyword.
List<DesktopApp> filterApps(List<DesktopApp> apps, String group, String typed) {
  final q = typed.trim().toLowerCase();
  final of = [for (final a in catalogue(apps)) if (group == 'All' || kindOf(a).$2 == group) a];
  if (q.isEmpty) return of;
  bool holds(List<String> words) => words.join('\n').toLowerCase().contains(q);
  final named = [for (final a in of) if (holds([a.name, kindOf(a).$1])) a];
  bool starts(DesktopApp a) => a.name.toLowerCase().startsWith(q) || kindOf(a).$1.toLowerCase().startsWith(q);
  return [...named.where(starts), ...named.where((a) => !starts(a)), for (final a in of) if (!named.contains(a) && holds([a.genericName, ...a.keywords])) a];
}
