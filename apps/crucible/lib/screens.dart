// The six screens of the design, the partition screen "Set it up myself" leads
// to, and the one for a setup that stopped.
import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'backend.dart';
import 'look.dart';
import 'model.dart';
import 'names.dart';

const heads = {
  Screen.start: osName,
  Screen.welcome: 'Welcome to $osName',
  Screen.disk: 'Where should it live?',
  Screen.partitions: 'Which parts?',
  Screen.you: 'Make it yours',
  Screen.programs: 'What do you want to use it for?',
  Screen.check: 'Check before it starts',
  Screen.install: 'Installing $osName',
  Screen.done: '$osName is installed',
  Screen.failed: '$osName isn’t installed',
};

String headOf(Model m) => m.screen == Screen.welcome && m.secureBoot != null ? 'One thing first' : heads[m.screen]!;

String leadOf(Model m) => switch (m.screen) {
      Screen.start => 'Try it from this stick, or install it.',
      Screen.welcome => 'Nothing on this computer changes until you say so on the last check.',
      Screen.disk => 'Pick a disk, then what happens to it. The bars show the disk today and after installing.',
      Screen.partitions => 'Choose what each partition is for. Partitions you don’t choose are left as they are.',
      Screen.you => 'One password signs you in, approves changes and unlocks the disk.',
      Screen.programs => 'None of this is needed to use $osName. Tick what you want, or just go on.',
      Screen.check => 'This is the last stop. After this screen, the disk is changed.',
      Screen.install => 'Keep the computer plugged in. The sun comes up as it gets closer to done.',
      Screen.done => 'Take out the USB stick when the screen goes dark, then sign in as ${m.username}.',
      Screen.failed => 'Setup stopped. What happened, and what state the disk is in, is on the right.',
    };

List<String> stepNames(Model m) => ['Language and keyboard', 'Disk', 'You', if (m.offered.isNotEmpty) 'Programs', 'Check', 'Install', 'Finished'];

Widget _gap([double h = 14]) => SizedBox(height: h, width: h);

class _CheckLine extends StatelessWidget {
  const _CheckLine(this.what, this.value, {this.good = true});

  final String what, value;
  final bool good;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Row(children: [
      Icon(good ? Icons.check : Icons.error_outline, size: 18, color: l.accent, semanticLabel: good ? 'Fine' : 'Attention'),
      const SizedBox(width: 12),
      Expanded(child: Text(what, style: l.body)),
      Expanded(flex: 3, child: Text(value, style: l.small, textAlign: TextAlign.right)),
    ]);
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child, this.padding = const EdgeInsets.all(18), this.color});

  final Widget child;
  final EdgeInsets padding;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        decoration: BoxDecoration(color: color ?? Look.of(context).fill, borderRadius: BorderRadius.circular(Look.of(context).radius)),
        child: child,
      );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text, {this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Semantics(
      liveRegion: true,
      child: _Panel(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(crossAxisAlignment: action == null ? CrossAxisAlignment.start : CrossAxisAlignment.center, children: [
          Icon(Icons.error_outline, size: 18, color: l.accent),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: l.body)),
          if (action != null) ...[const SizedBox(width: 12), action!],
        ]),
      ),
    );
  }
}

