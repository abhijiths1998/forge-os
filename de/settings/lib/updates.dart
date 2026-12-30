// The Updates page (docs/UPDATES.md). It only shows what `rekindle --json`
// says and asks it to do things: nothing is decided here.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

/// Runs `rekindle --json ARGS` and gives the status it ends with. [step] hears
/// what it is busy with on the way.
typedef Rekindle = Future<Map<String, dynamic>> Function(List<String> args, {void Function(String)? step});

Future<Map<String, dynamic>> rekindle(List<String> args, {void Function(String)? step}) async {
  var last = <String, dynamic>{};
  try {
    final p = await Process.start('rekindle', ['--json', ...args]);
    unawaited(p.stderr.drain<void>());
    await for (final line in p.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
      final Object? v;
      try {
        v = jsonDecode(line);
      } on FormatException {
        continue;
      }
      if (v is! Map<String, dynamic>) continue;
      if (v['step'] case final String s) {
        step?.call(s);
      } else {
        last = v;
      }
    }
  } on ProcessException {
    return {'state': 'missing'};
  }
  return last;
}

class UpdatesPage extends StatefulWidget {
  const UpdatesPage({super.key, required this.palette, this.run = rekindle, this.now});

  final ForgePalette palette;
  final Rekindle run;
  final DateTime Function()? now;

  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

/// What the top card says and offers.
class _Card {
  const _Card(this.big, this.small, {this.button, this.act, this.filled = true, this.second, this.act2, this.third, this.act3});
  final String big, small;
  final String? button, second, third;
  final VoidCallback? act, act2, act3;
  final bool filled;
}

class _UpdatesPageState extends State<UpdatesPage> {
  Map<String, dynamic> _s = const {};
  String? _busy;
  bool _largest = false;
  String? _error;
  /// The apps just updated without a restart, to name them.
  List<String> _updated = const [];
  Timer? _poll;
  int _ticks = 0;

  ForgePalette get p => widget.palette;
  DateTime get _now => widget.now?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _status();
    // Downloads started by the timer, and what root does, show by themselves.
    // A run of "Update" counts down in seconds.
    _poll = Timer.periodic(const Duration(seconds: 1), (_) {
      final often = _s['state'] == 'countdown' || ++_ticks % 2 == 0;
      final going = _s['run'] == true || const {'downloading', 'preparing', 'installing'}.contains(_s['state']);
      if (often && (_busy != null || going)) _status();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _status() async {
    final s = await widget.run(['status']);
    if (mounted && s.isNotEmpty) setState(() => _s = s);
  }

  /// One command; its error stays on the card until the next one.
  Future<Map<String, dynamic>> _do(List<String> args, {String? busy}) async {
    setState(() {
      _busy = busy ?? _busy;
      _error = null;
    });
    final s = await widget.run(args, step: (t) {
      if (mounted) setState(() => _busy = t);
    });
    if (!mounted) return s;
    setState(() {
      if (s.isNotEmpty) _s = s;
      _busy = null;
      _error = s['error'] as String?;
    });
    return s;
  }

  Future<bool> _ask(String head, String text, String yes) async {
    final s = StillWater.of(p);
    return await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            backgroundColor: p.surface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            title: Text(head, style: s.strong.copyWith(fontSize: 22)),
            content: SizedBox(width: 400, child: Text(text, style: s.body.copyWith(color: p.dimText))),
            actions: [
              PillButton(palette: p, label: 'Not now', onTap: () => Navigator.pop(c, false)),
              PillButton(palette: p, label: yes, filled: true, onTap: () => Navigator.pop(c, true)),
            ],
          ),
        ) ??
        false;
  }

  Map<String, dynamic>? get _available => _s['available'] as Map<String, dynamic>?;
  bool get _needsRestart => _available?['restart'] != false;
  List<String> get _apps => [for (final n in _available?['forge_packages'] as List? ?? const []) '$n'];

  /// The one button: asks for the password once, then does everything by
  /// itself, also with this window closed.
  Future<void> _update() async {
    final names = _needsRestart ? const <String>[] : _apps;
    final s = await _do(['update'], busy: 'Starting the update');
    if (mounted && s['error'] == null) setState(() => _updated = names);
  }

