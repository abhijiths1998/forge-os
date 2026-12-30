// One device: pairing while unpaired, otherwise everything that can be done
// with it, and a switch for each thing it may do.
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../src/capabilities.dart';
import '../src/client.dart';
import '../src/health.dart';
import '../src/kconfig.dart';
import '../src/model.dart';
import 'parts.dart';

class DevicePage extends StatefulWidget {
  const DevicePage({
    super.key,
    required this.palette,
    required this.client,
    required this.device,
    required this.health,
    required this.allowPhones,
    required this.run,
    required this.sendFiles,
    required this.open,
  });

  final ForgePalette palette;
  final WeldClient client;
  final Device device;
  final Health health;
  final Future<void> Function() allowPhones;
  final Future<void> Function(Future<void> Function()) run;
  final VoidCallback sendFiles;
  final void Function(String path) open;

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {
  final _share = TextEditingController();
  final _reply = TextEditingController();
  String? _replyingTo;

  /// Slider positions while they are dragged.
  final _volumes = <String, double>{};
  bool _browsing = false;

  ForgePalette get p => widget.palette;
  StillWater get s => StillWater.of(p);
  Device get d => widget.device;
  WeldClient get client => widget.client;

  @override
  void dispose() {
    _share.dispose();
    _reply.dispose();
    super.dispose();
  }

  Widget _note(String text) => Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(text, style: s.small));