/// The first thing on the stick: install, or look around.
List<Widget> start(BuildContext context, Model m) {
  final l = Look.of(context);
  final info = m.info;
  Widget choice(IconData icon, String head, String text, VoidCallback onTap, {bool first = false}) => Option(
        selected: false,
        autofocus: first,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Row(children: [
            Icon(icon, size: 30, color: l.accent),
            const SizedBox(width: 16),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(head, style: l.strong.copyWith(fontSize: 18)),
                Text(text, style: l.small),
              ]),
            ),
          ]),
        ),
      );
  return [
    Select<String>('Language', value: m.language, items: [
      for (final x in (info?['languages'] as List? ?? const [])) ((x as Json)['id'] as String, x['name'] as String),
    ], onChanged: m.setLanguage),
    _gap(20),
    choice(Icons.download_rounded, 'Install $osName', 'You choose what happens to this computer first.', m.next, first: true),
    _gap(12),
    // Closing setup leaves the live desktop.
    choice(Icons.desktop_windows_outlined, 'Try it first', 'Runs from the USB stick. Nothing on this computer changes, and nothing is kept when you shut down.',
        () => windowChrome('close')),
    _gap(20),
    Row(children: [
      Expanded(child: Btn('Connect to Wi-Fi', onTap: m.openWifi)),
      _gap(12),
      Expanded(child: Btn('Larger text', selected: m.largeText, onTap: m.toggleLargeText)),
    ]),
    _gap(10),
    Text(m.wifiProblem ?? 'You don’t need the internet to install.', style: l.small),
  ];
}

class _SecureBoot extends StatelessWidget {
  const _SecureBoot();

  static const _steps = [
    'Restart and open the computer’s own settings (often F2, F10, F12 or Del).',
    'Turn Secure Boot off and save.',
    'Start from the $osName stick again.',
  ];

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Semantics(
      liveRegion: true,
      child: _Panel(
        color: l.selected,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Turn off Secure Boot first', style: l.strong),
          _gap(6),
          Text('$osName’s start-up files aren’t signed, so with Secure Boot on this computer would refuse to start them.', style: l.body),
          _gap(8),
          for (final (i, step) in _steps.indexed) Text('${i + 1}. $step', style: l.body),
          _gap(10),
          Text('If Windows uses BitLocker, have its recovery key at hand before you change this.', style: l.small),
        ]),
      ),
    );
  }
}

/// What must not be missed: filled with the accent.
class _Loud extends StatelessWidget {
  const _Loud(this.head, this.text);

  final String head, text;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return _Panel(
      color: l.accent,
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(head, style: l.strong.copyWith(fontSize: 19, color: l.onAccent)),
        Text(text, style: l.body.copyWith(color: l.onAccent)),
      ]),
    );
  }
}

List<Widget> welcome(BuildContext context, Model m) {
  final l = Look.of(context);
  final info = m.info;
  final memory = (info?['memory'] as int? ?? 0) / (1 << 30);
  final largest = m.disks.isEmpty ? null : m.disks.map((d) => d['size'] as int).reduce((a, b) => a > b ? a : b);
  final keyboards = [for (final k in (info?['keyboards'] as List? ?? const [])) k as Json];
  return [
    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(
        child: SearchSelect('Time zone', hint: 'City or country', value: m.timezone, autofocus: true, after: m.zoneTime, items: [
          for (final (zone, country) in m.zones) (zone, '${zoneCity(zone)}${country.isEmpty ? '' : ', $country'}'),
        ], onChanged: m.setZone),
      ),
      _gap(),
      Expanded(
        child: Select<String>('Keyboard', value: '${m.layout}:${m.variant}', items: [
          for (final k in keyboards) ('${k['layout']}:${k['variant']}', k['name'] as String),
        ], onChanged: (v) => m.setKeyboard(v.split(':')[0], v.split(':')[1])),
      ),
    ]),
    _gap(18),
    const Entry('Try your keyboard', hint: 'Type here: @ # ₹ ~ |'),
    _gap(22),
    _Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(info == null ? 'Looking at this computer…' : (largest == null || !m.enoughMemory || m.secureBoot != null ? 'This computer isn’t ready' : 'This computer is ready'), style: l.strong),
        _gap(12),
        if (info != null) ...[
          _CheckLine('Space', largest == null ? 'No disk that can be used, 25 GB needed' : '${sizeText(largest)} found, 25 GB needed', good: largest != null),
          _gap(10),
          _CheckLine('Memory', '${memory.round()} GB${m.enoughMemory ? '' : ', 2 GB needed'}', good: m.enoughMemory),
          _gap(10),
          _CheckLine('Power', m.machine.onBattery ? 'On battery: plug in before installing' : m.machine.power, good: !m.machine.onBattery),
          _gap(10),
          _CheckLine('Graphics', m.machine.graphics),
          _gap(10),
          _CheckLine('Secure Boot', m.secureBoot == null ? 'Off' : 'On', good: m.secureBoot == null),
        ],
      ]),
    ),
    if (m.secureBoot != null) ...[_gap(), const _SecureBoot()],
    if (m.problem != null) ...[_gap(), _Notice(m.problem!)],
    if (info != null && m.disks.isEmpty) ...[
      _gap(),
      for (final d in m.refused) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('${d['name']}: ${d['why']}', style: l.small)),
      Align(alignment: Alignment.centerLeft, child: Btn('Look again', onTap: m.rescan)),
    ],
  ];
}