  Future<void> _goBack() async {
    final old = _s['back_version'];
    final yes = await _ask(
        'Go back to Forge $old?',
        'The computer restarts into version $old. Your home folder, Wi-Fi networks and Bluetooth devices stay. '
            'The rest of the system disk goes back to how it was before the update: installed programs, settings '
            'in /etc (a new password, a new user, a printer) and what programs keep in /var, such as databases and '
            'virtual machine disks. What is there now is kept for 14 days, or until an update needs the room.',
        'Restart and go back');
    if (yes && mounted) await _do(['back'], busy: 'Going back to Forge $old');
  }

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'
  ];

  static String _time(int seconds) {
    final t = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  String _day(Object? seconds) {
    final t = DateTime.fromMillisecondsSinceEpoch(((seconds as num?)?.toInt() ?? 0) * 1000);
    final now = _now;
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return 'today at ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }
    return 'on ${t.day} ${_months[t.month - 1]}';
  }

  static String _size(num bytes) => bytes >= 1e9 ? '${(bytes / 1e9).toStringAsFixed(1)} GB' : '${(bytes / 1e6).ceil()} MB';

  static String _title(String package) => package.split('-').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');

  static String _list(List<String> names) {
    final n = [for (final x in names) _title(x)];
    if (n.length > 4) return '${n.take(3).join(', ')} and ${n.length - 3} more';
    return n.length < 2 ? n.join() : '${n.take(n.length - 1).join(', ')} and ${n.last}';
  }

  /// Names a person knows, for the large packages of Arch's.
  static const _plain = {
    'linux': 'Linux kernel',
    'linux-headers': 'Linux kernel headers',
    'linux-lts': 'Linux long-term kernel',
    'linux-zen': 'Linux Zen kernel',
    'linux-zen-headers': 'Linux Zen kernel headers',
    'nvidia-utils': 'NVIDIA graphics driver',
    'nvidia-open-dkms': 'NVIDIA kernel driver',
    'opencl-nvidia': 'NVIDIA compute driver',
    'cuda': 'NVIDIA CUDA toolkit',
    'cccl': 'NVIDIA CUDA libraries',
    'ollama-cuda': 'Ollama for NVIDIA CUDA',
    'ollama-vulkan': 'Ollama for Vulkan',
    'mesa': 'Graphics libraries (Mesa)',
    'llvm-libs': 'Compiler libraries (LLVM)',
    'glibc': 'C library (glibc)',
    'brave-bin': 'Brave browser',
  };

  static String _name(String package) {
    final plain = _plain[package];
    if (plain != null) return plain;
    if (package == 'linux-firmware') return 'Hardware firmware';
    const firmware = 'linux-firmware-';
    if (package.startsWith(firmware)) return 'Hardware firmware for ${_title(package.substring(firmware.length))}';
    return _title(package);
  }

  /// What is coming: Forge's part, Arch's, both together, and Arch's largest.
  List<Widget> _offer(StillWater s, Map<String, dynamic> a) {
    final forgeBytes = a['forge_bytes'] as num?, systemBytes = a['system_bytes'] as num?;
    // An older rekindle doesn't say the parts.
    if (forgeBytes == null || systemBytes == null) return const [];
    final ready = _s['state'] == 'ready';
    String left(num bytes) => ready || bytes == 0 ? 'downloaded' : _size(bytes);
    String count(int n) => n == 1 ? '1 package' : '$n packages';
    final forge = _apps.length;
    final system = (a['system_packages'] as num?)?.toInt() ?? 0;
    final largest = [for (final n in a['largest'] as List? ?? const []) n as Map<String, dynamic>];
    Widget line(String what, String size, TextStyle style) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: MergeSemantics(
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Text(what, style: style)),
              const SizedBox(width: 16),
              Text(size, style: style),
            ]),
          ),
        );
    return [
      const SizedBox(height: 14),
      if (forge > 0) line('Forge, ${count(forge)}', left(forgeBytes), s.body),
      if (system > 0) line('System (Arch), ${count(system)}', left(systemBytes), s.body),
      if (system > 0 && largest.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              expanded: _largest,
              child: PillButton(
                  palette: p,
                  label: _largest ? 'Hide largest' : 'Largest',
                  onTap: () => setState(() => _largest = !_largest)),
            ),
          ),
        ),
        if (_largest)
          for (final n in largest)
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: line(_name('${n['name']}'),
                  '${_size((n['bytes'] as num?) ?? 0)}${n['here'] == true || ready ? ', downloaded' : ''}', s.small),
            ),
      ],
      if (forge > 0 && system > 0 && !ready && forgeBytes + systemBytes > 0)
        line('Total to download', left(forgeBytes + systemBytes), s.strong),
    ];
  }

  String _parts(Map<String, dynamic> a) {
    final system = (a['system_packages'] as num?)?.toInt() ?? 0;
    final kernel = a['kernel'];
    return [
      if (_apps.isNotEmpty) _list(_apps),
      if (system > 0) '$system system ${system == 1 ? 'package' : 'packages'}${kernel == null ? '' : ' with Linux $kernel'}',
    ].join(', and ');
  }

  _Card _card() {
    final a = _available;
    final version = a?['version'];
    final installed = _s['installed'];
    final forge = a?['forge'] == true;
    final name = forge ? 'Forge $version' : 'the system update';
    final message = '${_s['message'] ?? ''}';
    void check() => _do(['check'], busy: 'Looking for updates');
    switch (_s['state']) {
      case null:
        return const _Card('Updates', 'One moment.');
      case 'missing':
        return const _Card('Updates are not set up here', 'The updater, rekindle, is not installed on this computer.');
      case 'available' || 'ready' || 'downloading' when !_needsRestart:
        final count = _apps.length;
        return _Card(count == 1 ? '1 app has an update' : '$count apps have updates', '${_list(_apps)}. No restart needed.',
            button: 'Update', act: _update);
      case 'available':
        // The sizes are listed below; an older rekindle has only the total.
        final size = a?['forge_bytes'] == null ? ': ${_size((a?['download_bytes'] as num?) ?? 0)} to download' : '';
        return _Card(forge ? 'Forge $version is here' : 'System updates are here',
            '${_parts(a!)}$size. One password now, and a restart at the end.',
            button: 'Update', act: _update);
      case 'ready':
        return _Card(forge ? 'Forge $version is ready' : 'Updates are ready',
            'Already downloaded. One password, and the computer restarts to finish. Your files are not touched.',
            button: 'Update', act: _update);
      case 'downloading':
        final total = ((a?['download_bytes'] as num?) ?? 0).toDouble();
        final done = ((_s['downloaded_bytes'] as num?) ?? 0).toDouble();
        return _Card(forge ? 'Downloading Forge $version' : 'Downloading updates',
            '${_size(done.clamp(0, total))} of ${_size(total)}. You can keep working.',
            button: 'Update', act: _update, second: 'Pause', act2: () => _do(['pause']));
      case 'updating':
        return _Card(a == null ? 'Updating' : (forge ? 'Updating to Forge $version' : 'Updating the system'),
            '$message.${_s['percent'] == null ? '' : ' ${_s['percent']} %.'} You can close this window.',
            button: message.startsWith('Downloading') ? 'Pause' : null,
            act: () => _do(['pause']),
            filled: false,
            second: 'Cancel',
            act2: () => _do(['cancel']));
      case 'paused':
        return _Card('The update is paused', 'It goes on from where it stopped.',
            button: 'Go on', act: () => _do(['resume']), second: 'Cancel', act2: () => _do(['cancel']));
      case 'consent':
        return _Card('Update with no way back?', '$message If the update goes wrong, this computer cannot return to how it is now.',
            button: 'Update all the same', act: () => _do(['without-undo']), second: 'Cancel', act2: () => _do(['cancel']));
      case 'countdown':
        final left = (_s['seconds'] as num?)?.toInt() ?? 0;
        return _Card('Restarting in $left ${left == 1 ? 'second' : 'seconds'}', '$message.',
            button: 'Restart now', act: () => _do(['restart']), second: 'Later', act2: () => _do(['later']));
      case 'waiting-restart':
        return _Card('Ready: the restart waits', '$message It restarts when that is over.',
            button: 'Restart now', act: () => _do(['restart']), second: 'Later', act2: () => _do(['later']));
      case 'preparing':
        return _Card('Getting $name ready', message.isEmpty ? 'This takes a moment.' : message);
      case 'needs-restart':
        final tonight = _s['tonight'] == true;
        return _Card(tonight ? 'Installs when you shut down' : 'Restart to update',
            tonight
                ? 'Shut down with the charger plugged in: the computer updates, then turns off.'
                : 'Everything is ready. It installs when the computer restarts.',
            button: 'Restart now',
            act: () => _do(['restart']),
            second: tonight ? null : 'Install when I shut down',
            act2: () => _do(['tonight']),
            third: 'Not after all',
            act3: () => _do(['cancel']));
      case 'installing':
        return const _Card('Updating', 'Please leave the computer on.');
      case 'refused':
        return _Card('This download was not genuine', '$message Nothing was installed.', button: 'Try again', act: _update);
      case 'failed':
        return _Card(a == null ? 'No update found' : 'The update did not work', message,
            button: 'Try again', act: a == null ? check : _update);
      case 'went-back':
        return _Card('You are back on Forge $installed', '$message Your home folder is as it was.',
            button: a == null ? 'Look now' : 'Try $version again',
            act: a == null ? check : _update,
            second: a == null ? null : 'Wait for the next version',
            act2: () => _do(['skip']));
      case 'offline':
        return _Card('No internet connection', 'Forge will look again when you are connected. You have version $installed.',
            button: 'Try again', act: check);
      case 'waiting':
        return _Card('Some updates are waiting', message, button: 'Look now', act: check, filled: false);
      case 'updated':
        final live = _s['without_restart'] == true && _updated.isNotEmpty;
        return _Card(
            'Forge is up to date',
            live
                ? '${_list(_updated)} ${_updated.length == 1 ? 'was' : 'were'} updated just now. They open in the new version next time.'
                : 'Version $installed, installed ${_day(_s['updated_at'])}.',
            button: 'Look now', act: check, filled: false);
      default:
        final checked = (_s['checked'] as num?) ?? 0;
        return _Card('Forge is up to date', 'Version $installed.${checked > 0 ? ' Last looked ${_day(checked)}.' : ''}',
            button: 'Look now', act: check, filled: false);
    }
  }

  /// Under the bar: how far, which step, how long, and whether to worry. An
  /// older rekindle says only how far.
  List<Widget> _progress(StillWater s) {
    final step = _s['step'], steps = _s['steps'];
    final elapsed = (_s['elapsed'] as num?)?.toInt();
    final quiet = (_s['quiet_since'] as num?)?.toInt();
    final where = [
      if (step is num && steps is num) 'Step $step of $steps',
      if (elapsed != null) elapsed < 60 ? 'under a minute so far' : '${elapsed ~/ 60} min so far',
    ].join(', ');
    return [
      const SizedBox(height: 8),
      if (where.isNotEmpty) Text(where, style: s.small),
      if (quiet != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Semantics(
              liveRegion: true,
              child: Text('Still working. Nothing has moved since ${_time(quiet)}. Keep the computer plugged in.', style: s.small)),
        )
      else if (_s['long'] == true)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('This can take several minutes. Keep the computer plugged in.', style: s.small),
        ),
    ];
  }

  Widget _top() {
    final s = StillWater.of(p);
    var card = _card();
    final busy = _busy;
    // A command of our own is running: its steps, and nothing to press twice.
    if (busy != null && _s['state'] != 'downloading' && _s['run'] != true) card = _Card(card.big, '$busy.', filled: false);
    final total = ((_available?['download_bytes'] as num?) ?? 0).toDouble();
    final done = ((_s['downloaded_bytes'] as num?) ?? 0).toDouble();
    final note = '${_s['note'] ?? ''}';
    final error = _s['state'] == 'refused' || _s['state'] == 'failed' ? null : _error ?? (note.isEmpty ? null : note);
    final percent = (_s['percent'] as num?)?.toDouble();
    final double? fraction = _s['state'] == 'downloading'
        ? (total > 0 ? (done / total).clamp(0, 1).toDouble() : null)
        : (percent == null ? null : percent / 100);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 24),
      decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(18)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 18, runSpacing: 14, children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(card.big, style: s.body.copyWith(fontSize: 28, fontWeight: FontWeight.w300, letterSpacing: -0.5, height: 1.2)),
              const SizedBox(height: 6),
              Semantics(
                  liveRegion: _s['state'] == 'updating',
                  child: Text(card.small, style: s.body.copyWith(color: p.dimText))),
              if (error != null) ...[const SizedBox(height: 6), Text(error, style: s.body.copyWith(color: p.negative))],
            ]),
          ),
          Wrap(spacing: 10, runSpacing: 8, children: [
            if (card.third != null) PillButton(palette: p, label: card.third!, onTap: card.act3),
            if (card.second != null) PillButton(palette: p, label: card.second!, onTap: card.act2),
            if (card.button != null) PillButton(palette: p, label: card.button!, filled: card.filled, onTap: card.act),
          ]),
        ]),
        if (_available != null && const {'available', 'ready', 'downloading'}.contains(_s['state']))
          ..._offer(s, _available!),
        if (const {'downloading', 'preparing', 'updating', 'paused'}.contains(_s['state'])) ...[
          const SizedBox(height: 18),
          // A node of its own, so that a screen reader can come back to it.
          Semantics(
            container: true,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                minHeight: 6,
                semanticsLabel: 'Progress',
                semanticsValue: fraction == null ? null : '${(fraction * 100).floor()} %',
                // With motion turned off, nothing slides where nothing is known.
                value: fraction ?? (MediaQuery.of(context).disableAnimations ? 0 : null),
                color: p.accent,
                  backgroundColor: p.selected),
            ),
          ),
          if (_s['state'] != 'downloading') ..._progress(s),
        ],
      ]),
    );
  }

  Widget _tile(String title, String? subtitle, Widget? trailing) {
    final s = StillWater.of(p);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(18, 10, 12, 10),
      decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: s.strong),
            if (subtitle != null) Text(subtitle, style: s.small),
          ]),
        ),
        if (trailing != null) ...[const SizedBox(width: 16), trailing],
      ]),
    );
  }

  /// Off until chosen; chosen, it says when, and can be taken back until then.
  Widget _choice(String what, String title, String text, bool chosen) => _tile(
        title,
        chosen ? '$text\nChosen: it happens with the next update.' : text,
        Semantics(
          label: title,
          child: Switch(value: chosen, onChanged: (v) => _do(['choose', what, v ? 'on' : 'off'])),
        ),
      );

  /// Installed programs that the next update makes safer (the security check).
  List<Widget> _security(StillWater s) {
    final found = _s['security'] as Map<String, dynamic>? ?? const {};
    final items = [for (final n in found['items'] as List? ?? const []) n as Map<String, dynamic>];
    if (items.isEmpty) return const [];
    const shown = 6;
    const levels = {'critical': 'Critical', 'high': 'High', 'medium': 'Medium', 'low': 'Low'};
    return [
      SectionLabel('Security fixes waiting', palette: p),
      for (final n in items.take(shown))
        MergeSemantics(
          child: _tile(
            _name('${n['package']}'),
            '${n['what']}',
            levels[n['severity']] == null
                ? null
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    // A dot carries the colour: coloured words are hard to read on glass.
                    if (n['severity'] == 'critical') ...[
                      Container(width: 8, height: 8, decoration: BoxDecoration(color: p.negative, shape: BoxShape.circle)),
                      const SizedBox(width: 8),
                    ],
                    Text(levels[n['severity']]!, style: s.strong),
                  ]),
          ),
        ),
      if (items.length > shown) _tile('And ${items.length - shown} more', 'The update fixes them all.', null),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = StillWater.of(p);
    final state = _s['state'];
    final notes = [for (final n in _available?['notes'] as List? ?? const []) n as Map<String, dynamic>];
    final settings = _s['settings'] as Map<String, dynamic>? ?? const {};
    final held = [for (final n in _s['held'] as List? ?? const []) '$n'];
    final heldWhy = '${_s['held_why'] ?? ''}';
    // What Rekindle keeps back by itself is said in `heldWhy`, not by your settings.
    final kept = _s['kept_back'] as List? ?? const [];
    final heldByYou = [for (final n in held) if (!kept.contains(n)) n];
    final merged = [for (final n in _s['new_config_files'] as List? ?? const []) '$n'];
    final cleanup = _s['cleanup'] as Map<String, dynamic>? ?? const {};
    final cleaned = '${cleanup['done'] ?? ''}';
    final cleaning = '${cleanup['waiting'] ?? ''}';
    final waits = '${_s['system_waits'] ?? ''}';
    Widget toggle(String key, String title, String text) => _tile(
          title,
          text,
          Switch(value: settings[key] == true, onChanged: (v) => _do(['settings', key, v ? 'on' : 'off'])),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _top(),
      ..._security(s),
      if (notes.isNotEmpty && _needsRestart && const {'available', 'downloading', 'ready', 'updating'}.contains(state)) ...[
        SectionLabel('New in ${_available?['version']}', palette: p),
        LayoutBuilder(builder: (context, box) {
          final across = box.maxWidth >= 620 ? 3 : 1;
          final width = (box.maxWidth - 8 * (across - 1)) / across;
          return Wrap(spacing: 8, runSpacing: 8, children: [
            for (final n in notes)
              Container(
                width: width,
                padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 13),
                decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(14)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${n['title']}', style: s.strong),
                  const SizedBox(height: 3),
                  Text('${n['text']}', style: s.small),
                ]),
              ),
          ]);
        }),
      ],
      if (state != null && state != 'missing') ...[
        SectionLabel('How updates arrive', palette: p),
        _tile(
          'Look for updates',
          null,
          Segmented<String>(
            palette: p,
            options: const {'daily': 'Daily', 'weekly': 'Weekly', 'asked': 'When I ask'},
            value: '${settings['look'] ?? 'daily'}',
            onChanged: (v) => _do(['settings', 'look', v]),
          ),
        ),
        toggle('download', 'Download by itself', 'Never on a phone hotspot or another metered connection'),
        toggle('early', 'Early versions', 'New things sooner, with more rough edges'),
        // An older rekindle has no such check.
        if (settings.containsKey('security'))
          toggle('security', 'Security check',
              'Tells you when an update fixes a security problem. Nothing about this computer is sent.'),
      ],
      if (_s['choices'] case final Map<String, dynamic> choices) ...[
        SectionLabel('Clean-up', palette: p),
        if (choices['kernel'] case final Map<String, dynamic> kernel)
          _choice('kernel', 'Start with the newest kernel', 'Arch’s newest kernel, instead of the one that starts now.',
              kernel['chosen'] == true),
        if (choices['remove'] case final Map<String, dynamic> remove)
          _choice(
              'remove',
              'Remove what isn’t needed',
              [
                for (final n in remove['packages'] as List? ?? const [])
                  '${_name('${(n as Map)['name']}')} (${_size((n['bytes'] as num?) ?? 0)})'
              ].join(', '),
              remove['chosen'] == true),
      ],
      if (held.isNotEmpty || merged.isNotEmpty || waits.isNotEmpty || cleaned.isNotEmpty || cleaning.isNotEmpty) ...[
        SectionLabel('Worth knowing', palette: p),
        if (waits.isNotEmpty) _tile('System updates are waiting', waits, null),
        if (cleaned.isNotEmpty) _tile('Cleaned up', cleaned, null),
        if (cleaning.isNotEmpty) _tile('Clean-up not finished', cleaning, null),
        if (heldByYou.isNotEmpty) _tile('Held back by your settings', '${heldByYou.join(', ')} (IgnorePkg in pacman.conf)', null),
        if (heldWhy.isNotEmpty) _tile('Held back for your graphics card', heldWhy, null),
        if (merged.isNotEmpty) _tile('New settings files were put beside yours', merged.join('\n'), null),
      ],
      if (_s['kept'] case final Map<String, dynamic> kept) ...[
        const SizedBox(height: 16),
        _tile(
          'The system as it was before going back',
          'Kept until ${_day(kept['until']).replaceFirst('on ', '')}, or until an update needs the room. To get files out '
              'of it, run: sudo mount -o subvol=${kept['name']} ${kept['device']} /mnt',
          null,
        ),
      ],
      if (_s['can_go_back'] == true) ...[
        const SizedBox(height: 16),
        _tile(
          'Something not right?',
          'Version ${_s['back_version']} is kept until ${_day(_s['back_until']).replaceFirst('on ', '')}. Your home folder stays as it is.',
          PillButton(palette: p, label: 'Go back to ${_s['back_version']}', onTap: _busy == null ? _goBack : null),
        ),
      ],
    ]);
  }
}