  Widget _column(List<Widget> children) => ListView(
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1040),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
            ),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    if (!d.paired) return _pairing();
    if (!d.reachable) return _offline();
    return LayoutBuilder(builder: (context, box) {
      final two = box.maxWidth >= 760;
      final left = [_send(), ?_transfers(), ?_received(), ?_notifications()];
      final right = [?_playing(), ?_volume(), ?_files(), ?_theirCommands(), ?_ourCommands()];
      return _column([
        _header(),
        const SizedBox(height: 16),
        if (two && right.isNotEmpty)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: left)),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: right)),
          ])
        else ...[...left, ...right],
        _switches(two),
      ]);
    });
  }

  // ------------------------------------------------------------ not paired

  Widget _pairing() {
    switch (d.pairing) {
      case Pairing.requestedByPeer:
      case Pairing.requested:
        final theirs = d.pairing == Pairing.requestedByPeer;
        return StatePage(
          palette: p,
          icon: deviceIcon(d.type),
          title: theirs ? '${d.name} wants to pair' : 'Waiting for ${d.name}',
          message: theirs
              ? 'Accept only if you asked for this and the device shows the same key.'
              : 'Accept on the device, and check that it shows the same key.',
          children: [
            Semantics(
              label: 'Verification key ${d.key.split('').join(' ')}',
              excludeSemantics: true,
              child: Container(
                key: const ValueKey('verification-key'),
                padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 16),
                decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(18)),
                child: FittedBox(
                  child: Text(d.key,
                      style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 34,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 6,
                          color: p.text)),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Wrap(spacing: 10, children: [
              PillButton(
                  palette: p,
                  label: theirs ? 'Decline' : 'Cancel',
                  onTap: () => widget.run(() => client.cancelPairing(d.id))),
              if (theirs)
                PillButton(
                    palette: p,
                    label: 'The keys match: pair',
                    filled: true,
                    onTap: () => widget.run(() => client.acceptPairing(d.id))),
            ]),
          ],
        );
      default:
        return StatePage(
          palette: p,
          icon: deviceIcon(d.type),
          title: d.name,
          message: 'Not paired. Pairing links it to this computer until one of you unpairs; remote input and '
              'running commands stay off.',
          children: [
            if (d.pairingError != null) ...[
              Text('Pairing didn’t finish: ${d.pairingError}',
                  textAlign: TextAlign.center, style: s.body.copyWith(color: p.negative)),
              const SizedBox(height: 12),
            ],
            PillButton(
                palette: p, label: 'Pair', filled: true, onTap: () => widget.run(() => client.requestPairing(d.id))),
          ],
        );
    }
  }

  Widget _offline() {
    final h = widget.health;
    return StatePage(
      palette: p,
      icon: Icons.phonelink_erase_rounded,
      title: '${d.name} isn’t reachable',
      message: h.addresses.isEmpty
          ? 'This computer isn’t on a network.'
          : 'It may be asleep, or on another network. Both need to be on the same one (this computer is at '
              '${h.addresses.join(', ')}), with KDE Connect open on the device.',
      children: [
        if (h.ours) ...[
          Text('The firewall on this computer is keeping phones out.', textAlign: TextAlign.center, style: s.body),
          const SizedBox(height: 10),
          PillButton(palette: p, label: 'Allow phones', filled: true, onTap: widget.allowPhones),
          const SizedBox(height: 10),
        ] else if (h.firewall != null) ...[
          Text(
              'The firewall here (${h.firewall}) may be blocking ports 1714–1764 (TCP and UDP). '
              'Weld doesn’t change it.',
              textAlign: TextAlign.center,
              style: s.body),
          const SizedBox(height: 10),
          if (h.openPorts != null) CommandLineBox(palette: p, command: h.openPorts!),
        ],
        Wrap(spacing: 8, children: [
          PillButton(palette: p, label: 'Look again', filled: true, onTap: () => widget.run(client.search)),
          PillButton(palette: p, label: 'Unpair', onTap: _confirmUnpair),
        ]),
      ],
    );
  }

  Future<void> _confirmUnpair() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Unpair ${d.name}?', maxLines: 2, overflow: TextOverflow.ellipsis),
        content: const Text('It can no longer reach this computer until you pair it again.'),
        actions: [
          PillButton(palette: p, label: 'Cancel', onTap: () => Navigator.pop(context, false)),
          PillButton(palette: p, label: 'Unpair', filled: true, onTap: () => Navigator.pop(context, true)),
        ],
      ),
    );
    if (ok ?? false) await widget.run(() => client.unpair(d.id));
  }

  // ------------------------------------------------------------ paired

  Widget _header() {
    final battery = d.battery;
    return Row(children: [
      Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(16)),
        child: Icon(deviceIcon(d.type), size: 28, color: p.accent),
      ),
      const SizedBox(width: 14),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Plain(d.name, style: weighted(750, size: 22, color: p.text)),
          Row(children: [
            if (battery != null) ...[
              Icon(
                  d.charging
                      ? Icons.battery_charging_full_rounded
                      : battery < 20
                          ? Icons.battery_alert_rounded
                          : Icons.battery_full_rounded,
                  size: 16,
                  color: battery < 20 && !d.charging ? p.negative : p.dimText),
              const SizedBox(width: 4),
              Text('$battery %${d.charging ? ', charging' : ''}', style: s.small),
              const SizedBox(width: 10),
            ],
            Flexible(child: Plain('Connected', style: s.small)),
          ]),
        ]),
      ),
      if (d.has('kdeconnect_findmyphone'))
        RoundButton(
            palette: p,
            icon: Icons.notifications_active_rounded,
            label: 'Ring it',
            onTap: () => widget.run(() => client.ring(d.id))),
      if (d.has('kdeconnect_clipboard')) ...[
        const SizedBox(width: 6),
        RoundButton(
            palette: p,
            icon: Icons.content_paste_go_rounded,
            label: 'Send clipboard',
            onTap: () => widget.run(() => client.sendClipboard(d.id))),
      ],
      const SizedBox(width: 6),
      RoundButton(palette: p, icon: Icons.link_off_rounded, label: 'Unpair', onTap: _confirmUnpair),
    ]);
  }

  Widget _send() {
    final on = d.has('kdeconnect_share');
    void share() {
      final text = _share.text;
      if (text.trim().isEmpty) return;
      widget.run(() async {
        await client.share(d.id, text);
        _share.clear();
      });
    }

    return Section(
      palette: p,
      title: 'Send',
      child: on
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Material(
                color: p.card,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  focusColor: p.hover,
                  onTap: widget.sendFiles,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: Column(children: [
                      Icon(Icons.file_upload_rounded, color: p.accent, size: 26),
                      const SizedBox(height: 6),
                      Text('Choose files (Ctrl+O)', style: s.strong),
                      Text('or drop them on the window', style: s.small),
                    ]),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('share-text'),
                    controller: _share,
                    style: s.body,
                    decoration: const InputDecoration(hintText: 'A link or some text'),
                    onSubmitted: (_) => share(),
                  ),
                ),
                const SizedBox(width: 8),
                RoundButton(palette: p, icon: Icons.send_rounded, label: 'Share', onTap: share),
              ]),
            ])
          : _note('“Files and links” is off for this device, or it can’t take files.'),
    );
  }

  static String _size(int bytes) => bytes >= 1 << 30
      ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB'
      : bytes >= 1 << 20
          ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
          : '${max(bytes > 0 ? 1 : 0, bytes >> 10)} KB';

  Widget? _transfers() {
    final list = client.transfers.where((t) => t.deviceId == d.id).take(4).toList();
    if (list.isEmpty) return null;
    return Section(
      palette: p,
      title: 'Sending',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final t in list)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Plain(t.names.length == 1 ? t.names.single : '${t.names.length} files: ${t.names.join(', ')}',
                  style: s.body),
              if (t.state == TransferState.sending) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(
                    value: t.fraction,
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(3),
                    backgroundColor: p.hover),
                const SizedBox(height: 4),
              ],
              Text(
                switch (t.state) {
                  TransferState.sending => '${_size(t.sent)} of ${_size(t.total)}',
                  TransferState.done => 'Sent, ${_size(t.total)}',
                  TransferState.failed => t.error ?? 'Failed',
                  TransferState.handedOff => 'Passed to KDE Connect, ${_size(t.total)}: check it arrived',
                },
                style: s.small.copyWith(color: t.state == TransferState.failed ? p.negative : null),
              ),
            ]),
          ),
      ]),
    );
  }

  Widget? _received() {
    final list = client.received.where((r) => r.deviceId == d.id).take(4).toList();
    if (list.isEmpty) return null;
    return Section(
      palette: p,
      title: 'Received',
      child: Column(children: [
        for (final r in list)
          Row(children: [
            Expanded(child: Plain(r.label, style: s.body)),
            // Only the folder: nothing that arrived is opened from here.
            if (Uri.tryParse(r.url)?.scheme == 'file')
              RoundButton(
                  palette: p,
                  icon: Icons.folder_open_rounded,
                  label: 'Show folder',
                  onTap: () {
                    final path = Uri.parse(r.url).toFilePath();
                    widget.open(path.substring(0, max(1, path.lastIndexOf('/'))));
                  }),
          ]),
      ]),
    );
  }

  Widget? _notifications() {
    if (!d.has('kdeconnect_notifications')) return null;
    return Section(
      palette: p,
      title: 'Notifications',
      child: d.notifications.isEmpty
          ? _note('None. The device has to allow KDE Connect to read its notifications.')
          : Column(children: [for (final n in d.notifications.take(12)) _notification(n)]),
    );
  }

  Widget _notification(PhoneNotification n) {
    final replying = _replyingTo == n.id;
    void send() {
      final text = _reply.text;
      if (text.trim().isEmpty) return;
      widget.run(() async {
        await client.reply(d.id, n.id, text);
        setState(() => _replyingTo = null);
        _reply.clear();
      });
    }

    return Container(
      key: ValueKey('notification-${n.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Plain(n.app, style: s.small),
              if (n.title.isNotEmpty) Plain(n.title, style: s.strong),
              if (n.text.isNotEmpty) Plain(n.text, style: s.body, lines: 4),
            ]),
          ),
          if (n.replyable)
            RoundButton(
                palette: p,
                icon: Icons.reply_rounded,
                label: 'Reply',
                onTap: () => setState(() {
                      _replyingTo = replying ? null : n.id;
                      _reply.clear();
                    })),
          if (n.dismissable) ...[
            const SizedBox(width: 4),
            RoundButton(
                palette: p,
                icon: Icons.close_rounded,
                label: 'Dismiss on the device',
                onTap: () => widget.run(() => client.dismiss(d.id, n.id))),
          ],
        ]),
        if (replying)
          Padding(
            padding: const EdgeInsets.only(top: 8, right: 6),
            child: CallbackShortcuts(
              bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => setState(() => _replyingTo = null)},
              child: Row(children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('reply-text'),
                    controller: _reply,
                    autofocus: true,
                    style: s.body,
                    decoration: const InputDecoration(hintText: 'Reply'),
                    onSubmitted: (_) => send(),
                  ),
                ),
                const SizedBox(width: 6),
                RoundButton(palette: p, icon: Icons.send_rounded, label: 'Send reply', onTap: send),
              ]),
            ),
          ),
      ]),
    );
  }

  Widget? _playing() {
    final m = d.playing;
    if (m == null) return null;
    return Section(
      palette: p,
      title: 'Now playing',
      trailing: m.players.length < 2
          ? Plain(m.player, style: s.small)
          : DropdownButton<String>(
              value: m.players.contains(m.player) ? m.player : null,
              underline: const SizedBox(),
              style: s.small,
              items: [for (final x in m.players) DropdownMenuItem(value: x, child: Text(x.length > 30 ? x.substring(0, 30) : x))],
              onChanged: (x) {
                if (x != null) widget.run(() => client.setPlayer(d.id, x));
              },
            ),
      child: Column(children: [
        Plain(m.title.isEmpty ? 'Nothing playing' : m.title, style: s.strong),
        if (m.artist.isNotEmpty) Plain(m.artist, style: s.small),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          RoundButton(
              palette: p,
              icon: Icons.skip_previous_rounded,
              label: 'Previous',
              onTap: () => widget.run(() => client.media(d.id, 'Previous'))),
          const SizedBox(width: 10),
          RoundButton(
              palette: p,
              icon: m.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              label: m.playing ? 'Pause' : 'Play',
              onTap: () => widget.run(() => client.media(d.id, 'PlayPause'))),
          const SizedBox(width: 10),
          RoundButton(
              palette: p,
              icon: Icons.skip_next_rounded,
              label: 'Next',
              onTap: () => widget.run(() => client.media(d.id, 'Next'))),
        ]),
      ]),
    );
  }

  Widget? _volume() {
    final m = d.playing;
    // The device's own outputs when it offers them, else the player's volume.
    final rows = <(String, String, double, double, void Function(int))>[
      for (final sink in d.sinks)
        (
          'sink-${sink.name}',
          sink.muted ? '${sink.label} (muted)' : sink.label,
          sink.volume.toDouble(),
          sink.max.toDouble(),
          (v) => widget.run(() => client.setSinkVolume(d.id, sink.name, v)),
        ),
      if (d.sinks.isEmpty && m != null)
        ('player', 'Media volume', m.volume.toDouble(), 100, (v) => widget.run(() => client.setPlayerVolume(d.id, v))),
    ];
    if (rows.isEmpty) return null;
    return Section(
      palette: p,
      title: 'Volume',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final (id, label, value, top, set) in rows) ...[
          Plain(label, style: s.small),
          Semantics(
            label: label,
            child: Slider(
              value: (_volumes[id] ?? value).clamp(0, top),
              max: top,
              onChanged: (v) => setState(() => _volumes[id] = v),
              onChangeEnd: (v) {
                set(v.round());
                setState(() => _volumes.remove(id));
              },
            ),
          ),
        ],
      ]),
    );
  }

  Widget? _files() {
    if (!d.has('kdeconnect_sftp')) return null;
    void browse() {
      setState(() => _browsing = true);
      widget.run(() async => widget.open(await client.mount(d.id))).whenComplete(() {
        if (mounted) setState(() => _browsing = false);
      });
    }

    return Section(
      palette: p,
      title: 'Files on the device',
      child: !widget.health.sshfs
          ? _note('Browsing needs sshfs: sudo pacman -S sshfs')
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (d.mountError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(d.mountError!, style: s.small.copyWith(color: p.negative)),
                ),
              Wrap(spacing: 8, runSpacing: 8, children: [
                PillButton(
                    palette: p,
                    icon: Icons.folder_open_rounded,
                    label: _browsing ? 'Connecting…' : 'Browse',
                    filled: true,
                    onTap: _browsing ? null : browse),
                if (d.mounted)
                  PillButton(palette: p, label: 'Disconnect', onTap: () => widget.run(() => client.unmount(d.id))),
              ]),
            ]),
    );
  }

  Widget? _theirCommands() {
    if (!d.has('kdeconnect_remotecommands') || d.theirCommands.isEmpty) return null;
    return Section(
      palette: p,
      title: 'Commands on the device',
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final c in d.theirCommands)
          PillButton(
              palette: p,
              icon: Icons.play_arrow_rounded,
              label: c.name.isEmpty ? 'Unnamed' : c.name,
              onTap: () => widget.run(() => client.runTheirs(d.id, c.key))),
      ]),
    );
  }

  Widget? _ourCommands() {
    if (!d.enabled.contains('kdeconnect_runcommand')) return null;
    final have = d.ourCommands;
    Future<void> set(List<Command> next) => widget.run(() => client.setOurCommands(d.id, next));
    final presets = [
      for (final (key, name, command) in presetCommands)
        if (!have.any((c) => c.key == key)) Command(key, name, command)
    ];
    return Section(
      palette: p,
      title: 'Commands the device may run here',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (have.isEmpty) _note('None yet: it can run nothing until you add one.'),
        for (final c in have)
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Plain(c.name, style: s.body),
                Plain(c.command, style: s.small.copyWith(fontFamily: 'monospace')),
              ]),
            ),
            RoundButton(
                palette: p,
                icon: Icons.delete_outline_rounded,
                label: 'Remove ${c.name}',
                onTap: () => set([for (final x in have) if (x.key != c.key) x])),
          ]),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final c in presets)
            PillButton(palette: p, icon: Icons.add_rounded, label: c.name, onTap: () => set([...have, c])),
          PillButton(palette: p, icon: Icons.edit_rounded, label: 'Your own…', onTap: _newCommand),
        ]),
      ]),
    );
  }

  Future<void> _newCommand() async {
    final made = await showDialog<Command>(context: context, builder: (_) => _CommandDialog(palette: p));
    if (made != null) await widget.run(() => client.setOurCommands(d.id, [...d.ourCommands, made]));
  }

  Widget _switches(bool two) {
    final rows = <Widget>[];
    for (final c in capabilities) {
      final there = c.plugins.where(d.supported.contains).toList();
      if (there.isEmpty) continue;
      final on = there.any(d.enabled.contains);
      rows.add(SwitchRow(
        key: ValueKey('cap-${c.id}'),
        palette: p,
        title: c.title,
        sentence: c.sentence,
        value: on,
        onChanged: (v) => widget.run(() => client.setCapability(d.id, c, v)),
      ));
      if (c.id == 'clipboard' && on) {
        rows.add(SwitchRow(
          key: const ValueKey('cap-autoclipboard'),
          palette: p,
          title: 'Send clipboard automatically',
          sentence: autoClipboardSentence,
          value: d.autoClipboard,
          onChanged: (v) => widget.run(() => client.setAutoClipboard(d.id, v)),
        ));
      }
    }
    // Side by side where there is room, reading down the first column first.
    final half = (rows.length + 1) ~/ 2;
    return Section(
      palette: p,
      title: 'What this device may do',
      child: two
          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Column(children: rows.sublist(0, half))),
              const SizedBox(width: 28),
              Expanded(child: Column(children: rows.sublist(half))),
            ])
          : Column(children: rows),
    );
  }
}

class _CommandDialog extends StatefulWidget {
  const _CommandDialog({required this.palette});

  final ForgePalette palette;

  @override
  State<_CommandDialog> createState() => _CommandDialogState();
}

class _CommandDialogState extends State<_CommandDialog> {
  final _name = TextEditingController();
  final _command = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _command.dispose();
    super.dispose();
  }

  void _ok() {
    if (_name.text.trim().isEmpty || _command.text.trim().isEmpty) return;
    Navigator.pop(context,
        Command('weld-${DateTime.now().microsecondsSinceEpoch}', _name.text.trim(), _command.text.trim()));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('A command of your own'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('The device will be able to run this line, as you, whenever it is connected.'),
            const SizedBox(height: 14),
            TextField(controller: _name, autofocus: true, decoration: const InputDecoration(hintText: 'Name')),
            const SizedBox(height: 8),
            TextField(
                controller: _command,
                decoration: const InputDecoration(hintText: 'Command line'),
                onSubmitted: (_) => _ok()),
          ]),
        ),
        actions: [
          PillButton(palette: widget.palette, label: 'Cancel', onTap: () => Navigator.pop(context)),
          PillButton(palette: widget.palette, label: 'Add', filled: true, onTap: _ok),
        ],
      );
}