class Bars extends StatelessWidget {
  const Bars(this.bars, {super.key});

  /// label, share of the disk, tone.
  final List<(String, int, String)> bars;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Semantics(
      label: bars.map((b) => b.$1).join('; '),
      child: ExcludeSemantics(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(l.radius * 2 / 3),
          child: SizedBox(
            height: 38,
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, b) in bars.indexed) ...[
                if (i > 0) const SizedBox(width: 3),
                Expanded(
                  // Never so thin that nothing shows.
                  flex: (b.$2 / 1e9).round().clamp(bars.fold(0.0, (a, x) => a + x.$2 / 1e9).round() ~/ 25 + 1, 1 << 30),
                  child: Container(
                    // Forge OS in the accent, the rest in steps of the ink:
                    // any accent stays apart from them, and each is named.
                    color: switch (b.$3) { 'forge' => l.accent, 'windows' => l.wash(0.30), 'other' => l.wash(0.18), _ => l.wash(0.07) },
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.centerLeft,
                    child: Text(b.$1,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: b.$3 == 'forge' ? l.strong.copyWith(color: l.onAccent) : l.strong),
                  ),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// Today and after, from what is known before the plan is made. The last check
/// draws the plan's own.
List<Widget> _preview(BuildContext context, Model m) {
  final l = Look.of(context);
  final d = m.chosen!;
  final size = d['size'] as int;
  final parts = m.parts.where((p) => p['container'] != true).toList();
  final win = m.windowsPart;
  final before = <(String, int, String)>[];
  var free = size;
  for (final p in parts) {
    final s = p['size'] as int;
    free -= s;
    if (s < size ~/ 100) continue;
    final isWindows = p['path'] == win?['path'];
    before.add(('${isWindows ? 'Windows and your files' : _partName(p)}, ${sizeText(s)}', s, isWindows ? 'windows' : 'other'));
  }
  if (parts.isEmpty) {
    before.add((d['empty'] == true ? 'Empty' : 'Files, ${sizeText(size)}', size, d['empty'] == true ? 'free' : 'other'));
  } else if (free > size ~/ 100) {
    before.add(('Free, ${sizeText(free)}', free, 'free'));
  }
  final after = <(String, int, String)>[];
  if (m.mode == 'beside' && m.besideBlocked == null && win != null) {
    final forge = m.forgeGb * gb;
    final left = (win['size'] as int) - forge;
    // Everything else on the disk stays where it is.
    for (final b in before) {
      if (b.$3 != 'windows') {
        after.add(b);
        continue;
      }
      after.add(('Windows and your files, ${sizeText(left)}', left, 'windows'));
      after.add(('$osName, ${m.forgeGb} GB', forge, 'forge'));
    }
  } else if (m.mode == 'erase') {
    after.add(('$osName, ${sizeText(size)}', size, 'forge'));
  } else {
    after.add((m.mode == 'own' ? 'You choose each part on the next screen' : 'Choose what happens to this disk', size, 'free'));
  }
  return [
    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('Today', style: l.small), Text(sizeText(size), style: l.small)]),
    _gap(8),
    Bars(before),
    _gap(14),
    Text('After installing', style: l.small),
    _gap(8),
    Bars(after),
  ];
}

String _partName(Json p) {
  if (p['esp'] == true) return 'Start-up files';
  return switch (p['fstype'] as String) {
    'ntfs' => 'Files (NTFS)',
    'BitLocker' => 'BitLocker',
    'crypto_LUKS' => 'Encrypted',
    '' => 'Unknown',
    'ext4' || 'ext3' || 'btrfs' || 'xfs' => 'Linux (${p['fstype']})',
    final other => other,
  };
}

List<Widget> diskScreen(BuildContext context, Model m) {
  final l = Look.of(context);
  final d = m.chosen;
  if (d == null) return [_Notice(m.problem ?? 'No disk that can be used was found.'), _gap(), Btn('Look again', onTap: m.rescan)];
  final blocked = m.besideBlocked;
  final windows = m.hasWindows;
  final modes = [
    if (windows) ('beside', 'Beside Windows', 'Keep both and choose when you start up'),
    ('erase', 'Use the whole disk', d['empty'] == true ? 'The disk is empty' : (windows ? 'Erases Windows and every file on it' : 'Erases every file on it')),
    ('own', 'Set it up myself', 'Choose partitions and file systems'),
  ];
  return [
    for (final (i, x) in m.disks.indexed) ...[
      if (i > 0) _gap(10),
      Option(
        selected: i == m.disk,
        autofocus: i == m.disk,
        onTap: () => m.pickDisk(i),
        child: Row(children: [
          DriveIcon(color: l.ink),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(x['name'] as String, style: l.strong, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(m.describe(x), style: l.small),
            ]),
          ),
          const SizedBox(width: 14),
          Text(x['size_text'] as String, style: l.strong),
        ]),
      ),
    ],
    for (final r in m.refused) Padding(padding: const EdgeInsets.only(top: 6, left: 4), child: Text('${r['name']} isn’t offered. ${r['why']}', style: l.small)),
    _gap(16),
    IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, x) in modes.indexed) ...[
          if (i > 0) _gap(10),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 100),
              child: Option(
                selected: x.$1 == m.mode,
                onTap: () => m.pickMode(x.$1),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(x.$2, style: l.strong), _gap(4), Text(x.$3, style: l.small)]),
              ),
            ),
          ),
        ],
      ]),
    ),
    _gap(18),
    if (m.mode == 'beside' && blocked != null) ...[_Notice(blocked), _gap(14)],
    ..._preview(context, m),
    if (m.mode == 'beside' && blocked == null) ...[
      _gap(14),
      ForgeSlider(
        palette: l.palette,
        label: 'Space for $osName',
        format: (v) => '${v.round()} GB',
        min: m.splitMin.toDouble(),
        max: m.splitMax.toDouble() + (m.splitMax == m.splitMin ? 1 : 0),
        divisions: m.splitMax > m.splitMin ? (m.splitMax - m.splitMin) ~/ 10 : null,
        value: m.forgeGb.toDouble(),
        onChanged: (v) => m.setSplit(v.round()),
      ),
    ],
  ];
}

