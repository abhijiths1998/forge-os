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
  const UpdatesPage({super.key, required this.palette, this.run = rekindle, this.restart, this.now});

  final ForgePalette palette;
  final Rekindle run;

  /// Restarts the computer (tests give their own).
  final Future<void> Function()? restart;
  final DateTime Function()? now;

  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

/// What the top card says and offers.
class _Card {
  const _Card(this.big, this.small, {this.button, this.act, this.filled = true, this.second, this.act2});
  final String big, small;
  final String? button, second;
  final VoidCallback? act, act2;
  final bool filled;
}

class _UpdatesPageState extends State<UpdatesPage> {
  Map<String, dynamic> _s = const {};
  String? _busy;
  String? _error;
  /// The apps just updated without a restart, to name them.
  List<String> _updated = const [];
  Timer? _poll;

  ForgePalette get p => widget.palette;
  DateTime get _now => widget.now?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _status();
    // Downloads started by the timer, and what root does, show by themselves.
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_busy != null || const {'downloading', 'preparing', 'installing'}.contains(_s['state'])) _status();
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

  /// Installs what was downloaded: now (with a question first when it means
  /// restarting), or at tonight's shutdown.
  Future<void> _apply({bool tonight = false}) async {
    if (!tonight && _needsRestart) {
      final yes = await _ask('Restart and update now?',
          'Save your open work first. The computer restarts, updates and comes back to the login screen.', 'Restart and update');
      if (!yes || !mounted) return;
    }
    final names = _needsRestart ? const <String>[] : _apps;
    final flags = [if (tonight) '--tonight'];
    var s = await _do(['apply', ...flags], busy: 'Getting the update ready');
    if (s['needs_no_undo_consent'] == true && mounted) {
      final yes = await _ask(
          'Update with no way back?', '${s['error']} If the update goes wrong, this computer cannot return to how it is now.', 'Update all the same');
      if (!yes || !mounted) return;
      s = await _do(['apply', ...flags, '--without-undo'], busy: 'Getting the update ready');
    }
    if (mounted && s['error'] == null) setState(() => _updated = names);
  }

  Future<void> _update() async {
    final s = await _do(['download'], busy: 'Downloading');
    if (s['state'] == 'ready' && !_needsRestart && mounted) await _apply();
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

  Future<void> _restartNow() async {
    if (widget.restart != null) return widget.restart!();
    await Process.run('systemctl', ['reboot']);
  }

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'
  ];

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
      case 'available':
        final size = _size((a?['download_bytes'] as num?) ?? 0);
        if (!_needsRestart) {
          final count = _apps.length;
          return _Card(count == 1 ? '1 app has an update' : '$count apps have updates', '${_list(_apps)}, $size in all. No restart needed.',
              button: 'Update', act: _update);
        }
        return _Card(forge ? 'Forge $version is here' : 'System updates are here',
            '${_parts(a!)}: $size to download. Needs a restart at the end.',
            button: 'Download', act: () => _do(['download'], busy: 'Downloading'));
      case 'downloading':
        final total = ((a?['download_bytes'] as num?) ?? 0).toDouble();
        final done = ((_s['downloaded_bytes'] as num?) ?? 0).toDouble();
        return _Card(forge ? 'Downloading Forge $version' : 'Downloading updates',
            '${_size(done.clamp(0, total))} of ${_size(total)}. You can keep working.',
            button: 'Pause', act: () => _do(['pause']), filled: false);
      case 'preparing':
        return _Card('Getting $name ready', message.isEmpty ? 'This takes a moment.' : message);
      case 'ready':
        if (!_needsRestart) {
          return _Card('Updates are ready', '${_list(_apps)}. No restart needed.', button: 'Update', act: _apply);
        }
        return _Card(forge ? 'Forge $version is ready' : 'Updates are ready', 'Restarting takes a few minutes. Your files are not touched.',
            button: 'Restart and update', act: _apply, second: 'Tonight at shutdown', act2: () => _apply(tonight: true));
      case 'needs-restart':
        final tonight = _s['tonight'] == true;
        return _Card(tonight ? 'Installs when you shut down' : 'Restart to update',
            tonight
                ? 'Shut down with the charger plugged in: the computer updates, then turns off.'
                : 'Everything is ready. It installs when the computer restarts.',
            button: 'Restart now', act: _restartNow, second: 'Not after all', act2: () => _do(['cancel']));
      case 'installing':
        return const _Card('Updating', 'Please leave the computer on.');
      case 'refused':
        return _Card('This download was not genuine', '$message Nothing was installed.', button: 'Download again', act: () async {
          final s = await _do(['check'], busy: 'Looking for updates');
          if (s['state'] == 'available' && mounted) await _do(['download'], busy: 'Downloading');
        });
      case 'failed':
        return _Card(a == null ? 'No update found' : 'The update did not work', message, button: 'Try again', act: check);
      case 'went-back':
        return _Card('You are back on Forge $installed', '$message Your home folder is as it was.',
            button: a == null ? 'Look now' : 'Try $version again',
            act: a == null ? check : () => _do(['download'], busy: 'Downloading'),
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

  Widget _top() {
    final s = StillWater.of(p);
    var card = _card();
    final busy = _busy;
    // A command of our own is running: its steps, and nothing to press twice.
    if (busy != null && _s['state'] != 'downloading') card = _Card(card.big, '$busy.', filled: false);
    final total = ((_available?['download_bytes'] as num?) ?? 0).toDouble();
    final done = ((_s['downloaded_bytes'] as num?) ?? 0).toDouble();
    final error = _s['state'] == 'refused' || _s['state'] == 'failed' ? null : _error;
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
              Text(card.small, style: s.body.copyWith(color: p.dimText)),
              if (error != null) ...[const SizedBox(height: 6), Text(error, style: s.body.copyWith(color: p.negative))],
            ]),
          ),
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (card.second != null) ...[PillButton(palette: p, label: card.second!, onTap: card.act2), const SizedBox(width: 10)],
            if (card.button != null) PillButton(palette: p, label: card.button!, filled: card.filled, onTap: card.act),
          ]),
        ]),
        if (_s['state'] == 'downloading') ...[
          const SizedBox(height: 18),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
                minHeight: 6, value: total > 0 ? (done / total).clamp(0, 1) : null, color: p.accent, backgroundColor: p.selected),
          ),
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

  @override
  Widget build(BuildContext context) {
    final s = StillWater.of(p);
    final state = _s['state'];
    final notes = [for (final n in _available?['notes'] as List? ?? const []) n as Map<String, dynamic>];
    final settings = _s['settings'] as Map<String, dynamic>? ?? const {};
    final held = [for (final n in _s['held'] as List? ?? const []) '$n'];
    final merged = [for (final n in _s['new_config_files'] as List? ?? const []) '$n'];
    final waits = '${_s['system_waits'] ?? ''}';
    Widget toggle(String key, String title, String text) => _tile(
          title,
          text,
          Switch(value: settings[key] == true, onChanged: (v) => _do(['settings', key, v ? 'on' : 'off'])),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _top(),
      if (notes.isNotEmpty && _needsRestart && const {'available', 'downloading', 'ready'}.contains(state)) ...[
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
      ],
      if (held.isNotEmpty || merged.isNotEmpty || waits.isNotEmpty) ...[
        SectionLabel('Worth knowing', palette: p),
        if (waits.isNotEmpty) _tile('System updates are waiting', waits, null),
        if (held.isNotEmpty) _tile('Held back by your settings', '${held.join(', ')} (IgnorePkg in pacman.conf)', null),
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
