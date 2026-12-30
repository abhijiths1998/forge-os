// The Firewall page. It shows what `forge-firewall status --json` says and asks
// it (with the password) to switch things (packages/forge-firewall).

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

/// Runs `forge-firewall ARGS`: its exit code and what it printed.
typedef Firewall = Future<(int, String)> Function(List<String> args);

/// Looking needs no password; changing goes through pkexec.
Future<(int, String)> forgeFirewall(List<String> args) async {
  try {
    final r = args.first == 'status'
        ? await Process.run('forge-firewall', args)
        : await Process.run('pkexec', ['/usr/bin/forge-firewall', ...args]);
    return (r.exitCode, '${r.stdout}${r.stderr}'.trim());
  } on ProcessException {
    return (127, '');
  }
}

class FirewallPage extends StatefulWidget {
  const FirewallPage({super.key, required this.palette, this.run = forgeFirewall});

  final ForgePalette palette;
  final Firewall run;

  @override
  State<FirewallPage> createState() => _FirewallPageState();
}

class _FirewallPageState extends State<FirewallPage> {
  Map<String, dynamic>? _s;
  bool _missing = false;
  bool _busy = false;
  String? _error;

  ForgePalette get p => widget.palette;

  @override
  void initState() {
    super.initState();
    _status();
  }

  Future<void> _status() async {
    final (code, out) = await widget.run(['status', '--json']);
    if (!mounted) return;
    Map<String, dynamic>? s;
    if (code == 0) {
      try {
        s = jsonDecode(out) as Map<String, dynamic>;
      } on FormatException {
        // Said below as not being set up.
      }
    }
    setState(() {
      _s = s;
      _missing = s == null;
    });
  }

  Future<void> _set(List<String> args) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final (code, out) = await widget.run(args);
    await _status();
    if (!mounted) return;
    setState(() {
      _busy = false;
      // 126 and 127: the password window was closed, or not given.
      _error = code == 0
          ? null
          : code == 126 || code == 127
              ? 'Nothing was changed: the password was not given.'
              : out.split('\n').last.replaceFirst('forge-firewall: ', '');
    });
  }

  Widget _tile(String title, String text, {Widget? trailing}) {
    final s = StillWater.of(p);
    return MergeSemantics(
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
        decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: s.strong),
              Text(text, style: s.small),
            ]),
          ),
          if (trailing != null) ...[const SizedBox(width: 16), trailing],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = StillWater.of(p);
    final status = _s;
    final on = status?['enabled'] == true;
    final other = '${status?['other'] ?? ''}';
    final theirs = other == 'rules' ? 'rules set up on this computer' : other;
    final (big, small) = _missing
        ? ('The firewall is not set up here', 'The forge-firewall package is not installed on this computer.')
        : status == null
            ? ('Firewall', 'One moment.')
            : on
                ? (
                    'The firewall is on',
                    'Connections from the network that nobody here asked for are refused. What you open yourself, '
                        'and everything this computer sends, works as before.'
                  )
                : other.isNotEmpty
                    ? ('Another firewall is in charge', 'Forge found $theirs and leaves this computer to it.')
                    : ('The firewall is off', 'Other computers on the same network can reach whatever listens on this one.');
    Widget allow(String key, String title, String text) => _tile(title, text,
        trailing: Switch(value: status?[key] == true, onChanged: _busy ? null : (v) => _set([v ? 'allow' : 'deny', key])));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 24),
        decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(18)),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(big, style: s.body.copyWith(fontSize: 28, fontWeight: FontWeight.w300, letterSpacing: -0.5, height: 1.2)),
              const SizedBox(height: 6),
              Text(small, style: s.body.copyWith(color: p.dimText)),
              if (_error != null) ...[
                const SizedBox(height: 6),
                Semantics(liveRegion: true, child: Text(_error!, style: s.body.copyWith(color: p.negative))),
              ],
            ]),
          ),
          if (status != null) ...[
            const SizedBox(width: 18),
            Semantics(
              label: 'Firewall',
              child: Switch(value: on, autofocus: true, onChanged: _busy ? null : (v) => _set([v ? 'on' : 'off'])),
            ),
          ],
        ]),
      ),
      if (status != null && on) ...[
        if (other.isNotEmpty) ...[
          const SizedBox(height: 16),
          _tile('Another firewall is on as well',
              'Forge found $theirs. Both apply, so something allowed here can still be refused by the other.'),
        ],
        SectionLabel('Let in', palette: p),
        allow('phones', 'Phones', 'Weld and KDE Connect: files, clipboard and notifications from your phone.'),
        allow('steam', 'Steam on this network', 'Playing and copying games from this computer on another one at home.'),
        allow('ssh', 'Remote login', 'Signing in to this computer from another one (SSH).'),
        SectionLabel('Always works', palette: p),
        _tile('Nothing to set up',
            'Printers and casting, this computer’s hotspot, virtual machines and containers. Ports that Docker publishes '
                'stay reachable, as Docker intends.'),
      ],
    ]);
  }
}