List<Widget> partitions(BuildContext context, Model m) {
  final l = Look.of(context);
  final uefi = m.info?['firmware'] != 'bios';
  String describe(Json p) =>
      '${(p['path'] as String).replaceFirst('/dev/', '')}, ${p['size_text']}, ${p['esp'] == true ? 'EFI' : (p['fstype'] as String).isEmpty ? 'not formatted' : p['fstype']}${(p['label'] as String).isEmpty ? '' : ', “${p['label']}”'}';
  List<(String, String)> items(String none, {bool Function(Json)? only}) => [
        ('', none),
        for (final p in m.parts)
          if (p['container'] != true && (only == null || only(p))) (p['path'] as String, describe(p)),
      ];
  Widget pick(String label, String? value, ValueChanged<String?> set, String none, {bool Function(Json)? only, bool first = false}) => Select<String>(
        label,
        value: value ?? '',
        autofocus: first,
        items: items(none, only: only),
        onChanged: (v) => m.edit(() => set(v.isEmpty ? null : v)),
      );
  return [
    pick('$osName (erased, btrfs)', m.ownRoot, (v) => m.ownRoot = v, 'Choose a partition', first: true),
    _gap(),
    if (uefi) ...[pick('EFI partition (kept, files are added)', m.ownEsp, (v) => m.ownEsp = v, 'Choose the EFI partition', only: (p) => p['esp'] == true), _gap()],
    pick('/boot (erased, ext4; needed to lock the disk)', m.ownBoot, (v) => m.ownBoot = v, 'No separate /boot'),
    _gap(),
    pick('/home (optional)', m.ownHome, (v) => m.ownHome = v, 'No separate /home'),
    if (m.ownHome != null) ...[
      _gap(8),
      Tick(value: m.formatHome, onChanged: (v) => m.edit(() => m.formatHome = v), child: Text('Erase /home (otherwise its files are kept)', style: l.body)),
    ],
    _gap(20),
    Text('To make, resize or delete partitions, use the partition editor, then look again.', style: l.small),
    _gap(10),
    Wrap(spacing: 10, runSpacing: 10, children: [
      Btn('Open partition editor', onTap: m.backend.openPartitionEditor),
      Btn('Look again', onTap: m.rescan),
    ]),
    if (m.partitionsProblem != null) ...[_gap(), Text(m.partitionsProblem!, style: l.small)],
  ];
}

List<Widget> you(BuildContext context, Model m) {
  final l = Look.of(context);
  final problem = m.youProblem;
  final typed = m.password.isNotEmpty;
  Widget two(Widget a, Widget b) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: a), _gap(), Expanded(child: b)]);
  return [
    two(Entry('Your name', value: m.name, onChanged: m.setName, autofocus: true), Entry('Username', value: m.username, onChanged: m.setUsername)),
    _gap(),
    two(
      Entry('Password', value: m.password, secret: true, onChanged: (v) => m.edit(() => m.password = v)),
      Entry('Password again', value: m.again, secret: true, onChanged: (v) => m.edit(() => m.again = v)),
    ),
    _gap(12),
    Semantics(
      liveRegion: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 20),
        child: Text(typed || m.name.isNotEmpty ? problem ?? 'Good password. The two match.' : '', style: l.small),
      ),
    ),
    _gap(12),
    Entry('Computer name', value: m.hostname, onChanged: (v) => m.edit(() => m.hostname = v)),
    if (m.tier.isNotEmpty) ...[
      _gap(),
      Select<String>(
        'This computer',
        value: m.tier,
        items: [for (final t in m.tiers['items'] as List) (t['id'] as String, t['name'] as String)],
        onChanged: (v) => m.edit(() => m.tier = v),
      ),
      _gap(8),
      Text([for (final t in m.tiers['items'] as List) if (t['id'] == m.tier) t['description'] as String].join(), style: l.small),
    ],
    _gap(16),
    _Panel(
      padding: const EdgeInsets.all(14),
      child: Tick(
        top: true,
        value: m.encrypt,
        onChanged: (v) => m.edit(() => m.encrypt = v),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Lock the disk with this password', style: l.strong),
          Text('If the computer is lost or stolen, nobody can read your files. You also get a recovery key at the end. Without the password or that key, your files can’t be recovered.',
              style: l.small),
        ]),
      ),
    ),
  ];
}

/// The program groups. Nothing is ticked until the person ticks it.
List<Widget> programs(BuildContext context, Model m) {
  final l = Look.of(context);
  final network = m.machine.network;
  return [
    Text('What you tick is downloaded while setting up. That needs the internet and makes setup take longer. You can also add these later in Welcome.', style: l.body),
    _gap(12),
    for (final (i, g) in m.offered.indexed) ...[
      Tick(
        top: true,
        panel: true,
        autofocus: i == 0,
        value: m.picked.contains(g['id']),
        onChanged: (v) => m.pickGroup(g['id'] as String, v),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(g['name'] as String, style: l.strong),
          Text(g['description'] as String, style: l.small),
        ]),
      ),
      _gap(6),
    ],
    if (network == 'Not connected') ...[
      _gap(4),
      _Notice('No network connection. Connect now, or add these later in Welcome.', action: Btn('Connect to Wi-Fi', onTap: m.openWifi)),
      if (m.wifiProblem != null) Text(m.wifiProblem!, style: l.small),
    ] else if (network.isNotEmpty) ...[
      _gap(4),
      Text('Connected to a network ($network).', style: l.small),
    ],
  ];
}

List<Widget> check(BuildContext context, Model m) {
  final l = Look.of(context);
  final s = m.summary;
  if (s == null) {
    return [
      if (m.planning) Text('Working out what will change…', style: l.body),
      if (m.problem != null) ...[_Notice(m.problem!), _gap(), Text('Nothing on any disk was changed.', style: l.small)],
    ];
  }
  return [
    _Loud(s['loss'] as String, s['loss_more'] as String),
    _gap(12),
    // No row for programs when there is no screen to change it on.
    for (final f in (s['facts'] as List).where((f) => m.offered.isNotEmpty || (f as Json)['name'] != 'Programs')) ...[
      _Panel(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(children: [
            SizedBox(width: 110, child: Text((f as Json)['name'] as String, style: l.small)),
            Expanded(child: Text(f['value'] as String, style: l.strong)),
            Btn('Change',
                label: 'Change ${(f['name'] as String).toLowerCase()}',
                // Language is on the first screen; the keyboard on the next.
                onTap: () => m.go(f['name'] == 'Language' ? Screen.start : const [Screen.welcome, Screen.disk, Screen.you, Screen.programs][f['screen'] as int])),
          ]),
        ),
      ),
      _gap(8),
    ],
  ];
}

/// The last tick. It stays above the buttons, never scrolled out of sight.
Widget? pinned(BuildContext context, Model m) {
  final s = m.summary;
  if (m.screen != Screen.check || s == null) return null;
  return Tick(value: m.confirmed, autofocus: true, onChanged: m.setConfirmed, child: Text(s['confirm'] as String, style: Look.of(context).body));
}

class Installing extends StatelessWidget {
  const Installing(this.m, {super.key});

  final Model m;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final still = MediaQuery.of(context).disableAnimations;
    return LayoutBuilder(
      builder: (context, box) {
        // On a short screen the big number gives room to the list.
        final big = box.maxHeight > 420;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${m.percent}%',
                style: l.body.copyWith(fontSize: big ? 112 : 56, height: 1, letterSpacing: big ? -5 : -2, fontVariations: const [FontVariation('wght', 300)])),
            _gap(big ? 10 : 4),
            Text(m.timeLeft, style: l.body.copyWith(fontSize: big ? 18 : 15)),
            _gap(big ? 22 : 10),
            Semantics(
              label: 'Installing',
              value: '${m.percent}%',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: Container(
                  height: 10,
                  color: l.wash(0.15),
                  alignment: Alignment.centerLeft,
                  child: AnimatedFractionallySizedBox(
                    duration: still ? Duration.zero : const Duration(milliseconds: 400),
                    widthFactor: m.percent / 100,
                    heightFactor: 1,
                    child: DecoratedBox(decoration: BoxDecoration(color: l.accent, borderRadius: BorderRadius.circular(5))),
                  ),
                ),
              ),
            ),
          ]),
          Column(children: [
            _gap(10),
            for (final j in m.jobs)
              Container(
                margin: const EdgeInsets.only(top: 4),
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: big ? 10 : 4),
                decoration: BoxDecoration(color: j.now ? l.selected : Colors.transparent, borderRadius: BorderRadius.circular(14)),
                child: Row(children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: j.done || j.now ? l.accent : l.wash(0.22)),
                  ),
                  const SizedBox(width: 14),
                  Expanded(child: Text(j.name, style: l.strong.copyWith(color: j.done || j.now ? l.ink : l.dim))),
                  Text(j.done ? 'Done' : j.now ? 'Now' : '', style: l.small),
                ]),
              ),
          ]),
        ]);
      },
    );
  }
}

/// The recovery key and the tick that lets the screen be left; nothing when the
/// disk isn't locked.
List<Widget> _recoveryKey(BuildContext context, Model m, String why) {
  final l = Look.of(context);
  final key = m.recoveryKey?.split('-');
  return [
    if (key != null) ...[
      _Panel(
        padding: const EdgeInsets.all(22),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Your recovery key', style: l.strong.copyWith(fontSize: 17)),
          _gap(6),
          Text(why, style: l.small),
          _gap(16),
          Semantics(
            label: 'Recovery key: ${key.map((g) => g.split('').join(' ')).join(', dash, ')}',
            child: ExcludeSemantics(
              child: Column(children: [
                for (var row = 0; row < key.length; row += 4) ...[
                  if (row > 0) _gap(10),
                  Row(children: [
                    for (var i = row; i < row + 4 && i < key.length; i++) ...[
                      if (i > row) _gap(10),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: l.selected, borderRadius: BorderRadius.circular(12)),
                          child: Text(key[i], style: l.strong.copyWith(fontSize: 21, letterSpacing: 1)),
                        ),
                      ),
                    ],
                  ]),
                ],
              ]),
            ),
          ),
          _gap(14),
          Tick(value: m.keptKey, autofocus: true, onChanged: m.setKeptKey, child: Text('I have written it down', style: l.body)),
        ]),
      ),
      _gap(18),
    ],
  ];
}

List<Widget> done(BuildContext context, Model m) {
  final l = Look.of(context);
  return [
    ..._recoveryKey(context, m, 'Write this down and keep it away from the computer. It opens your disk if you forget your password. Type it with a dash between the groups. It isn’t shown again.'),
    if (m.doneNote != null) ...[
      _Panel(child: Text(m.doneNote!, style: l.body)),
      _gap(12),
    ],
    _Panel(
      child: Column(children: [
        for (final (i, line) in ((m.summary?['done'] as List?) ?? const ['It was checked and will start on its own']).indexed) ...[
          if (i > 0) _gap(12),
          Row(children: [Icon(Icons.check, size: 18, color: l.accent), const SizedBox(width: 12), Expanded(child: Text(line as String, style: l.body))]),
        ],
      ]),
    ),
  ];
}

List<Widget> failed(BuildContext context, Model m) {
  final l = Look.of(context);
  return [
    Semantics(liveRegion: true, child: _Loud('Setup stopped', m.failure)),
    _gap(12),
    _Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Your disk', style: l.strong),
        _gap(4),
        Text(m.diskState, style: l.body),
      ]),
    ),
    _gap(12),
    if (m.recoveryKey != null) ..._recoveryKey(context, m, 'Your disk was already locked when setup stopped. Write this down: it opens the disk if your password doesn’t. It isn’t shown again.'),
    Wrap(spacing: 10, runSpacing: 10, children: [
      if (m.logPath.isNotEmpty) Btn(m.log == null ? 'Show the log' : 'Hide the log', onTap: m.showLog, autofocus: m.recoveryKey == null),
      Btn('Start over', onTap: m.canNext ? m.startOver : null),
    ]),
    if (m.log != null) ...[
      _gap(12),
      _Panel(child: SelectableText(m.log!, style: l.small.copyWith(fontSize: 12, fontFamily: 'monospace', fontVariations: const []))),
    ],
  ];
}
